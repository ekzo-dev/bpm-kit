# frozen_string_literal: true

require "test_helper"

class DmnCompilerTest < Minitest::Spec
  MODEL = BPM::DMN::Compiler::MODEL

  def standard
    @standard ||= BPM::DMN::Engine.new
  end

  def document(content, attrs: "")
    <<~XML
      <definitions xmlns="#{MODEL}" xmlns:d="#{MODEL}" xmlns:e="urn:example"
          id="defs" name="Example" namespace="urn:orders" #{attrs}>
        #{content}
      </definitions>
    XML
  end

  def literal(id, text, requirements: "", attrs: "")
    <<~XML
      <d:decision id="#{id}" name="#{id}" #{attrs}>
        #{requirements}
        <d:literalExpression><d:text>#{text}</d:text></d:literalExpression>
      </d:decision>
    XML
  end

  def depends_on(*ids)
    ids.map { |id| %(<informationRequirement><requiredDecision href="##{id}"/></informationRequirement>) }.join
  end

  def table(policy: "FIRST", value: "1", other: "2")
    document(<<~XML)
      <decision id="total" name="total">
        <decisionTable id="prices" hitPolicy="#{policy}">
          <output name="price"/>
          <rule id="a"><outputEntry><text>#{value}</text></outputEntry></rule>
          <rule id="b"><outputEntry><text>#{other}</text></outputEntry></rule>
        </decisionTable>
      </decision>
    XML
  end

  it "accepts aliases and CDATA and evaluates without BPMN or an intermediate conversion" do
    xml = document(literal("total", "cost + <![CDATA[2]]>"))
    result = BPM::DMN.decide("total", definitions_xml: StringIO.new(xml), variables: { cost: 40 })
    assert_equal 42, result
    assert_equal 3, BPM::DMN.definitions_from_xml(Nokogiri::XML(xml)).evaluate("total", variables: { cost: 1 })
    refute defined?(XmlHasher)
    refute defined?(BPM::BPMN)
  end

  it "selects the schema and vocabulary by the model URI and ignores external schema hints" do
    source = document(literal("ok", "1 + 2"), attrs: <<~ATTRS)
      xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
      xsi:schemaLocation="#{MODEL} https://invalid.example/untrusted.xsd"
      expressionLanguage="#{BPM::FEEL::URI}"
    ATTRS
    %w[20191111 20211108 20230324 20240513].each do |date|
      xml = source.gsub("20191111", date)
      assert standard.accept?(Nokogiri::XML(xml).root)
      assert_equal 3, standard.compile(xml).evaluate("ok")
      assert_raises(BPM::DMN::InvalidDefinition) { standard.compile(xml.sub('id="ok"', 'id="1invalid"')) }
      assert_raises(BPM::DMN::UnsupportedInstruction) { standard.compile(xml.sub("xsi:schemaLocation", "e:schemaLocation")) }
    end
    v15 = source.gsub("20191111", "20230324")
    wrong = v15.sub(%(xmlns:d="#{MODEL.sub("20191111", "20230324")}"), %(xmlns:d="#{MODEL}"))
    assert_raises(BPM::DMN::UnsupportedInstruction) { standard.compile(wrong) }
    assert_raises(BPM::DMN::UnsupportedInstruction) { standard.compile(source.sub("20191111/FEEL", "20230324/FEEL")) }
    unknown = source.gsub("20191111", "20991231")
    refute standard.accept?(Nokogiri::XML(unknown).root)
    assert_raises(BPM::DMN::UnsupportedInstruction) { standard.compile(unknown) }
    assert_raises(ArgumentError) do
      BPM::DMN::Engine.new do |config|
        config.attribute(MODEL.sub("20191111", "20230324"), "foo", on: "decision", as: :foo, &:itself)
      end
    end
  end

  it "rejects foreign elements, hiding a second namespace in a child, and exact-name collisions" do
    xml = document(literal("total", "2"))
    [xml.sub('xmlns="', 'xmlns="urn:bad:'),
      xml.gsub("d:decision", "e:decision"), xml.gsub("d:text", "e:text"),
      xml.sub("<d:literalExpression>", '<d:literalExpression xmlns:d="urn:bad">'),
      xml.gsub("d:text", "d:Text"), table.gsub("outputEntry", "e:outputEntry")].each do |source|
      assert_raises(BPM::DMN::UnsupportedInstruction) { standard.compile(source) }
    end
    ['id="total" e:id="forged"', 'e:id="forged" id="total"'].each do |attributes|
      error = assert_raises(BPM::DMN::UnsupportedInstruction) { standard.compile(xml.sub('id="total"', attributes)) }
      assert_equal "urn:example", error.namespace
      assert_equal "id", error.instruction
      assert_equal "total", error.element_id
      assert_operator error.line, :>, 0
    end
    assert_raises(BPM::DMN::UnsupportedInstruction) { standard.compile(table.sub("hitPolicy=", 'e:hitPolicy="ANY" hitPolicy=')) }
  end

  it "checks extension scope and keeps vendor support local to an engine" do
    xml = fixture_source("test.dmn")
    assert_raises(BPM::DMN::UnsupportedInstruction) { standard.compile(xml) }
    assert_equal "Camunda Cloud", dmn.compile(xml).execution_platform
    assert_raises(BPM::DMN::UnsupportedInstruction) do
      dmn.compile(xml.sub(BPM::DMN::CamundaModeler::URI, "urn:forged"))
    end

    extension = "<extensionElements><e:text>manual</e:text></extensionElements>"
    xml = document(literal("total", "42", attrs: 'e:id="internal"', requirements: extension))
    profile = BPM::DMN::Engine.new do |config|
      config.attribute("urn:example", "id", on: "decision", as: :internal_id, &:itself)
      config.element("urn:example", "text", on: "decision", as: :comment, &:upcase)
    end
    model = profile.compile(xml)
    assert_equal 42, model.evaluate("total")
    assert_equal({ internal_id: "internal", comment: "MANUAL" }, model.decision_by_id("total").extensions)
    assert_raises(BPM::DMN::UnsupportedInstruction) { dmn.compile(xml) }
    assert_raises(BPM::DMN::UnsupportedInstruction) { profile.compile(xml.sub("manual", "<e:text/>")) }
    assert_raises(BPM::DMN::UnsupportedInstruction) { profile.compile(xml.sub('id="defs"', 'id="defs" e:id="x"')) }
  end

  it "rejects broken XML, DTDs, duplicate IDs and invalid schema content" do
    xml = document(literal("total", "2"))
    [xml + "<bad>", Nokogiri::XML(xml + "<bad>"), "<!DOCTYPE definitions>" + xml,
      xml.sub('name="Example"', ""), xml.sub('id="total"', 'id="defs"'),
      xml.sub('id="total"', 'id="invalid id"')].each do |source|
      assert_raises(BPM::DMN::InvalidDefinition) { standard.compile(source) }
    end
  end

  it "resolves forward and shared dependencies without mutating input variables" do
    xml = document(literal("total", "left + right", requirements: depends_on("left", "right")) +
      literal("left", "base + 1", requirements: depends_on("base")) +
      literal("right", "base * 2", requirements: depends_on("base")) + literal("base", "amount"))
    model = standard.compile(xml)
    variables = { amount: 10 }.freeze
    assert_equal 31, model.evaluate("total", variables: variables)
    assert_equal 7, model.evaluate("total", variables: { amount: 2 })
    assert_equal({ amount: 10 }, variables)
    assert model.frozen?
    assert_raises(FrozenError) { model.decisions.clear }
    assert_raises(BPM::DMN::EvaluationError) { model.evaluate("unknown") }
  end

  it "fails at compilation on cycles, foreign references and missing dependencies" do
    a = literal("a", "1", requirements: depends_on("b"))
    b = literal("b", "1", requirements: depends_on("a"))
    [a, a + b, a.sub("#b", "other.dmn#b"), a.sub("requiredDecision", "requiredInput")].each do |source|
      assert_raises(BPM::DMN::InvalidDefinition) { standard.compile(document(source)) }
    end
  end

  it "rejects unsupported constructs instead of applying another policy or language" do
    assert_raises(BPM::DMN::InvalidDefinition) { standard.compile(table(policy: "PRIORITY")) }
    assert_raises(BPM::DMN::InvalidDefinition) { standard.compile(table(policy: "UNKNOWN")) }
    [table.sub("outputEntry>", 'outputEntry expressionLanguage="urn:other">'),
      table.sub('namespace="urn:orders"', 'namespace="urn:orders" expressionLanguage="urn:other"'),
      table.sub("outputEntry>", 'outputEntry typeLanguage="urn:other">')].each do |xml|
      assert_raises(BPM::DMN::UnsupportedInstruction) { standard.compile(xml) }
    end
    assert_raises(BPM::DMN::InvalidDefinition) { standard.compile(table.sub('<output name="price"/>', '<output name="price"/><output name="tax"/>')) }
  end

  it "distinguishes single and multi-result policies and detects ambiguity" do
    assert_equal({ "price" => 1 }, standard.compile(table).evaluate("total"))
    assert_equal({ "price" => 1 }, standard.compile(table(policy: "ANY", other: "1")).evaluate("total"))
    %w[UNIQUE ANY].each do |policy|
      assert_raises(BPM::DMN::EvaluationError) { standard.compile(table(policy: policy)).evaluate("total") }
    end
    ["RULE ORDER", "COLLECT"].each do |policy|
      assert_equal [{ "price" => 1 }, { "price" => 2 }], standard.compile(table(policy: policy)).evaluate("total")
    end
  end

  it "compiles the full DMN corpus and supports unnamed scalar output" do
    Dir[File.join(__dir__, "fixtures/files/*.dmn")].each do |path|
      if path.end_with?("test_empty_input_expression.dmn")
        assert_raises(BPM::DMN::SyntaxError) { dmn.compile(File.read(path)) }
      else
        assert_instance_of BPM::DMN::Definitions, dmn.compile(File.read(path)), path
      end
    end
    model = dmn.compile(fixture_source("dinner.dmn"))
    result = model.evaluate("beverages_decision", variables: { season: "Fall", guests: 2, children: true })
    assert_includes result, "Bourbon"
  end
end
