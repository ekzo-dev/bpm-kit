# frozen_string_literal: true

module BPM::BPMN
  class Event < Step
    attr_accessor :event_definitions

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
      event_definitions.each { |event_definition| event_definition.execute(execution) }
    end

  end

  class StartEvent < Event

    def is_catching?
      true
    end

    def execute(execution)
      super
      leave(execution)
    end
  end

  class IntermediateThrowEvent < Event

    def is_throwing?
      true
    end

    def execute(execution)
      return throw_link(execution) if is_link?

      super
      # Throwing an error/escalation may have triggered an interrupting boundary
      # that terminated this scope (and this event with it) — don't then continue.
      return if execution.ended?

      leave(execution)
    end

    private

    # A throw-link has no outgoing flow — it jumps to the catch-link with the
    # same name in the same scope, which then continues from there.
    def throw_link(execution)
      scope = execution.parent.step
      target = scope.intermediate_catch_events.find { |event| event.is_link? && event.link_name == link_name }
      execution.end(false)
      execution.parent.execute_step(target) if target
    end
  end

  class IntermediateCatchEvent < Event

    def is_catching?
      true
    end

    def execute(execution)
      super
      # A catch-link is only reached via a throw-link jump, so it passes straight
      # through instead of waiting for an external signal.
      return leave(execution) if is_link?

      execution.wait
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
      super
      execution.wait
    end

    def signal(execution)
      if cancel_activity
        # Ending the host cancels every boundary still waiting on it. The
        # selected boundary is already firing and must finish exactly once.
        execution.status = "started"
        execution.attached_to.terminate
      end
      leave(execution)
      # A later iteration can escalate again while the same host is active.
      if !cancel_activity && is_escalation? && !execution.attached_to.ended?
        execution.parent.execute_step(self, attached_to: execution.attached_to)
      end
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
      return if execution.ended?

      execution.end_path
    end
  end
end
