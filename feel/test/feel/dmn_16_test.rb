# frozen_string_literal: true

require "test_helper"

class FeelDmn16Test < Minitest::Test
  FEEL = BPM::FEEL
  EARLIER = %w[1.3 1.4 1.5].freeze

  def evaluate(source, **variables)
    FEEL.compile(source, version: "1.6").evaluate(variables, strict: true)
  end

  def test_numeric_overloads_preserve_explicit_arguments
    assert_equal 5, evaluate("number(5)")
    assert_equal BigDecimal("2.45"), evaluate("number(from: 2.45)")
    assert_equal 1234, evaluate('number("1,234", ",", ".")')
    assert_nil FEEL.evaluate("number(5, null, null)")
    assert_equal [6, 5, 6, 5], evaluate("[round up(5.1), round down(5.9), round half up(5.5), round half down(n: 5.5)]")
    assert_equal BigDecimal("5.6"), evaluate("round half up(5.55, 1)")
    assert_nil FEEL.evaluate("round half up(5.5, null)")
    assert_equal 15, evaluate("number(5)", number: ->(n) { n + 10 })
    assert FEEL.compile_test("? = number(5)").test(5)
  end

  def test_date_and_time_overloads_bind_by_signature
    assert_equal true, evaluate('date and time(date("2024-12-24"), time("23:59:00"), "Z") = date and time(from: "2024-12-24T23:59:00Z")')
    assert_equal true, evaluate('date and time(time: time("01:00:00"), date: date("2024-05-10")) = @"2024-05-10T01:00:00"')
    assert_equal "America/Costa_Rica", evaluate('date and time(timezone: "America/Costa_Rica", date: @"2024-12-24", time: @"23:59:00").timezone')
    assert_equal true, evaluate('date and time(@"2024-01-01T04:00:00Z", @"02:00:00", "+02:00") = @"2024-01-01T00:00:00Z"')
    assert_equal [3600, 7200], evaluate('for d in [@"2024-01-12", @"2024-07-12"] return date and time(d, @"12:00:00", "Europe/Berlin").time offset.value')
    ['"Unknown/City"', '"+14:01"', '"-15:00"', '"+00:60"', "null", "0"].each do |zone|
      assert_nil FEEL.evaluate(%(date and time(@"2024-12-24", @"23:59:00", #{zone}))), zone
    end
    assert_nil FEEL.evaluate('date and time(@"2024-12-24", @"23:59:00Z", "Z")')
  end

  def test_overloaded_functions_as_values
    function = FEEL::RootScope.function("time", "1.6")
    assert_equal true, evaluate("f instance of function<string> -> time", f: function)
    assert_equal false, evaluate("f instance of function<number, number> -> time", f: function)
    assert_equal true, evaluate("f instance of function<number, number, number> -> time", f: function)
    assert_equal 3723, evaluate("f(1, 2, 3).value", f: function)
  end

  def test_range_strings_can_omit_an_open_endpoint
    %w[1.5 1.6].each do |version|
      assert_equal FEEL::Range.build(2, nil), FEEL.evaluate('range("[2..)")', version: version)
      assert_equal FEEL::Range.build(nil, 2, false, false), FEEL.evaluate('range("(..2)")', version: version)
      assert_equal true, FEEL.evaluate('3 in range("] 2 .. [")', version: version)
      assert_equal true, FEEL.evaluate('2 in range("(..2]")', version: version)
      ["[..2]", "[2..]", "(..)", "(..x)", "(..null)", "(1 + 1..)", "(3..2]"].each do |text|
        assert_nil FEEL.evaluate("range(s)", version: version, variables: { s: text, x: 2 })
      end
    end
  end

  def test_time_components_use_integer_conversion
    assert_equal true, evaluate('time(hour: 1.7, minute: 2.8, second: 3.9) = @"01:02:03"')
    assert_equal true, evaluate('time(1.7, 2.8, 3.9, @"PT1H") = @"01:02:03+01:00"')
    assert_equal true, FEEL.evaluate('time(1, 2, 3.9) = @"01:02:03.9"', version: "1.5")
    assert_equal true, evaluate('time(12, 59, 1.3, @"-PT1H") = @"12:59:01-01:00"')
    assert_equal 1.3, evaluate('time("12:59:01.3-01:00").second')
    assert_equal 3.9, evaluate('time("01:02:03.9Z").second')
    assert_equal 3.9, evaluate('@"2024-12-24T01:02:03.9".second')
    assert_equal 3.9, evaluate('@"2024-12-24T01:02:03.9Z".second')
    assert_equal(-0.25, evaluate('@"-PT1M0.25S".seconds'))
  end

  def test_temporal_value_preserves_fractional_seconds_and_sign
    assert_equal [-86_400, 0, 3600], evaluate('[@"1969-12-31".value, @"1970-01-01T01:00:00+01:00".value, @"1970-01-01T01:00:00".value]')
    assert_equal BigDecimal("3723.456"), evaluate('time("01:02:03.456").value')
    assert_equal 3600, evaluate('time("01:00:00+06:00").value')
    assert_equal BigDecimal("-86400.25"), evaluate('duration("-P1DT0.25S").value')
    assert_equal 13, evaluate("term.value", term: evaluate('duration("P1Y1M")'))
    assert_equal(-13, evaluate('duration("-P1Y1M").value'))
    assert_equal "local", evaluate('{value: "local"}.value')
  end

  def test_descendant_lookup_visits_every_occurrence_in_entry_order
    assert_equal [{ "b" => 1 }, 1], evaluate("{ a: { b: { b: 1 } } }...b")
    shared = { b: false }
    tree = { a: [shared, { "b" => nil }], b: [1, 2], c: shared }
    assert_equal [false, nil, [1, 2], false], evaluate("tree...b", tree: tree)
    assert_equal [], evaluate("tree...missing", tree: tree)
    assert_equal 4, evaluate("count(tree...b)", tree: tree)
    assert_equal 1, evaluate("tree...b[3][1]", tree: tree)
    assert_nil FEEL.evaluate("[1, 2]...b")
    assert_equal true, evaluate("2 in [1..3]")
  end

  def test_descendant_ast_round_trip_preserves_escaped_keys
    ast = FEEL::AST.from_text("document...`line total`")
    assert_equal "descendant", ast[:type]
    assert_equal [["document"]], FEEL::AST.variables(ast)
    text = FEEL::AST.to_text(ast)
    assert_equal ast, FEEL::AST.from_text(text)
    assert_equal [3], evaluate(text, document: { "line total" => 3 })
  end

  def test_compiled_editions_can_coexist
    sources = ["number(5)", "round up(5.1)", "round down(5.1)", "round half up(5.5)", "round half down(5.5)",
      'date and time(@"2024-12-24", @"23:59:00", "Z")', 'duration("PT1S").value']
    EARLIER.each do |version|
      sources.each do |source|
        early = FEEL.compile(source, version: version)
        refute_nil evaluate(source)
        assert_nil early.evaluate, "#{source} on #{version}"
      end
      assert_raises(FEEL::SyntaxError) { FEEL.compile("tree...name", version: version) }
      assert_equal 6, FEEL.evaluate("round half up(5.5, 0)", version: version)
      assert_equal 42, FEEL.evaluate("data.value", version: version, variables: { data: { value: 42 } })
    end
  end
end
