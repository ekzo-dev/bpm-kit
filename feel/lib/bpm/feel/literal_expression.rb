# frozen_string_literal: true

module BPM::FEEL
  class LiteralExpression
    attr_reader :id, :text, :version, :language

    def self.from_json(json)
      fields = json.transform_keys(&:to_s)
      new(id: fields["id"], text: fields["text"], version: fields.fetch("version", DEFAULT_VERSION),
        language: fields.fetch("language", :feel))
    end

    def initialize(id: nil, text:, options: nil, version: DEFAULT_VERSION, language: :feel)
      raise ArgumentError, "Unsupported FEEL version #{version.inspect}" unless STANDARD_VERSIONS.include?(version)

      @language = Semantics.language(language, version)
      @version = version.frozen? ? version : version.dup.freeze
      @options = options
      @id = id
      @text = text&.strip&.freeze
    end

    # Expressions with the same text, language and DMN version share a parsed tree.
    def tree
      @tree ||= BPM::FEEL.tree_cache.fetch(text, version: version, language: language) do
        root = RuntimeTree.json_root(text) || Parser.parse(text).to_runtime(version, language)
        constant(root)&.prepare_result
        root
      end
    end

    # Parses the expression and compiles it into closures now rather than on
    # the first evaluation. Raises FEEL::SyntaxError if it is not valid.
    def compile!
      raise SyntaxError, "Expression is not valid: #{text.inspect}" if text.nil? || text.empty?

      tree.compiled unless constant
      self
    end

    def constant(root = tree)
      root.expr if root.is_a?(Root) && root.expr.is_a?(RuntimeTree::Constant)
    end
    private :constant

    def valid?
      return @valid if defined?(@valid)

      @valid = begin
        !text.nil? && !text.empty? && !tree.nil?
      rescue SyntaxError
        false
      end
    end

    # Evaluates the expression with the variables (a Hash, also accepted as
    # keywords: `evaluate(a: 1, b: 2)`), and the options `strict:` and
    # `warnings:` as in FEEL.evaluate: `evaluate({ a: 1 }, strict: true)`.
    def evaluate(variables = {}, options = @options)
      if (literal = constant)
        Diagnostics.validate_options(options) if options
        return literal.eval
      end

      if options.nil? && (!Diagnostics.enabled || Thread.current[Diagnostics::KEY].nil?)
        return Numbers.normalize(tree.compiled.call(RootScope.build(variables)))
      end

      Diagnostics.evaluating(options) { Numbers.normalize(tree.compiled.call(RootScope.build(variables))) }
    end

    def functions
      builtins = LiteralExpression.builtin_functions(version, language)
      custom = (BPM::FEEL.config.functions || {}).to_h.transform_keys(&:to_s)
      builtins.merge(custom)
    end

    # The names of the functions the expression invokes (see
    # FEEL::AST.functions).
    def named_functions(builtins: true)
      return [] if text.nil? || text.empty?

      AST.functions(tree.to_ast, builtins: builtins)
    end

    # The variables the expression depends on, e.g. "person.age" (see
    # FEEL::AST.variables for the paths, e.g. `["person", "age"]`).
    def named_variables
      return [] if text.nil? || text.empty?

      AST.variables(tree.to_ast).map { |path| path.join(".") }
    end

    def self.builtin_functions(version = DEFAULT_VERSION, language = :feel)
      BPM::FEEL.config.registry.functions_for(version, language)
    end

    def self.standard_builtin_functions
      @standard_builtin_functions ||= earlier_builtin_functions.merge(Builtins::DMN16).freeze
    end

    def self.earlier_builtin_functions
      @earlier_builtin_functions ||= (
        Builtins::CONVERSION
          .merge(Builtins::BOOLEAN)
          .merge(Builtins::STRING)
          .merge(Builtins::NUMERIC)
          .merge(Builtins::LIST)
          .merge(Builtins::CONTEXT)
          .merge(Builtins::TEMPORAL)
          .merge(Builtins::RANGE)
      ).transform_keys(&:to_s).freeze
    end

    # The name of a built-in function, or nil.
    def self.builtin_name(function)
      BPM::FEEL.config.registry.names[function]
    end

    def as_json
      data = { id: id, text: text }
      data[:version] = version unless version == DEFAULT_VERSION
      data[:language] = language.to_s unless language == :feel
      data
    end
  end
end
