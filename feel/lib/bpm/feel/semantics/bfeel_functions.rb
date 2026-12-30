# frozen_string_literal: true

module BPM::FEEL
  module Semantics
    module BFEEL
      # DMN 1.6 §§11.2–11.8. Each fallback has the function's return type.
      # Keep missing data (e.g. get value) and application functions intact.
      RETURNS = {
        boolean: %w[not is contains matches odd even and or all any before after meets overlaps finishes
          includes during starts coincides] + ["starts with", "ends with", "list contains", "met by",
          "overlaps before", "overlaps after", "finished by", "started by"],
        number: %w[number decimal floor ceiling abs modulo sqrt log exp count sum product mean median stddev] +
          ["round up", "round down", "round half up", "round half down", "string length", "day of year", "week of year"],
        string: %w[string substring replace] + ["substring before", "substring after", "upper case", "lower case",
          "string join", "day of week", "month of year"],
        list: %w[split mode sublist append concatenate remove reverse union flatten sort] +
          ["insert before", "list replace", "index of", "distinct values", "get entries"],
        context: ["context", "context put", "context merge"],
        date: %w[date today], time: %w[time], date_time: ["date and time", "now"],
        duration: ["duration", "years and months duration"], range: ["range"]
      }.transform_values(&:freeze).freeze
      FILTER_NUMBERS = %w[sum mean median product stddev mode].freeze

      def self.fallback(type)
        case type
        when :boolean then false
        when :number then 0
        when :string then +""
        when :list then []
        when :context then {}
        when :date then Temporal.date(1970, 1, 1)
        when :time then ZonedTime.new(LocalTime.new(0, 0, 0), 0)
        when :date_time then Time.utc(1970)
        when :duration then Temporal.years_months_duration(0)
        when :range then BPM::FEEL::Range.build(0, 0, false, false)
        end
      end

      # A callable keeps its semantics when passed to another function, used
      # in a boxed invocation or exposed via LiteralExpression#functions.
      class Builtin < Builtins::AliasedBuiltin
        def initialize(name, function, type)
          @name, @function, @type = name, function, type
          @filter_numbers = FILTER_NUMBERS.include?(name)
          if function.is_a?(Function)
            super(function.params)
          else
            @parameters = function.parameters
            @required, @maximum = Node.arity_range(function)
            super(@parameters.map { |_kind, key| key.to_s.tr("_", " ") }.freeze)
          end
          freeze
        end

        def accepts_arity?(count)
          return @function.accepts_arity?(count) unless @parameters

          count >= @required && (!@maximum || count <= @maximum)
        end

        def bind_named(named_args)
          return @function.bind_named(named_args) unless @parameters

          args = Node.bind_named(@parameters, named_args)
          args if args && accepts_arity?(args.length)
        end

        def call(*args) = call_at(nil, *args)

        def call_at(node, *args)
          filtered = false
          if @filter_numbers
            list = Builtins::ListSupport.varargs(args)
            if list && !Builtins::ListSupport.numbers?(list)
              warn_fallback(node) { "Ignored non-numeric items in '#{@name}'" }
              args = [list.select { |item| Numbers.number?(item) }]
              filtered = true
            end
          end
          value = invoke(args)
          return value unless value.nil?

          warn_fallback(node) { "Function '#{@name}' used the B-FEEL #{@type} default" } unless filtered
          BFEEL.fallback(@type)
        end

        private

        def invoke(args)
          @function.call(*args)
        rescue ArgumentError, TypeError, RangeError, ZeroDivisionError, RegexpError, Math::DomainError
          nil
        end

        def warn_fallback(node, &message)
          Diagnostics.report(node, :invalid_argument, raise_error: false, &message) if Diagnostics.enabled
        end
      end

      FUNCTIONS = RETURNS.each_with_object({}) do |(type, names), functions|
        names.each do |name|
          function = LiteralExpression.standard_builtin_functions.fetch(name)
          functions[name] = Builtin.new(name, function, type)
        end
      end.freeze
    end
  end
end
