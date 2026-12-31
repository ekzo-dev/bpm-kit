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
  class LinkEventDefinition < EventDefinition
    def references = @references ||= []
  end

  class ConditionalEventDefinition < EventDefinition
    attr_accessor :expression
  end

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
        execution.propagate_error(error_code)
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
    attr_accessor :message_ref, :message, :operation_ref, :operation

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
        execution.timer_expires_at = time_due(execution, occurrence: execution.timer_occurrence.to_i)
      end
    end

    def time_due(execution = nil, occurrence: 0, after: Time.current)
      value = if timer_expression
        variables = execution && !timer_expression.is_a?(Literal) ? execution.scope_variables : {}
        execution ? execution.evaluate_expression(timer_expression, variables: variables) : timer_expression.evaluate(variables)
      else
        time_date || time_duration || time_cycle
      end
      raise ExecutionError, "Empty timer expression" if value.nil?

      if time_date
        value.respond_to?(:to_time) && !value.is_a?(String) ? value.to_time : (Time.zone || Time).iso8601(value.to_s)
      elsif time_duration
        after + ActiveSupport::Duration.parse(value.to_s)
      elsif time_cycle
        next_cycle(value.to_s, occurrence, after)
      end
    rescue ArgumentError, ActiveSupport::Duration::ISO8601Parser::ParsingError => error
      raise ExecutionError, "Invalid timer #{id.inspect}: #{error.message}"
    end

    def recurring? = time_cycle.present?

    private

    def next_cycle(expression, occurrence, after)
      unless expression.start_with?("R")
        cron = Fugit::Cron.parse(expression)
        raise ExecutionError, "Invalid timer cycle" unless cron
        return cron.next_time(after).to_t
      end

      match = %r{\AR(\d*)/(?:(.*?)/)?(P[^/]+)\z}.match(expression)
      raise ExecutionError, "Invalid repeating interval" unless match
      count = match[1].presence&.to_i
      duration = ActiveSupport::Duration.parse(match[3])
      unless duration.value.positive? && duration.parts.values.none?(&:negative?)
        raise ExecutionError, "A repeating interval must be positive"
      end
      return if count && occurrence >= count
      return after + duration unless match[2]

      # An anchored schedule must keep its phase across delayed jobs. Use
      # calendar arithmetic for months and years and skip missed occurrences.
      anchor = (Time.zone || Time).iso8601(match[2])
      # After a delivery the current tick has already been consumed, even
      # when earlier ticks were skipped before the subscription was created.
      index = (occurrence..).bsearch do |candidate|
        deadline = anchor + duration * candidate
        deadline > after || (occurrence.zero? && deadline == after)
      end
      anchor + duration * index unless count && index >= count
    end
  end
end
