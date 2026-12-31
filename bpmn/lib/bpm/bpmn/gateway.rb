# frozen_string_literal: true

module BPM::BPMN
  class Gateway < Step
    attr_accessor :direction

    def synchronizing? = false

    def execute(execution)
      if execution.wait_reason != "no_matching_sequence_flow" && synchronizing? && !is_enabled?(execution)
        execution.parent.track_inclusive_join if is_a?(InclusiveGateway)
        return execution.wait(reason: "join")
      end
      leave(execution)
    end

    # §13.4.3. A token upstream of an unmarked edge blocks the join
    # only if it cannot also reach a marked edge without crossing us.
    def is_enabled?(execution)
      filled, empty = incoming.partition { |edge| execution.tokens_in.include?(edge.id) }
      return true if empty.empty?

      blocking = upstream(empty) - upstream(filled)
      execution.parent.tokens.none? { |id| blocking.include?(id) }
    end

    private

    def upstream(edges)
      seen = Set.new
      while (edge = edges.pop)
        next unless seen.add?(edge.id)
        source = edge.source
        next if source.equal?(self)

        if source.is_a?(IntermediateCatchEvent) && source.link_sources
          source.link_sources.each { |jump| edges.concat(jump.incoming) }
        elsif source.incoming.empty?
          # Implicit entries have a position but no incoming sequence flow.
          seen.add(source.id)
        else
          edges.concat(source.incoming)
        end
      end
      seen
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
      # Each visit holds at most one token per incoming edge. Only the
      # oldest visit may advance. It sees every queued token when testing
      # activation but consumes exactly one per marked edge (§13.4.5).
      visits = execution.parent.children
      first = visits.index { |node| node.step.equal?(self) && !node.ended? }
      return false unless first && visits[first].equal?(execution)
      return super if execution.resetting

      execution.local_variables["waitingForStart"] = true
      update_counts(execution, visits, first)
      !activation_condition || execution.evaluate_condition(activation_condition)
    end

    def update_counts(execution, visits, first)
      counts = incoming.to_h { |edge| [edge.id, 0] }
      first.upto(visits.length - 1) do |index|
        visit = visits[index]
        next unless visit.step.equal?(self) && !visit.ended?
        visit.tokens_in.each { |id| counts[id] += 1 }
      end
      # The current visit keeps previously consumed edges for the OR
      # reset rule. Those tokens no longer contribute to activationCount.
      execution.consumed_edges&.each { |id| counts[id] -= 1 }
      execution.local_variables.merge!(counts)
      execution.local_variables["activationCount"] = counts.values.sum
    end
    private :update_counts

    def leave(execution)
      if execution.resetting || execution.wait_reason == "no_matching_sequence_flow"
        visits = execution.parent.children
        update_counts(execution, visits, visits.index(execution))
      end
      execution.local_variables["waitingForStart"] = !execution.resetting
      flows = outgoing_flows(execution)
      if execution.resetting
        return execution.end_path if flows.empty?
        execution.end
      else
        return execution.wait(reason: "no_matching_sequence_flow") if flows.empty?
        execution.consumed_edges = execution.tokens_in.dup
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
