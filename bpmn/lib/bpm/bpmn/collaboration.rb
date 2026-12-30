# frozen_string_literal: true

module BPM::BPMN
  class Participant < Element
    attr_accessor :process_ref, :process, :minimum, :maximum
    def black_box? = process_ref.nil?
  end

  class MessageFlow < Element
    attr_accessor :source_ref, :target_ref, :message_ref, :source, :target, :message,
      :source_participant, :target_participant
  end

  class Collaboration < Element
    attr_reader :conversations, :participants, :message_flows, :artifacts

    def initialize(**attributes)
      super
      @conversations = []
      @participants, @message_flows, @artifacts = [], [], []
    end

    def wire_references(definitions)
      conversations.each do |conversation|
        unless (conversation.participant_refs - participants.map(&:id)).empty? &&
            (conversation.message_flow_refs - message_flows.map(&:id)).empty?
          conversation.invalid!("Unknown conversation endpoint")
        end
      end
      @participants.each do |pool|
        next if pool.black_box?
        pool.process = definitions.process_by_id(pool.process_ref)
        pool.invalid!("Unknown process #{pool.process_ref.inspect}") unless pool.process
        pool.process.participants << pool
      end
      # A process without a drawn pool is still a participant when a
      # message flow connects one of its nodes to another participant.
      @implicit = (definitions.processes - participants.map(&:process)).map do |process|
        Participant.new(engine: engine).tap { |pool| pool.process_ref = process.id; pool.process = process }
      end
      @message_flows.each do |flow|
        flow.source_participant, flow.source = endpoint(flow, flow.source_ref)
        flow.target_participant, flow.target = endpoint(flow, flow.target_ref)
        if flow.source_participant.equal?(flow.target_participant)
          flow.invalid!("A message flow must cross participant boundaries")
        end
        if flow.message_ref
          flow.message = definitions.message_by_id(flow.message_ref)
          flow.invalid!("Unknown message #{flow.message_ref.inspect}") unless flow.message
        end
        [flow.source, flow.target].each do |node|
          next unless node.is_a?(Step)
          if flow.message && node.respond_to?(:message) && node.message && node.message != flow.message
            flow.invalid!("Message does not match endpoint #{node.id.inspect}")
          end
          node.add_message_flow(flow)
        end
      end
    end

    private

    def endpoint(flow, id)
      matches = (@participants + @implicit).filter_map do |pool|
        next [pool, pool] if pool.id == id
        element = pool.process&.element_by_id(id)
        next unless element.is_a?(Activity) || element.is_a?(Event) || element.is_a?(SubProcess)
        [pool, element]
      end
      flow.invalid!("Unknown or ambiguous participant endpoint #{id.inspect}") unless matches.one?
      matches.first
    end
  end

  class LaneSet < Element
    attr_reader :lanes
    def initialize(**attributes)
      super
      @lanes = []
    end

    def wire_references(process)
      lanes.each do |lane|
        lane.flow_nodes = lane.flow_node_refs.map do |id|
          node = process.elements[id]
          lane.invalid!("Unknown flow node #{id.inspect} in #{process.id.inspect}") unless node.is_a?(Step)
          node
        end
        lane.child_lane_set&.wire_references(process)
      end
    end
  end

  class Lane < Element
    attr_accessor :flow_node_refs, :flow_nodes, :child_lane_set
  end

  class TextAnnotation < Element
    attr_accessor :text, :text_format
  end

  class Association < Element
    attr_accessor :source_ref, :target_ref, :direction
  end
end
