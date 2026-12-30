# frozen_string_literal: true

require "test_helper"

class DmnBFeelTest < Minitest::Test
  DMN = BPM::DMN
  BASE = "https://www.omg.org/spec/DMN/20240513"
  FEEL = "#{BASE}/FEEL/"
  BFEEL = "#{BASE}/B-FEEL/"

  def setup
    @engine = DMN::Engine.new(strict: true)
  end

  def model(content, language: BFEEL, namespace: "urn:order")
    <<~XML
      <definitions xmlns="#{BASE}/MODEL/" name="Order" namespace="#{namespace}"
                   #{%(expressionLanguage="#{language}") if language}>
        #{content}
      </definitions>
    XML
  end

  def literal(text, language: nil)
    %(<literalExpression #{%(expressionLanguage="#{language}") if language}><text>#{text}</text></literalExpression>)
  end

  def decision(body, id: "d", name: "result")
    %(<decision name="#{name}" id="#{id}">#{body}</decision>)
  end

  def test_default_and_local_overrides_do_not_leak_between_expressions
    expression = "12 + null"
    body = decision(<<~XML)
      <list>
        #{literal(expression)}
        #{literal(expression, language: FEEL)}
        #{literal(expression, language: BFEEL)}
        #{literal(expression)}
      </list>
    XML
    engine = DMN::Engine.new(strict: false)
    business = engine.compile(model(body))
    normal = engine.compile(model(body, language: nil))
    assert_equal :bfeel, business.language
    assert_equal :feel, normal.language
    assert_equal [12, nil, 12, 12], business.evaluate("d")
    assert_equal [nil, nil, 12, nil], normal.evaluate("d")
    assert_equal [12, nil, 12, 12], business.evaluate("d")
    assert_raises(BPM::FEEL::EvaluationError) { @engine.compile(model(body)).evaluate("d") }
  end

  def test_imported_decisions_own_their_language_and_warnings
    expression = 'number("bad")'
    imported = model(decision(literal(expression), name: "amount"), namespace: "urn:amounts")
    source = model(<<~XML, language: FEEL)
      <import name="other" namespace="urn:amounts" importType="#{BASE}/MODEL/"/>
      <decision name="answer" id="d">
        <informationRequirement><requiredDecision href="urn:amounts#d"/></informationRequirement>
        <list>#{literal(expression)}#{literal("other.amount")}</list>
      </decision>
    XML
    engine = DMN::Engine.new(strict: false)
    compiled = engine.compile(source, imports: { "urn:amounts" => imported })
    warnings = []
    assert_equal [nil, 0], engine.decide("d", definitions: compiled, warnings: warnings)
    assert_equal [expression, expression], warnings.map(&:expression)
    assert_equal :bfeel, compiled.imports.fetch("urn:amounts").model.language
    assert_equal [nil, 0], compiled.evaluate("d")
    assert_equal 2, warnings.size
  end

  def test_named_boxed_invocation_uses_the_callee_language
    body = decision(<<~XML)
      <invocation>
        #{literal("number", language: BFEEL)}
        <binding><parameter name="from"/>#{literal('"invalid"')}</binding>
      </invocation>
    XML
    xml = model(body, language: FEEL)
    warnings = []
    assert_equal 0, DMN.decide("d", definitions_xml: xml, engine: @engine, warnings: warnings)
    assert_equal [:invalid_argument], warnings.map(&:reason)
    assert_nil @engine.compile(xml.sub(BFEEL, FEEL)).evaluate("d")
    assert_raises(DMN::EvaluationError) { @engine.compile(xml.sub('name="from"', 'name="other"')).evaluate("d") }
  end

  def test_collect_sum_uses_the_table_language_and_keeps_count
    body = decision(<<~XML)
      <decisionTable hitPolicy="COLLECT" aggregation="SUM">
        <output/>
        <rule><outputEntry><text>2</text></outputEntry></rule>
        <rule><outputEntry expressionLanguage="#{FEEL}"><text>null</text></outputEntry></rule>
        <rule><outputEntry><text>"3"</text></outputEntry></rule>
        <rule><outputEntry><text>7</text></outputEntry></rule>
      </decisionTable>
    XML
    warnings = []
    table = @engine.compile(model(body))
    assert_equal 9, table.evaluate("d", warnings: warnings, variables: { sum: ->(*) { 999 } })
    assert_equal [:invalid_argument], warnings.map(&:reason)
    assert_equal 4, @engine.compile(model(body.sub("SUM", "COUNT"))).evaluate("d")
    assert_equal 0, @engine.compile(model(body.gsub(/>2<|>7</, ">null<"))).evaluate("d")
    assert_raises(DMN::EvaluationError) { @engine.compile(model(body, language: FEEL)).evaluate("d") }
  end

  def test_unary_tests_inputs_outputs_and_default_results
    xml = model(decision(<<~XML))
      <decisionTable>
        <input>
          <inputExpression expressionLanguage="#{BFEEL}"><text>price - discount</text></inputExpression>
          <inputValues expressionLanguage="#{BFEEL}"><text>? != "other"</text></inputValues>
        </input>
        <output>
          <outputValues expressionLanguage="#{BFEEL}"><text>? != "other"</text></outputValues>
          <defaultOutputEntry expressionLanguage="#{BFEEL}"><text>100 + null</text></defaultOutputEntry>
        </output>
        <rule>
          <inputEntry expressionLanguage="#{BFEEL}"><text>? &gt; 3 + null</text></inputEntry>
          <outputEntry expressionLanguage="#{BFEEL}"><text>price + null</text></outputEntry>
        </rule>
      </decisionTable>
    XML
    xml = xml.sub(BFEEL, FEEL)
    model = @engine.compile(xml)
    assert_equal 7, model.evaluate("d", variables: { price: 7, discount: nil })
    assert_equal 100, model.evaluate("d", variables: { price: 1, discount: nil })
    assert_equal 100, model.evaluate("d", variables: { price: 7, discount: 5 })
  end

  def test_service_warnings_are_local_to_each_evaluation
    xml = model(<<~XML)
      #{decision(literal('number("invalid")'))}
      <decisionService name="quote" id="service">
        <outputDecision href="#d"/>
      </decisionService>
    XML
    compiled = @engine.compile(xml)
    runs = 4.times.map do
      Thread.new do
        warnings = []
        output = compiled.invoke("quote", warnings: warnings)
        [output, warnings.map(&:expression)]
      end
    end
    runs.map(&:value).each do |result, expressions|
      assert_equal({ "result" => 0 }, result)
      assert_equal ['number("invalid")'], expressions
    end
    warnings = []
    broken = @engine.compile(xml.sub('number("invalid")', 'number("invalid") + missing'))
    assert_raises(BPM::FEEL::EvaluationError) { broken.invoke("quote", warnings: warnings) }
    assert_equal [:invalid_argument, :unknown_variable], warnings.map(&:reason)
    compiled.invoke("quote")
    assert_equal 2, warnings.length
  end

  def test_only_the_standard_16_expression_uri_is_allowed
    body = decision(literal("1 + null"))
    assert_equal 1, @engine.compile(model(body)).evaluate("d")
    [model(body).sub("/B-FEEL/", "/b-feel/"), model(body).sub("20240513", "20230324"),
     model(body).sub("expressionLanguage", "typeLanguage"),
     model(body).sub("/B-FEEL/", "/B-FEEL"), model(body).sub("/B-FEEL/", "/unknown/")].each do |xml|
      assert_raises(DMN::UnsupportedInstruction) { @engine.compile(xml) }
    end
    assert_raises(ArgumentError) do
      DMN::Engine.new { |config| config.metadata_attribute(BFEEL, "foo", on: "decision") }
    end
  end
end
