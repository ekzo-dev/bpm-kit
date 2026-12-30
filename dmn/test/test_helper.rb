# frozen_string_literal: true

require "minitest/autorun"
require "minitest/spec"
require "bpm/dmn"

raise "DMN loaded a BPMN dependency" if defined?(BPM::BPMN)

class Minitest::Spec
  def dmn
    @dmn ||= BPM::DMN::Engine.new { |config| config.use BPM::DMN::CamundaModeler }
  end

  def fixture_source(filename)
    File.read(File.join(__dir__, "fixtures/files", filename))
  end
end
