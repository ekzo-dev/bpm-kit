# frozen_string_literal: true

require "test_helper"

class DmnGraphTest < Minitest::Test
  DMN = BPM::DMN
  NS = DMN::Compiler::MODEL

  def setup
    @engine = DMN::Engine.new(strict: true)
  end

  def model(namespace, content)
    %(<definitions xmlns="#{NS}" namespace="#{namespace}" name="Model">#{content}</definitions>)
  end

  def import(namespace, prefix)
    %(<import namespace="#{namespace}" name="#{prefix}" importType="#{NS}" locationURI="file:///absent.dmn"/>)
  end

  def decision(text, ref: nil, id: "d", name: "value")
    <<~XML
      <decision name="#{name}" id="#{id}">
        #{%(<informationRequirement><requiredDecision href="#{ref}"/></informationRequirement>) if ref}
        <literalExpression><text>#{text}</text></literalExpression>
      </decision>
    XML
  end

  def test_imports_link_by_namespace_and_preserve_local_names
    source = model("urn:main", import("urn:other", "other") +
      decision("input + other.value", ref: "urn:other#d"))
    other = model("urn:other", <<~XML)
      <inputData id="x" name="input"><variable name="input" typeRef="number"/></inputData>
      <decision name="value" id="d">
        <informationRequirement><requiredInput href="#x"/></informationRequirement>
        <literalExpression><text>2 * input</text></literalExpression>
      </decision>
    XML
    [other, @engine.compile(other)].each do |target|
      compiled = @engine.compile(source, imports: { "urn:other" => target })
      args = { input: 1, value: 100 }
      assert_equal 9, compiled.evaluate("d", variables: { input: 1, other: { input: 4 } })
      assert_equal 7, compiled.evaluate("d", variables: args, inputs_by_namespace: { "urn:other" => { input: 3 } })
      assert_equal 5, compiled.evaluate("d", variables: args, inputs_by_namespace: { "urn:other" => { value: 4 } })
      assert_equal({ input: 1, value: 100 }, args)
      assert compiled.imports.frozen?
    end
    assert_raises(DMN::InvalidDefinition) { @engine.compile(source) }
    assert_raises(DMN::InvalidDefinition) { @engine.compile(source, imports: { "urn:other" => source }) }
    assert_raises(ArgumentError) do
      @engine.compile(source, imports: { "urn:other" => DMN::Engine.new.compile(other) })
    end
  end

  def test_ambiguous_unqualified_imports_cannot_silently_overwrite_each_other
    xml = model("urn:main", <<~XML)
      #{import("urn:a", "")}#{import("urn:b", "")}
      <decision name="Answer" id="answer">
        <informationRequirement><requiredDecision href="urn:a#d"/></informationRequirement>
        <informationRequirement><requiredDecision href="urn:b#d"/></informationRequirement>
        <literalExpression><text>value</text></literalExpression>
      </decision>
    XML
    sources = { "urn:a" => model("urn:a", decision("1")), "urn:b" => model("urn:b", decision("2")) }
    assert_raises(DMN::InvalidDefinition) { @engine.compile(xml, imports: sources) }
  end

  def test_mutual_imports_are_legal_but_execution_and_type_cycles_are_rejected
    first = model("urn:a", import("urn:b", "b") + decision("b.value", ref: "urn:b#d"))
    second = model("urn:b", import("urn:a", "a") + decision("3"))
    assert_equal 3, @engine.compile(first, imports: { "urn:b" => second }).evaluate("d")
    loop_back = model("urn:b", import("urn:a", "a") + decision("a.value", ref: "urn:a#d"))
    assert_raises(DMN::InvalidDefinition) { @engine.compile(first, imports: { "urn:b" => loop_back }) }
    first = model("urn:a", import("urn:b", "b") + '<itemDefinition name="A"><typeRef>b.B</typeRef></itemDefinition>')
    second = model("urn:b", import("urn:a", "a") + '<itemDefinition name="B"><typeRef>a.A</typeRef></itemDefinition>')
    assert_raises(DMN::InvalidDefinition) { @engine.compile(first, imports: { "urn:b" => second }) }
  end

  def test_knowledge_dependencies_and_callable_results
    xml = model("urn:a", <<~XML)
      <itemDefinition name="Numbers" isCollection="true"><typeRef>number</typeRef></itemDefinition>
      <itemDefinition name="Signature">
        <functionItem outputTypeRef="Numbers"><parameters name="x" typeRef="number"/></functionItem>
      </itemDefinition>
      <businessKnowledgeModel name="double" id="twice">
        <encapsulatedLogic>
          <formalParameter name="x" typeRef="number"/>
          <literalExpression><text>x * 2</text></literalExpression>
        </encapsulatedLogic>
      </businessKnowledgeModel>
      <businessKnowledgeModel name="quote" id="quote">
        <variable name="quote" typeRef="Signature"/>
        <encapsulatedLogic>
          <formalParameter name="x" typeRef="number"/>
          <literalExpression><text>double(x) + 1</text></literalExpression>
        </encapsulatedLogic>
        <knowledgeRequirement><requiredKnowledge href="#twice"/></knowledgeRequirement>
      </businessKnowledgeModel>
      <decision name="Answer" id="d">
        <knowledgeRequirement><requiredKnowledge href="#quote"/></knowledgeRequirement>
        <literalExpression><text>quote(4)</text></literalExpression>
      </decision>
    XML
    compiled = @engine.compile(xml)
    assert_equal [9], compiled.evaluate("d")
    assert_equal [11], compiled.invoke("quote", variables: { x: 5 })
    assert_raises(DMN::EvaluationError) { compiled.invoke("quote", variables: { x: "wrong" }) }
    assert_raises(DMN::EvaluationError) { compiled.invoke("quote", variables: { unknown: 5 }) }
    assert_raises(DMN::InvalidDefinition) { @engine.compile(xml.sub("#twice", "#quote")) }
    assert_raises(DMN::InvalidDefinition) { @engine.compile(xml.sub("#twice", "#d")) }
  end

  def test_service_input_decisions_replace_computation_and_do_not_leak_back
    xml = model("urn:a", <<~XML)
      #{decision("40", id: "base", name: "base")}
      #{decision("base + 2", ref: "#base")}
      <decisionService name="quote" id="service">
        <outputDecision href="#d"/>
        <inputDecision href="#base"/>
      </decisionService>
      <decision name="Combined" id="combined">
        <informationRequirement><requiredDecision href="#d"/></informationRequirement>
        <knowledgeRequirement><requiredKnowledge href="#service"/></knowledgeRequirement>
        <literalExpression><text>[value, quote(3), value]</text></literalExpression>
      </decision>
    XML
    compiled = @engine.compile(xml)
    assert_equal({ "value" => 5 }, compiled.invoke("quote", variables: { base: 3 }))
    assert_equal [42, 5, 42], compiled.evaluate("combined")
    assert_raises(DMN::EvaluationError) { compiled.invoke("quote") }
    assert_raises(DMN::InvalidDefinition) { @engine.compile(xml.sub('outputDecision href="#d"', 'outputDecision href="#combined"')) }
  end
end
