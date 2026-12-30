# frozen_string_literal: true

GEM_ROOT = File.join(File.dirname(__FILE__), "..")

require "minitest/autorun"
require "minitest/spec"
require "pathname"
require "bpm/feel"
require "bpm/feel/extensions/camunda"

raise "FEEL loaded a workflow dependency" if defined?(BPM::BPMN) || defined?(BPM::DMN)
raise "ActiveSupport must not be loaded by the FEEL tests" if defined?(ActiveSupport) && !ENV["FEEL_INTEROP"]

# Both spec-style examples and Minitest::Test cases share this process.
# A previous example may have enabled strict mode or installed functions.
class Minitest::Test
  def before_setup
    super
    BPM::FEEL.config.functions = {}
    BPM::FEEL.config.strict = false
    BPM::FEEL.config.time_zone = nil
    BPM::FEEL.config.extensions = []
  end
end

class Minitest::Spec
  # Pins the current time (Time.now) during the block.
  def travel_to(time)
    original = Time.method(:now)
    Time.define_singleton_method(:now) { time }
    yield
  ensure
    Time.define_singleton_method(:now, original)
  end

  after :each do
    BPM::FEEL.config.extensions = []
  end

  def file_fixture(filename)
    Pathname.new(File.join(GEM_ROOT, "/test/fixtures/files", filename))
  end

  def fixture_source(filename)
    file_fixture(filename).read
  end

  def eval(expression, context: {})
    BPM::FEEL::Parser.new.evaluate(expression, context: context)
  end

  def unary(context, expression)
    BPM::FEEL::Parser.new.unary_test(expression, context: context)
  end
end
