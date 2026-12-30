# frozen_string_literal: true

require "bpm/feel"
require "nokogiri"
require "active_support"
require "active_support/time"
require "active_support/core_ext/hash/indifferent_access"
require "active_support/core_ext/object/blank"

require_relative "dmn/version"
require_relative "dmn/engine"
require_relative "dmn/decision"
require_relative "dmn/types"
require_relative "dmn/rule"
require_relative "dmn/decision_table"
require_relative "dmn/definitions"
require_relative "dmn/evaluation"
require_relative "dmn/names"
require_relative "dmn/boxed"
require_relative "dmn/expression_compiler"
require_relative "dmn/compiler"
require_relative "dmn/loader"

module BPM::DMN
  class SyntaxError < BPM::FEEL::SyntaxError; end
  class EvaluationError < BPM::FEEL::EvaluationError; end
  class TypeMismatch < EvaluationError; end

  class InvalidDefinition < SyntaxError
    attr_reader :line, :element_id, :namespace, :instruction

    def initialize(message, node: nil, line: nil)
      @line = line || node&.line
      @namespace = node&.namespace&.href
      @instruction = node&.name
      owner = node
      owner = owner.parent while owner && !owner.document? && !owner["id"]
      @element_id = owner["id"] if owner&.element?
      super([message, ("element #{@element_id.inspect}" if @element_id), ("line #{@line}" if @line)].compact.join(", "))
    end
  end

  class UnsupportedInstruction < InvalidDefinition; end

  def self.definitions_from_xml(source, engine: Engine.new)
    engine.compile(source)
  end

  def self.decide(decision_id, definitions: nil, definitions_xml: nil, variables: {}, engine: Engine.new, warnings: nil)
    if definitions.nil? == definitions_xml.nil?
      raise ArgumentError, "Supply one of definitions or definitions_xml"
    end
    definitions ||= engine.compile(definitions_xml)
    definitions.evaluate(decision_id, variables: variables, warnings: warnings)
  end

  def self.compile!(expression, location)
    expression.compile!
    expression.text&.freeze
    expression.id&.freeze
    expression
  rescue BPM::FEEL::SyntaxError
    raise SyntaxError, "Invalid expression in #{location}: #{expression.text.inspect}"
  end
end
