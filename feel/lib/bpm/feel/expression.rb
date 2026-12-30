# frozen_string_literal: true

module BPM::FEEL
  URI = "https://www.omg.org/spec/DMN/20191111/FEEL/"

  def self.provider = Expression
  def self.codec = self

  # Preserve source metadata for callers embedding FEEL in another document.
  class SourceError < BPM::FEEL::SyntaxError
    attr_reader :element_id, :attribute, :expression

    def initialize(message = nil, element_id: nil, attribute: nil, expression: nil)
      super(message)
      @element_id = element_id
      @attribute = attribute
      @expression = expression
    end
  end

  # The value of an attribute that may be a FEEL expression: a text starting
  # with "=" is an expression, compiled once (when the definition is read),
  # anything else is a static value.
  class Expression
    LANGUAGE = :feel

    attr_reader :text

    def self.shared?(object) = object.is_a?(BPM::FEEL::LiteralExpression)

    def self.dynamic?(text) = text.start_with?("=")

    def self.formal_source(text, explicit:)
      text.start_with?("=") ? text : "=" + text
    end

    def self.compile(text, element: nil, attribute: nil)
      text.nil? ? nil : new(text, element: element, attribute: attribute)
    end

    # Publication checks the source without populating either of FEEL's
    # long-lived caches or leaving a parse tree on the request thread.
    def self.validate!(text, element:, attribute:)
      return unless text.is_a?(String) && text.start_with?("=")
      source = text.delete_prefix("=").strip
      return if !source.empty? && BPM::FEEL::Parser.new.parse(source)

      raise syntax_error(text, element, attribute)
    end

    def self.syntax_error(text, element, attribute)
      location = [attribute, element&.id && "of element #{element.id.inspect}"].compact.join(" ")
      SourceError.new("Invalid expression#{" in #{location}" unless location.empty?}: #{text.inspect}",
        element_id: element&.id, attribute: attribute, expression: text)
    end

    def initialize(text, element: nil, attribute: nil)
      @text = text
      if text.is_a?(String) && text.start_with?("=")
        @feel = BPM::FEEL.compile(text.delete_prefix("="), language: self.class::LANGUAGE)
      end
    rescue BPM::FEEL::SyntaxError
      raise Expression.syntax_error(text, element, attribute)
    end

    def expression?
      !@feel.nil?
    end

    # A simple reference such as =answer.code declares the variable answer
    # when used as a loop's outputElement. Computed expressions declare none.
    def variable_name
      return unless @feel
      return @variable_name if defined?(@variable_name)

      ast = @feel.tree.to_ast
      name = ast[:type] == "name" ? ast[:path].first : nil
      @variable_name = name unless frozen?
      name
    end

    def evaluate(variables = {}, options = nil)
      @feel ? @feel.evaluate(variables, options) : text
    end
  end

  # Formal expressions share FEEL syntax, source diagnostics and typed values.
  # Register this provider independently to enable the B-FEEL URI in a host.
  module BFEEL
    URI = BFEEL_URI

    class Expression < BPM::FEEL::Expression
      LANGUAGE = :bfeel
    end

    def self.provider = Expression
    def self.codec = BPM::FEEL
  end
end
