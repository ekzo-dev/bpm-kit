# frozen_string_literal: true

require "test_helper"

module BPM::BPMN
  describe "Transaction outcomes" do
    def model(body)
      <<~XML
        <definitions xmlns="#{XML::Document::MODEL}" targetNamespace="urn:transactions">
          <error id="hazard" errorCode="failed"/>
          <process id="p" isExecutable="true">
            <startEvent id="begin"/>#{path("begin", "tx", "success", "end")}
            #{body}
            <task id="success"/><endEvent id="end"/>
          </process>
        </definitions>
      XML
    end

    def path(*ids)
      ids.each_cons(2).map do |from, to|
        %(<sequenceFlow id="f_#{from}_#{to}" sourceRef="#{from}" targetRef="#{to}"/>)
      end.join
    end

    def transaction(outcome, loop_xml = "")
      definition = outcome == :cancel ? "<cancelEventDefinition/>" : '<errorEventDefinition errorRef="hazard"/>'
      <<~XML
        <transaction id="tx">
          #{loop_xml}
          <startEvent id="open"/>#{path("open", "reserve", "outcome")}
          <task id="reserve"/><endEvent id="outcome">#{definition}</endEvent>
          <boundaryEvent id="rollback" attachedToRef="reserve"><compensateEventDefinition/></boundaryEvent>
          <task id="undo" isForCompensation="true"/>
          <association sourceRef="rollback" targetRef="undo" associationDirection="One"/>
        </transaction>
        <boundaryEvent id="handler" attachedToRef="tx">#{definition}</boundaryEvent>
        #{path("handler", "recover", "end")}<task id="recover"/>
      XML
    end

    it "interrupts a transaction on a hazard without running an undo job" do
      xml = model(transaction(:error))
      root = engine.start(xml)
      root = engine.restore(xml, execution_state: root.serialize)
      tx = root.child_by_step_id("tx")
      tx.child_by_step_id("reserve").signal
      assert tx.terminated?
      assert_empty tx.child_by_step_id("outcome").children
      assert_equal %w[recover], root.waiting_tasks.map { |task| task.step.id }
      root.child_by_step_id("recover").signal
      assert root.completed?
    end

    it "preserves outer error recovery and skips the failed transaction's work" do
      body = transaction(:error).split('<boundaryEvent id="handler"').first
      xml = model(<<~XML).sub(path("begin", "tx", "success", "end"), path("begin", "earlier", "tx"))
        <task id="earlier"/>
        <boundaryEvent id="prior" attachedToRef="earlier"><compensateEventDefinition/></boundaryEvent>
        <task id="release" isForCompensation="true"/>
        #{body}
      XML
      xml = xml.sub("</process>", '<association sourceRef="prior" targetRef="release" associationDirection="One"/></process>')
      root = engine.start(xml)
      root.child_by_step_id("earlier").signal
      root.child_by_step_id("tx").child_by_step_id("reserve").signal
      root = engine.restore(xml, execution_state: root.serialize)
      recovery = root.child_by_step_id("tx").child_by_step_id("outcome")
      assert_equal %w[release], recovery.waiting_tasks.map { |task| task.step.id }
      recovery.waiting_tasks.first.signal
      assert root.terminated?
      assert_equal "failed", root.uncaught_error_code
    end

    [true, false].each do |sequential|
      it "cancels the transaction body once after undo across restore, sequential=#{sequential}" do
        loop_xml = <<~XML
          <multiInstanceLoopCharacteristics isSequential="#{sequential}">
            <loopCardinality>3</loopCardinality>
          </multiInstanceLoopCharacteristics>
        XML
        xml = model(transaction(:cancel, loop_xml))
        root = engine.start(xml)
        tx = root.child_by_step_id("tx")
        selected = tx.children.last
        selected.child_by_step_id("reserve").signal("receipt" => "saved")
        assert (tx.children - [selected]).all?(&:terminated?)
        assert_nil root.child_by_step_id("recover")
        root = engine.restore(xml, execution_state: root.serialize)
        tx = root.child_by_step_id("tx")
        undo = tx.children.last.child_by_step_id("outcome").waiting_tasks.first
        assert_equal "saved", undo.scope_variables["receipt"]
        undo.signal
        assert tx.terminated?
        assert_equal 1, root.children_by_step_id("recover").size
        assert_nil root.child_by_step_id("success")
        root.child_by_step_id("recover").signal
        assert root.completed?
      end
    end

    it "rejects a non-interrupting error boundary or error start" do
      xml = model(transaction(:error))
      assert_raises(InvalidDefinitionError) { engine.validate(xml.sub('id="handler"', 'id="handler" cancelActivity="false"')) }
      xml = model(<<~XML)
        <task id="tx"/>
        <subProcess id="scope" triggeredByEvent="true">
          <startEvent id="caught" isInterrupting="false"><errorEventDefinition errorRef="hazard"/></startEvent>
          #{path("caught", "handled")}<endEvent id="handled"/>
        </subProcess>
      XML
      assert_raises(InvalidDefinitionError) { engine.compile(xml) }
    end
  end
end
