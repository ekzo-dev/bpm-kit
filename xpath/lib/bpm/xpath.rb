# frozen_string_literal: true

require "nokogiri"

module BPM
  module XPath
    URI = "http://www.w3.org/1999/XPath"
    NAME = /\A[[:alpha:]_][[:alnum:]_.-]*\z/
    # Keep quoted XPath literals intact. User values never become XPath source.
    TOKEN = /'[^']*'|"[^"]*"|\$([[:alpha:]_][[:alnum:]_.-]*)/

    class Expression
      def initialize(source, namespaces)
        @source = source.dup.freeze
        @namespaces = namespaces.dup.freeze
      end

      def evaluate(values = {})
        document = Nokogiri::XML::Document.new
        root = document.root = document.create_element("variables")
        bindings = {}
        values.each do |name, value|
          name = name.to_s
          next unless NAME.match?(name)
          path = "(/variables/#{name})"
          bindings[name] = case value
          when true, false then "boolean(#{path}[.='true'])"
          when Numeric then "number(#{path})"
          when Nokogiri::XML::Node then "(#{path}/*)"
          when Array
            value.first.is_a?(Nokogiri::XML::Node) && value.all?(Nokogiri::XML::Node) ? "(#{path}/*)" : path
          when String then "string(#{path})"
          else path
          end
          append(root, name, value)
        end
        xpath = @source.gsub(TOKEN) do |token|
          name = Regexp.last_match(1)
          name ? bindings.fetch(name, "(/variables/#{name})") : token
        end
        result = root.xpath(xpath, @namespaces)
        case result
        when Nokogiri::XML::NodeSet
          result.one? ? result.first.content : result.map(&:content)
        when Float
          raise ArgumentError, "XPath returned a non-finite number" unless result.finite?
          result == result.to_i ? result.to_i : result
        else result
        end
      end

      private

      def append(parent, name, value)
        return if value.nil?
        return value.each { |item| append(parent, name, item) } if value.is_a?(Array)
        node = parent.add_child(parent.document.create_element(name))
        case value
        when Hash
          value.each do |key, entry|
            raise ArgumentError, "Invalid XML field name" unless NAME.match?(key.to_s)
            append(node, key.to_s, entry)
          end
        when Nokogiri::XML::Node
          node.add_child(value.dup(1))
        else
          node.content = value.to_s
        end
      end

      public

      def validate!
        # Validate against empty node sets, without data or external resolvers.
        template = @source.gsub(TOKEN) { |token| Regexp.last_match(1) ? "(/variables/placeholder)" : token }
        Nokogiri::XML("<variables/>").root.xpath(template, @namespaces)
        self
      end
    end

    class Provider
      def initialize(namespaces = {})
        @namespaces = namespaces.freeze
      end

      def with_namespaces(namespaces) = self.class.new(namespaces)

      def compile(source, element: nil, attribute: nil)
        Expression.new(source, @namespaces).validate!
      rescue Nokogiri::XML::XPath::SyntaxError => error
        element&.invalid!("Invalid XPath for #{attribute}: #{error.message}")
        raise ArgumentError, error.message
      end

      def validate!(source, **options) = compile(source, **options)
    end

    def self.provider = Provider.new
    def self.evaluate(source, variables: {}) = provider.compile(source).evaluate(variables)
  end
end
