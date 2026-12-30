# frozen_string_literal: true

module BPM::DMN
  Variable = Data.define(:id, :name, :type_ref)
  InputData = Data.define(:id, :name, :variable)
  Input = Data.define(:id, :label, :input_expression, :input_values)
  Output = Data.define(:id, :label, :name, :type_ref)
  InformationRequirement = Data.define(:id, :required_input_id, :required_decision_id)

  Decision = Data.define(:id, :name, :decision_table, :variable, :literal_expression,
    :information_requirements, :extensions) do
    def required_decision_ids
      information_requirements.filter_map(&:required_decision_id)
    end

    def evaluate(variables = {})
      if literal_expression
        value = literal_expression.evaluate(variables)
        variable ? { variable.name => value } : value
      else
        decision_table.evaluate(variables)
      end
    end
  end
end
