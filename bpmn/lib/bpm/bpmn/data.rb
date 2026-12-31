# frozen_string_literal: true

module BPM::BPMN
  IOSet = Data.define(:items, :required) do
    def available?(values) = required.all? { |item| values.key?(item.variable_name) }
  end

  class DataItem < Element
    attr_accessor :kind, :reference, :target, :collection, :item_subject_ref

    def variable_name = target ? target.variable_name : (name.presence || id)

    def available?(execution)
      return target.available?(execution) if target
      kind == "dataStore" || execution.scope_variables.key?(variable_name)
    end

    def read(execution)
      return target.read(execution) if target
      return execution.context.registry.stores.fetch(id).read(execution) if kind == "dataStore"
      execution.scope_variables[variable_name]
    end

    def write(execution, value)
      return target.write(execution, value) if target
      return execution.context.registry.stores.fetch(id).write(execution, value) if kind == "dataStore"
      execution.write_output(variable_name, value)
    end
  end

  class DataAssociation < Element
    attr_accessor :sources, :target, :transformation

    def value(execution)
      return execution.evaluate_expression(transformation) if transformation
      sources.first.read(execution).deep_dup
    end
  end

  class Operation < Element
    attr_accessor :input_ref, :output_ref, :input, :output, :error_refs, :implementation_ref

    def resolve(definitions)
      @input = definitions.message_by_id(input_ref)
      @output = definitions.message_by_id(output_ref) if output_ref
      invalid!("Unknown operation message") if !input || (output_ref && !output)
      error_refs.each { |ref| invalid!("Unknown error #{ref.inspect}") unless definitions.error_by_id(ref) }
    end
  end

  class Interface < Element
    attr_accessor :operations, :implementation_ref
  end

  OperationBinding = Data.define(:type) do
    def run(execution)
      service = execution.context.registry.services[type]
      raise ExecutionError, "No service registered for #{type.inspect}" unless service
      service.call(execution.scope_variables, execution.step.headers || {})
    end
  end

  class Variable < Element
    attr_accessor :variable_name
    def evaluate(variables) = variables[variable_name]
  end
end
