# frozen_string_literal: true

require "test_helper"

module BPM::BPMN
  describe "BPMN recovery and event subscriptions" do
    def model(body, declarations = "")
      <<~XML
        <definitions xmlns="#{XML::Document::MODEL}" xmlns:xsi="#{XML::Document::XSI}" targetNamespace="urn:recovery">
          #{declarations}
          <process id="p" isExecutable="true">#{body}</process>
        </definitions>
      XML
    end

    def path(*ids)
      ids.each_cons(2).map do |from, to|
        %(<sequenceFlow id="f_#{from}_#{to}" sourceRef="#{from}" targetRef="#{to}"/>)
      end.join
    end

    def event_handler(trigger = '<messageEventDefinition messageRef="msg"/>', interrupt: false)
      <<~XML
        <subProcess id="handler" triggeredByEvent="true">
          <startEvent id="on" isInterrupting="#{interrupt}">#{trigger}</startEvent>
          #{path("on", "react", "done")}<task id="react"/><endEvent id="done"/>
        </subProcess>
      XML
    end

    def process_state(root)
      XPathBindings.new(root, root.scope_variables, nil).read("getProcessInstanceAttribute", %w[p state])
    end

    it "stops accepting events after the last normal path but drains every running handler" do
      xml = model(<<~XML, '<message id="msg" name="notice"/>')
        <startEvent id="s"/>#{path("s", "work", "end")}#{path("s", "other", "end")}
        <task id="work"/><task id="other"/><endEvent id="end"/>
        #{event_handler}
      XML
      root = engine.start(xml)
      root.throw_message("notice")
      root.child_by_step_id("work").signal
      assert_equal "Active", process_state(root)
      root.throw_message("notice")
      root.child_by_step_id("other").signal
      root = engine.restore(xml, execution_state: root.serialize)
      refute root.children.any? { |node| node.event_scope_id && !node.ended? }
      assert_equal "Completing", process_state(root)
      root.throw_message("notice")
      assert_equal %w[react react], active_jobs(root).map { |job| job.step.id }
      active_jobs(root).first.signal
      refute root.ended?
      root = engine.restore(xml, execution_state: root.serialize)
      active_jobs(root).first.signal
      assert root.completed?
      assert_equal "Completed", process_state(root)
    end

    it "withdraws grouped start subscriptions while the embedded scope waits for a required output" do
      triggers = '<messageEventDefinition messageRef="msg"/><signalEventDefinition signalRef="sig"/>'
      xml = model(<<~XML, '<message id="msg" name="notice"/><signal id="sig" name="alert"/>')
        <startEvent id="s"/>#{path("s", "sub", "end")}<endEvent id="end"/>
        <subProcess id="sub">
          <ioSpecification>
            <dataOutput id="value"/><inputSet/><outputSet><dataOutputRefs>value</dataOutputRefs></outputSet>
          </ioSpecification>
          <startEvent id="begin"/>#{path("begin", "endSub")}<endEvent id="endSub"/>
          #{event_handler(triggers)}
        </subProcess>
      XML
      root = engine.start(xml)
      sub = root.child_by_step_id("sub")
      assert_equal "output_set", sub.wait_reason
      assert sub.child_by_step_id("on").children.all?(&:terminated?)
      sub.throw_message("notice")
      assert_empty active_jobs(root)
      sub.retry_transition("value" => 1)
      assert root.completed?
    end

    it "keeps the original context available to a terminating interrupt handler across restore" do
      xml = model(<<~XML, '<message id="msg" name="notice"/>')
        <startEvent id="s"/>#{path("s", "work", "end")}<task id="work"/><endEvent id="end"/>
        #{event_handler(interrupt: true)}
      XML
      root = engine.start(xml, variables: { "ticket" => 12 })
      root.throw_message("notice")
      root = engine.restore(xml, execution_state: root.serialize)
      assert_equal "Terminating", process_state(root)
      assert root.child_by_step_id("work").terminated?
      assert_equal 12, active_jobs(root).first.scope_variables["ticket"]
      active_jobs(root).first.signal
      assert root.completed?
    end

    it "cancels unstarted fork branches when the first path raises a handled error" do
      xml = model(<<~XML, '<error id="err" errorCode="oops"/>')
        <startEvent id="s"/>#{path("s", "bad")}#{path("s", "unexpected", "end")}
        <endEvent id="bad"><errorEventDefinition errorRef="err"/></endEvent>
        <task id="unexpected"/><endEvent id="end"/>
        #{event_handler('<errorEventDefinition errorRef="err"/>', interrupt: true)}
      XML
      root = engine.start(xml)
      assert_equal ["react"], active_jobs(root).map { |job| job.step.id }
      assert_equal "Failing", process_state(root)
      active_jobs(root).first.signal
      assert root.completed?

      inline = xml.sub(path("on", "react", "done"), path("on", "done")).sub('<task id="react"/>', "")
      root = engine.start(inline)
      assert root.completed?
      assert_nil root.child_by_step_id("unexpected")
    end

    def nested_loop(sequential, stop: false)
      condition = '<completionCondition xsi:type="tFormalExpression">numberOfCompletedInstances = 1</completionCondition>' if stop
      model(<<~XML)
        <startEvent id="s"/>#{path("s", "outer", "rollback")}
        <subProcess id="outer">
          <multiInstanceLoopCharacteristics isSequential="#{sequential}">
            <loopCardinality>2</loopCardinality>#{condition}
          </multiInstanceLoopCharacteristics>
          <startEvent id="begin"/>#{path("begin", "work", "done")}<task id="work"/><endEvent id="done"/>
          <boundaryEvent id="cancel" attachedToRef="work"><compensateEventDefinition/></boundaryEvent>
          <task id="undo" isForCompensation="true"/>
          <association sourceRef="cancel" targetRef="undo" associationDirection="One"/>
        </subProcess>
        <endEvent id="rollback"><compensateEventDefinition activityRef="outer"/></endEvent>
      XML
    end

    [true, false].each do |sequential|
      it "unwinds nested scopes in reverse completion order, sequential=#{sequential}" do
        xml = nested_loop(sequential)
        root = engine.start(xml)
        2.times do |index|
          root = engine.restore(xml, execution_state: root.serialize)
          instance = root.child_by_step_id("outer").children.reverse.find { |task| !task.ended? }
          instance.child_by_step_id("work").signal("ref" => index)
        end
        [1, 0].each do |index|
          root = engine.restore(xml, execution_state: root.serialize)
          undo = root.child_by_step_id("rollback").waiting_tasks.first
          assert_equal "undo", undo.step.id
          assert_equal index, undo.scope_variables["ref"]
          undo.signal
        end
        assert root.completed?
      end

      it "skips a partial multi-instance group on compensation, sequential=#{sequential}" do
        root = engine.start(nested_loop(sequential, stop: true))
        root.child_by_step_id("outer").children.first.child_by_step_id("work").signal
        assert root.completed?
        assert_empty root.child_by_step_id("rollback").children
      end
    end

    def recursive_loop(sequential, async: false, targeted: true)
      handler = <<~XML
        <subProcess id="recover" triggeredByEvent="true">
          <startEvent id="compensate"><compensateEventDefinition/></startEvent>
          #{path("compensate", "verify", "select", "rest")}
          <task id="verify"/>
          <intermediateThrowEvent id="select">
            <compensateEventDefinition #{'activityRef="work"' if targeted}/>
          </intermediateThrowEvent>
          <endEvent id="rest"><compensateEventDefinition/></endEvent>
        </subProcess>
      XML
      extra = <<~XML
        <task id="charge"/>#{path("work", "charge", "done")}
        <boundaryEvent id="refundLink" attachedToRef="charge"><compensateEventDefinition/></boundaryEvent>
        <task id="refund" isForCompensation="true"/>
      XML
      link = '<association sourceRef="refundLink" targetRef="refund" associationDirection="One"/>'
      nested_loop(sequential).sub(path("work", "done"), extra)
        .sub('<association sourceRef="cancel"', link + '<association sourceRef="cancel"')
        .sub('<boundaryEvent id="cancel"', handler + '<boundaryEvent id="cancel"')
        .sub('activityRef="outer"', %(activityRef="outer" waitForCompletion="#{!async}"))
    end

    [true, false].each do |sequential|
      it "isolates nested compensation per completed instance after restore, sequential=#{sequential}" do
        xml = recursive_loop(sequential)
        engine.validate(xml)
        root = engine.start(xml)
        %w[first second].each do |receipt|
          instance = root.child_by_step_id("outer").children.reverse.find { |task| !task.ended? }
          instance.child_by_step_id("work").signal("receipt" => receipt)
          instance.child_by_step_id("charge").signal("payment" => receipt)
        end
        %w[second first].each do |receipt|
          %w[verify undo refund].each do |id|
            root = engine.restore(xml, execution_state: root.serialize)
            tasks = root.children.flat_map { |child| active_jobs(child) }
            assert_equal [id], tasks.map { |task| task.step.id }
            assert_equal receipt, tasks.first.scope_variables["receipt"]
            assert_equal receipt, tasks.first.scope_variables["payment"] if id == "refund"
            tasks.first.signal
          end
        end
        assert root.completed?
      end
    end

    def active_jobs(node)
      return [] if node.ended?
      return [node] if node.waiting? && node.step.is_a?(Task)
      node.children.flat_map { |child| active_jobs(child) }
    end

    it "can unwind each instance independently from a non-blocking outer throw" do
      xml = recursive_loop(false, async: true, targeted: false)
      root = engine.start(xml)
      root.child_by_step_id("outer").children.each_with_index do |instance, index|
        instance.child_by_step_id("work").signal("receipt" => index)
        instance.child_by_step_id("charge").signal
      end
      %w[verify refund undo].each do |id|
        root = engine.restore(xml, execution_state: root.serialize)
        tasks = active_jobs(root)
        assert_equal [id, id], tasks.map { |task| task.step.id }
        assert_equal [1, 0], tasks.map { |task| task.scope_variables["receipt"] }
        tasks.reverse_each(&:signal)
      end
      assert root.completed?
    end

    it "disallows compensation references outside the completed parent activity" do
      xml = recursive_loop(true)
      %w[outer rollback done missing].each do |id|
        assert_raises(InvalidDefinitionError) { engine.compile(xml.sub('activityRef="work"', %(activityRef="#{id}"))) }
      end
    end

    it "compensates a whole loop through its boundary exactly once after full completion" do
      xml = model(<<~XML)
        <startEvent id="s"/>#{path("s", "work", "rollback")}
        <task id="work"><multiInstanceLoopCharacteristics isSequential="true">
          <loopCardinality>2</loopCardinality>
        </multiInstanceLoopCharacteristics></task>
        <boundaryEvent id="cancel" attachedToRef="work"><compensateEventDefinition/></boundaryEvent>
        <task id="undo" isForCompensation="true"/>
        <endEvent id="rollback"><compensateEventDefinition/></endEvent>
        <association sourceRef="cancel" targetRef="undo" associationDirection="One"/>
      XML
      root = engine.start(xml)
      2.times { root.child_by_step_id("work").children.last.signal }
      undo = root.child_by_step_id("rollback").waiting_tasks
      assert_equal ["undo"], undo.map { |task| task.step.id }
      undo.first.signal
      assert root.completed?

      early = xml.sub("</multiInstanceLoopCharacteristics>", <<~XML)
        <completionCondition xsi:type="tFormalExpression">numberOfCompletedInstances = 1</completionCondition>
        </multiInstanceLoopCharacteristics>
      XML
      root = engine.start(early)
      root.child_by_step_id("work").children.first.signal
      assert root.completed?
      assert_empty root.child_by_step_id("rollback").children
    end

    it "maps only explicit progress event inputs and progress counters for a completed iteration" do
      xml = model(<<~XML, '<signal id="progress" name="progress"/>')
        <dataObject id="info" name="reference"/>
        <task id="work"><multiInstanceLoopCharacteristics behavior="Complex">
          <loopCardinality>2</loopCardinality>
          <complexBehaviorDefinition><condition>accepted = true</condition>
            <event>
              <dataInput id="key" name="receipt"/>
              <dataInputAssociation><sourceRef>info</sourceRef><targetRef>key</targetRef></dataInputAssociation>
              <signalEventDefinition signalRef="progress"/>
            </event>
          </complexBehaviorDefinition>
        </multiInstanceLoopCharacteristics></task>
      XML
      signals = []
      @listener = ->((kind, data)) { signals << data if kind == :signal_thrown }
      root = engine.start(xml, variables: {secret: 42})
      root.children.first.children.last.signal("accepted" => false, "reference" => 1)
      root = engine.restore(xml, execution_state: root.serialize)
      root.children.first.children.first.signal("accepted" => true, "reference" => 2)
      assert_equal 1, signals.size
      assert_equal 2, signals.first[:variables]["receipt"]
      assert_equal 2, signals.first[:variables]["numberOfCompletedInstances"]
      refute signals.first[:variables].key?("secret")
    end

    it "publishes one referenced message for the first successful iteration only" do
      xml = model(<<~XML, '<message id="m" name="progress"/><messageEventDefinition id="first" messageRef="m"/>')
        <task id="work"><multiInstanceLoopCharacteristics behavior="One" oneBehaviorEventRef="first">
          <loopCardinality>2</loopCardinality>
        </multiInstanceLoopCharacteristics></task>
      XML
      events = []
      profile = Engine.new do |config|
        config.message_publisher = ->(source, message) { events << [message.id, source.local_variables["numberOfCompletedInstances"]] }
      end
      root = profile.start(xml)
      root.children.first.children.first.signal
      root = profile.restore(xml, execution_state: root.serialize)
      root.children.first.children.last.signal
      assert_equal [["m", 1]], events
    end

    it "catches a matching escalation once alongside a signal and cancels the other trigger" do
      xml = model(<<~XML, '<signal id="other" name="other"/><escalation id="esc" escalationCode="review"/>')
        <startEvent id="s"/>#{path("s", "work")}<task id="work"/>
        <boundaryEvent id="catcher" attachedToRef="work">
          <signalEventDefinition signalRef="other"/><escalationEventDefinition escalationRef="esc"/>
        </boundaryEvent>#{path("catcher", "check")}<task id="check"/>
      XML
      root = engine.start(xml)
      root = engine.restore(xml, execution_state: root.serialize)
      work = root.child_by_step_id("work")
      refute work.throw_escalation("wrong")
      work.throw_escalation("review")
      assert work.terminated?
      assert_equal ["check"], root.waiting_tasks.map { |task| task.step.id }
      assert root.child_by_step_id("catcher").children.first.terminated?
    end

    it "throws a signal and a coded escalation from the same event" do
      xml = model(<<~XML, '<signal id="s" name="review"/><escalation id="e" escalationCode="high"/>')
        <startEvent id="begin"/>#{path("begin", "send", "end")}
        <intermediateThrowEvent id="send">
          <signalEventDefinition signalRef="s"/><escalationEventDefinition escalationRef="e"/>
        </intermediateThrowEvent><endEvent id="end"/>
      XML
      seen = []
      @listener = ->((kind, data)) { seen << [kind, data[:signal_name] || data[:escalation_code]] if [:signal_thrown, :escalation_thrown].include?(kind) }
      assert engine.start(xml).completed?
      assert_equal [[:signal_thrown, "review"], [:escalation_thrown, "high"]], seen
    end

    it "keeps a finite timer independent of sibling messages on a repeating boundary" do
      xml = model(<<~XML, '<message id="m" name="order"/>')
        <startEvent id="s"/>#{path("s", "work")}<task id="work"/>
        <boundaryEvent id="alarm" attachedToRef="work" cancelActivity="false">
          <messageEventDefinition messageRef="m"/>
          <timerEventDefinition><timeCycle>R2/PT30S</timeCycle></timerEventDefinition>
        </boundaryEvent>#{path("alarm", "notify")}<task id="notify"/>
      XML
      root = engine.start(xml)
      alarm = -> { root.child_by_step_id("alarm") }
      deadline = alarm.call.children.last.timer_expires_at
      travel 5.seconds do
        alarm.call.children.first.signal
        assert_equal deadline, alarm.call.children.last.timer_expires_at
      end
      2.times do
        root = engine.restore(xml, execution_state: root.serialize)
        alarm.call.waiting_children.last.signal
      end
      assert_equal [0], alarm.call.waiting_children.map(&:trigger_index)
      alarm.call.children.first.signal
      assert_equal [0], alarm.call.waiting_children.map(&:trigger_index)
      assert_equal 4, root.children_by_step_id("notify").size
    end
  end
end
