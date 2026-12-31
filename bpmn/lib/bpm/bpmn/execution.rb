# frozen_string_literal: true

module BPM::BPMN
  class Execution
    include Compensation
    NO_RESULT = Object.new.freeze
    private_constant :NO_RESULT

    attr_accessor :id, :status, :started_at, :ended_at, :variables, :local_variables, :tokens_in, :tokens_out, :start_event_id, :timer_expires_at, :message_names, :error_names, :escalation_names, :condition
    attr_accessor :step, :parent, :children, :context, :attached_to_id
    attr_accessor :completed_instances, :remaining_instances, :multi_instance_instance, :multi_instance_index, :multi_instance_items
    attr_accessor :resetting, :consumed_edges, :start_trigger_index, :start_group_id, :pending_starts
    attr_accessor :timer_occurrence, :event_scope_id, :trigger_index, :rearm_from
    attr_accessor :wait_reason, :event_gateway_id, :uncaught_error_code
    attr_accessor :next_throw_index
    attr_reader :event_phase
    private attr_writer :selected_input_set, :event_phase

    delegate :print, to: :printer

    def self.start(context:, process:, variables: {}, start_event_id: nil, start_trigger_index: nil, parent: nil)
      Execution.new(context: context, step: process, variables: variables, start_event_id: start_event_id, start_trigger_index: start_trigger_index, parent: parent).tap do |execution|
        context.executions.push execution
        execution.start
        execution.check_conditions
      end
    end

    def self.deserialize(json, context:)
      if json.is_a?(String)
        attributes = JSON.parse(json)
      else
        attributes = json
      end
      Execution.from_json(attributes, context: context)
    end

    # Each engine owns a value codec for snapshots.
    SERIALIZED_ATTRIBUTES = %w[variables local_variables multi_instance_items error_recovery compensation_inputs compensation_stack compensation_queue].freeze
    # Callers of older engines have to copy the entire snapshot before restore.
    PRESERVES_SNAPSHOT = true

    def self.from_json(snapshot, context:)
      snapshot = snapshot.stringify_keys if snapshot.key?(:step_id)
      step_id = snapshot["step_id"]
      step = snapshot["step_type"] == "Process" ? context.process_by_id(step_id) : context.element_by_id(step_id)
      # The codec restores a fresh value tree. Copy the other attributes here,
      # and visit each child once when building its own execution.
      raise ExecutionError, "Unknown snapshot step #{step_id.inspect}" unless step
      attributes = {}
      snapshot.each do |name, value|
        next if name == "step_id" || name == "step_type" || name == "children"

        if SERIALIZED_ATTRIBUTES.include?(name)
          attributes[name] = context.registry.codec.deserialize(value)
        else
          attributes[name] = value.deep_dup
        end
      end
      attributes[:step] = step
      attributes[:context] = context
      child_attributes = snapshot["children"]
      Execution.new(attributes).tap do |execution|
        # Older engines ran input mappings before the body had an item.
        # Do not let these stale inputs shadow the parent on the next iteration.
        if execution.multi_instance_body? && !execution.ended?
          source = step.multi_instance.input_source
          if source
            # The outer collection is mapped once. Individual inputs are
            # resolved only after a concrete iteration has been created.
            execution.local_variables.slice!(source.variable_name)
            if step.multi_instance.sequential?
              # Before collection mappings, the snapshot kept the remaining
              # source only in multi_instance_items.
              execution.local_variables[source.variable_name] ||= execution.multi_instance_items if execution.multi_instance_items
              execution.multi_instance_items = execution.local_variables[source.variable_name]
            end
          else
            execution.local_variables.clear
          end
        end
        execution.children = child_attributes.map do |ca|
          Execution.from_json(ca, context: context).tap { |child| child.parent = execution }
        end if child_attributes
        if execution.wait_reason == "join" && step.is_a?(ComplexGateway)
          # Earlier snapshots only retained the activation counts. Edges
          # that arrived during reset had a zero count at activation.
          if execution.resetting && !execution.consumed_edges
            execution.consumed_edges = execution.tokens_in.select { |id| execution.local_variables[id].to_i.positive? }
          end
          execution.track_conditions
        end
        execution.track_conditions if execution.active_inputs? || execution.wait_reason == "input_set" ||
          (execution.waiting? && execution.trigger_definition.is_a?(ConditionalEventDefinition))
        execution.track_conditions if execution.children.any?(&:conditions?)
        execution.track_inclusive_join if execution.children.any? { |c| c.wait_reason == "join" && c.step.is_a?(InclusiveGateway) }
        # A previous snapshot format derived this counter by scanning all
        # instances after each completion. Derive it once during restore.
        if execution.multi_instance_body? && !execution.ended? && execution.remaining_instances.nil?
          total = execution.multi_instance_items&.size || execution.children.size
          execution.remaining_instances = total - execution.children.count(&:ended?)
        end
      end
    end

    def gen_uid
      rand(36**8).to_s(36)
    end

    def initialize(attributes={})
      attributes.each do |k, v|
        send("#{k}=", v)
      end
      @id ||= gen_uid
      @status ||= "activated"
      @variables = @variables&.with_indifferent_access || {}.with_indifferent_access
      # Input-mapped variables — local to this scope, never propagated up.
      @local_variables = @local_variables&.with_indifferent_access || {}.with_indifferent_access
      @timer_expires_at = Time.iso8601(@timer_expires_at) if @timer_expires_at.is_a?(String)
      @tokens_in ||= []
      @tokens_out ||= []
      @message_names ||= []
      @error_names ||= []
      @escalation_names ||= []
      @children ||= []
    end

    def started?
      started_at.present?
    end

    def ended?
      ended_at.present?
    end

    def activated?
      status == "activated"
    end

    def waiting?
      status == "waiting"
    end

    def completed?
      status == "completed"
    end

    def terminated?
      status == "terminated"
    end

    # The host looks up the active instance by definition, group and correlation key.
    def accept_start(event_id, index: 0, variables: {})
      raise ExecutionError, "No active start group" if ended? || event_phase || !start_group_id
      step.accept_start(self, event_id, index, variables)
      check_conditions
      self
    end

    def execute_steps(steps)
      @pending_entries = steps.map(&:id) if steps.size > 1
      steps.each_with_index do |step, index|
        break if ended? || event_phase
        @starting_paths = index + 1 < steps.size
        @pending_entries&.shift
        execute_step(step)
      end
    ensure
      @pending_entries = nil
      @starting_paths = false
    end

    def paths_finished?
      # An interrupt also cancels branches that have yet to be visited in
      # the current fork. The handler itself may finish synchronously.
      return children.all?(&:ended?) if event_phase && event_phase != "Completing"
      !@starting_paths && pending_starts.blank? && children.all?(&:path_ended?)
    end

    # §13.5.4. Keep these BPMN phases separate from the host's execution
    # status. The parent stays live until all its running handlers finish.
    def interrupt_for_event(trigger)
      error = if trigger.children.empty?
        trigger.step.is_error?
      else
        trigger.children.any? { |child| child.completed? && child.trigger_definition.is_a?(ErrorEventDefinition) }
      end
      @event_phase = error ? "Failing" : "Terminating"
      @pending_starts = nil
      children.each { |child| child.terminate unless child == trigger || child.ended? }
    end

    def check_event_completion
      return if event_phase || @starting_paths || pending_starts.present?
      return unless step.is_a?(Process) && step.sub_processes.any?(&:triggered_by_event)
      return unless children.all? { |child| child.path_ended? || child.running_event_handler? }

      @event_phase = "Completing"
      children.each { |child| child.terminate if child.event_scope_id && !child.ended? }
    end
    protected :check_event_completion

    def running_event_handler? = step.is_a?(SubProcess) && step.triggered_by_event && !ended?
    protected :running_event_handler?

    def execute_step(step, attached_to: nil, sequence_flow: nil, event_gateway_id: nil, **options)
      if sequence_flow && step.start_quantity > 1
        pending = children.find { |node| node.step.equal?(step) && node.wait_reason == "quantity" }
        if pending
          pending.tokens_in << sequence_flow.id
          pending.start if pending.tokens_in.size == step.start_quantity
          return pending
        end
      end
      # Only synchronizing gateways consume multiple arrivals. Queue excess
      # tokens on distinct visits so a join consumes at most one per edge.
      if sequence_flow && step.is_a?(Gateway) && step.synchronizing?
        join = children.find do |child|
          child.step.equal?(step) && (child.wait_reason == "join" ||
            (step.is_a?(ComplexGateway) && child.wait_reason == "no_matching_sequence_flow")) &&
            !child.tokens_in.include?(sequence_flow.id)
        end
        if join
          join.tokens_in << sequence_flow.id
          join.continue if join.wait_reason == "join"
          return join
        end
      end

      child = Execution.new(context: context, step: step, parent: self,
        attached_to_id: attached_to&.id, event_gateway_id: event_gateway_id, **options)
      children << child
      child.tokens_in << sequence_flow.id if sequence_flow
      if sequence_flow && step.start_quantity > 1
        child.wait_reason = "quantity"
      else
        child.start
      end
      child
    end

    def start
      @wait_reason = nil
      unless trigger_index || map_input_variables
        @status = "ready"
        @wait_reason = "input_set"
        track_conditions
        return
      end
      @status = "started"
      @started_at = Time.current
      context.notify_listener(:execution_started, execution: self)
      # The loop body owns the boundary events. Each iteration shares its
      # step, but an interrupting boundary must terminate the whole body.
      if parent && !multi_instance_instance
        step.attachments.each do |attachment|
          next if attachment.event_definitions.any?(CompensateEventDefinition)
          parent.execute_step(attachment, attached_to: self)
        end
      end
      if multi_instance_body?
        start_multi_instance
      else
        continue
      end
    end

    def continue
      return step.route(self) if completed? && wait_reason == "no_matching_sequence_flow"
      return step.leave(self) if wait_reason == "output_set"
      return start if wait_reason == "input_set"
      step.execute(self)
    end

    def retry_transition(values)
      case wait_reason
      when "input_set"
        (parent || self).variables.merge!(values)
      when "output_set", "no_matching_sequence_flow"
        variables.merge!(values)
        parent.variables.merge!(values) if completed? && parent
      else
        raise ExecutionError, "Not a blocked transition"
      end
      continue
    end

    def select_outputs
      candidates = step.io_rules ? step.io_rules.fetch(@selected_input_set) : step.io_sets["outputSet"]
      aggregate = step.multi_instance.output_target if multi_instance_instance
      @output_set = candidates.find { |group| group.available?(variables, aggregate) }
      if @output_set
        @output_set.items.each do |item|
          next if item == aggregate
          key = item.variable_name
          variables[key] = item.convert(variables[key]) if variables.key?(key)
        end
        @wait_reason = nil
        return true
      end
      check_event_completion
      @status = "completing"
      @wait_reason = "output_set"
      false
    end

    # --- Multi-instance --------------------------------------------------------

    # This execution is the multi-instance "body" — it spawns and tracks the
    # per-item instances rather than running the step itself.
    def multi_instance_body?
      step.respond_to?(:multi_instance?) && step.multi_instance? && !multi_instance_instance
    end

    def multi_instance_instances
      children.select(&:multi_instance_instance)
    end

    def start_multi_instance
      if step.multi_instance.is_a?(StandardLoop)
        @remaining_instances = step.multi_instance.maximum || context.registry.max_instances
        return step.leave(self) if @remaining_instances.zero? || (step.multi_instance.test_before && !loop_continues?(0))
        return start_sequential(0)
      elsif step.multi_instance.cardinality
        count = evaluate_expression(step.multi_instance.cardinality)
        raise ExecutionError, "Invalid loop cardinality" unless count.is_a?(Integer) && count >= 0
      else
        items = Array.wrap(evaluate_expression(step.input_collection_expression))
        count = items.size
      end
      if count > context.registry.max_instances
        raise ExecutionError, "Loop #{step.id.inspect} exceeds the limit of #{context.registry.max_instances} instances"
      end
      @remaining_instances = count
      collection = step.multi_instance.output_collection
      variables[collection] = [] if collection.present?

      if count.zero?
        step.leave(self)
      elsif step.multi_instance.sequential?
        @multi_instance_items = items
        start_sequential(0)
      else
        # A subprocess can reach its end synchronously. Its body must already
        # know about the other instances before the first one can finish.
        count.times { |index| build_multi_instance(items&.[](index), index) }
        children.each { |instance| instance.start unless instance.ended? }
      end
    end

    def build_multi_instance(item, index)
      instance = Execution.new(context: context, step: step, parent: self, multi_instance_instance: true, multi_instance_index: index)
      # The loop's input element is a LOCAL variable of the instance (like an input
      # mapping) — visible to the instance, not propagated up.
      item = step.multi_instance.input_item.convert(item) if step.multi_instance.input_item
      instance.local_variables[step.multi_instance.input_element] = item if step.multi_instance.input_element.present?
      children.push(instance)
      instance
    end

    # Called (via has_ended) when one of the body's instances completes.
    def advance_multi_instance(instance)
      collect_output(instance) if step.multi_instance.output_collection.present?
      @remaining_instances -= 1
      if step.multi_instance.is_a?(StandardLoop)
        loop = step.multi_instance
        count = instance.multi_instance_index + 1
        return step.leave(self) if (loop.maximum && count >= loop.maximum) || !loop_continues?(count)
        raise ExecutionError, "Loop #{step.id.inspect} exceeded the instance limit" if count >= context.registry.max_instances
      elsif step.multi_instance.completion_condition || step.multi_instance.progress_events&.any?
        # Reconstruct the counter once for snapshots from older engines.
        completed = @completed_instances = @completed_instances ? @completed_instances + 1 : children.count(&:completed?)
        active = step.multi_instance.sequential? ? 0 : @remaining_instances
        counts = { "numberOfInstances" => completed + @remaining_instances,
          "numberOfActiveInstances" => active, "numberOfCompletedInstances" => completed }
        values = instance.scope_variables.merge(counts).merge(
          "nrOfInstances" => completed + @remaining_instances,
          "nrOfActiveInstances" => active, "nrOfCompletedInstances" => completed)
        step.multi_instance.emit_progress(self, counts, values)
        return if ended?
        if step.multi_instance.completion_condition && evaluate_expression(step.multi_instance.completion_condition, variables: values) == true
          # §13.3.7. Early completion does not register compensation
          # for the entire partial group, even in a sequential loop.
          @incomplete_iterations = @remaining_instances.positive?
          # Keep slots for canceled or never-started items in the final output.
          if step.multi_instance.output_collection.present?
            output = variables.fetch(step.multi_instance.output_collection)
            output.fill(nil, output.size...(completed + @remaining_instances))
          end
          children.each { |child| child.terminate unless child.ended? }
          @remaining_instances = 0
        end
      end
      if @remaining_instances.zero?
        step.leave(self)
      elsif step.multi_instance.sequential? && !@starting_sequential
        start_sequential(instance.multi_instance_index + 1)
      end
    end

    def loop_continues?(count)
      condition = step.multi_instance.condition
      !condition || evaluate_expression(condition, variables: scope_variables.merge("loopCounter" => count)) == true
    end

    # A subprocess can complete inside start, re-entering advance_multi_instance.
    # Run the next iteration here to keep stack depth independent of loop size.
    def start_sequential(index)
      @starting_sequential = true
      while !ended? && @remaining_instances.positive?
        instance = build_multi_instance(@multi_instance_items&.[](index), index)
        instance.start
        break unless instance.ended?
        index += 1
      end
    ensure
      @starting_sequential = false
    end

    # Read each output before another iteration can change its inputs. Keep
    # the original positions even when parallel work finishes out of order.
    def collect_output(instance)
      collection = step.multi_instance.output_collection
      if variables.key?(collection)
        value = instance.evaluate_expression(step.output_element_expression)
        value = step.multi_instance.output_item.convert(value) if step.multi_instance.output_item
        variables[collection][instance.multi_instance_index] = value
      else
        # Older snapshots deferred the whole collection until the last item.
        variables[collection] = multi_instance_instances.map do |item|
          item.evaluate_expression(step.output_element_expression) if item.ended?
        end
      end
    end

    def iteration_variable?(name)
      multi_instance_instance && (name == "loopCounter" || name == step.output_element_expression&.variable_name)
    end

    def wait(reason: nil)
      track_conditions if trigger_definition.is_a?(ConditionalEventDefinition) || (reason == "join" && step.is_a?(ComplexGateway))
      @wait_reason = reason
      @status = "waiting"
      context.notify_listener(:execution_waited, execution: self)
    end

    def terminate
      @status = "terminated"
      self.end
    end

    def end(notify_parent = false)
      @wait_reason = nil
      @event_phase = nil
      @status = "completed" unless status == "terminated"
      register_compensation if step.compensation_handler || compensation_stack
      propagate_variables unless terminated?
      @ended_at = Time.current
      context.notify_listener(:execution_ended, execution: self)
      children.each { |child| child.terminate unless child.ended? }
      if parent && !multi_instance_instance && step.attachments.any?
        parent.children.each { |child| child.terminate if child.attached_to_id == id && !child.ended? && !child.firing? }
      end
      parent.has_ended(self) if parent && notify_parent
    end

    # A normal or implicit end consumes one path. A fork may still have siblings to
    # start even when every child currently in the scope has already ended.
    def end_path
      self.end
      return unless parent && !parent.ended?
      if parent.step.is_a?(AdHocSubProcess)
        parent.step.finish_path(parent)
      elsif parent.paths_finished?
        parent.has_ended(self)
      else
        parent.check_event_completion
        parent.reconsider_joins
      end
    end

    def path_ended?
      event_scope_id || (ended? && !wait_reason && !@pending_outgoing)
    end

    def take_all(sequence_flows)
      @pending_flows = sequence_flows.map(&:id) if sequence_flows.size > 1
      sequence_flows.each_with_index do |sequence_flow, index|
        break if parent.ended? || parent.event_phase
        @pending_outgoing = index + 1 < sequence_flows.size
        @pending_flows&.shift
        take(sequence_flow)
      end
    ensure
      @pending_flows = nil
      @pending_outgoing = false
    end

    def take(sequence_flow)
      to_step = sequence_flow.target
      tokens_out.push sequence_flow.id
      tokens_out.uniq! if step.completion_quantity == 1
      context.notify_listener(:flow_taken, execution: self, sequence_flow: sequence_flow)
      gateway_id = id if step.is_a?(EventBasedGateway)
      parent.execute_step(to_step, sequence_flow: sequence_flow, event_gateway_id: gateway_id)
      parent.reconsider_joins
    end

    def signal(result = NO_RESULT)
      raise ExecutionError.new("Cannot signal a step execution that has ended.") if ended?
      if trigger_index
        parent.condition = condition if trigger_definition.is_a?(ConditionalEventDefinition)
        self.end
        parent.variables.merge!(result_to_variables(result)) unless result.equal?(NO_RESULT)
        if !step.parallel_multiple || parent.children.all?(&:ended?)
          parent.signal
        end
        return
      end
      @firing = true
      @variables.merge!(result_to_variables(result)) unless result.equal?(NO_RESULT)
      # For snapshots created before event_gateway_id, the incoming flow
      # still identifies the gateway that opened the waiting catches.
      event_flow = step.incoming.find { |flow| flow.source.is_a?(EventBasedGateway) && tokens_in.include?(flow.id) }
      event_flow.source.cancel_waiting_events(self) if event_flow
      step.signal(self)
      root = self
      root = root.parent while root.parent
      root.check_conditions
    end

    def firing? = @firing

    def catch_message
      return step.message if step.is_a?(ReceiveTask)
      trigger_definition.message if trigger_definition.is_a?(MessageEventDefinition)
    end

    def resource_assignments
      step.resource_roles.map { |role| [role.kind, role.resolve(self)] }
    end

    def correlation_key(message, outgoing: false)
      scope = self
      scope = scope.parent while scope.parent
      paths = outgoing ? message.paths : scope.step.message_bindings[message.id]
      return unless paths
      values = paths.map { |expression| evaluate_expression(expression) }
      if values.any? { |value| value.nil? || value.is_a?(Array) || value.is_a?(Hash) }
        raise ExecutionError, "Missing or non-scalar correlation property"
      end
      values.length == 1 ? values.first.to_s : JSON.generate(values)
    end

    def trigger_definition
      step.event_definitions[trigger_index || 0] if step.is_a?(Event)
    end

    # Evaluate conditions at a stable point after a variable write. Re-arm
    # non-interrupting conditions on the next false-to-true transition.
    def active_inputs? = step.active_io && @selected_input_set && !step.active_io.inputs.fetch(@selected_input_set).empty?

    def conditions? = @conditions

    def track_conditions
      return if @conditions
      @conditions = true
      parent&.track_conditions
    end

    def check_conditions
      return if !conditions? || ended? || @checking_conditions
      begin
        @checking_conditions = true
        context.registry.max_instances.times do
          match = ready_condition
          return unless match
          case match.wait_reason
          when "input_set" then match.start
          when "join"
            match.step.leave(match)
            match.parent.reconsider_joins
          else
            match.condition = true
            match.signal
          end
        end
        raise ExecutionError, "Conditional events did not settle"
      ensure
        @checking_conditions = false
      end
    end

    def ready_condition
      return if !conditions? || ended?
      return self if wait_reason == "input_set" && (@ready_inputs = input_selection)
      return self if wait_reason == "join" && step.is_a?(ComplexGateway) && step.is_enabled?(self)
      if active_inputs?
        local_variables.merge!(step.active_io.input_values(self, @selected_input_set, parent.scope_variables))
      end
      if waiting? && trigger_definition.is_a?(ConditionalEventDefinition)
        ready = evaluate_condition(trigger_definition.expression)
        return self if ready && !condition
        self.condition = ready
      end
      children.each do |child|
        match = child.ready_condition
        return match if match
      end
      nil
    end

    def throw_message(message_name, variables: {})
      # An event throws in its enclosing scope. Direct calls on a process or
      # subprocess execution already address that scope.
      scope = step.is_a?(BPM::BPMN::Event) && step.is_throwing? ? parent : self
      scope.children.each do |child|
        next if child.ended?
        candidates = child.step.is_a?(Event) && !child.waiting? ? child.waiting_children : [child]
        match = candidates.find { |node| node.waiting? && node.catch_message&.name == message_name }
        next unless match
        match.signal(variables)
        break
      end
      context.notify_listener(:message_thrown, execution: self, message_name: message_name)
    end

    # A signal is a 1:N broadcast across all instances, so (unlike throw_message)
    # this does NOT signal locally — it only notifies the host runtime, which
    # delivers it to every waiting catcher.
    def throw_signal(signal_name, variables: {})
      context.notify_listener(:signal_thrown, execution: self, signal_name: signal_name, variables: variables)
    end

    # Throw on the failing execution, so a parallel sibling cannot catch its
    # error. Return the selected execution, or nil for an unhandled error.
    def throw_error(error_code, variables: {})
      boundary = catching_boundary(error_code, ErrorEventDefinition, &:error_code)
      context.notify_listener(:error_thrown, execution: self, error_code: error_code)
      return self if compensate_error(boundary, error_code, variables)

      boundary&.signal(variables)
      boundary
    end

    # BPMN error ends escape the entire process if no enclosing handler
    # accepts the code. A host running the caller in another instance can
    # resume the call as an error using the saved code.
    def propagate_error(code)
      return if throw_error(code)

      root = self
      root = root.parent while root.parent
      root.uncaught_error_code = code
      root.terminate
    end

    def throw_escalation(escalation_code, variables: {})
      boundary = catching_boundary(escalation_code, EscalationEventDefinition, &:escalation_code)
      boundary&.signal(variables)
      if !boundary && context.registry.external_calls && context.external_escalation_handler&.call(escalation_code) == :interrupt
        root = self
        root = root.parent while root.parent
        root.terminate
      end
      context.notify_listener(:escalation_thrown, execution: self, escalation_code: escalation_code)
      boundary
    end

    def timer_expired?
      waiting? && timer_expires_at.present? && Time.current >= timer_expires_at
    end

    def check_expired_timers
      if timer_expired?
        signal
      else
        children.dup.each { |child| child.check_expired_timers }
      end
    end

    def next_timer_expires_at
      times = []
      times << timer_expires_at if waiting? && timer_expires_at
      children.each { |child| child_time = child.next_timer_expires_at; times << child_time if child_time }
      times.min
    end

    def write_output(name, value)
      assign_parent_variable(name, value)
    end

    def evaluate_condition(condition)
      evaluate_expression(condition) == true
    end

    # Variables visible in this execution's scope: the merge of all ancestor
    # scopes down to this one, with closer (inner) scopes shadowing farther
    # (outer) ones. This gives proper downward visibility — a variable created in
    # an outer scope is visible in nested scopes (sub-processes, multi-instance
    # instances), matching Zeebe.
    def scope_variables
      base = parent ? parent.scope_variables : {}.with_indifferent_access
      base.merge!(compensation_inputs) if compensation_inputs
      if multi_instance_instance
        # Derive engine locals even for restored instances. Keep them out
        # of the explicit inputs handed to forms and connectors.
        output = step.output_element_expression&.variable_name
        base[output] = nil if output
        base["loopCounter"] = multi_instance_index + 1
      end
      # Visible to expressions: ancestors, then this scope's input-mapped locals,
      # then its result variables (closer/newer shadows). Only `variables`
      # propagates up on completion; `local_variables` stays local.
      # A child may start synchronously before the next condition scan.
      active = step.active_io.input_values(self, @selected_input_set, base) if active_inputs? && !ended?
      base.merge!(local_variables)
      base.merge!(active) if active
      base.merge!(variables)
    end

    # A dynamic call target belongs to this execution. The engine and the
    # host resolving an external call must see the same result.
    def called_process_id
      return @called_process_id if defined?(@called_process_id)
      @called_process_id = evaluate_expression(step.process_id_expression)
    end

    # Raw expressions supplied by the host use the profile's default language.
    def evaluate_expression(expression, variables: scope_variables, staged: nil)
      if expression.is_a?(String)
        provider = context.engine.language
        expression = provider.compile(expression, element: step, attribute: nil)
      end
      return expression.evaluate(variables, execution: self, staged: staged) if expression.is_a?(XPathBindings::Program)
      expression&.evaluate(variables)
    end

    def run_automated_tasks
      waiting_automated_tasks.each { |child| child.run }
    end

    def run
      return unless step.is_automated?

      result = step.run(self)
      signal(result)
    end

    def call(process)
      execute_step(process, attached_to: self)
    end

    #
    # Called by the child step executors when they have ended
    #
    def has_ended(child)
      return advance_compensation if compensation_queue
      return advance_multi_instance(child) if multi_instance_body?
      # A multi-instance instance completes inward: it notifies its body and does
      # not take the activity's outgoing flows (the body owns those).
      return step.leave(self) if multi_instance_instance

      if step.is_a?(BPM::BPMN::SubProcess) || step.is_a?(BPM::BPMN::CallActivity)
        step.leave(self)
      else
        self.end(true)
      end
    end

    def attached_to
      @attached_to ||= parent.children.find { |child| child.id == attached_to_id } if parent && attached_to_id
    end

    def child_by_step_id(id)
      children.reverse_each.find { |child| child.step.id == id }
    end

    def children_by_step_id(id)
      children.select { |child| child.step.id == id }
    end

    def waiting_children
      children.filter { |child| child.waiting? }
    end

    def waiting_tasks
      waiting_children.select { |child| child.step.is_a?(BPM::BPMN::Task) }
    end

    def waiting_automated_tasks
      waiting_tasks.select { |child| child.step.is_automated? }
    end

    # An OR join looks only at live tokens in its own scope, including
    # branches of a synchronous fork that have not yet been visited.
    def tokens
      positions = @pending_entries ? @pending_entries.dup : []
      # The remaining message catches of an instantiating parallel gateway
      # belong to this instance even before the next delivery.
      pending_starts&.each do |id, _|
        entry = step.elements[id]
        positions << entry.incoming.first.id if entry.start_group.fetch("mode") == "each"
      end
      children.each do |child|
        positions.concat(child.pending_flows)
        # A completed activity with a failed routing decision still owns
        # its token until the host resolves the incident.
        next if child.ended? && !child.wait_reason
        next if child.attached_to_id || child.event_scope_id
        if child.tokens_in.empty?
          positions << child.step.id
        else
          positions.concat(child.tokens_in)
        end
      end
      positions.uniq
    end

    def pending_flows = @pending_flows || []

    def reconsider_joins
      return if ended? || @checking_joins || !@inclusive_waiters

      begin
        @checking_joins = true
        loop do
          waiters = children.select { |c| c.wait_reason == "join" && c.step.is_a?(InclusiveGateway) }
          @inclusive_waiters = waiters.any?
          ready = waiters.find { |c| c.step.is_enabled?(c) }
          break unless ready
          ready.continue
        end
      ensure
        @checking_joins = false
      end
    end

    def track_inclusive_join
      @inclusive_waiters = true
    end

    def serialize(...)
      to_json(...)
    end

    def serialized_loop_items
      return unless multi_instance_items
      source = step.multi_instance.input_source
      return if source && local_variables.key?(source.variable_name)

      context.registry.codec.serialize(multi_instance_items)
    end
    private :serialized_loop_items

    def as_json(_options = {})
      {
        id: id,
        step_id: step&.id,
        step_type: step&.class&.name&.demodulize,
        attached_to_id: attached_to_id,
        event_gateway_id: event_gateway_id,
        status: status,
        wait_reason: wait_reason,
        selected_input_set: @selected_input_set,
        uncaught_error_code: uncaught_error_code,
        started_at: started_at,
        ended_at: ended_at,
        variables: context.registry.codec.serialize(variables),
        local_variables: context.registry.codec.serialize(local_variables),
        tokens_in: tokens_in,
        tokens_out: tokens_out,
        message_names: message_names,
        error_names: error_names,
        escalation_names: escalation_names,
        timer_expires_at: timer_expires_at,
        timer_occurrence: timer_occurrence,
        compensation_inputs: compensation_inputs && context.registry.codec.serialize(compensation_inputs),
        compensation_stack: compensation_stack && context.registry.codec.serialize(compensation_stack),
        compensation_queue: compensation_queue && context.registry.codec.serialize(compensation_queue),
        cancel_transaction: cancel_transaction,
        error_recovery: error_recovery && context.registry.codec.serialize(error_recovery),
        resetting: resetting,
        start_group_id: start_group_id,
        pending_starts: pending_starts,
        event_scope_id: event_scope_id,
        trigger_index: trigger_index,
        condition: condition,
        multi_instance_instance: multi_instance_instance,
        multi_instance_index: multi_instance_index,
        completed_instances: completed_instances,
        remaining_instances: remaining_instances,
        multi_instance_items: serialized_loop_items,
        children: children.map { |child| child.as_json },
      }.transform_values(&:presence).compact.tap do |snapshot|
        snapshot[:event_phase] = event_phase if event_phase
        snapshot[:consumed_edges] = consumed_edges if consumed_edges && !ended?
        snapshot[:next_throw_index] = next_throw_index if next_throw_index
        # An empty queue means the final handler is still running.
        snapshot[:compensation_queue] = [] if compensation_queue&.empty?
      end
    end

    def inspect
      parts = ["#<Execution @id=#{id.inspect}"]
      parts << "@step_type=#{step&.class&.name&.demodulize}" if step
      parts << "@step_id=#{step.id.inspect}" if step
      parts << "@status=#{status.inspect}" if status
      parts << "@started_at=#{started_at.inspect}" if started_at
      parts << "@ended_at=#{ended_at.inspect}" if ended_at
      parts << "@attached_to_id=#{attached_to_id.inspect}" if attached_to_id
      parts << "@variables=#{variables.inspect}" if variables.present?
      # parts << "@tokens_in=#{tokens_in.inspect}" if tokens_in.present?
      # parts << "@tokens_out=#{tokens_out.inspect}" if tokens_out.present?
      parts << "@message_names=#{message_names.inspect}" if message_names.present?
      parts << "@error_names=#{error_names.inspect}" if error_names.present?
      parts << "@escalation_names=#{escalation_names.inspect}" if escalation_names.present?
      parts << "@timer_expires_at=#{timer_expires_at.inspect}" if timer_expires_at
      parts << "@condition=#{condition.inspect}" if condition
      parts << "@children=#{children.inspect}" if children.present?
      parts.join(" ") + ">"
    end

    private

    def catching_boundary(code, definition_type)
      return if ended?

      host = self
      unless parent
        # A caller addressing the root can only identify a task implicitly
        # when there is a single waiting activity.
        active = waiting_children.reject { |child| child.step.is_a?(BoundaryEvent) }
        return unless active.one?
        host = active.first
      end

      while (scope = host.parent)
        # Select a still armed trigger, including individual members of
        # multiple catches. A specific local match precedes a catch-all.
        [:boundary, :event_scope].each do |kind|
          catch_all = nil
          scope.children.each do |watcher|
            next if watcher.ended?
            if kind == :boundary
              next unless watcher.attached_to_id == host.id && watcher.step.is_a?(BoundaryEvent)
            else
              next unless watcher.event_scope_id
            end
            candidates = watcher.waiting? ? [watcher] : watcher.waiting_children
            candidates.each do |child|
              definition = child.trigger_definition
              next unless definition.is_a?(definition_type)
              if definition.catch_all?
                catch_all ||= child
              elsif yield(definition) == code
                return child
              end
            end
          end
          return catch_all if catch_all
        end
        host = scope
      end
    end

    def input_selection
      return step.multi_instance.collection_inputs(self) if multi_instance_body?
      # Test availability before touching a store or evaluating a
      # transformation. Only the first available group supplies inputs.
      visible = scope_variables
      mappings = {}
      step.input_associations.each do |association|
        next if multi_instance_instance && association == step.multi_instance.input_mapping
        mappings[association.target] ||= association
      end
      step.io_sets["inputSet"].each_with_index do |group, index|
        available = group.items.select do |item|
          mapping = mappings[item]
          if local_variables.key?(item.variable_name)
            true
          elsif mapping
            mapping.sources.all? { |source| source.available?(self) }
          else
            visible.key?(item.variable_name)
          end
        end
        next unless (group.required - available).empty?
        @selected_input_set = index if step.io_rules || step.active_io
        # Do not copy the full collection into every child snapshot.
        available.delete(step.multi_instance.input_source) if multi_instance_instance
        return available.to_h do |item|
          key = item.variable_name
          value = local_variables.fetch(key) do
            mapping = mappings[item]
            mapping ? mapping.value(self) : item.convert(visible[key])
          end
          [key, value]
        end.with_indifferent_access
      end
      nil
    end

    def map_input_variables
      if multi_instance_body?
        return true unless step.multi_instance.input_source

        values = @ready_inputs || input_selection
        @ready_inputs = nil
        local_variables.merge!(values) if values
        return !values.nil?
      end
      if step.active_io || step.io_rules || step.io_sets["inputSet"].any? { |group| group.items.any? }
        selected = @ready_inputs || input_selection
        @ready_inputs = nil
        return false unless selected
        local_variables.merge!(selected)
        track_conditions if active_inputs?
      else
        step.input_associations.each do |association|
          next if multi_instance_instance && association == step.multi_instance.input_mapping
          local_variables[association.target.variable_name] = association.value(self)
        end
      end
      expression = step&.input_mappings_expression
      return true unless expression

      # Input mappings create local variables visible to this activity
      # and its children. They never propagate to the parent.
      mapped = evaluate_expression(expression)
      local_variables.deep_merge!(mapped) if mapped.is_a?(Hash)
      true
    end

    def propagate_variables
      return unless parent && !trigger_index

      # The body owns only the collection. Its inner activities have
      # already evaluated their mappings once each.
      if multi_instance_body?
        collection = step.multi_instance.output_collection
        step.multi_instance.publish_collection(self, variables[collection]) if collection.present? && completed?
        return
      end

      if step.nil? || step.propagate_unmapped_variables?
        variables.each_pair do |name, value|
          next if step.is_a?(SubProcess) && step.owns_output?(name)
          write_output(name, value) unless local_variable?(name)
        end
      end

      step.output_associations.each do |association|
        next if multi_instance_instance && step.multi_instance.output_mappings&.include?(association)
        if @output_set && (step.io_rules || @output_set.items.any?)
          next unless association.sources.all? { |item| @output_set.items.include?(item) && variables.key?(item.variable_name) }
        end
        if multi_instance_instance && association.target == step.multi_instance.output_item
          variables[association.target.variable_name] = association.value(self)
        else
          association.target.write(self, association.value(self))
        end
      end
      return unless step&.output_mappings_expression

      mapped = evaluate_expression(step.output_mappings_expression)
      return unless mapped.is_a?(Hash)

      mapped.each_pair do |name, value|
        if multi_instance_instance && local_variable?(name)
          variables.deep_merge!(name => value)
        else
          assign_parent_variable(name, value, merge: true)
        end
      end
    end

    def local_variable?(name)
      local_variables.key?(name) || iteration_variable?(name)
    end

    # A child writes through embedded subprocesses until a scope owns the name.
    # An iteration exports directly to the scope enclosing the loop.
    def assign_parent_variable(name, value, merge: false)
      scope = multi_instance_instance ? parent.parent : parent
      while scope.step.is_a?(SubProcess) && scope.parent
        if scope.step.owns_output?(name) && !scope.multi_instance_body?
          return scope.receive_output(name, value, merge)
        end
        break if scope.variables.key?(name) || scope.iteration_variable?(name)
        if scope.local_variables.key?(name)
          destination = scope.local_variables
          break
        end
        scope = scope.parent
      end
      destination ||= scope.variables
      merge ? destination.deep_merge!(name => value) : destination[name] = value
    end

    # Store every declared output in its owning scope. Only an explicit
    # whileExecutingOutputRefs member may publish before completion.
    def receive_output(name, value, merge)
      merge ? variables.deep_merge!(name => value) : variables[name] = value
      return unless step.active_io && @selected_input_set

      links = step.active_io.outputs.fetch(@selected_input_set)[name]
      links&.each do |link|
        next unless link.sources.all? { |item| variables.key?(item.variable_name) }
        link.target.write(self, link.value(self))
      end
    end
    protected :receive_output

    def result_to_variables(result)
      if step.respond_to?(:result_variable) && step.result_variable
        { step.result_variable => result }
      elsif result.is_a?(Hash)
        result
      elsif result.present?
        { step.id.underscore => result }
      else
        {}
      end
    end

    def printer
      @printer ||= ExecutionPrinter.new(self)
    end
  end

  class ExecutionError < StandardError
    attr_reader :execution

    def initialize(msg, execution: nil)
      @execution = execution
      super(msg)
    end
  end

  class ExecutionPrinter
    attr_accessor :execution

    def initialize(execution)
      @execution = execution
    end

    def print
      puts
      puts "#{execution.step.id} #{execution.status} * #{execution.tokens.join(', ')}"
      print_variables unless execution.variables.empty?
      print_children
      puts
    end

    def print_children
      puts
      execution.children.each_with_index do |child, index|
        print_child(child, index)
      end
    end

    def print_child(child, index)
      vars = child.variables.empty? ? "" : JSON.pretty_generate(child.variables, { indent: "", object_nl: " " })
      name = child.step.name.present? ? " <#{child.step.name}>" : ""

      str = "#{index} #{child.step.class.name.demodulize} #{child.step.id}#{name}: #{child.status} #{vars}".strip
      str = "#{str} * in: #{child.tokens_in.join(', ')}" if child.tokens_in.present?
      str = "#{str} * out: #{child.tokens_out.join(', ')}" if child.tokens_out.present?
      puts str

      child.children.each_with_index do |grandchild, grandindex|
        print_child(grandchild, "#{index}.#{grandindex}")
      end
    end

    def print_variables
      puts
      puts JSON.pretty_generate(execution.variables)
    end
  end
end
