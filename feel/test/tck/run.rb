# frozen_string_literal: true

# Compare translated FEEL cases to the selected profile's known failures.
# Refresh the full profile with --accept only after checking the differences.

require "fileutils"
require_relative "runner"

root = File.expand_path("cases", __dir__)
profile = BPM::TCK::Profile.fetch(ENV.fetch("TCK_PROFILE", "values"))
baseline = profile.diagnostic? ? "diagnostic_failures.txt" : "expected_failures.txt"
expected_file = File.expand_path(baseline, __dir__)
strict = ENV["STRICT"] == "1"
accept = ARGV.delete("--accept")
filter = ARGV.shift || ENV["FILTER"]
abort "Unknown options #{ARGV.inspect}" unless ARGV.empty?
abort "Refresh a full suite without filters or STRICT" if accept && (filter || strict)

started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
results = BPM::FEEL::TCK.run(root, filter: filter, profile: profile)
abort "No FEEL TCK cases matched" if results.empty?
elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

reports = profile.report_dir(File.expand_path("../../tmp", __dir__), filtered: filter)
FileUtils.mkdir_p(reports)
report = File.join(reports, "tck_results.tsv")
File.open(report, "w") do |io|
  results.each do |r|
    io.puts [r.folder, r.file, r.id, r.status, r.details.gsub(/[\r\n\t]/, " ")].join("\t")
  end
end

counts = results.map(&:status).tally
puts format("DMN TCK #{profile.name} (revision %s): %d test cases in %.1fs - %s",
  File.read(File.join(root, "REVISION")).strip[0, 12], results.size, elapsed,
  %w[SUCCESS FAILURE ERROR UNSUPPORTED].map { |status| "#{counts.fetch(status, 0)} #{status.downcase}" }.join(", "))
puts "Report: #{report}"

failing = results.reject { |result| result.status == "SUCCESS" }
if accept
  File.write(expected_file, <<~HEADER + failing.map { |r| "#{r.key}  # #{r.status}: #{r.details.gsub(/\s+/, " ")[0, 160].rstrip}" }.join("\n") + "\n")
    # Known FEEL TCK failures for the #{profile.name} profile. See README.md.
  HEADER
  puts "#{expected_file}: #{failing.size} expected failures"
  exit
end

expected = {}
File.foreach(expected_file) do |line|
  next if line.start_with?("#") || line.strip.empty?

  key, details = line.chomp.split("  # ", 2)
  next if filter && !"#{key.split("#").first}.xml".include?(filter)

  raise "Duplicate FEEL baseline entry #{key}" if expected.key?(key)
  expected[key] = details.split(":", 2).first
end
changes = results.filter_map do |result|
  previous = expected.delete(result.key) || "SUCCESS"
  next if previous == result.status
  "#{result.key}: #{previous} -> #{result.status} #{result.details}".strip
end
changes.concat(expected.keys.map { |key| "#{key}: MISSING" })
changes.each { |change| warn change }
abort "FEEL TCK results differ from the baseline or fail the strict check" if changes.any? || (strict && failing.any?)
