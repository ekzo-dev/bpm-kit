# frozen_string_literal: true

module BPM::BPMN
  class Definitions < Element
    include Correlation
    attr_reader :correlation_keys, :correlation_properties
    attr_accessor :target_namespace, :exporter, :exporter_version, :expression_language
    attr_reader :ports, :schemas, :resources, :global_tasks, :imports, :interfaces, :data_stores, :collaborations, :processes, :messages, :errors, :signals, :escalations, :item_definitions

    def self.from_xml(source, engine: Engine.new, mode: :both)
      document = XML::Document.parse(source)
      XML::Compiler.new(engine, mode).compile(document)
    end

    def initialize(**attributes)
      super
      @processes, @messages, @errors, @signals, @escalations, @item_definitions = [], [], [], [], [], []
      @interfaces, @data_stores, @collaborations = [], [], []
      @resources, @global_tasks = [], []
      @imports, @records, @schemas, @ports = {}, {}, {}, {}
      @correlation_keys, @correlation_properties = [], []
    end

    def add(record, collection)
      @records[record.id] = record if record.id
      collection << record
    end

    def lookup(id, type)
      if id&.start_with?("{")
        uri, _, local = id[1..].rpartition("}")
        return imports[uri]&.lookup(local, type)
      end
      record = @records[id]
      record if record.is_a?(type)
    end

    def message_by_id(id) = lookup(id, Message)
    def signal_by_id(id) = lookup(id, Signal)
    def error_by_id(id) = lookup(id, Error)
    def escalation_by_id(id) = lookup(id, Escalation)
    def process_by_id(id) = lookup(id, Process)
    def item_definition_by_id(id) = lookup(id, ItemDefinition)

    def inspect
      "#<#{self.class.name} id=#{id.inspect} processes=#{processes.size} item_definitions=#{item_definitions.size}>"
    end

    # Compiled language objects own their caches. Data records are shallowly
    # immutable, so explicitly visit their members as well as arrays and hashes.
    def freeze_model
      pending = [self]
      seen = {}.compare_by_identity
      seen[engine] = seen[engine.registry] = true
      shared = engine.registry.languages.values.select { |language| language.respond_to?(:shared?) }
      until pending.empty?
        value = pending.pop
        next if seen.key?(value)
        case value
        when nil, true, false, Numeric, Symbol
          next
        when String
          value.freeze
          next
        when Nokogiri::XML::Node
          raise InvalidDefinitionError, "An extension retained XML"
        end
        seen[value] = true
        next if shared.any? { |language| language.shared?(value) }

        value.freeze
        case value
        when Data
          value.members.each { |key| pending << value.public_send(key) }
        when Hash
          value.each { |key, entry| pending.push(key, entry) }
        when Array
          pending.concat(value)
        when Struct
          value.each { |item| pending << item }
        else
          value.instance_variables.each { |name| pending << value.instance_variable_get(name) }
        end
      end
      self
    end
  end
end
