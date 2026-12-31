# frozen_string_literal: true

require "test_helper"
require "bpm/xpath"

module BPM::BPMN
  describe "BPMN data and XPath binding" do
    def profile
      @profile ||= Engine.new do |config|
        config.language BPM::FEEL, default: true
        config.language BPM::XPath
      end
    end

    def model(body, declarations = "")
      <<~XML
        <definitions xmlns="#{XML::Document::MODEL}" xmlns:b="#{XML::Document::MODEL}"
            xmlns:xsi="#{XML::Document::XSI}" xmlns:xs="#{ItemDefinition::XSD}" xmlns:o="urn:orders"
            expressionLanguage="#{BPM::XPath::URI}" targetNamespace="urn:binding">
          #{declarations}
          <process id="p" name="Orders" isExecutable="true">#{body}</process>
        </definitions>
      XML
    end

    def routed(expression)
      model(<<~XML)
        <property id="property" name="tenant"/>
        <dataObject id="order" name="purchase"/>
        <task id="work" name="Verify">
          <ioSpecification><dataInput id="price"/><dataOutput id="paid"/><inputSet/><outputSet/></ioSpecification>
          <property id="local" name="zone"/>
        </task>
        <sequenceFlow id="go" sourceRef="work" targetRef="next">
          <conditionExpression xsi:type="tFormalExpression">#{expression}</conditionExpression>
        </sequenceFlow><task id="next"/>
      XML
    end

    it "resolves declared accessors against a restored run without leaking values to another run" do
      xml = routed(<<~XPATH)
        b:getDataObject("Orders", "purchase")/amount = 12 and
        getDataInput('price') = getDataOutput('paid') and
        getProcessProperty('tenant') = 'east' and getActivityProperty("Verify", "zone") = 'EU' and
        getProcessInstanceAttribute('p', 'state') = 'Active' and getActivityInstanceAttribute('work', 'state') = 'Completed' and
        count(getProcessProperty('notDeclared')) = 0 and
        count(getDataObject('unknown', 'purchase')) = 0 and
        string("getDataInput('price')") = "getDataInput('price')"
      XPATH
      profile.validate(xml)
      compiled = profile.compile(xml)
      [12, 13].each do |amount|
        context = profile.context(processes: compiled.processes)
        root = context.start(variables: {purchase: {amount: amount}, tenant: "east", price: 9, zone: "EU", notDeclared: 1})
        root = profile.restore(xml, execution_state: root.serialize)
        root.child_by_step_id("work").signal("paid" => 9)
        assert_equal amount == 12, !!root.child_by_step_id("next")
      end
    end

    it "reads the live multi-instance counters when deciding whether to cancel outstanding work" do
      xml = model(<<~XML)
        <task id="work"><multiInstanceLoopCharacteristics>
          <loopCardinality>3</loopCardinality>
          <completionCondition xsi:type="tFormalExpression">
            getActivityInstanceAttribute('work', 'numberOfInstances') = 3 and
            getActivityInstanceAttribute('work', 'numberOfCompletedInstances') = 2 and
            getActivityInstanceAttribute('work', 'numberOfActiveInstances') = 1
          </completionCondition>
        </multiInstanceLoopCharacteristics></task>
      XML
      root = profile.start(xml)
      root.children.first.children.last.signal
      refute root.completed?
      root = profile.restore(xml, execution_state: root.serialize)
      root.children.first.children.first.signal
      assert root.completed?
      assert root.children.first.children[1].terminated?
    end

    it "limits parent data to a named enclosing scope" do
      xml = model(<<~XML)
        <dataObject id="order"/>
        <subProcess id="sub"><task id="a"/><task id="b"/>
          <sequenceFlow id="go" sourceRef="a" targetRef="b">
            <conditionExpression xsi:type="tFormalExpression">
              count(getDataObject('order')) = 0 and getDataObject('p','order') = 2
            </conditionExpression>
          </sequenceFlow>
        </subProcess>
      XML
      root = profile.start(xml, variables: {order: 2})
      root.children.first.waiting_tasks.first.signal
      assert_equal "b", root.children.first.waiting_tasks.first.step.id
    end

    it "uses event properties, without evaluating names supplied by data" do
      xml = model(<<~XML, '<signal id="s" name="go"/>')
        <startEvent id="begin"/><sequenceFlow id="a" sourceRef="begin" targetRef="catch"/>
        <intermediateCatchEvent id="catch"><property id="code"/><signalEventDefinition signalRef="s"/></intermediateCatchEvent>
        <sequenceFlow id="b" sourceRef="catch" targetRef="done">
          <conditionExpression xsi:type="tFormalExpression">getEventProperty('catch','code') = 'ok'</conditionExpression>
        </sequenceFlow><endEvent id="done"/>
      XML
      root = profile.start(xml)
      root.child_by_step_id("catch").signal("code" => "ok")
      assert root.completed?
      ["getDataInput($name)", "getDataInput('a','b')", "other:getDataObject('x')"].each do |source|
        assert_raises(InvalidDefinitionError) { profile.validate(routed(source)) }
      end
      assert_raises(ArgumentError) { BPM::XPath.evaluate("getDataInput('price')") }
    end

    it "converts both declared sources before a transformation, then applies ordered assignments" do
      xml = model(<<~XML, '<itemDefinition id="int" structureRef="xs:short"/>')
        <dataObject id="q" itemSubjectRef="int"/><dataObject id="p1" itemSubjectRef="int"/>
        <task id="work">
          <ioSpecification><dataInput id="cost"/><inputSet/><outputSet/></ioSpecification>
          <dataInputAssociation>
            <sourceRef>q</sourceRef><sourceRef>p1</sourceRef><targetRef>cost</targetRef>
            <transformation>$q * $p1</transformation>
            <assignment><from xsi:type="tFormalExpression">$cost + $q + $p1</from><to>getDataInput('cost')</to></assignment>
          </dataInputAssociation>
        </task>
      XML
      root = profile.start(xml, variables: {q: "4", p1: "2"})
      assert_equal 14, root.children.first.local_variables["cost"]
      assert_raises(ExecutionError) { profile.start(xml, variables: {q: "32768", p1: "2"}) }
    end

    it "changes one indexed field without copying an unrelated source or overwriting siblings" do
      xml = model(<<~XML)
        <dataObject id="order"/>
        <task id="work">
          <ioSpecification><dataOutput id="amount"/><inputSet/><outputSet/></ioSpecification>
          <dataOutputAssociation><sourceRef>amount</sourceRef><targetRef>order</targetRef>
            <assignment><from xsi:type="tFormalExpression">$amount + 1</from><to>$order/items[2]/total</to></assignment>
            <assignment><from xsi:type="tFormalExpression">getDataObject('order')/items[2]/total + 1</from><to>b:getDataObject('order')/check</to></assignment>
          </dataOutputAssociation>
        </task>
      XML
      input = { "items" => [ { "total" => 1 }, { "id" => 7 } ], "keep" => true }
      root = profile.start(xml, variables: {order: input})
      root.children.first.signal("amount" => 8)
      assert_equal 10, root.variables.dig("order", "check")
      assert_equal input["items"].first, root.variables.dig("order", "items", 0)
      assert_equal({"id" => 7, "total" => 9}, root.variables.dig("order", "items", 1))
      assert_equal({"id" => 7}, input["items"].last)
      assert_raises(InvalidDefinitionError) { profile.compile(xml.sub("[2]", "[0]")) }
      assert_raises(InvalidDefinitionError) { profile.validate(xml.sub("b:getDataObject('order')", "b:getDataObject('other')")) }
      assert_raises(InvalidDefinitionError) { profile.compile(xml.sub("b:getDataObject", "o:getDataObject")) }
      assert_raises(ExecutionError) do
        profile.start(xml.sub("[2]", "[9]"), variables: {order: input}).children.first.signal("amount" => 1)
      end
    end

    it "updates one namespace-qualified XML element and revalidates the full target" do
      xsd = <<~XML
        <xs:schema xmlns:xs="#{ItemDefinition::XSD}" targetNamespace="urn:orders" elementFormDefault="qualified">
          <xs:element name="Order"><xs:complexType><xs:sequence>
            <xs:element name="total" type="xs:positiveInteger"/>
          </xs:sequence></xs:complexType></xs:element>
        </xs:schema>
      XML
      xml = model(<<~XML, '<import namespace="urn:orders" location="local" importType="http://www.w3.org/2001/XMLSchema"/><itemDefinition id="kind" structureRef="o:Order"/>')
        <dataObject id="order" itemSubjectRef="kind"/>
        <task id="work">
          <ioSpecification><dataOutput id="amount"/><inputSet/><outputSet/></ioSpecification>
          <dataOutputAssociation><targetRef>order</targetRef>
            <assignment><from xsi:type="tFormalExpression">getDataObject('order')/o:total + $amount</from>
              <to>/o:Order/o:total</to></assignment>
          </dataOutputAssociation>
        </task>
      XML
      host = Engine.new { |config| config.import("urn:orders", xsd); config.language BPM::XPath }
      input = { order: '<Order xmlns="urn:orders"><total>3</total></Order>' }
      root = host.start(xml, variables: input)
      root.children.first.signal("amount" => 4)
      assert_equal "7", XML::Document.parse(root.variables["order"]).root.content.strip
      via_ref = xml.sub('<task id="work">', '<dataObjectReference id="ref" dataObjectRef="order"/><task id="work">')
        .sub("<targetRef>order", "<targetRef>ref")
        .sub("/o:Order/o:total", "getDataObject('order')/o:total")
      referenced = host.start(via_ref, variables: input)
      referenced.children.first.signal("amount" => 5)
      assert_equal "8", XML::Document.parse(referenced.variables["order"]).root.content.strip
      assert_raises(ExecutionError) { host.start(xml, variables: input).children.first.signal("amount" => -5) }
    end

    it "checks duration, binary, identifier and calendar lexical forms using XSD" do
      { "duration" => ["P1DT2H", "P1H"], "date" => ["2024-02-29", "2024-02-29+19:00"],
        "hexBinary" => ["AB10", "0Q"], "base64Binary" => ["YQ==", "!invalid"],
        "gMonthDay" => ["--02-29", "--02-31"], "NCName" => ["key_1", "key:1"],
        "language" => ["en-GB", "en_GB"] }.each do |type, (good, bad)|
        xml = model(<<~XML, %(<itemDefinition id="type" structureRef="xs:#{type}"/>))
          <dataObject id="source" itemSubjectRef="type"/>
          <task id="work"><ioSpecification><dataInput id="item"/><inputSet/><outputSet/></ioSpecification>
            <dataInputAssociation><sourceRef>source</sourceRef><targetRef>item</targetRef></dataInputAssociation>
          </task>
        XML
        root = profile.start(xml, variables: {source: good})
        assert_equal good, root.children.first.local_variables["item"]
        assert_raises(ExecutionError, type) { profile.start(xml, variables: {source: bad}) }
      end
    end
  end
end
