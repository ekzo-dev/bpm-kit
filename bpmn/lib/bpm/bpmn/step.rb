# frozen_string_literal: true

module BPM::BPMN
  class Step < Element
    attr_accessor :start_quantity, :completion_quantity, :start_group, :io_rules
    attr_accessor :for_compensation, :compensation_handler
    attr_accessor :incoming, :outgoing, :default, :default_ref, :multi_instance
    attr_reader :attachments

    # Optional metadata is rare in the executable profile. Share empty
    # collections on ordinary steps instead of allocating them per node.
    EMPTY = [].freeze
    EMPTY_SETS = { "inputSet" => EMPTY, "outputSet" => EMPTY }.freeze
    def resource_roles = @resource_roles || EMPTY
    def data_items = @data_items || EMPTY
    def input_associations = @input_associations || EMPTY
    def output_associations = @output_associations || EMPTY
    def message_flows = @message_flows || EMPTY
    def io_sets = @io_sets || EMPTY_SETS

    def add_role(role) = (@resource_roles ||= []) << role
    def add_data_item(item) = (@data_items ||= []) << item
    def add_input(association) = (@input_associations ||= []) << association
    def add_output(association) = (@output_associations ||= []) << association
    def add_message_flow(flow) = (@message_flows ||= []) << flow
    def add_io_set(type, refs)
      @io_sets ||= { "inputSet" => [], "outputSet" => [] }
      @io_sets.fetch(type) << refs
    end

    def add_active_items(set, items)
      @active_items ||= {}.compare_by_identity
      @active_items[set] = items
    end

    attr_reader :active_io

    def initialize(**attributes)
      super
      @incoming, @outgoing, @attachments = [], [], []
      @start_quantity = @completion_quantity = 1
    end

    def resolve_resources(definitions)
      resource_roles.each do |role|
        next unless role.resource_ref
        role.resource = definitions.lookup(role.resource_ref, Resource)
        role.invalid!("Unknown resource #{role.resource_ref.inspect}") unless role.resource
        parameters = role.resource.parameters
        role.invalid!("Unknown resource parameter") unless (role.bindings.keys - parameters.keys).empty?
        missing = parameters.select { |id, param| param.required && !role.bindings.key?(id) }
        role.invalid!("Missing resource parameter #{missing.keys.first}") if missing.any?
      end
    end

    def resolve_item(ref, kind = nil)
      item = data_items.find { |entry| entry.id == ref && (!kind || entry.kind == kind) }
      item || invalid!("Unknown #{kind || 'data item'} #{ref.inspect}")
    end

    def resolve_associations(scope)
      input_associations.each do |mapping|
        mapping.sources.map! { |ref| scope.resolve_item(ref) }
        mapping.bind_target(resolve_item(mapping.target, "dataInput"))
      end
      output_associations.each do |mapping|
        mapping.sources.map! { |ref| resolve_item(ref, "dataOutput") }
        mapping.bind_target(scope.resolve_item(mapping.target))
      end
      @active_io = ActiveIO.new(self, @active_items) if @active_items
      @active_items = nil if @active_items
      multi_instance&.resolve_collection(scope)
    end

    def multi_instance? = !multi_instance.nil?
    def diverging? = outgoing.length > 1
    def converging? = incoming.length > 1

    def leave(execution)
      return if !execution.multi_instance_body? && io_sets["outputSet"].any? && !execution.select_outputs
      return execution.end(true) if execution.multi_instance_instance
      return execution.end_path if outgoing.empty?

      execution.end(false)
      route(execution)
    end

    # A retry starts after the activity and its output mappings have finished.
    def route(execution)
      flows = outgoing_flows(execution)
      if flows.empty?
        execution.wait_reason = "no_matching_sequence_flow"
        return
      end
      execution.wait_reason = nil
      execution.take_all(completion_quantity == 1 ? flows : flows * completion_quantity)
    end

    def outgoing_flows(execution)
      flows = outgoing.select { |flow| flow != default && flow.evaluate(execution) }
      flows.empty? && default ? [default] : flows
    end

    def input_mappings = extensions[:mapping]&.inputs || []
    def output_mappings = extensions[:mapping]&.outputs || []
    def input_mappings_expression = extensions[:mapping]&.input_expression
    def output_mappings_expression = extensions[:mapping]&.output_expression
    def propagate_unmapped_variables? = output_mappings_expression.nil? && output_associations.empty?
    def input_collection_expression = multi_instance&.input_expression
    def output_element_expression = multi_instance&.output_expression
  end

  class Activity < Step
    attr_accessor :operation_ref, :operation, :implementation_uri
  end

  class MultiInstance < Element
    attr_accessor :sequential, :cardinality, :owner, :completion_condition

    attr_accessor :behavior, :progress_events

    def emit_progress(body, counts, values)
      return if behavior == "One" && counts.fetch("numberOfCompletedInstances") != 1
      progress_events.each do |condition, event|
        next if condition && body.evaluate_expression(condition, variables: values) != true
        # An implicit throw has its own data inputs. Evaluate them against
        # the completed iteration without exporting the whole iteration.
        source = Execution.new(context: body.context, parent: body.parent, step: event, variables: values)
        payload = source.local_variables
        payload.merge!(counts)
        event.input_associations.each do |mapping|
          payload[mapping.target.variable_name] = mapping.value(source)
        end
        event.event_definitions.each do |definition|
          case definition
          when SignalEventDefinition
            body.throw_signal(definition.signal_name, variables: payload.deep_dup)
          when EscalationEventDefinition
            body.throw_escalation(source.evaluate_expression(definition.escalation.code_expression), variables: payload.deep_dup)
          when MessageEventDefinition
            publisher = body.context.registry.message_publisher
            unless publisher&.call(source, definition.message)
              source.throw_message(definition.message_name, variables: payload.deep_dup)
            end
          end
          return if body.ended?
        end
      end
    end

    attr_accessor :input_ref, :output_ref, :input_item, :output_item

    def resolve_collection(scope)
      return unless input_ref
      @input = Variable.new
      @input.variable_name = scope.resolve_item(input_ref).variable_name
      if output_ref
        invalid!("Missing outputDataItem") unless output_item
        @output_name = scope.resolve_item(output_ref).variable_name
        @output = Variable.new
        @output.variable_name = output_item.variable_name
      end
    end

    def sequential? = sequential
    def input_collection = extensions[:loop]&.input_collection
    def input_element = input_item&.variable_name || extensions[:loop]&.input_element
    def output_collection = @output_name || extensions[:loop]&.output_collection
    def output_element = extensions[:loop]&.output_element
    def input_expression = @input || extensions[:loop]&.input_expression
    def output_expression = @output || extensions[:loop]&.output_expression
  end

  class StandardLoop < MultiInstance
    attr_accessor :test_before, :maximum, :condition

    def sequential? = true
  end
end
