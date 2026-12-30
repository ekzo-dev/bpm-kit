# frozen_string_literal: true

require "test_helper"

module BPM::BPMN
  describe BPM::FEEL::Expression do
    # A process: Start -> Script -> (gateway) -> End, with its expressions
    # replaceable to test the validation.
    def process_xml(condition: "=total &gt; 10", script: "=total * 2", result_variable: "doubled",
      input_source: "=total", loop_collection: "=items", assignee: "=owner",
      correlation_key: "=order_id", message_name: "order", sub_process_script: "=1")
      <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <bpmn:definitions xmlns:bpmn="http://www.omg.org/spec/BPMN/20100524/MODEL" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:zeebe="http://camunda.org/schema/zeebe/1.0" id="Definitions" targetNamespace="http://bpmn.io/schema/bpmn">
          <bpmn:message id="Message" name="#{message_name}">
            <bpmn:extensionElements><zeebe:subscription correlationKey="#{correlation_key}" /></bpmn:extensionElements>
          </bpmn:message>
          <bpmn:process id="Expressions" isExecutable="true">
            <bpmn:startEvent id="Start"><bpmn:outgoing>Flow_1</bpmn:outgoing></bpmn:startEvent>
            <bpmn:sequenceFlow id="Flow_1" sourceRef="Start" targetRef="Script" />
            <bpmn:scriptTask id="Script">
              <bpmn:extensionElements>
                <zeebe:script expression="#{script}" resultVariable="#{result_variable}" />
                <zeebe:ioMapping><zeebe:input source="#{input_source}" target="local_total" /></zeebe:ioMapping>
              </bpmn:extensionElements>
              <bpmn:incoming>Flow_1</bpmn:incoming>
              <bpmn:outgoing>Flow_2</bpmn:outgoing>
            </bpmn:scriptTask>
            <bpmn:sequenceFlow id="Flow_2" sourceRef="Script" targetRef="Gateway" />
            <bpmn:exclusiveGateway id="Gateway" default="Flow_Low"><bpmn:incoming>Flow_2</bpmn:incoming><bpmn:outgoing>Flow_High</bpmn:outgoing><bpmn:outgoing>Flow_Low</bpmn:outgoing></bpmn:exclusiveGateway>
            <bpmn:sequenceFlow id="Flow_High" sourceRef="Gateway" targetRef="Review">
              <bpmn:conditionExpression xsi:type="bpmn:tFormalExpression">#{condition}</bpmn:conditionExpression>
            </bpmn:sequenceFlow>
            <bpmn:sequenceFlow id="Flow_Low" sourceRef="Gateway" targetRef="End" />
            <bpmn:userTask id="Review">
              <bpmn:extensionElements><zeebe:assignmentDefinition assignee="#{assignee}" /></bpmn:extensionElements>
              <bpmn:incoming>Flow_High</bpmn:incoming>
              <bpmn:outgoing>Flow_3</bpmn:outgoing>
              <bpmn:multiInstanceLoopCharacteristics>
                <bpmn:extensionElements><zeebe:loopCharacteristics inputCollection="#{loop_collection}" inputElement="item" /></bpmn:extensionElements>
              </bpmn:multiInstanceLoopCharacteristics>
            </bpmn:userTask>
            <bpmn:sequenceFlow id="Flow_3" sourceRef="Review" targetRef="End" />
            <bpmn:subProcess id="Sub">
              <bpmn:scriptTask id="SubScript">
                <bpmn:extensionElements><zeebe:script expression="#{sub_process_script}" resultVariable="x" /></bpmn:extensionElements>
              </bpmn:scriptTask>
            </bpmn:subProcess>
            <bpmn:endEvent id="End"><bpmn:incoming>Flow_Low</bpmn:incoming><bpmn:incoming>Flow_3</bpmn:incoming></bpmn:endEvent>
          </bpmn:process>
        </bpmn:definitions>
      XML
    end

    def load_error(**options)
      assert_raises(BPM::FEEL::SourceError) { engine.context(process_xml(**options)) }
    end

    describe "when a definition is read" do
      it "should raise for an invalid expression, with the element and the attribute" do
        error = load_error(condition: "=total &gt;")
        _(error.message).must_equal 'Invalid expression in conditionExpression of element "Flow_High": "=total >"'
        _(error.element_id).must_equal "Flow_High"
        _(error.attribute).must_equal "conditionExpression"
        _(error.expression).must_equal "=total >"
        _(error).must_be_kind_of BPM::FEEL::SyntaxError
        _(error).must_be_kind_of BPM::FEEL::Error
      end

      it "should check every kind of expression" do
        _(load_error(script: "=total *").message).must_match(/zeebe:script expression of element "Script"/)
        _(load_error(input_source: "=(total").message).must_match(/zeebe:input source \(target "local_total"\) of element "Script"/)
        _(load_error(loop_collection: "=items[").message).must_match(/zeebe:loopCharacteristics inputCollection of element "Review"/)
        _(load_error(assignee: "=owner +").message).must_match(/zeebe:assignmentDefinition assignee of element "Review"/)
        _(load_error(correlation_key: "=order_id +").message).must_match(/zeebe:subscription correlationKey of element "Message"/)
        _(load_error(message_name: "=prefix +").message).must_match(/bpmn:message name of element "Message"/)
        _(load_error(sub_process_script: "=1 +").message).must_match(/zeebe:script expression of element "SubScript"/)
        _(load_error(condition: "=").message).must_match(/conditionExpression/)
      end

      it "validates dynamic message names without retaining FEEL expressions or trees at publication" do
        BPM::FEEL.clear_expression_cache
        engine.compile(process_xml(message_name: "=order.event"), mode: :validate)
        error = assert_raises(BPM::FEEL::SourceError) do
          engine.compile(process_xml(message_name: "=order +"), mode: :validate)
        end
        _(error.element_id).must_equal "Message"
        _(error.attribute).must_equal "bpmn:message name"
        _(error.expression).must_equal "=order +"
        _(BPM::FEEL.expression_cache.size).must_equal 0
        _(BPM::FEEL.tree_cache.size).must_equal 0
      end

      it "keeps the original message name when loading a previously published model at runtime" do
        definitions = engine.compile(process_xml(message_name: "=order +"), mode: :runtime)
        _(definitions.messages.first.name).must_equal "=order +"
      end

      it "should accept static values" do
        context = engine.context(process_xml(assignee: "john", correlation_key: "order-1"))
        review = context.element_by_id("Review")
        _(review.expression("zeebe:assignmentDefinition assignee", "john").expression?).must_equal false
        _(review.expression("zeebe:assignmentDefinition assignee", "john").evaluate).must_equal "john"
      end

      it "should evaluate the lines following FEEL line comments in a sequence flow condition" do
        condition = <<~FEEL
          =// orders over ten require review
          total > 10 // unless already approved
          and approved = false
        FEEL
        flow = engine.context(process_xml(condition: condition)).element_by_id("Flow_High")

        _(flow.condition_expression.evaluate(total: 11, approved: false)).must_equal true
        _(flow.condition_expression.evaluate(total: 10, approved: false)).must_equal false
        _(flow.condition_expression.evaluate(total: 11, approved: true)).must_equal false
      end

      it "should compile the expressions once" do
        flow = engine.context(process_xml).element_by_id("Flow_High")
        _(flow.condition_expression).must_be_same_as flow.condition_expression
        _(flow.condition_expression.expression?).must_equal true
        _(flow.condition_expression.evaluate(total: 11)).must_equal true
      end
    end

    describe "B-FEEL in formal expressions" do
      def profile
        @profile ||= Engine.build do |config|
          config.language BPM::FEEL, default: true
          config.language BPM::FEEL::BFEEL
          config.use Zeebe
        end
      end

      def route(xml)
        profile.validate(xml)
        model = profile.compile(xml, mode: :runtime)
        execution = profile.start(model, variables: { total: 15, discount: nil, items: [] })
        execution.child_by_step_id("Script").run
        execution.child_by_step_id("Gateway").tokens_out
      end

      it "selects the local language before the document language and the profile default" do
        source = process_xml(condition: "total - discount &gt; 10")
        business = source.sub("targetNamespace=", %(expressionLanguage="#{BPM::FEEL::BFEEL::URI}" targetNamespace=))
        assert_same BPM::FEEL, profile.registry.codec
        assert_equal ["Flow_Low"], route(source)
        assert_equal ["Flow_High"], route(business)
        assert_equal ["Flow_Low"], route(business.sub("xsi:type=", %(language="#{BPM::FEEL::URI}" xsi:type=)))
        assert_equal ["Flow_High"], route(source.sub("xsi:type=", %(language="#{BPM::FEEL::BFEEL::URI}" xsi:type=)))
        assert_equal ["Flow_Low"], route(source)
      end

      it "keeps Zeebe mappings and scripts in FEEL inside a B-FEEL document" do
        source = process_xml(condition: "=total + null = 15", input_source: "=total + null", script: "=total + null")
        xml = source.sub("targetNamespace=", %(expressionLanguage="#{BPM::FEEL::BFEEL::URI}" targetNamespace=))
        execution = profile.start(xml, variables: { total: 15, items: [] })
        script = execution.child_by_step_id("Script")
        assert_nil script.local_variables.fetch("local_total")
        script.run
        assert_nil execution.variables.fetch("doubled")
        assert_equal ["Flow_High"], execution.child_by_step_id("Gateway").tokens_out
      end

      it "validates B-FEEL without filling caches and rejects it without the provider" do
        source = process_xml(condition: "=total + null = 15")
        xml = source.sub("xsi:type=", %(language="#{BPM::FEEL::BFEEL::URI}" xsi:type=))
        BPM::FEEL.clear_expression_cache
        profile.validate(xml)
        invalid = xml.sub("total + null = 15", "total +")
        error = assert_raises(BPM::FEEL::SourceError) { profile.validate(invalid) }
        assert_equal "Flow_High", error.element_id
        assert_equal "conditionExpression", error.attribute
        assert_equal 0, BPM::FEEL.expression_cache.size
        assert_equal 0, BPM::FEEL.tree_cache.size
        assert_raises(BPM::FEEL::SourceError) { profile.compile(invalid, mode: :runtime) }
        %i[validate runtime both].each do |mode|
          assert_raises(UnsupportedInstruction) { engine.compile(xml, mode: mode) }
        end
      end
    end

    describe "when a process is executed" do
      it "replaces the original list with the empty filter result before the next gateway" do
        xml = process_xml(script: "=records[item.active]", result_variable: "records", condition: "=count(records) = 1")
        execution = engine.context(xml).start(variables: { records: [nil], items: [1] })

        execution.child_by_step_id("Script").run

        _(execution.variables.fetch("records")).must_equal []
        _(execution.child_by_step_id("Gateway").tokens_out).must_equal ["Flow_Low"]
        _(execution.completed?).must_equal true
      end

      it "stores false, an empty string and an empty context as named script results" do
        context = engine.context(process_xml(script: "=value", result_variable: "result"))
        [false, "", {}].each do |value|
          execution = context.start(variables: { value: value, result: "old", total: 5 })
          execution.child_by_step_id("Script").run
          _(execution.variables.fetch("result")).must_equal value
        end
      end

      it "should evaluate the compiled expressions" do
        execution = engine.context(process_xml).start(variables: { total: 20, items: [1, 2], owner: "ann" })
        execution.child_by_step_id("Script").run
        _(execution.variables["doubled"]).must_equal 40
        review = execution.child_by_step_id("Review")
        _(review.children.count(&:multi_instance_instance)).must_equal 2

        execution = engine.context(process_xml).start(variables: { total: 5, items: [] })
        execution.child_by_step_id("Script").run
        _(execution.child_by_step_id("Review")).must_be_nil
        _(execution.ended?).must_equal true
      end
    end

    describe "mappings" do
      def mapping_xml(source)
        process_xml(input_source: source.encode(xml: :attr)[1...-1])
      end

      def local_total(source, variables = { total: 1 })
        execution = engine.context(mapping_xml(source)).start(variables: variables.merge(items: []))
        execution.child_by_step_id("Script").local_variables["local_total"]
      end

      it "should support expressions ending with a comment" do
        _(local_total("=total + 1 // one more")).must_equal 2
      end

      it "should keep static values as they are" do
        _(local_total('a "quoted" #{value}\\n')).must_equal 'a "quoted" #{value}\\n'
      end
    end

    describe "Execution#evaluate_expression" do
      it "should still accept texts" do
        execution = engine.context(process_xml).start(variables: { total: 5, items: [] })
        _(execution.evaluate_expression("=total + 1")).must_equal 6
        _(execution.evaluate_expression("static")).must_equal "static"
        _(execution.evaluate_expression(BPM::FEEL::Expression.new("=total * 3"))).must_equal 15
      end
    end
  end
end
