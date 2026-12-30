# frozen_string_literal: true

module BPM::DMN
  class Compiler
    MODEL = "https://www.omg.org/spec/DMN/20191111/MODEL/"
    FEEL_URI = BPM::FEEL::URI
    DIAGRAM = "https://www.omg.org/spec/DMN/20191111/DMNDI/"
    RESERVED = [MODEL, FEEL_URI, DIAGRAM, "http://www.omg.org/spec/DMN/20180521/DI/",
      "http://www.omg.org/spec/DMN/20180521/DC/", "http://www.w3.org/2001/XMLSchema-instance",
      "http://www.w3.org/XML/1998/namespace"].freeze

    SCHEMA = File.open(File.join(__dir__, "schema/DMN13.xsd")) { |file| Nokogiri::XML::Schema(file) }
    POLICIES = { "UNIQUE" => :unique, "FIRST" => :first, "ANY" => :any,
      "RULE ORDER" => :rule_order, "COLLECT" => :collect }.freeze
    CHILDREN = {
      "definitions" => %w[decision inputData],
      "inputData" => %w[variable],
      "decision" => %w[variable literalExpression decisionTable informationRequirement question allowedAnswers],
      "informationRequirement" => %w[requiredDecision requiredInput],
      "decisionTable" => %w[input output rule],
      "input" => %w[inputExpression inputValues],
      "rule" => %w[inputEntry outputEntry],
      "inputEntry" => %w[text], "outputEntry" => %w[text], "inputValues" => %w[text],
      "inputExpression" => %w[text], "literalExpression" => %w[text]
    }.transform_values(&:freeze).freeze

    def initialize(engine, rules)
      @engine = engine
      @rules = rules
      @extensions = {}
      @ids = {}
    end

    def compile(source)
      xml = document(source)
      root = xml.root
      unsupported!(root) unless root.namespace&.href == MODEL && root.name == "definitions"
      check_vocabulary(root)
      if (error = SCHEMA.validate(xml).first)
        raise InvalidDefinition.new(error.message.strip, line: error.line)
      end

      Definitions.new(engine: @engine, id: root["id"], name: root["name"], namespace: root["namespace"],
        exporter: root["exporter"], exporter_version: root["exporterVersion"], extensions: metadata(root),
        decisions: children(root, "decision").map { |node| decision(node) },
        inputs: children(root, "inputData").map { |node| InputData.new(node["id"], node["name"], variable(node)) })
    end

    private

    def document(source)
      xml = if source.is_a?(Nokogiri::XML::Document)
        source
      else
        Nokogiri::XML::Document.parse(source, nil, nil) { |options| options.strict.nonet }
      end
      raise InvalidDefinition, "DTD declarations are unsupported" if xml.internal_subset
      raise InvalidDefinition, "Missing document element" unless xml.root
      raise InvalidDefinition, xml.errors.first.message if xml.errors.any?
      xml
    rescue Nokogiri::XML::SyntaxError => error
      raise InvalidDefinition.new(error.message, line: error.line)
    end

    # Check every executable node before looking up children by local name.
    # XSD permits foreign attributes and extensionElements under lax wildcards.
    def check_vocabulary(node)
      if (id = node["id"])
        invalid!(node, "Duplicate id #{id.inspect}") if @ids.key?(id)
        @ids[id] = true
      end
      node.attribute_nodes.each do |attribute|
        if attribute.namespace
          read_extension(:attribute, attribute, node, attribute.value)
        elsif %w[expressionLanguage typeLanguage].include?(attribute.name)
          unsupported!(attribute) unless attribute.value == FEEL_URI
        elsif attribute.name == "aggregation"
          unsupported!(attribute)
        end
      end
      node.element_children.each do |entry|
        uri = entry.namespace&.href
        next if node.name == "definitions" && uri == DIAGRAM && entry.name == "DMNDI"
        unsupported!(entry) unless uri == MODEL
        if entry.name == "extensionElements"
          entry.attribute_nodes.each { |attribute| unsupported!(attribute) }
          entry.element_children.each do |extension|
            extension.attribute_nodes.each { |attribute| unsupported!(attribute) }
            extension.element_children.each { |nested| unsupported!(nested) }
            read_extension(:element, extension, node, extension.content)
          end
        elsif entry.name == "description" || CHILDREN[node.name]&.include?(entry.name)
          check_vocabulary(entry)
        else
          unsupported!(entry)
        end
      end
    end

    def read_extension(kind, node, owner, text)
      rule = @rules[[kind, node.namespace&.href, node.name, owner.name]]
      unsupported!(node) unless rule
      extensions = @extensions[owner] ||= {}
      invalid!(node, "Conflicting extension #{rule.role.inspect}") if extensions.key?(rule.role)
      extensions[rule.role] = rule.handler.call(text.freeze).freeze
    end

    def metadata(node) = @extensions.fetch(node, {}).freeze

    def children(node, name)
      node.element_children.select { |entry| entry.namespace&.href == MODEL && entry.name == name }
    end

    def child(node, name)
      node.element_children.find { |entry| entry.namespace&.href == MODEL && entry.name == name }
    end

    def variable(node)
      entry = child(node, "variable")
      Variable.new(entry["id"], entry["name"], entry["typeRef"]) if entry
    end

    def decision(node)
      id = node["id"]
      invalid!(node, "A decision requires an id") if id.blank?
      literal = child(node, "literalExpression")
      table = child(node, "decisionTable")
      invalid!(node, "Expected a literal expression or decision table") unless literal || table

      requirements = children(node, "informationRequirement").map do |requirement|
        target = child(requirement, "requiredDecision") || child(requirement, "requiredInput")
        href = target["href"]
        invalid!(target, "Expected a local reference, got #{href.inspect}") unless href&.match?(/\A#[^#\s]+\z/)
        ref = href.delete_prefix("#")
        InformationRequirement.new(requirement["id"], target.name == "requiredInput" ? ref : nil,
          target.name == "requiredDecision" ? ref : nil)
      end
      Decision.new(id, node["name"], table && decision_table(table, id), variable(node),
        literal && expression(literal, "decision #{id.inspect}"), requirements.freeze, metadata(node))
    end

    def decision_table(node, id)
      policy = POLICIES[node["hitPolicy"] || "UNIQUE"]
      unsupported!(node.attribute("hitPolicy")) unless policy

      inputs = children(node, "input").map do |entry|
        label = entry["label"] || entry["id"]
        location = "input '#{label}'"
        source = child(entry, "inputExpression")
        if child(source, "text")&.content.blank?
          raise SyntaxError, "Input '#{label}' of decision #{id.inspect} is missing an input expression but it is required"
        end
        domain = child(entry, "inputValues")
        Input.new(entry["id"], entry["label"], expression(source, "decision #{id.inspect}, #{location}"),
          domain && expression(domain, "decision #{id.inspect}, #{location} values", unary: true))
      end
      outputs = children(node, "output").map do |entry|
        Output.new(entry["id"], entry["label"], entry["name"], entry["typeRef"])
      end
      if outputs.size > 1 && outputs.any? { |output| output.name.blank? }
        invalid!(node, "Each output in a multi-output table needs a name")
      end
      if outputs.map(&:name).uniq.size != outputs.size || outputs.any? { |output| output.name&.split(".", -1)&.any?(&:blank?) }
        invalid!(node, "Invalid or duplicate output names")
      end

      rules = children(node, "rule").map { |entry| rule(entry, id, inputs, outputs) }
      DecisionTable.new(node["id"], policy, inputs.freeze, outputs.freeze, rules.freeze)
    end

    def rule(node, id, inputs, outputs)
      location = "decision #{id.inspect}, rule #{node['id'].inspect}"
      tests = children(node, "inputEntry")
      values = children(node, "outputEntry")
      if tests.size != inputs.size || values.size != outputs.size
        invalid!(node, "Entry count does not match columns of #{location}")
      end
      entries = tests.map.with_index do |entry, i|
        expression(entry, "#{location}, input entry '#{inputs[i].label || inputs[i].id || i + 1}'", unary: true)
      end
      results = values.map.with_index do |entry, i|
        expression(entry, "#{location}, output entry '#{outputs[i].name || i + 1}'", optional: true)
      end
      Rule.new(id: node["id"], description: child(node, "description")&.content,
        input_entries: entries, output_entries: results)
    end

    def expression(node, location, unary: false, optional: false)
      klass = unary ? BPM::FEEL::UnaryTests : BPM::FEEL::LiteralExpression
      value = klass.new(id: node["id"], text: child(node, "text")&.content)
      BPM::DMN.compile!(value, location) unless optional && value.text.blank?
      value
    end

    def invalid!(node, message)
      raise InvalidDefinition.new(message, node: node)
    end

    def unsupported!(node)
      name = "{#{node.namespace&.href}}#{node.name}"
      if node.is_a?(Nokogiri::XML::Attr) && !node.namespace && %w[hitPolicy expressionLanguage typeLanguage].include?(node.name)
        name += "=#{node.value.inspect}"
      end
      raise UnsupportedInstruction.new("Unsupported DMN instruction #{name}", node: node)
    end
  end
end
