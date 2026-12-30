# frozen_string_literal: true

module BPM::FEEL
  module Builtins
    #
    # The built-in functions that may return null for valid, non-null
    # arguments (e.g. `max([])`, `get value(context, "absent")`, `sqrt(-1)`).
    # Any other built-in function that returns null for non-null arguments
    # couldn't use them (see FEEL::Diagnostics). Each check returns nil if
    # the arguments are valid, otherwise [reason, problem].
    #
    module NullResults
      module_function

      def items(args)
        ListSupport.varargs(args) || []
      end

      def comparable_items(*args)
        return [:arguments, "a list or at least one item is required"] if args.empty?
        return if items(args).empty?

        # A nonempty min/max only returns null when the items cannot be compared.
        [:invalid_argument, "the items can't be compared"]
      end

      def number_items(*args)
        return [:arguments, "a list or at least one item is required"] if args.empty?

        ListSupport.numbers?(items(args)) ? nil : [:invalid_argument, "the items must be numbers"]
      end

      def number(value, *)
        Numbers.number?(value) ? nil : [:invalid_argument, "a number is expected"]
      end
    end

    NULL_RESULTS = {
      "get value" => ->(context = nil, key = nil, *) {
        next [:invalid_argument, "a context is expected"] unless ContextSupport.context?(context)

        ContextSupport.key_path(key) ? nil : [:invalid_argument, "a key or a list of keys is expected"]
      },
      "min" => NullResults.method(:comparable_items),
      "max" => NullResults.method(:comparable_items),
      "sum" => NullResults.method(:number_items),
      "product" => NullResults.method(:number_items),
      "mean" => NullResults.method(:number_items),
      "median" => NullResults.method(:number_items),
      "stddev" => NullResults.method(:number_items),
      "sqrt" => NullResults.method(:number),
      "log" => ->(value, *) {
        [:invalid_argument, "a positive number is expected"] unless Numbers.number?(value) && value.positive?
      },
      "modulo" => ->(dividend = nil, divisor = nil, *) {
        next [:division_by_zero, "division by zero"] if Numbers.number?(dividend) && Numbers.number?(divisor) && divisor.zero?

        [:invalid_argument, "numbers are expected"]
      },
      "string" => ->(*) {},
    }.freeze
  end
end
