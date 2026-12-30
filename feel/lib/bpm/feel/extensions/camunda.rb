# frozen_string_literal: true

require "bpm/feel"
require "securerandom"

module BPM::FEEL
  module Extensions
    # Loading the set does not enable it. Applications opt in with config.use.
    module Camunda
      FUNCTIONS = {
        "is defined": ->(value) {
          !value.nil?
        },
        "get or else": ->(value, default) {
          value.nil? ? default : value
        },
        "assert": ->(value, condition, cause = nil) {
          return value if condition == true

          Diagnostics.report(nil, :assertion) { cause.is_a?(String) ? cause : "The condition is not fulfilled" }
        },
        "extract": ->(input, pattern) {
          return unless Builtins::StringHelpers.string?(input)

          regexp = Builtins::StringHelpers.regexp(pattern)
          regexp && Builtins::StringHelpers.each_match(input, regexp).map { |match| match[0] }
        },
        "trim": ->(string) {
          return unless Builtins::StringHelpers.string?(string)

          # Like Java's String#trim: removes leading and trailing characters <= U+0020.
          string.sub(/\A[\u0000- ]+/, "").sub(/[\u0000- ]+\z/, "")
        },
        # Kept for compatibility with earlier versions of this gem.
        "strip": ->(string) {
          return unless Builtins::StringHelpers.string?(string)

          string.strip
        },
        "uuid": -> {
          SecureRandom.respond_to?(:uuid_v7) ? SecureRandom.uuid_v7 : SecureRandom.uuid
        },
        "to base64": ->(value) {
          return unless Builtins::StringHelpers.string?(value)

          [value.encode("UTF-8")].pack("m0")
        },
        "from base64": ->(value) do
          return unless Builtins::StringHelpers.string?(value)

          padded = value.length % 4 == 0 ? value : value + "=" * (4 - value.length % 4)
          padded.unpack1("m0").force_encoding("UTF-8").scrub
        rescue ArgumentError
          nil
        end,
        "is blank": ->(string) {
          return unless Builtins::StringHelpers.string?(string)

          string.match?(/\A[[:space:]]*\z/)
        },
        "random number": -> {
          rand
        },
        "is empty": ->(list) {
          return unless list.is_a?(Array)
          list.empty?
        },
        "partition": ->(list, size) {
          return unless list.is_a?(Array) && size.is_a?(Numeric) && size.to_i > 0
          list.each_slice(size.to_i).to_a
        },
        "from json": ->(json) {
          return unless json.is_a?(String)
          begin
            JSON.parse(json, decimal_class: BigDecimal)
          rescue JSON::ParserError
            nil
          end
        },
        "to json": ->(value) {
          begin
            Builtins::ConversionFormat.generate_json(Builtins::ConversionFormat.to_json_value(value))
          rescue JSON::GeneratorError, TypeError
            nil
          end
        },
        "last day of month": ->(date) {
          Builtins::TemporalFunctions.with_date(date) { |d| Temporal.date(d.year, d.month, -1) }
        },
        "duplicate values": ->(list) {
          return unless list.is_a?(Array)
          Builtins::ListSupport.distinct(list).select do |value|
            list.count { |item| Builtins::ListSupport.feel_equal(item, value) } > 1
          end
        },
        "put": Builtins::CONTEXT[:"context put"],
        "put all": Builtins::CONTEXT[:"context merge"]
      }.freeze

      OPTIONS = {
        "is defined": { accepts_missing: true },
        "get or else": { accepts_missing: true, nullable: true },
        "assert": { nullable: true },
        "from json": { nullable: ->(json) { json.is_a?(String) && json.strip == "null" } }
      }.freeze

      def self.register(registry)
        FUNCTIONS.each do |name, implementation|
          registry.function(name, implementation, **OPTIONS.fetch(name, {}))
        end
      end
    end
  end
end
