# frozen_string_literal: true

module BPM::DMN
  DecisionTable = Data.define(:id, :hit_policy, :inputs, :outputs, :rules) do
    def evaluate(variables = {})
      values = inputs.map do |input|
        value = input.input_expression.evaluate(variables)
        if input.input_values && !input.input_values.test(value, variables)
          raise EvaluationError, "Value outside input domain for #{input.label || input.id}"
        end
        value
      end
      matches = []
      rules.each do |rule|
        next unless rule.matches?(values, variables)
        raise EvaluationError, "Multiple matching rules in UNIQUE table #{id.inspect}" if hit_policy == :unique && !matches.empty?

        output = rule.output_value(outputs, variables)
        return output if hit_policy == :first
        if hit_policy == :any && !matches.empty? && matches.first != output
          raise EvaluationError, "Different outputs in ANY table #{id.inspect}"
        end
        matches << output
      end
      return if matches.empty?

      %i[unique any].include?(hit_policy) ? matches.first : matches
    end
  end
end
