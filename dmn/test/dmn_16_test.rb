# frozen_string_literal: true

require "test_helper"

class Dmn16Test < Minitest::Test
  DMN = BPM::DMN
  BASE = "https://www.omg.org/spec/DMN/20240513"

  def setup
    @engine = DMN::Engine.new(strict: true)
  end

  def model(content)
    <<~XML
      <definitions xmlns="#{BASE}/MODEL/" name="Order" namespace="urn:order"
                   expressionLanguage="#{BASE}/FEEL/" typeLanguage="#{BASE}/FEEL/">
        #{content}
      </definitions>
    XML
  end

  def literal(text)
    "<literalExpression><text>#{text}</text></literalExpression>"
  end

  # Sections 6.3, 7.3, 8.2, 9.5 and 10.4. Exercise the entire graph through
  # both entry points, including a named input and an encapsulated decision.
  def test_service_uses_typed_input_a_unary_interval_and_a_default
    xml = model(<<~XML)
      <itemDefinition name="Amount">
        <typeRef>number</typeRef><allowedValues><text>&gt;= 0</text></allowedValues>
      </itemDefinition>
      <inputData id="input" name="unit price"><variable name="unit price" typeRef="Amount"/></inputData>
      <decision name="rounded" id="amount">
        <informationRequirement><requiredInput href="#input"/></informationRequirement>
        #{literal("round half up(unit price)")}
      </decision>
      <decision name="band" id="band">
        <informationRequirement><requiredDecision href="#amount"/></informationRequirement>
        <decisionTable hitPolicy="UNIQUE">
          <input><inputExpression typeRef="number"><text>rounded</text></inputExpression></input>
          <output typeRef="string">
            <outputValues><text>"in", "out"</text></outputValues>
            <defaultOutputEntry><text>"out"</text></defaultOutputEntry>
          </output>
          <rule>
            <inputEntry><text>[5..10)</text></inputEntry>
            <outputEntry><text>"in"</text></outputEntry>
          </rule>
        </decisionTable>
      </decision>
      <decisionService name="quote" id="service">
        <outputDecision href="#band"/>
        <encapsulatedDecision href="#amount"/>
        <inputData href="#input"/>
      </decisionService>
    XML
    compiled = @engine.compile(xml)
    assert_equal "in", compiled.evaluate("band", variables: { "unit price" => 4.5 })
    assert_equal({ "band" => "out" }, compiled.invoke("quote", variables: { "unit price" => 9.5 }))
    assert_equal({ "band" => "in" }, compiled.invoke("quote", variables: { "unit price" => 9.4 }))
    assert_raises(DMN::EvaluationError) { compiled.evaluate("band", variables: { "unit price" => -1 }) }
    assert_raises(DMN::InvalidDefinition) { @engine.compile(xml.sub("#amount", "#missing")) }
    assert_raises(DMN::InvalidDefinition) { @engine.compile(xml.sub("#amount", "#band")) }
  end

  def test_boxed_context_and_named_invocation_use_the_model_edition
    xml = model(<<~XML)
      <decision id="d" name="result">
        <context>
          <contextEntry>
            <variable name="stamp"/>
            <invocation>
              #{literal("date and time")}
              <binding><parameter name="timezone"/>#{literal('"+02:00"')}</binding>
              <binding><parameter name="time"/>#{literal('@"02:00:00"')}</binding>
              <binding><parameter name="date"/>#{literal('@"1970-01-01"')}</binding>
            </invocation>
          </contextEntry>
          <contextEntry>
            #{literal('{x: {n: number(5)}, y: {n: stamp.value}}...n')}
          </contextEntry>
        </context>
      </decision>
    XML
    assert_equal [5, 0], @engine.compile(xml).evaluate("d")
    wrong = @engine.compile(xml.sub('name="timezone"', 'name="zone"'))
    assert_raises(DMN::EvaluationError) { wrong.evaluate("d") }
    assert_raises(DMN::SyntaxError) { @engine.compile(xml.gsub("20240513", "20230324")) }
    assert_equal [5, 0], @engine.compile(xml.sub("/FEEL/", "/B-FEEL/")).evaluate("d")
    override = xml.sub("<literalExpression>", %(<literalExpression expressionLanguage="#{BASE}/B-FEEL/">))
    assert_equal [5, 0], @engine.compile(override).evaluate("d")
    assert_raises(DMN::UnsupportedInstruction) { @engine.compile(override.sub("/B-FEEL/", "/Unknown/")) }
  end

  def test_imports_keep_their_own_version_for_identical_expressions
    expression = literal("number(5)")
    other = model(%(<decision name="value" id="v">#{expression}</decision>))
      .gsub("20240513", "20230324").sub("urn:order", "urn:legacy")
    xml = model(<<~XML)
      <import name="legacy" namespace="urn:legacy" importType="https://www.omg.org/spec/DMN/20230324/MODEL/"/>
      <decision name="result" id="d">
        <informationRequirement><requiredDecision href="urn:legacy#v"/></informationRequirement>
        <list>#{expression}#{literal("legacy.value")}</list>
      </decision>
    XML
    engine = DMN::Engine.new(strict: false)
    assert_equal [5, nil], engine.compile(xml, imports: { "urn:legacy" => other }).evaluate("d")
  end

  def test_boxed_rounding_and_unary_tests_use_the_model_edition
    xml = model(<<~XML)
      <decision name="rounded" id="d">
        <invocation>
          #{literal("round half up")}
          <binding><parameter name="n"/>#{literal("5.5")}</binding>
        </invocation>
      </decision>
      <decision name="matches" id="match">
        <decisionTable>
          <input><inputExpression><text>6</text></inputExpression></input>
          <output/>
          <rule>
            <inputEntry><text>? = round half up(5.5)</text></inputEntry>
            <outputEntry><text>true</text></outputEntry>
          </rule>
        </decisionTable>
      </decision>
    XML
    compiled = @engine.compile(xml)
    assert_equal 6, compiled.evaluate("d")
    assert_equal true, compiled.evaluate("match")
    legacy = @engine.compile(xml.gsub("20240513", "20230324"))
    assert_raises(DMN::EvaluationError) { legacy.evaluate("d") }
    assert_raises(BPM::FEEL::EvaluationError) { legacy.evaluate("match") }
  end
end
