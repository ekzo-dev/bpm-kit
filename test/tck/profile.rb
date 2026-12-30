# frozen_string_literal: true

require_relative "values"

module BPM::TCK
  # The normal profile checks observable values. The diagnostic profile also
  # requires a domain exception when an error was requested. Keep both local
  # to the evaluator so neither runner has to change global FEEL settings.
  class Profile
    include Values
    attr_reader :name, :feel_options

    def initialize(name, strict)
      @name = name
      @feel_options = { strict: strict, strict_null_arguments: strict }.freeze
      freeze
    end

    VALUES = new("values", false)
    DIAGNOSTIC = new("diagnostic", true)

    def self.fetch(name)
      case name
      when VALUES.name then VALUES
      when DIAGNOSTIC.name then DIAGNOSTIC
      else raise ArgumentError, "Unknown TCK_PROFILE #{name.inspect}. Choose values or diagnostic"
      end
    end

    def diagnostic? = feel_options.fetch(:strict)

    def report_dir(root, filtered: false)
      dir = diagnostic? ? File.join(root, name) : root
      filtered ? File.join(dir, "filtered") : dir
    end

    def compare(node)
      flag = node["errorResult"]
      raise "Invalid errorResult #{flag.inspect}" unless [nil, "true", "1", "false", "0"].include?(flag)
      error_expected = %w[true 1].include?(flag)
      entry = nodes(node, "expected").first
      raise "Missing expected value for #{node['name']}" unless entry || error_expected
      expected = value(entry) if entry
      begin
        actual = yield
      rescue BPM::FEEL::EvaluationError => error
        return if error_expected && expected.nil?
        return ["evaluation_error", error.message]
      end

      if error_expected
        return if !diagnostic? && entry && expected.nil? && actual.nil?

        return ["missing_error", "expected an evaluation error, got #{actual.inspect[0, 160]}"]
      end
      return if same?(expected, actual)

      ["value", "expected #{expected.inspect[0, 160]}, got #{actual.inspect[0, 160]}"]
    end
  end
end
