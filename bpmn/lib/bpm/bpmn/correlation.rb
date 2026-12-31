# frozen_string_literal: true

module BPM::BPMN
  class CorrelationProperty < Element
    attr_accessor :paths
  end

  class CorrelationKey < Element
    attr_accessor :property_refs
  end

  class CorrelationSubscription < Element
    attr_accessor :key_ref, :bindings
  end

  class Conversation < Element
    attr_accessor :participant_refs, :message_flow_refs, :called_ref, :called, :conversations, :associations

    def descendants = conversations.flat_map { |child| [child] + child.descendants }
  end

  module Correlation
    def resolve_correlation
      correlation_keys.each do |key|
        properties = key.property_refs.map do |ref|
          lookup(ref, CorrelationProperty) || key.invalid!("Unknown correlation property #{ref.inspect}")
        end
        key.invalid!("A correlation key must contain distinct properties") if properties.empty? || properties.uniq != properties
        shared = properties.map { |property| property.paths.keys }.reduce(:&)
        shared.each do |ref|
          message = message_by_id(ref)
          key.invalid!("Unknown correlated message #{ref.inspect}") unless message
          key.invalid!("Ambiguous correlation for #{ref.inspect}") if message.paths || message.extensions[:subscription]
          message.paths = properties.map { |property| property.paths.fetch(ref) }
          processes.each do |process|
            subscription = process.correlation_subscriptions.find { |item| item.key_ref == key.id }
            next unless subscription
            unless subscription.bindings.keys.sort == key.property_refs.sort
              subscription.invalid!("Incomplete correlation bindings")
            end
            process.message_bindings[message.id] = key.property_refs.map { |id| subscription.bindings.fetch(id) }
          end
        end
      end
      processes.each do |process|
        process.correlation_subscriptions.each do |subscription|
          subscription.invalid!("Unknown correlation key") unless lookup(subscription.key_ref, CorrelationKey)
        end
      end
    end
  end

  module XML
    module CorrelationElements
      def read_correlation_key(node)
        key = build(node, CorrelationKey)
        key.property_refs = []
        node.element_children.each do |ref|
          standard!(ref, key)
          unsupported!(ref, key) unless ref.name == "correlationPropertyRef"
          leaf!(ref, key)
          key.property_refs << reference(ref, ref.content)
        end
        @definitions.add(key, @definitions.correlation_keys)
      end

      def read_conversation(node, owner)
        conversation = build(node, Conversation)
        conversation.participant_refs, conversation.message_flow_refs = [], []
        conversation.conversations, conversation.associations = [], []
        if node.name == "callConversation"
          conversation.called_ref = reference(node, node["calledCollaborationRef"])
          conversation.invalid!("Missing called collaboration") unless conversation.called_ref
        end
        node.element_children.each do |ref|
          standard!(ref, conversation)
          case ref.name
          when "documentation" then next
          when "conversation", "subConversation", "callConversation" then read_conversation(ref, conversation)
          when "participantAssociation"
            binding = build(ref, Element)
            pair = ref.element_children.reject { |child| child.name == "documentation" }
            binding.invalid!("Expected participant mapping") unless pair.map(&:name) == %w[innerParticipantRef outerParticipantRef]
            conversation.associations << pair.map do |child|
              standard!(child, binding)
              leaf!(child, binding)
              reference(child, child.content)
            end
          when "correlationKey" then read_correlation_key(ref)
          when "participantRef", "messageFlowRef"
            leaf!(ref, conversation)
            refs = ref.name == "participantRef" ? conversation.participant_refs : conversation.message_flow_refs
            refs << reference(ref, ref.content)
          else unsupported!(ref, conversation)
          end
        end
        owner.conversations << conversation
      end

      def read_paths(node, item, tag, attribute, expression)
        paths = {}
        node.element_children.each do |entry|
          standard!(entry, item)
          unsupported!(entry, item) unless entry.name == tag
          build(entry, Element)
          ref = reference(entry, entry[attribute])
          item.invalid!("Duplicate correlation path") if paths.key?(ref)
          path = entry.element_children.first
          item.invalid!("Missing #{expression}") unless path && entry.element_children.one?
          standard!(path, item)
          unsupported!(path, item) unless path.name == expression
          paths[ref] = formal_expression(path, item)
        end
        paths
      end
    end
  end
end
