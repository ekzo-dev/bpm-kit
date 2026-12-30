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

    def output_value(outputs, variables)
      if outputs.one? && outputs.first.name.blank?
        entry = output_entries.first
        return entry.evaluate(variables) if entry.text.present?
        return nil
      end

      values = ActiveSupport::HashWithIndifferentAccess.new
      output_entries.each_with_index do |entry, index|
        next if entry.text.blank?

        path = outputs[index].name.split(".")
        leaf = path.pop
        target = path.reduce(values) do |scope, key|
          scope[key] = {} unless scope.key?(key)
          raise EvaluationError, "Conflicting output path #{outputs[index].name.inspect}" unless scope[key].is_a?(Hash)
          scope[key]
        end
        raise EvaluationError, "Conflicting output path #{outputs[index].name.inspect}" if target.key?(leaf)

        target[leaf] = entry.evaluate(variables)
      end
      values
    end
  end
end
