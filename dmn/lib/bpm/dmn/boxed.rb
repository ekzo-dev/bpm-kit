# frozen_string_literal: true

module BPM::DMN
  # Each call closes over its own evaluation scope. A compiled function can be
  # reused across instances of the same model without sharing caller data.
  class Callable < BPM::FEEL::Function
    def initialize(params, parameter_types: nil, &execute)
      @parameter_types = parameter_types
      @params = params.freeze
      @execute = execute
    end

    def call(*args)
      raise EvaluationError, "Expected #{arity} arguments, received #{args.size}" unless arity == args.size
      @execute.call(params.zip(args).to_h)
    end

    def call_named(args)
      named = args.transform_keys(&:to_s)
      unless named.size == arity && (params - named.keys).empty?
        raise EvaluationError, "Expected parameters #{params.inspect}, received #{named.keys.inspect}"
      end
      @execute.call(named)
    end

    def calls_parameter?(_name) = true
  end

  module Boxed
    Typed = Data.define(:logic, :reference, :types) do
      def evaluate(scope)
        types.coerce_result(logic.evaluate(scope), reference, "expression")
      end
    end

    Context = Data.define(:entries, :types) do
      def evaluate(scope)
        local = BPM::FEEL::RootScope.build(scope).merge({})
        result = {}
        entries.each do |variable, expression|
          value = expression.evaluate(local)
          return value unless variable

          result[variable.name] = types.coerce(value, variable.type_ref, variable.name)
          local.define(variable.name, result[variable.name])
        end
        result
      end
    end

    List = Data.define(:entries) do
      def evaluate(scope) = entries.map { |entry| entry.evaluate(scope) }
    end

    Relation = Data.define(:columns, :rows, :types) do
      def evaluate(scope)
        rows.map do |row|
          columns.zip(row).to_h do |column, cell|
            [column.name, types.coerce(cell.evaluate(scope), column.type_ref, column.name)]
          end
        end
      end
    end

    Function = Data.define(:parameters, :body, :types) do
      def evaluate(scope)
        Callable.new(parameters.map(&:name), parameter_types: parameters.map(&:type_ref)) do |args|
          bindings = parameters.to_h do |param|
            [param.name, types.coerce(args.fetch(param.name), param.type_ref, param.name)]
          end
          body.evaluate(scope.merge(bindings))
        end
      end
    end

    Invocation = Data.define(:callee, :bindings, :builtin) do
      def evaluate(scope)
        fn = if builtin && !scope.key?(builtin)
          BPM::FEEL::RootScope.function(builtin, callee.version, callee.language)
        else
          callee.evaluate(scope)
        end
        raise EvaluationError, "Invocation requires a function" unless BPM::FEEL::Types.function?(fn)

        arguments = bindings.transform_values { |entry| entry.evaluate(scope) }
        if fn.is_a?(BPM::FEEL::Builtins::AliasedBuiltin)
          args = fn.bind_named(arguments)
          raise EvaluationError, "No matching signature for #{builtin}" unless args
          return fn.call(*args)
        end
        return fn.call_named(arguments) if fn.respond_to?(:call_named)

        params = fn.parameters.map { |_kind, key| key.to_s.tr("_", " ") }
        unless (arguments.keys - params).empty?
          raise EvaluationError, "Unknown named parameters for #{builtin}"
        end
        count = params.rindex { |key| arguments.key?(key) }
        fn.call(*params.take(count ? count + 1 : 0).map { |key| arguments[key] })
      rescue ArgumentError => error
        raise EvaluationError, error.message
      end
    end

    Conditional = Data.define(:predicate, :positive, :negative) do
      def evaluate(scope)
        case predicate.evaluate(scope)
        when true then positive.evaluate(scope)
        when false then negative.evaluate(scope)
        else raise EvaluationError, "Condition must be boolean"
        end
      end
    end

    Iteration = Data.define(:kind, :source, :iterator, :body, :item_type, :types, :needs_partial) do
      def evaluate(scope)
        items = source.evaluate(scope)
        return nil if items.nil?
        items = [items] unless items.is_a?(Array)
        items = items.map { |item| types.coerce(item, item_type, iterator) } if item_type
        local = BPM::FEEL::RootScope.build(scope)
        case kind
        when "for"
          items.each_with_object([]) do |item, result|
            bindings = { iterator => item }
            bindings["partial"] = result.dup if needs_partial
            result << body.evaluate(local.merge(bindings))
          end
        when "filter"
          items.select do |item|
            fields = item.is_a?(Hash) ? item : {}
            keep = body.evaluate(local.merge(fields).merge("item" => item))
            raise EvaluationError, "Filter predicate must be boolean" unless [true, false].include?(keep)
            keep
          end
        else
          found = kind == "some"
          items.each do |item|
            truth = body.evaluate(local.merge(iterator => item))
            return found if truth == found
            raise EvaluationError, "Quantifier predicate must be boolean" unless truth == !found
          end
          !found
        end
      end
    end
  end
end
