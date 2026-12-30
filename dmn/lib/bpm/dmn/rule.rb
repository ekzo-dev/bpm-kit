# frozen_string_literal: true

module BPM::DMN
  class Rule
    attr_reader :id, :input_entries, :output_entries, :description

    def initialize(id:, input_entries:, output_entries:, description: nil)
      @id, @description = id, description
      @input_entries, @output_entries = input_entries.freeze, output_entries.freeze
      freeze
    end

    def matches?(values, variables)
      input_entries.each_with_index.all? { |entry, i| entry.test(values[i], variables) }
    end

    def output_value(outputs, variables, types = nil)
      Rule.render(outputs, output_entries, variables, types)
    end

    def self.render(outputs, entries, variables, types)
      values = ActiveSupport::HashWithIndifferentAccess.new
      entries.each_with_index do |entry, index|
        next if entry.nil? || entry.text.blank?
        output = outputs[index]
        value = entry.evaluate(variables)
        value = types.coerce(value, output.type_ref, output.name || output.id) if types
        if output.domain && !output.domain.test(value, variables)
          raise EvaluationError, "Value outside output domain for #{output.name || output.id}"
        end
        return value if output.name.blank?

        path = output.name.split(".")
        leaf = path.pop
        target = path.reduce(values) do |scope, key|
          scope[key] = {} unless scope.key?(key)
          raise EvaluationError, "Conflicting output path #{outputs[index].name.inspect}" unless scope[key].is_a?(Hash)
          scope[key]
        end
        raise EvaluationError, "Conflicting output path #{outputs[index].name.inspect}" if target.key?(leaf)

        target[leaf] = value
      end
      outputs.first.name.blank? ? nil : values
    end
  end
end
