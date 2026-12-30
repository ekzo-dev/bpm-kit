# frozen_string_literal: true

# Run with a local checkout of bpmn-miwg/bpmn-miwg-test-suite.
require "digest"
require "json"
require_relative "../bpmn/lib/bpm/bpmn"

engine = BPM::BPMN::Engine.new
files = JSON.parse(File.read(File.join(__dir__, "miwg.json")))
processes = []
compiled = 0
files.each do |name, blob|
  source = File.binread(File.join(ARGV.fetch(0), name))
  raise "Unexpected revision of #{name}" unless Digest::SHA1.hexdigest("blob #{source.bytesize}\0#{source}") == blob

  model = engine.read(source)
  raise "XML changed for #{name}" unless model.to_xml == source
  processes.concat(model.processes)
  begin
    engine.compile(source)
    compiled += 1
  rescue BPM::BPMN::InvalidDefinitionError => error
    puts "#{name} (inspection only) #{error.message}"
  end
end
raise "Missing MIWG processes" unless processes.size == 39
puts "#{files.size} imports, #{processes.size} processes, #{compiled} admitted by the core compiler"
