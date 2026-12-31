# frozen_string_literal: true

require "test_helper"

module BPM::BPMN
  describe "BPMN process execution" do
    def model(body, declarations = "")
      <<~XML
        <definitions xmlns="#{XML::Document::MODEL}" xmlns:xsi="#{XML::Document::XSI}"
                     xmlns:local="urn:test" targetNamespace="urn:test">
          #{declarations}
          <process id="p" isExecutable="true">#{body}</process>
        </definitions>
      XML
    end

    def flow(from, to, id = "#{from}_#{to}")
      %(<sequenceFlow id="#{id}" sourceRef="#{from}" targetRef="#{to}"/>)
    end

    it "retains excess arrivals, consuming exactly one per incoming edge after restore" do
      xml = model(<<~XML)
        <startEvent id="s"/><task id="left"/><task id="right"/>
        <parallelGateway id="join"/><task id="after"/>
        #{flow("s", "left", "a")}#{flow("s", "left", "b")}
        #{flow("s", "right", "c")}#{flow("s", "right", "d")}
        #{flow("left", "join")}#{flow("right", "join")}#{flow("join", "after")}
      XML
      root = engine.start(xml)
      root.children_by_step_id("left").each(&:signal)
      assert_equal %w[join join], root.children_by_step_id("join").map(&:wait_reason)
      assert_empty root.children_by_step_id("after")
      2.times do |index|
        root = engine.restore(xml, execution_state: root.serialize)
        root.waiting_tasks.find { |task| task.step.id == "right" }.signal
        assert_equal index + 1, root.children_by_step_id("after").size
      end
      root.waiting_tasks.each(&:signal)
      assert root.completed?
    end

    it "waits for the pending sibling of a synchronous OR split" do
      root = engine.start(model(<<~XML))
        <startEvent id="s"/><task id="slow"/><inclusiveGateway id="merge"/><task id="after"/>
        #{flow("s", "merge")}#{flow("s", "slow")}#{flow("slow", "merge")}#{flow("merge", "after")}
      XML
      assert_equal ["slow"], root.waiting_tasks.map { |task| task.step.id }
      root.waiting_tasks.first.signal
      assert_equal ["after"], root.waiting_tasks.map { |task| task.step.id }
    end

    it "activates all independent implicit starts, including a synchronous one" do
      root = engine.start(model('<manualTask id="m"/><task id="work"/>'))
      assert root.child_by_step_id("m").completed?
      root.waiting_tasks.first.signal
      assert root.completed?
    end

    it "preserves and validates pools, nested lanes, metadata and endpoints" do
      xml = model(<<~XML, <<~DECL)
        <laneSet><lane id="outer"><childLaneSet><lane id="inner"><flowNodeRef>work</flowNodeRef></lane></childLaneSet></lane></laneSet>
        <task id="work"/>
        <textAnnotation id="text"><text>Review</text></textAnnotation>
        <association sourceRef="work" targetRef="text"/>
      XML
        <collaboration id="exchange">
          <participant id="internal" processRef="local:p"/>
          <participant id="external"><participantMultiplicity minimum="1" maximum="4"/></participant>
          <messageFlow sourceRef="work" targetRef="external"/>
        </collaboration>
      DECL
      defs = engine.compile(xml)
      local, remote = defs.collaborations.first.participants
      assert remote.black_box?
      assert_equal 4, remote.maximum
      assert_same defs.processes.first, local.process
      assert_equal "Review", local.process.artifacts.first.text
      node = local.process.lane_sets.first.lanes.first.child_lane_set.lanes.first.flow_nodes.first
      assert_same remote, node.message_flows.first.target
      assert node.frozen?
      ['processRef="absent"', 'processRef="other:p"'].each do |ref|
        assert_raises(InvalidDefinitionError) { engine.validate(xml.sub('processRef="local:p"', ref)) }
      end
      assert_raises(InvalidDefinitionError) { engine.compile(xml.sub('targetRef="external"', 'targetRef="internal"')) }
      assert_raises(InvalidDefinitionError) { engine.compile(xml.sub(">work<", ">missing<")) }
    end

    it "keeps passive XML inspection separate from runtime admission" do
      xml = model('<task id="t" xmlns:v="urn:vendor" v:instruction="x"/>')
      view = engine.read(xml)
      assert_equal ["p"], view.processes.select(&:executable).map(&:id)
      view.document.root.remove
      assert_equal xml, view.to_xml
      assert_raises(UnsupportedExtension) { engine.compile(view.to_xml) }
      assert_raises(InvalidDefinitionError) { engine.read("<!DOCTYPE definitions>" + xml) }
    end

    it "starts from a message exactly once and delegates a send to the configured publisher" do
      xml = model('<receiveTask instantiate="true" messageRef="m" id="r"/>' +
        flow("r", "send") + '<sendTask messageRef="out" id="send"/>',
        '<message id="m" name="request"/><message id="out" name="reply"/>')
      calls = []
      profile = Engine.new { |config| config.message_publisher = ->(node, msg) { calls << [node.step.id, msg.name] } }
      assert_raises(ExecutionError) { profile.start(xml) }
      root = profile.context(xml).start_with_message(message_name: "request").first
      assert root.completed?
      assert_equal [["send", "reply"]], calls
      assert_raises(ExecutionError) { Engine.new.context(xml).start_with_message(message_name: "request") }
    end

    it "persists parallel multiple catches and cancels losing alternatives" do
      xml = model(<<~XML, '<message id="m" name="M"/><signal id="sig" name="S"/><signalEventDefinition id="ref" signalRef="sig"/>')
        <startEvent id="s"/>#{flow("s", "wait")}
        <intermediateCatchEvent id="wait" parallelMultiple="true">
          <messageEventDefinition messageRef="m"/><eventDefinitionRef>ref</eventDefinitionRef>
        </intermediateCatchEvent>
      XML
      root = engine.start(xml)
      root.throw_message("M", variables: { "payload" => 5 })
      root = engine.restore(xml, execution_state: root.serialize)
      refute root.ended?
      root.child_by_step_id("wait").waiting_children.first.signal
      assert root.completed?
      assert_equal 5, root.variables["payload"]
      root = engine.start(xml.sub('parallelMultiple="true"', 'parallelMultiple="false"'))
      root.throw_message("M")
      assert root.completed?
    end

    it "reevaluates conditional catches when a sibling changes a variable" do
      xml = model(<<~XML)
        <startEvent id="s"/>#{flow("s", "work")}#{flow("s", "wait")}<task id="work"/>
        <intermediateCatchEvent id="wait"><conditionalEventDefinition>
          <condition xsi:type="tFormalExpression">ready = true</condition>
        </conditionalEventDefinition></intermediateCatchEvent>
      XML
      root = engine.start(xml, variables: { "ready" => false })
      root = engine.restore(xml, execution_state: root.serialize)
      root.child_by_step_id("work").signal({ "ready" => true })
      assert root.completed?
    end

    it "starts an event subprocess on demand and releases its passive subscription at scope end" do
      xml = model(<<~XML, '<message id="m" name="M"/>')
        <startEvent id="s"/>#{flow("s", "work")}<task id="work"/>
        <subProcess id="handler" triggeredByEvent="true">
          <startEvent id="on" isInterrupting="false"><messageEventDefinition messageRef="m"/></startEvent>
          #{flow("on", "handle")}<task id="handle"/>
        </subProcess>
      XML
      root = engine.start(xml)
      2.times do
        root = engine.restore(xml, execution_state: root.serialize)
        root.throw_message("M")
        root.child_by_step_id("handler").waiting_tasks.first.signal
        refute root.ended?
      end
      root.child_by_step_id("work").signal
      assert root.completed?
      assert_empty root.waiting_children
      root = engine.start(xml.sub('isInterrupting="false"', 'isInterrupting="true"'))
      root.throw_message("M")
      assert root.child_by_step_id("work").terminated?
      root.child_by_step_id("handler").waiting_tasks.first.signal
      assert root.completed?
    end

    it "supports pre- and post-tested standard loops with a restored counter" do
      xml = model(<<~XML)
        <task id="work"><standardLoopCharacteristics loopMaximum="4" testBefore="true">
          <loopCondition xsi:type="tFormalExpression">loopCounter &lt; limit</loopCondition>
        </standardLoopCharacteristics></task>
      XML
      assert engine.start(xml, variables: { limit: 0 }).completed?
      root = engine.start(xml.sub('testBefore="true"', 'testBefore="false"'), variables: { limit: 0 })
      root.children.first.waiting_tasks.first.signal
      assert root.completed?
      root = engine.start(xml, variables: { limit: 3 })
      3.times do |index|
        root = engine.restore(xml, execution_state: root.serialize)
        task = root.children.first.waiting_tasks.first
        assert_equal index + 1, task.scope_variables["loopCounter"]
        task.signal
      end
      assert root.completed?
    end

    it "cancels the remaining parallel instances once the completion condition is met" do
      xml = model(<<~XML)
        <task id="work"><multiInstanceLoopCharacteristics>
          <loopCardinality>3</loopCardinality>
          <completionCondition>nrOfCompletedInstances = 2</completionCondition>
        </multiInstanceLoopCharacteristics></task>
      XML
      root = engine.start(xml)
      root.children.first.waiting_tasks.last.signal
      root = engine.restore(xml, execution_state: root.serialize)
      root.children.first.waiting_tasks.first.signal
      assert root.completed?
      assert_equal 1, root.children.first.children.count(&:terminated?)
    end

    it "counts duplicate complex inputs, consumes one per edge and serializes reset rounds" do
      xml = model(<<~XML)
        <startEvent id="s"/><task id="left" completionQuantity="3"/><task id="right" completionQuantity="2"/>
        #{flow("s", "left")}#{flow("s", "right")}
        #{flow("left", "g", "x")}#{flow("right", "g", "y")}
        <complexGateway id="g"><activationCondition>x &gt;= 2</activationCondition></complexGateway>
        <sequenceFlow id="out" sourceRef="g" targetRef="t">
          <conditionExpression xsi:type="tFormalExpression">waitingForStart</conditionExpression>
        </sequenceFlow><task id="t"/>
      XML
      root = engine.start(xml)
      root.child_by_step_id("left").signal
      assert_equal 1, root.children_by_step_id("t").size
      assert_equal 2, root.children_by_step_id("g").first.local_variables["x"]
      assert_equal 1, root.children_by_step_id("g").count(&:resetting)
      root = engine.restore(xml, execution_state: root.serialize)
      root.child_by_step_id("right").signal
      assert_equal 2, root.children_by_step_id("t").size
      visits = root.children_by_step_id("g")
      assert_equal [%w[x y], %w[x y], %w[x]], visits.map(&:tokens_in)
      assert_equal 1, visits.last.local_variables["x"]
      assert_equal "join", visits.last.wait_reason
    end

    it "waits for a loop exit upstream of an inclusive merge across a restore" do
      xml = model(<<~XML)
        <startEvent id="s"/><task id="left"/><task id="right"/>
        <exclusiveGateway id="loop" default="exit"/><inclusiveGateway id="merge"/><task id="after"/>
        #{flow("s", "left")}#{flow("s", "right")}#{flow("left", "merge")}#{flow("right", "loop")}
        <sequenceFlow id="again" sourceRef="loop" targetRef="right">
          <conditionExpression xsi:type="tFormalExpression">repeat</conditionExpression>
        </sequenceFlow>
        #{flow("loop", "merge", "exit")}#{flow("merge", "after")}
      XML
      root = engine.start(xml)
      root.child_by_step_id("left").signal
      root.child_by_step_id("right").signal("repeat" => true)
      root = engine.restore(xml, execution_state: root.serialize)
      assert_equal ["right"], root.waiting_tasks.map { |task| task.step.id }
      root.child_by_step_id("right").signal("repeat" => false)
      assert_equal ["after"], root.waiting_tasks.map { |task| task.step.id }
      root.child_by_step_id("after").signal
      assert root.completed?
    end

    it "persists a complex gateway activation until the late input resets it" do
      xml = model(<<~XML)
        <startEvent id="s"/><task id="a"/><task id="b"/>#{flow("s", "a")}#{flow("s", "b")}
        #{flow("a", "g")}#{flow("b", "g")}
        <complexGateway id="g"><activationCondition>activationCount &gt;= 1</activationCondition></complexGateway>
        <sequenceFlow id="out" sourceRef="g" targetRef="t">
          <conditionExpression xsi:type="tFormalExpression">waitingForStart</conditionExpression>
        </sequenceFlow><task id="t"/>
      XML
      root = engine.start(xml)
      root.child_by_step_id("a").signal
      root.child_by_step_id("t").signal
      root = engine.restore(xml, execution_state: root.serialize)
      assert root.child_by_step_id("g").resetting
      root.child_by_step_id("b").signal
      assert root.completed?
      assert_equal 1, root.children_by_step_id("t").size
    end

    it "resolves data objects and explicit inputs and outputs without leaking local fields" do
      xml = model(<<~XML)
        <dataObject id="order" name="total"/><dataObjectReference id="ref" dataObjectRef="order"/>
        <task id="work">
          <ioSpecification>
            <dataInput id="i" name="invoice"/><dataOutput id="o" name="amount"/>
            <inputSet><dataInputRefs>i</dataInputRefs></inputSet>
            <outputSet><dataOutputRefs>o</dataOutputRefs></outputSet>
          </ioSpecification>
          <dataInputAssociation><sourceRef>ref</sourceRef><targetRef>i</targetRef></dataInputAssociation>
          <dataOutputAssociation><sourceRef>o</sourceRef><targetRef>ref</targetRef>
            <transformation>amount + 1</transformation>
          </dataOutputAssociation>
        </task>
      XML
      root = engine.start(xml, variables: { total: 11 })
      assert_equal 11, root.waiting_tasks.first.local_variables["invoice"]
      root = engine.restore(xml, execution_state: root.serialize)
      root.waiting_tasks.first.signal({ amount: 12, secret: "local" })
      assert_equal({ "total" => 13 }, root.variables.to_h)
      assert_raises(InvalidDefinitionError) { engine.compile(xml.sub(">ref<", ">missing<")) }
    end

    it "keeps collection order when standard loop instances finish out of order" do
      xml = model(<<~XML)
        <dataObject id="items" isCollection="true"/><dataObject id="results" isCollection="true"/>
        <task id="work"><multiInstanceLoopCharacteristics>
          <loopDataInputRef>items</loopDataInputRef><loopDataOutputRef>results</loopDataOutputRef>
          <inputDataItem id="i" name="item"/><outputDataItem id="o" name="value"/>
        </multiInstanceLoopCharacteristics></task>
      XML
      root = engine.start(xml, variables: { items: [2, 3] })
      root.children.first.waiting_tasks.reverse_each do |task|
        task.signal({ "value" => task.scope_variables["item"] * 2 })
      end
      assert_equal [4, 6], root.variables["results"]
    end

    it "binds an interface operation only to an explicitly registered service" do
      xml = model('<serviceTask id="work" operationRef="submit"/>', <<~XML)
        <interface id="api" name="API">
          <operation id="submit" name="Submit"><inMessageRef>m</inMessageRef></operation>
        </interface><message id="m" name="input"/>
      XML
      profile = Engine.new do |config|
        config.operation("submit", service: "registered")
        config.service("registered", ->(variables, _) { { "answer" => variables["input"] + 1 } })
      end
      root = profile.start(xml, variables: { input: 41 })
      root.run_automated_tasks
      assert_equal 42, root.variables["answer"]
      assert_raises(ExecutionError) { Engine.new.start(xml).run_automated_tasks }
    end

    it "compensates completed work in reverse order with the original snapshot before cancellation" do
      xml = model(<<~XML)
        <startEvent id="s"/>#{flow("s", "tx")}
        <transaction id="tx">
          <startEvent id="beginWork"/>#{flow("beginWork", "a")}
          <task id="a"/>#{flow("a", "b")}<task id="b"/>#{flow("b", "cancel")}
          <endEvent id="cancel"><cancelEventDefinition/></endEvent>
          <boundaryEvent id="ca" attachedToRef="a"><compensateEventDefinition/></boundaryEvent>
          <boundaryEvent id="cb" attachedToRef="b"><compensateEventDefinition/></boundaryEvent>
          <task id="undoA" isForCompensation="true"/><task id="undoB" isForCompensation="true"/>
          <association sourceRef="ca" targetRef="undoA" associationDirection="One"/>
          <association sourceRef="cb" targetRef="undoB" associationDirection="One"/>
        </transaction>
        #{flow("tx", "success")}<task id="success"/>
        <boundaryEvent id="aborted" attachedToRef="tx"><cancelEventDefinition/></boundaryEvent>
        #{flow("aborted", "failed")}<task id="failed"/>
      XML
      root = engine.start(xml)
      tx = root.child_by_step_id("tx")
      tx.child_by_step_id("a").signal({ "amount" => 1 })
      tx.child_by_step_id("b").signal({ "amount" => 2 })
      [["undoB", 2], ["undoA", 1]].each do |id, amount|
        root = engine.restore(xml, execution_state: root.serialize)
        task = root.child_by_step_id("tx").child_by_step_id("cancel").waiting_tasks.first
        assert_equal id, task.step.id
        assert_equal amount, task.scope_variables["amount"]
        task.signal
      end
      assert root.child_by_step_id("tx").terminated?
      assert_nil root.child_by_step_id("success")
      root.child_by_step_id("failed").signal
      assert root.completed?
    end

    it "resolves imported message QNames from trusted documents and ignores location hints" do
      xml = model('<receiveTask id="r" xmlns:m="urn:api" messageRef="m:order"/>',
        %(<import namespace="urn:api" location="https://invalid.example/ignored" importType="#{XML::Document::MODEL}"/>))
      api = %(<definitions xmlns="#{XML::Document::MODEL}" targetNamespace="urn:api"><message id="order" name="ORDER"/></definitions>)
      assert_raises(InvalidDefinitionError) { engine.compile(xml) }
      profile = Engine.new { |config| config.import("urn:api", api) }
      root = profile.start(xml)
      root.throw_message("ORDER")
      assert root.completed?
      assert_raises(InvalidDefinitionError) { profile.compile(xml.sub("m:order", "m:missing")) }
    end

    it "selects just the matching event-based instantiating branch" do
      xml = model(<<~XML, '<message id="m" name="M"/><message id="n" name="N"/>')
        <eventBasedGateway id="g" instantiate="true"/>
        #{flow("g", "a")}#{flow("g", "b")}
        <receiveTask id="a" messageRef="m"/><receiveTask id="b" messageRef="n"/>
        #{flow("a", "after")}<task id="after"/>
      XML
      root = engine.context(xml).start_with_message(message_name: "M").first
      assert root.child_by_step_id("after").waiting?
      assert_nil root.child_by_step_id("b")
    end

    it "resolves referenced performers and runs a reusable global manual task" do
      xml = model(<<~XML, '<resource id="team" name="Reviewers"/><globalManualTask id="review"/>')
        <startEvent id="s"/>#{flow("s", "work")}
        <userTask id="work"><humanPerformer><resourceRef>team</resourceRef></humanPerformer></userTask>
        #{flow("work", "call")}<callActivity id="call" calledElement="review"/>
      XML
      root = engine.start(xml)
      assert_equal [["humanPerformer", "team"]], root.waiting_tasks.first.resource_assignments
      root.waiting_tasks.first.signal
      assert root.completed?
      assert root.child_by_step_id("call").child_by_step_id("review").completed?
      assert_raises(InvalidDefinitionError) { engine.compile(xml.sub(">team<", ">missing<")) }
    end

    it "requires a registered data store and reads it through the adapter" do
      xml = model(<<~XML, '<dataStore id="store"/>')
        <dataStoreReference id="ref" dataStoreRef="store"/>
        <task id="work">
          <ioSpecification><dataInput id="i" name="field"/><inputSet/><outputSet/></ioSpecification>
          <dataInputAssociation><sourceRef>ref</sourceRef><targetRef>i</targetRef></dataInputAssociation>
        </task>
      XML
      assert_raises(InvalidDefinitionError) { engine.compile(xml) }
      adapter = Object.new
      def adapter.read(_execution) = 42
      profile = Engine.new { |config| config.data_store("store", adapter) }
      assert_equal 42, profile.start(xml).waiting_tasks.first.local_variables["field"]
    end

    it "lets the host select ad-hoc work and enforces sequential selection" do
      xml = model(<<~XML)
        <adHocSubProcess id="choices" ordering="Sequential">
          <task id="one"/><task id="two"/>
          <completionCondition>done = true</completionCondition>
        </adHocSubProcess>
      XML
      root = engine.start(xml)
      scope = root.child_by_step_id("choices")
      assert_empty scope.children
      scope.step.activate(scope, "two")
      assert_raises(ExecutionError) { scope.step.activate(scope, "one") }
      scope.waiting_tasks.first.signal({ "done" => false })
      root = engine.restore(xml, execution_state: root.serialize)
      scope = root.child_by_step_id("choices")
      scope.step.activate(scope, "one")
      scope.waiting_tasks.first.signal({ "done" => true })
      assert root.completed?
    end

    it "skips past anchored ticks and never schedules a duplicate of the current firing" do
      timer = TimerEventDefinition.new(time_cycle: "R3/2030-01-01T10:00:00Z/PT10M")
      assert_equal Time.utc(2030, 1, 1, 10, 10), timer.time_due(after: Time.utc(2030, 1, 1, 10, 5))
      assert_equal Time.utc(2030, 1, 1, 10, 20), timer.time_due(after: Time.utc(2030, 1, 1, 10, 10), occurrence: 1)
      assert_nil timer.time_due(after: Time.utc(2030, 1, 1, 10, 20), occurrence: 2)
      assert_raises(ExecutionError) { TimerEventDefinition.new(time_cycle: "R/PT0S").time_due }
    end

    it "cancels the whole group of alternative triggers when another event wins" do
      xml = model(<<~XML, '<message id="m" name="M"/><message id="n" name="N"/><signal id="signal" name="S"/>')
        <startEvent id="s"/>#{flow("s", "g")}<eventBasedGateway id="g"/>
        #{flow("g", "a")}#{flow("g", "b")}
        <intermediateCatchEvent id="a">
          <messageEventDefinition messageRef="m"/><signalEventDefinition signalRef="signal"/>
        </intermediateCatchEvent>
        <receiveTask id="b" messageRef="n"/>
      XML
      root = engine.start(xml)
      root.throw_message("N")
      assert root.completed?
      assert root.child_by_step_id("a").children.all?(&:terminated?)
    end

    it "does not broadcast a message to every participant with a matching start" do
      xml = model('<receiveTask instantiate="true" messageRef="m" id="r"/>', <<~XML)
        <message id="m" name="request"/>
        <process id="other" isExecutable="true">
          <receiveTask instantiate="true" messageRef="m" id="r2"/>
        </process>
      XML
      context = engine.context(xml)
      assert_raises(ExecutionError) { context.start_with_message(message_name: "request") }
      assert_empty context.executions
      roots = context.start_with_message(message_name: "request", process_id: "other")
      assert_equal ["other"], roots.map { |root| root.step.id }
      source = xml.sub('id="other" isExecutable="true"', 'id="other" isExecutable="false"')
      assert_equal ["p"], engine.context(source).start_with_message(message_name: "request").map { |root| root.step.id }
    end

    it "groups incoming tokens and emits the configured number per outgoing edge" do
      xml = model(<<~XML)
        <startEvent id="s"/>#{flow("s", "a")}#{flow("s", "b")}
        <task id="a"/><task id="b"/>#{flow("a", "work")}#{flow("b", "work")}
        <task id="work" startQuantity="2" completionQuantity="3"/>#{flow("work", "next")}
        <task id="next"/>
      XML
      root = engine.start(xml)
      root.child_by_step_id("a").signal
      assert_equal "quantity", root.child_by_step_id("work").wait_reason
      root = engine.restore(xml, execution_state: root.serialize)
      root.child_by_step_id("b").signal
      root.child_by_step_id("work").signal
      assert_equal ["next"] * 3, root.waiting_tasks.map { |task| task.step.id }
      root.waiting_tasks.each(&:signal)
      assert root.completed?
      assert_raises(InvalidDefinitionError) { engine.compile(xml.sub('startQuantity="2"', 'startQuantity="0"')) }
    end

    it "waits for a required input and distinguishes null from missing after restore" do
      xml = model(<<~XML)
        <dataObject id="source"/><task id="provide"/>
        <task id="work">
          <ioSpecification>
            <dataInput id="i" name="value"/><dataInput id="extra"/>
            <inputSet><dataInputRefs>i</dataInputRefs><optionalInputRefs>extra</optionalInputRefs></inputSet>
            <outputSet/>
          </ioSpecification>
          <dataInputAssociation><sourceRef>source</sourceRef><targetRef>i</targetRef></dataInputAssociation>
        </task>
      XML
      root = engine.start(xml)
      assert_equal "input_set", root.child_by_step_id("work").wait_reason
      root = engine.restore(xml, execution_state: root.serialize)
      root.child_by_step_id("provide").signal({source: nil})
      assert_equal({"value" => nil}, root.waiting_tasks.first.local_variables)
      root.waiting_tasks.first.signal
      assert root.completed?
    end

    it "selects available alternative sets and exports only the first matching output" do
      xml = model(<<~XML)
        <dataObject id="a"/><dataObject id="b"/>
        <task id="work">
          <ioSpecification>
            <dataInput id="one"/><dataInput id="two"/><dataOutput id="x"/><dataOutput id="y"/>
            <inputSet><dataInputRefs>one</dataInputRefs></inputSet><inputSet><dataInputRefs>two</dataInputRefs></inputSet>
            <outputSet><dataOutputRefs>x</dataOutputRefs></outputSet><outputSet><dataOutputRefs>y</dataOutputRefs></outputSet>
          </ioSpecification>
          <dataOutputAssociation><sourceRef>x</sourceRef><targetRef>a</targetRef></dataOutputAssociation>
          <dataOutputAssociation><sourceRef>y</sourceRef><targetRef>b</targetRef></dataOutputAssociation>
        </task>
      XML
      root = engine.start(xml, variables: {two: false})
      assert_equal({"two" => false}, root.waiting_tasks.first.local_variables)
      root.waiting_tasks.first.signal({x: 4, y: 7})
      assert_equal({"two" => false, "a" => 4}, root.variables)
    end

    it "unwinds completed work before delivering an escaping error" do
      xml = model(<<~XML, '<error id="err" errorCode="abort"/>')
        <startEvent id="s"/>#{flow("s", "sub")}
        <subProcess id="sub">
          <startEvent id="begin"/>#{flow("begin", "reserve")}<task id="reserve"/>#{flow("reserve", "fail")}
          <endEvent id="fail"><errorEventDefinition errorRef="err"/></endEvent>
          <boundaryEvent id="comp" attachedToRef="reserve"><compensateEventDefinition/></boundaryEvent>
          <task id="undo" isForCompensation="true"/>
          <association id="link" sourceRef="comp" targetRef="undo" associationDirection="One"/>
        </subProcess>
        <boundaryEvent id="catcher" attachedToRef="sub"><errorEventDefinition errorRef="err"/></boundaryEvent>
        #{flow("catcher", "recover")}<task id="recover"/>
      XML
      root = engine.start(xml)
      root.child_by_step_id("sub").child_by_step_id("reserve").signal({reference: 42})
      assert_nil root.child_by_step_id("recover")
      root = engine.restore(xml, execution_state: root.serialize)
      undo = root.child_by_step_id("sub").child_by_step_id("fail").waiting_tasks.first
      assert_equal "undo", undo.step.id
      assert_equal 42, undo.scope_variables["reference"]
      undo.signal
      root.child_by_step_id("recover").signal
      assert root.completed?
    end

    it "runs asynchronous compensation alongside the subsequent path" do
      xml = model(<<~XML)
        <startEvent id="s"/>#{flow("s", "a")}<task id="a"/>#{flow("a", "rollback")}
        <boundaryEvent id="comp" attachedToRef="a"><compensateEventDefinition/></boundaryEvent>
        <task id="undo" isForCompensation="true"/>
        <intermediateThrowEvent id="rollback"><compensateEventDefinition waitForCompletion="false"/></intermediateThrowEvent>
        #{flow("rollback", "after")}<task id="after"/>
        <association sourceRef="comp" targetRef="undo" associationDirection="One"/>
      XML
      root = engine.start(xml)
      root.waiting_tasks.first.signal
      assert_equal %w[after undo], root.waiting_tasks.map { |work| work.step.id }.sort
      root.child_by_step_id("after").signal
      refute root.completed?
      root.child_by_step_id("undo").signal
      assert root.completed?
    end

    it "restores a compensation event subprocess for each completed iteration" do
      xml = model(<<~XML)
        <startEvent id="s"/>#{flow("s", "sub")}
        <subProcess id="sub">
          <multiInstanceLoopCharacteristics isSequential="true"><loopCardinality>2</loopCardinality></multiInstanceLoopCharacteristics>
          <startEvent id="begin"/>#{flow("begin", "reserve")}<task id="reserve"/>#{flow("reserve", "reserved")}<endEvent id="reserved"/>
          <subProcess id="reverse" triggeredByEvent="true">
            <startEvent id="trigger"><compensateEventDefinition/></startEvent>
            #{flow("trigger", "undo")}<task id="undo"/>#{flow("undo", "done")}<endEvent id="done"/>
          </subProcess>
        </subProcess>
        #{flow("sub", "rollback")}<endEvent id="rollback"><compensateEventDefinition/></endEvent>
      XML
      root = engine.start(xml)
      2.times do |index|
        root.child_by_step_id("sub").children.last.child_by_step_id("reserve").signal({reference: index})
      end
      [1, 0].each do |index|
        root = engine.restore(xml, execution_state: root.serialize)
        task = root.child_by_step_id("rollback").children.last.waiting_tasks.first
        assert_equal "undo", task.step.id
        assert_equal index, task.scope_variables["reference"]
        task.signal
      end
      assert root.completed?
    end

    it "resolves an explicit definitional collaboration and the standard operation selector" do
      xml = model('<receiveTask id="receive" implementation="##WebService" messageRef="m"/>', <<~XML)
        <message id="m" name="Order"/>
        <collaboration id="exchange"><participant id="pool" processRef="p"/></collaboration>
      XML
      xml = xml.sub('isExecutable="true"', 'isExecutable="true" processType="Private" definitionalCollaborationRef="exchange"')
      process = engine.compile(xml).processes.first
      assert_equal "Private", process.process_type
      assert_equal "exchange", process.collaboration.id
      assert_equal "##WebService", process.receive_tasks.first.implementation_uri
      assert_raises(InvalidDefinitionError) { engine.compile(xml.sub('Ref="exchange"', 'Ref="missing"')) }
      assert_raises(UnsupportedInstruction) { engine.compile(xml.sub("##WebService", "urn:unregistered")) }
    end

    it "evaluates typed input, rejects overflow and builds an output field by assignment" do
      xml = model(<<~XML, '<itemDefinition id="number" xmlns:xs="http://www.w3.org/2001/XMLSchema" structureRef="xs:byte"/>')
        <dataObject id="amount" itemSubjectRef="number"/><dataObject id="answer"/>
        <task id="work">
          <ioSpecification><dataInput id="quantity"/><dataOutput id="value"/><inputSet/><outputSet/></ioSpecification>
          <dataInputAssociation><sourceRef>amount</sourceRef><targetRef>quantity</targetRef></dataInputAssociation>
          <dataOutputAssociation><targetRef>answer</targetRef>
            <assignment><from xsi:type="tFormalExpression">value + 1</from><to>answer.details.total</to></assignment>
          </dataOutputAssociation>
        </task>
      XML
      root = engine.start(xml, variables: {amount: "12"})
      assert_equal 12, root.waiting_tasks.first.local_variables.fetch("quantity")
      root.waiting_tasks.first.signal({value: 20})
      assert_equal 21, root.variables.dig("answer", "details", "total")
      assert_raises(ExecutionError) { engine.start(xml, variables: {amount: "128"}) }
    end

    it "uses registered XML schemas and refuses unregistered locations" do
      schema = <<~XML
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" targetNamespace="urn:order">
          <xs:element name="quantity" type="xs:positiveInteger"/>
        </xs:schema>
      XML
      xml = model(<<~XML, '<import namespace="urn:order" location="ignored" importType="http://www.w3.org/2001/XMLSchema"/><itemDefinition id="amount" xmlns:a="urn:order" structureRef="a:quantity"/>')
        <dataObject id="source" itemSubjectRef="amount"/>
        <task id="work">
          <ioSpecification><dataInput id="i"/><inputSet/><outputSet/></ioSpecification>
          <dataInputAssociation><sourceRef>source</sourceRef><targetRef>i</targetRef></dataInputAssociation>
        </task>
      XML
      bound = Engine.new { |profile| profile.import("urn:order", schema) }
      value = '<quantity xmlns="urn:order">14</quantity>'
      assert_equal value, bound.start(xml, variables: {source: value}).waiting_tasks.first.local_variables["i"]
      assert_raises(ExecutionError) { bound.start(xml, variables: {source: value.sub("14", "-1")}) }
      unsafe = schema.sub("<xs:element", '<xs:include schemaLocation="ignored"/><xs:element')
      assert_raises(InvalidDefinitionError) { Engine.new { |profile| profile.import("urn:order", unsafe) }.compile(xml) }
    end

    it "evaluates required parameters for the host resource resolver" do
      xml = model(<<~XML, '<resource id="team" name="Team"><resourceParameter id="unit" name="department" isRequired="true"/></resource>')
        <userTask id="review"><potentialOwner id="owners"><resourceRef>team</resourceRef>
          <resourceParameterBinding parameterRef="unit"><expression xsi:type="tFormalExpression">department</expression></resourceParameterBinding>
        </potentialOwner></userTask>
      XML
      root = engine.start(xml, variables: {department: "Finance"})
      assert_equal ["potentialOwner", {"resource" => "team", "parameters" => {"department" => "Finance"}}],
        root.waiting_tasks.first.resource_assignments.first
      assert_raises(InvalidDefinitionError) { engine.compile(xml.sub('parameterRef="unit"', 'parameterRef="bad"')) }
    end

    it "checks a trusted WSDL port without resolving its network address" do
      wsdl = <<~XML
        <definitions xmlns="http://schemas.xmlsoap.org/wsdl/" xmlns:w="urn:orders" targetNamespace="urn:orders">
          <message name="Order"/>
          <portType name="Orders"><operation name="Submit"><input message="w:Order"/></operation></portType>
        </definitions>
      XML
      profile = Engine.new { |config| config.import("urn:orders", wsdl) }
      xml = model('<serviceTask id="work" operationRef="submit"/>', <<~XML)
        <import namespace="urn:orders" location="ignored" importType="http://schemas.xmlsoap.org/wsdl/"/>
        <message id="order" name="Order"/>
        <interface id="api" name="API" xmlns:w="urn:orders" implementationRef="w:Orders">
          <operation id="submit" name="Submit"><inMessageRef>order</inMessageRef></operation>
        </interface>
      XML
      assert_equal [["input", "w:Order"]], profile.compile(xml).interfaces.first.operations.first.contract
      assert_raises(InvalidDefinitionError) { profile.compile(xml.sub('name="Submit"', 'name="Unknown"')) }
    end

    %w[None One All Complex].each do |behavior|
      it "throws the #{behavior} multi-instance events in completion order across restore" do
        reference = %w[None One].include?(behavior) ? %(#{behavior.downcase}BehaviorEventRef="tick") : ""
        rules = if behavior == "Complex"
          <<~XML
            <complexBehaviorDefinition><condition>=numberOfCompletedInstances = 2</condition>
              <event><signalEventDefinition signalRef="progress"/></event>
            </complexBehaviorDefinition>
          XML
        end
        xml = model(<<~XML, '<signal id="progress" name="progress"/><signalEventDefinition id="tick" signalRef="progress"/>')
          <task id="work"><multiInstanceLoopCharacteristics behavior="#{behavior}" #{reference}>
            <loopCardinality>3</loopCardinality>#{rules}
          </multiInstanceLoopCharacteristics></task>
        XML
        signals = []
        @listener = ->((kind, data)) { signals << data if kind == :signal_thrown }
        root = engine.start(xml)
        3.times do
          root = engine.restore(xml, execution_state: root.serialize)
          root.child_by_step_id("work").waiting_children.last.signal
        end
        assert root.completed?
        expected = { "One" => [1], "All" => [], "None" => [1, 2, 3], "Complex" => [2] }
        assert_equal expected.fetch(behavior), signals.map { |data| data[:variables]["numberOfCompletedInstances"] }
        signals.each do |data|
          assert_equal "progress", data[:signal_name]
          assert_equal 3, data[:variables]["numberOfActiveInstances"] + data[:variables]["numberOfCompletedInstances"]
        end
      end
    end

    it "retains independent starts at a parallel event gateway" do
      xml = model(<<~XML, '<message id="x" name="X"/><message id="y" name="Y"/>')
        <eventBasedGateway id="g" instantiate="true" eventGatewayType="Parallel"/>
        <receiveTask id="a" messageRef="x"/><receiveTask id="b" messageRef="y"/>
        #{flow("g", "a")}#{flow("g", "b")}
      XML
      root = engine.context(xml).start_with_message(message_name: "Y").first
      assert root.child_by_step_id("b").completed?
      refute root.ended?
      root = engine.restore(xml, execution_state: root.serialize)
      assert_raises(ExecutionError) { root.accept_start("b") }
      root.accept_start("a")
      assert root.completed?
    end

    it "collects every member before a parallel multiple start takes its first flow" do
      xml = model(<<~XML, '<message id="x" name="X"/><message id="y" name="Y"/>')
        <startEvent id="s" parallelMultiple="true">
          <messageEventDefinition messageRef="x"/><messageEventDefinition messageRef="y"/>
        </startEvent><task id="work"/>#{flow("s", "work")}
      XML
      root = engine.context(xml).start_with_message(message_name: "Y").first
      assert_empty root.children
      root = engine.restore(xml, execution_state: root.serialize)
      root.accept_start("s", index: 0)
      assert_equal "work", root.waiting_tasks.first.step.id
    end

    it "links a nested conversation call to its participants and rejects recursive calls" do
      declarations = <<~XML
        <globalConversation id="nested"><participant id="internal"/></globalConversation>
        <collaboration id="exchange">
          <participant id="external" processRef="p"/>
          <subConversation id="sub"><callConversation id="link" calledCollaborationRef="nested">
            <participantAssociation>
              <innerParticipantRef>internal</innerParticipantRef><outerParticipantRef>external</outerParticipantRef>
            </participantAssociation>
          </callConversation></subConversation>
          <conversationLink sourceRef="external" targetRef="sub"/>
        </collaboration>
      XML
      collaboration = engine.compile(model("", declarations)).collaborations.last
      assert_equal ["external"], collaboration.conversations.first.participant_refs
      assert_equal "nested", collaboration.all_conversations.last.called.id
      recursive = '<collaboration id="loop"><callConversation id="call" calledCollaborationRef="loop"/></collaboration>'
      assert_raises(InvalidDefinitionError) { engine.compile(model("", recursive)) }
    end
  end
end
