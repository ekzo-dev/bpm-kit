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
        raise ArgumentError, "Missing extension role" unless as
        register(:attribute, uri, name, on, as, handler)
      end

      def element(uri, name, on:, as:, &handler)
        raise ArgumentError, "Missing extension role" unless as
        register(:element, uri, name, on, as, handler)
      end

      # Only explicitly registered metadata can be discarded. The rule still
      # matches a single attribute on one owner in one namespace.
      def metadata_attribute(uri, name, on:)
        register(:attribute, uri, name, on, nil, nil)
      end

      # A registered metadata subtree is opaque and can never contribute logic.
      def metadata_element(uri, name, on:)
        register(:element, uri, name, on, nil, nil)
      end

      # Some exporters declare a different standard FEEL revision for types.
      # This opt-in never changes the XML vocabulary or expression language.
      def feel_type_language(uri)
        unless Compiler::VOCABULARIES.values.any? { |v| v.feel == uri }
          raise ArgumentError, "Unknown FEEL type language"
        end
        rules[[:type_language, uri.dup.freeze].freeze] = true
      end

      private

      def register(kind, uri, name, owner, role, handler)
        unless (role.nil? || (%w[definitions decision].include?(owner) && handler)) && uri.present? && !Compiler::RESERVED.include?(uri)
          raise ArgumentError, "Invalid DMN extension registration"
        end
        key = [kind, uri.dup.freeze, name.dup.freeze, owner.dup.freeze].freeze
        raise ArgumentError, "Duplicate DMN extension #{key.inspect}" if rules.key?(key)

        rules[key] = Rule.new(role&.to_sym, handler)
      end
    end

    attr_reader :expression_options, :strict

    def initialize(strict: nil)
      @strict = strict
      @expression_options = { strict: strict, strict_null_arguments: strict }.freeze unless strict.nil?
      registry = Registry.new
      yield registry if block_given?
      @rules = registry.rules.freeze
      freeze
    end

    def accept?(root)
      root.name == "definitions" && Compiler::VOCABULARIES.key?(root.namespace&.href)
    end

    def model?(source)
      return false unless source.is_a?(Definitions)
      raise ArgumentError, "Decision model belongs to another engine" unless source.engine.equal?(self)
      true
    end

    def decide(id, definitions:, variables: {}, inputs_by_namespace: {}, warnings: nil)
      raise EvaluationError, "Unknown decision #{id.inspect}" unless model?(definitions)

      definitions.evaluate(id, variables: variables, inputs_by_namespace: inputs_by_namespace, warnings: warnings)
    end

    # Only the caller supplies sources. A model's locationURI is never opened.
    def compile(source, imports: {})
      Loader.new(self, @rules, imports).compile(source)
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
