# frozen_string_literal: true

require "fileutils"
require_relative "suite"

profile = BPM::TCK::Profile.fetch(ENV.fetch("TCK_PROFILE", "values"))
accept = ARGV.delete("--accept")
filter = ENV["FILTER"].presence
version = ENV["DMN_VERSION"].presence
strict = ENV["STRICT"] == "1"
abort "Unknown options #{ARGV.inspect}" unless ARGV.empty?
abort "Refresh both full suites without filters or STRICT" if accept && (filter || version || strict)

reports = profile.report_dir(File.expand_path("../../tmp", __dir__), filtered: filter)
FileUtils.mkdir_p(reports)
count = 0
failed = false
(version ? [version] : BPM::DMN::TCK::Suite::VERSIONS).each do |v|
  suite = BPM::DMN::TCK::Suite.new(v, filter: filter, profile: profile)
  results = suite.run
  count += results.size
  base = profile.diagnostic? ? "diagnostic" : "baseline"
  expected = File.join(__dir__, "#{base}-#{v}.tsv")
  report = File.join(reports, "tck-#{v}.tsv")
  File.open(report, "w") do |io|
    io.puts "file\tid\tstatus\treason\tdetails\tfeatures"
    results.each do |result|
      fields = [result.file, result.id, result.status, result.reason, result.details, result.features.join(",")]
      io.puts fields.map { |field| field.gsub(/[\n\r\t]/, " ") }.join("\t")
    end
  end

  puts "bpm-dmn #{v} #{profile.name} TCK #{suite.revision[0, 12]} (#{results.size} cases)"
  groups = results.group_by { |result| result.file.split("/").first }
  groups.merge("total" => results).each do |name, rows|
    counts = rows.map(&:status).tally
    summary = %w[PASS FAIL COMPILE_ERROR UNSUPPORTED].map { |status| "#{status}=#{counts.fetch(status, 0)}" }
    puts "  #{name} #{summary.join(' ')}"
  end
  models = results.group_by(&:file)
  puts "  #{models.size} test files, #{models.values.count { |rows| rows.all?(&:success?) }} fully passing"
  features = File.join(reports, "tck-#{v}-features.tsv")
  File.open(features, "w") do |io|
    io.puts "feature\tfiles\tcases\tpass\tfail\tcompile_error\tunsupported"
    BPM::DMN::TCK::Runner::FEATURES.each do |feature|
      rows = results.select { |result| result.features.include?(feature) }
      next if rows.empty?

      counts = rows.map(&:status).tally
      totals = %w[PASS FAIL COMPILE_ERROR UNSUPPORTED].map { |status| counts.fetch(status, 0) }
      io.puts [feature, rows.map(&:file).uniq.size, rows.size, *totals].join("\t")
    end
  end
  puts "  Reports #{report} and #{features}"
  if accept
    File.write(expected, suite.baseline(results))
    next
  end

  changes = suite.changes(results, File.read(expected))
  changes.each { |change| warn change }
  failed ||= changes.any? || (strict && results.any? { |result| !result.success? })
end
abort "No DMN TCK cases matched" if count.zero?
abort "DMN TCK results differ from the baseline or fail the strict check" if failed
puts "DMN TCK recorded a new baseline" if accept
puts "DMN TCK matches the baseline. Known gaps are included in the counts." unless accept || strict
