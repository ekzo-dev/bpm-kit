# frozen_string_literal: true

module BPM::FEEL
  module Builtins
    # Match the parameter names of the selected signature, including in
    # boxed DMN invocations. An omitted last parameter differs from null.
    class OverloadedBuiltin < AliasedBuiltin
      def initialize(*signatures, &implementation)
        @signatures = signatures.to_h { |names| [names.length, names.freeze] }.freeze
        super(signatures.last, &implementation)
      end

      def accepts_arity?(count) = @signatures.key?(count)

      def call(*args)
        super if accepts_arity?(args.length)
      end

      def bind_named(named_args)
        args = named_args.transform_keys { |key| key.to_s.gsub(/\s+/, " ") }
        names = @signatures[args.size]
        args.values_at(*names) if names && (names - args.keys).empty?
      end
    end

    # These signatures are available from DMN 1.6. Earlier models retain
    # their original function table, even when they share a process.
    DMN16 = {
      "number" => ->(from, grouping_separator = StringHelpers::ABSENT, decimal_separator = nil) {
        if grouping_separator.equal?(StringHelpers::ABSENT)
          next from if Numbers.number?(from)
          grouping_separator = nil
        end
        CONVERSION[:number].call(from, grouping_separator, decimal_separator)
      },
      "round up" => ->(n, scale = 0) { NUMERIC[:"round up"].call(n, scale) },
      "round down" => ->(n, scale = 0) { NUMERIC[:"round down"].call(n, scale) },
      "round half up" => ->(n, scale = 0) { NUMERIC[:"round half up"].call(n, scale) },
      "round half down" => ->(n, scale = 0) { NUMERIC[:"round half down"].call(n, scale) },
      "time" => OverloadedBuiltin.new(%w[from], %w[hour minute second], %w[hour minute second offset]) do |*args|
        # Table 73, note 2 applies integer conversion to numeric components.
        # Parsing a time string still preserves fractional seconds.
        args[2] = args[2].to_i if Numbers.number?(args[2])
        TemporalFunctions.time(*args)
      end,
      "date and time" => OverloadedBuiltin.new(%w[from], %w[date time], %w[date time timezone]) do |*args|
        if args.length == 3
          TemporalFunctions.date_time_with_zone(*args)
        else
          TemporalFunctions.date_and_time(*args)
        end
      end
    }.freeze
  end
end
