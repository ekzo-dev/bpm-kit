# frozen_string_literal: true

module BPM::DMN
  DecisionTable = Data.define(:id, :hit_policy, :inputs, :outputs, :rules, :aggregation, :types) do
    def evaluate(variables = {})
      values = inputs.map do |input|
        value = types.coerce(input.input_expression.evaluate(variables), input.type_ref, input.label || input.id)
        if input.input_values && !input.input_values.test(value, variables)
          raise EvaluationError, "Value outside input domain for #{input.label || input.id}"
        end
        value
      end
      matches = []
      rules.each do |rule|
        next unless rule.matches?(values, variables)
        raise EvaluationError, "Multiple matching rules in UNIQUE table #{id.inspect}" if hit_policy == :unique && !matches.empty?

        output = rule.output_value(outputs, variables, types)
        return output if hit_policy == :first
        if hit_policy == :any && !matches.empty? && matches.first != output
          raise EvaluationError, "Different outputs in ANY table #{id.inspect}"
        end
        matches << output
      end

      if matches.empty?
        return unless outputs.any?(&:default)
        return Rule.render(outputs, outputs.map(&:default), variables, types)
      end

      case hit_policy
      when :unique, :any then matches.first
      when :priority then matches.min_by { |result| priority(result) }
      when :output_order
        matches.each_with_index.sort_by { |result, index| [priority(result), index] }.map(&:first)
      when :collect then aggregation ? aggregate(matches) : matches
      when :rule_order then matches
      end
    end

    private

    def priority(result)
      outputs.filter_map do |output|
        next if output.priorities.empty?
        output.priorities.index(output.value(result)) ||
          raise(EvaluationError, "Output outside priority list of #{output.name || output.id}")
      end
    end

    def aggregate(matches)
      numbers = matches.map { |result| outputs.first.value(result) }
      return numbers.size if aggregation == "COUNT"
      unless numbers.all? { |number| number.is_a?(Numeric) }
        raise EvaluationError, "#{aggregation} requires numeric outputs"
      end
      case aggregation
      when "SUM" then numbers.sum
      when "MIN" then numbers.min
      when "MAX" then numbers.max
      end
    end
  end
end
