# frozen_string_literal: true

require "minitest/autorun"
require_relative "../../examples/lookup"

class LanguageTest < Minitest::Test
  # The same syntax with a different meaning makes fallback bugs observable.
  module Opposite
    Program = Data.define(:inner) do
      def evaluate(variables) = !inner.evaluate(variables)
    end

    def self.validate!(...) = Lookup.validate!(...)
    def self.compile(...) = Program.new(Lookup.compile(...))
  end

  def setup
    @engine = BPM::BPMN::Engine.build do |config|
      config.language("urn:opposite", Opposite, default: true)
      config.language(Lookup::URI, Lookup)
    end
    @xml = File.read(File.join(__dir__, "../../examples/review.bpmn"))
  end

  def test_independent_core
    refute defined?(BPM::FEEL)
    refute defined?(BPM::DMN)
    refute defined?(BPM::BPMN::Zeebe)
    refute defined?(XmlHasher)
    refute defined?(ActiveModel)
    assert_raises(BPM::BPMN::UnsupportedInstruction) { BPM::BPMN::Engine.new.compile(@xml) }
  end

  def test_language_precedence_and_per_execution_variables
    xml = @xml
    model = @engine.compile(xml)
    assert @engine.start(model, variables: { order: { approved: true } }).completed?
    refute @engine.start(model, variables: { order: { approved: false } }).completed?
    local = xml.sub('xsi:type=', 'language="urn:opposite" xsi:type=')
    refute @engine.start(local, variables: { order: { approved: true } }).completed?
    default = xml.sub('expressionLanguage="urn:example:lookup"', "")
    assert @engine.start(default, variables: { order: { approved: false } }).completed?
    assert_raises(FrozenError) { model.processes.first.element_by_id("approve").condition_expression.path << "amount" }
  end

  def test_no_fallback_for_unknown_languages_or_syntax
    %i[validate runtime both].each do |mode|
      assert_raises(BPM::BPMN::UnsupportedInstruction) do
        @engine.compile(@xml.sub("urn:example:lookup", "urn:missing"), mode: mode)
      end
      assert_raises(BPM::BPMN::InvalidDefinitionError) do
        @engine.compile(@xml.sub("order.approved", "1 + 1"), mode: mode)
      end
    end
    assert_raises(ArgumentError) { BPM::BPMN::Engine.build { |c| c.language("urn:x", Object.new) } }
    assert_raises(ArgumentError) { @engine.registry.language("urn:opposite", Lookup) }
  end

  def process(activity)
    <<~XML
      <definitions xmlns="#{BPM::BPMN::XML::Document::MODEL}" xmlns:xsi="#{BPM::BPMN::XML::Document::XSI}" targetNamespace="urn:order">
        <process id="order" isExecutable="true">
          <startEvent id="start"/>
          <sequenceFlow id="a" sourceRef="start" targetRef="work"/>
          #{activity}
          <sequenceFlow id="b" sourceRef="work" targetRef="end"/>
          <endEvent id="end"/>
        </process>
      </definitions>
    XML
  end

  def test_loop_cardinality
    xml = process(<<~XML)
      <userTask id="work">
        <multiInstanceLoopCharacteristics>
          <loopCardinality xsi:type="tFormalExpression" language="urn:example:lookup">size</loopCardinality>
        </multiInstanceLoopCharacteristics>
      </userTask>
    XML
    execution = @engine.start(xml, variables: { size: 3 })
    assert_equal 3, execution.child_by_step_id("work").waiting_tasks.size
  end

  def test_script_format_is_independent_of_the_default_language
    xml = process('<scriptTask id="work" scriptFormat="urn:example:lookup"><script>answer</script></scriptTask>')
    @engine.validate(xml)
    execution = @engine.start(xml, variables: { answer: { total: 42 } })
    execution.run_automated_tasks
    assert execution.completed?
    assert_equal 42, execution.variables["total"]
    assert_raises(BPM::BPMN::UnsupportedInstruction) { @engine.validate(xml.sub(Lookup::URI, "urn:unknown")) }
  end

  def test_timer_expression_and_restore
    xml = process(<<~XML)
      <intermediateCatchEvent id="work">
        <timerEventDefinition>
          <timeDuration xsi:type="tFormalExpression" language="urn:example:lookup">delay</timeDuration>
        </timerEventDefinition>
      </intermediateCatchEvent>
    XML
    @engine.validate(xml)
    model = @engine.compile(xml)
    run = @engine.start(model, variables: { delay: "PT20M" })
    assert_in_delta Time.current.to_f + 1200, run.child_by_step_id("work").timer_expires_at.to_f, 2
    resumed = @engine.restore(model, execution_state: run.serialize)
    resumed.child_by_step_id("work").signal
    assert resumed.completed?
  end
end
