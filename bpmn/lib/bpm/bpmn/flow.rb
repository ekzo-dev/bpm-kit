# frozen_string_literal: true

module BPM::BPMN
  class SequenceFlow < Element
    attr_accessor :source_ref, :target_ref, :source, :target, :condition, :condition_expression

    def evaluate(execution)
      !condition || execution.evaluate_condition(condition_expression)
    end
  end
end
