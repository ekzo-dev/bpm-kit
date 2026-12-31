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
        node.element_children.each do |child|
          standard!(child, owner)
          case child.name
          when "documentation" then next
          when "dataInput", "dataOutput" then read_data_item(child, owner)
          when "inputSet", "outputSet"
            build(child, Element)
            expected = child.name == "inputSet" ? "dataInput" : "dataOutput"
            optional = child.name == "inputSet" ? "optionalInputRefs" : "optionalOutputRefs"
            members, extras = [], []
            child.element_children.each do |ref|
              standard!(ref, owner)
              unsupported!(ref, owner) unless ["#{expected}Refs", optional].include?(ref.name)
              leaf!(ref, owner)
              item = owner.resolve_item(ref.content.strip, expected)
              (ref.name == optional ? extras : members) << item
            end
            owner.add_io_set(child.name, IOSet.new(members | extras, members - extras))
          else unsupported!(child, owner)
          end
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
          when "transformation"
            association.transformation = formal_expression(child, association)
          else unsupported!(child, association)
          end
        end
        unless association.sources.one? || node.element_children.any? { |part| part.name == "transformation" }
          association.invalid!("Expected one source or a transformation")
        end
        node.name == "dataInputAssociation" ? owner.add_input(association) : owner.add_output(association)
      end

      def read_interface(node)
        interface = build(node, Interface)
        interface.implementation_ref = node["implementationRef"]
        interface.operations = []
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
          @definitions.add(operation, interface.operations)
        end
      end
    end
  end
end
