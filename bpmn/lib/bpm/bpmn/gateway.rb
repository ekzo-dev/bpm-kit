# frozen_string_literal: true

module BPM::BPMN
  class Gateway < Step

    def synchronizing? = false

    def execute(execution)
      if execution.wait_reason != "no_matching_sequence_flow" && synchronizing? && !is_enabled?(execution)
        execution.parent.track_inclusive_join if is_a?(InclusiveGateway)
        return execution.wait(reason: "join")
      end
      leave(execution)
    end

    #
    # Algorithm from https://researcher.watson.ibm.com/researcher/files/zurich-hvo/bpm2010-1.pdf
    #
    def is_enabled?(execution)
      filled = []
      empty = []

      incoming.each { |flow| execution.tokens_in.include?(flow.id) ? filled.push(flow) : empty.push(flow) }

      # Filled slots don't need to be searched for tokens
      index = 0
      while (index < filled.length)
        current_flow = filled[index]
        current_flow.source.incoming.each do |incoming_flow|
          filled.push(incoming_flow) unless filled.include?(incoming_flow) || incoming_flow.target == self
        end
        index = index + 1
      end

      # Empty slots need to be searched for tokens
      index = 0
      while (index < empty.length)
        current_flow = empty[index]
        current_flow.source.incoming.each do |incoming_flow|
          empty.push(incoming_flow) unless filled.include?(incoming_flow) || empty.include?(incoming_flow) || incoming_flow.target == self
        end
        index = index + 1
      end

      empty_ids = empty.map { |g| g.id }

      # If there are empty slots with tokens we need to wait
      return false if (empty_ids & execution.parent.tokens).length > 0
      return true
    end
  end

  class ExclusiveGateway < Gateway
    # Each arriving token continues independently through an exclusive merge.
    def execute(execution)
      return execution.end_path if outgoing.empty?

      flow = outgoing_flows(execution).first
      # Keep the token here so the host can report the incident and retry
      # the decision after the variables change. Other paths can still run.
      return execution.wait(reason: "no_matching_sequence_flow") unless flow

      execution.end
      execution.take(flow)
    end

    def outgoing_flows(execution)
      flow = outgoing.find { |candidate| candidate != default && candidate.evaluate(execution) } || default
      Array.wrap(flow)
    end
  end

  class ParallelGateway < Gateway
    def synchronizing? = converging?
    def is_enabled?(execution) = execution.tokens_in.size == incoming.size
    def outgoing_flows(_execution) = outgoing
  end

  class InclusiveGateway < Gateway
    def synchronizing? = converging?

    def leave(execution)
      return execution.end_path if outgoing.empty?

      flows = outgoing_flows(execution)
      return execution.wait(reason: "no_matching_sequence_flow") if flows.empty?

      execution.end
      execution.take_all(flows)
    end
  end

  class ComplexGateway < InclusiveGateway
    attr_accessor :activation_condition

    def synchronizing? = true

    def is_enabled?(execution)
      return super if execution.resetting
      return true unless activation_condition
      counts = incoming.to_h { |edge| [edge.id, execution.tokens_in.count(edge.id)] }
      execution.local_variables.merge!(counts)
      execution.local_variables["activationCount"] = counts.values.sum
      execution.evaluate_condition(activation_condition)
    end

    def leave(execution)
      execution.local_variables["waitingForStart"] = !execution.resetting
      flows = outgoing_flows(execution)
      if execution.resetting
        return execution.end_path if flows.empty?
        execution.end
      else
        return execution.wait(reason: "no_matching_sequence_flow") if flows.empty?
        execution.resetting = true
        execution.wait(reason: "join")
        execution.parent.track_inclusive_join
      end
      execution.take_all(flows)
    end
  end

  class EventBasedGateway < Gateway
    attr_accessor :instantiate, :parallel

    def execute(execution)
      return super unless instantiate
      target = outgoing.find { |flow| flow.target.id == execution.parent.start_event_id }
      raise ExecutionError, "An event-based start requires a matching trigger" unless target
      execution.end
      execution.take(target)
      execution.parent.child_by_step_id(target.target.id).signal
    end

    #
    # RULE: when an event created from an event gateway is caught,
    # all other waiting events must be canceled.
    #
    def cancel_waiting_events(winner)
      return if parallel
      flow_ids = outgoing.map(&:id)
      winner.parent.children.each do |candidate|
        next if candidate == winner || candidate.ended?

        same_activation = if winner.event_gateway_id || candidate.event_gateway_id
          winner.event_gateway_id == candidate.event_gateway_id
        else
          (candidate.tokens_in & flow_ids).any?
        end
        candidate.terminate if same_activation
      end
    end
  end
end
