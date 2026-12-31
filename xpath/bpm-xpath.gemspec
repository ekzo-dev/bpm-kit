# frozen_string_literal: true

Gem::Specification.new do |spec|
  spec.name = "bpm-xpath"
  spec.version = "0.1.0"
  spec.authors = ["Ekzo"]
  spec.homepage = "https://github.com/ekzo-dev/bpm-kit"
  spec.license = "MIT"
  spec.summary = "XPath 1.0 expressions for Ruby data and BPMN"
  spec.required_ruby_version = ">= 3.3"
  spec.files = Dir.chdir(__dir__) { Dir["lib/**/*.rb", "MIT-LICENSE", "README.md"] }
  spec.add_dependency "nokogiri", "~> 1.18"
end
