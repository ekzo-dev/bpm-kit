# frozen_string_literal: true

require "test_helper"

class CompilerTest < Minitest::Spec
  MODEL = BPM::BPMN::XML::Document::MODEL
  MODES = %i[validate runtime both].freeze

  it "runs static Zeebe services without an expression provider and rejects unbound FEEL" do
    profile = BPM::BPMN::Engine.build do |config|
      config.use BPM::BPMN::Zeebe
      config.service("send", ->(_, _) { { "sent" => true } })
    end
    job = service('<z:taskDefinition type="send"/>')
    run = profile.start(job)
    run.run_automated_tasks
    assert run.completed?
    assert_equal true, run.variables["sent"]
    mapping = service('<z:ioMapping><z:input source="=x" target="a"/></z:ioMapping>')
    MODES.each do |mode|
      [job.sub('type="send"', 'type="=job"'), mapping].each do |xml|
        error = assert_raises(BPM::BPMN::UnsupportedInstruction) { profile.compile(xml, mode: mode) }
        assert_includes error.message, BPM::FEEL::URI
      end
    end
  end

  it "resolves Zeebe expressions by URI independently of the default language" do
    provider = Module.new do
      def self.compile(text, element:, attribute:) = BPM::BPMN::Literal.new("custom")
      def self.validate!(text, element:, attribute:) = nil
    end
    engine = BPM::BPMN::Engine.build do |config|
      config.use BPM::BPMN::Zeebe
      config.language "urn:default", provider, default: true
      config.language BPM::FEEL
      config.service("send", ->(_, _) { { "sent" => true } })
    end
    run = engine.start(service('<z:taskDefinition type="=job"/>'), variables: { job: "send" })
    run.run_automated_tasks
    assert_equal true, run.variables["sent"]
    assert_same provider, engine.language
  end

  def standard
    @standard ||= BPM::BPMN::Engine.new
  end

  def document(body, declarations: "", attributes: "")
    <<~XML
      <definitions xmlns="#{MODEL}" xmlns:b="#{MODEL}" xmlns:z="#{BPM::BPMN::Zeebe::URI}"
          xmlns:e="urn:example" xmlns:xsi="#{BPM::BPMN::XML::Document::XSI}" targetNamespace="urn:order" #{attributes}>
        #{declarations}
        <process id="p" isExecutable="true">
          <startEvent id="start"/>
          <sequenceFlow id="in" sourceRef="start" targetRef="work"/>
          #{body}
          <sequenceFlow id="out" sourceRef="work" targetRef="end"/>
          <endEvent id="end"/>
        </process>
      </definitions>
    XML
  end

  def service(extension, attrs: "", **options)
    document(<<~XML, **options)
      <serviceTask id="work" #{attrs}>
        <extensionElements>#{extension}</extensionElements>
      </serviceTask>
    XML
  end

  def assert_rejected(source, error = BPM::BPMN::UnsupportedExtension, profile: engine)
    MODES.map { |mode| assert_raises(error) { profile.compile(source, mode: mode) } }.first
  end

  it "accepts a BPMN default namespace and infers both ends of a sequence flow" do
    xml = document('<task id="work"/>')
    model = standard.compile(xml)
    process = model.process_by_id("p")
    assert_same process.element_by_id("out"), process.element_by_id("work").outgoing.first
    run = standard.start(model, variables: { "items" => [1, 2] })
    assert_equal ["work"], run.waiting_tasks.map { |task| task.step.id }
    restored = standard.restore(model, execution_state: run.serialize)
    restored.waiting_tasks.first.signal("value" => 3)
    assert restored.completed?
    assert_equal 3, restored.variables["value"]
    assert_empty run.variables.except("items")
    assert_raises(BPM::BPMN::ExecutionError) { standard.start(model, start_event_id: "work") }
  end

  it "allows unused namespace declarations but requires a handler even after require" do
    source = service('<z:taskDefinition type="send"/>')
    error = assert_rejected(source, profile: standard)
    assert_equal "work", error.element_id
    assert_equal BPM::BPMN::Zeebe::URI, error.namespace
    assert_equal "taskDefinition", error.instruction
    assert_operator error.line, :>, 0
    assert_equal "send", engine.compile(source).processes.first.service_tasks.first.task_type
    assert_rejected(source.sub("xmlns:z=", "xmlns:zeebe=").sub("z:task", "zeebe:task")
      .sub(BPM::BPMN::Zeebe::URI, "urn:forged"))
  end

  it "checks URI, exact case, placement and kind throughout a mapping" do
    assert_rejected(document('<e:task id="work"/>'))
    assert_rejected(document('<task id="work"/>').sub('xmlns="', 'xmlns="urn:foreign:'))
    assert_rejected(service('<z:TaskDefinition type="X"/>'))
    assert_rejected(service('<z:taskDefinition type="X"/>').gsub("serviceTask", "userTask"))
    assert_rejected(service("", attrs: 'z:taskDefinition="X"'))
    assert_rejected(service('<z:taskDefinition type="X" extra="Y"/>'))
    assert_rejected(service('<z:ioMapping><z:input source="=1" target="a"/>' \
      '<z:input xmlns:z="urn:foreign" source="=42" target="b"/></z:ioMapping>'))
    assert_rejected(service('<z:ioMapping><z:input source="=1" target="a"><e:payload/></z:input></z:ioMapping>'),
      BPM::BPMN::InvalidDefinitionError)
    assert_rejected(service('<z:taskDefinition/>'), BPM::BPMN::InvalidDefinitionError)
  end

  it "never collapses attributes that share a local name" do
    ['type="send" e:type="other"', 'e:type="other" type="send"'].each do |attrs|
      error = assert_rejected(service(%(<z:taskDefinition #{attrs}/>)))
      assert_equal "urn:example", error.namespace
      assert_equal "type", error.instruction
    end
    assert_rejected(document('<task id="work" e:id="forged"/>'))
    assert_rejected(document('<task id="work"/>', attributes: 'e:id="forged"'))
  end

  it "resolves required declarations against registered expanded names" do
    declaration = '<extension definition="z:taskDefinition" mustUnderstand="true"/>'
    source = service('<z:taskDefinition type="send"/>', declarations: declaration)
    assert_rejected(source, profile: standard)
    assert_rejected(source.sub('definition="z:', 'definition="e:'))
    assert_equal "send", engine.compile(source).processes.first.service_tasks.first.task_type
  end

  it "reads formal expressions as one text including CDATA and checks the language" do
    source = document('<exclusiveGateway id="work"/>').sub('targetRef="end"/>', <<~XML)
      targetRef="end"><conditionExpression xsi:type="b:tFormalExpression">=tr<![CDATA[ue]]></conditionExpression></sequenceFlow>
    XML
    assert engine.start(source).completed?
    assert standard.start(source.sub('=tr<![CDATA[ue]]>', 'true()')).completed?
    assert_rejected(source, BPM::BPMN::UnsupportedInstruction, profile: standard)
    assert engine.start(source.sub("=tr", "tr")).completed?
    assert_rejected(source.sub("b:tFormal", "e:tFormal"), BPM::BPMN::UnsupportedInstruction)
    assert_rejected(source.sub("xsi:type", 'language="urn:unsupported" xsi:type'), BPM::BPMN::UnsupportedInstruction)
    explicit = source.sub("=tr", "tr").sub("xsi:type", %(language="#{BPM::FEEL::URI}" xsi:type))
    assert engine.start(explicit).completed?
  end

  it "runs B-FEEL scripts and loop cardinalities without registering the FEEL provider" do
    profile = BPM::BPMN::Engine.build { |config| config.language BPM::FEEL::BFEEL }
    uri = BPM::FEEL::BFEEL::URI
    assert_same BPM::FEEL, profile.registry.codec
    assert_raises(BPM::BPMN::UnsupportedInstruction) { profile.language(BPM::FEEL::URI) }
    script = document(<<~XML)
      <scriptTask id="work" scriptFormat="#{uri}"><script>{total: 42 + null}</script></scriptTask>
    XML
    run = profile.start(script)
    run.run_automated_tasks
    assert_equal 42, run.variables.fetch("total")

    loop_xml = document(<<~XML)
      <userTask id="work">
        <multiInstanceLoopCharacteristics>
          <loopCardinality xsi:type="tFormalExpression" language="#{uri}">sum([1, null, 2])</loopCardinality>
        </multiInstanceLoopCharacteristics>
      </userTask>
    XML
    assert_equal 3, profile.start(loop_xml).child_by_step_id("work").waiting_tasks.size
  end

  it "keeps the B-FEEL timer provider at publication and on a fresh runtime load" do
    profile = BPM::BPMN::Engine.build { |config| config.language BPM::FEEL::BFEEL }
    xml = document(<<~XML, attributes: %(expressionLanguage="#{BPM::FEEL::BFEEL::URI}"))
      <intermediateCatchEvent id="work">
        <timerEventDefinition>
          <timeDuration xsi:type="tFormalExpression">"PT" + 15 + "M"</timeDuration>
        </timerEventDefinition>
      </intermediateCatchEvent>
    XML
    freeze_time do
      timer = profile.validate(xml).process_by_id("p").element_by_id("work").timer_event_definition
      assert_equal Time.current + 15.minutes, timer.time_due
      run = profile.start(profile.compile(xml, mode: :runtime))
      assert_equal timer.time_due, run.child_by_step_id("work").timer_expires_at
    end
  end

  it "resolves prefixed references within the target namespace and rejects other scopes" do
    xml = document('<receiveTask id="work" xmlns:t="urn:order" messageRef="t:order"/>',
      declarations: '<message id="order" name="Order"/>')
    assert_equal "Order", standard.compile(xml).processes.first.receive_tasks.first.message.name
    assert_rejected(xml.sub("t:order", "e:order"), BPM::BPMN::InvalidDefinitionError)
    assert_rejected(xml.sub("t:order", "t:missing"), BPM::BPMN::InvalidDefinitionError)
    assert_rejected(document('<subProcess id="work"><task id="child"/></subProcess>')
      .sub('targetRef="work"', 'targetRef="child"'), BPM::BPMN::InvalidDefinitionError)
  end

  it "checks schema, ids, links and optional declared edges in all modes" do
    xml = document('<task id="work"/>')
    assert_rejected(xml.sub('targetNamespace="urn:order"', ""), BPM::BPMN::InvalidDefinitionError)
    assert_rejected(xml.sub('id="work"', 'id="start"'), BPM::BPMN::InvalidDefinitionError)
    assert_rejected(xml.sub('targetRef="work"', 'targetRef="unknown"'), BPM::BPMN::InvalidDefinitionError)
    assert_rejected(document('<task id="work"><incoming>out</incoming></task>'), BPM::BPMN::InvalidDefinitionError)
    assert_rejected(document('<task id="work"><incoming>in</incoming><incoming>in</incoming></task>'),
      BPM::BPMN::InvalidDefinitionError)
  end

  it "rejects broken XML, documents recovered by other parsers and DTDs" do
    xml = document('<task id="work"/>')
    assert_rejected(xml.delete_suffix("</definitions>\n"), BPM::BPMN::InvalidDefinitionError)
    assert_rejected(Nokogiri::XML(xml + "<invalid>"), BPM::BPMN::InvalidDefinitionError)
    dtd = "<!DOCTYPE definitions>" + xml
    assert_rejected(dtd, BPM::BPMN::InvalidDefinitionError)
    assert_rejected(Nokogiri::XML(dtd), BPM::BPMN::InvalidDefinitionError)
  end

  it "validates the full fixture corpus, with one deliberately unsupported event" do
    Dir[File.join(__dir__, "fixtures/files/*.bpmn")].each do |path|
      xml = File.read(path)
      if File.basename(path) == "conditional_event_defintion_test.bpmn"
        assert_rejected(xml, BPM::BPMN::UnsupportedInstruction)
      else
        assert_instance_of BPM::BPMN::Definitions, engine.validate(xml), path
        assert engine.compile(xml, mode: :runtime).frozen?, path
      end
    end
  end
end
