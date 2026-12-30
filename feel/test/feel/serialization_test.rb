# frozen_string_literal: true

require "test_helper"

module BPM::FEEL
  describe "serialization" do
    VALUES = {
      "date" => 'date("2020-01-01")',
      "local time" => 'time("10:30:00")',
      "local time with fraction" => 'time("10:30:00.125")',
      "time with offset" => 'time("10:30:00+02:00")',
      "time with zone" => 'time("10:30:00@Europe/Paris")',
      "local date and time" => 'date and time("2020-01-01T10:30:00.5")',
      "date and time with offset" => 'date and time("2020-01-01T10:30:00+02:00")',
      "date and time in UTC" => 'date and time("2020-01-01T10:30:00Z")',
      "date and time with zone" => 'date and time("2020-07-01T10:30:00@Europe/Berlin")',
      "date and time in a DST overlap (first)" => 'date and time("2020-10-25T02:30:00+02:00[Europe/Berlin]")',
      "date and time in a DST overlap (second)" => 'date and time("2020-10-25T02:30:00+01:00[Europe/Berlin]")',
      "years and months duration" => 'duration("-P1Y2M")',
      "zero years and months duration" => 'duration("P0Y")',
      "days and time duration" => 'duration("P1DT2H3M4.5S")',
      "zero days and time duration" => 'duration("P0D")',
      "number" => "1.5",
      "integer" => "42",
      "string" => '"text"',
      "boolean" => "true",
      "null" => "null",
      "list" => '[1, "a", date("2020-01-01"), [duration("P1D")]]',
      "context" => '{a: 1, b: {c: date("2020-01-01"), d: [time("10:00:00")]}}',
    }.freeze

    def round_trip(value)
      BPM::FEEL.deserialize(JSON.generate(BPM::FEEL.serialize(value)))
    end

    describe :serialize do
      VALUES.each do |name, expression|
        it "should restore a #{name}" do
          value = BPM::FEEL.evaluate(expression)
          restored = round_trip(value)
          value.nil? ? _(restored).must_be_nil : _(restored).must_equal(value)
          _(restored.class).must_equal value.class
          next if value.nil?

          _(BPM::FEEL.evaluate("string(x)", variables: { x: restored })).must_equal BPM::FEEL.evaluate("string(#{expression})")
        end
      end

      it "should keep the zone of times and date-times" do
        _(round_trip(BPM::FEEL.evaluate('time("10:30:00@Europe/Paris")')).zone).must_equal "Europe/Paris"
        restored = round_trip(BPM::FEEL.evaluate('date and time("2020-07-01T10:30:00@Europe/Berlin")'))
        _(restored.zone.identifier).must_equal "Europe/Berlin"
        _(restored.utc_offset).must_equal 7200
      end

      it "isolates mutable strings, escaped contexts and zones from the input" do
        value = { "$feel" => ["saved", BPM::FEEL.evaluate('time("10:30:00@Europe/Paris")')] }
        data = JSON.parse(JSON.generate(BPM::FEEL.serialize(value)))
        first = BPM::FEEL.deserialize(data).fetch("$feel")
        first.first << "!"
        first.last.zone << "!"
        second = BPM::FEEL.deserialize(data).fetch("$feel")
        _(second.first).must_equal "saved"
        _(second.last.zone).must_equal "Europe/Paris"
      end

      it "should keep the instant in a DST overlap" do
        first = round_trip(BPM::FEEL.evaluate('date and time("2020-10-25T02:30:00+02:00[Europe/Berlin]")'))
        second = round_trip(BPM::FEEL.evaluate('date and time("2020-10-25T02:30:00+01:00[Europe/Berlin]")'))
        _(second - first).must_equal 3600
      end

      it "should tag values that JSON can't represent" do
        _(BPM::FEEL.serialize(Date.new(2020, 1, 1))).must_equal({ "$feel" => "date", "value" => "2020-01-01" })
        _(BPM::FEEL.serialize(Duration.hours(26))).must_equal({ "$feel" => "duration", "value" => "P1DT2H" })
        _(BPM::FEEL.serialize(BPM::FEEL.evaluate('time("10:30:00@Europe/Paris")')))
          .must_equal({ "$feel" => "time", "value" => "10:30:00+01:00", "zone" => "Europe/Paris" })
        _(BPM::FEEL.serialize({ a: [1, nil, "x"] })).must_equal({ "a" => [1, nil, "x"] })
      end

      it "should escape contexts with the tag key" do
        value = { "$feel" => "date", "value" => "not a date" }
        _(BPM::FEEL.serialize(value)).must_equal({ "$feel" => "context", "value" => value })
        _(round_trip(value)).must_equal value
      end

      it "should serialize ranges" do
        range = Range.build(Date.new(2020, 1, 1), Date.new(2020, 12, 31), true, false)
        restored = round_trip(range)
        _(restored).must_equal range
        _(restored.start).must_equal Date.new(2020, 1, 1)
      end

      it "should convert other Ruby temporal values" do
        _(round_trip(DateTime.new(2020, 1, 1, 10, 30, 0, "+02:00"))).must_equal Time.new(2020, 1, 1, 10, 30, 0, "+02:00")
      end

      it "should fail for functions and unknown objects" do
        _ { BPM::FEEL.serialize(BPM::FEEL.evaluate("function(x) x")) }.must_raise SerializationError
        _ { BPM::FEEL.serialize(->(x) { x }) }.must_raise SerializationError
        _ { BPM::FEEL.serialize(Object.new) }.must_raise SerializationError
      end

      it "should fail for invalid tagged values" do
        _ { BPM::FEEL.deserialize({ "$feel" => "date", "value" => "2020-02-30" }) }.must_raise SerializationError
        _ { BPM::FEEL.deserialize({ "$feel" => "unknown", "value" => "x" }) }.must_raise SerializationError
      end
    end

    describe :evaluate do
      it "should evaluate expressions with deserialized variables" do
        first = BPM::FEEL.evaluate('{due: date("2020-01-31"), wait: duration("P1M"), at: date and time("2020-01-01T10:00:00@Europe/Berlin")}')
        variables = BPM::FEEL.deserialize(JSON.generate(BPM::FEEL.serialize(first)))
        _(BPM::FEEL.evaluate("due + wait", variables: variables)).must_equal Date.new(2020, 2, 29)
        _(BPM::FEEL.evaluate("string(at + duration(\"PT1H\"))", variables: variables)).must_equal "2020-01-01T11:00:00@Europe/Berlin"
        _(BPM::FEEL.evaluate("due > date(\"2020-01-01\")", variables: variables)).must_equal true
      end

      it "should evaluate expressions with the results of other expressions" do
        first = BPM::FEEL.evaluate('{due: date("2020-01-31"), wait: duration("P1M")}')
        _(BPM::FEEL.evaluate("due + wait", variables: first)).must_equal Date.new(2020, 2, 29)
      end
    end

    describe :as_json do
      it "converts nested raw numbers, contexts and date-times in one traversal" do
        decimal = BigDecimal("0.1234567890123456789")
        input = {
          n: [BigDecimal("2.0"), Rational(1, 2), decimal, Float::NAN, Float::INFINITY],
          at: DateTime.new(2020, 1, 1, 10, 30, 0, "+02:00"),
        }
        result = BPM::FEEL.as_json(input)
        _(result).must_equal({ "n" => [2, 0.5, decimal, nil, nil], "at" => "2020-01-01T10:30:00+02:00" })
        _(result["n"].map(&:class)).must_equal [Integer, Float, BigDecimal, NilClass, NilClass]
        result["n"].clear
        _(input[:n].length).must_equal 5
      end

      it "should give ISO 8601 strings for temporal values" do
        value = BPM::FEEL.evaluate('{d: date("2020-01-01"), t: time("10:30:00"), o: date and time("2020-01-01T10:30:00+02:00"), ' \
                              'z: date and time("2020-07-01T10:30:00@Europe/Berlin"), p: duration("P1Y2M"), s: duration("PT90M"), n: 1.5}')
        _(BPM::FEEL.as_json(value)).must_equal({
          "d" => "2020-01-01", "t" => "10:30:00", "o" => "2020-01-01T10:30:00+02:00",
          "z" => "2020-07-01T10:30:00+02:00", "p" => "P1Y2M", "s" => "PT1H30M", "n" => 1.5,
        })
        _(BPM::FEEL.to_json(value)).must_equal JSON.generate(BPM::FEEL.as_json(value))
      end

      it "should be the same as the FEEL function to json()" do
        BPM::FEEL.config.use(Extensions::Camunda)
        VALUES.each_value do |expression|
          _(BPM::FEEL.to_json(BPM::FEEL.evaluate(expression))).must_equal BPM::FEEL.evaluate("to json(#{expression})")
        end
      end

      it "should be used by to_json of the FEEL value classes" do
        _(BPM::FEEL.evaluate('time("10:30:00")').to_json).must_equal '"10:30:00"'
        _(BPM::FEEL.evaluate('time("10:30:00+02:00")').to_json).must_equal '"10:30:00+02:00"'
        _(BPM::FEEL.evaluate('date and time("2020-01-01T10:30:00")').to_json).must_equal '"2020-01-01T10:30:00"'
        _(BPM::FEEL.evaluate('duration("P1Y2M")').to_json).must_equal '"P1Y2M"'
        _(JSON.generate([Duration.days(1), BPM::FEEL.evaluate('time("10:30:00")')])).must_equal '["P1D","10:30:00"]'
      end
    end
  end
end
