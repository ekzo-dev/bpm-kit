# frozen_string_literal: true

require "bpm/bpmn"

# The URI and the instruction below are examples. Applications own their vocabulary.
module ExampleEkzo
  URI = "urn:example:ekzo"

  Job = Data.define(:type) do
    def run(execution)
      { "receipt" => "#{type}/#{execution.scope_variables.fetch('order')}" }
    end
  end

  def self.register(config)
    config.namespace(URI) do |ns|
      ns.attribute "id", on: "serviceTask", as: :external_id, &:text
      ns.element "taskDefinition", on: "serviceTask", as: :executor, required: %w[type] do |instruction|
        Job.new(instruction["type"])
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  engine = BPM::BPMN::Engine.build { |config| config.use ExampleEkzo }
  xml = File.read(File.join(__dir__, "order.bpmn"))
  order = engine.start(xml, variables: { order: 42 })
  order.run_automated_tasks
  puts order.variables.fetch("receipt")
end
