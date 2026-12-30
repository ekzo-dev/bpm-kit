# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "digest"
require_relative "tck/suite"

class DmnTckTest < Minitest::Test
  TCK = BPM::DMN::TCK

  def fixture(result, expression: "null", engine: nil, input: "", profile: BPM::TCK::Profile::VALUES)
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "test.dmn"), <<~XML)
        <definitions xmlns="#{BPM::DMN::Compiler::MODEL}" name="Model" namespace="urn:test">
          <decision id="d1" name="Answer">
            <variable name="Answer"/>
            <literalExpression><text>#{expression}</text></literalExpression>
          </decision>
          <decision id="d2" name="Second">
            <literalExpression><text>7</text></literalExpression>
          </decision>
        </definitions>
      XML
      path = File.join(dir, "test.xml")
      File.write(path, <<~XML)
        <testCases xmlns="#{BPM::TCK::Values::TEST}" xmlns:i="#{BPM::TCK::Values::XSI}" xmlns:s="#{BPM::TCK::Values::XSD}">
          <modelName>test.dmn</modelName>
          <testCase id="001">#{input}#{result}</testCase>
        </testCases>
      XML
      TCK::Runner.new(engine, profile: profile).run_file(path).fetch(0)
    end
  end

  # Calculated from the upstream corpora, including imported models.
  def test_pinned_corpora_preserve_original_bytes
    {
      "1.3" => "cc75041b6444bf94c7f58c409e459bd172e519e7f214a02d29255cd5faa1ab11",
      "1.4" => "6729de222a99e4c35b26dcef2dbfedc9745ab1a8e58a9138b1b3efd735a83439",
      "1.5" => "f35c7a65a87064b2bd54d718a8ba905053bb7ac6a2ca667f2b30eb46116fce78"
    }.each do |version, expected|
      digest = Digest::SHA256.new
      TCK::Suite.new(version).fixtures.each do |relative, path|
        digest << relative << "\0" << File.binread(path) << "\0"
      end
      assert_equal expected, digest.hexdigest, "DMN #{version} TCK fixtures"
    end
  end

  def test_real_tables_in_all_suites
    TCK::Suite::VERSIONS.each do |version|
      results = TCK::Suite.new(version, filter: "0111-first").run
      assert_equal %w[001 002 003], results.map(&:id)
      assert results.all?(&:success?)
      assert_includes results.first.features, "decisionTable"
    end
    refute defined?(BPM::BPMN)
    refute defined?(BPM::FEEL::TCK)
  end

  def test_compiles_unmodified_xml_once_and_checks_each_result_by_decision_id
    calls = []
    spy = Object.new
    engine = BPM::DMN::Engine.new
    spy.define_singleton_method(:compile) { |xml| calls << xml; engine.compile(xml) }
    spy.define_singleton_method(:decide) do |id, **options|
      calls << id
      engine.decide(id, **options)
    end
    result = fixture(<<~XML, engine: spy)
      <resultNode name="Answer"><expected><value i:nil="true"/></expected></resultNode>
      <resultNode name="Second"><expected><value i:type="s:decimal">8</value></expected></resultNode>
    XML
    assert_includes calls.first, BPM::DMN::Compiler::MODEL
    assert_equal %w[d1 d2], calls.drop(1)
    assert_equal "FAIL", result.status
    assert_includes result.details, "Second"
  end

  def test_error_result_in_each_profile
    xml = '<resultNode name="Answer" errorResult="true"><expected><value i:nil="true"/></expected></resultNode>'
    diagnostic = BPM::TCK::Profile::DIAGNOSTIC
    assert fixture(xml).success?
    assert_equal "missing_error", fixture(xml, profile: diagnostic).reason
    assert_equal "missing_error", fixture(xml, expression: "1").reason
    assert_equal "missing_error", fixture(xml, expression: "false").reason
    assert_equal "decision_lookup", fixture(xml.sub("Answer", "Missing")).reason
    assert_equal "missing_error", fixture(xml.sub(/<expected>.*<\/expected>/, "")).reason
    assert_equal "missing_error", fixture(xml.sub('="true"><expected>', '="1"><expected>'), profile: diagnostic).reason
    assert_equal "COMPILE_ERROR", fixture(xml, expression: "1 +").status
    engine = Object.new
    engine.define_singleton_method(:compile) { |source| BPM::DMN::Engine.new.compile(source) }
    engine.define_singleton_method(:decide) { |*| raise BPM::DMN::EvaluationError, "domain" }
    assert fixture(xml, engine: engine).success?
    assert fixture(xml, engine: engine, profile: diagnostic).success?
    assert_equal "evaluation_error", fixture(xml.sub('errorResult="true"', 'errorResult="false"'), engine: engine).reason
    engine.define_singleton_method(:decide) { |*| raise NoMethodError, "unexpected bug" }
    assert_raises(NoMethodError) { fixture(xml, engine: engine) }
  end

  def test_value_and_diagnostic_modes_are_isolated
    xml = '<resultNode name="Answer"><expected><value i:nil="true"/></expected></resultNode>'
    original = BPM::FEEL.config.strict
    assert fixture(xml, expression: "10 + null").success?
    diagnostic = BPM::TCK::Profile::DIAGNOSTIC
    assert_equal "evaluation_error", fixture(xml, expression: "10 + null", profile: diagnostic).reason
    assert fixture(xml, expression: "null", profile: diagnostic).success?
    assert fixture(xml, expression: "10 + null").success?
    assert_equal original, BPM::FEEL.config.strict
  end

  def test_input_context_lists_precision_and_temporal_values
    data = <<~XML
      <component name="items"><list>
        <item><value i:type="s:decimal">1000000000000000000.25</value></item>
        <item><value i:type="s:boolean">false</value></item>
        <item><value i:type="s:date">2025-01-03</value></item>
        <item><value i:type="s:duration">P1D</value></item>
        <item><value i:type="s:string"> text </value></item>
        <item><value i:nil="true"/></item>
      </list></component>
    XML
    input = %(<inputNode name="payload">#{data}</inputNode>)
    xml = %(<resultNode name="Answer"><expected>#{data}</expected></resultNode>)
    assert fixture(xml, expression: "payload", input: input).success?
    assert_equal "value", fixture(xml.sub(".25", ".26"), expression: "payload", input: input).reason
    assert_raises(RuntimeError) { fixture(xml.sub("s:decimal", "i:decimal"), expression: "payload", input: input) }
  end

  def test_baseline_detects_changed_fixed_new_and_missing_cases
    suite = TCK::Suite.new("1.5", filter: "0004-simpletable")
    results = suite.run
    assert results.all?(&:success?)
    results = results.map { |r| r.with(status: "UNSUPPORTED", reason: "outputValues") }
    baseline = suite.baseline(results)
    assert_empty suite.changes(results, baseline)
    changed = results.first.with(status: "PASS", reason: "", details: "")
    other = results.last.with(reason: "import")
    differences = suite.changes([changed, other, changed.with(id: "new")], baseline)
    assert_equal 4, differences.size
    assert differences.any? { |diff| diff.end_with?("MISSING") }
    assert differences.any? { |diff| diff.include?("NEW") }
    assert differences.any? { |diff| diff.include?("-> PASS") }
    assert differences.any? { |diff| diff.include?("-> UNSUPPORTED import") }
  end
end
