# frozen_string_literal: true

require_relative "profile"

# The two runners execute in separate processes. Join their freshly written
# reports by relative test XML path and case ID, preserving missing cases.
profile = BPM::TCK::Profile.fetch(ENV.fetch("TCK_PROFILE", "values"))
feel_dir = profile.report_dir(File.expand_path("../../feel/tmp", __dir__))
dmn_dir = profile.report_dir(File.expand_path("../../dmn/tmp", __dir__))

feel = {}
File.foreach(File.join(feel_dir, "tck_results.tsv"), chomp: true) do |line|
  folder, file, id, status, details = line.split("\t", 5)
  key = ["#{folder}/#{file}.xml", id]
  raise "Duplicate FEEL case #{key.inspect}" if feel.key?(key)
  feel[key] = [status, details]
end
dmn = {}
File.foreach(File.join(dmn_dir, "tck-1.5.tsv"), chomp: true).drop(1).each do |line|
  file, id, status, reason, details, = line.split("\t", 6)
  key = [file, id]
  raise "Duplicate DMN case #{key.inspect}" if dmn.key?(key)
  dmn[key] = [status, reason, details]
end

counts = Hash.new(0)
report = File.join(dmn_dir, "comparison-1.5.tsv")
File.open(report, "w") do |io|
  io.puts "file\tid\tfeel\tdmn\tdmn_reason\tfeel_details\tdmn_details"
  (feel.keys | dmn.keys).sort.each do |key|
    translated, message = feel[key]
    executed, reason, details = dmn[key]
    left = translated || "MISSING"
    right = executed || "MISSING"
    counts[[left, right]] += 1
    io.puts [*key, left, right, reason, message, details].join("\t")
  end
end

shared = feel.keys & dmn.keys
feel_only = shared.count { |key| feel[key].first == "SUCCESS" && dmn[key].first != "PASS" }
puts "FEEL and DMN 1.5 (#{profile.name})"
puts "#{shared.size} shared cases, #{feel_only} passing only in FEEL"
counts.sort.each { |(a, b), n| puts "  FEEL #{a}, DMN #{b}  #{n}" }
puts "Comparison #{report}"
