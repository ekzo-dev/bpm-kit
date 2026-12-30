# frozen_string_literal: true

module BPM::DMN
  class Compiler
    include ExpressionCompiler

    MODEL = "https://www.omg.org/spec/DMN/20191111/MODEL/"
    FEEL_URI = BPM::FEEL::URI
    DIAGRAM = "https://www.omg.org/spec/DMN/20191111/DMNDI/"
    XSI = "http://www.w3.org/2001/XMLSchema-instance"

    # Select a matching local schema and vocabulary from the root namespace.
    # A model cannot switch versions by rebinding a prefix on a descendant.
    Vocabulary = Data.define(:model, :diagram, :feel, :schema, :version)
    VOCABULARIES = {
      "DMN13.xsd" => %w[1.3 20191111 20191111],
      "DMN14.xsd" => %w[1.4 20211108 20191111],
      "DMN15.xsd" => %w[1.5 20230324 20230324],
      "DMN16.xsd" => %w[1.6 20240513 20230324]
    }.to_h do |file, (version, model, diagram)|
      schema = File.open(File.join(__dir__, "schema", file)) { |io| Nokogiri::XML::Schema(io) }
      base = "https://www.omg.org/spec/DMN"
      uri = "#{base}/#{model}/MODEL/".freeze
      [uri, Vocabulary.new(uri, "#{base}/#{diagram}/DMNDI/".freeze, "#{base}/#{model}/FEEL/".freeze, schema, version)]
    end.freeze
    RESERVED = (VOCABULARIES.values.flat_map { |v| [v.model, v.diagram, v.feel] } +
      [BPM::FEEL::BFEEL_URI, "http://www.omg.org/spec/DMN/20180521/DI/", "http://www.omg.org/spec/DMN/20180521/DC/",
        XSI, "http://www.w3.org/XML/1998/namespace"]).freeze
    POLICIES = { "UNIQUE" => :unique, "FIRST" => :first, "ANY" => :any,
      "PRIORITY" => :priority, "OUTPUT ORDER" => :output_order,
      "RULE ORDER" => :rule_order, "COLLECT" => :collect }.freeze
    CHILDREN = {
      "definitions" => %w[decision inputData itemDefinition import businessKnowledgeModel decisionService
        knowledgeSource organizationUnit performanceIndicator elementCollection textAnnotation group association],
      "elementCollection" => %w[drgElement], "textAnnotation" => %w[text],
      "organizationUnit" => %w[decisionMade decisionOwned], "performanceIndicator" => %w[impactingDecision],
      "association" => %w[sourceRef targetRef], "knowledgeSource" => %w[type authorityRequirement owner],
      "authorityRequirement" => %w[requiredAuthority requiredInput requiredDecision],
      "knowledgeRequirement" => %w[requiredKnowledge],
      "businessKnowledgeModel" => %w[variable encapsulatedLogic knowledgeRequirement authorityRequirement],
      "decisionService" => %w[variable encapsulatedDecision inputDecision inputData outputDecision],
      "itemDefinition" => %w[typeRef itemComponent allowedValues typeConstraint functionItem],
      "itemComponent" => %w[typeRef itemComponent allowedValues typeConstraint functionItem],
      "functionItem" => %w[parameters],
      "allowedValues" => %w[text], "typeConstraint" => %w[text],
      "output" => %w[outputValues defaultOutputEntry],
      "outputValues" => %w[text], "defaultOutputEntry" => %w[text],
      "inputData" => %w[variable],
      "decision" => %w[variable informationRequirement question allowedAnswers knowledgeRequirement authorityRequirement
        supportedObjective impactedPerformanceIndicator decisionMaker decisionOwner usingProcess usingTask] + EXPRESSIONS,
      "informationRequirement" => %w[requiredDecision requiredInput],
      "decisionTable" => %w[input output rule annotation],
      "input" => %w[inputExpression inputValues],
      "rule" => %w[inputEntry outputEntry annotationEntry], "annotationEntry" => %w[text],
      "inputEntry" => %w[text], "outputEntry" => %w[text], "inputValues" => %w[text],
      "inputExpression" => %w[text], "literalExpression" => %w[text]
    }.merge(BOXED_CHILDREN).transform_values(&:freeze).freeze

    attr_reader :model, :root

    def initialize(engine, rules)
      @engine = engine
      @rules = rules
      @extensions = {}
      @ids = {}
    end

    def read(source)
      xml = document(source)
      @root = xml.root
      @vocabulary = VOCABULARIES[root.namespace&.href]
      unsupported!(root) unless @vocabulary && root.name == "definitions"
      check_vocabulary(root)
      if (error = @vocabulary.schema.validate(xml).first)
        raise InvalidDefinition.new(error.message.strip, line: error.line)
      end

      @language = root["expressionLanguage"] == BPM::FEEL::BFEEL_URI ? :bfeel : :feel
      @expression_options = { options: @engine.expression_options, version: @vocabulary.version, language: @language }.freeze
      @imports = {}
      @types = Types.new({}, @imports, @engine.strict)
      @model = Definitions.new(engine: @engine, types: @types, id: root["id"], name: root["name"],
        namespace: root["namespace"], exporter: root["exporter"], exporter_version: root["exporterVersion"],
        extensions: metadata(root), language: @language)
    end

    def load_imports
      names = []
      children(root, "import").each do |node|
        unsupported!(node.attribute("importType")) unless VOCABULARIES.key?(node["importType"])
        namespace = node["namespace"]
        name = node["name"].to_s
        if @imports.key?(namespace) || (!name.empty? && @imports.values.any? { |entry| entry.name == name })
          invalid!(node, "Duplicate import #{namespace.inspect}")
        end
        target, exported = yield namespace
        names.concat(exported)
        @imports[namespace] = Import.new(name, target)
      end
      @names = Names.new(root, @vocabulary.model, names)
      items = children(root, "itemDefinition").map { |entry| item_type(entry) }
      @types.items.merge!(index(items, root))
    end

    def exported_names
      root.element_children.filter_map do |entry|
        entry["name"] if %w[decision inputData businessKnowledgeModel decisionService].include?(entry.name)
      end
    end

    def compile_nodes
      @types.validate!
      model.set_nodes(
        business_knowledge_models: children(root, "businessKnowledgeModel").map { |node| knowledge_model(node) },
        decision_services: children(root, "decisionService").map { |node| service(node) },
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
          # A schema hint is metadata. Never fetch a location from the model.
          next if attribute.namespace.href == XSI && attribute.name == "schemaLocation"
          read_extension(:attribute, attribute, node, attribute.value)
        elsif attribute.name == "expressionLanguage"
          next if @vocabulary.version == "1.6" && attribute.value == BPM::FEEL::BFEEL_URI
          unsupported!(attribute) unless attribute.value == @vocabulary.feel
        elsif attribute.name == "typeLanguage"
          unsupported!(attribute) unless attribute.value == @vocabulary.feel || @rules.key?([:type_language, attribute.value])
        end
      end
      node.element_children.each do |entry|
        uri = entry.namespace&.href
        next if node.name == "definitions" && uri == @vocabulary.diagram && entry.name == "DMNDI"
        unsupported!(entry) unless uri == @vocabulary.model
        if entry.name == "extensionElements"
          entry.attribute_nodes.each { |attribute| unsupported!(attribute) }
          entry.element_children.each do |extension|
            rule = @rules[[:element, extension.namespace&.href, extension.name, node.name]]
            next if rule && rule.role.nil?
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
      return if rule.role.nil?
      extensions = @extensions[owner] ||= {}
      invalid!(node, "Conflicting extension #{rule.role.inspect}") if extensions.key?(rule.role)
      extensions[rule.role] = rule.handler.call(text.freeze).freeze
    end

    def metadata(node) = @extensions.fetch(node, {}).freeze

    def children(node, name)
      node.element_children.select { |entry| entry.namespace&.href == @vocabulary.model && entry.name == name }
    end

    def child(node, name)
      node.element_children.find { |entry| entry.namespace&.href == @vocabulary.model && entry.name == name }
    end

    def index(records, node)
      records.each_with_object({}) do |item, by_name|
        invalid!(node, "Duplicate or missing name #{item.name.inspect}") if item.name.blank? || by_name.key?(item.name)
        by_name[item.name] = item
      end.freeze
    end

    def item_type(node)
      parts = children(node, "itemComponent").map { |part| item_type(part) }
      index(parts, node)
      constraints = %w[allowedValues typeConstraint].filter_map do |name|
        entry = child(node, name)
        expression(entry, "type #{node['name']}", unary: true) if entry
      end
      if (fn = child(node, "functionItem"))
        params = children(fn, "parameters").map { |p| Variable.new(p["id"], p["name"], p["typeRef"]) }
        index(params, fn)
        signature = Signature.new(params, fn["outputTypeRef"])
      end
      ItemType.new(node["name"], child(node, "typeRef")&.content&.strip,
        %w[true 1].include?(node["isCollection"]), parts, constraints, signature)
    end

    def type_ref(entry)
      type = entry["typeRef"].presence
      @types.resolve(type) if type
      type
    end

    def variable(node)
      entry = child(node, "variable")
      Variable.new(entry["id"], entry["name"], type_ref(entry)) if entry
    end

    def reference(target, kind)
      namespace, separator, id = target["href"].to_s.rpartition("#")
      invalid!(target, "Invalid reference #{target['href'].inspect}") if separator.empty? || id.blank? || namespace.include?("#")
      Reference.new(kind, namespace.presence, id)
    end

    def knowledge(node)
      children(node, "knowledgeRequirement").map { |req| reference(child(req, "requiredKnowledge"), :knowledge) }
    end

    def knowledge_model(node)
      entry = child(node, "encapsulatedLogic")
      invalid!(node, "Missing encapsulated logic") unless entry
      Knowledge.new(node["id"] || "name:#{node['name']}", node["name"], variable(node), boxed(entry, node["id"]), knowledge(node))
    end

    def service(node)
      refs = lambda { |tag, kind| children(node, tag).map { |entry| reference(entry, kind) } }
      inputs = refs.call("inputData", :input) + refs.call("inputDecision", :decision)
      DecisionService.new(node["id"] || "name:#{node['name']}", node["name"], variable(node), inputs,
        refs.call("outputDecision", :decision), refs.call("encapsulatedDecision", :decision))
    end

    def decision(node)
      # The XML ID is optional. Use a reserved lookup key
      # for these decisions without letting href resolve a synthetic ID.
      id = node["id"] || "name:#{node['name']}"
      requirements = children(node, "informationRequirement").map do |requirement|
        target = child(requirement, "requiredDecision") || child(requirement, "requiredInput")
        kind = target.name == "requiredInput" ? :input : :decision
        InformationRequirement.new(requirement["id"], reference(target, kind))
      end
      logic = body(node, id, optional: true)
      Decision.new(id, node["name"], logic, variable(node), requirements, knowledge(node), metadata(node), @types)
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
          domain && expression(domain, "decision #{id.inspect}, #{location} values", unary: true), type_ref(source))
      end
      outputs = children(node, "output").map do |entry|
        domain = child(entry, "outputValues")
        fallback = child(entry, "defaultOutputEntry")
        values = domain && expression(domain, "output values of #{id}", unary: true)
        priorities = []
        if values && %i[priority output_order].include?(policy)
          tests = values.tree.to_ast
          invalid!(entry, "Expected ordered output values") unless tests[:type] == "unary tests"
          priorities = tests.fetch(:tests).map do |test|
            case test[:type]
            when "string", "boolean", "number", "null" then test[:value]
            when "temporal" then test[:value] || invalid!(entry, "Expected a temporal literal")
            when "negation"
              invalid!(entry, "Expected a number") unless test[:value][:type] == "number"
              -test[:value][:value]
            else invalid!(entry, "Expected literal priorities")
            end
          end
        end
        Output.new(id: entry["id"], label: entry["label"], name: entry["name"], type_ref: type_ref(entry),
          domain: values, priorities: priorities, default: fallback && expression(fallback, "default output of #{id}"))
      end
      if outputs.size > 1 && outputs.any? { |output| output.name.blank? }
        invalid!(node, "Each output in a multi-output table needs a name")
      end
      if outputs.map(&:name).uniq.size != outputs.size || outputs.any? { |output| output.name&.split(".", -1)&.any?(&:blank?) }
        invalid!(node, "Invalid or duplicate output names")
      end

      if node["aggregation"] && (policy != :collect || outputs.size != 1)
        invalid!(node, "Aggregation requires COLLECT with one output")
      end
      if %i[priority output_order].include?(policy) && outputs.none? { |output| output.priorities.any? }
        invalid!(node, "An ordered policy requires output values")
      end
      rules = children(node, "rule").map { |entry| rule(entry, id, inputs, outputs) }
      DecisionTable.new(node["id"], policy, inputs.freeze, outputs.freeze, rules.freeze, node["aggregation"], @types, @language)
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

    def expression_options(node)
      uri = node["expressionLanguage"]
      return @expression_options unless uri

      @expression_options.merge(language: uri == BPM::FEEL::BFEEL_URI ? :bfeel : :feel)
    end

    def expression(node, location, unary: false, optional: false)
      klass = unary ? BPM::FEEL::UnaryTests : BPM::FEEL::LiteralExpression
      source = child(node, "text")&.content
      value = klass.new(id: node["id"], text: source && @names.escape(source, @locals), **expression_options(node))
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
