# frozen_string_literal: true

require_relative "bfeel_functions"

module BPM::FEEL
  module Semantics
    module BFEEL
      # Incompatible comparisons are false, so != (which negates equality)
      # is true. Both evaluation paths use the same comparison primitives.
      module Predicate
        def not_comparable(left, right)
          failure(:type_mismatch, raise_error: false) do
            "Incompatible operands #{describe(left)} and #{describe(right)} in B-FEEL comparison"
          end
          false
        end

        def boolean_expected(value)
          failure(null_or_mismatch(value), raise_error: false) { "Expected a boolean but found #{describe(value)}" }
          false
        end
      end

      class Comparison < BPM::FEEL::Comparison
        include Predicate
      end

      class Between < BPM::FEEL::Between
        include Predicate
      end

      class Interval < BPM::FEEL::Interval
        include Predicate
      end

      class UnaryComparison < BPM::FEEL::UnaryComparison
        include Predicate
      end

      class ExpressionUnaryTest < BPM::FEEL::ExpressionUnaryTest
        include Predicate
      end

      module Logical
        include Predicate

        def eval(context = {})
          combine(operands) { |operand| boolean(operand.eval(context)) }
        end

        private

        def compile
          steps = operands.map(&:compiled)
          ->(scope) { combine(steps) { |step| boolean(step.call(scope)) } }
        end

        def boolean(value)
          value == true || value == false ? value : boolean_expected(value)
        end
      end

      class Conjunction < BPM::FEEL::Conjunction
        include Logical
        def combine(items, &test) = items.all?(&test)
      end

      class Disjunction < BPM::FEEL::Disjunction
        include Logical
        def combine(items, &test) = items.any?(&test)
      end

      # Apply §§11.9–11.11 after trying the normal FEEL operators,
      # including date arithmetic.
      module Coercion
        def number(value)
          Builtins::DMN16.fetch("number").call(value) || 0
        end

        def string(value)
          Builtins::CONVERSION.fetch(:string).call(value) || ""
        end

        def conversion(operator, left, right)
          reason = left.nil? || right.nil? ? :null_operand : :type_mismatch
          failure(reason, raise_error: false) do
            "B-FEEL converted operands of #{describe(left)} #{operator} #{describe(right)}"
          end
        end
      end

      class Addition < BPM::FEEL::Addition
        include Coercion

        def add(left, right)
          super || convert("+", left, right)
        end

        def subtract(left, right)
          super || convert("-", left, right)
        end

        private

        def convert(operator, left, right)
          if String === left || String === right
            conversion(operator, left, right)
            return operator == "+" ? string(left) + string(right) : ""
          end
          if Numbers.number?(left) || Numbers.number?(right)
            conversion(operator, left, right)
            return operator == "+" ? number(left) + number(right) : number(left) - number(right)
          end
          return unless temporal_operand?(left, right)

          conversion(operator, left, right)
          # Strings and numbers took precedence above. An incompatible
          # operand now contributes a zero duration in the matching unit.
          if Temporal.temporal?(left)
            right = zero_duration(left)
          else
            left = zero_duration(right)
          end
          operator == "+" ? temporal_add(left, right) : temporal_subtract(left, right)
        end

        def zero_duration(value)
          if Temporal.days_time_duration?(value) || Temporal.time?(value)
            Temporal.days_time_duration(0)
          else
            Temporal.years_months_duration(0)
          end
        end
      end

      class Multiplication < BPM::FEEL::Multiplication
        include Coercion

        def multiply(left, right)
          result = super
          return result unless result.nil?

          return unless convertible?(left, right)

          conversion("*", left, right)
          return super(left, number(right)) if Temporal.duration?(left)
          return super(number(left), right) if Temporal.duration?(right)

          super(number(left), number(right))
        end

        def divide(left, right)
          result = super
          return result unless result.nil?

          return unless convertible?(left, right)

          if zero?(right)
            failure(:division_by_zero, raise_error: false) { "B-FEEL division by zero" }
          else
            conversion("/", left, right)
            result = super(Temporal.duration?(left) ? left : number(left), number(right))
            return result unless result.nil?
          end
          return 0 unless Temporal.duration?(left) && !Temporal.duration?(right)

          Temporal.multiply(left, 0)
        end

        private

        def convertible?(left, right)
          Numbers.number?(left) || Numbers.number?(right) || Temporal.duration?(left) || Temporal.duration?(right)
        end
      end

      class Exponentiation < BPM::FEEL::Exponentiation
        include Coercion

        def eval(context = {})
          exponents.inject(head.eval(context)) do |base, operand|
            exponent = operand.eval(context)
            conversion("**", base, exponent) unless Numbers.number?(base) && Numbers.number?(exponent)
            power(number(base), number(exponent))
          end
        end

        private

        def power(base, exponent)
          result = base**exponent
          return result if result.real? && result.finite?

          invalid_power
        rescue ZeroDivisionError, FloatDomainError, Math::DomainError
          invalid_power
        end

        def invalid_power
          failure(:invalid_argument, raise_error: false) { "B-FEEL exponentiation has no finite real result" }
          0
        end
      end

      module Invocation
        def call_function(fn, *args)
          return fn.call_at(self, *args) if fn.is_a?(Builtin)

          super
        end
      end

      class FunctionInvocation < BPM::FEEL::FunctionInvocation
        include Invocation
      end

      class InvocationOperation < BPM::FEEL::InvocationOperation
        include Invocation
      end

      NODES = [Comparison, Between, Interval, UnaryComparison, ExpressionUnaryTest,
        Conjunction, Disjunction, Addition, Multiplication, Exponentiation,
        FunctionInvocation, InvocationOperation].to_h { |type| [type.superclass, type] }.freeze
    end
  end
end
