# frozen_string_literal: true

require "bpm/feel"
require "nokogiri"
require "bigdecimal"

module BPM::TCK
  # Only the test envelope is interpreted here. No model expressions are
  # translated or evaluated by the test adapter.
  module Values
    TEST = "http://www.omg.org/spec/DMN/20160719/testcase"
    XSI = "http://www.w3.org/2001/XMLSchema-instance"
    XSD = "http://www.w3.org/2001/XMLSchema"
    NS = { "t" => TEST }.freeze
    TEMPORAL = { "date" => "date", "dateTime" => "date and time", "time" => "time",
      "duration" => "duration" }.freeze

    def test_file(path)
      doc = Nokogiri::XML(File.binread(path)) { |options| options.strict.nonet }
      raise "Unexpected test document #{path}" unless doc.at_xpath("/t:testCases", NS) && !doc.internal_subset

      model = nodes(doc.root, "modelName").first&.text.to_s.strip
      raise "Invalid model path #{model}" unless File.basename(model) == model && model.end_with?(".dmn")

      cases = nodes(doc.root, "testCase")
      raise "No cases in #{path}" if cases.empty?
      ids = cases.map { |tc| tc["id"] }
      if ids.any? { |id| id.to_s.strip.empty? } || ids.uniq.size != ids.size
        raise "Missing or duplicate test IDs in #{path}"
      end

      [File.join(File.dirname(path), model), cases]
    end

    def nodes(parent, name)
      parent.xpath("./t:#{name}", NS)
    end

    def named(nodes)
      nodes.each_with_object({}) do |node, values|
        name = node["name"]
        raise "Missing or duplicate name #{name.inspect}" if name.nil? || values.key?(name)

        values[name] = value(node)
      end
    end

    def value(node)
      return nil if %w[true 1].include?(node.attribute_with_ns("nil", XSI)&.value)

      first = node.element_children.first
      raise "Empty TCK value at line #{node.line}" unless first && first.namespace&.href == TEST

      case first.name
      when "component" then named(nodes(node, "component"))
      when "list"
        return nil if %w[true 1].include?(first.attribute_with_ns("nil", XSI)&.value)

        nodes(first, "item").map { |item| value(item) }
      when "value"
        return nil if %w[true 1].include?(first.attribute_with_ns("nil", XSI)&.value)

        scalar(first)
      else raise "Unexpected TCK value #{first.name}"
      end
    end

    def scalar(node)
      type = node.attribute_with_ns("type", XSI)&.value
      return node.text if type.nil?

      prefix, _, local = type.rpartition(":")
      key = prefix.empty? ? "xmlns" : "xmlns:#{prefix}"
      raise "Unknown TCK type #{type}" unless node.namespaces[key] == XSD

      text = node.text.strip
      case local
      when "string" then node.text
      when "double", "decimal", "integer", "long", "int" then BigDecimal(text)
      when "boolean" then { "true" => true, "1" => true, "false" => false, "0" => false }.fetch(text)
      else BPM::FEEL.deserialize("$feel" => TEMPORAL.fetch(local), "value" => text)
      end
    end

    def same?(expected, actual)
      case expected
      when Numeric
        actual.is_a?(Numeric) && (expected - BigDecimal(actual.to_s)).abs < BigDecimal("1e-8")
      when Array
        actual.is_a?(Array) && expected.size == actual.size &&
          expected.zip(actual).all? { |a, b| same?(a, b) }
      when Hash
        actual = actual.to_h if actual.is_a?(BPM::FEEL::Scope)
        return false unless actual.is_a?(Hash) && expected.size == actual.size

        actual = actual.transform_keys(&:to_s) unless actual.keys.all?(String)
        expected.size == actual.size &&
          expected.all? { |k, v| actual.key?(k) && same?(v, actual[k]) }
      else expected == actual
      end
    end
  end
end
