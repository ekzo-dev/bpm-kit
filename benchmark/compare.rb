# frozen_string_literal: true

# Run each implementation in its own process using its own bundle.
require "json"

target = ARGV.fetch(0, "bpm")
case target
when "kit"
  abort "Set BUNDLE_GEMFILE=benchmark/Gemfile.kit" unless Gem.loaded_specs.key?("bpmn")
  require "bpmn"
  compiler = ->(xml, mode) { BPMN::Definitions.from_xml(xml, mode: mode) }
when "bpm"
  require "bpm/bpmn/zeebe"
  require "bpm/dmn"
  engine = BPM::BPMN::Engine.build do |config|
    config.language BPM::FEEL, default: true
    config.use BPM::BPMN::Zeebe
    config.decisions = BPM::DMN::Engine.new
  end
  compiler = ->(xml, mode) { engine.compile(xml, mode: mode) }
else
  abort "Usage: bundle exec ruby benchmark/compare.rb [kit|bpm]"
end

Time.zone = "UTC"

def measure(n, samples)
  2.times { yield }
  runs = samples.times.map do
    GC.start
    before = GC.stat(:total_allocated_objects)
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    n.times { yield }
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
    [elapsed * 1000 / n, (GC.stat(:total_allocated_objects) - before).fdiv(n)]
  end
  time, objects = runs.transpose.map { |values| values.sort.fetch(samples / 2) }
  { ms: time.round(4), objects: objects.round, iterations: n }
end

def fixture(name)
  File.read(File.join(__dir__, "../test/fixtures/files", name))
end

samples = Integer(ENV.fetch("SAMPLES", 5))
iterations = Integer(ENV.fetch("ITERATIONS", 40))
sizes = ENV.fetch("SIZES", "16,64,256").split(",").map { |size| Integer(size) }
xml = fixture("hello_world.bpmn")
results = { target: target, ruby: RUBY_DESCRIPTION, samples: samples, bytes: xml.bytesize }
%i[validate runtime].each do |mode|
  results[mode] = measure(iterations, samples) { compiler.call(xml, mode) }
end

model = compiler.call(fixture("multi_instance_execution.bpmn"), :runtime)
context = target == "kit" ? BPMN::Context : BPM::BPMN::Context
start = lambda do |items|
  context.new(processes: model.processes).start(process_id: "SequentialReview", variables: { items: items })
end
snapshot = start.call([1, 2, 3]).serialize
results[:restore] = measure(iterations, samples) { context.new(processes: model.processes).restore(snapshot) }
sizes.each do |size|
  items = (1..size).to_a
  results["sequential_#{size}"] = measure([iterations / size, 1].max, samples) do
    execution = start.call(items)
    body = execution.child_by_step_id("SReview")
    items.each { |item| body.children.last.signal(score: item) }
    raise "Invalid result" unless execution.completed? && execution.variables["results"] == items
  end
end
puts JSON.pretty_generate(results)
