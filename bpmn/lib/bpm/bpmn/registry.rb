# frozen_string_literal: true

module BPM::BPMN
  # Only the builder can change the vocabulary. The compiler looks up expanded
  # XML names, then checks the owner before invoking a registered handler.
  class Registry
    Rule = Data.define(:owners, :role, :attributes, :required, :children, :text, :merge, :handler)
    Instruction = Data.define(:element, :name, :attributes, :children, :text, :line, :mode) do
      def [](name) = attributes[name]
    end

    class Namespace
      def initialize(uri, rules)
        @uri = uri.dup.freeze
        @rules = rules
      end

      def element(name, on:, as:, attributes: [], required: [], children: {}, text: false, merge: nil, &handler)
        syntax = children.to_h do |tag, keys|
          [tag.to_s.freeze, names(keys)]
        end.freeze
        register(:element, name, on, as, names(attributes | required), names(required), syntax, text, merge, handler)
      end

      def attribute(name, on:, as:, &handler)
        register(:attribute, name, on, as, nil, nil, nil, true, nil, handler)
      end

      private

      def names(list)
        Array(list).map { |value| value.to_s.dup.freeze }.freeze
      end

      def register(kind, name, owners, role, attributes, required, children, text, merge, handler)
        key = [kind, @uri, name.to_s.dup.freeze].freeze
        raise ArgumentError, "Duplicate registration for #{@uri} #{name}" if @rules.key?(key)
        raise ArgumentError, "A handler is required" unless handler

        @rules[key] = Rule.new(names(owners), role.to_sym, attributes, required, children, text, merge, handler)
      end
    end

    attr_reader :imports, :stores, :operations, :rules, :services, :languages, :decisions, :default_language
    attr_accessor :max_instances, :external_calls
    attr_accessor :codec, :listener, :message_publisher, :mapping_warning

    def initialize
      @rules = {}
      @services = {}
      @imports, @stores, @operations = {}, {}, {}
      @languages = {}
      @plugins = []
      @codec = JsonValues
      @max_instances = 10_000
    end

    def use(plugin)
      return if @plugins.include?(plugin)

      @plugins << plugin
      plugin.register(self)
    end

    def namespace(uri)
      if uri.blank? || XML::Document::RESERVED.include?(uri)
        raise ArgumentError, "Reserved namespace #{uri.inspect}"
      end
      yield Namespace.new(uri, rules)
    end

    # Plain attributes remain literal unless a language explicitly recognizes
    # an expression marker. Formal expressions have separate language rules.
    def attribute_language(text)
      provider = languages[default_language]
      provider if text && provider.respond_to?(:dynamic?) && provider.dynamic?(text)
    end

    # A language module can bundle its URI, compiler and typed value codec.
    # An explicit URI and compiler also work for smaller providers.
    def language(uri, provider = nil, default: false)
      if provider.nil? && uri.respond_to?(:provider) && uri.respond_to?(:const_defined?) && uri.const_defined?(:URI, false)
        language = uri
        uri = language::URI
        provider = language.provider
      end
      raise ArgumentError, "An expression language URI is required" unless uri.is_a?(String) && uri.present?
      raise ArgumentError, "Duplicate expression language #{uri}" if languages.key?(uri)
      unless provider.respond_to?(:compile) && provider.respond_to?(:validate!)
        raise ArgumentError, "A language must implement compile and validate!"
      end
      @default_language = uri.dup.freeze if default
      @codec = language.codec if language.respond_to?(:codec)
      languages[uri] = provider
    end

    def decisions=(provider)
      raise ArgumentError, "A decision provider is already registered" if @decisions
      raise ArgumentError, "A decision provider must implement decide" unless provider.respond_to?(:decide)
      if provider.respond_to?(:accept?) != provider.respond_to?(:compile)
        raise ArgumentError, "A document provider must implement both accept? and compile"
      end
      @decisions = provider
    end

    # Caller-supplied declaration documents only. Never fetch import locations.
    def import(namespace, source)
      raise ArgumentError, "Duplicate import #{namespace}" if imports.key?(namespace)
      imports[namespace] = source.dup.freeze
    end

    def data_store(id, adapter)
      raise ArgumentError, "Duplicate store #{id}" if stores.key?(id)
      stores[id] = adapter
    end

    def operation(id, service:)
      raise ArgumentError, "Duplicate operation #{id}" if operations.key?(id)
      operations[id] = service
    end

    def service(name, callable)
      raise ArgumentError, "Duplicate service #{name}" if services.key?(name)
      services[name] = callable
    end

    def freeze
      unless max_instances.is_a?(Integer) && max_instances.positive?
        raise ArgumentError, "max_instances must be a positive integer"
      end
      [rules, imports, stores, operations, services, languages, @plugins].each(&:freeze)
      super
    end
  end

  module JsonValues
    def self.serialize(value) = value.as_json
    def self.deserialize(value) = value.deep_dup
  end
end
