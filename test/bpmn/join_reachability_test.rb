# frozen_string_literal: true

require "test_helper"

module BPM::BPMN
  describe "Inclusive join reachability" do
    def model(body)
      <<~XML
        <definitions xmlns="#{XML::Document::MODEL}" xmlns:xsi="#{XML::Document::XSI}"
                     xmlns:local="urn:links" targetNamespace="urn:links">
          <process id="p" isExecutable="true">
            #{body}
            <inclusiveGateway id="join"/>
            <sequenceFlow id="after" sourceRef="join" targetRef="ship"/>
            <task id="ship"/>
          </process>
        </definitions>
      XML
    end

    def link_model
      model(<<~XML)
        <startEvent id="begin"/>
        <sequenceFlow id="direct" sourceRef="begin" targetRef="join"/>
        <sequenceFlow id="review" sourceRef="begin" targetRef="work"/>
        <task id="work"/>
        <sequenceFlow id="check" sourceRef="work" targetRef="repeat"/>
        <exclusiveGateway id="repeat" default="done"/>
        <sequenceFlow id="again" sourceRef="repeat" targetRef="work">
          <conditionExpression xsi:type="tFormalExpression">again</conditionExpression>
        </sequenceFlow>
        <sequenceFlow id="done" sourceRef="repeat" targetRef="jump"/>
        <intermediateThrowEvent id="jump"><linkEventDefinition id="sender" name="next"/></intermediateThrowEvent>
        <intermediateCatchEvent id="land"><linkEventDefinition id="receiver" name="next"/></intermediateCatchEvent>
        <sequenceFlow id="indirect" sourceRef="land" targetRef="join"/>
      XML
    end

    it "keeps a pending sibling reachable across a loop and a link without adding a sequence flow to the model" do
      xml = link_model
      root = engine.start(xml)
      assert_equal %w[work], root.waiting_tasks.map { |task| task.step.id }
      root.child_by_step_id("work").signal("again" => true)
      root = engine.restore(xml, execution_state: root.serialize)
      assert_nil root.child_by_step_id("ship")
      root.child_by_step_id("work").signal("again" => false)
      assert_equal 1, root.children_by_step_id("ship").size
      assert_empty root.child_by_step_id("land").step.incoming
      root.child_by_step_id("ship").signal
      assert root.completed?
    end

    it "resolves link definition QNames in the same scope and rejects mismatched or foreign references" do
      xml = link_model.sub('id="sender" name="next"/>', 'id="sender" name="next"><target>local:receiver</target></linkEventDefinition>')
        .sub('id="receiver" name="next"/>', 'id="receiver" name="next"><source>local:sender</source></linkEventDefinition>')
      engine.validate(xml)
      root = engine.start(xml)
      root.child_by_step_id("work").signal("again" => false)
      assert_equal 1, root.children_by_step_id("ship").size
      assert_raises(InvalidDefinitionError) { engine.compile(xml.sub("local:receiver", "local:work")) }
      assert_raises(InvalidDefinitionError) { engine.validate(xml.sub("local:sender", "xsi:sender")) }
    end

    it "lets a round proceed when the same pending path can also reach the marked edge" do
      xml = model(<<~XML)
        <startEvent id="s"/><task id="wait"/><exclusiveGateway id="merge"/><exclusiveGateway id="choose" default="new"/>
        <sequenceFlow id="one" sourceRef="s" targetRef="merge"/>
        <sequenceFlow id="two" sourceRef="s" targetRef="wait"/>
        <sequenceFlow id="live" sourceRef="wait" targetRef="choose"/>
        <sequenceFlow id="back" sourceRef="choose" targetRef="merge">
          <conditionExpression xsi:type="tFormalExpression">repeat</conditionExpression>
        </sequenceFlow>
        <sequenceFlow id="new" sourceRef="choose" targetRef="join"/>
        <sequenceFlow id="marked" sourceRef="merge" targetRef="join"/>
      XML
      root = engine.start(xml)
      assert_equal %w[ship wait], root.waiting_tasks.map { |task| task.step.id }.sort
      root = engine.restore(xml, execution_state: root.serialize)
      root.child_by_step_id("wait").signal("repeat" => false)
      assert_equal 2, root.children_by_step_id("ship").size
      root.waiting_tasks.each(&:signal)
      assert root.completed?
    end

    it "keeps a failed activity route live while awaiting variable repair" do
      xml = model(<<~XML)
        <startEvent id="s"/><task id="review"/><task id="pay"/>
        <sequenceFlow id="first" sourceRef="s" targetRef="review"/>
        <sequenceFlow id="second" sourceRef="s" targetRef="pay"/>
        <sequenceFlow id="left" sourceRef="review" targetRef="join"/>
        <sequenceFlow id="right" sourceRef="pay" targetRef="join">
          <conditionExpression xsi:type="tFormalExpression">paid</conditionExpression>
        </sequenceFlow>
      XML
      root = engine.start(xml, variables: {paid: false})
      root.child_by_step_id("pay").signal
      root = engine.restore(xml, execution_state: root.serialize)
      root.child_by_step_id("review").signal
      assert_nil root.child_by_step_id("ship")
      root.child_by_step_id("pay").retry_transition("paid" => true)
      assert_equal 1, root.children_by_step_id("ship").size
      root.child_by_step_id("ship").signal
      assert root.completed?
    end

    it "accounts for implicit entries before and after the first synchronous branch runs" do
      ["<manualTask id=\"first\"/><task id=\"second\"/>", "<task id=\"second\"/><manualTask id=\"first\"/>"].each do |entries|
        xml = model(<<~XML)
          #{entries}
          <sequenceFlow id="left" sourceRef="first" targetRef="join"/>
          <sequenceFlow id="right" sourceRef="second" targetRef="join"/>
        XML
        root = engine.start(xml)
        assert_equal %w[second], root.waiting_tasks.map { |task| task.step.id }
        root = engine.restore(xml, execution_state: root.serialize)
        root.child_by_step_id("second").signal
        assert_equal 1, root.children_by_step_id("ship").size
        root.child_by_step_id("ship").signal
        assert root.completed?
      end
    end
  end
end
