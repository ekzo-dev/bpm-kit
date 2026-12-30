# frozen_string_literal: true

require "test_helper"

class BFeelTest < Minitest::Test
  FEEL = BPM::FEEL

  def evaluate(source, **variables)
    FEEL.evaluate(source, language: :bfeel, variables: variables, strict: true)
  end

  # Exercise the same syntax in the compiled path and the interpreter used
  # by function bodies and named arguments. Check that regular FEEL is intact.
  def check_defaults(examples)
    examples.each do |source, expected|
      expression = FEEL.compile(source, language: :bfeel)
      warnings = []
      assert_equal expected, expression.evaluate({}, strict: true, warnings: warnings), source
      assert_equal expected, expression.tree.eval, source
      assert_nil FEEL.evaluate(source, strict: false), source
      refute_empty warnings, source
      assert_equal source, warnings.first.expression, source unless source.include?(" in ")
    end
  end

  def test_two_valued_operators_and_functions
    check_defaults(
      '"a" = 1' => false, '"a" != 1' => true, '"a" < 1' => false, '"a" <= null' => false,
      '"a" > 1' => false, "null >= 1" => false, 'not("a")' => false, "not(null)" => false,
      'true and "x"' => false, 'false or "x"' => false, '"a" in [1..100]' => false,
      "null between 1 and 100" => false, 'matches("bad pattern", "[0-9")' => false,
      'before(date("2021-01-01"), null)' => false, 'all(true, "x", true)' => false,
      "any(null)" => false
    )
    assert_equal true, evaluate("null = null")
    assert_equal true, evaluate("not(age >= 18)", age: nil)
    assert_equal true, evaluate("true or missing")
    assert_equal false, evaluate("false and missing")
    assert_equal true, evaluate("null or true")
    assert_equal false, evaluate("null and true")
    assert_equal false, evaluate("null in [1..2]")
    assert_equal true, evaluate('not("x" in [1..2])')
  end

  def test_numeric_results_and_aggregates
    check_defaults(
      'decimal("a", 0)' => 0, 'round up("5.5", 0)' => 0, "string length(22)" => 0,
      'day of year("a")' => 0, 'number("bad")' => 0, "sum([1, null, 3])" => 4,
      'sum([1, "1", 3])' => 4, "sum([])" => 0, 'mean(["a"])' => 0,
      'mean([1, "a", 3])' => 2, 'median([1, "x", 5])' => 3,
      'product(2, null, "4", 3)' => 6, "stddev([1, null])" => 0
    )
    assert_equal 3, evaluate("count([1, null, 3])")
    assert_equal 4, evaluate("sum(list: [1, null, 3])")
    assert_equal 3, evaluate('mean(1, "3", 5)')
    assert_equal true, evaluate('number("invalid") <= 1000')
    assert_equal FEEL.evaluate("stddev([2,4,7,5])"), evaluate('stddev([2,4,null,"a",7,5])')
  end

  def test_defaults_for_strings_dates_durations_collections_and_ranges
    check_defaults(
      'lower case(12)' => "", "string(null)" => "", 'day of week("a")' => "",
      'substring("a", "z")' => "", 'time("a")' => FEEL.evaluate('@"00:00:00Z"'),
      "date(null)" => Date.new(1970, 1, 1), 'date and time("a")' => Time.utc(1970),
      'duration("a")' => FEEL.evaluate('@"P0M"'),
      "years and months duration(null, null)" => FEEL.evaluate('@"P0M"'),
      'split("abc", 22)' => [], "mode([null, null, null, 1, 1, 2])" => [1],
      'range("x")' => FEEL::Range.build(0, 0, false, false)
    )
    assert_equal false, evaluate('0 in range("x")')
    first = evaluate('split("abc", 22)')
    first << 1
    assert_empty evaluate('split("abc", 22)')
    assert_equal 0, evaluate('date(from: null).value')
    assert_equal "Europe/Berlin", evaluate('date and time(date: @"2024-12-24", time: @"23:59:00", timezone: "Europe/Berlin").timezone')
    assert_nil evaluate('get value({}, "missing")')
    assert_nil evaluate("{a: null}.a")
    assert_nil evaluate("null")
  end

  def test_arithmetic_conversions_follow_type_precedence
    check_defaults(
      '"Today is " + date("2020-01-01")' => "Today is 2020-01-01", '"Result " + 1' => "Result 1",
      '5 + " minutes"' => "5 minutes", '"This is " + null' => "This is ", "1 + null" => 1,
      "null - 6" => -6, 'date("2021-01-01") + 7' => 7, '"abc" - 2' => "",
      '22 * "a"' => 0, "null / 22" => 0, 'duration("P1Y") * null' => FEEL.evaluate('@"P0M"'),
      'duration("PT1S") * null' => FEEL.evaluate('@"PT0S"'), '22 / "2"' => 11,
      '"2" ** "3"' => 8, 'date("2024-02-29") + null' => Date.new(2024, 2, 29)
    )
    assert_equal 7, evaluate("2 + null + 5")
    assert_equal 0, evaluate('2 * "bad" * 7')
    assert_equal "52", evaluate('5 + "2"')
    assert_equal 0, evaluate("5 / 0")
    assert_equal 0, evaluate('0 ** "-1"')
    assert_equal 0.125, evaluate('1 / "8"')
    assert_equal Date.new(2024, 3, 1), evaluate('date("2024-02-29") + duration("P1D")')
    assert_equal Date.new(2024, 2, 29), evaluate('date("2024-02-29") + false')
    assert_equal 12, evaluate('duration("P1Y") + null').total_months
    assert_equal 60, evaluate('duration("PT1M") - null').total_seconds
    assert_equal 3600, evaluate('(time("01:00:00") + null).value')
  end

  def test_language_is_part_of_cache_identity_and_serialization
    source = "price - discount"
    business = FEEL.compile(source, language: :bfeel)
    regular = FEEL.compile(source)
    assert_same business, FEEL.compile(source, language: "bfeel")
    assert_same regular, FEEL.compile(source, language: :feel)
    refute_same regular.tree, business.tree
    assert_equal :feel, regular.language
    refute regular.as_json.key?(:language)
    assert_equal :bfeel, business.language
    assert_equal 10, business.evaluate(price: 10, discount: nil)
    assert_nil regular.evaluate(price: 10, discount: nil)
    copy = FEEL::LiteralExpression.from_json(JSON.parse(JSON.generate(business.as_json)))
    assert_same business.tree, copy.tree
    assert_equal 7, copy.evaluate(price: 7, discount: nil)
    assert_equal FEEL::AST.from_text(source), FEEL::AST.from_text(source, language: :bfeel)
    assert_equal %w[price discount], business.named_variables
    assert_raises(ArgumentError) { FEEL.compile("1", language: :unknown) }
    assert_raises(ArgumentError) { FEEL.compile_test("-", language: :bfeel, version: "1.5") }
    assert_raises(ArgumentError) { FEEL.compile("1", language: :bfeel, version: "1.4") }
    assert_raises(ArgumentError) { business.evaluate({}, language: :feel) }
    assert_raises(FEEL::SyntaxError) { FEEL.compile("unit price + 1", language: :bfeel) }
  end

  def test_unary_tests_and_nested_expressions_use_the_bound_language
    source = "not([1..10])"
    business = FEEL.compile_test(source, language: :bfeel)
    regular = FEEL.compile_test(source)
    refute_same regular.tree, business.tree
    refute regular.test("x")
    assert business.test("x")
    assert FEEL::UnaryTests.from_json(business.as_json).test("x")
    assert FEEL.test("x", "!= 1", language: :bfeel)
    assert FEEL.test("x", "? != 1", language: :bfeel)
    assert FEEL.test(1, "not(> null)", language: :bfeel)
    assert_equal 5, evaluate("(function(x) x + null)(5)")
    assert_equal 0, evaluate('(function(f) f("oops"))(number)')
    assert_equal 4, evaluate('sum(for x in [1,3] return x + null)')
    assert_equal [1, 3], evaluate('[1, "bad", 3][item > 0]')
  end

  def test_compiled_languages_are_isolated_across_threads
    source = "price - discount"
    results = [:bfeel, :feel, :bfeel, :feel].map do |language|
      Thread.new do
        expression = FEEL.compile(source, language: language)
        10.times.map { |n| expression.evaluate({ price: n, discount: nil }, strict: false) }
      end
    end
    numbers = (0...10).to_a
    nulls = Array.new(10)
    assert_equal [numbers, nulls, numbers, nulls], results.map(&:value)
  end

  def test_warnings_do_not_mask_unrelated_errors_or_override_custom_functions
    warnings = []
    assert_equal 1, FEEL.evaluate('1 + number("bad")', language: :bfeel, strict: true, warnings: warnings)
    assert_equal [:invalid_argument], warnings.map(&:reason)
    assert_equal 'number("bad")', warnings.first.expression
    assert_raises(FEEL::EvaluationError) { evaluate("unknown(5)") }
    assert_raises(FEEL::EvaluationError) { evaluate("unknown + 5") }
    assert_raises(FEEL::EvaluationError) { evaluate("number(unknown: 1)") }
    assert_equal 99, evaluate("sum([1, null])", sum: ->(_items) { 99 })
    assert_nil evaluate('number("abc")', number: ->(_value) { nil })
    assert_equal 3, evaluate("count([1, 2, 3])")
    assert_equal 1, evaluate("round half up(1.35, 0)")
  end
end
