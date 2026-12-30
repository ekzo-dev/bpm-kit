# frozen_string_literal: true

require_relative "feel/version"

require "bigdecimal"
require "date"
require "json"
require "set"
require "time"
require "tzinfo"

# Special handling because this gem causes lots of Ruby warnings about
# formatting.
verbose, $VERBOSE = $VERBOSE, nil
require "treetop"
$VERBOSE = verbose

require "bpm/feel/errors"
require "bpm/feel/diagnostics"
require "bpm/feel/extensions"
require "bpm/feel/configuration"
require "bpm/feel/expression_cache"
require "bpm/feel/scope"
require "bpm/feel/function"
require "bpm/feel/duration"
require "bpm/feel/values"
require "bpm/feel/range"
require "bpm/feel/temporal"
require "bpm/feel/types"
require "bpm/feel/nodes"
require "bpm/feel/compiler"
require "bpm/feel/ast"
require "bpm/feel/ast_generator"
require "bpm/feel/ast_analyzer"
require "bpm/feel/parser"
require "bpm/feel/runtime_tree"

Dir[File.join(__dir__, "feel/builtins/*.rb")].sort.each { |file| require file }
require "bpm/feel/literal_expression"
require "bpm/feel/unary_tests"
require "bpm/feel/semantics/bfeel"
require "bpm/feel/serialization"
require "bpm/feel/expression"

module BPM::FEEL
  # Evaluates an expression with the given variables. The parsed expression is
  # cached (see FEEL.compile), so evaluating the same text again is cheap.
  #
  # With `strict: true` (default: `config.strict`), an expression that can't
  # be computed raises FEEL::EvaluationError instead of returning null (see
  # FEEL::Diagnostics for the reasons). With a `warnings:` array, the reasons
  # of the null results are added to it as FEEL::Warning.
  def self.evaluate(expression_text, variables: {}, strict: nil, warnings: nil, version: DEFAULT_VERSION, language: :feel)
    expression = compile(expression_text, version: version, language: language)
    return expression.evaluate(variables) if strict.nil? && warnings.nil?

    expression.evaluate(variables, strict: strict, warnings: warnings)
  end

  # Evaluates unary tests against an input value. The parsed tests are cached
  # (see FEEL.compile_test).
  def self.test(input, unary_tests_text, variables: {}, strict: nil, warnings: nil, version: DEFAULT_VERSION, language: :feel)
    unary_tests = compile_test(unary_tests_text, version: version, language: language)
    return unary_tests.test(input, variables) if strict.nil? && warnings.nil?

    unary_tests.test(input, variables, strict: strict, warnings: warnings)
  end

  # Parses an expression once and returns a reusable FEEL::LiteralExpression
  # that can be evaluated many times with different variables:
  #
  #   expression = FEEL.compile("a + b")
  #   expression.evaluate(a: 1, b: 2) # => 3
  #   expression.evaluate(a: 5, b: 6) # => 11
  #
  # Compiled expressions are cached by text, language and DMN version (LRU, see
  # `config.expression_cache_size`) and are safe to share between threads.
  # Raises FEEL::SyntaxError if the expression is not valid.
  def self.compile(expression_text, version: DEFAULT_VERSION, language: :feel)
    language = Semantics.language(language, version)
    expression = expression_cache.fetch(expression_text, version: version, language: language) do
      LiteralExpression.new(text: expression_text, version: version, language: language).tap do |item|
        item.compile! if item.valid?
      end
    end
    raise SyntaxError, "Expression is not valid: #{expression_text}" unless expression.valid?

    expression
  end

  # Parses unary tests once and returns a reusable FEEL::UnaryTests, cached
  # like FEEL.compile. Raises FEEL::SyntaxError if the tests are not valid.
  def self.compile_test(unary_tests_text, version: DEFAULT_VERSION, language: :feel)
    language = Semantics.language(language, version)
    unary_tests = unary_tests_cache.fetch(unary_tests_text, version: version, language: language) do
      UnaryTests.new(text: unary_tests_text, version: version, language: language).tap do |item|
        item.compile! if item.valid?
      end
    end
    raise SyntaxError, "Unary tests are not valid: #{unary_tests_text}" unless unary_tests.valid?

    unary_tests
  end

  def self.expression_cache
    @expression_cache ||= ExpressionCache.new(config.expression_cache_size)
  end

  def self.unary_tests_cache
    @unary_tests_cache ||= ExpressionCache.new(config.expression_cache_size)
  end

  # Expressions with the same text, language and DMN version share a parsed tree,
  # including when a DMN model is reloaded. Same size as the expression cache.
  def self.tree_cache
    @tree_cache ||= ExpressionCache.new(config.expression_cache_size)
  end

  def self.unary_tests_tree_cache
    @unary_tests_tree_cache ||= ExpressionCache.new(config.expression_cache_size)
  end

  def self.clear_expression_cache
    expression_cache.clear
    unary_tests_cache.clear
    tree_cache.clear
    unary_tests_tree_cache.clear
  end

  def self.config
    @config ||= Configuration.new
  end

  def self.configure
    yield(config)
  end
end
