# frozen_string_literal: true

require_relative "values"

module BPM::DMN::TCK
  Result = Data.define(:file, :id, :status, :reason, :details, :features) do
    def key = "#{file}##{id}"
    def success? = status == "PASS"
  end

  class Runner
    include Values

    FEATURES = %w[decisionTable outputValues defaultOutputEntry requiredDecision inputData itemDefinition
      businessKnowledgeModel decisionService import context invocation functionDefinition list relation
      conditional filter for some every].freeze

    # These are exporter metadata on the official models. Bind them explicitly
    # in this profile so that they never become part of the default vocabulary.
    PROFILE = BPM::DMN::Engine.new(strict: true) do |config|
      config.feel_type_language("https://www.omg.org/spec/DMN/20240513/FEEL/")
      uri = "http://www.trisotech.com/2015/triso/modeling"
      {
        "constraintsType" => %w[allowedValues inputValues outputValues],
        "unparsed" => %w[literalExpression outputEntry],
        "expressionId" => %w[context encapsulatedLogic literalExpression],
        "displayName" => %w[inputData decision businessKnowledgeModel],
        "dynamicDecisionService" => %w[decisionService], "wholeModelService" => %w[decisionService]
      }.each do |attribute, owners|
        owners.each { |owner| config.metadata_attribute(uri, attribute, on: owner) }
      end
      config.metadata_attribute("http://www.drools.org/kie/dmn/1.2", "constraintType", on: "allowedValues")
      config.metadata_element(uri, "semanticLink", on: "decision")
      config.metadata_element(Values::TEST, "testCases", on: "definitions")
      %w[definitions decision businessKnowledgeModel].each do |owner|
        config.metadata_element("https://products.bfs-intra.net/milestones/vr/spec/20170328/dmndi.xsd",
          "container", on: owner)
      end
      config.attribute(uri, "logoChoice", on: "definitions", as: :logo, &:itself)
      config.attribute(uri, "useOutputTypeAsAnswer", on: "decision", as: :use_output_type_as_answer, &:itself)
    end

    def initialize(engine = PROFILE)
      @engine = engine
    end

    def run_file(path)
      doc = Nokogiri::XML(File.binread(path)) { |options| options.strict.nonet }
      raise "Unexpected test document #{path}" unless doc.at_xpath("/t:testCases", NS) && !doc.internal_subset

      model = nodes(doc.root, "modelName").first.text.strip
      raise "Invalid model path #{model}" unless File.basename(model) == model && model.end_with?(".dmn")

      file = path.split("/").last(3).join("/")
      cases = nodes(doc.root, "testCase")
      raise "No cases in #{file}" if cases.empty?
      ids = cases.map { |tc| tc["id"] }
      raise "Missing or duplicate test IDs in #{file}" if ids.any?(&:blank?) || ids.uniq.size != ids.size

      source = File.binread(File.join(File.dirname(path), model))
      features = model_features(source)
      begin
        options = features.include?("import") ? { imports: catalog(File.dirname(path)) } : {}
        definitions = @engine.compile(source, **options)
      rescue BPM::DMN::UnsupportedInstruction => error
        return cases.map { |tc| Result.new(file, tc["id"], "UNSUPPORTED", error.instruction, error.message, features) }
      rescue BPM::DMN::SyntaxError => error
        return cases.map { |tc| Result.new(file, tc["id"], "COMPILE_ERROR", error.class.name, error.message, features) }
      end

      cases.map do |test|
        status, reason, details = check(test, definitions)
        Result.new(file, test["id"], status, reason, details, features)
      end
    end

    private

    # This read-only inventory is independent of which instruction the
    # compiler rejects first. It never supplies data to the engine.
    def model_features(source)
      xml = Nokogiri::XML(source) { |options| options.strict.nonet }
      names = xml.xpath("//m:*", "m" => xml.root.namespace.href).map(&:name)
      (FEATURES & names).freeze
    end

    # Resolve imports from official sibling fixtures by namespace only.
    def catalog(directory)
      Dir.glob("*.dmn", base: directory).each_with_object({}) do |file, sources|
        xml = File.binread(File.join(directory, file))
        root = Nokogiri::XML(xml) { |options| options.strict.nonet }.root
        raise "Ambiguous TCK namespace #{root['namespace']}" if sources.key?(root["namespace"])
        sources[root["namespace"]] = xml
      end
    end

    def check(test, definitions)
      type = test["type"] || "decision"
      invocable = test["invocableName"]
      groups = nodes(test, "inputNode").group_by { |node| node["namespace"] || test["namespace"] || definitions.namespace }
      inputs = groups.transform_values { |group| named(group) }
      results = nodes(test, "resultNode")
      raise "No result nodes in #{test['id']}" if results.empty?

      if type != "decision"
        entries = case type
        when "decisionService" then definitions.decision_services
        when "bkm" then definitions.business_knowledge_models
        else return ["UNSUPPORTED", type, "Invocation of #{invocable}"]
        end
        entry = entries.find { |item| item.name == invocable }
        return ["FAIL", "invocable_lookup", invocable.to_s] unless entry
        outputs = type == "bkm" ? [invocable] : definitions.service_links(entry).outputs.map(&:name)
        unknown = results.map { |node| node["name"] } - outputs
        return ["FAIL", "output_lookup", unknown.inspect] if unknown.any?
        begin
          output = definitions.invoke(invocable, variables: inputs.fetch(definitions.namespace, {}), inputs_by_namespace: inputs)
        rescue BPM::FEEL::EvaluationError => error
          invocation_error = error
        end
      end

      failures = results.filter_map do |node|
        name = node["name"]
        discrepancy = compare(node) do
          if type == "decision"
            namespace = node["namespace"] || test["namespace"] || definitions.namespace
            owner = namespace == definitions.namespace ? definitions : definitions.imports[namespace]&.model
            decision = owner&.decision_by_name(name)
            if decision
              actual = @engine.decide(decision.id, definitions: owner, variables: inputs.fetch(namespace, {}),
                inputs_by_namespace: inputs)
              decision.literal_expression && decision.variable ? actual.fetch(decision.variable.name) : actual
            elsif owner&.decision_services&.any? { |entry| entry.name == name }
              owner.invoke(name, variables: inputs.fetch(namespace, {}), inputs_by_namespace: inputs)
            else
              return ["FAIL", "decision_lookup", "No decision named #{name.inspect} in #{namespace}"]
            end
          else
            raise invocation_error if invocation_error
            type == "bkm" ? output : output.fetch(name)
          end
        end
        [discrepancy.first, "#{name}: #{discrepancy.last}"] if discrepancy
      end
      return ["PASS", "", ""] if failures.empty?

      ["FAIL", failures.map(&:first).uniq.sort.join(","), failures.map(&:last).join(" | ")]
    end

    def compare(node)
      error_expected = %w[true 1].include?(node["errorResult"])
      begin
        actual = yield
      rescue BPM::FEEL::EvaluationError => error
        return if error_expected
        return ["evaluation_error", error.message]
      end

      return ["missing_error", "expected an evaluation error, got #{actual.inspect[0, 160]}"] if error_expected

      expected = value(nodes(node, "expected").first)
      return if same?(expected, actual)

      ["value", "expected #{expected.inspect[0, 160]}, got #{actual.inspect[0, 160]}"]
    end
  end
end
