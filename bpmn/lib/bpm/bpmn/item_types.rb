# frozen_string_literal: true

require "bigdecimal"
require "date"
require "time"

module BPM::BPMN
  class ItemDefinition
    XSD = "http://www.w3.org/2001/XMLSchema"
    INTEGER_LIMITS = {
      "integer" => (nil..nil), "positiveInteger" => (1..), "negativeInteger" => (..-1),
      "nonNegativeInteger" => (0..), "nonPositiveInteger" => (..0),
      "byte" => (-128..127), "short" => (-32768..32767), "int" => (-2**31...2**31),
      "long" => (-2**63...2**63), "unsignedInt" => (0...2**32), "unsignedLong" => (0...2**64),
      "unsignedShort" => (0...65536), "unsignedByte" => (0...256)
    }.freeze
    SCALAR = %w[anyType string normalizedString token boolean decimal double float].freeze

    # Validate XML lexical spaces using a fixed, local schema. Values stay
    # strings across the JSON checkpoint, including offsets and binary text.
    LEXICAL = %w[date time dateTime duration gYear gYearMonth gMonth gMonthDay gDay
      anyURI language Name NCName NMTOKEN NMTOKENS hexBinary base64Binary].freeze
    LEXICAL_SCHEMA = Nokogiri::XML::Schema(<<~XML)
      <xs:schema xmlns:xs="#{XSD}">
        #{LEXICAL.map { |name| %(<xs:element name="#{name}" type="xs:#{name}"/>) }.join}
      </xs:schema>
    XML

    attr_accessor :schema

    def self.schema(source, uri)
      document = XML::Document.parse(source)
      root = document.root
      unless root.namespace&.href == XSD && root.name == "schema" && root["targetNamespace"] == uri
        raise InvalidDefinitionError, "Schema namespace mismatch"
      end
      if document.at_xpath("//xs:include|//xs:import|//xs:redefine|//xs:override", "xs" => XSD)
        raise InvalidDefinitionError, "Nested XSD imports are not allowed"
      end
      original = Nokogiri::XML::Schema(document.to_xml)
      return original unless block_given?

      # libxml validates documents against global elements. Generate local
      # validators for otherwise unbound named types in a private schema,
      # keeping the registry's original schema and its declarations intact.
      shapes = root.xpath("./xs:element", "xs" => XSD).to_h { |node| [node["name"], :element] }
      types = root.xpath("./xs:complexType|./xs:simpleType", "xs" => XSD)
        .reject { |node| shapes.key?(node["name"]) }
      validators = original
      if types.any?
        copy = document.dup(1)
        types.each do |node|
          name = node["name"]
          shapes[name] = node.name == "complexType" ? :complex : :simple
          declaration = copy.create_element("element")
          copy.root.add_child(declaration)
          declaration.namespace = copy.root.namespace
          declaration.add_namespace_definition("bpmType", uri)
          declaration["name"] = name
          declaration["type"] = "bpmType:#{name}"
        end
        validators = Nokogiri::XML::Schema(copy.to_xml)
      end
      yield shapes, validators
      original
    rescue Nokogiri::XML::SyntaxError => error
      raise InvalidDefinitionError, error.message
    end

    def bind_schema(original, shapes, validators)
      name = structure_ref.split(":").last
      @schema_shape = shapes[name] || invalid!("Unknown XML element or type #{structure_ref.inspect}")
      @schema = @schema_shape == :element ? original : validators
    end

    def xml_payload? = schema && @schema_shape != :simple

    def validate_type!
      return if schema || !structure_ref || kind == "Physical"
      name = structure_ref.split(":").last
      unless type_namespace == XSD && (INTEGER_LIMITS.key?(name) || SCALAR.include?(name) || LEXICAL.include?(name))
        invalid!("Unsupported item structure #{structure_ref.inspect}")
      end
    end

    # Convert XML lexical values at association boundaries. Do not silently
    # truncate numbers, wrap collections or treat a missing value as false.
    def convert(value)
      return value if value.nil? || !structure_ref || kind == "Physical"
      name = structure_ref.split(":").last
      return validate_payload(value, name) if schema
      raw = value.to_s.strip
      if (limits = INTEGER_LIMITS[name])
        raise ArgumentError unless /\A[+-]?\d+\z/.match?(raw)
        number = Integer(raw, 10)
        raise ArgumentError unless limits.cover?(number)
        return number
      end
      case name
      when "boolean" then { "true" => true, "1" => true, "false" => false, "0" => false }.fetch(raw)
      when "decimal"
        raise ArgumentError unless /\A[+-]?(?:\d+(?:\.\d*)?|\.\d+)\z/.match?(raw) || value.is_a?(BigDecimal)
        number = BigDecimal(raw)
        raise ArgumentError unless number.finite?
        number
      when "float", "double"
        number = Float(raw)
        raise ArgumentError unless number.finite?
        number
      when *LEXICAL
        raise ArgumentError if value.is_a?(Array) || value.is_a?(Hash)
        raw = raw.tr("\t\r\n", "   ").squeeze(" ")
        doc = Nokogiri::XML::Document.new
        doc.root = doc.create_element(name)
        doc.root.content = raw
        raise ArgumentError unless LEXICAL_SCHEMA.valid?(doc)
        raw
      when "string", "normalizedString", "token"
        raise ArgumentError if value.is_a?(Array) || value.is_a?(Hash)
        return value.to_s if name == "string"
        text = value.to_s.tr("\t\r\n", " ")
        name == "token" ? text.strip.squeeze(" ") : text
      else value
      end
    rescue ArgumentError, KeyError, TypeError
      raise ExecutionError, "Invalid value for item #{id} (#{structure_ref})"
    end

    private

    def validate_payload(value, name)
      if @schema_shape == :simple
        raise ArgumentError if value.is_a?(Hash) || value.is_a?(Array)
        document = Nokogiri::XML::Document.new
        document.root = document.create_element(name)
        document.root.content = value.to_s
      else
        document = XML::Document.parse(value.to_s)
      end
      root = document.root
      if [:complex, :simple].include?(@schema_shape)
        # A complex type constrains the contents of the supplied wrapper.
        # Rename only the temporary validation root, never the stored value.
        root.name = name
        ns = root.namespace_scopes.find { |entry| entry.href == type_namespace }
        unless ns
          prefix = "bpmType"
          prefix += "_" while root.namespaces.key?("xmlns:#{prefix}")
          ns = root.add_namespace_definition(prefix, type_namespace)
        end
        root.namespace = ns
      end
      unless root.name == name && root.namespace&.href == type_namespace && schema.valid?(document)
        raise ExecutionError, "Invalid XML payload for #{id}"
      end
      value
    rescue InvalidDefinitionError
      raise ExecutionError, "Malformed XML payload for #{id}"
    end
  end
end
