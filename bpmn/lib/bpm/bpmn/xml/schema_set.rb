# frozen_string_literal: true

require "tmpdir"

module BPM::BPMN
  module XML
    # Keep both the XSD reader and libxml on the same closed set of
    # declarations. No user-supplied path reaches a filesystem resolver.
    class SchemaSet
      NS = { "xs" => ItemDefinition::XSD }.freeze

      def initialize(imports)
        @imports = imports
        @documents = {}
        @names = {}
      end

      def compile(source, uri, &block)
        require "xsd"
        root = register(uri, source)
        raise InvalidDefinitionError, "Schema namespace mismatch" unless root["targetNamespace"] == uri

        if root.xpath("./xs:import|./xs:include", NS).empty?
          return compile_documents(uri, &block)
        end
        Dir.mktmpdir("bpm-xsd") do |dir|
          link_documents(dir)
          compile_documents(uri, &block)
        end
      rescue Nokogiri::XML::SyntaxError, ::XSD::Error => error
        raise InvalidDefinitionError, error.message
      end

      private

      def register(key, source)
        document = Document.parse(source)
        document = document.dup(1) if source.is_a?(Nokogiri::XML::Document)
        root = document.root
        unless root.name == "schema" && root.namespace&.href == ItemDefinition::XSD
          raise InvalidDefinitionError, "Expected XML Schema for #{key.inspect}"
        end
        if document.at_xpath("//xs:redefine|//xs:override|//@xml:base", NS)
          raise InvalidDefinitionError, "Unsupported XML Schema resource directive"
        end
        @documents[key] = root
      end

      def link_documents(dir)
        # Process each document once, including cycles between namespaces.
        keys = @documents.keys
        keys.each_with_index do |key, index|
          @names[key] ||= File.join(dir, "#{index}.xsd")
          root = @documents.fetch(key)
          root.xpath("./xs:include|./xs:import", NS).each do |ref|
            inclusion = ref.name == "include"
            target = inclusion ? ref["schemaLocation"] : ref["namespace"] || ref["schemaLocation"]
            unless target.present? && @imports.key?(target)
              raise InvalidDefinitionError, "Unbound XML Schema reference #{target.inspect}"
            end
            unless @documents.key?(target)
              register(target, @imports.fetch(target))
              @names[target] = File.join(dir, "#{keys.length}.xsd")
              keys << target
            end
            actual = @documents.fetch(target)["targetNamespace"]
            expected = inclusion ? root["targetNamespace"] : ref["namespace"]
            unless actual == expected || (inclusion && actual.nil?)
              raise InvalidDefinitionError, "Schema namespace mismatch for #{target.inspect}"
            end
            ref["schemaLocation"] = @names.fetch(target)
          end
          File.binwrite(@names.fetch(key), root.document.to_xml)
        end
      end

      def compile_documents(uri)
        document = @documents.fetch(uri).document
        original = Nokogiri::XML::Schema(document.to_xml)
        return original unless block_given?

        # ruby-xsd resolves included declarations, including schemas that
        # adopt their parent's namespace. Only the root's namespace is public.
        reader = ::XSD::XML.new(resource_resolver: ->(*) { raise InvalidDefinitionError, "Unknown schema" })
        @documents.each { |key, node| reader.add_schema_node(node, location: @names[key]) }
        shapes = {}
        reader.schema.with_includes.each do |schema|
          schema.nodes(:element).each { |item| shapes[item["name"]] = :element }
          schema.nodes(:complexType).each { |item| shapes[item["name"]] ||= :complex }
          schema.nodes(:simpleType).each { |item| shapes[item["name"]] ||= :simple }
        end
        # libxml validates documents against global elements. Generate
        # declarations only for named types without a same-named element.
        copy = nil
        shapes.each do |name, kind|
          next if kind == :element
          copy ||= document.dup(1)
          declaration = copy.create_element("element")
          copy.root.add_child(declaration)
          declaration.namespace = copy.root.namespace
          declaration.add_namespace_definition("bpmType", uri)
          declaration["name"] = name
          declaration["type"] = "bpmType:#{name}"
        end
        yield shapes, copy ? Nokogiri::XML::Schema(copy.to_xml) : original
        original
      end
    end
  end
end
