# frozen_string_literal: true

Gem::Specification.new do |spec|
  spec.name = "bpm-bpmn-zeebe"
  spec.version = "0.1.0"
  spec.authors = ["Ekzo", "Connected Bits"]
  spec.homepage = "https://github.com/ekzo-dev/bpm-kit"
  spec.license = "MIT"
  spec.summary = "Camunda 8 extensions for the BPMN engine"
  spec.required_ruby_version = ">= 3.3"
  spec.files = Dir.chdir(__dir__) { Dir["lib/**/*", "MIT-LICENSE", "README.md"].select { |file| File.file?(file) } }
  spec.add_dependency "bpm-bpmn", "= 0.1.0"
end
