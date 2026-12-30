# frozen_string_literal: true

module BPM::BPMN
  module XML
    # Lossless interchange view, independent of executable instruction support.
    # Preserve the original bytes including prefixes, vendor data and BPMNDI.
    class Model
      ProcessInfo = Data.define(:id, :name, :executable)
      Import = Data.define(:namespace, :location, :type)
      attr_reader :to_xml, :processes, :imports, :target_namespace

      def initialize(source)
        @to_xml = (source.is_a?(String) ? source.dup : source.to_xml).freeze
        doc = document
        unless doc.root.name == "definitions" && doc.root.namespace&.href == Document::MODEL
          raise InvalidDefinitionError, "Expected BPMN definitions"
        end
        Document.validate!(doc)
        @target_namespace = doc.root["targetNamespace"].freeze
        @processes = doc.root.xpath("./b:process", "b" => Document::MODEL).map do |node|
          ProcessInfo.new(node["id"].freeze, node["name"].freeze, %w[true 1].include?(node["isExecutable"]&.strip))
        end.freeze
        @imports = doc.root.xpath("./b:import", "b" => Document::MODEL).map do |node|
          Import.new(node["namespace"].freeze, node["location"].freeze, node["importType"].freeze)
        end.freeze
        freeze
      end

      # Each caller owns its DOM. No external URI is dereferenced.
      def document = Document.parse(to_xml)
    end
  end
end
