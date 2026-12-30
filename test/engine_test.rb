# frozen_string_literal: true

require "test_helper"
require_relative "../examples/ekzo"

class EngineTest < Minitest::Spec
  def order
    File.read(File.join(__dir__, "../examples/order.bpmn"))
  end

  def combined
    @combined ||= BPM::BPMN::Engine.build do |config|
      config.use ExampleEkzo
      config.use BPM::BPMN::Zeebe
      config.service("receipt", ->(variables, _) { { "job" => variables["order"] } })
    end
  end

  it "keeps distinct id attributes and routes identical local names by URI" do
    model = combined.compile(order)
    step = model.processes.first.element_by_id("send")
    assert_equal "external", step.extensions[:external_id]
    assert_equal "send", step.id
    run = combined.start(model, variables: { order: 7 })
    run.run_automated_tasks
    assert run.completed?
    assert_equal "receipt/7", run.variables["receipt"]
    zeebe = order.sub("urn:example:ekzo", BPM::BPMN::Zeebe::URI).sub(' ekzo:id="external"', "")
    job = combined.start(zeebe, variables: { order: 12 })
    job.run_automated_tasks
    assert_equal 12, job.variables["job"]
    assert_nil job.variables["receipt"]
    assert_raises(BPM::BPMN::UnsupportedExtension) { engine.compile(order) }
    assert_raises(ArgumentError) { engine.start(model) }
    assert_raises(ArgumentError) { combined.start(combined.validate(order)) }
  end

  it "prevents collisions between executors regardless of namespace or order" do
    other = %(<z:taskDefinition xmlns:z="#{BPM::BPMN::Zeebe::URI}" type="x"/>)
    [order.sub("<extensionElements>", "<extensionElements>#{other}"),
      order.sub("</extensionElements>", "#{other}</extensionElements>")].each do |xml|
      assert_raises(BPM::BPMN::ExtensionConflict) { combined.compile(xml) }
    end
  end

  it "rejects reserved and duplicate rules and seals the registry" do
    assert_raises(ArgumentError) { BPM::BPMN::Engine.build { |c| c.namespace(BPM::BPMN::XML::Document::MODEL) {} } }
    assert_raises(ArgumentError) do
      BPM::BPMN::Engine.build do |config|
        config.use ExampleEkzo
        config.namespace(ExampleEkzo::URI) { |ns| ns.attribute "id", on: "task", as: :id, &:text }
      end
    end
    assert_raises(FrozenError) { combined.registry.service("x", -> {}) }
    assert_raises(FrozenError) { combined.registry.rules.clear }
  end

  it "freezes nested handler data and leaves per-run state independent" do
    profile = combined
    model = profile.compile(order)
    task = model.processes.first.service_tasks.first
    assert_raises(FrozenError) { task.implementation.type << "!" }
    assert_raises(FrozenError) { task.incoming.clear }
    assert_raises(FrozenError) { task.extensions.clear }
    assert_raises(FrozenError) { task.extensions[:external_id] << "!" }
    runs = 8.times.map do |number|
      Thread.new do
        execution = profile.start(model, variables: { order: number })
        execution.run_automated_tasks
        execution.variables["receipt"]
      end
    end
    assert_equal 8.times.map { |i| "receipt/#{i}" }, runs.map(&:value)
  end

  def loop_xml(count, sequential:, synchronous: false)
    task = if synchronous
      '<subProcess id="send"><startEvent id="inner"/><sequenceFlow id="skip" sourceRef="inner" targetRef="done"/>' \
        '<endEvent id="done"/></subProcess>'
    else
      '<userTask id="send"></userTask>'
    end
    loop_tag = <<~XML
      <multiInstanceLoopCharacteristics isSequential="#{sequential}">
        <loopCardinality>#{count}</loopCardinality>
      </multiInstanceLoopCharacteristics>
    XML
    order.sub(/<serviceTask.*?<\/serviceTask>/m, task.sub('id="send">', %(id="send">#{loop_tag})))
  end

  [true, false].each do |sequential|
    it "resumes a numeric loop with isSequential=#{sequential} from a JSON snapshot" do
      core = BPM::BPMN::Engine.new
      model = core.compile(loop_xml(3, sequential: sequential))
      first = core.start(model)
      body = first.child_by_step_id("send")
      assert_equal(sequential ? 1 : 3, body.waiting_tasks.size)
      body.waiting_tasks.last.signal
      run = core.restore(model, execution_state: first.serialize)
      restored = run.child_by_step_id("send")
      assert_equal 2, restored.remaining_instances
      2.times { restored.waiting_tasks.first.signal }
      assert_equal [0, 1, 2], restored.children.map(&:multi_instance_index)
      assert run.completed?
      refute first.ended?
    end
  end

  it "supports a snapshot created before remaining_instances was stored" do
    model = engine.compile(fixture_source("multi_instance_execution.bpmn"))
    first = engine.start(model, process_id: "SequentialReview", variables: { items: [1, 2] })
    first.child_by_step_id("SReview").waiting_tasks.first.signal(score: 5)
    snapshot = JSON.parse(first.serialize)
    snapshot["children"].each { |child| child.delete("remaining_instances") }
    run = engine.restore(model, execution_state: snapshot)
    run.child_by_step_id("SReview").waiting_tasks.first.signal(score: 9)
    assert_equal [5, 9], run.variables["results"]
    assert run.completed?
  end

  it "bounds expansion before allocating and handles zero instances" do
    core = BPM::BPMN::Engine.build { |config| config.max_instances = 5 }
    assert core.start(loop_xml(0, sequential: false)).completed?
    assert_raises(BPM::BPMN::ExecutionError) { core.start(loop_xml(1_000_000_000, sequential: false)) }
  end

  it "runs synchronous sequential subprocesses without one stack frame per iteration" do
    run = BPM::BPMN::Engine.new.start(loop_xml(600, sequential: true, synchronous: true))
    assert run.completed?
    assert_equal 600, run.child_by_step_id("send").children.size
  end
end
