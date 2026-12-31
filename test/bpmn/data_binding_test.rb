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

    def paired_io
      model(<<~XML)
        <dataObject id="result"/>
        <task id="work">
          <ioSpecification>
            <dataInput id="left"/><dataInput id="right"/>
            <dataOutput id="a"/><dataOutput id="b"/>
            <inputSet id="one"><dataInputRefs>left</dataInputRefs><outputSetRefs>first</outputSetRefs></inputSet>
            <inputSet id="two"><dataInputRefs>right</dataInputRefs><outputSetRefs>second</outputSetRefs></inputSet>
            <outputSet id="first"><dataOutputRefs>a</dataOutputRefs><inputSetRefs>one</inputSetRefs></outputSet>
            <outputSet id="second"><dataOutputRefs>b</dataOutputRefs><inputSetRefs>two</inputSetRefs></outputSet>
          </ioSpecification>
          <dataOutputAssociation><sourceRef>a</sourceRef><targetRef>result</targetRef></dataOutputAssociation>
          <dataOutputAssociation><sourceRef>b</sourceRef><targetRef>result</targetRef></dataOutputAssociation>
        </task>
      XML
    end

    it "selects the first valid input and only its paired outputs across a checkpoint" do
      xml = paired_io
      [xml, xml.gsub(%r{<inputSetRefs>.*?</inputSetRefs>}, ""), xml.gsub(%r{<outputSetRefs>.*?</outputSetRefs>}, "")].each do |source|
        profile.validate(source)
        [{left: false, right: 2}, {right: nil}].each_with_index do |variables, index|
          root = profile.start(source, variables: variables)
          root.variables["left"] = true
          root = profile.restore(source, execution_state: root.serialize)
          root.children.first.signal("a" => 1, "b" => 2)
          assert root.completed?
          assert_equal index + 1, root.variables["result"]
        end
      end
    end

    it "skips transformations for an unavailable alternative even when an earlier source is present" do
      xml = paired_io.sub('<dataInput id="left"/>', '<dataInput id="left"/><dataInput id="extra"/>')
        .sub('<dataInputRefs>left</dataInputRefs>', '<dataInputRefs>extra</dataInputRefs><dataInputRefs>left</dataInputRefs>')
        .sub("</ioSpecification>", <<~XML)
          </ioSpecification>
          <dataInputAssociation><targetRef>extra</targetRef><transformation>1 div 0</transformation></dataInputAssociation>
        XML
      root = profile.start(xml, variables: {right: 2})
      assert_equal({"right" => 2}, root.children.first.local_variables)
      root.children.first.signal("b" => 7)
      assert_equal 7, root.variables["result"]
    end

    it "reserves an output for an inverse-only pairing even beside an unrestricted alternative" do
      xml = paired_io.gsub(%r{<outputSetRefs>.*?</outputSetRefs>}, "").sub("<inputSetRefs>one</inputSetRefs>", "")
      root = profile.start(xml, variables: {right: 1})
      root.children.first.signal("a" => 1, "b" => 2)
      assert_equal 2, root.variables["result"]
      assert root.completed?
    end

    it "repairs a missing paired output without reselecting the input set" do
      xml = paired_io
      root = profile.start(xml, variables: {right: 1})
      root.children.first.signal("a" => 42)
      assert_equal "output_set", root.children.first.wait_reason
      root = profile.restore(xml, execution_state: root.serialize)
      root.children.first.retry_transition("b" => 7)
      assert root.completed?
      assert_equal 7, root.variables["result"]
    end

    it "rejects dangling and contradictory input and output set references" do
      ["missing", "one", "second"].each do |id|
        assert_raises(InvalidDefinitionError) { profile.compile(paired_io.sub("first</outputSetRefs>", "#{id}</outputSetRefs>")) }
      end
      assert_raises(InvalidDefinitionError) { profile.validate(paired_io.sub("one</inputSetRefs>", "work</inputSetRefs>")) }
    end

    def linked_orders
      {
        "urn:orders" => <<~XML,
          <xs:schema xmlns:xs="#{ItemDefinition::XSD}" targetNamespace="urn:orders">
            <xs:include schemaLocation="orders.xsd"/>
          </xs:schema>
        XML
        "orders.xsd" => <<~XML,
          <xs:schema xmlns:xs="#{ItemDefinition::XSD}" xmlns:c="urn:common">
            <xs:import namespace="urn:common" schemaLocation="https://invalid.example/download"/>
            <xs:complexType name="OrderType">
              <xs:sequence><xs:element name="line" maxOccurs="unbounded">
                <xs:complexType>
                  <xs:sequence><xs:element name="price" type="c:Amount"/></xs:sequence>
                  <xs:attribute name="sku" type="xs:string"/>
                </xs:complexType>
              </xs:element></xs:sequence>
            </xs:complexType>
          </xs:schema>
        XML
        "urn:common" => <<~XML
          <xs:schema xmlns:xs="#{ItemDefinition::XSD}" targetNamespace="urn:common">
            <xs:simpleType name="Amount"><xs:restriction base="xs:positiveInteger">
              <xs:maxInclusive value="20"/>
            </xs:restriction></xs:simpleType>
          </xs:schema>
        XML
      }
    end

    def linked_profile(schemas = linked_orders)
      Engine.new do |config|
        config.language BPM::XPath, default: true
        schemas.each { |key, xml| config.import(key, xml) }
      end
    end

    def update_line
      typed_order(<<~XML)
        <dataObject id="order" itemSubjectRef="type"/>
        <task id="change">
          <ioSpecification><dataOutput id="cost"/><inputSet/><outputSet/></ioSpecification>
          <dataOutputAssociation><sourceRef>cost</sourceRef><targetRef>order</targetRef>
            <assignment><from xsi:type="tFormalExpression">$cost</from>
              <to>$order/line[@sku=$selected]/price/text()</to></assignment>
            <assignment><from xsi:type="tFormalExpression">'processed'</from>
              <to>getDataObject('order')/line[last()]/@sku</to></assignment>
          </dataOutputAssociation>
        </task>
      XML
    end

    it "resolves registered imports and chameleon includes, then writes one XML node selected by a predicate" do
      host = linked_profile
      xml = update_line
      host.validate(xml)
      input = '<record><line sku="first"><price>2</price></line><line sku="B"><price>4</price></line></record>'
      start = ->(key) { host.start(xml, variables: { order: input, selected: key }) }
      root = host.restore(xml, execution_state: start.call("B").serialize)
      root.children.first.signal("cost" => 9)
      result = XML::Document.parse(root.variables["order"])
      assert_equal %w[2 9], result.xpath("//price").map(&:content)
      assert_equal %w[first processed], result.xpath("//@sku").map(&:content)
      assert_raises(ExecutionError) { start.call("first").children.first.signal("cost" => 21) }
      assert_raises(ExecutionError) { start.call("' or true() or '").children.first.signal("cost" => 7) }
      ambiguous = host.start(xml.sub("[@sku=$selected]", ""), variables: {order: input})
      assert_raises(ExecutionError) { ambiguous.children.first.signal("cost" => 7) }
      assert_raises(InvalidDefinitionError) { host.validate(xml.sub("$order/", "$other/")) }
    end

    it "refuses unbound or mismatched schema dependencies before compiling any model" do
      sources = linked_orders
      variations = [
        sources.except("urn:common"), sources.except("orders.xsd"),
        sources.merge("urn:common" => sources["urn:common"].sub("urn:common", "urn:other")),
        sources.merge("orders.xsd" => sources["orders.xsd"].sub("<xs:schema", '<xs:schema xml:base="file:///"')),
        sources.merge("orders.xsd" => "<!DOCTYPE schema>" + sources["orders.xsd"]),
        sources.merge("orders.xsd" => sources["orders.xsd"].sub("<xs:import", '<xs:redefine schemaLocation="a"/><xs:import'))
      ]
      variations.each do |schemas|
        assert_raises(InvalidDefinitionError) { linked_profile(schemas).compile(update_line) }
      end
    end

    def order_types
      <<~XSD
        <xs:schema xmlns:xs="#{ItemDefinition::XSD}" targetNamespace="urn:orders"
                   xmlns:o="urn:orders" elementFormDefault="qualified">
          <xs:simpleType name="Code">
            <xs:restriction base="xs:string"><xs:pattern value="[A-Z]{2}"/></xs:restriction>
          </xs:simpleType>
          <xs:complexType name="OrderType">
            <xs:sequence><xs:element name="amount" type="xs:positiveInteger"/></xs:sequence>
            <xs:attribute name="code" type="o:Code" use="required"/>
            <xs:attribute name="revision" type="xs:positiveInteger" form="qualified" use="required"/>
          </xs:complexType>
          <xs:element name="Order" type="o:OrderType"/>
        </xs:schema>
      XSD
    end

    def order_profile
      schema = order_types
      Engine.new do |config|
        config.language BPM::XPath, default: true
        config.import "urn:orders", schema
      end
    end

    def typed_order(body, name = "OrderType")
      model(body, <<~XML)
        <import namespace="urn:orders" location="local" importType="#{ItemDefinition::XSD}"/>
        <itemDefinition id="type" structureRef="o:#{name}"/>
      XML
    end

    it "retains an anonymous complex type wrapper across restoration and validates attribute updates" do
      xml = typed_order(<<~XML)
        <dataObject id="order" itemSubjectRef="type"/>
        <task id="change">
          <ioSpecification><dataOutput id="code"/><inputSet/><outputSet/></ioSpecification>
          <dataOutputAssociation><sourceRef>code</sourceRef><targetRef>order</targetRef>
            <assignment><from xsi:type="tFormalExpression">$code</from><to>$order/@code</to></assignment>
            <assignment><from xsi:type="tFormalExpression">$order/@o:revision + 1</from>
              <to>getDataObject('order')/@o:revision</to></assignment>
          </dataOutputAssociation>
        </task>
      XML
      initial = '<record xmlns:o="urn:orders" code="DE" o:revision="2"><o:amount>4</o:amount></record>'
      host = order_profile
      host.validate(xml)
      root = host.start(xml, variables: {order: initial})
      root = host.restore(xml, execution_state: root.serialize)
      root.child_by_step_id("change").signal("code" => "GB")
      result = XML::Document.parse(root.variables["order"]).root
      assert_equal "record", result.name
      assert_nil result.namespace
      assert_equal "GB", result["code"]
      assert_equal "3", result.attribute_with_ns("revision", "urn:orders").value
      assert_equal "4", result.content.strip
      assert_raises(ExecutionError) { host.start(xml, variables: {order: initial}).children.first.signal("code" => "xxx") }
      assert_raises(InvalidDefinitionError) { host.validate(xml.sub("@code</to>", "@code/value</to>")) }
      assert_raises(InvalidDefinitionError) { host.validate(xml.sub("o:OrderType", "o:Absent")) }
    end

    it "binds XML collections as element nodes by name and accessor, preserving qualified names" do
      xml = typed_order(<<~XML, "Order")
        <dataObject id="orders" isCollection="true" itemSubjectRef="type"/>
        <task id="read"/><sequenceFlow id="check" sourceRef="read" targetRef="ok">
          <conditionExpression xsi:type="tFormalExpression">
            sum($orders/o:amount) = 7 and count(getDataObject('orders')/o:amount) = 2 and
            namespace-uri($orders[2]) = 'urn:orders' and $orders[2]/@code = 'GB'
          </conditionExpression>
        </sequenceFlow><task id="ok"/>
      XML
      orders = ['<Order xmlns="urn:orders" xmlns:o="urn:orders" code="DE" o:revision="1"><amount>4</amount></Order>',
        '<Order xmlns="urn:orders" xmlns:o="urn:orders" code="GB" o:revision="1"><amount>3</amount></Order>']
      host = order_profile
      root = host.start(xml, variables: {orders: orders})
      root.children.first.signal
      assert_equal "ok", root.waiting_tasks.first.step.id
      assert_equal orders, root.variables["orders"]
      assert_raises(ExecutionError) do
        host.start(xml, variables: {orders: [orders.last.gsub("Order", "Other")]}).children.first.signal
      end
    end

    it "checks a named simple restriction on direct XPath variables without converting strings to XML" do
      xml = typed_order(<<~XML, "Code")
        <dataObject id="code" itemSubjectRef="type"/>
        <task id="read"/><sequenceFlow id="check" sourceRef="read" targetRef="ok">
          <conditionExpression xsi:type="tFormalExpression">$code = 'DE' and getDataObject('code') = 'DE'</conditionExpression>
        </sequenceFlow><task id="ok"/>
      XML
      host = order_profile
      root = host.start(xml, variables: {code: "DE"})
      root.children.first.signal
      assert_equal "ok", root.waiting_tasks.first.step.id
      assert_raises(ExecutionError) { host.start(xml, variables: {code: "123"}).children.first.signal }
    end

    it "uses typed scalar variables without interpreting literal dollars or retaining changes" do
      xml = model(<<~XML, '<itemDefinition id="bool" structureRef="xs:boolean"/>')
        <dataObject id="flag" itemSubjectRef="bool"/>
        <task id="read"/><sequenceFlow id="check" sourceRef="read" targetRef="ok">
          <conditionExpression xsi:type="tFormalExpression">not($flag) and '$flag' != 'flag'</conditionExpression>
        </sequenceFlow><task id="ok"/>
      XML
      root = profile.start(xml, variables: {flag: "false"})
      root.children.first.signal
      assert_equal "ok", root.waiting_tasks.first.step.id
      assert_equal "false", root.variables["flag"]
      assert_raises(ExecutionError) { profile.start(xml, variables: {flag: "no"}).children.first.signal }
    end

    it "checks duration, binary, identifier and calendar lexical forms using XSD" do
      { "duration" => ["P1DT2H", "P1H"], "date" => ["2024-02-29", "2024-02-29+19:00"],
        "hexBinary" => ["AB10", "0Q"], "base64Binary" => ["YQ==", "!invalid"],
        "gMonthDay" => ["--02-29", "--02-31"], "NCName" => ["key_1", "key:1"],
        "ID" => ["key_1", "key:1"], "IDREF" => ["code", "one two"],
        "IDREFS" => ["a b", "a 3"], "language" => ["en-GB", "en_GB"] }.each do |type, (good, bad)|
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
