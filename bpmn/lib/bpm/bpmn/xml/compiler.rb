# frozen_string_literal: true

module BPM::BPMN
  module XML
    class Compiler
      ROOTS = {
        "process" => [Process, :processes], "message" => [Message, :messages],
        "signal" => [Signal, :signals], "error" => [Error, :errors],
        "escalation" => [Escalation, :escalations], "itemDefinition" => [ItemDefinition, :item_definitions]
      }.freeze

      STEPS = {
        "startEvent" => [StartEvent, :start_events], "endEvent" => [EndEvent, :end_events],
        "intermediateCatchEvent" => [IntermediateCatchEvent, :intermediate_catch_events],
        "intermediateThrowEvent" => [IntermediateThrowEvent, :intermediate_throw_events],
        "boundaryEvent" => [BoundaryEvent, :boundary_events], "task" => [Task, :tasks],
        "userTask" => [UserTask, :user_tasks], "receiveTask" => [ReceiveTask, :receive_tasks],
        "serviceTask" => [ServiceTask, :service_tasks], "scriptTask" => [ScriptTask, :script_tasks],
        "businessRuleTask" => [BusinessRuleTask, :business_rule_tasks],
        "callActivity" => [CallActivity, :call_activities], "subProcess" => [SubProcess, :sub_processes],
        "adHocSubProcess" => [AdHocSubProcess, :ad_hoc_sub_processes],
        "exclusiveGateway" => [ExclusiveGateway, :exclusive_gateways],
        "inclusiveGateway" => [InclusiveGateway, :inclusive_gateways],
        "parallelGateway" => [ParallelGateway, :parallel_gateways],
        "eventBasedGateway" => [EventBasedGateway, :event_based_gateways],
        "sequenceFlow" => [SequenceFlow, :sequence_flows]
      }.freeze

      EVENTS = {
        "messageEventDefinition" => MessageEventDefinition, "signalEventDefinition" => SignalEventDefinition,
        "errorEventDefinition" => ErrorEventDefinition, "escalationEventDefinition" => EscalationEventDefinition,
        "terminateEventDefinition" => TerminateEventDefinition, "timerEventDefinition" => TimerEventDefinition,
        "linkEventDefinition" => LinkEventDefinition
      }.freeze

      ATTRIBUTES = {
        "definitions" => %w[targetNamespace exporter exporterVersion expressionLanguage],
        "process" => %w[isExecutable], "subProcess" => %w[triggeredByEvent],
        "sequenceFlow" => %w[sourceRef targetRef], "error" => %w[errorCode],
        "escalation" => %w[escalationCode], "itemDefinition" => %w[structureRef],
        "boundaryEvent" => %w[attachedToRef cancelActivity], "callActivity" => %w[calledElement],
        "receiveTask" => %w[messageRef], "scriptTask" => %w[scriptFormat],
        "messageEventDefinition" => %w[messageRef], "errorEventDefinition" => %w[errorRef],
        "escalationEventDefinition" => %w[escalationRef], "signalEventDefinition" => %w[signalRef],
        "multiInstanceLoopCharacteristics" => %w[isSequential], "participant" => %w[processRef]
      }.freeze

      def initialize(engine, mode)
        raise ArgumentError, "Unknown loading mode" unless %i[validate runtime both].include?(mode)
        @engine, @mode = engine, mode
        @extensions = Extensions.new(engine.registry, mode)
        @ids = {}
      end

      def compile(document)
        root = document.root
        unless root.name == "definitions" && root.namespace&.href == Document::MODEL
          unsupported!(root)
        end
        @definitions = build(root, Definitions)
        @definitions.exporter = root["exporter"]
        @definitions.exporter_version = root["exporterVersion"]
        @definitions.target_namespace = root["targetNamespace"]
        @definitions.expression_language = root["expressionLanguage"]
        root.element_children.each do |node|
          next if node.name == "BPMNDiagram" && node.namespace&.href == Document::DI
          standard!(node)
          if node.name == "extension"
            prefix, name = split_name(node["definition"].to_s.strip)
            @extensions.declaration!(node, namespace(node, prefix), name)
            next
          end
          if node.name == "collaboration"
            read_collaboration(node)
            next
          end
          type, collection = ROOTS[node.name]
          unsupported!(node) unless type
          entry = build(node, type)
          @definitions.add(entry, @definitions.public_send(collection))
          if type == Process
            @executable = entry.is_executable = boolean(node["isExecutable"])
          end
          read_children(node, entry)
          read_declaration(node, entry)
        end
        @definitions.processes.each { |process| process.wire_references(@definitions) }
        Document.validate!(document)
        @mode == :validate ? @definitions : @definitions.freeze_model
      end

      private

      def build(node, type)
        id = node["id"]
        if id && @ids.key?(id)
          raise InvalidDefinitionError.new("Duplicate id #{id.inspect}, first defined on line #{@ids[id]}", line: node.line)
        end
        @ids[id] = node.line if id
        element = type.new(id: id, name: node["name"], line: node.line, engine: @engine)
        if (element.is_a?(Step) || element.is_a?(SequenceFlow)) && id.blank?
          element.invalid!("The #{node.name} is missing its id")
        end
        node.attribute_nodes.each do |attr|
          if attr.namespace
            @extensions.read(attr, node.name, element, kind: :attribute)
          elsif attr.name == "default" && element.is_a?(Step)
            element.default_ref = attr.value
          elsif !%w[id name].include?(attr.name) && !ATTRIBUTES[node.name]&.include?(attr.name)
            unsupported!(attr, element)
          end
        end
        element
      end

      def read_declaration(node, entry)
        case entry
        when Message
          if @mode != :runtime
            @engine.registry.attribute_language(entry.name)&.validate!(entry.name, element: entry, attribute: "bpmn:message name")
          end
        when Error
          entry.error_code = node["errorCode"].presence
        when Escalation
          entry.escalation_code = node["escalationCode"].presence
          entry.code_expression = entry.prepare_expression(@mode, "escalationCode", entry.escalation_code)
        when ItemDefinition
          entry.structure_ref = node["structureRef"]
        end
      end

      def read_children(node, element)
        node.element_children.each do |child|
          standard!(child, element)
          case child.name
          when "documentation"
            next
          when "extensionElements"
            child.element_children.each { |ext| @extensions.read(ext, node.name, element) }
          when "incoming", "outgoing"
            unsupported!(child, element) unless element.is_a?(Step)
            element.public_send(child.name) << reference(child, child.content.strip)
          when "conditionExpression"
            unsupported!(child, element) unless element.is_a?(SequenceFlow)
            element.condition = child.content.strip
            element.condition_expression = formal_expression(child, element)
          when "multiInstanceLoopCharacteristics"
            read_loop(child, element)
          when "loopCardinality"
            unsupported!(child, element) unless element.is_a?(MultiInstance)
            element.cardinality = formal_expression(child, element)
          when "timeDate", "timeDuration", "timeCycle"
            unsupported!(child, element) unless element.is_a?(TimerEventDefinition)
            element.public_send("#{child.name.underscore}=", child.content.strip)
            element.timer_expression = formal_expression(child, element)
          when "script"
            unsupported!(child, element) unless element.is_a?(ScriptTask) && node["scriptFormat"]
            leaf!(child, element)
            provider = @engine.language(node["scriptFormat"])
            source = child.content
            source = provider.formal_source(source, explicit: true) if provider.respond_to?(:formal_source)
            element.implementation = Script.new(child.content,
              element.prepare_expression(@mode, "script", source, provider: provider))
          when "laneSet"
            unsupported!(child, element) if child.element_children.any?
            build(child, Element)
          else
            if element.is_a?(Process) && STEPS.key?(child.name)
              read_step(child, element)
            elsif element.is_a?(Event) && EVENTS.key?(child.name)
              read_event(child, element)
            else
              unsupported!(child, element)
            end
          end
        end
      end

      def read_step(node, scope)
        type, collection = STEPS.fetch(node.name)
        step = build(node, type)
        scope.add(step, collection)
        if @executable && (type == AdHocSubProcess || boolean(node["triggeredByEvent"]))
          unsupported!(node, step)
        end
        read_children(node, step)
        case step
        when SequenceFlow
          step.source_ref, step.target_ref = node["sourceRef"], node["targetRef"]
        when ReceiveTask
          step.message_ref = reference(node, node["messageRef"])
        when BoundaryEvent
          step.cancel_activity = boolean(node["cancelActivity"], default: true)
          step.attached_to_ref = reference(node, node["attachedToRef"])
        when CallActivity
          if node["calledElement"]
            step.invalid!("Conflicting call targets") if step.extensions[:call]
            step.process_id_expression = Literal.new(reference(node, node["calledElement"]))
          elsif step.extensions[:call]
            step.process_id_expression = step.extensions[:call].expression
          else
            step.invalid!("Missing call target")
          end
        when ServiceTask
          if step.extensions[:executor]
            step.invalid!("Conflicting task executors") if step.implementation
            step.implementation = step.extensions[:executor]
          end
          if step.is_a?(ScriptTask) && !step.implementation
            step.invalid!("Missing script implementation")
          end
        end
      end

      def read_loop(node, owner)
        unsupported!(node, owner) unless owner.is_a?(Activity) || owner.is_a?(SubProcess)
        loop = owner.multi_instance = build(node, MultiInstance)
        loop.owner = owner
        loop.sequential = boolean(node["isSequential"])
        read_children(node, loop)
        if node.element_children.count { |child| child.name == "loopCardinality" } + (loop.extensions[:loop] ? 1 : 0) != 1
          owner.invalid!("Expected exactly one loop cardinality or collection")
        end
      end

      def read_event(node, event)
        if event.event_definitions.any? && !(node.name == "messageEventDefinition" && event.is_catching? && event.is_message?)
          event.invalid!("Unsupported combination of event definitions")
        end
        definition = build(node, EVENTS.fetch(node.name))
        event.event_definitions << definition
        read_children(node, definition)
        case definition
        when MessageEventDefinition then definition.message_ref = reference(node, node["messageRef"])
        when SignalEventDefinition then definition.signal_ref = reference(node, node["signalRef"])
        when ErrorEventDefinition then definition.error_ref = reference(node, node["errorRef"])
        when EscalationEventDefinition then definition.escalation_ref = reference(node, node["escalationRef"])
        when TimerEventDefinition
          unless [definition.time_date, definition.time_duration, definition.time_cycle].compact.one?
            event.invalid!("Expected one timer value")
          end
        end
      end

      def read_collaboration(node)
        build(node, Element)
        node.element_children.each do |participant|
          standard!(participant)
          unsupported!(participant) unless participant.name == "participant" && participant.element_children.empty?
          build(participant, Element)
        end
      end

      def formal_expression(node, element)
        leaf!(node, element)
        text = node.content.strip
        element.invalid!("Empty #{node.name}") if text.empty?
        uri = node["language"] || @definitions.expression_language
        if element.is_a?(TimerEventDefinition) && !uri
          return Literal.new(text) unless @engine.registry.attribute_language(text)
        end
        if !uri || (uri == "http://www.w3.org/1999/XPath" && !@engine.registry.languages.key?(uri))
          if node.name == "loopCardinality" && text.match?(/\A\d+\z/)
            return Literal.new(Integer(text, 10))
          elsif node.name == "conditionExpression" && %w[true() false()].include?(text)
            return Literal.new(text == "true()")
          end
        end
        provider = @engine.language(uri)
        text = provider.formal_source(text, explicit: !uri.nil?) if provider.respond_to?(:formal_source)
        # A publisher can schedule a timer start before the first execution.
        if @mode == :validate && element.is_a?(TimerEventDefinition)
          provider.validate!(text, element: element, attribute: node.name)
          return DeferredTimer.new(provider, text, element, node.name)
        end
        element.prepare_expression(@mode, node.name, text, provider: provider)
      end

      def leaf!(node, element)
        unsupported!(node.element_children.first, element) if node.element_children.any?
        node.attribute_nodes.each do |attr|
          next if !attr.namespace && attr.name == "id"
          next if !attr.namespace && attr.name == "language" && %w[loopCardinality conditionExpression timeDate timeDuration timeCycle].include?(node.name)
          if attr.namespace&.href == Document::XSI && attr.name == "type"
            prefix, local = split_name(attr.value)
            next if local == "tFormalExpression" && namespace(node, prefix) == Document::MODEL
          end
          unsupported!(attr, element)
        end
      end

      def split_name(value)
        prefix, _, local = value.rpartition(":")
        [prefix.presence, local]
      end

      def namespace(node, prefix)
        node.namespace_scopes.find { |ns| ns.prefix == prefix }&.href
      end

      # Local ID shorthand is common with a default BPMN namespace. An explicit
      # prefix must resolve to this document's target namespace.
      def reference(node, value)
        return if value.nil?
        prefix, local = split_name(value.strip)
        if prefix && (!namespace(node, prefix) || namespace(node, prefix) != @definitions.target_namespace)
          raise InvalidDefinitionError.new("Unresolved QName #{value.inspect}", line: node.line)
        end
        local
      end

      def boolean(value, default: false)
        return default if value.nil?
        %w[true 1].include?(value.strip)
      end

      def standard!(node, element = nil)
        unsupported!(node, element) unless node.namespace&.href == Document::MODEL
      end

      def unsupported!(node, element = nil)
        uri = node.namespace&.href
        error = uri && uri != Document::MODEL ? UnsupportedExtension : UnsupportedInstruction
        raise error.new("Unsupported instruction {#{uri}}#{node.name}", element_id: element&.id,
          namespace: uri, instruction: node.name, line: node.line)
      end

      DeferredTimer = Data.define(:provider, :source, :element, :attribute) do
        def evaluate(variables)
          provider.compile(source, element: element, attribute: attribute).evaluate(variables)
        end
      end

      Script = Data.define(:expression, :program) do
        def result_variable = nil
        def run(execution) = execution.evaluate_expression(program)
      end
    end
  end
end
