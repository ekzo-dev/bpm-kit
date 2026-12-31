# frozen_string_literal: true

module BPM::BPMN
  class CompensateEventDefinition < EventDefinition
    attr_accessor :activity_ref, :asynchronous
    def execute(execution)
      execution.compensate(activity_ref, asynchronous: asynchronous) if execution.step.is_throwing?
    end
  end

  class CancelEventDefinition < EventDefinition
    def execute(execution)
      return unless execution.step.is_throwing?
      transaction = execution.parent
      transaction.children.each { |child| child.terminate unless child == execution || child.ended? }
      # The cancel boundary belongs to the loop body. Stop sibling work
      # immediately, including iterations that have not yet started.
      if transaction.multi_instance_instance
        transaction.parent.children.each do |sibling|
          sibling.terminate unless sibling == transaction || sibling.ended?
        end
      end
      execution.compensate(nil, cancel: true)
    end
  end

  module Compensation
    attr_accessor :compensation_inputs, :compensation_stack, :compensation_queue, :cancel_transaction

    # The enclosing scope owns completed work in actual completion order.
    # A boundary on a subprocess supersedes its default nested compensation.
    def register_compensation
      return unless parent && completed?
      # The recovery scope owns its transferred work. Never publish any
      # unchosen inner handlers back into the outer stack when it ends.
      if @incomplete_iterations || (step.is_a?(SubProcess) && step.triggered_by_event &&
          step.start_events.first.event_definitions.any?(CompensateEventDefinition))
        @compensation_stack = nil
        return
      end

      per_iteration = step.compensation_handler.is_a?(SubProcess) && step.compensation_handler.triggered_by_event
      if multi_instance_instance
        # A boundary handler belongs to the whole activity. Each embedded
        # scope still has its own default compensation or event subprocess.
        return if step.compensation_handler && !per_iteration
      elsif multi_instance_body? && per_iteration
        parent.compensation_stack ||= []
        parent.compensation_stack.concat(Array(compensation_stack))
        @compensation_stack = nil
        return
      end
      if step.compensation_handler
        parent.compensation_stack ||= []
        entry = {
          "owner" => step.id, "handler" => step.compensation_handler.id, "snapshot" => scope_variables.deep_dup
        }
        # §13.5.5. An event subprocess can recursively compensate its
        # parent. Move the nested stack together with this instance's data.
        entry["nested"] = compensation_stack if per_iteration && compensation_stack&.any?
        @compensation_stack = nil
        parent.compensation_stack << entry
      elsif step.is_a?(SubProcess) && compensation_stack
        parent.compensation_stack ||= []
        parent.compensation_stack.concat(compensation_stack.map { |entry| entry.merge("owner" => step.id) })
        @compensation_stack = nil
      end
    end

    attr_accessor :error_recovery

    # Only unwind scopes that the error actually escapes. An error event
    # subprocess owns recovery inside its own scope.
    def compensate_error(boundary, code, payload)
      scopes = []
      unwind_from = 0
      cursor = self
      watcher = boundary&.trigger_index ? boundary.parent : boundary
      while (scope = cursor.parent) && scope != watcher&.parent
        scopes << [scope, cursor] if scope.step.is_a?(Process)
        # §10.3.5. An error escaping a transaction is a hazard. Only a
        # Cancel rolls it back. Enclosing ordinary scopes still use §13.5.5.
        unwind_from = scopes.size if scope.step.is_a?(Transaction)
        cursor = scope
      end
      return false unless scopes.drop(unwind_from).any? { |scope, _| scope.compensation_stack&.any? }

      @error_recovery = { "code" => code, "payload" => payload, "target" => boundary&.id }
      @status = "failing"
      @compensation_queue = scopes.each_with_index.flat_map do |(scope, path), index|
        scope.children.each { |child| child.terminate unless child == path || child.ended? }
        work = index < unwind_from ? [] : Array(scope.compensation_stack).reverse
        scope.compensation_stack = nil
        work
      end
      advance_compensation
      true
    end

    def compensate(activity_ref, cancel: false, asynchronous: false)
      @cancel_transaction = cancel
      requested, remaining = Array(parent.compensation_stack).partition do |entry|
        activity_ref.nil? || entry["owner"] == activity_ref
      end
      parent.compensation_stack = remaining
      if asynchronous
        requested.reverse_each { |entry| start_compensation_handler(parent, entry) }
      else
        @compensation_queue = requested.reverse
        advance_compensation
      end
    end

    def start_compensation_handler(scope, entry)
      handler = context.element_by_id(entry.fetch("handler"))
      scope.execute_step(handler, compensation_inputs: entry.fetch("snapshot"), compensation_stack: entry["nested"])
    end
    private :start_compensation_handler

    # Each handler is an ordinary execution and may stop for an external job.
    # Dequeue it before starting so a snapshot cannot replay completed work.
    def advance_compensation
      return if @compensating
      begin
        @compensating = true
        while (entry = compensation_queue.shift)
          child = start_compensation_handler(self, entry)
          return unless child.ended?
          return if ended?
        end
        @compensation_queue = nil
        if error_recovery
          recovery = error_recovery
          @error_recovery = nil
          cursor = self
          while cursor.parent
            cursor = cursor.parent
            cursor.children.each do |child|
              target = child
              if child.step.is_a?(Event) && !child.waiting? && !child.ended?
                target = child.children.find { |part| part.id == recovery["target"] }
              end
              return target.signal(recovery.fetch("payload")) if target&.waiting? && target.id == recovery["target"]
            end
          end
          cursor.uncaught_error_code = recovery.fetch("code")
          cursor.terminate
        elsif cancel_transaction
          host = parent.multi_instance_instance ? parent.parent : parent
          boundary = host.parent.children.find do |child|
            child.attached_to_id == host.id && child.waiting? && child.trigger_definition.is_a?(CancelEventDefinition)
          end
          raise ExecutionError, "Transaction has no active cancel boundary" unless boundary
          boundary.signal
        elsif next_throw_index
          @compensating = false
          step.execute(self)
        else
          step.leave(self)
        end
      ensure
        @compensating = false
      end
    end
  end
end
