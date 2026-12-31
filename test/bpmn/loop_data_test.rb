# frozen_string_literal: true

require "test_helper"

module BPM::BPMN
  describe "BPMN multi-instance data" do
    def model(body)
      <<~XML
        <definitions xmlns="#{XML::Document::MODEL}" xmlns:xs="#{ItemDefinition::XSD}" targetNamespace="urn:loop">
          <itemDefinition id="number" structureRef="xs:short"/>
          <itemDefinition id="text" structureRef="xs:string"/>
          <process id="p" isExecutable="true">
            <dataObject id="orders" isCollection="true"/>
            <dataObject id="results" isCollection="true"/>
            #{body}
          </process>
        </definitions>
      XML
    end

    def task(sequential)
      model(<<~XML)
        <task id="work">
          <ioSpecification>
            <dataInput id="lines" itemSubjectRef="number" isCollection="true"/>
            <dataInput id="price" itemSubjectRef="number"/>
            <dataOutput id="charge" itemSubjectRef="number"/>
            <dataOutput id="totals" itemSubjectRef="number" isCollection="true"/>
            <inputSet><dataInputRefs>lines</dataInputRefs><dataInputRefs>price</dataInputRefs></inputSet>
            <outputSet><dataOutputRefs>charge</dataOutputRefs><dataOutputRefs>totals</dataOutputRefs></outputSet>
          </ioSpecification>
          <dataInputAssociation><sourceRef>orders</sourceRef><targetRef>lines</targetRef></dataInputAssociation>
          <dataInputAssociation><sourceRef>line</sourceRef><targetRef>price</targetRef>
            <transformation>line + 1</transformation>
          </dataInputAssociation>
          <dataOutputAssociation><sourceRef>charge</sourceRef><targetRef>result</targetRef>
            <transformation>charge * 2</transformation>
          </dataOutputAssociation>
          <dataOutputAssociation><sourceRef>totals</sourceRef><targetRef>results</targetRef></dataOutputAssociation>
          <multiInstanceLoopCharacteristics isSequential="#{sequential}">
            <loopDataInputRef>lines</loopDataInputRef><loopDataOutputRef>totals</loopDataOutputRef>
            <inputDataItem id="line" itemSubjectRef="number"/>
            <outputDataItem id="result" itemSubjectRef="number"/>
          </multiInstanceLoopCharacteristics>
        </task>
      XML
    end

    [false, true].each do |sequential|
      it "isolates typed item mappings and publishes the ordered aggregate once, sequential=#{sequential}" do
        xml = task(sequential)
        engine.validate(xml)
        root = engine.start(xml, variables: {orders: %w[1 4]})
        order = sequential ? [0, 1] : [1, 0]
        order.each do |index|
          root = engine.restore(xml, execution_state: root.serialize)
          instance = root.child_by_step_id("work").children.fetch(index)
          refute root.variables.key?("results")
          refute instance.local_variables.key?("lines")
          assert_equal [2, 5][index], instance.local_variables["price"]
          instance.signal("charge" => instance.local_variables["price"].to_s)
        end
        assert root.completed?
        assert_equal({"orders" => %w[1 4], "results" => [4, 10]}, root.variables)
      end
    end

    it "continues a sequential collection from a legacy checkpoint over two restores" do
      xml = model(<<~XML)
        <task id="work"><multiInstanceLoopCharacteristics isSequential="true">
          <loopDataInputRef>orders</loopDataInputRef><inputDataItem id="item"/>
        </multiInstanceLoopCharacteristics></task>
      XML
      initial = engine.start(xml, variables: {orders: [1, 2, 3]})
      snapshot = JSON.parse(initial.serialize)
      body = snapshot["children"].first
      body["multi_instance_items"] = body.delete("local_variables").fetch("orders")
      [1, 2, 3].each do |expected|
        root = engine.restore(xml, execution_state: snapshot)
        work = root.child_by_step_id("work").waiting_tasks.first
        assert_equal expected, work.local_variables.fetch("item")
        work.signal
        snapshot = JSON.parse(root.serialize)
        refute snapshot["children"].first.key?("multi_instance_items")
      end
      assert_equal "completed", snapshot.fetch("status")
    end

    it "distinguishes an empty collection from a missing one and enforces item types" do
      xml = task(false)
      root = engine.start(xml)
      assert_equal "input_set", root.child_by_step_id("work").wait_reason
      root = engine.restore(xml, execution_state: root.serialize)
      root.child_by_step_id("work").retry_transition("orders" => [])
      assert root.completed?
      assert_equal [], root.variables["results"]
      assert_raises(ExecutionError) { engine.start(xml, variables: {orders: [40_000]}) }
      assert_raises(ExecutionError) { engine.start(xml, variables: {orders: "1"}) }
      assert_raises(InvalidDefinitionError) { engine.compile(xml.sub('id="line" itemSubjectRef="number"', 'id="line" itemSubjectRef="text"')) }
      assert_raises(InvalidDefinitionError) { engine.compile(xml.sub('id="lines" itemSubjectRef="number" isCollection="true"', 'id="lines"')) }
    end

    it "preserves missing per-instance output across a retry, including for embedded subprocesses" do
      xml = model(<<~XML)
        <subProcess id="batch">
          <ioSpecification><dataOutput id="confirmed"/><inputSet/><outputSet><dataOutputRefs>confirmed</dataOutputRefs></outputSet></ioSpecification>
          <multiInstanceLoopCharacteristics isSequential="true">
            <loopCardinality>2</loopCardinality>
            <loopDataOutputRef>results</loopDataOutputRef>
            <outputDataItem id="item" name="value" itemSubjectRef="number"/>
          </multiInstanceLoopCharacteristics>
          <task id="work"/>
        </subProcess>
      XML
      root = engine.start(xml)
      root.child_by_step_id("batch").children.first.child_by_step_id("work").signal("value" => "6")
      root = engine.restore(xml, execution_state: root.serialize)
      batch = root.child_by_step_id("batch")
      assert_equal 1, batch.children.size
      assert_equal "output_set", batch.children.first.wait_reason
      batch.children.first.retry_transition("confirmed" => true)
      batch.children.last.child_by_step_id("work").signal("value" => "5", "confirmed" => true)
      assert root.completed?
      assert_equal [6, 5], root.variables["results"]
    end
  end
end
