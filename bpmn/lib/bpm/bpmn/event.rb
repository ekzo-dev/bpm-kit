# frozen_string_literal: true

module BPM::BPMN
  class Event < Step
    attr_accessor :event_definitions, :parallel_multiple, :interrupting

    def initialize(**attributes)
      super
      @event_definitions = []
    end

    def event_definition_ids
      event_definitions.map(&:id)
    end

    def is_catching?
      false
    end

    def is_throwing?
      false
    end

    def is_none?
      event_definitions.empty?
    end

    def is_escalation?
      escalation_event_definition.present?
    end

    def is_error?
      error_event_definition.present?
    end

    def is_message?
      !message_event_definitions.empty?
    end

    def is_signal?
      !signal_event_definitions.empty?
    end

    def is_terminate?
      terminate_event_definition.present?
    end

    def is_timer?
      timer_event_definition.present?
    end

    def is_link?
      link_event_definitions.any?
    end

    def link_event_definitions
      event_definitions.select { |ed| ed.is_a?(LinkEventDefinition) }
    end

    def link_name
      link_event_definitions.first&.name
    end

    def escalation_event_definition
      event_definitions.find { |ed| ed.is_a?(EscalationEventDefinition) }
    end

    def escalation_event_definitions
      event_definitions.select { |ed| ed.is_a?(EscalationEventDefinition) }
    end

    def error_event_definitions
      event_definitions.select { |ed| ed.is_a?(ErrorEventDefinition) }
    end

    def error_event_definition
      event_definitions.find { |ed| ed.is_a?(ErrorEventDefinition) }
    end

    def message
      message_event_definitions.first&.message
    end

    def message_event_definitions
      event_definitions.select { |ed| ed.is_a?(MessageEventDefinition) }
    end

    def signal_event_definitions
      event_definitions.select { |ed| ed.is_a?(SignalEventDefinition) }
    end

    def terminate_event_definition
      event_definitions.find { |ed| ed.is_a?(TerminateEventDefinition) }
    end

    def timer_event_definition
      event_definitions.find { |ed| ed.is_a?(TimerEventDefinition) }
    end

    def execute(execution)
      offset = execution.next_throw_index || 0
      execution.next_throw_index = nil if offset.positive?
      offset.upto(event_definitions.size - 1) do |index|
        break if execution.ended?
        definition = event_definitions[index]
        # Synchronous compensation may pause at a job. Resume at the next
        # result without publishing earlier messages or signals again.
        if definition.is_a?(CompensateEventDefinition) && !definition.asynchronous
          execution.next_throw_index = index + 1 if index + 1 < event_definitions.size
          return definition.execute(execution)
        end
        definition.execute(execution)
        break if execution.compensation_queue
      end
    end

    def arm(execution)
      if event_definitions.size > 1 && execution.trigger_index.nil?
        previous = execution.rearm_from
        execution.rearm_from = nil
        event_definitions.each_with_index do |definition, index|
          prior = previous&.children&.find { |child| child.trigger_index == index }
          if definition.is_a?(TimerEventDefinition)
            # A different winning trigger must neither consume a timer
            # occurrence nor push its original deadline into the future.
            fired = prior&.completed?
            occurrence = prior&.timer_occurrence.to_i + (fired ? 1 : 0)
            execution.execute_step(self, trigger_index: index, timer_occurrence: occurrence,
              timer_expires_at: fired ? nil : prior&.timer_expires_at)
          else
            execution.execute_step(self, trigger_index: index, condition: prior&.condition)
          end
        end
        # A parallel set cannot fire again after any finite timer is spent.
        if execution.children.all?(&:ended?) || (parallel_multiple && execution.children.any?(&:ended?))
          execution.end
        end
        return
      end
      definition = execution.trigger_definition
      if definition.is_a?(TimerEventDefinition) && execution.trigger_index && !definition.recurring? && execution.timer_occurrence.to_i.positive?
        return execution.end
      end
      definition&.execute(execution) unless execution.timer_expires_at
      if definition.is_a?(TimerEventDefinition) && !execution.timer_expires_at
        return execution.end if execution.attached_to_id || execution.event_scope_id ||
          (execution.trigger_index && (execution.parent.attached_to_id || execution.parent.event_scope_id))
        raise ExecutionError, "Timer #{id.inspect} has no remaining occurrences"
      end
      execution.wait
    end

  end

  class StartEvent < Event

    def is_catching?
      true
    end

    def execute(execution)
      return arm(execution) if execution.event_scope_id || execution.trigger_index
      leave(execution)
    end

    def signal(execution)
      scope = execution.parent
      process = scope.step.element_by_id(execution.event_scope_id)
      if interrupting
        scope.interrupt_for_event(execution)
      elsif event_definitions.size > 1 || !is_timer? || timer_event_definition.recurring?
        scope.execute_step(self, event_scope_id: process.id, rearm_from: event_definitions.size > 1 ? execution : nil,
          timer_occurrence: execution.timer_occurrence.to_i + 1, condition: execution.condition)
      end
      execution.end
      scope.execute_step(process, start_event_id: id) unless scope.ended?
    end
  end

  class IntermediateThrowEvent < Event
    attr_accessor :link_destination

    def is_throwing?
      true
    end

    def execute(execution)
      return throw_link(execution) if is_link?

      super
      # Throwing an error/escalation may have triggered an interrupting boundary
      # that terminated this scope (and this event with it) — don't then continue.
      return if execution.ended? || execution.compensation_queue

      leave(execution)
    end

    private

    # A throw-link has no outgoing flow — it jumps to the catch-link with the
    # same name in the same scope, which then continues from there.
    def throw_link(execution)
      raise ExecutionError, "No unique catch for link #{link_name.inspect}" unless link_destination
      execution.end(false)
      execution.parent.execute_step(link_destination)
    end
  end

  class IntermediateCatchEvent < Event
    attr_accessor :link_sources

    def is_catching?
      true
    end

    def execute(execution)
      # A catch-link is only reached via a throw-link jump, so it passes straight
      # through instead of waiting for an external signal.
      return leave(execution) if is_link?
      arm(execution)
    end

    def signal(execution)
      leave(execution)
    end
  end

  class BoundaryEvent < Event
    attr_accessor :attached_to_ref, :attached_to, :cancel_activity

    def is_catching?
      true
    end

    def execute(execution)
      arm(execution)
    end

    def signal(execution)
      if cancel_activity
        # Ending the host cancels every boundary still waiting on it. The
        # selected boundary is already firing and must finish exactly once.
        execution.status = "started"
        execution.attached_to.terminate
      end
      leave(execution)
      return if cancel_activity || execution.attached_to.ended?
      return unless is_escalation? || is_signal? || is_message? || timer_event_definition&.recurring? ||
        event_definitions.any?(ConditionalEventDefinition)

      occurrence = execution.timer_occurrence.to_i + 1 if is_timer?
      execution.parent.execute_step(self, attached_to: execution.attached_to, timer_occurrence: occurrence,
        condition: execution.condition, rearm_from: event_definitions.size > 1 ? execution : nil)
    end
  end

  class EndEvent < Event

    def is_throwing?
      true
    end

    def execute(execution)
      super
      # An error/escalation end event may have triggered an interrupting boundary
      # that terminated this scope — it has already left via the boundary path.
      return if execution.ended? || execution.compensation_queue

      execution.end_path
    end
  end
end
