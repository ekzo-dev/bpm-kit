# frozen_string_literal: true

require_relative "runner"

module BPM::DMN::TCK
  class Suite
    VERSIONS = %w[1.3 1.4 1.5].freeze
    SHARED = File.expand_path("../../../feel/test/tck/cases", __dir__)

    def initialize(version, filter: nil, profile: BPM::TCK::Profile::VALUES)
      raise ArgumentError, "Unknown DMN version #{version}" unless VERSIONS.include?(version)

      @root = File.join(__dir__, "cases-#{version}")
      @version = version
      @filter = filter
      @profile = profile
    end

    def revision = File.read(File.join(@root, "REVISION")).strip

    # Reuse the unchanged 1.5 folders from the FEEL corpus. Replacements
    # include the complete folder so each model keeps its original siblings.
    def fixtures
      roots = @version == "1.5" ? [SHARED, @root] : [@root]
      folders = {}
      roots.each do |root|
        Dir.glob("compliance-level-{2,3}/*", base: root).each do |folder|
          folders[folder] = File.join(root, folder)
        end
      end
      folders.flat_map do |folder, path|
        Dir.glob("**/*.{xml,dmn}", base: path).map { |file| ["#{folder}/#{file}", File.join(path, file)] }
      end.sort.to_h
    end

    def run
      runner = Runner.new(profile: @profile)
      fixtures.flat_map do |file, path|
        next [] unless file.end_with?(".xml") && selected?(file)

        runner.run_file(path)
      end
    end

    # Every case is pinned, including the successful ones. Store groups of
    # exact IDs instead of wildcard exclusions for unsupported models.
    def baseline(results)
      lines = ["# Test file\tStatus\tReason\tCase IDs"]
      results.group_by { |result| [result.file, result.status, result.reason] }.each do |group, cases|
        cases.map(&:id).each_slice(16) do |ids|
          lines << [*group, ids.join(",")].join("\t")
        end
      end
      lines.join("\n") + "\n"
    end

    def changes(results, baseline)
      expected = {}
      baseline.each_line do |line|
        next if line.start_with?("#")

        file, status, reason, ids = line.chomp.split("\t")
        next unless selected?(file)

        ids.split(",").each do |id|
          key = "#{file}##{id}"
          raise "Duplicate baseline entry #{key}" if expected.key?(key)

          expected[key] = [status, reason]
        end
      end
      changes = results.filter_map do |result|
        previous = expected.delete(result.key)
        next if previous == [result.status, result.reason]

        "#{result.key}: #{previous&.join(' ') || 'NEW'} -> #{result.status} #{result.reason} #{result.details}".strip
      end
      changes + expected.keys.map { |key| "#{key}: MISSING" }
    end

    private

    def selected?(file) = !@filter || file.include?(@filter)
  end
end
