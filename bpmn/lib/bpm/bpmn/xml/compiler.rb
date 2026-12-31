# frozen_string_literal: true

module BPM::BPMN
  module XML
    class Compiler
      include DataElements
      include CorrelationElements
      GLOBAL_TASKS = {
        "globalTask" => Task, "globalManualTask" => ManualTask, "globalScriptTask" => ScriptTask,
        "globalUserTask" => UserTask
      }.freeze

      ROOTS = {
        "resource" => [Resource, :resources],
        "process" => [Process, :processes], "message" => [Message, :messages],
        "signal" => [Signal, :signals], "error" => [Error, :errors],
        "escalation" => [Escalation, :escalations], "itemDefinition" => [ItemDefinition, :item_definitions]
      }.freeze

      STEPS = {
        "startEvent" => [StartEvent, :start_events], "endEvent" => [EndEvent, :end_events],
        "intermediateCatchEvent" => [IntermediateCatchEvent, :intermediate_catch_events],
        "intermediateThrowEvent" => [IntermediateThrowEvent, :intermediate_throw_events],
        "boundaryEvent" => [BoundaryEvent, :boundary_events], "task" => [Task, :tasks],
        "manualTask" => [ManualTask, :manual_tasks], "sendTask" => [SendTask, :send_tasks],
        "userTask" => [UserTask, :user_tasks], "receiveTask" => [ReceiveTask, :receive_tasks],
        "serviceTask" => [ServiceTask, :service_tasks], "scriptTask" => [ScriptTask, :script_tasks],
        "businessRuleTask" => [BusinessRuleTask, :business_rule_tasks],
        "callActivity" => [CallActivity, :call_activities], "subProcess" => [SubProcess, :sub_processes],
        "transaction" => [Transaction, :sub_processes],
        "adHocSubProcess" => [AdHocSubProcess, :ad_hoc_sub_processes],
        "exclusiveGateway" => [ExclusiveGateway, :exclusive_gateways],
        "inclusiveGateway" => [InclusiveGateway, :inclusive_gateways],
        "complexGateway" => [ComplexGateway, :complex_gateways],
        "parallelGateway" => [ParallelGateway, :parallel_gateways],
        "eventBasedGateway" => [EventBasedGateway, :event_based_gateways],
        "sequenceFlow" => [SequenceFlow, :sequence_flows]
      }.freeze

      EVENTS = {
        "messageEventDefinition" => MessageEventDefinition, "signalEventDefinition" => SignalEventDefinition,
        "errorEventDefinition" => ErrorEventDefinition, "escalationEventDefinition" => EscalationEventDefinition,
        "terminateEventDefinition" => TerminateEventDefinition, "timerEventDefinition" => TimerEventDefinition,
        "compensateEventDefinition" => CompensateEventDefinition, "cancelEventDefinition" => CancelEventDefinition,
        "conditionalEventDefinition" => ConditionalEventDefinition, "linkEventDefinition" => LinkEventDefinition
      }.freeze

      ATTRIBUTES = {
        "dataObject" => %w[itemSubjectRef isCollection], "dataObjectReference" => %w[dataObjectRef itemSubjectRef],
        "dataStore" => %w[capacity isUnlimited itemSubjectRef], "dataStoreReference" => %w[dataStoreRef itemSubjectRef],
        "dataInput" => %w[isCollection itemSubjectRef], "dataOutput" => %w[isCollection itemSubjectRef],
        "inputDataItem" => %w[isCollection itemSubjectRef], "outputDataItem" => %w[isCollection itemSubjectRef],
        "property" => %w[itemSubjectRef], "message" => %w[itemRef],
        "correlationProperty" => %w[type], "correlationPropertyRetrievalExpression" => %w[messageRef],
        "correlationPropertyBinding" => %w[correlationPropertyRef], "correlationSubscription" => %w[correlationKeyRef],
        "globalScriptTask" => %w[scriptLanguage],
        "interface" => %w[implementationRef], "operation" => %w[implementationRef], "serviceTask" => %w[operationRef],
        "definitions" => %w[targetNamespace exporter exporterVersion expressionLanguage typeLanguage],
        "callConversation" => %w[calledCollaborationRef], "conversationLink" => %w[sourceRef targetRef],
        "messageFlow" => %w[sourceRef targetRef messageRef], "participantMultiplicity" => %w[minimum maximum],
        "association" => %w[sourceRef targetRef associationDirection], "textAnnotation" => %w[textFormat],
        "resourceParameter" => %w[type isRequired], "resourceParameterBinding" => %w[parameterRef],
        "process" => %w[isExecutable isClosed processType definitionalCollaborationRef], "subProcess" => %w[triggeredByEvent],
        "sequenceFlow" => %w[sourceRef targetRef isImmediate], "error" => %w[errorCode],
        "escalation" => %w[escalationCode], "itemDefinition" => %w[structureRef isCollection itemKind],
        "adHocSubProcess" => %w[ordering cancelRemainingInstances],
        "eventBasedGateway" => %w[instantiate eventGatewayType],
        "startEvent" => %w[isInterrupting parallelMultiple], "intermediateCatchEvent" => %w[parallelMultiple],
        "boundaryEvent" => %w[attachedToRef cancelActivity parallelMultiple], "callActivity" => %w[calledElement],
        "receiveTask" => %w[messageRef instantiate operationRef], "sendTask" => %w[messageRef operationRef], "scriptTask" => %w[scriptFormat],
        "messageEventDefinition" => %w[messageRef], "errorEventDefinition" => %w[errorRef],
        "escalationEventDefinition" => %w[escalationRef], "signalEventDefinition" => %w[signalRef],
        "compensateEventDefinition" => %w[activityRef waitForCompletion],
        "standardLoopCharacteristics" => %w[testBefore loopMaximum],
        "multiInstanceLoopCharacteristics" => %w[isSequential behavior oneBehaviorEventRef noneBehaviorEventRef], "participant" => %w[processRef]
      }.freeze

      def initialize(engine, mode, ancestors: [])
        @ancestors = ancestors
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
        entries = root.element_children
        @event_declarations = {}
        @schema_types = {}
        entries.each do |node|
          next unless node.namespace&.href == Document::MODEL
          if node.name == "import"
            read_import(node)
            next
          end
          next unless EVENTS.key?(node.name)
          declaration = Event.new(engine: @engine)
          read_event(node, declaration)
          @event_declarations[node["id"]] = declaration.event_definitions.first
        end
        entries.each do |node|
          next if node.name == "BPMNDiagram" && node.namespace&.href == Document::DI
          standard!(node)
          next if EVENTS.key?(node.name) || node.name == "import"
          if node.name == "extension"
            prefix, name = split_name(node["definition"].to_s.strip)
            @extensions.declaration!(node, namespace(node, prefix), name)
            next
          end
          if (task_type = GLOBAL_TASKS[node.name])
            task = build(node, task_type)
            read_children(node, task)
            task.invalid!("Missing script implementation") if task.is_a?(ScriptTask) && !task.implementation
            @definitions.add(task, @definitions.global_tasks)
            next
          end
          if node.name == "correlationProperty"
            property = build(node, CorrelationProperty)
            property.paths = read_paths(node, property, "correlationPropertyRetrievalExpression", "messageRef", "messagePath")
            @definitions.add(property, @definitions.correlation_properties)
            next
          end
          if node.name == "interface"
            read_interface(node)
            next
          end
          if node.name == "dataStore"
            store = build(node, DataItem)
            store.kind = node.name
            read_children(node, store)
            @definitions.add(store, @definitions.data_stores)
            next
          end
          if %w[collaboration globalConversation].include?(node.name)
            read_collaboration(node)
            next
          end
          type, collection = ROOTS[node.name]
          unsupported!(node) unless type
          entry = build(node, type)
          @definitions.add(entry, @definitions.public_send(collection))
          if type == Process
            entry.is_executable = boolean(node["isExecutable"])
            entry.process_type = node["processType"] || "None"
            entry.collaboration_ref = reference(node, node["definitionalCollaborationRef"])
            entry.invalid!("A public process cannot be executable") if entry.is_executable && entry.process_type == "Public"
          end
          read_children(node, entry)
          read_declaration(node, entry)
        end
        @definitions.item_definitions.each do |item|
          schema = @definitions.schemas[item.type_namespace]
          item.bind_schema(schema, *@schema_types.fetch(item.type_namespace)) if schema && item.kind != "Physical"
        end
        @definitions.messages.each do |message|
          next unless message.item_ref
          message.item_type = @definitions.item_definition_by_id(message.item_ref)
          message.invalid!("Unknown message type") unless message.item_type
        end
        @definitions.global_tasks.each { |task| task.resolve_resources(@definitions) }
        @definitions.resolve_correlation
        @definitions.interfaces.each { |api| api.operations.each { |op| op.resolve(@definitions) } }
        @definitions.processes.each { |process| process.wire_references(@definitions) }
        @definitions.collaborations.each { |entry| entry.wire_references(@definitions) }
        @definitions.collaborations.each(&:check_calls!)
        Document.validate!(document)
        unless @mode == :runtime
          @definitions.processes.each { |process| ExecutionRules.check(process) if process.is_executable }
        end
        @mode == :validate ? @definitions : @definitions.freeze_model
      end

      private

      def read_import(node)
        uri = node["namespace"]
        unsupported!(node) unless [Document::MODEL, ItemDefinition::XSD, WSDL].include?(node["importType"])
        source = @engine.registry.imports[uri]
        raise InvalidDefinitionError, "Unbound BPMN import #{uri.inspect}" unless source
        if @ancestors.include?(uri) || @definitions.imports.key?(uri) || @definitions.schemas.key?(uri) || @definitions.ports.key?(uri) || uri == @definitions.target_namespace
          raise InvalidDefinitionError, "Duplicate or circular BPMN import #{uri.inspect}"
        end
        return read_ports(source, uri) if node["importType"] == WSDL
        if node["importType"] == ItemDefinition::XSD
          @definitions.schemas[uri] = ItemDefinition.schema(source, uri, imports: @engine.registry.imports) do |shapes, validators|
            @schema_types[uri] = [shapes, validators]
          end
          return
        end
        compiler = Compiler.new(@engine, @mode, ancestors: @ancestors + [@definitions.target_namespace])
        imported = compiler.compile(Document.parse(source))
        raise InvalidDefinitionError, "Imported namespace mismatch" unless imported.target_namespace == uri
        @definitions.imports[uri] = imported
      end

      def build(node, type)
        id = node["id"]
        if id && @ids.key?(id)
          raise InvalidDefinitionError.new("Duplicate id #{id.inspect}, first defined on line #{@ids[id]}", line: node.line)
        end
        @ids[id] = node.line if id
        element = type.new(id: id, name: node["name"], line: node.line, engine: @engine)
        if (element.is_a?(Step) || element.is_a?(SequenceFlow)) && id.blank? && node.name != "event"
          element.invalid!("The #{node.name} is missing its id")
        end
        owner = node.name
        node.attribute_nodes.each do |attr|
          name = attr.name
          if (ns = attr.namespace)
            next if ns.href == Document::XSI && name == "schemaLocation"
            next if ns.href == "http://www.w3.org/XML/1998/namespace" && name == "lang"
            @extensions.read(attr, owner, element, kind: :attribute)
            next
          end
          next if name == "id" || name == "name" || ATTRIBUTES[owner]&.include?(name)

          case name
          when "implementation"
            if element.instance_of?(ServiceTask) && node["operationRef"] && @engine.registry.operations.key?(attr.value)
              element.implementation_uri = attr.value
              next
            end
            if element.is_a?(Activity) && %w[##unspecified ##WebService].include?(attr.value)
              element.implementation_uri = attr.value
              next
            end
          when "startQuantity", "completionQuantity"
            if element.is_a?(Activity) || element.is_a?(SubProcess)
              count = Integer(attr.value, 10, exception: false)
              element.invalid!("Invalid #{name}") unless count && count.between?(1, @engine.registry.max_instances)
              name == "startQuantity" ? element.start_quantity = count : element.completion_quantity = count
              next
            end
          when "isForCompensation"
            if element.is_a?(Activity) || element.is_a?(SubProcess)
              element.for_compensation = boolean(attr.value)
              next
            end
          when "gatewayDirection"
            if element.is_a?(Gateway)
              element.direction = attr.value
              next
            end
          when "method"
            next if element.is_a?(Transaction) && attr.value == "##Compensate"
          when "default"
            if element.is_a?(Step)
              element.default_ref = attr.value
              next
            end
          end
          unsupported!(attr, element)
        end
        element
      end

      def read_declaration(node, entry)
        case entry
        when Message
          entry.item_ref = reference(node, node["itemRef"])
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
          entry.kind = node["itemKind"] || "Information"
          entry.collection = boolean(node["isCollection"])
          if entry.structure_ref
            prefix, = split_name(entry.structure_ref)
            entry.type_namespace = namespace(node, prefix) if prefix
            entry.invalid!("Unknown structure namespace") if prefix && !entry.type_namespace
          end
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
          when "dataObject", "dataObjectReference", "dataStoreReference", "property", "dataInput", "dataOutput"
            read_data_item(child, element)
          when "resourceRole", "performer", "humanPerformer", "potentialOwner"
            role = build(child, ResourceRole)
            role.kind = child.name
            read_children(child, role)
            element.add_role(role)
          when "resourceParameter"
            parameter = build(child, ResourceParameter)
            parameter.invalid!("A resource parameter needs an id") unless parameter.id
            parameter.type_ref = reference(child, child["type"])
            parameter.required = boolean(child["isRequired"])
            element.parameters[parameter.id] = parameter
          when "resourceParameterBinding"
            binding = build(child, Element)
            ref = reference(child, child["parameterRef"])
            expression = child.element_children.first
            standard!(expression, binding) if expression
            binding.invalid!("Expected parameter expression") unless expression&.name == "expression"
            binding.invalid!("Duplicate parameter binding") if element.bindings.key?(ref)
            element.bindings[ref] = formal_expression(expression, binding)
          when "source", "target"
            unsupported!(child, element) unless element.is_a?(LinkEventDefinition)
            leaf!(child, element)
            element.references << reference(child, child.content)
          when "operationRef"
            unsupported!(child, element) unless element.is_a?(MessageEventDefinition)
            leaf!(child, element)
            element.operation_ref = reference(child, child.content)
          when "resourceRef"
            leaf!(child, element)
            element.resource_ref = reference(child, child.content)
          when "resourceAssignmentExpression"
            build(child, Element)
            expression = child.element_children.first
            unsupported!(child, element) unless expression && expression.name == "expression" && child.element_children.one?
            standard!(expression, element)
            element.assignment = formal_expression(expression, element)
          when "correlationSubscription"
            subscription = build(child, CorrelationSubscription)
            subscription.key_ref = reference(child, child["correlationKeyRef"])
            subscription.bindings = read_paths(child, subscription, "correlationPropertyBinding", "correlationPropertyRef", "dataPath")
            element.correlation_subscriptions << subscription
          when "ioSpecification"
            read_io(child, element)
          when "dataInputAssociation", "dataOutputAssociation"
            read_association(child, element)
          when "loopDataInputRef", "loopDataOutputRef"
            leaf!(child, element)
            ref = reference(child, child.content)
            child.name == "loopDataInputRef" ? element.input_ref = ref : element.output_ref = ref
          when "inputDataItem", "outputDataItem"
            item = read_data_item(child, element.owner)
            child.name == "inputDataItem" ? element.input_item = item : element.output_item = item
          when "activationCondition"
            element.activation_condition = formal_expression(child, element)
          when "condition"
            unsupported!(child, element) unless element.is_a?(ConditionalEventDefinition)
            element.expression = formal_expression(child, element)
          when "eventDefinitionRef"
            unsupported!(child, element) unless element.is_a?(Event)
            leaf!(child, element)
            ref = reference(child, child.content)
            declaration = @event_declarations[ref]
            element.invalid!("Unknown event definition #{ref.inspect}") unless declaration
            element.event_definitions << declaration
          when "conditionExpression"
            unsupported!(child, element) unless element.is_a?(SequenceFlow)
            element.condition = child.content.strip
            element.condition_expression = formal_expression(child, element)
          when "standardLoopCharacteristics"
            loop = element.multi_instance = build(child, StandardLoop)
            loop.test_before = boolean(child["testBefore"])
            loop.maximum = Integer(child["loopMaximum"], 10) if child["loopMaximum"]
            loop.invalid!("Invalid loopMaximum") if loop.maximum&.negative?
            read_children(child, loop)
            unless loop.maximum || child.element_children.any? { |part| part.name == "loopCondition" }
              loop.invalid!("A standard loop requires a bound or a condition")
            end
          when "loopCondition"
            element.condition = formal_expression(child, element)
          when "complexBehaviorDefinition"
            unsupported!(child, element) unless element.is_a?(MultiInstance) && element.behavior == "Complex"
            rule = build(child, Element)
            parts = child.element_children.reject { |part| part.name == "documentation" }
            parts.each { |part| standard!(part, rule) }
            rule.invalid!("Expected a condition and an implicit throw") unless parts.map(&:name) == %w[condition event]
            event = build(parts.last, IntermediateThrowEvent)
            read_children(parts.last, event)
            element.progress_events << [formal_expression(parts.first, rule), event]
          when "completionCondition"
            unsupported!(child, element) unless element.is_a?(MultiInstance) || element.is_a?(AdHocSubProcess)
            element.completion_condition = formal_expression(child, element)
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
            language = node["scriptFormat"] || node["scriptLanguage"]
            unsupported!(child, element) unless element.is_a?(ScriptTask) && language
            leaf!(child, element)
            provider = expression_provider(child, language)
            source = child.content
            source = provider.formal_source(source, explicit: true) if provider.respond_to?(:formal_source)
            element.implementation = Script.new(child.content,
              element.prepare_expression(@mode, "script", source, provider: provider))
          when "laneSet"
            element.lane_sets << read_lanes(child)
          when "textAnnotation", "association"
            read_artifact(child, element)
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
        step.operation_ref = reference(node, node["operationRef"]) if node["operationRef"]
        read_children(node, step)
        case step
        when EventBasedGateway
          step.instantiate = boolean(node["instantiate"])
          step.parallel = node["eventGatewayType"] == "Parallel"
          step.invalid!("A parallel event gateway must instantiate") if step.parallel && !step.instantiate
        when AdHocSubProcess
          step.sequential = node["ordering"] == "Sequential"
          step.cancel_remaining = boolean(node["cancelRemainingInstances"], default: true)
        when SubProcess
          step.triggered_by_event = boolean(node["triggeredByEvent"])
        when SequenceFlow
          step.source_ref, step.target_ref = node["sourceRef"], node["targetRef"]
        when ReceiveTask, SendTask
          step.instantiate = boolean(node["instantiate"]) if step.is_a?(ReceiveTask)
          step.message_ref = reference(node, node["messageRef"])
        when StartEvent, IntermediateCatchEvent, BoundaryEvent
          step.parallel_multiple = boolean(node["parallelMultiple"])
          step.interrupting = boolean(node["isInterrupting"], default: true)
          return unless step.is_a?(BoundaryEvent)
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
        loop.behavior = node["behavior"] || "All"
        loop.progress_events = []
        refs = %w[noneBehaviorEventRef oneBehaviorEventRef].select { |attr| node[attr] }
        expected = %w[None One].include?(loop.behavior) ? ["#{loop.behavior.downcase}BehaviorEventRef"] : []
        owner.invalid!("Inconsistent multi-instance event references") unless refs == expected
        if refs.any?
          definition = @event_declarations[reference(node, node[refs.first])]
          unless [SignalEventDefinition, EscalationEventDefinition, MessageEventDefinition].include?(definition.class)
            owner.invalid!("Expected a progress event reference")
          end
          event = IntermediateThrowEvent.new(engine: @engine)
          event.event_definitions << definition
          loop.progress_events << [nil, event]
        end
        read_children(node, loop)
        owner.invalid!("Missing complex behavior") if loop.behavior == "Complex" && loop.progress_events.empty?
        if node.element_children.count { |child| %w[loopCardinality loopDataInputRef].include?(child.name) } + (loop.extensions[:loop] ? 1 : 0) != 1
          owner.invalid!("Expected exactly one loop cardinality or collection")
        end
      end

      def read_event(node, event)
        definition = build(node, EVENTS.fetch(node.name))
        event.event_definitions << definition
        read_children(node, definition)
        case definition
        when MessageEventDefinition then definition.message_ref = reference(node, node["messageRef"])
        when SignalEventDefinition then definition.signal_ref = reference(node, node["signalRef"])
        when ErrorEventDefinition then definition.error_ref = reference(node, node["errorRef"])
        when EscalationEventDefinition then definition.escalation_ref = reference(node, node["escalationRef"])
        when CompensateEventDefinition
          definition.asynchronous = !boolean(node["waitForCompletion"], default: true)
          definition.activity_ref = reference(node, node["activityRef"])
        when ConditionalEventDefinition
          event.invalid!("Missing event condition") unless node.element_children.any? { |child| child.name == "condition" }
        when TimerEventDefinition
          unless [definition.time_date, definition.time_duration, definition.time_cycle].compact.one?
            event.invalid!("Expected one timer value")
          end
        end
      end

      def read_lanes(node)
        set = build(node, LaneSet)
        node.element_children.each do |child|
          standard!(child, set)
          next if child.name == "documentation"
          unsupported!(child, set) unless child.name == "lane"
          lane = build(child, Lane)
          set.lanes << lane
          lane.flow_node_refs = []
          child.element_children.each do |entry|
            standard!(entry, lane)
            case entry.name
            when "documentation" then next
            when "childLaneSet" then lane.child_lane_set = read_lanes(entry)
            when "flowNodeRef"
              leaf!(entry, lane)
              lane.flow_node_refs << reference(entry, entry.content)
            else unsupported!(entry, lane)
            end
          end
        end
        set
      end

      def read_artifact(node, owner)
        if node.name == "textAnnotation"
          artifact = build(node, TextAnnotation)
          artifact.text_format = node["textFormat"]
          node.element_children.each do |child|
            standard!(child, artifact)
            next if child.name == "documentation"
            unsupported!(child, artifact) unless child.name == "text"
            artifact.text = child.content
          end
        else
          artifact = build(node, Association)
          artifact.source_ref = reference(node, node["sourceRef"])
          artifact.target_ref = reference(node, node["targetRef"])
          artifact.direction = node["associationDirection"]
          read_children(node, artifact)
        end
        owner.artifacts << artifact
      end

      def read_collaboration(node)
        collaboration = build(node, Collaboration)
        @definitions.add(collaboration, @definitions.collaborations)
        node.element_children.each do |child|
          standard!(child, collaboration)
          case child.name
          when "documentation" then next
          when "correlationKey" then read_correlation_key(child)
          when "conversation", "callConversation", "subConversation" then read_conversation(child, collaboration)
          when "conversationLink"
            link = build(child, Association)
            read_children(child, link)
            link.source_ref, link.target_ref = %w[sourceRef targetRef].map { |attr| reference(child, child[attr]) }
            collaboration.links << link
          when "participant"
            pool = build(child, Participant)
            pool.process_ref = reference(child, child["processRef"])
            child.element_children.each do |entry|
              standard!(entry, pool)
              next if entry.name == "documentation"
              unsupported!(entry, pool) unless entry.name == "participantMultiplicity"
              read_children(entry, build(entry, Element))
              pool.minimum = Integer(entry["minimum"] || 0)
              pool.maximum = Integer(entry["maximum"] || 1)
              pool.invalid!("Invalid participant multiplicity") unless pool.minimum.between?(0, pool.maximum)
            end
            collaboration.participants << pool
          when "messageFlow"
            flow = build(child, MessageFlow)
            flow.source_ref = reference(child, child["sourceRef"])
            flow.target_ref = reference(child, child["targetRef"])
            flow.message_ref = reference(child, child["messageRef"])
            read_children(child, flow)
            collaboration.message_flows << flow
          when "textAnnotation", "association"
            read_artifact(child, collaboration)
          else unsupported!(child, collaboration)
          end
        end
      end

      def expression_provider(node, uri)
        provider = @engine.language(uri)
        return provider unless provider.respond_to?(:with_namespaces)
        prefixes = node.namespace_scopes.filter_map { |ns| [ns.prefix, ns.href] if ns.prefix }.to_h
        provider = provider.with_namespaces(prefixes)
        return provider unless (uri || @engine.registry.default_language) == XPathBindings::URI

        XPathBindings::Provider.new(provider, prefixes)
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
          elsif %w[conditionExpression condition activationCondition completionCondition loopCondition].include?(node.name) && %w[true() false()].include?(text)
            return Literal.new(text == "true()")
          end
        end
        provider = expression_provider(node, uri)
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
          next if !attr.namespace && attr.name == "language" && %w[expression from to dataPath messagePath transformation loopCardinality loopCondition activationCondition completionCondition condition conditionExpression timeDate timeDuration timeCycle].include?(node.name)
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
        uri = namespace(node, prefix) if prefix
        return "{#{uri}}#{local}" if prefix && @definitions.imports.key?(uri)
        if prefix && (!uri || uri != @definitions.target_namespace)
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
