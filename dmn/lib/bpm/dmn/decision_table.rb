# frozen_string_literal: true

module BPM::DMN
  DecisionTable = Data.define(:id, :hit_policy, :inputs, :outputs, :rules, :aggregation, :types, :language) do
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
        if hit_policy == :any && !matches.empty? && !Types::VALUES.feel_equal(matches.first, output)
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
        value = output.value(result)
        output.priorities.index { |candidate| Types::VALUES.feel_equal(candidate, value) } ||
          raise(EvaluationError, "Output outside priority list of #{output.name || output.id}")
      end
    end

    def aggregate(matches)
      return matches.size if aggregation == "COUNT"

      # Aggregations use standard FEEL functions even if an application binds
      # the same name to a custom function in an expression.
      values = matches.map { |result| outputs.first.value(result) }
      # DMN 1.6 §11.3 specifies the model language for C+ even when
      # individual output entries use another expression language.
      if aggregation == "SUM" && language == :bfeel
        return BPM::FEEL::Semantics::BFEEL::FUNCTIONS.fetch("sum").call(values)
      end
      result = BPM::FEEL::Builtins::LIST.fetch(aggregation.downcase.to_sym).call(values)
      return result unless result.nil?

      requirement = aggregation == "SUM" ? "numeric" : "comparable"
      raise EvaluationError, "#{aggregation} requires #{requirement} outputs"
    end
  end
end
