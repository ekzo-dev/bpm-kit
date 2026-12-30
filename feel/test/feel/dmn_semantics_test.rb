# frozen_string_literal: true

require "test_helper"

class FeelDmnSemanticsTest < Minitest::Test
  FEEL = BPM::FEEL

  def test_scalar_selectors_preserve_the_difference_between_index_and_predicate
    filter = FEEL.compile("x[selector]")
    [false, 0, "text", Date.new(2026, 1, 2), { "name" => "x" }].each do |value|
      assert_equal value, filter.evaluate({ x: value, selector: 1 }, strict: true)
      assert_equal [value], filter.evaluate({ x: value, selector: true }, strict: true)
      assert_equal [], filter.evaluate({ x: value, selector: false }, strict: true)
      [0, -1, 2, 1.25].each { |index| assert_nil filter.evaluate(x: value, selector: index) }
    end
    assert_nil filter.evaluate(x: nil, selector: true)
    assert_equal 2, filter.evaluate(x: [1, 2], selector: -1)
    assert_equal [2], FEEL.evaluate("x[even(item)]", variables: { x: 2 })
    assert_equal [{ "n" => 5 }], FEEL.evaluate("{n: 5}[n > min and item.n < max]", variables: { min: 2, max: 7 })
    assert_equal [["min"]], FEEL::AST.variables(FEEL::AST.from_text("{n: 5}[n > min]"))
  end

  def test_standard_version_is_bound_at_compile_time
    source = "(< 10) = (limit..10)"
    current = FEEL.compile(source)
    early = FEEL.compile(source, version: "1.3")
    assert_equal "1.6", current.version
    assert_same current, FEEL.compile(source, version: "1.6")
    assert_same early, FEEL.compile(source, version: "1.3")
    refute_same current.tree, early.tree
    assert_equal true, early.evaluate({ limit: nil }, strict: true)
    assert_equal false, current.evaluate(limit: nil)
    assert_equal true, early.evaluate(limit: nil)
    assert_equal true, FEEL.evaluate(source, version: "1.3", variables: { limit: nil })
    assert_equal false, FEEL.evaluate(source, version: "1.5", variables: { limit: nil })
    assert_equal true, FEEL::LiteralExpression.from_json(early.as_json).evaluate(limit: nil)
    assert_raises(ArgumentError) { FEEL.compile("1", version: "9.0") }
    assert_raises(ArgumentError) { FEEL.compile_test("-", version: "9.0") }
    assert_raises(ArgumentError) { early.evaluate({ limit: nil }, version: "1.6") }
  end

  def test_mutable_input_cannot_change_cached_expression_keys
    version = +"1.3"
    source = +"(null..10)"
    expression = FEEL.compile(source, version: version)
    version.replace("1.5")
    source.replace("42")
    assert_equal "1.3", expression.version
    assert_same expression, FEEL.compile("(null..10)", version: "1.3")
    assert_equal 42, FEEL.compile(source, version: version).evaluate
  end

  def test_unary_tests_and_nested_expressions_keep_their_version
    source = "? = ((< 10) = (limit..10))"
    early = FEEL.compile_test(source, version: "1.3")
    assert_same early, FEEL.compile_test(source, version: "1.3")
    assert early.test(true, limit: nil)
    refute FEEL.test(true, source, variables: { limit: nil })
    assert FEEL.test(true, source, variables: { limit: nil }, version: "1.3")
    assert FEEL::UnaryTests.from_json(early.as_json).test(true, limit: nil)
    assert_raises(ArgumentError) { FEEL.compile_test("-").test(1, {}, version: "1.3") }
    text = "{f: function(x) [(x..10)], r: f(null)[1]}.r"
    assert_nil FEEL.evaluate(text)
    assert_equal FEEL.evaluate("(< 10)"), FEEL.evaluate(text, version: "1.3")
  end

  def test_context_operations_reject_ambiguous_entries_and_non_context_parents
    variables = { x: { a: { b: 0 } } }
    invalid = [
      'context([{key: "x", value: null}, {key: "x", value: 1}])',
      'context put(x, ["a", "b", "c"], 9)',
      'context put(context: x, keys: ["a", "b", "c"], value: 9)'
    ]
    invalid.each do |text|
      assert_nil FEEL.evaluate(text, variables: variables)
      error = assert_raises(FEEL::EvaluationError) { FEEL.evaluate(text, variables: variables, strict: true) }
      assert_equal :invalid_argument, error.reason
    end
    assert_equal({ "a" => { "b" => false } }, FEEL.evaluate('context put(x, ["a","b"], false)', variables: variables))
    assert_equal({ "a" => { "b" => nil } }, FEEL.evaluate('context put({}, ["a","b"], null)'))
    assert_equal({ x: { a: { b: 0 } } }, variables)
    assert_equal({ "x" => 2 }, FEEL.evaluate("context merge([{x:1}, {x:2}])"))
    assert_nil FEEL.evaluate('get value(key:"not there", m:{})', strict: true)
  end

  def test_abs_validates_the_signature_only_for_the_builtin
    assert_equal 12, FEEL.evaluate("abs(n: -12)")
    assert_equal 12, FEEL.evaluate("abs(-12)")
    assert_nil FEEL.evaluate("abs(number: -12)")
    assert_nil FEEL.evaluate("abs(-12, null)")
    assert_nil FEEL.evaluate("abs(max)")
    assert_equal 2, FEEL.evaluate("abs(n: max)", variables: { max: -2 })
    assert_equal(-12, FEEL.evaluate("abs(number: -12)", variables: { abs: ->(number) { number } }))
    assert_raises(FEEL::EvaluationError) { FEEL.evaluate("abs(number: -12)", strict: true) }
  end

  def test_temporal_order_and_equality_have_the_same_resolution
    ['time("10:00:00.S")', 'date and time("1960-06-07T10:00:00.S")',
      'date and time("2010-03-01T10:00:00.S+01:00")'].each do |text|
      a, b, c = %w[0001 0009 0010].map { |digits| text.sub("S", digits) }
      assert_equal true, FEEL.evaluate("#{a} = #{b}")
      assert_equal false, FEEL.evaluate("#{a} < #{b}")
      assert_equal true, FEEL.evaluate("#{b} < #{c}")
      assert_equal false, FEEL.evaluate("#{a} = #{c}")
      assert_equal false, FEEL.evaluate("is(#{a}, #{b})")
    end
    assert_equal true, FEEL.evaluate('coincides(time("10:00:00.0001"), time("10:00:00.0002"))')
    assert_equal FEEL::Duration.days_time(Rational(1, 10_000)),
      FEEL.evaluate('time("10:00:00.0002") - time("10:00:00.0001")')
    assert_equal true, FEEL.evaluate('time("10:00:00+01:00") = time("10:00:00@Europe/Paris")')
    assert_equal false, FEEL.evaluate('is(time("10:00:00+01:00"), time("10:00:00@Europe/Paris"))')
    assert_equal false, FEEL.evaluate('time("10:00:00") = time("10:00:00Z")')
    assert FEEL.test(FEEL.evaluate('time("10:00:00Z")'), 'time("11:00:00+01:00")')
  end

  def test_unary_ranges_keep_their_operator_across_ast_and_value_round_trips
    assert_equal false, FEEL.evaluate("(=10) = [10..10]")
    assert_equal false, FEEL.evaluate("[10..10] = (=10)")
    assert_equal false, FEEL.evaluate("(!=10) = (!=11)")
    assert_equal true, FEEL.evaluate("(=10) = (=10)")
    assert_equal true, FEEL.evaluate("includes((!=10), 12)")
    assert_equal false, FEEL.evaluate("during(10, (!=10))")
    assert_equal [10, 10, true, true], FEEL.evaluate("[(=10).start, (=10).end, (=10).start included, (=10).end included]")
    %w[= !=].each do |operator|
      text = "(#{operator} 10)"
      ast = FEEL::AST.from_text(text)
      assert_equal text, FEEL::AST.to_text(ast)
      assert_equal "unary comparison", FEEL::AST.from_text("#{operator} 10")[:type]
      assert_equal "unary range", ast[:type]
      value = FEEL.evaluate(text)
      restored = FEEL.deserialize(JSON.generate(FEEL.serialize(value)))
      assert_equal value, restored
      assert_equal operator == "=", restored.include?(10)
      assert_equal operator == "!=", restored.include?(11)
      assert_equal operator == "!=", FEEL.test(11, "predicate", variables: { predicate: restored })
    end
    assert_raises(FEEL::SerializationError) do
      FEEL.deserialize("$feel" => "unary comparison", "operator" => "?", "value" => 10)
    end
  end
end
