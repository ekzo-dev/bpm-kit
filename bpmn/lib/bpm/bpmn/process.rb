# frozen_string_literal: true

module BPM::BPMN
  class Process < Step
    COLLECTIONS = %i[start_events end_events intermediate_catch_events intermediate_throw_events
      boundary_events participants lane_sets artifacts tasks manual_tasks send_tasks receive_tasks user_tasks service_tasks script_tasks business_rule_tasks
      call_activities sub_processes ad_hoc_sub_processes exclusive_gateways parallel_gateways
      inclusive_gateways complex_gateways event_based_gateways sequence_flows].freeze

    attr_reader :correlation_subscriptions, :message_bindings
    attr_reader :elements, *COLLECTIONS
    attr_accessor :is_executable, :triggered_by_event, :process_type, :collaboration_ref, :collaboration

    def initialize(**attributes)
      super
      @elements = {}
      @correlation_subscriptions, @message_bindings = [], {}
      COLLECTIONS.each { |name| instance_variable_set("@#{name}", []) }
    end

    def add(element, collection)
      elements[element.id] = element
      public_send(collection) << element
    end

    def element_by_id(id) = @index[id]
    def gateway_starters
      event_based_gateways.select(&:instantiate).flat_map { |gateway| gateway.outgoing.map(&:target) }
    end

    def event_starters = start_events + gateway_starters.grep(IntermediateCatchEvent)
    def message_starters = receive_tasks.select(&:instantiate) + gateway_starters.grep(ReceiveTask)
    def default_start_event = start_events.find(&:is_none?)

    def group_starts(owner, mode, entries)
      members = entries.flat_map do |entry|
        entry.invalid!("Overlapping start groups") if entry.start_group
        count = entry.is_a?(Event) ? entry.event_definitions.size : 1
        entry.invalid!("Expected a single start trigger") if mode != "all" && count != 1
        count.times.map { |i| [entry.id, i] }
      end
      owner.invalid!("A start group needs an id and multiple triggers") unless owner.id && members.size > 1
      descriptor = { "id" => owner.id, "mode" => mode, "members" => members }
      entries.each { |entry| entry.start_group = descriptor }
    end

    def accept_start(execution, id, index, variables)
      entry = elements[id]
      group = entry&.start_group
      member = [id, index]
      if !group || group.fetch("id") != execution.start_group_id || !group.fetch("members").include?(member)
        raise ExecutionError, "Unexpected start trigger"
      end
      unless group.fetch("mode") == "conversation"
        raise ExecutionError, "Duplicate start trigger" unless execution.pending_starts&.delete(member)
      end
      execution.variables.merge!(variables)
      return if group.fetch("mode") == "all" && execution.pending_starts.any?
      execution.start_event_id = id
      if group.fetch("mode") == "each"
        execution.execute_step(entry.incoming.first.source)
      else
        execution.execute_step(entry)
      end
    end

    def wire_references(definitions, executable: is_executable)
      wire_scope(definitions, executable, nil)
    end

    protected

    def wire_scope(definitions, executable, compensated_scope)
      resolve_resources(definitions)
      if collaboration_ref
        @collaboration = definitions.lookup(collaboration_ref, Collaboration)
        invalid!("Unknown definitional collaboration") unless collaboration
        unless collaboration.participants.any? { |pool| pool.process_ref == id }
          invalid!("Definitional collaboration has no participant for this process")
        end
      end
      @index = elements.dup
      data_items.each do |item|
        item.resolve_type(definitions)
        if item.kind == "dataObjectReference"
          item.target = resolve_item(item.reference, "dataObject")
        elsif item.kind == "dataStoreReference"
          item.target = definitions.lookup(item.reference, DataItem)
          item.invalid!("Unknown store #{item.reference.inspect}") unless item.target
          if executable && !engine.registry.stores.key?(item.reference)
            item.invalid!("Unbound data store #{item.reference.inspect}")
          end
        end
      end
      lane_sets.each { |set| set.wire_references(self) }
      sequence_flows.each do |flow|
        flow.source = local_step(flow, flow.source_ref)
        flow.target = local_step(flow, flow.target_ref)
        flow.source.outgoing << flow
        flow.target.incoming << flow
      end

      elements.each_value do |step|
        next unless step.is_a?(Step)
        step.resolve_resources(definitions) unless step.is_a?(Process)
        step.data_items.each { |item| item.resolve_type(definitions) }
        step.resolve_associations(self)
        if step.is_a?(CallActivity) && step.process_id_expression.is_a?(Literal)
          step.global_task = definitions.lookup(step.process_id_expression.text, Task)
          @index[step.global_task.id] = step.global_task if step.global_task
        end
        if step.is_a?(Activity) && step.operation_ref
          step.operation = definitions.lookup(step.operation_ref, Operation)
          step.invalid!("Unknown operation #{step.operation_ref.inspect}") unless step.operation
          if step.is_a?(ServiceTask)
            binding = engine.registry.operations[step.implementation_uri] || engine.registry.operations[step.operation_ref]
            step.invalid!("Conflicting operation binding") if binding && step.implementation
            step.implementation = OperationBinding.new(binding) if binding
          end
        end
        step.multi_instance&.progress_events&.each do |_, event|
          allowed = [SignalEventDefinition, EscalationEventDefinition, MessageEventDefinition]
          unless event.event_definitions.any? && event.event_definitions.all? { |definition| allowed.include?(definition.class) }
            step.invalid!("Unsupported multi-instance progress event")
          end
          event.data_items.each { |item| item.resolve_type(definitions) }
          event.resolve_associations(self)
          wire_event(event, definitions, executable)
        end
        check_edges(step, step.incoming, :incoming)
        check_edges(step, step.outgoing, :outgoing)
        if step.default_ref
          step.default = step.outgoing.find { |flow| flow.id == step.default_ref }
          step.invalid!("Unknown outgoing default #{step.default_ref.inspect}") unless step.default
        end

        case step
        when SubProcess
          if step.triggered_by_event
            if step.incoming.any? || step.outgoing.any? || !step.start_events.one? || step.start_events.first.is_none?
              step.invalid!("An event subprocess needs one triggered start and no external sequence flows")
            end
          end
          recovery = step.triggered_by_event && step.start_events.first.event_definitions.any?(CompensateEventDefinition)
          step.wire_scope(definitions, executable, recovery ? self : nil)
          if recovery
            invalid!("Duplicate compensation handler") if compensation_handler
            self.compensation_handler = step
          end
          @index.merge!(step.index)
        when EventBasedGateway
          if step.instantiate
            step.invalid!("Event start gateway cannot have an incoming flow") if step.incoming.any?
            if step.outgoing.empty? || step.outgoing.any? { |f| !(f.target.is_a?(ReceiveTask) || f.target.is_a?(IntermediateCatchEvent)) || !f.target.incoming.one? }
              step.invalid!("Expected event start targets")
            end
            group_starts(step, "each", step.outgoing.map(&:target)) if step.parallel
          end
        when ReceiveTask, SendTask
          if step.is_a?(ReceiveTask) && step.instantiate && step.incoming.any?
            step.invalid!("An instantiating receive task cannot have incoming flows")
          end
          step.message = step.message_ref ? definitions.message_by_id(step.message_ref) : step.operation&.input
          if step.operation && step.operation.input != step.message
            step.invalid!("Operation and message do not match")
          end
          step.invalid!("Unknown message #{step.message_ref.inspect}") unless step.message
        when Event
          wire_event(step, definitions, executable, compensated_scope)
        end
      end
      wire_links if intermediate_throw_events.any? || intermediate_catch_events.any?
      wire_compensation
    end

    attr_reader :index

    private

    # A link is a jump inside one scope. Keep its adjacency separate from
    # actual sequence flows, which drive gateway token counts and XML export.
    def wire_links
      targets = intermediate_catch_events.select(&:is_link?).group_by(&:link_name)
      sources = intermediate_throw_events.select(&:is_link?).group_by(&:link_name)
      [targets, sources].each do |group|
        group.each do |name, events|
          peers = group.equal?(targets) ? sources[name] : targets[name]
          events.each do |event|
            event.invalid!("Empty link name") if name.blank?
            refs = event.link_event_definitions.first.references
            next if refs.empty?
            ids = Array(peers).map { |peer| peer.link_event_definitions.first.id }
            if (refs - ids).any? || !targets[name]&.one?
              event.invalid!("Unresolved link reference for #{name.inspect}")
            end
          end
        end
      end
      sources.each do |name, jumps|
        next unless targets[name]&.one?
        destination = targets.fetch(name).first
        destination.link_sources = jumps
        jumps.each { |jump| jump.link_destination = destination }
      end
    end

    def wire_compensation
      boundary_events.each do |event|
        if event.event_definitions.any?(CompensateEventDefinition)
          links = artifacts.grep(Association).select { |link| link.source_ref == event.id }
          event.invalid!("Expected one compensation association") unless links.one? && event.outgoing.empty?
          handler = local_step(event, links.first.target_ref)
          unless handler.for_compensation && handler.incoming.empty? && handler.outgoing.empty?
            event.invalid!("Invalid compensation handler")
          end
          host = event.attached_to
          event.invalid!("Duplicate compensation handler") if host.compensation_handler
          host.compensation_handler = handler
        elsif event.event_definitions.any?(CancelEventDefinition)
          unless event.attached_to.is_a?(Transaction) && event.cancel_activity
            event.invalid!("A cancel boundary must interrupt a transaction")
          end
        end
      end
      sub_processes.grep(Transaction).each do |transaction|
        next unless transaction.end_events.any? { |event| event.event_definitions.any?(CancelEventDefinition) }
        unless transaction.attachments.one? { |event| event.event_definitions.any?(CancelEventDefinition) }
          transaction.invalid!("A cancelling transaction requires one cancel boundary")
        end
      end
    end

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

    def wire_event(event, definitions, executable, compensated_scope = nil)
      if event.is_a?(BoundaryEvent)
        host = local_step(event, event.attached_to_ref)
        unless host.is_a?(Activity) || host.is_a?(SubProcess)
          event.invalid!("Invalid boundary host #{host.id.inspect}")
        end
        event.attached_to = host
        host.attachments << event
      end

      if event.event_definitions.size > 1
        if event.is_throwing?
          # A terminal result interrupts the throwing execution. Emit the
          # other results first, regardless of XML declaration order.
          terminal, results = event.event_definitions.partition do |definition|
            definition.is_a?(ErrorEventDefinition) || definition.is_a?(CancelEventDefinition) ||
              definition.is_a?(TerminateEventDefinition)
          end
          event.invalid!("Conflicting terminal results") if terminal.size > 1 || (terminal.any? && !event.is_a?(EndEvent))
          allowed = [MessageEventDefinition, SignalEventDefinition, EscalationEventDefinition, CompensateEventDefinition]
          event.invalid!("Unsupported combination of throw definitions") unless results.all? { |d| allowed.include?(d.class) }
          event.event_definitions = results + terminal
        end
        allowed = [MessageEventDefinition, SignalEventDefinition, TimerEventDefinition, ConditionalEventDefinition]
        if event.is_a?(BoundaryEvent) || (triggered_by_event && event.is_a?(StartEvent))
          allowed << EscalationEventDefinition
          allowed << ErrorEventDefinition unless event.parallel_multiple
        end
        if event.is_catching? && event.event_definitions.any? { |d| !allowed.include?(d.class) }
          event.invalid!("Unsupported combination of catch definitions")
        end
        if event.is_a?(StartEvent) && !triggered_by_event
          if event.event_definitions.any?(ConditionalEventDefinition)
            event.invalid!("A mixed conditional start requires an external fact source")
          end
          group_starts(event, "all", [event]) if event.parallel_multiple
        end
      end
      event.event_definitions.each do |definition|
        case definition
        when CancelEventDefinition
          unless event.is_a?(BoundaryEvent) || (event.is_a?(EndEvent) && is_a?(Transaction))
            event.invalid!("Invalid cancel event")
          end
        when CompensateEventDefinition
          unless event.is_throwing? || event.is_a?(BoundaryEvent) || (triggered_by_event && event.is_a?(StartEvent))
            event.invalid!("Unsupported compensation catch")
          end
          if (ref = definition.activity_ref)
            # A compensation event subprocess may undo the completed work
            # of its enclosing scope, but never a sibling or ancestor scope.
            target = elements[ref] || compensated_scope&.elements&.[](ref)
            valid = target.is_a?(Activity) || (target.is_a?(SubProcess) && !target.triggered_by_event)
            event.invalid!("Invalid compensation activity #{ref.inspect}") unless valid && !target.for_compensation
          end
        when MessageEventDefinition
          if definition.operation_ref
            definition.operation = definitions.lookup(definition.operation_ref, Operation)
            event.invalid!("Unknown message operation") unless definition.operation
          end
          definition.message = definition.message_ref ? definitions.message_by_id(definition.message_ref) : definition.operation&.input
          if definition.operation && ![definition.operation.input, definition.operation.output].include?(definition.message)
            event.invalid!("Incompatible operation message")
          end
          event.invalid!("Unknown message #{definition.message_ref.inspect}") unless definition.message
        when SignalEventDefinition
          definition.signal = definitions.signal_by_id(definition.signal_ref)
          event.invalid!("Unknown signal #{definition.signal_ref.inspect}") unless definition.signal
        when ErrorEventDefinition
          if event.is_a?(BoundaryEvent) && !event.cancel_activity
            event.invalid!("An error boundary must interrupt its activity")
          elsif event.is_a?(StartEvent) && !(triggered_by_event && event.interrupting)
            event.invalid!("An error start requires an interrupting event subprocess")
          end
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
      elsif end_events.any? && start_events.empty? && message_starters.empty? && gateway_starters.empty?
        raise InvalidDefinitionError, "Process scope #{id.inspect} has an end event but no start event"
      end
      (sub_processes + ad_hoc_sub_processes).each(&:validate_start_and_end_events!)
    end

    def execute(execution)
      sub_processes.select(&:triggered_by_event).each do |sub|
        next if sub == compensation_handler
        execution.execute_step(sub.start_events.first, event_scope_id: sub.id)
      end
      if execution.start_event_id
        if (group = elements[execution.start_event_id]&.start_group)
          execution.start_group_id = group.fetch("id")
          execution.pending_starts = group.fetch("members").dup unless group.fetch("mode") == "conversation"
          index = execution.start_trigger_index
          raise ExecutionError, "A parallel multiple start requires a trigger index" if group.fetch("mode") == "all" && !index
          return accept_start(execution, execution.start_event_id, index || 0, {})
        end
        gateway = event_based_gateways.find do |candidate|
          candidate.instantiate && candidate.outgoing.any? { |flow| flow.target.id == execution.start_event_id }
        end
        return execution.execute_step(gateway) if gateway
      end
      start_event = if triggered_by_event && execution.compensation_inputs
        start_events.first
      elsif execution.start_event_id
        (start_events + message_starters).find { |event| event.id == execution.start_event_id }
      else
        default_start_event
      end
      if start_event
        if start_event.is_a?(StartEvent) && !triggered_by_event
          condition = start_event.event_definitions.find { |d| d.is_a?(ConditionalEventDefinition) }
          if condition && !execution.evaluate_condition(condition.expression)
            raise ExecutionError, "Start condition is false"
          end
        end
        return execution.execute_step(start_event)
      end

      if start_events.empty? && !execution.start_event_id
        entries = elements.values.select do |element|
          element.is_a?(Step) && !element.for_compensation && element.incoming.empty? && !element.is_a?(Event) &&
            !(element.is_a?(EventBasedGateway) && element.instantiate) &&
            !(element.is_a?(ReceiveTask) && element.instantiate) &&
            !(element.is_a?(SubProcess) && element.triggered_by_event)
        end
        return execution.execute_steps(entries) if entries.any?
      end
      raise ExecutionError, "Process must have at least one start event."
    end

  end

  class SubProcess < Process
    def add_data_item(item)
      (@output_names ||= Set.new) << item.variable_name if item.kind == "dataOutput"
      super
    end

    def owns_output?(name) = @output_names&.include?(name)

    def propagate_unmapped_variables?
      !multi_instance? || super
    end
  end

  class Transaction < SubProcess; end

  # An ad-hoc scope needs a selection by the host. Merely drawing tasks in
  # the scope is not permission to execute all of them.
  class AdHocSubProcess < SubProcess
    attr_accessor :completion_condition, :sequential, :cancel_remaining

    def execute(execution) = execution.wait(reason: "ad_hoc")

    def activate(execution, id)
      task = elements[id]
      unless execution.wait_reason == "ad_hoc" && (task.is_a?(Activity) || task.is_a?(SubProcess)) &&
          task.incoming.empty? && !task.for_compensation && !(task.is_a?(SubProcess) && task.triggered_by_event)
        raise ExecutionError, "Unavailable ad-hoc activity #{id.inspect}"
      end
      if sequential && !execution.paths_finished?
        raise ExecutionError, "Another ad-hoc activity is still running"
      end
      execution.execute_step(task)
    end

    def finish_path(execution)
      if completion_condition && execution.evaluate_condition(completion_condition)
        execution.wait_reason = "closing"
      end
      if execution.wait_reason == "closing" && (cancel_remaining || execution.paths_finished?)
        leave(execution)
      end
    end

    def signal(execution)
      raise ExecutionError, "The ad-hoc completion condition is false" if completion_condition
      execution.wait_reason = "closing"
      finish_path(execution)
    end
  end

  class CallActivity < Activity
    attr_accessor :process_id_expression, :global_task

    def execute(execution)
      return execution.execute_step(global_task) if global_task
      process_id = execution.called_process_id
      execution.wait
      return if execution.context.registry.external_calls
      process = execution.context.process_by_id(process_id) if process_id
      execution.execute_step(process.default_start_event) if process
    end

    def signal(execution) = leave(execution)

    def propagate_unmapped_variables?
      global_task || extensions[:call]&.propagate_all_child_variables == true
    end
  end
end
