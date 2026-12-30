# frozen_string_literal: true

require "test_helper"

module BPM::BPMN
  describe "Boundary escalation routing" do
    let(:source) { fixture_source("subprocess_boundary_escalation.bpmn") }
    let(:loop_source) { fixture_source("multi_instance_escalation.bpmn") }

    def restore(xml, items)
      processes = engine.compile(xml, mode: :runtime).processes
      root = Context.new(processes: processes).start(variables: { items: items })
      Context.new(processes: processes).restore(root.serialize)
    end

    it "interrupts the whole loop after a user task and takes only the outer boundary flow" do
      root = restore(loop_source, [1])
      body = root.child_by_step_id("Sub")
      item = body.multi_instance_instances.first
      item.child_by_step_id("Review").signal({ "status" => "ignored" })

      _(body.children_by_step_id("OnEscalation")).must_be_empty
      _(item.child_by_step_id("Throw")).must_be :terminated?
      _(item.child_by_step_id("ItemEnd")).must_be_nil
      _(item).must_be :terminated?
      _(body).must_be :terminated?
      _(body.tokens_out).must_be_empty
      _(root.child_by_step_id("OnEscalation")).must_be :completed?
      _(root.child_by_step_id("OnEscalation").tokens_out).must_equal ["stop"]
      _(root.child_by_step_id("Caught")).must_be :completed?
      _(root.child_by_step_id("Normal")).must_be_nil
      _(root.variables).must_equal({ "items" => [1], "status" => "ignored" })
      _(root).must_be :completed?
    end

    it "never starts the next sequential item after interruption" do
      root = restore(loop_source, [1, 2])
      body = root.child_by_step_id("Sub")
      body.multi_instance_instances.first.child_by_step_id("Review").signal
      _(body.multi_instance_instances.map(&:status)).must_equal ["terminated"]
      _(root).must_be :completed?
    end

    it "evaluates the thrown code in each iteration and discards partial results on interruption" do
      xml = loop_source.sub("<bpmn:process", '<bpmn:escalation id="Dynamic" escalationCode="=item"/><bpmn:process')
        .sub('escalationRef="Esc"', 'escalationRef="Dynamic"')
      root = restore(xml, %w[other 1])
      body = root.child_by_step_id("Sub")
      body.multi_instance_instances.first.child_by_step_id("Review").signal
      _(body.variables["results"]).must_equal ["other"]
      body.multi_instance_instances.last.child_by_step_id("Review").signal
      _(body.multi_instance_instances.map(&:status)).must_equal %w[completed terminated]
      _(root.variables).wont_include "results"
      _(root.child_by_step_id("Caught")).must_be :completed?
      _(root.child_by_step_id("Normal")).must_be_nil
    end

    it "cancels the other parallel items whichever one escalates" do
      xml = loop_source.sub('isSequential="true"', 'isSequential="false"')
      2.times do |index|
        root = restore(xml, [1, 2])
        body = root.child_by_step_id("Sub")
        body.multi_instance_instances[index].child_by_step_id("Review").signal
        _(body.multi_instance_instances.map(&:status)).must_equal %w[terminated terminated]
        _(body).must_be :terminated?
        _(root.child_by_step_id("Normal")).must_be_nil
        _(root.children_by_step_id("Caught").size).must_equal 1
        _(root).must_be :completed?
      end
    end

    it "handles non-interrupting escalations outside the body and completes the loop normally" do
      xml = loop_source.sub('attachedToRef="Sub"', 'attachedToRef="Sub" cancelActivity="false"')
      root = restore(xml, [1, 2])
      body = root.child_by_step_id("Sub")
      2.times { body.multi_instance_instances.last.child_by_step_id("Review").signal }
      _(body.multi_instance_instances.map(&:status)).must_equal %w[completed completed]
      _(root.children_by_step_id("Caught").size).must_equal 2
      _(root.children_by_step_id("Normal").size).must_equal 1
      _(root.variables["results"]).must_equal [1, 2]
      _(root).must_be :completed?
    end

    it "matches the code across declarations with different names" do
      xml = source.sub("<bpmn:process", '<bpmn:escalation id="Other" name="Different" escalationCode="rise"/><bpmn:process')
        .sub('escalationRef="Esc"', 'escalationRef="Other"')
      root = engine.context(xml).start
      _(root.child_by_step_id("Caught")).must_be :completed?
      _(root.child_by_step_id("Normal")).must_be_nil
    end

    it "continues normally for a different code even when the names match or are missing" do
      xml = source.sub("<bpmn:process", '<bpmn:escalation id="Other" name="Rise" escalationCode="Rise"/><bpmn:process')
        .sub('escalationRef="Esc"', 'escalationRef="Other"')
      [xml, xml.gsub(' name="Rise"', "")].each do |model|
        root = engine.context(model).start
        _(root.child_by_step_id("Caught")).must_be_nil
        _(root.child_by_step_id("Normal")).must_be :completed?
      end
    end

    it "prefers the matching code over an earlier catch-all on the same host" do
      fallback = <<~XML
        <bpmn:boundaryEvent id="Fallback" attachedToRef="Sub">
          <bpmn:escalationEventDefinition/>
        </bpmn:boundaryEvent>
      XML
      xml = source.sub("<bpmn:boundaryEvent", fallback + "<bpmn:boundaryEvent")
      root = engine.context(xml).start
      _(root.child_by_step_id("Fallback")).must_be :terminated?
      _(root.child_by_step_id("OnEscalation")).must_be :completed?
    end

    it "catches any code when the boundary omits its escalation reference" do
      xml = source.sub('<bpmn:escalationEventDefinition id="BED" escalationRef="Esc" />', "<bpmn:escalationEventDefinition/>")
      _(engine.context(xml).start.child_by_step_id("Caught")).must_be :completed?
    end

    it "does not treat a referenced declaration without a code as a catch-all" do
      xml = source.sub("<bpmn:process", '<bpmn:escalation id="Other" escalationCode="rise"/><bpmn:process')
        .sub('escalationRef="Esc"', 'escalationRef="Other"')
        .sub('name="Rise" escalationCode="rise"', 'name="Rise"')
      _(engine.context(xml).start.child_by_step_id("Normal")).must_be :completed?
    end

    it "checks an inner catch-all before the matching code on the loop body" do
      xml = loop_source.sub("</bpmn:userTask>", <<~XML)
        </bpmn:userTask>
        <bpmn:boundaryEvent id="Local" attachedToRef="Review">
          <bpmn:escalationEventDefinition/>
        </bpmn:boundaryEvent>
      XML
      root = restore(xml, [1])
      item = root.child_by_step_id("Sub").multi_instance_instances.first
      item.child_by_step_id("Review").throw_escalation("1")
      _(item.child_by_step_id("Local")).must_be :completed?
      _(root.child_by_step_id("OnEscalation")).must_be :terminated?
      _(root.child_by_step_id("Normal")).must_be :completed?
    end

    it "lets an external caller interrupt an uncaught escalation before the next flow" do
      host = Engine.build do |config|
        config.language BPM::FEEL, default: true
        config.external_calls = true
      end
      xml = source.sub("<bpmn:process", '<bpmn:escalation id="Other" escalationCode="other"/><bpmn:process')
        .sub('id="BED" escalationRef="Esc"', 'id="BED" escalationRef="Other"')
      context = host.context(xml)
      codes = []
      context.external_escalation_handler = ->(code) { codes << code; :interrupt }
      root = context.start
      _(codes).must_equal ["rise"]
      _(root).must_be :terminated?
      _(root.child_by_step_id("Sub").child_by_step_id("IE")).must_be_nil
      _(root.child_by_step_id("Normal")).must_be_nil

      # A separate context shares only the model, not the caller's callback.
      other = Context.new(processes: context.processes).start
      _(other.child_by_step_id("Normal")).must_be :completed?
      _(codes).must_equal ["rise"]
    end

    it "rejects a missing declaration, a throw without a code or an expression on a catch" do
      [
        source.sub('escalationRef="Esc"', 'escalationRef="Missing"'),
        source.sub(' escalationRef="Esc"', ""),
        source.sub(' escalationCode="rise"', ""),
        source.sub('escalationCode="rise"', 'escalationCode="=code"'),
      ].each do |xml|
        assert_raises(InvalidDefinitionError) { engine.compile(xml, mode: :validate) }
      end
    end
  end
end
