# frozen_string_literal: true

module BPM::BPMN
  class Process < Step
    COLLECTIONS = %i[start_events end_events intermediate_catch_events intermediate_throw_events
      boundary_events tasks receive_tasks user_tasks service_tasks script_tasks business_rule_tasks
      call_activities sub_processes ad_hoc_sub_processes exclusive_gateways parallel_gateways
      inclusive_gateways event_based_gateways sequence_flows].freeze

    attr_reader :elements, *COLLECTIONS
    attr_accessor :is_executable

    def initialize(**attributes)
      super
      @elements = {}
      COLLECTIONS.each { |name| instance_variable_set("@#{name}", []) }
    end

    def add(element, collection)
      elements[element.id] = element
      public_send(collection) << element
    end

    def element_by_id(id) = @index[id]
    def default_start_event = start_events.find(&:is_none?)

    def wire_references(definitions, executable: is_executable)
      @index = elements.dup
      sequence_flows.each do |flow|
        flow.source = local_step(flow, flow.source_ref)
        flow.target = local_step(flow, flow.target_ref)
        flow.source.outgoing << flow
        flow.target.incoming << flow
      end

      elements.each_value do |step|
        next unless step.is_a?(Step)
        check_edges(step, step.incoming, :incoming)
        check_edges(step, step.outgoing, :outgoing)
        if step.default_ref
          step.default = step.outgoing.find { |flow| flow.id == step.default_ref }
          step.invalid!("Unknown outgoing default #{step.default_ref.inspect}") unless step.default
        end

        case step
        when SubProcess
          step.wire_references(definitions, executable: executable)
          @index.merge!(step.index)
        when ReceiveTask
          step.message = definitions.message_by_id(step.message_ref)
          step.invalid!("Unknown message #{step.message_ref.inspect}") unless step.message
        when Event
          wire_event(step, definitions, executable)
        end
      end
    end

    protected

    attr_reader :index

    private

    def local_step(owner, id)
      step = elements[id]
      owner.invalid!("Unknown step #{id.inspect} in scope #{self.id.inspect}") unless step.is_a?(Step)
      step
    end

    # The optional incoming/outgoing references can specify evaluation order.
    # SequenceFlow endpoints always determine membership and scope.
    def check_edges(step, edges, direction)
      return if edges.empty? || edges.first.is_a?(SequenceFlow)
      declared, actual = edges.partition { |edge| edge.is_a?(String) }
      by_id = actual.to_h { |flow| [flow.id, flow] }
      ordered = declared.map { |id| by_id.delete(id) }
      if !by_id.empty? || ordered.include?(nil)
        step.invalid!("Inconsistent #{direction} references #{declared.inspect}")
      end
      edges.replace(ordered)
    end

    def wire_event(event, definitions, executable)
      if event.is_a?(BoundaryEvent)
        host = local_step(event, event.attached_to_ref)
        unless host.is_a?(Activity) || host.is_a?(SubProcess)
          event.invalid!("Invalid boundary host #{host.id.inspect}")
        end
        event.attached_to = host
        host.attachments << event
      end

      event.event_definitions.each do |definition|
        case definition
        when MessageEventDefinition
          definition.message = definitions.message_by_id(definition.message_ref)
          event.invalid!("Unknown message #{definition.message_ref.inspect}") unless definition.message
        when SignalEventDefinition
          definition.signal = definitions.signal_by_id(definition.signal_ref)
          event.invalid!("Unknown signal #{definition.signal_ref.inspect}") unless definition.signal
        when ErrorEventDefinition
          definition.resolve_error!(definitions, event, executable: executable)
        when EscalationEventDefinition
          definition.resolve_escalation!(definitions, event, executable: executable)
        end
      end
    end

    public

    # BPMN 2.0.2 sections 10.5.2 and 10.5.3 apply at each nesting level.
    # Check on deployment so older definitions can still be restored and run.
    def validate_start_and_end_events!
      if start_events.any? && end_events.empty?
        raise InvalidDefinitionError, "Process scope #{id.inspect} has a start event but no end event"
      elsif end_events.any? && start_events.empty?
        raise InvalidDefinitionError, "Process scope #{id.inspect} has an end event but no start event"
      end
      (sub_processes + ad_hoc_sub_processes).each(&:validate_start_and_end_events!)
    end

    def execute(execution)
      start_event = if execution.start_event_id
        start_events.find { |event| event.id == execution.start_event_id }
      else
        default_start_event
      end
      raise ExecutionError.new("Process must have at least one start event.") if start_event.blank?
      execution.execute_step(start_event)
    end

  end

  class SubProcess < Process
    def propagate_unmapped_variables?
      !multi_instance? || super
    end
  end

  class AdHocSubProcess < SubProcess; end

  class CallActivity < Activity
    attr_accessor :process_id_expression

    def execute(execution)
      process_id = execution.called_process_id
      execution.wait
      process = execution.context.process_by_id(process_id) if process_id
      execution.execute_step(process.default_start_event) if process
    end

    def signal(execution) = leave(execution)

    def propagate_unmapped_variables?
      extensions[:call]&.propagate_all_child_variables == true
    end
  end
end
