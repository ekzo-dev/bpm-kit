# frozen_string_literal: true

Gem::Specification.new do |spec|
  spec.name = "bpm-feel"
  spec.version = "0.5.0"
  spec.authors = ["Ekzo", "Connected Bits"]
  spec.homepage = "https://github.com/ekzo-dev/bpm-kit"
  spec.license = "MIT"
  spec.summary = "Standalone FEEL interpreter, compiler and typed values"
  spec.required_ruby_version = ">= 3.0"
  spec.files = Dir.chdir(__dir__) { Dir["lib/**/*", "docs/**/*", "MIT-LICENSE", "README.md"].select { |file| File.file?(file) } }
  spec.add_dependency "bigdecimal"
  spec.add_dependency "treetop", "~> 1.6", ">= 1.6.14"
  spec.add_dependency "tzinfo", "~> 2.0"
end
