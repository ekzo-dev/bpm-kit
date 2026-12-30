# frozen_string_literal: true

require "test_helper"

class DmnExecutionTest < Minitest::Test
  DMN = BPM::DMN
  MODEL = "https://www.omg.org/spec/DMN/20230324/MODEL/"

  def setup
    @engine = DMN::Engine.new(strict: true)
  end

  def document(content, namespace: "urn:main")
    <<~XML
      <definitions xmlns="#{MODEL}" name="Model" namespace="#{namespace}">
        #{content}
      </definitions>
    XML
  end

  def literal(text)
    "<literalExpression><text>#{text}</text></literalExpression>"
  end

  def decision(body, id: "answer", name: "Answer")
    %(<decision name="#{name}" id="#{id}">#{body}</decision>)
  end

  def run_logic(body, variables = {})
    @engine.compile(document(decision(body))).evaluate("answer", variables: variables)
  end

  def test_types_support_forward_references_constraints_and_nested_collections
    xml = document(<<~XML)
      <itemDefinition name="Order">
        <itemComponent name="prices" isCollection="true"><typeRef>Price</typeRef></itemComponent>
      </itemDefinition>
      <itemDefinition name="Price">
        <typeRef>number</typeRef>
        <allowedValues><text>[0..10]</text></allowedValues>
        <typeConstraint><text>not(7)</text></typeConstraint>
      </itemDefinition>
      <inputData name="order" id="input"><variable name="order" typeRef="Order"/></inputData>
      #{decision(<<~BODY)}
        <informationRequirement><requiredInput href="#input"/></informationRequirement>
        #{literal("sum(order.prices)")}
      BODY
    XML
    model = @engine.compile(xml)
    assert_equal 8, model.evaluate("answer", variables: { order: { prices: [2, 6] } })
    assert_equal 1, model.evaluate("answer", variables: { order: { prices: 1 } })
    [{}, { prices: [7] }, { prices: ["9"] }, { prices: [-1] }].each do |bad|
      assert_raises(DMN::EvaluationError) { model.evaluate("answer", variables: { order: bad }) }
    end
    assert model.item_definitions.fetch("Order").components.frozen?
    assert_raises(DMN::InvalidDefinition) { @engine.compile(xml.sub(">Price<", ">Unknown<")) }
    assert_raises(DMN::InvalidDefinition) { @engine.compile(xml.sub(">Price<", ">Order<")) }
  end

  def test_failed_result_conversion_returns_null_only_in_lenient_mode
    list = decision(<<~XML)
      <variable name="Answer" typeRef="string"/>
      <literalExpression typeRef="string"><text>items</text></literalExpression>
    XML
    xml = document(list)
    model = DMN::Engine.new(strict: false).compile(xml)
    assert_equal({ "Answer" => "x" }, model.evaluate("answer", variables: { items: ["x"] }))
    [[], %w[x y]].each do |items|
      assert_equal({ "Answer" => nil }, model.evaluate("answer", variables: { items: items }))
      assert_raises(DMN::TypeMismatch) { @engine.compile(xml).evaluate("answer", variables: { items: items }) }
    end
    assert_raises(BPM::FEEL::EvaluationError) { @engine.compile(xml).evaluate("answer") }
  end

  def test_result_conversion_inherits_feel_strictness_unless_overridden
    previous = BPM::FEEL.config.strict
    xml = document(decision('<literalExpression typeRef="string"><text>[1,2]</text></literalExpression>'))
    inherited = DMN::Engine.new.compile(xml)
    lenient = DMN::Engine.new(strict: false).compile(xml)
    BPM::FEEL.config.strict = false
    assert_nil inherited.evaluate("answer")
    BPM::FEEL.config.strict = true
    assert_raises(DMN::TypeMismatch) { inherited.evaluate("answer") }
    assert_nil lenient.evaluate("answer")
  ensure
    BPM::FEEL.config.strict = previous
  end

  def test_incomplete_decision_context_does_not_weaken_input_or_domain_validation
    xml = document(<<~XML)
      <itemDefinition name="Record">
        <itemComponent name="a"><typeRef>number</typeRef></itemComponent>
        <itemComponent name="b"><typeRef>number</typeRef></itemComponent>
      </itemDefinition>
      <inputData id="source" name="source"><variable name="source" typeRef="Record"/></inputData>
      #{decision(<<~BODY)}
        <variable name="Answer" typeRef="Record"/>
        <informationRequirement><requiredInput href="#source"/></informationRequirement>
        #{literal("{a: source.a}")}
      BODY
    XML
    engine = DMN::Engine.new(strict: false)
    model = engine.compile(xml)
    input = { source: { a: 2, b: 3 } }
    assert_equal({ "Answer" => nil }, model.evaluate("answer", variables: input))
    assert_raises(DMN::TypeMismatch) { @engine.compile(xml).evaluate("answer", variables: input) }
    assert_raises(DMN::TypeMismatch) { model.evaluate("answer", variables: { source: { a: 2 } }) }

    bounded = document(<<~XML)
      <itemDefinition name="Small">
        <typeRef>number</typeRef><allowedValues><text>[0..5]</text></allowedValues>
      </itemDefinition>
      #{decision('<variable name="Answer" typeRef="Small"/>' + literal("9"))}
    XML
    assert_raises(DMN::EvaluationError) { engine.compile(bounded).evaluate("answer") }
  end

  def test_multi_word_names_are_resolved_from_model_declarations_at_compile_time
    xml = document(<<~XML)
      <inputData id="source" name="unit price"/>
      #{decision(<<~BODY)}
        <informationRequirement><requiredInput href="#source"/></informationRequirement>
        #{literal('[unit price, `unit price`, "unit price"]')}
      BODY
    XML
    model = @engine.compile(xml)
    assert_equal [5, 5, "unit price"], model.evaluate("answer", variables: { "unit price" => 5 })
    data = { "unit" => 2, "price" => 3, "unit price" => 11 }
    assert_equal [11, 11, "unit price"], model.evaluate("answer", variables: data)
    assert_raises(DMN::SyntaxError) { @engine.compile(document(decision(literal("unit price")))) }
  end

  def test_compiled_expression_retains_the_model_edition
    xml = document(decision(literal("1")))
    { "20191111" => "1.3", "20211108" => "1.4", "20230324" => "1.5", "20240513" => "1.6" }.each do |date, version|
      model = @engine.compile(xml.sub("20230324", date))
      assert_equal version, model.decisions.first.literal_expression.version
    end
  end

  def test_null_range_boundaries_follow_the_model_namespace
    xml = document(decision(literal("(&lt; 10) = (limit..10)")))
    earlier = @engine.compile(xml.sub(MODEL, DMN::Compiler::MODEL))
    later = @engine.compile(xml)
    %w[20191111 20211108 20230324 20240513].each do |date|
      compiled = @engine.compile(xml.sub("20230324", date))
      assert_equal %w[20191111 20211108].include?(date), compiled.evaluate("answer", variables: { limit: nil })
    end
    assert_equal true, earlier.evaluate("answer", variables: { limit: nil })
    assert_equal false, later.evaluate("answer", variables: { limit: nil })
    assert_equal true, earlier.evaluate("answer", variables: { limit: nil })
    assert_nil BPM::FEEL.evaluate("(null..10)")
    assert_nil BPM::FEEL.evaluate("[null..10]", version: "1.3")
    assert_nil BPM::FEEL.evaluate("(null..null)", version: "1.3")
  end

  def test_instance_of_uses_the_current_model_even_for_cached_trees_and_nested_scopes
    xml = document(<<~XML)
      <itemDefinition name="Small">
        <typeRef>number</typeRef>
        <allowedValues><text>[0..10]</text></allowedValues>
      </itemDefinition>
      #{decision(literal("for x in [20] return [x] instance of list&lt;Small&gt;"))}
    XML
    numbers = @engine.compile(xml)
    strings = @engine.compile(xml.sub(">number<", ">string<"))
    assert_equal [true], numbers.evaluate("answer")
    assert_equal [false], strings.evaluate("answer")
    assert_equal [true], numbers.evaluate("answer")
    refute BPM::FEEL.evaluate("20 instance of Small")
  end

  def test_all_aggregations_count_repeated_values_and_return_null_for_no_match
    rules = [2, 5, 2].map do |n|
      %(<rule><inputEntry><text>true</text></inputEntry><outputEntry><text>#{n}</text></outputEntry></rule>)
    end.join
    { "COUNT" => 3, "MIN" => 2, "MAX" => 5, "SUM" => 9 }.each do |aggregation, expected|
      table = <<~XML
        <decisionTable hitPolicy="COLLECT" aggregation="#{aggregation}">
          <input><inputExpression typeRef="boolean"><text>enabled</text></inputExpression></input>
          <output typeRef="number"/>
          #{rules}
        </decisionTable>
      XML
      assert_equal expected, run_logic(table, enabled: true)
      assert_nil run_logic(table, enabled: false)
      assert_raises(DMN::InvalidDefinition) { run_logic(table.sub("COLLECT", "FIRST")) }
    end
  end

  def test_collect_uses_feel_comparisons_and_preserves_output_types
    table = <<~XML
      <decisionTable hitPolicy="COLLECT" aggregation="MIN">
        <output name="result"/>
        <rule><outputEntry><text>a</text></outputEntry></rule>
        <rule><outputEntry><text>b</text></outputEntry></rule>
      </decisionTable>
    XML
    early, late = Date.new(2026, 1, 30), Date.new(2026, 3, 15)
    assert_equal early, run_logic(table, a: late, b: early)
    assert_equal late, run_logic(table.sub("MIN", "MAX"), a: early, b: late)
    assert_equal "apple", run_logic(table, a: "pear", b: "apple")
    assert_equal 2, run_logic(table.sub("MIN", "COUNT"), a: early, b: late)
    assert_raises(DMN::EvaluationError) { run_logic(table, a: 2, b: "apple") }
    assert_raises(DMN::EvaluationError) do
      run_logic(table, a: BPM::FEEL.evaluate('@"10:00:00"'), b: BPM::FEEL.evaluate('@"11:00:00Z"'))
    end
    assert_raises(DMN::EvaluationError) { run_logic(table.sub("MIN", "SUM"), a: early, b: late) }
  end

  def test_any_compares_nested_output_values_with_feel_equality
    table = <<~XML
      <decisionTable hitPolicy="ANY">
        <output name="stamp"/>
        <rule><outputEntry><text>[time("10:00:00Z")]</text></outputEntry></rule>
        <rule><outputEntry><text>[time("11:00:00+01:00")]</text></outputEntry></rule>
      </decisionTable>
    XML
    assert_equal BPM::FEEL.evaluate('[time("10:00:00Z")]'), run_logic(table).fetch("stamp")
    assert_raises(DMN::EvaluationError) { run_logic(table.sub("11:00:00", "11:00:01")) }
  end

  def test_temporal_priorities_use_feel_equality
    table = <<~XML
      <decisionTable hitPolicy="PRIORITY">
        <output><outputValues><text>@"10:00:00Z", @"11:00:00Z"</text></outputValues></output>
        <rule><outputEntry><text>@"11:00:00Z"</text></outputEntry></rule>
        <rule><outputEntry><text>@"11:00:00+01:00"</text></outputEntry></rule>
      </decisionTable>
    XML
    assert_equal BPM::FEEL.evaluate('@"11:00:00+01:00"'), run_logic(table)
    assert_raises(DMN::InvalidDefinition) { run_logic(table.sub("10:00:00Z", "bad")) }
  end

  def test_output_priorities_are_lexicographic_stable_and_checked
    rules = [["b", 2], ["a", 3], ["a", 1]].map do |rank, number|
      <<~XML
        <rule>
          <outputEntry><text>"#{rank}"</text></outputEntry>
          <outputEntry><text>#{number}</text></outputEntry>
        </rule>
      XML
    end.join
    table = <<~XML
      <decisionTable hitPolicy="OUTPUT ORDER">
        <output name="rank"><outputValues><text>"a", "b"</text></outputValues></output>
        <output name="n"><outputValues><text>1, 2, 3</text></outputValues></output>
        #{rules}
      </decisionTable>
    XML
    assert_equal [1, 3, 2], run_logic(table).map { |row| row.fetch("n") }
    assert_equal 1, run_logic(table.sub("OUTPUT ORDER", "PRIORITY")).fetch("n")
    tied = table.sub("<outputValues><text>1, 2, 3</text></outputValues>", "")
    assert_equal [3, 1, 2], run_logic(tied).map { |row| row.fetch("n") }
    assert_raises(DMN::EvaluationError) { run_logic(table.sub(">3<", ">4<")) }
    assert_raises(DMN::EvaluationError) { run_logic(table.sub('name="n"', 'name="rank.n"')) }
  end

  def test_no_match_evaluates_typed_default_and_checks_its_domain
    table = <<~XML
      <decisionTable>
        <output typeRef="number">
          <outputValues><text>[1..4]</text></outputValues>
          <defaultOutputEntry><text>fallback</text></defaultOutputEntry>
        </output>
      </decisionTable>
    XML
    assert_equal 3, run_logic(table, fallback: 3)
    assert_raises(DMN::EvaluationError) { run_logic(table, fallback: 5) }
  end

  def test_context_has_local_bindings_and_lazy_branches
    xml = <<~XML
      <context>
        <contextEntry><variable name="base price" typeRef="number"/>#{literal("cost + 1")}</contextEntry>
        <contextEntry>
          <conditional>
            <if>#{literal("base price > 0")}</if>
            <then>#{literal('string(base price) + " base price"')}</then>
            <else>#{literal("missing")}</else>
          </conditional>
        </contextEntry>
      </context>
    XML
    caller = { cost: 1 }.freeze
    assert_equal "2 base price", run_logic(xml, caller)
    assert_raises(BPM::FEEL::EvaluationError) { run_logic(xml, cost: -2) }
    assert_raises(DMN::InvalidDefinition) { run_logic(xml.sub(/<variable[^>]*\/>/, "").gsub("base price", "cost")) }
  end

  def test_iteration_filter_quantifiers_and_relations
    rows = <<~XML
      <relation>
        <column name="x" typeRef="number"/>
        <row>#{literal("1")}</row>
        <row>#{literal("2")}</row>
      </relation>
    XML
    filter = "<filter><in>#{rows}</in><match>#{literal("x > 1")}</match></filter>"
    assert_equal [{ "x" => 2 }], run_logic(filter)
    assert_raises(DMN::InvalidDefinition) { run_logic(rows.sub("<row>", "<row>#{literal('3')}")) }
    assert_raises(DMN::EvaluationError) { run_logic(filter.sub("x > 1", "x")) }
    values = "<list>#{literal('1')}#{literal('2')}</list>"
    loop_body = %(<for iteratorVariable="x"><in>#{values}</in><return>#{literal("x + count(partial)")}</return></for>)
    assert_equal [1, 3], run_logic(loop_body)
    %w[some every].each do |kind|
      expr = %(<#{kind} iteratorVariable="x"><in>#{values}</in><satisfies>#{literal("x > 1")}</satisfies></#{kind}>)
      assert_equal kind == "some", run_logic(expr)
    end
  end

  def test_function_and_invocation_use_the_closure_and_parameter_names
    body = <<~XML
      <invocation>
        <functionDefinition>
          <formalParameter name="x" typeRef="number"/>
          <formalParameter name="y" typeRef="number"/>
          #{literal("x * factor + y")}
        </functionDefinition>
        <binding><parameter name="y"/>#{literal("5")}</binding>
        <binding><parameter name="x"/>#{literal("2")}</binding>
      </invocation>
    XML
    assert_equal 11, run_logic(body, factor: 3)
    assert_raises(DMN::EvaluationError) { run_logic(body.sub(">5<", '>"5"<'), factor: 3) }
    assert_raises(DMN::InvalidDefinition) { run_logic(body.sub('parameter name="y"', 'parameter name="x"')) }
    assert_raises(DMN::UnsupportedInstruction) { run_logic(body.sub("<functionDefinition>", '<functionDefinition kind="Java">')) }
  end

  def test_boxed_invocation_can_call_a_builtin_with_a_singleton_argument
    xml = <<~XML
      <invocation>
        #{literal("upper case")}
        <binding><parameter name="string"/>#{literal('["Bob"]')}</binding>
      </invocation>
    XML
    assert_equal "BOB", run_logic(xml)
    assert_raises(DMN::EvaluationError) { run_logic(xml.sub('name="string"', 'name="other"')) }
  end

  def test_strict_engine_options_are_local_and_null_is_still_a_value
    xml = document(decision(literal("10 + null")))
    lenient = DMN::Engine.new(strict: false).compile(xml)
    assert_nil lenient.evaluate("answer")
    assert_raises(BPM::FEEL::EvaluationError) { @engine.compile(xml).evaluate("answer") }
    assert_nil lenient.evaluate("answer")
    assert_nil run_logic(literal("not(null)"))
    assert_nil BPM::FEEL.evaluate("10 + null", strict: true)
  end

  def test_only_the_matched_version_and_explicit_metadata_can_affect_execution
    xml = document(decision("<list>#{literal('1')}</list>"))
    assert_raises(DMN::UnsupportedInstruction) { @engine.compile(xml.sub("<list>", '<list xmlns="urn:custom">')) }
    xml = xml.sub("<list>", '<list xmlns:e="urn:vendor" e:label="Hello">')
    config = DMN::Engine.new { |c| c.metadata_attribute("urn:vendor", "label", on: "list") }
    assert_raises(DMN::UnsupportedInstruction) { @engine.compile(xml) }
    assert_equal [1], config.compile(xml).evaluate("answer")
    assert_raises(DMN::UnsupportedInstruction) { config.compile(xml.sub("urn:vendor", "urn:other")) }
    assert_raises(DMN::UnsupportedInstruction) { config.compile(xml.sub("e:label", "e:typeRef")) }
  end
end
