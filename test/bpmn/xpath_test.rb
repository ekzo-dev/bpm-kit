# frozen_string_literal: true

require "test_helper"
require "bpm/xpath"

describe BPM::XPath do
  it "isolates data from expressions and preserves literal dollar signs" do
    data = { total: 3, enabled: false, lines: [{n: 2}, {n: 4}], text: "'<&" }
    assert_equal 9, BPM::XPath.evaluate("$total + sum($lines/n)", variables: data)
    assert BPM::XPath.evaluate("not($enabled) and count($lines) = 2", variables: data)
    assert_equal "$total'<&", BPM::XPath.evaluate("concat('$total', $text)", variables: data)
    assert_raises(ArgumentError) { BPM::XPath.evaluate("count(") }
  end

  it "routes using an explicitly selected language without changing FEEL" do
    engine = BPM::BPMN::Engine.new do |profile|
      profile.language BPM::FEEL, default: true
      profile.language BPM::XPath
    end
    xml = <<~XML
      <definitions xmlns="http://www.omg.org/spec/BPMN/20100524/MODEL" targetNamespace="urn:test">
        <process id="p" isExecutable="true"><task id="choose"/><task id="a"/><task id="b"/>
          <sequenceFlow id="x" sourceRef="choose" targetRef="a">
            <conditionExpression language="#{BPM::XPath::URI}" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:type="tFormalExpression">sum($lines/n) &gt; 3</conditionExpression>
          </sequenceFlow>
          <sequenceFlow id="f" sourceRef="choose" targetRef="b"><conditionExpression>enabled</conditionExpression></sequenceFlow>
        </process>
      </definitions>
    XML
    root = engine.start(xml, variables: {lines: [{n: 4}], enabled: true})
    root.waiting_tasks.first.signal
    assert_equal %w[a b], root.waiting_tasks.map { |task| task.step.id }
    assert_raises(BPM::BPMN::InvalidDefinitionError) { engine.validate(xml.sub("sum($lines/n)", "(")) }
  end
end
