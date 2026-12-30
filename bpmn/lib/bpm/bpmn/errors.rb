# frozen_string_literal: true

module BPM::BPMN
  class InvalidDefinitionError < StandardError
    attr_reader :element_id, :line, :namespace, :instruction, :details

    def initialize(message, element_id: nil, line: nil, namespace: nil, instruction: nil, details: [])
      @element_id = element_id
      @line = line
      @namespace = namespace
      @instruction = instruction
      @details = details
      location = []
      location << "element #{element_id.inspect}" if element_id
      location << "line #{line}" if line
      super(location.empty? ? message : "#{message} (#{location.join(', ')})")
    end
  end

  class UnsupportedInstruction < InvalidDefinitionError; end
  class UnsupportedExtension < UnsupportedInstruction; end
  class ExtensionConflict < InvalidDefinitionError; end
end
