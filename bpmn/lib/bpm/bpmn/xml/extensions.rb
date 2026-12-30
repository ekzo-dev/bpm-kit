# frozen_string_literal: true

module BPM::BPMN
  module XML
    class Extensions
      def initialize(registry, mode)
        @rules = registry.rules
        @mode = mode
        @mergers = {}
      end

      def declaration!(node, uri, name)
        return if @rules.key?([:element, uri, name]) || @rules.key?([:attribute, uri, name])

        raise UnsupportedExtension.new("Unsupported extension {#{uri}}#{name}",
          namespace: uri, instruction: name, line: node.line)
      end

      def read(node, owner, element, kind: :element)
        uri = node.namespace&.href
        rule = @rules[[kind, uri, node.name]]
        unsupported!(node, element) unless rule && rule.owners.include?(owner)

        merge_key = [element, rule.role] if rule.merge
        if element.extensions.key?(rule.role) && (!rule.merge || !@mergers[merge_key].equal?(rule))
          raise ExtensionConflict.new("Conflicting #{rule.role} instructions", element_id: element.id,
            namespace: uri, instruction: node.name, line: node.line)
        end
        instruction = if kind == :attribute
          Registry::Instruction.new(element, node.name, {}, [], node.value, node.line, @mode)
        else
          read_element(node, element, rule)
        end

        result = rule.handler.call(instruction)
        if element.extensions.key?(rule.role)
          result = rule.merge.call(element.extensions.fetch(rule.role), result)
        end
        @mergers[merge_key] = rule if rule.merge
        element.extensions[rule.role] = result
      end

      def unsupported!(node, owner)
        uri = node.namespace&.href
        raise UnsupportedExtension.new("Unsupported extension {#{uri}}#{node.name}",
          namespace: uri, instruction: node.name, element_id: owner.id, line: node.line)
      end

      private

      def read_element(node, element, rule)
        attributes = attributes_for(node, element, rule.attributes)
        rule.required.each do |name|
          element.invalid!("Missing #{node.name} #{name}") if attributes[name].blank?
        end
        children = []
        node.children.each do |child|
          if child.element?
            allowed = child.namespace&.href == node.namespace.href && rule.children[child.name]
            unsupported!(child, element) unless allowed
            if child.element_children.any? || child.content.present?
              element.invalid!("Unexpected content in #{child.name}")
            end
            attrs = attributes_for(child, element, allowed)
            children << Registry::Instruction.new(element, child.name, attrs, [], nil, child.line, @mode)
          elsif (child.text? || child.cdata?) && !rule.text && child.content.present?
            element.invalid!("Unexpected text in #{node.name}")
          end
        end
        Registry::Instruction.new(element, node.name, attributes, children, rule.text ? node.content : nil, node.line, @mode)
      end

      # Node#attributes keys by local name. Visiting attribute_nodes preserves
      # both type and other:type, independent of their order in the document.
      def attributes_for(node, element, allowed)
        node.attribute_nodes.to_h do |attr|
          unsupported!(attr, element) if attr.namespace || !allowed.include?(attr.name)
          [attr.name, attr.value]
        end
      end
    end
  end
end
