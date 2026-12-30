# frozen_string_literal: true

require "bpm/bpmn"

# A small alternative expression language. It resolves a single dotted
# variable path without evaluating Ruby or loading another language.
module Lookup
  URI = "urn:example:lookup"

  Program = Data.define(:path) do
    def evaluate(variables)
      variables.dig(*path)
    end
  end

  def self.validate!(text, element:, attribute:)
    return if text.match?(/\A[a-zA-Z_]\w*(?:\.[a-zA-Z_]\w*)*\z/)

    raise BPM::BPMN::InvalidDefinitionError.new("Invalid path in #{attribute}", element_id: element.id, line: element.line)
  end

  def self.compile(text, element:, attribute:)
    validate!(text, element: element, attribute: attribute)
    Program.new(text.split("."))
  end
end

if $PROGRAM_NAME == __FILE__
  engine = BPM::BPMN::Engine.build { |config| config.language(Lookup::URI, Lookup) }
  model = engine.compile(File.read(File.join(__dir__, "review.bpmn")))
  [true, false].each do |approved|
    run = engine.start(model, variables: { order: { approved: approved } })
    puts run.completed? ? "approved" : "manual review"
  end
end
