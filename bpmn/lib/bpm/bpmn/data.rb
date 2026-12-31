# frozen_string_literal: true

module BPM::BPMN
  IOSet = Data.define(:items, :required) do
    def available?(values) = required.all? { |item| values.key?(item.variable_name) }
  end

  class DataItem < Element
    attr_accessor :kind, :reference, :target, :collection, :item_subject_ref, :item_type

    def resolve_type(definitions)
      return unless item_subject_ref
      @item_type = definitions.item_definition_by_id(item_subject_ref)
      invalid!("Unknown item definition #{item_subject_ref.inspect}") unless item_type
      item_type.validate_type!
    end

    def convert(value)
      return value unless item_type || collection
      return value if value.nil?
      if collection || item_type&.collection
        raise ExecutionError, "Expected collection for #{id}" unless value.is_a?(Array)
        return item_type ? value.map { |entry| item_type.convert(entry) } : value
      end
      item_type.convert(value)
    end

    def variable_name = target ? target.variable_name : (name.presence || id)

    def available?(execution)
      return target.available?(execution) if target
      kind == "dataStore" || execution.scope_variables.key?(variable_name)
    end

    def read(execution)
      return convert(target.read(execution)) if target
      return convert(execution.context.registry.stores.fetch(id).read(execution)) if kind == "dataStore"
      convert(execution.scope_variables[variable_name])
    end

    def write(execution, value)
      value = convert(value)
      return target.write(execution, value) if target
      return execution.context.registry.stores.fetch(id).write(execution, value) if kind == "dataStore"
      execution.write_output(variable_name, value)
    end
  end

  class DataAssociation < Element
    attr_accessor :sources, :target, :transformation, :assignments

    def value(execution)
      result = if transformation
        execution.evaluate_expression(transformation)
      elsif sources.one?
        sources.first.read(execution).deep_dup
      end
      assignments&.each do |expression, path|
        parts = path.dup
        parts.shift if [target.id, target.variable_name].include?(parts.first)
        field = execution.evaluate_expression(expression)
        if parts.empty?
          result = field
          next
        end
        result = {} if result.nil?
        cursor = result
        parts.each_with_index do |key, index|
          raise ExecutionError, "Expected object at assignment #{key}" unless cursor.is_a?(Hash)
          if index == parts.size - 1
            cursor[key] = field
          else
            cursor = cursor[key] ||= {}
          end
        end
      end
      target.convert(result)
    end
  end

  class Operation < Element
    attr_accessor :contract, :input_ref, :output_ref, :input, :output, :error_refs, :implementation_ref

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
