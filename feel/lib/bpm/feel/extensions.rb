# frozen_string_literal: true

module BPM::FEEL
  module Extensions
    # Build a complete registry before publishing it. A failed registration
    # leaves the current configuration intact.
    class Registry
      attr_reader :extensions, :functions, :names

      def initialize(extensions, base: nil)
        @functions = (base ? base.functions : LiteralExpression.standard_builtin_functions).dup
        @accepts_missing = base ? base.accepts_missing.dup : {}
        @nullable = base ? base.nullable.dup : {}
        previous = base ? base.extensions : []
        @extensions = (previous | extensions).freeze
        (@extensions - previous).each do |extension|
          raise ArgumentError, "Expected a FEEL extension with register(registry)" unless extension.respond_to?(:register)

          extension.register(self)
        end

        @functions.freeze
        @accepts_missing.freeze
        @nullable.freeze
        @names = functions.each_with_object({}.compare_by_identity) do |(name, fn), names|
          names[fn] ||= name
        end.freeze
        freeze
      end

      def function(name, implementation, accepts_missing: false, nullable: false)
        name = name.to_s.strip.gsub(/\s+/, " ")
        raise ArgumentError, "Expected a named callable" if name.empty? || !implementation.respond_to?(:call)
        raise ArgumentError, "FEEL function already registered: #{name}" if functions.key?(name)

        @functions[name] = implementation
        @accepts_missing[name] = true if accepts_missing
        @nullable[name] = nullable if nullable
      end

      def accepts_missing?(name)
        @accepts_missing.key?(name)
      end

      def nullable?(name, args)
        predicate = @nullable[name]
        predicate == true || (predicate && predicate.call(*args))
      end

      protected

      attr_reader :accepts_missing, :nullable
    end
  end
end
