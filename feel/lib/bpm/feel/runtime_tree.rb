# frozen_string_literal: true

module BPM::FEEL
  # Treetop builds a concrete syntax tree with parents, whitespace, punctuation
  # and individual characters. The evaluator, compiler and AST writer need only
  # FEEL operands and source spans. Project once before publishing a cache entry.
  module RuntimeTree
    # Treetop supplies these readers on individual parse nodes through grammar
    # modules. A runtime node of the same class reads its operands directly.
    OPERANDS = {
      Root => [:expr], UnaryTestRoot => [:expr], ExpressionUnaryTest => [:expr],
      UnaryTestsRoot => [:tests], NegatedUnaryTests => [:tests],
      UnaryComparison => [:operator, :endpoint], OpenRangeLiteral => [:operator, :endpoint],
      Interval => [:start_token, :low, :high, :end_token],
      RangeLiteral => [:start_token, :low, :high, :end_token],
      RangeExpression => [:low, :high], IfExpression => [:condition, :true_case, :false_case],
      Comparison => [:left, :operator, :right], Between => [:value, :low, :high],
      InExpression => [:value, :tests], InstanceOf => [:value, :type],
      Addition => [:head], Multiplication => [:head], Exponentiation => [:head],
      ArithmeticNegation => [:operand], Parenthesized => [:expr],
      FunctionDefinition => [:body], IterationContext => [:variable, :domain],
      ForExpression => [:body], QuantifiedExpression => [:quantifier, :condition],
      PostfixExpression => [:head], PathOperation => [:property], DescendantOperation => [:property],
      FilterOperation => [:filter_expression], InvocationOperation => [:params],
      FunctionInvocation => [:fn_name, :params], NamedParameter => [:parameter_name, :value],
      AtLiteral => [:string_literal], ContextEntry => [:value]
    }.freeze
    OPERANDS.each { |type, fields| type.attr_reader(*fields) }

    # A complete JSON object or list needs only a root and a constant. Older
    # JSON parsers can silently discard duplicate keys. FEEL diagnoses them
    # at evaluation time. Escapes can differ (notably \/) and a negative
    # number must retain its arithmetic negation node in the public AST.
    def self.json_root(text)
      return unless text.start_with?("{", "[") && text.end_with?("}", "]")
      return if JSON::VERSION.to_i < 3 || text.include?("\\") || text.match?(/[\[,:]\s*-/)
      return if text.start_with?("{") && !text.match?(/\A\{\s*["}]/)

      value = JSON.parse(text, allow_duplicate_key: false, allow_comments: false, decimal_class: BigDecimal, freeze: true)
      root = Root.new(text, 0...text.length)
      root.instance_variable_set(:@expr, Constant.new(root, value))
      root
    rescue JSON::ParserError
      # Variables, ranges, comments and invalid expressions all belong to
      # the grammar, which also supplies the usual FEEL syntax errors.
      nil
    end

    def to_runtime(version = DEFAULT_VERSION, language = :feel)
      # Specialize the executable node once. The grammar and AST stay shared.
      type = language == :bfeel ? Semantics::BFEEL::NODES.fetch(self.class, self.class) : self.class
      type.new(input, interval).load_operands(self, version, language)
    end

    protected

    def load_operands(source, version, language)
      OPERANDS[source.class]&.each do |field|
        child = source.public_send(field)
        # Bare tokens (operators, types and empty parameter lists) need only
        # their source span. Do not retain their grammar modules or parents.
        operand = child.is_a?(Node) ? child.to_runtime(version, language) : Treetop::Runtime::SyntaxNode.new(child.input, child.interval)
        instance_variable_set(:"@#{field}", operand)
      end

      if source.is_a?(QualifiedName) || source.is_a?(FunctionInvocation) || source.is_a?(PathOperation)
        @standard_version = version
        @standard_language = language
        @existence_check = Node.existence_check(source)
      end

      case source
      when DescendantOperation
        raise SyntaxError, "Descendant expressions require DMN 1.6" unless version == "1.6"
      when RangeLiteral
        @open_null_boundary = %w[1.3 1.4].include?(version)
      when QualifiedName
        @head_name, *keys = source.path
        @path_keys = keys.map { |key| [key, key.to_sym] }
      when StringLiteral
        @value = source.value
      when Name, BacktickName, ContextKey
        @name = source.eval
      when ContextEntry
        @key_value = source.key_value.freeze
      when ContextLiteral
        @entries = source.entries.map { |node| node.to_runtime(version, language) }
        return Constant.context(self, @entries) || self
      when List
        @expressions = source.expressions.map { |node| node.to_runtime(version, language) }
        return Constant.list(self, @expressions) || self
      when PositionalParameters
        @expressions = source.expressions.map { |node| node.to_runtime(version, language) }
      when PositiveUnaryTests
        @unary_tests = source.unary_tests.map { |node| node.to_runtime(version, language) }
      when ExpressionUnaryTest
        @contains_input_placeholder = source.contains_input_placeholder?
      when Disjunction, Conjunction
        @operands = source.operands.map { |node| node.to_runtime(version, language) }
      when Addition, Multiplication
        @operations = source.operations.map { |op, operand| [op, operand.to_runtime(version, language)] }
      when Exponentiation
        @exponents = source.exponents.map { |node| node.to_runtime(version, language) }
      when PostfixExpression
        @operations = source.operations.map { |node| node.to_runtime(version, language) }
      when ForExpression, QuantifiedExpression
        @iteration_contexts = source.iteration_contexts.map { |node| node.to_runtime(version, language) }
      when FunctionDefinition
        @parameters = source.parameters
      when NamedParameters
        @parameters = source.parameters.map { |node| node.to_runtime(version, language) }
      when Parenthesized
        return @expr if @expr.is_a?(Constant)
      end

      # Compute parent-dependent diagnostics while the grammar is available.
      @diagnostic_interval = source.diagnostic_interval if source.is_a?(PostfixOperation)
      self
    end

    # Only fold literal data. A reference, invocation, temporal value, duplicate
    # key or operator still runs in its original scope with its own diagnostics.
    class Constant < Node
      DYNAMIC = Object.new.freeze
      private_constant :DYNAMIC

      # Reuse nested immutable values during compilation. Only evaluation
      # needs a fresh deep copy, even for a deeply nested literal.
      def self.literal(item)
        case item
        when Constant, StringLiteral then item.value
        when NumericLiteral, NullLiteral, BooleanLiteral then item.eval
        when Parenthesized then literal(item.expr)
        else DYNAMIC
        end
      end

      def self.list(node, items)
        values = items.map do |item|
          value = literal(item)
          return if value.equal?(DYNAMIC)

          value
        end
        new(node, values)
      end

      def self.context(node, entries)
        result = {}
        entries.each do |entry|
          key = entry.key_value
          return if result.key?(key)

          value = literal(entry.value)
          return if value.equal?(DYNAMIC)

          result[key] = value
        end
        new(node, result)
      end

      attr_reader :value

      def initialize(node, value)
        super(node.input, node.interval)
        @value = value.freeze
      end

      def eval(_context = nil)
        copy(@value)
      end

      # Only a whole expression can be normalized up front. A literal inside
      # a calculation must retain exact decimal operands until evaluation.
      def prepare_result
        @value = normalized(@value)
        self
      end

      def to_ast
        literal_ast(@value)
      end

      private

      def literal_ast(value)
        case value
        when Hash
          { type: "context", entries: value.map { |key, item| { key: key, value: literal_ast(item) } } }
        when Array then { type: "list", items: value.map { |item| literal_ast(item) } }
        when String then { type: "string", value: value.dup }
        when true, false then { type: "boolean", value: value }
        when nil then { type: "null" }
        when Numeric then { type: "number", value: Numbers.normalize(value) }
        end
      end

      def normalized(value)
        case value
        when Hash then value.transform_values { |v| normalized(v) }.freeze
        when Array then value.map { |v| normalized(v) }.freeze
        when BigDecimal then Numbers.normalize(value)
        else value
        end
      end

      def copy(value)
        case value
        when Hash then value.transform_values { |v| copy(v) }
        when Array then value.map { |v| copy(v) }
        when String then value.dup
        else value
        end
      end
    end
  end

  class Node
    include RuntimeTree
  end
end
