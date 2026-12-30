# frozen_string_literal: true

module BPM::BPMN
  module XML
    class Document
      MODEL = "http://www.omg.org/spec/BPMN/20100524/MODEL"
      DI = "http://www.omg.org/spec/BPMN/20100524/DI"
      XSI = "http://www.w3.org/2001/XMLSchema-instance"
      RESERVED = [MODEL, DI, XSI, "http://www.omg.org/spec/DD/20100524/DI",
        "http://www.omg.org/spec/DD/20100524/DC", "http://www.w3.org/XML/1998/namespace"].freeze

      # Resolve only the five packaged OMG schemas. Never follow schema hints
      # from the document or enable DTD loading or entity expansion.
      SCHEMA = File.open(File.expand_path("../schema/BPMN20.xsd", __dir__)) do |file|
        Nokogiri::XML::Schema(file)
      end

      def self.parse(source)
        xml = if source.is_a?(Nokogiri::XML::Document)
          source
        else
          Nokogiri::XML::Document.parse(source, nil, nil) { |options| options.strict.nonet }
        end
        raise InvalidDefinitionError, "DTD declarations are unsupported" if xml.internal_subset
        raise InvalidDefinitionError, "Missing document element" unless xml.root
        raise InvalidDefinitionError, xml.errors.first.message if xml.errors.any?
        xml
      rescue Nokogiri::XML::SyntaxError => error
        raise InvalidDefinitionError.new(error.message, line: error.line)
      end

      def self.validate!(xml)
        errors = SCHEMA.validate(xml)
        return if errors.empty?
        raise InvalidDefinitionError.new(errors.first.message.strip, line: errors.first.line,
          details: errors.map { |e| { line: e.line, message: e.message.strip } })
      end
    end
  end
end
