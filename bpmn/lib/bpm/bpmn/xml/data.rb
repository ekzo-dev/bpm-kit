# frozen_string_literal: true

module BPM::BPMN
  module XML
    module DataElements
      def read_data_item(node, owner)
        item = build(node, DataItem)
        item.kind = node.name
        item.item_subject_ref = reference(node, node["itemSubjectRef"])
        item.collection = boolean(node["isCollection"])
        item.reference = reference(node, node["dataObjectRef"] || node["dataStoreRef"])
        read_children(node, item)
        owner.add_data_item(item)
        item
      end

      def read_io(node, owner)
        build(node, Element)
        groups = { "inputSet" => [], "outputSet" => [] }
        node.element_children.each do |child|
          standard!(child, owner)
          case child.name
          when "documentation" then next
          when "dataInput", "dataOutput" then read_data_item(child, owner)
          when "inputSet", "outputSet"
            group = build(child, Element)
            expected = child.name == "inputSet" ? "dataInput" : "dataOutput"
            optional = child.name == "inputSet" ? "optionalInputRefs" : "optionalOutputRefs"
            counterpart = child.name == "inputSet" ? "outputSetRefs" : "inputSetRefs"
            active = child.name == "inputSet" ? "whileExecutingInputRefs" : "whileExecutingOutputRefs"
            members, extras, refs, during = [], [], [], []
            child.element_children.each do |ref|
              standard!(ref, owner)
              if ref.name == counterpart
                leaf!(ref, owner)
                refs << ref.content.strip
                next
              end
              unsupported!(ref, owner) unless ["#{expected}Refs", optional, active].include?(ref.name)
              leaf!(ref, owner)
              item = owner.resolve_item(ref.content.strip, expected)
              case ref.name
              when active
                unsupported!(ref, owner) unless owner.is_a?(SubProcess)
                during << item
              when optional then extras << item
              else members << item
              end
            end
            groups.fetch(child.name) << [group.id, refs]
            group.invalid!("#{active} must be a member of its set") if (during - members).any?
            set = IOSet.new(members | extras, members - extras)
            owner.add_io_set(child.name, set)
            owner.add_active_items(set, during.uniq) if during.any?
          else unsupported!(child, owner)
          end
        end
        bind_io_rules(owner, groups.fetch("inputSet"), groups.fetch("outputSet"))
      end

      # Tables 10.61–62 describe opposite ends of the same I/O rule.
      # Resolve forward references only after reading both ordered lists.
      def bind_io_rules(owner, inputs, outputs)
        return unless (inputs + outputs).any? { |_, refs| refs.any? }
        links = Array.new(inputs.size) { Set.new }
        paired = Set.new
        [inputs, outputs].each do |groups|
          forward = groups.equal?(inputs)
          peers = forward ? outputs : inputs
          positions = peers.each_with_index.to_h { |(id, _), index| [id, index] }
          groups.each_with_index do |(id, refs), index|
            refs.each do |ref|
              peer = positions.fetch(ref) { owner.invalid!("Unknown I/O set #{ref.inspect}") }
              inverse = peers[peer].last
              if inverse.any? && !inverse.include?(id)
                owner.invalid!("Contradictory I/O set references #{id.inspect} and #{ref.inspect}")
              end
              from, to = forward ? [index, peer] : [peer, index]
              links[from] << to
              paired << to
            end
          end
        end
        sets = owner.io_sets.fetch("outputSet")
        unpaired = sets.each_index.reject { |index| paired.include?(index) }
        owner.io_rules = links.map do |indices|
          allowed = indices.empty? ? unpaired : indices.sort
          owner.invalid!("Input set has no compatible output set") if allowed.empty?
          sets.values_at(*allowed)
        end
      end

      def read_association(node, owner)
        association = build(node, DataAssociation)
        association.sources = []
        node.element_children.each do |child|
          standard!(child, owner)
          case child.name
          when "documentation" then next
          when "sourceRef", "targetRef"
            leaf!(child, owner)
            ref = child.content.strip
            child.name == "sourceRef" ? association.sources << ref : association.target = ref
          when "assignment"
            binding = build(child, Element)
            from, to = child.element_children
            [from, to].compact.each { |node| standard!(node, binding) }
            binding.invalid!("Assignment requires from and to") unless from&.name == "from" && to&.name == "to"
            leaf!(to, binding)
            language = to["language"] || @definitions.expression_language
            @engine.language(language) if language
            prefixes = to.namespace_scopes.filter_map { |ns| [ns.prefix, ns.href] if ns.prefix }.to_h
            xpath = (language || @engine.registry.default_language) == XPathBindings::URI
            path = AssignmentPath.new(to.content.strip, prefixes, binding, xpath: xpath)
            association.assignments ||= []
            association.assignments << [formal_expression(from, binding), path]
          when "transformation"
            association.transformation = formal_expression(child, association)
          else unsupported!(child, association)
          end
        end
        unless association.sources.one? || association.assignments || node.element_children.any? { |part| part.name == "transformation" }
          association.invalid!("Expected one source or a transformation")
        end
        node.name == "dataInputAssociation" ? owner.add_input(association) : owner.add_output(association)
      end

      WSDL = "http://schemas.xmlsoap.org/wsdl/"

      # Only read trusted WSDL 1.1 contracts. Network addresses and bindings
      # never select an executor. Service registration remains host-owned.
      def read_ports(source, uri)
        root = Document.parse(source).root
        unless root.namespace&.href == WSDL && root.name == "definitions" && root["targetNamespace"] == uri
          raise InvalidDefinitionError, "WSDL namespace mismatch"
        end
        raise InvalidDefinitionError, "Nested WSDL imports are unsupported" if root.at_xpath("./w:import", "w" => WSDL)
        ports = {}
        root.xpath("./w:portType", "w" => WSDL).each do |port|
          operations = {}
          port.xpath("./w:operation", "w" => WSDL).each do |op|
            name = op["name"]
            raise InvalidDefinitionError, "Ambiguous WSDL operation" if operations.key?(name)
            operations[name] = op.xpath("./w:input|./w:output|./w:fault", "w" => WSDL).map do |arg|
              [arg.name, arg["message"]]
            end
          end
          raise InvalidDefinitionError, "Duplicate WSDL port" if ports.key?(port["name"])
          ports[port["name"]] = operations
        end
        @definitions.ports[uri] = ports
      end

      def read_interface(node)
        interface = build(node, Interface)
        interface.implementation_ref = node["implementationRef"]
        interface.operations = []
        if interface.implementation_ref
          prefix, local = split_name(interface.implementation_ref)
          ports = @definitions.ports[namespace(node, prefix)]
          if ports
            contract = ports[local]
            interface.invalid!("Unknown WSDL port #{local}") unless contract
          end
        end
        @definitions.add(interface, @definitions.interfaces)
        node.element_children.each do |child|
          standard!(child, interface)
          next if child.name == "documentation"
          unsupported!(child, interface) unless child.name == "operation"
          operation = build(child, Operation)
          operation.error_refs = []
          operation.implementation_ref = child["implementationRef"]
          child.element_children.each do |ref|
            standard!(ref, operation)
            next if ref.name == "documentation"
            leaf!(ref, operation)
            value = reference(ref, ref.content)
            case ref.name
            when "inMessageRef" then operation.input_ref = value
            when "outMessageRef" then operation.output_ref = value
            when "errorRef" then operation.error_refs << value
            else unsupported!(ref, operation)
            end
          end
          if contract
            name = operation.implementation_ref&.split(":")&.last || operation.name
            operation.contract = contract[name]
            operation.invalid!("Unknown WSDL operation #{name}") unless operation.contract
            if operation.contract.any? { |kind, _| kind == "output" } != !!operation.output_ref
              operation.invalid!("Operation response differs from WSDL")
            end
          end
          @definitions.add(operation, interface.operations)
        end
      end
    end
  end
end
