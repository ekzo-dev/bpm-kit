# frozen_string_literal: true

require "test_helper"
require_relative "tck/runner"

class FeelTckTest < Minitest::Test
  TCK = BPM::FEEL::TCK
  Profile = BPM::TCK::Profile

  def test_profile_changes_evaluation_and_scoring_without_loading_dmn
    root = File.expand_path("tck/cases", __dir__)
    original = BPM::FEEL.config.strict
    { "0064-feel-conjunction" => "003_b", "0071-feel-between" => "null_001" }.each do |filter, id|
      values = TCK.run(root, filter: filter)
      diagnostics = TCK.run(root, filter: filter, profile: Profile::DIAGNOSTIC)
      assert_equal "SUCCESS", values.find { |r| r.id == id }.status
      assert_equal "FAILURE", diagnostics.find { |r| r.id == id }.status
    end
    assert_equal original, BPM::FEEL.config.strict
    refute defined?(BPM::DMN)
    refute defined?(ActiveSupport)
  end

  def test_negative_case_only_accepts_a_domain_error_or_the_declared_null
    node = Nokogiri::XML(<<~XML).root
      <resultNode xmlns="#{BPM::TCK::Values::TEST}" xmlns:i="#{BPM::TCK::Values::XSI}" errorResult="1">
        <expected><value i:nil="true"/></expected>
      </resultNode>
    XML
    assert_nil Profile::VALUES.compare(node) { nil }
    assert_equal "missing_error", Profile::DIAGNOSTIC.compare(node) { nil }.first
    [Profile::VALUES, Profile::DIAGNOSTIC].each do |profile|
      assert_nil profile.compare(node) { raise BPM::FEEL::EvaluationError, "domain" }
      assert_equal "missing_error", profile.compare(node) { 0 }.first
      assert_raises(NoMethodError) { profile.compare(node) { raise NoMethodError } }
      assert_raises(BPM::FEEL::SyntaxError) { profile.compare(node) { raise BPM::FEEL::SyntaxError } }
    end
  end

  def test_missing_expected_value_cannot_be_treated_as_an_explicit_null
    node = Nokogiri::XML('<resultNode name="Answer" errorResult="true"/>').root
    [Profile::VALUES, Profile::DIAGNOSTIC].each do |profile|
      assert_equal "missing_error", profile.compare(node) { nil }.first
      assert_nil profile.compare(node) { raise BPM::FEEL::EvaluationError, "domain" }
    end
    node["errorResult"] = "0"
    assert_raises(RuntimeError) { Profile::VALUES.compare(node) { nil } }
    node["errorResult"] = "maybe"
    assert_raises(RuntimeError) { Profile::VALUES.compare(node) { nil } }
  end

  def test_only_known_profiles_are_allowed
    assert_same Profile::VALUES, Profile.fetch("values")
    assert_same Profile::DIAGNOSTIC, Profile.fetch("diagnostic")
    assert_raises(ArgumentError) { Profile.fetch("typo") }
  end
end
