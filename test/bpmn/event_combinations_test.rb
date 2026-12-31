# frozen_string_literal: true

require "test_helper"

module BPM::BPMN
  describe "Multiple event outcomes and executable flow constraints" do
    def model(body)
      <<~XML
        <definitions xmlns="#{XML::Document::MODEL}" xmlns:xsi="#{XML::Document::XSI}" targetNamespace="urn:events">
          <error id="err" errorCode="FAIL"/><message id="notice" name="notice"/>
          <signal id="a" name="first"/><signal id="b" name="second"/>
          <process id="p" isExecutable="true">#{body}</process>
        </definitions>
      XML
    end

    def path(*ids)
      ids.each_cons(2).map do |from, to|
        %(<sequenceFlow id="f_#{from}_#{to}" sourceRef="#{from}" targetRef="#{to}"/>)
      end.join
    end

    def mixed_start
      model(<<~XML)
        <startEvent id="begin"/>#{path("begin", "work", "end")}<task id="work"/><endEvent id="end"/>
        <subProcess id="handler" triggeredByEvent="true">
          <startEvent id="on">
            <messageEventDefinition messageRef="notice"/><errorEventDefinition errorRef="err"/>
          </startEvent>
          #{path("on", "react", "done")}<task id="react"/><endEvent id="done"/>
        </subProcess>
      XML
    end

    it "keeps the winning trigger when a message or an error interrupts the enclosing scope" do
      %w[Failing Terminating].each do |phase|
        xml = mixed_start
        root = engine.start(xml)
        if phase == "Failing"
          root.child_by_step_id("work").throw_error("FAIL")
        else
          root.throw_message("notice")
        end
        root = engine.restore(xml, execution_state: root.serialize)
        assert_equal phase, root.event_phase
        assert root.child_by_step_id("work").terminated?
        assert root.child_by_step_id("on").children.all?(&:ended?)
        root.child_by_step_id("handler").child_by_step_id("react").signal
        assert root.completed?
      end
    end

    def compensable(id)
      <<~XML
        <task id="#{id}"/>
        <boundaryEvent id="on_#{id}" attachedToRef="#{id}"><compensateEventDefinition/></boundaryEvent>
        <task id="undo_#{id}" isForCompensation="true"/>
      XML
    end

    def undo_link(id)
      %(<association sourceRef="on_#{id}" targetRef="undo_#{id}" associationDirection="One"/>)
    end

    it "finds a member of an alternative boundary after restoring a pending error recovery" do
      xml = model(<<~XML)
        <startEvent id="s"/>#{path("s", "inner", "end")}<endEvent id="end"/>
        <subProcess id="inner">
          <startEvent id="open"/>#{path("open", "charge", "bad")}#{compensable("charge")}
          <endEvent id="bad"><errorEventDefinition errorRef="err"/></endEvent>
          #{undo_link("charge")}
        </subProcess>
        <boundaryEvent id="on" attachedToRef="inner">
          <messageEventDefinition messageRef="notice"/><errorEventDefinition errorRef="err"/>
        </boundaryEvent>
        #{path("on", "recover", "end")}<task id="recover"/>
      XML
      root = engine.start(xml)
      root.child_by_step_id("inner").child_by_step_id("charge").signal
      root = engine.restore(xml, execution_state: root.serialize)
      root.child_by_step_id("inner").child_by_step_id("bad").child_by_step_id("undo_charge").signal
      assert root.child_by_step_id("inner").terminated?
      assert_equal ["recover"], root.waiting_tasks.map { |job| job.step.id }
      root.child_by_step_id("recover").signal
      assert root.completed?
    end

    it "resumes a multiple throw after each undo, without replaying previous results" do
      signals = []
      @listener = ->((kind, data)) { signals << data[:signal_name] if kind == :signal_thrown }
      xml = model(<<~XML)
        <startEvent id="s"/>#{path("s", "one", "two", "undo", "end")}
        #{compensable("one")}#{compensable("two")}
        <intermediateThrowEvent id="undo">
          <signalEventDefinition signalRef="a"/><compensateEventDefinition activityRef="one"/>
          <compensateEventDefinition activityRef="two"/><signalEventDefinition signalRef="b"/>
        </intermediateThrowEvent><endEvent id="end"/>
        #{undo_link("one")}#{undo_link("two")}
      XML
      root = engine.start(xml)
      %w[one two].each { |id| root.child_by_step_id(id).signal }
      %w[one two].each do |id|
        root = engine.restore(xml, execution_state: root.serialize)
        assert_equal ["first"], signals
        root.child_by_step_id("undo").child_by_step_id("undo_#{id}").signal
      end
      assert_equal %w[first second], signals
      assert root.completed?
    end

    it "publishes the other results of a multiple end before terminating the scope" do
      signals = []
      @listener = ->((kind, data)) { signals << data[:signal_name] if kind == :signal_thrown }
      xml = model(<<~XML)
        <startEvent id="s"/>#{path("s", "end")}
        <endEvent id="end"><terminateEventDefinition/><signalEventDefinition signalRef="a"/></endEvent>
      XML
      assert engine.start(xml).terminated?
      assert_equal ["first"], signals
    end

    it "rejects impossible flow directions, trigger types, links and event gateway targets" do
      catch_a = '<intermediateCatchEvent id="x"><messageEventDefinition messageRef="notice"/></intermediateCatchEvent>'
      catch_b = '<intermediateCatchEvent id="y"><signalEventDefinition signalRef="a"/></intermediateCatchEvent>'
      race = '<eventBasedGateway id="g"/>' + path("g", "x") + path("g", "y")
      engine.validate(model(race + catch_a + catch_b))
      bad = [
        '<task id="x"/><startEvent id="s"/>' + path("x", "s"),
        '<endEvent id="end"/><task id="x"/>' + path("end", "x"),
        '<intermediateThrowEvent id="t"><timerEventDefinition><timeDuration>PT1H</timeDuration></timerEventDefinition></intermediateThrowEvent>',
        '<intermediateCatchEvent id="x"><terminateEventDefinition/></intermediateCatchEvent>',
        '<intermediateThrowEvent id="x"><linkEventDefinition name="orphan"/></intermediateThrowEvent>',
        '<endEvent id="end"><errorEventDefinition errorRef="err"/><terminateEventDefinition/></endEvent>',
        '<exclusiveGateway id="g" gatewayDirection="Diverging"/><task id="x"/>' + path("g", "x"),
        race + catch_a + '<task id="y"/>',
        race + catch_a + '<receiveTask id="y" messageRef="notice"/>',
        race + catch_a + catch_b + '<task id="z"/>' + path("z", "x"),
        race.sub('id="g"', 'id="g" eventGatewayType="Parallel"') + catch_a + catch_b,
        race + catch_a.sub('id="x"', 'id="x" parallelMultiple="true"') + catch_b,
        race.sub('targetRef="x"/>', 'targetRef="x"><conditionExpression xsi:type="tFormalExpression">true</conditionExpression></sequenceFlow>') + catch_a + catch_b
      ]
      bad.each do |body|
        assert_raises(InvalidDefinitionError, body) { engine.validate(model(body)) }
        assert_raises(InvalidDefinitionError, body) { engine.compile(model(body)) }
      end
      # Runtime loading keeps earlier accepted models readable.
      assert engine.compile(model(race + catch_a + '<task id="y"/>'), mode: :runtime)
    end
  end
end
