# frozen_string_literal: true

require "test_helper"
require_relative "../examples/lookup"

class DecisionAdapterTest < Minitest::Spec
  def bpmn = fixture_source("business_rule_task_test.bpmn")
  def dish = fixture_source("dish.dmn")

  it "requires a decision provider for a Zeebe decision binding" do
    profile = BPM::BPMN::Engine.build { |config| config.use BPM::BPMN::Zeebe }
    assert_raises(BPM::BPMN::InvalidDefinitionError) { profile.validate(bpmn) }
    assert_raises(BPM::BPMN::UnsupportedExtension) { profile.context(dish) }
  end

  it "runs a decision without any DMN document parser" do
    provider = Object.new
    def provider.decide(id, definitions:, variables:)
      { "dish" => "#{id} for #{variables.fetch('guests')}" }
    end
    profile = BPM::BPMN::Engine.build do |config|
      config.use BPM::BPMN::Zeebe
      config.decisions = provider
    end
    run = profile.start(bpmn, variables: { guests: 2 })
    run.run_automated_tasks
    assert_equal "Dish for 2", run.variables["result"]["dish"]
    assert run.completed?
  end

  it "accepts a precompiled decision model from the configured engine" do
    decisions = BPM::DMN::Engine.new { |config| config.use BPM::DMN::CamundaModeler }
    profile = BPM::BPMN::Engine.build do |config|
      config.use BPM::BPMN::Zeebe
      config.decisions = decisions
    end
    model = decisions.compile(dish)
    context = profile.context([bpmn, model])
    assert_same model, context.decision_model("Dish")
    run = context.start(variables: { season: "Spring", guests: 7 })
    run.run_automated_tasks
    assert_equal "Steak", run.variables["result"]["dish"]
    assert_raises(BPM::BPMN::InvalidDefinitionError) { profile.context([model, dish]) }
    strict = BPM::BPMN::Engine.build { |config| config.decisions = BPM::DMN::Engine.new }
    assert_raises(ArgumentError) { strict.context(model) }
    assert_raises(BPM::DMN::UnsupportedInstruction) { strict.context(dish) }
    assert_empty strict.registry.languages
  end

  it "combines a custom default language with FEEL selected per expression" do
    engine = BPM::BPMN::Engine.build do |config|
      config.language(Lookup::URI, Lookup, default: true)
      config.language BPM::FEEL
    end
    xml = File.read(File.join(__dir__, "../examples/review.bpmn")).sub('expressionLanguage="urn:example:lookup"', "")
    assert engine.start(xml, variables: { order: { approved: true } }).completed?
    feel = xml.sub("xsi:type=", %(language="#{BPM::FEEL::URI}" xsi:type=)).sub("order.approved", "cost > 1")
    assert engine.start(feel, variables: { cost: 10 }).completed?
    refute engine.start(feel, variables: { cost: 0 }).completed?
  end
end
