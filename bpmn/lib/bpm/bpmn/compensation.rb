# frozen_string_literal: true

module BPM::BPMN
  class CompensateEventDefinition < EventDefinition
    attr_accessor :activity_ref
    def execute(execution)
      execution.compensate(activity_ref) if execution.step.is_throwing?
    end
  end

  class CancelEventDefinition < EventDefinition
    def execute(execution)
      return unless execution.step.is_throwing?
      execution.parent.children.each { |child| child.terminate unless child == execution || child.ended? }
      execution.compensate(nil, cancel: true)
    end
  end

  module Compensation
    attr_accessor :compensation_inputs, :compensation_stack, :compensation_queue, :cancel_transaction

    # The enclosing scope owns completed work in actual completion order.
    # A boundary on a subprocess supersedes its default nested compensation.
    def register_compensation
      return unless parent && completed? && !multi_instance_instance
      if step.compensation_handler
        parent.compensation_stack ||= []
        parent.compensation_stack << {
          "owner" => step.id, "handler" => step.compensation_handler.id, "snapshot" => scope_variables.deep_dup
        }
      elsif step.is_a?(SubProcess) && compensation_stack
        parent.compensation_stack ||= []
        parent.compensation_stack.concat(compensation_stack.map { |entry| entry.merge("owner" => step.id) })
        @compensation_stack = nil
      end
    end

    def compensate(activity_ref, cancel: false)
      @cancel_transaction = cancel
      requested, remaining = Array(parent.compensation_stack).partition do |entry|
        activity_ref.nil? || entry["owner"] == activity_ref
      end
      parent.compensation_stack = remaining
      @compensation_queue = requested.reverse
      advance_compensation
    end

    # Each handler is an ordinary execution and may stop for an external job.
    # Dequeue it before starting so a snapshot cannot replay completed work.
    def advance_compensation
      return if @compensating
      begin
        @compensating = true
        while (entry = compensation_queue.shift)
          handler = context.element_by_id(entry.fetch("handler"))
          child = execute_step(handler, compensation_inputs: entry.fetch("snapshot"))
          return unless child.ended?
          return if ended?
        end
        @compensation_queue = nil
        if cancel_transaction
          boundary = parent.parent.children.find do |child|
            child.attached_to_id == parent.id && child.waiting? && child.trigger_definition.is_a?(CancelEventDefinition)
          end
          raise ExecutionError, "Transaction has no active cancel boundary" unless boundary
          boundary.signal
        else
          step.leave(self)
        end
      ensure
        @compensating = false
      end
    end
  end
end
