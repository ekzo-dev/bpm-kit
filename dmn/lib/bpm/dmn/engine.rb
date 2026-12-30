# frozen_string_literal: true

module BPM::DMN
  class Engine
    # Extensions supply metadata on definitions and decisions. They cannot
    # replace a standard name, table entry or FEEL expression.
    class Registry
      Rule = Data.define(:role, :handler)
      attr_reader :rules

      def initialize
        @rules = {}
      end

      def use(plugin)
        plugin.register(self)
      end

      def attribute(uri, name, on:, as:, &handler)
        register(:attribute, uri, name, on, as, handler)
      end

      def element(uri, name, on:, as:, &handler)
        register(:element, uri, name, on, as, handler)
      end

      private

      def register(kind, uri, name, owner, role, handler)
        unless %w[definitions decision].include?(owner) && handler && uri.present? && !Compiler::RESERVED.include?(uri)
          raise ArgumentError, "Invalid DMN extension registration"
        end
        key = [kind, uri.dup.freeze, name.dup.freeze, owner.dup.freeze].freeze
        raise ArgumentError, "Duplicate DMN extension #{key.inspect}" if rules.key?(key)

        rules[key] = Rule.new(role.to_sym, handler)
      end
    end

    def initialize
      registry = Registry.new
      yield registry if block_given?
      @rules = registry.rules.freeze
      freeze
    end

    def accept?(root)
      root.name == "definitions" && root.namespace&.href == Compiler::MODEL
    end

    def model?(source)
      return false unless source.is_a?(Definitions)
      raise ArgumentError, "Decision model belongs to another engine" unless source.engine.equal?(self)
      true
    end

    def decide(id, definitions:, variables: {})
      raise EvaluationError, "Unknown decision #{id.inspect}" unless model?(definitions)

      definitions.evaluate(id, variables: variables)
    end

    def compile(source)
      Compiler.new(self, @rules).compile(source)
    end
  end

  module CamundaModeler
    URI = "http://camunda.org/schema/modeler/1.0"

    def self.register(registry)
      registry.attribute(URI, "executionPlatform", on: "definitions", as: :execution_platform, &:itself)
      registry.attribute(URI, "executionPlatformVersion", on: "definitions", as: :execution_platform_version, &:itself)
    end
  end
end
