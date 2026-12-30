# frozen_string_literal: true

module BPM::DMN
  Variable = Data.define(:id, :name, :type_ref)
  InputData = Data.define(:id, :name, :variable)
  Input = Data.define(:id, :label, :input_expression, :input_values, :type_ref)
  class Output < Data.define(:id, :label, :name, :type_ref, :domain, :priorities, :default)
    def initialize(id:, label:, name:, type_ref:, domain: nil, priorities: [], default: nil)
      super
    end

    def value(result)
      name.blank? ? result : result.dig(*name.split("."))
    end
  end

  Import = Data.define(:name, :model)
  Knowledge = Data.define(:id, :name, :variable, :logic, :knowledge)
  DecisionService = Data.define(:id, :name, :variable, :inputs, :outputs, :encapsulated)
  Reference = Data.define(:kind, :namespace, :id)
  InformationRequirement = Data.define(:id, :reference) do
    def required_input_id
      reference.id if reference.kind == :input
    end

    def required_decision_id
      reference.id if reference.kind == :decision
    end
  end

  Decision = Data.define(:id, :name, :logic, :variable, :information_requirements, :knowledge, :extensions, :types) do
    def decision_table
      entry = logic.is_a?(Boxed::Typed) ? logic.logic : logic
      entry if entry.is_a?(DecisionTable)
    end

    def literal_expression
      entry = logic.is_a?(Boxed::Typed) ? logic.logic : logic
      entry if entry.is_a?(BPM::FEEL::LiteralExpression)
    end

    def required_decision_ids
      information_requirements.filter_map(&:required_decision_id)
    end

    def result(variables)
      raise EvaluationError, "Decision #{name.inspect} has no logic" unless logic

      value = logic.evaluate(variables)
      types.coerce_result(value, variable&.type_ref, name)
    end

    def evaluate(variables = {})
      present(result(variables))
    end

    def present(value)
      literal_expression && variable ? { variable.name => value } : value
    end
  end
end
