# frozen_string_literal: true

require "test_helper"

module BPM::FEEL
  describe "errors" do
    it "should have FEEL::Error as base class" do
      [SyntaxError, EvaluationError, SerializationError].each do |error|
        _(error.ancestors).must_include Error
      end
      _(Error.superclass).must_equal StandardError
    end

    it "should raise errors that can be rescued as FEEL::Error" do
      _ { BPM::FEEL.evaluate("1 +") }.must_raise Error
      _ { BPM::FEEL.test(1, "[1..") }.must_raise Error
      _ { BPM::FEEL.serialize(Object.new) }.must_raise Error
      _ { BPM::FEEL.deserialize({ "$feel" => "date", "value" => "x" }) }.must_raise Error

      BPM::FEEL.config.strict = true
      _ { BPM::FEEL.evaluate("missing") }.must_raise Error
    end

    it "should keep the specific error classes" do
      _ { BPM::FEEL.evaluate("1 +") }.must_raise SyntaxError
      _ { BPM::FEEL.serialize(->(x) { x }) }.must_raise SerializationError
    end
  end
end
