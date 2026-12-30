# frozen_string_literal: true

require "minitest/autorun"
require "minitest/spec"
require "bpm/bpmn/zeebe"
require "bpm/dmn"
require "active_support/testing/time_helpers"

Time.zone_default = Time.find_zone!("UTC")

class Minitest::Spec
  include ActiveSupport::Testing::TimeHelpers

  def engine
    @engine ||= BPM::BPMN::Engine.build do |config|
      config.language BPM::FEEL, default: true
      config.use BPM::BPMN::Zeebe
      decisions = BPM::DMN::Engine.new { |dmn| dmn.use BPM::DMN::CamundaModeler }
      config.decisions = decisions
      config.listener = ->(args) { @listener&.call(args) }
      config.mapping_warning = ->(warning) { @mapping_warning&.call(warning) }
      config.service("ServiceTask", ::ServiceTask.new) if defined?(::ServiceTask)
      config.service("ChooseFortuneService", ::ChooseFortuneService.new) if defined?(::ChooseFortuneService)
    end
  end

  def fixture_source(filename)
    File.read(File.join(__dir__, "fixtures/files", filename))
  end
end
