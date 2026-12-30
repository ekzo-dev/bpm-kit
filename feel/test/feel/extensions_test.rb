# frozen_string_literal: true

require "test_helper"

module BPM::FEEL
  describe "function extensions" do
    module ExampleFunctions
      def self.register(registry)
        registry.function("double amount", ->(value) { value * 2 })
      end
    end

    it "keeps the standard set separate and allows independent sets" do
      config = BPM::FEEL.config
      standard = LiteralExpression.standard_builtin_functions
      names = Extensions::Camunda::FUNCTIONS.keys.map(&:to_s)
      _(standard.keys & names).must_be_empty
      _(LiteralExpression.builtin_functions).must_equal standard

      config.use(ExampleFunctions)
      _(BPM::FEEL.evaluate("double amount(21)")).must_equal 42
      _(BPM::FEEL.evaluate("uuid()")).must_be_nil
      config.use(Extensions::Camunda)
      config.use(Extensions::Camunda)
      _(config.extensions).must_equal [ExampleFunctions, Extensions::Camunda]
      _((LiteralExpression.builtin_functions.keys - standard.keys).sort).must_equal (names + ["double amount"]).sort
      _(BPM::FEEL.evaluate('trim("  ok  ")')).must_equal "ok"
      _(BPM::FEEL.evaluate('trim("  ok  ")', version: "1.5")).must_equal "ok"
      business = BPM::FEEL.compile('trim("  ok  ") + 2', language: :bfeel)
      _(business.evaluate).must_equal "ok2"
      _(BPM::FEEL.evaluate("number(5)", language: :bfeel)).must_equal 5
      _(BPM::FEEL.evaluate("number(5)", version: "1.5")).must_be_nil
      _(BPM::FEEL.evaluate("number(5)", version: "1.6")).must_equal 5
      _(BPM::FEEL.evaluate("double amount(21)")).must_equal 42
      config.extensions = [ExampleFunctions]
      _ { business.evaluate({}, strict: true) }.must_raise BPM::FEEL::EvaluationError
      _(BPM::FEEL.evaluate('trim("  ok  ")')).must_be_nil
      _(BPM::FEEL.evaluate("double amount(21)")).must_equal 42
    end

    it "registers each set once and leaves standard expressions unchanged" do
      registrations = 0
      example = Module.new
      example.define_singleton_method(:register) do |registry|
        registrations += 1
        registry.function("example", -> { 1 })
      end
      config = BPM::FEEL.config
      config.use(example)
      config.use(Extensions::Camunda)
      config.use(example)
      _ { config.use(Module.new) }.must_raise ArgumentError
      _(registrations).must_equal 1
      _(BPM::FEEL.evaluate("example()")).must_equal 1
      _(BPM::FEEL.evaluate("10[1]")).must_equal 10
      _(BPM::FEEL.evaluate("abs(number: -1)")).must_be_nil
      _ { BPM::FEEL.compile("aaa aaa") }.must_raise SyntaxError
      _(BPM::FEEL.evaluate("`aaa aaa`", variables: { "aaa aaa" => 5 })).must_equal 5
    end

    it "rejects collisions without exposing a partial registration" do
      config = BPM::FEEL.config
      config.use(ExampleFunctions)
      ["sum", "double   amount"].each do |name|
        conflicting = Module.new
        conflicting.define_singleton_method(:register) do |registry|
          registry.function("partial registration", -> { 1 })
          registry.function(name, -> { 0 })
        end
        _ { config.use(conflicting) }.must_raise ArgumentError
        _(config.extensions).must_equal [ExampleFunctions]
        _(BPM::FEEL.evaluate("partial registration()")).must_be_nil
        _(BPM::FEEL.evaluate("sum([1, 2])")).must_equal 3
        _(BPM::FEEL.evaluate("double amount(3)")).must_equal 6
      end
    end

    it "applies missing argument rules only for registered functions" do
      expression = BPM::FEEL.compile("is defined(missing)")
      config = BPM::FEEL.config
      _ { expression.evaluate({}, strict: true) }.must_raise EvaluationError
      config.use(Extensions::Camunda)
      _(expression.evaluate({}, strict: true)).must_equal false
      _(expression.evaluate({ missing: false }, strict: true)).must_equal true
      config.extensions = []
      config.functions = { "is defined" => ->(arg) { !arg.nil? } }
      error = _ { expression.evaluate({}, strict: true) }.must_raise EvaluationError
      _(error.reason).must_equal :unknown_variable
    end
  end
end
