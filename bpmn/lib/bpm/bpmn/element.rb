# frozen_string_literal: true

module BPM::BPMN
  class Element
    attr_reader :id, :name, :line, :extensions, :engine

    def initialize(id: nil, name: nil, line: nil, engine: nil)
      @id, @name, @line, @engine = id, name, line, engine
      @extensions = {}
    end

    def invalid!(message)
      raise InvalidDefinitionError.new(message, element_id: id, line: line)
    end

    def expression(attribute, text)
      return if text.nil?
      @expressions&.fetch(attribute, nil) || engine.language.compile(text, element: self, attribute: attribute)
    end

    def prepare_expression(mode, attribute, text, provider: engine.registry.attribute_language(text))
      return if text.nil?
      if mode == :validate
        provider&.validate!(text, element: self, attribute: attribute)
        return
      end

      @expressions ||= {}
      @expressions[attribute] = if provider
        provider.compile(text, element: self, attribute: attribute)
      else
        Literal.new(text)
      end
    end

    def inspect = "#<#{self.class.name} @id=#{id.inspect} @name=#{name.inspect}>"
  end

  class Message < Element
    attr_accessor :paths, :item_ref
  end
  class Signal < Element; end
  class Resource < Element; end

  class ResourceRole < Element
    attr_accessor :kind, :resource_ref, :resource, :assignment

    def resolve(execution)
      assignment ? execution.evaluate_expression(assignment) : resource&.id
    end
  end

  class Error < Element
    attr_accessor :error_code
  end

  class Escalation < Element
    attr_accessor :escalation_code, :code_expression
  end

  class ItemDefinition < Element
    attr_accessor :structure_ref

    def initialize(structure_ref: nil, **attributes)
      super(**attributes)
      @structure_ref = structure_ref
    end
  end
end
