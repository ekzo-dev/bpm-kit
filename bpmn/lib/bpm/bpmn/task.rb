# frozen_string_literal: true

module BPM::BPMN
  class Task < Activity
    def is_automated? = false
    def is_manual? = !is_automated?
    def execute(execution) = execution.wait
    def signal(execution) = leave(execution)
  end

  class ManualTask < Task
    def execute(execution) = leave(execution)
  end

  class ReceiveTask < Task
    attr_accessor :message_ref, :message, :instantiate

    def execute(execution)
      return leave(execution) if instantiate && execution.parent.start_event_id == id
      super
    end
  end

  class SendTask < Task
    attr_accessor :message_ref, :message

    def execute(execution)
      unless execution.context.registry.message_publisher&.call(execution, message)
        raise ExecutionError, "No message publisher accepted send task #{id.inspect}"
      end
      leave(execution)
    end
  end

  class UserTask < Task; end

  class ServiceTask < Task
    attr_accessor :implementation

    def is_automated? = true
    def task_type = (implementation.type if implementation.respond_to?(:type))
    def task_retries = (implementation.retries if implementation.respond_to?(:retries))
    def headers = extensions[:headers]

    def run(execution)
      raise ExecutionError, "No executor for task #{id.inspect}" unless implementation
      implementation.run(execution)
    end
  end

  class ScriptTask < ServiceTask
    def script = implementation&.expression
    def result_variable = implementation&.result_variable
  end

  class BusinessRuleTask < ServiceTask
    def decision_id = implementation&.decision_id
    def result_variable = implementation&.result_variable
  end
end
