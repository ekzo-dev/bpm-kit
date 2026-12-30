# frozen_string_literal: true

Gem::Specification.new do |spec|
  spec.name = "bpm-dmn"
  spec.version = "0.5.0"
  spec.authors = ["Ekzo", "Connected Bits"]
  spec.homepage = "https://github.com/ekzo-dev/bpm-kit"
  spec.license = "MIT"
  spec.summary = "Namespace-aware DMN decision compiler and FEEL decision tables"
  spec.required_ruby_version = ">= 3.3"
  spec.files = Dir.chdir(__dir__) { Dir["lib/**/*", "MIT-LICENSE", "README.md"].select { |file| File.file?(file) } }
  spec.add_dependency "bpm-feel", "~> 0.5.0"
  spec.add_dependency "nokogiri", "~> 1.18"
  spec.add_dependency "activesupport", ">= 7.2"
end
