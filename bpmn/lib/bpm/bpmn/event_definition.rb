# frozen_string_literal: true

module BPM::BPMN
  class EventDefinition < Element
    def execute(execution)
    end
  end

  # An intra-process "go to": a throw-link event jumps to the catch-link event
  # with the same name in the same scope. The jump itself lives in the event's
  # execute (see IntermediateThrowEvent / IntermediateCatchEvent); the definition
  # only carries the link name.
  class LinkEventDefinition < EventDefinition; end

  class EscalationEventDefinition < EventDefinition
    attr_accessor :escalation_ref, :escalation

    def resolve_escalation!(definitions, event, executable:)
      if escalation_ref
        @escalation = definitions.escalation_by_id(escalation_ref)
        raise InvalidDefinitionError, "Event #{event.id.inspect} references unknown escalation #{escalation_ref.inspect}" unless escalation
      end
      return unless executable

      if event.is_throwing? && escalation_code.nil?
        raise InvalidDefinitionError, "Throwing escalation event #{event.id.inspect} requires an escalation with an escalationCode"
      elsif event.is_catching? && escalation_code&.start_with?("=")
        raise InvalidDefinitionError, "Catching escalation event #{event.id.inspect} requires a static escalationCode"
      end
    end

    def execute(execution)
      if execution.step.is_throwing?
        execution.throw_escalation(execution.evaluate_expression(escalation.code_expression))
      else
        execution.escalation_names.push escalation_name
      end
    end

    def escalation_id
      escalation&.id
    end

    def escalation_name
      escalation&.name
    end

    def escalation_code
      escalation&.escalation_code
    end

    def catch_all?
      escalation_ref.nil?
    end
  end

  class ErrorEventDefinition < EventDefinition
    attr_accessor :error_ref, :error

    def resolve_error!(definitions, event, executable:)
      if error_ref
        @error = definitions.error_by_id(error_ref)
        raise InvalidDefinitionError, "Event #{event.id.inspect} references unknown error #{error_ref.inspect}" unless error
      end
      if executable && event.is_throwing? && error_code.nil?
        raise InvalidDefinitionError, "Throwing error event #{event.id.inspect} requires an error with an errorCode"
      end
    end

    def execute(execution)
      if execution.step.is_throwing?
        execution.throw_error(error_code)
      else
        execution.error_names.push error_name
      end
    end

    def error_id
      error&.id
    end

    def error_name
      error&.name
    end

    def error_code
      error&.error_code
    end

    def catch_all?
      error_code.nil?
    end
  end

  class MessageEventDefinition < EventDefinition
    attr_accessor :message_ref, :message

    def execute(execution)
      if execution.step.is_throwing?
        # A host may take ownership of publication (for example to buffer it).
        # A handled throw has exactly one delivery path.
        return if execution.context.registry.message_publisher&.call(execution, message)

        execution.throw_message(message_name)
      else
        execution.message_names.push message_name
      end
    end

    def message_id
      message&.id
    end

    def message_name
      message&.name
    end
  end

  class SignalEventDefinition < EventDefinition
    attr_accessor :signal_ref, :signal

    # A signal is a broadcast: a throw notifies a listener so the host runtime can
    # deliver it to every waiting catcher (across all instances). Catching is just
    # waiting (handled by IntermediateCatchEvent / BoundaryEvent).
    def execute(execution)
      return unless execution.step.is_throwing?

      # The host can deliver later. Snapshot only the inputs mapped on this event.
      execution.throw_signal(signal_name, variables: execution.local_variables.deep_dup)
    end

    def signal_id
      signal&.id
    end

    def signal_name
      signal&.name
    end
  end

  class TerminateEventDefinition < EventDefinition

    def execute(execution)
      scope = execution.parent
      return unless scope

      execution.end
      if scope.parent
        # A terminate end finishes the embedded scope and takes its outgoing
        # flow. Interrupt its other tokens before evaluating output mappings.
        scope.children.each { |child| child.terminate unless child.ended? }
        scope.has_ended(execution)
      else
        scope.terminate
      end
    end
  end

  class TimerEventDefinition < EventDefinition
    attr_accessor :time_date, :time_duration, :time_cycle, :timer_expression

    def initialize(time_date: nil, time_duration: nil, time_cycle: nil, **attributes)
      super(**attributes)
      @time_date, @time_duration, @time_cycle = time_date, time_duration, time_cycle
    end

    def execute(execution)
      if execution.step.is_catching?
        execution.timer_expires_at = time_due(execution)
      end
    end

    # The next time this timer is due, computed from now: an absolute date
    # (timeDate), a relative duration (timeDuration), or the next tick of a cycle
    # (timeCycle). Public so the host runtime can schedule timer start events and
    # reschedule recurring ones.
    def time_due(execution = nil)
      value = if timer_expression
        variables = execution && !timer_expression.is_a?(Literal) ? execution.scope_variables : {}
        timer_expression.evaluate(variables)
      else
        time_date || time_duration || time_cycle
      end
      raise ExecutionError, "Empty timer expression" if value.nil?

      if time_date
        (Time.zone || Time).parse(value.to_s)
      elsif time_duration
        Time.current + ActiveSupport::Duration.parse(value.to_s)
      elsif time_cycle
        next_cycle(value.to_s)
      end
    end

    # Whether the timer repeats (timeCycle) and should be rescheduled after firing.
    def recurring?
      time_cycle.present?
    end

    private

    # timeCycle is either an ISO 8601 repeating interval (`R[n]/[start/]<duration>`)
    # or a cron expression. (Repeat counts like R5 are treated as unbounded.)
    def next_cycle(expression)
      if expression.start_with?("R")
        Time.current + ActiveSupport::Duration.parse(expression.split("/").last)
      else
        Fugit::Cron.parse(expression)&.next_time(Time.current)&.to_t
      end
    end
  end
end
