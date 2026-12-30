# frozen_string_literal: true

require "rake/testtask"
require "fileutils"

# Each test helper gets a clean process. The FEEL suite guards against
# accidental Active Support dependencies and tests Rails interop separately.
namespace :test do
  { feel: "feel/test", interop: "feel/test", dmn: "dmn/test", core: "bpmn/test", bpmn: "test" }.each do |name, path|
    Rake::TestTask.new(name) do |t|
      t.libs << path
      files = FileList["#{path}/**/*_test.rb"]
      files.exclude("#{path}/interop/**/*") if name == :feel
      t.test_files = name == :interop ? FileList["#{path}/interop/**/*_test.rb"] : files
      t.warning = false
    end
  end
end

desc "Run the independent engines and the integration suite"
task test: %w[test:feel test:interop test:dmn test:core test:bpmn]

namespace :tck do
  desc "Check the FEEL interpreter against the translated TCK cases"
  task :feel do
    puts "bpm-feel (translated expressions)"
    ruby "feel/test/tck/run.rb"
  end

  desc "Compare FEEL and DMN 1.5 results by test file and case ID"
  task :compare do
    if ENV["FILTER"] || (ENV["DMN_VERSION"] && ENV["DMN_VERSION"] != "1.5")
      abort "Comparison requires unfiltered FEEL and DMN 1.5 runs"
    end
    ruby "feel/test/tck/run.rb"
    sh({ "DMN_VERSION" => "1.5" }, RbConfig.ruby, "dmn/test/tck/run.rb")
    ruby "test/tck/compare.rb"
  end

  desc "Compile and execute the official XML models with bpm-dmn"
  task :dmn do
    ruby "dmn/test/tck/run.rb"
  end
end

desc "Run the independent FEEL and DMN conformance checks"
task tck: %w[tck:feel tck:dmn]

desc "Build each component into pkg"
task :build do
  FileUtils.mkdir_p("pkg")
  Dir["*/*.gemspec"].sort.each do |path|
    Dir.chdir(File.dirname(path)) do
      spec = Gem::Specification.load(File.basename(path))
      sh "gem", "build", File.basename(path), "--output", "../pkg/#{spec.file_name}"
    end
  end
end

desc "Build, install locally and verify each package outside the project bundle"
task packages: :build do
  ruby "test/installed.rb"
end

task default: :test
