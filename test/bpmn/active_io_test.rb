# frozen_string_literal: true

require "test_helper"

module BPM::BPMN
  describe "Data while an embedded activity executes" do
    def model
      <<~XML
        <definitions xmlns="#{XML::Document::MODEL}" xmlns:xsi="#{XML::Document::XSI}"
                     xmlns:xs="#{ItemDefinition::XSD}" targetNamespace="urn:active">
          <itemDefinition id="number" structureRef="xs:short"/>
          <process id="p" isExecutable="true">
            <dataObject id="price"/><dataObject id="published"/><dataObject id="final"/>
            <startEvent id="begin"/>
            <sequenceFlow id="one" sourceRef="begin" targetRef="batch"/>
            <sequenceFlow id="two" sourceRef="begin" targetRef="change"/>
            <task id="change"/><sequenceFlow id="endChange" sourceRef="change" targetRef="done"/>
            <subProcess id="batch">
              <ioSpecification>
                <dataInput id="quote" itemSubjectRef="number"/>
                <dataOutput id="partial" itemSubjectRef="number"/>
                <dataOutput id="summary"/>
                <inputSet id="request">
                  <dataInputRefs>quote</dataInputRefs>
                  <whileExecutingInputRefs>quote</whileExecutingInputRefs>
                  <outputSetRefs>reply</outputSetRefs>
                </inputSet>
                <outputSet id="reply">
                  <dataOutputRefs>partial</dataOutputRefs><dataOutputRefs>summary</dataOutputRefs>
                  <whileExecutingOutputRefs>partial</whileExecutingOutputRefs>
                </outputSet>
              </ioSpecification>
              <dataInputAssociation><sourceRef>price</sourceRef><targetRef>quote</targetRef></dataInputAssociation>
              <dataOutputAssociation><sourceRef>partial</sourceRef><targetRef>published</targetRef></dataOutputAssociation>
              <dataOutputAssociation><sourceRef>summary</sourceRef><targetRef>final</targetRef></dataOutputAssociation>
              <startEvent id="open"/><sequenceFlow id="start" sourceRef="open" targetRef="calculate"/>
              <task id="calculate"/><sequenceFlow id="next" sourceRef="calculate" targetRef="verify"/>
              <task id="verify"/><sequenceFlow id="close" sourceRef="verify" targetRef="closed"/>
              <endEvent id="closed"/>
            </subProcess>
            <sequenceFlow id="endBatch" sourceRef="batch" targetRef="done"/><endEvent id="done"/>
          </process>
        </definitions>
      XML
    end

    it "refreshes typed inputs and exposes only declared intermediate outputs across restores" do
      xml = model
      engine.validate(xml)
      root = engine.start(xml, variables: {price: "2"})
      assert_equal 2, root.child_by_step_id("batch").scope_variables["quote"]
      root.child_by_step_id("change").signal("price" => "4")
      root = engine.restore(xml, execution_state: root.serialize)
      batch = root.child_by_step_id("batch")
      assert_equal 4, batch.child_by_step_id("calculate").scope_variables["quote"]
      batch.child_by_step_id("calculate").signal("partial" => "8", "summary" => "ready")
      assert_equal({"price" => "4", "published" => 8}, root.variables)
      root = engine.restore(xml, execution_state: root.serialize)
      root.child_by_step_id("batch").child_by_step_id("verify").signal("partial" => "9")
      assert root.completed?
      assert_equal({"price" => "4", "published" => 9, "final" => "ready"}, root.variables)
    end

    it "lets a late optional input wake a nested conditional catch" do
      xml = model.sub("<whileExecutingInputRefs>", "<optionalInputRefs>quote</optionalInputRefs><whileExecutingInputRefs>")
        .sub('<task id="calculate"/>', <<~XML)
          <intermediateCatchEvent id="calculate"><conditionalEventDefinition>
            <condition xsi:type="tFormalExpression">quote = 4</condition>
          </conditionalEventDefinition></intermediateCatchEvent>
        XML
      root = engine.start(xml)
      root = engine.restore(xml, execution_state: root.serialize)
      assert_nil root.child_by_step_id("batch").child_by_step_id("verify")
      root.child_by_step_id("change").signal("price" => "4")
      verify = root.child_by_step_id("batch").child_by_step_id("verify")
      assert verify.waiting?
      verify.signal("partial" => 1, "summary" => false)
      assert root.completed?
      assert_equal false, root.variables["final"]
    end

    it "still waits for a required initial value and rejects an invalid intermediate value" do
      root = engine.start(model)
      assert_equal "input_set", root.child_by_step_id("batch").wait_reason
      root.child_by_step_id("change").signal("price" => "0")
      batch = root.child_by_step_id("batch")
      assert_equal 0, batch.scope_variables["quote"]
      assert_raises(ExecutionError) { batch.child_by_step_id("calculate").signal("partial" => "40000") }
      refute root.variables.key?("published")
    end

    it "keeps ordinary inputs fixed and final outputs local until the scope completes" do
      xml = model.gsub(%r{<whileExecuting(\w+)Refs>\w+</whileExecuting\1Refs>}, "")
      root = engine.start(xml, variables: {price: "2"})
      root.child_by_step_id("change").signal("price" => "4")
      batch = root.child_by_step_id("batch")
      assert_equal 2, batch.scope_variables["quote"]
      batch.child_by_step_id("calculate").signal("partial" => "7", "summary" => "ok")
      assert_equal({"price" => "4"}, root.variables)
      batch.child_by_step_id("verify").signal
      assert root.completed?
      assert_equal({"price" => "4", "published" => 7, "final" => "ok"}, root.variables)
    end

    it "wakes a sibling on an intermediate output and cancels without sending the final fields" do
      xml = model.sub('<task id="change"/>', <<~XML)
        <intermediateCatchEvent id="change"><conditionalEventDefinition>
          <condition xsi:type="tFormalExpression">published = 8</condition>
        </conditionalEventDefinition></intermediateCatchEvent>
      XML
      xml = xml.sub('<sequenceFlow id="endBatch"', <<~XML)
        <boundaryEvent id="abort" attachedToRef="batch"><timerEventDefinition>
          <timeDuration>PT1H</timeDuration>
        </timerEventDefinition></boundaryEvent>
        <sequenceFlow id="endAbort" sourceRef="abort" targetRef="done"/>
        <sequenceFlow id="endBatch"
      XML
      root = engine.start(xml, variables: {price: 5})
      root.child_by_step_id("batch").child_by_step_id("calculate").signal("partial" => "8", "summary" => "private")
      assert root.child_by_step_id("change").completed?
      root = engine.restore(xml, execution_state: root.serialize)
      root.child_by_step_id("abort").signal
      assert root.completed?
      assert_equal({"price" => 5, "published" => 8}, root.variables)
    end

    it "withholds an output until its alternative is known" do
      xml = model.sub("<outputSetRefs>reply</outputSetRefs>", "")
        .sub("</ioSpecification>", '<outputSet id="other"><dataOutputRefs>summary</dataOutputRefs></outputSet></ioSpecification>')
      root = engine.start(xml, variables: {price: "2"})
      root.child_by_step_id("change").signal
      batch = root.child_by_step_id("batch")
      batch.child_by_step_id("calculate").signal("partial" => 7, "summary" => "ok")
      assert_equal({"price" => "2"}, root.variables)
      batch.child_by_step_id("verify").signal
      assert root.completed?
      assert_equal({"price" => "2", "published" => 7, "final" => "ok"}, root.variables)
    end

    it "recomputes local transformations from the parent and uses all marked inputs to an output" do
      xml = model.sub('<dataObject id="price"/>', '<dataObject id="price" itemSubjectRef="number"/>')
        .sub("<targetRef>quote</targetRef>", "<targetRef>quote</targetRef><transformation>price * 2</transformation>")
        .sub("<sourceRef>partial</sourceRef><targetRef>published</targetRef>", <<~XML)
          <sourceRef>partial</sourceRef><sourceRef>summary</sourceRef><targetRef>published</targetRef>
          <transformation>partial + summary</transformation>
        XML
      xml = xml.sub("</outputSet>", "<whileExecutingOutputRefs>summary</whileExecutingOutputRefs></outputSet>")
      engine.validate(xml)
      root = engine.start(xml, variables: {price: "2"})
      assert_equal 4, root.child_by_step_id("batch").scope_variables["quote"]
      root.child_by_step_id("change").signal("price" => "6")
      root = engine.restore(xml, execution_state: root.serialize)
      batch = root.child_by_step_id("batch")
      assert_equal 12, batch.scope_variables["quote"]
      batch.child_by_step_id("calculate").signal("partial" => "8", "summary" => 3)
      assert_equal 11, root.variables["published"]
      batch.child_by_step_id("verify").signal("summary" => 4)
      assert_equal 12, root.variables["published"]
      assert root.completed?
    end

    it "keeps a multi-source transformation private until all sources allow early publication" do
      xml = model.sub("<sourceRef>partial</sourceRef><targetRef>published</targetRef>", <<~XML)
        <sourceRef>partial</sourceRef><sourceRef>summary</sourceRef><targetRef>published</targetRef>
        <transformation>partial * summary</transformation>
      XML
      root = engine.start(xml, variables: {price: "2"})
      batch = root.child_by_step_id("batch")
      batch.child_by_step_id("calculate").signal("partial" => "8", "summary" => 3)
      refute root.variables.key?("published")
      batch.child_by_step_id("verify").signal
      assert_equal 24, root.variables["published"]
    end

    it "rejects cross-set references, invalid live mappings and worker streams" do
      invalid = [
        model.sub("<dataInputRefs>quote</dataInputRefs>", ""),
        model.sub("<dataOutputRefs>partial</dataOutputRefs>", ""),
        model.sub("<whileExecutingOutputRefs>partial", "<whileExecutingOutputRefs>quote"),
        model.sub('<subProcess id="batch">', '<serviceTask id="batch">').sub("</subProcess>", "</serviceTask>")
      ]
      invalid.each do |xml|
        assert_raises(InvalidDefinitionError) { engine.validate(xml) }
        assert_raises(InvalidDefinitionError) { engine.compile(xml, mode: :runtime) }
      end
    end
  end
end
