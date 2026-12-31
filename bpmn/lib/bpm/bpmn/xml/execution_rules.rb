# frozen_string_literal: true

module BPM::BPMN
  module XML
    # Constraints that need the wired graph, beyond BPMN20.xsd. Check
    # newly compiled models without invalidating older runtime snapshots.
    module ExecutionRules
      module_function

      def check(scope)
        check_links(scope) if scope.intermediate_throw_events.any? || scope.intermediate_catch_events.any?
        scope.elements.each_value do |step|
          case step
          when Gateway then check_gateway(step)
          when Event then check_event(step, scope)
          when SubProcess then check(step)
          end
          next unless step.is_a?(Step)
          if (loop = step.multi_instance)
            loop.validate_collection!(loop.input_source, loop.input_item) if loop.input_source
            loop.validate_collection!(loop.output_target, loop.output_item) if loop.output_target
            if loop.input_mapping && loop.input_mapping.sources.include?(loop.input_item)
              loop.invalid!("A loop collection cannot depend on its own iteration")
            end
          end
          if step.for_compensation && (step.incoming.any? || step.outgoing.any?)
            step.invalid!("A compensation handler cannot have sequence flows")
          end
        end
      end

      def check_links(scope)
        catches = scope.intermediate_catch_events.select(&:is_link?).group_by(&:link_name)
        errors = catches.filter_map do |name, group|
          "duplicate link catch #{name.inspect} (#{group.map(&:id).join(', ')})" if group.size > 1
        end
        scope.intermediate_throw_events.each do |event|
          next unless event.is_link? && !catches.key?(event.link_name)
          errors << "link throw #{event.id.inspect} has no matching catch #{event.link_name.inspect} in its scope"
        end
        return if errors.empty?
        raise InvalidDefinitionError.new(errors.first, details: errors)
      end

      def check_gateway(gateway)
        invalid = case gateway.direction
        when "Converging" then !gateway.converging? || gateway.diverging?
        when "Diverging" then !gateway.diverging? || gateway.converging?
        when "Mixed" then !gateway.diverging? || !gateway.converging?
        end
        gateway.invalid!("Gateway direction contradicts its sequence flows") if invalid
        if gateway.is_a?(ParallelGateway) || gateway.is_a?(EventBasedGateway)
          gateway.invalid!("A parallel or event gateway cannot select a default") if gateway.default
          gateway.invalid!("Conditional flow on a parallel or event gateway") if gateway.outgoing.any?(&:condition)
        end
        check_race(gateway) if gateway.is_a?(EventBasedGateway)
      end

      # §10.6.6. A race owns its catches. A separate incoming path or an
      # attached boundary could consume the same arrival independently.
      def check_race(gateway)
        gateway.invalid!("Expected two or more event gateway paths") unless gateway.diverging?
        gateway.invalid!("A parallel event gateway must instantiate") if gateway.parallel && !gateway.instantiate
        targets = gateway.outgoing.map(&:target)
        targets.each do |target|
          target.invalid!("An event gateway target needs a single incoming flow") unless target.incoming.one?
          if gateway.parallel && !target.is_a?(ReceiveTask) &&
              !(target.is_a?(IntermediateCatchEvent) && target.is_message? && target.event_definitions.one?)
            target.invalid!("Parallel event start requires a message trigger")
          end
          case target
          when ReceiveTask
            target.invalid!("A receive task in an event gateway cannot have boundaries") if target.attachments.any?
          when IntermediateCatchEvent
            target.invalid!("Invalid event gateway trigger") if target.is_none? || target.is_link? || target.parallel_multiple
          else
            target.invalid!("An event gateway must lead to a catch event or a receive task")
          end
        end
        if targets.any?(ReceiveTask) && targets.any? { |t| t.is_a?(IntermediateCatchEvent) && t.event_definitions.one? && t.is_message? }
          gateway.invalid!("Cannot mix message catches and receive tasks in one event gateway")
        end
      end

      def check_event(event, scope)
        if event.is_a?(StartEvent) || event.is_a?(BoundaryEvent)
          event.invalid!("A start or boundary event cannot have incoming sequence flows") if event.incoming.any?
        end
        if event.is_a?(StartEvent)
          event.invalid!("A start event cannot have conditional outgoing flows") if event.outgoing.any?(&:condition)
          if scope.is_a?(SubProcess) && !scope.triggered_by_event && !event.is_none?
            event.invalid!("An embedded subprocess requires a none start")
          end
        end
        if event.is_a?(EndEvent) && event.outgoing.any?
          event.invalid!("An end event cannot have outgoing sequence flows")
        end
        if event.is_catching? && !event.is_a?(StartEvent) && event.is_none?
          event.invalid!("A catch event requires a trigger")
        end
        if event.parallel_multiple && event.event_definitions.size < 2
          event.invalid!("A parallel multiple catch requires at least two triggers")
        end
        if event.is_terminate? && !event.is_a?(EndEvent)
          event.invalid!("Terminate requires an end event")
        end
        if event.is_throwing? && (event.is_timer? || event.event_definitions.any?(ConditionalEventDefinition))
          event.invalid!("Timer and condition triggers must be caught")
        end
        if (event.is_error? || event.is_escalation?) && (event.is_a?(IntermediateCatchEvent) ||
            (event.is_a?(StartEvent) && !scope.triggered_by_event))
          event.invalid!("Errors and escalations require a boundary or an event subprocess")
        end
        if event.is_error? && event.is_a?(IntermediateThrowEvent)
          event.invalid!("Throwing an error requires an end event")
        end
        return unless event.is_link?

        case event
        when IntermediateThrowEvent
          event.invalid!("Link throw requires a unique catch and no outgoing flow") if !event.link_destination || event.outgoing.any?
        when IntermediateCatchEvent
          event.invalid!("Link catch requires a throw and no incoming flow") if !event.link_sources || event.incoming.any?
        else event.invalid!("Link requires an intermediate event")
        end
      end
    end
  end
end
