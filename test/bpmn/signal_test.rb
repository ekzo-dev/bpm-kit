# frozen_string_literal: true

require "test_helper"

module BPM::BPMN

  describe "Signal events" do
    let(:context) { engine.context(fixture_source("signal.bpmn")) }

    it "parses a signalEventDefinition and resolves its signal" do
      catch_event = context.process_by_id("SignalCatch").element_by_id("Catch")
      _(catch_event.is_signal?).must_equal true
      _(catch_event.signal_event_definitions.first.signal_name).must_equal "ready"
    end

    it "waits at a signal catch event and leaves when signaled" do
      execution = context.start(process_id: "SignalCatch")
      catch_node = execution.child_by_step_id("Catch")
      _(catch_node.waiting?).must_equal true

      catch_node.signal
      _(catch_node.ended?).must_equal true
      _(execution.completed?).must_equal true
    end

    def thrown_signal(process_id, variables)
      previous = @listener
      thrown = []
      @listener = ->(args) { thrown << args.last if args.first == :signal_thrown }
      context.start(process_id: process_id, variables: variables)
      _(thrown.size).must_equal 1
      thrown.first
    ensure
      @listener = previous
    end

    it "broadcasts an empty payload without input mappings" do
      signal = thrown_signal("SignalThrow", { "private" => "sender only" })

      _(signal[:signal_name]).must_equal "ready"
      _(signal[:variables]).must_equal({})
    end

    it "snapshots only the mapped inputs of a signal end event" do
      signal = thrown_signal("SignalEnd", { "record" => { "id" => "original" }, "private" => true })

      signal[:execution].local_variables["payload"]["id"] = "changed"
      _(signal[:variables]).must_equal({ "payload" => { "id" => "original" } })
    end
  end
end
