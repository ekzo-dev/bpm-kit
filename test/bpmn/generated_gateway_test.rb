# frozen_string_literal: true

require "test_helper"

module BPM::BPMN
  describe "Generated BPMN join markings" do
    def model(body, declarations = "")
      <<~XML
        <definitions xmlns="#{XML::Document::MODEL}" xmlns:xsi="#{XML::Document::XSI}" targetNamespace="urn:generated">
          #{declarations}<process id="p" isExecutable="true">#{body}</process>
        </definitions>
      XML
    end

    def edge(from, to, condition = nil)
      clause = %(<conditionExpression xsi:type="tFormalExpression">#{condition}</conditionExpression>) if condition
      %(<sequenceFlow id="#{from}_#{to}" sourceRef="#{from}" targetRef="#{to}">#{clause}</sequenceFlow>)
    end

    def gateway(kind)
      return '<inclusiveGateway id="join"/>' if kind == :inclusive
      '<complexGateway id="join"><activationCondition>activationCount &gt;= 2</activationCondition></complexGateway>'
    end

    # An independent forward search from each live position. Stop at
    # the merge, even when its output loops back to an input.
    def reachable(start, links)
      seen = [start]
      seen.each do |node|
        links.each { |a, b| seen << b if a == node && !seen.include?(b) }
      end
      seen
    end

    it "agrees with forward reachability on all directed three-node graphs, markings and live subsets" do
      nodes = %w[a b c]
      arcs = nodes.permutation(2).to_a
      positions = nodes.map { |id| %(<task id="#{id}"/>) + edge("start", id) + edge(id, "join") }.join
      sets = (1..3).flat_map { |n| nodes.combination(n).to_a }
      checks = 0
      (1 << arcs.size).times do |mask|
        links = arcs.each_with_index.filter_map { |pair, index| pair if mask[index] == 1 }
        paths = nodes.to_h { |id| [id, reachable(id, links)] }
        [:inclusive, :complex].each do |kind|
          xml = model('<startEvent id="start"/>' + positions + links.map { |pair| edge(*pair) }.join +
            gateway(kind) + edge("join", "a"))
          process = engine.compile(xml).processes.first
          join = process.element_by_id("join")
          scope = Execution.new(step: process)
          visit = Execution.new(parent: scope, step: join, resetting: kind == :complex)
          live = nodes.to_h do |id|
            [id, Execution.new(parent: scope, step: process.element_by_id(id), tokens_in: ["start_#{id}"])]
          end
          sets.each do |marked|
            visit.tokens_in = marked.map { |id| "#{id}_join" }
            (sets + [[]]).each do |active|
              scope.children = [visit, *live.values_at(*active)]
              # Each node has a direct exit to the join. A token can
              # therefore block exactly when it cannot reach a marked exit.
              expected = active.all? { |id| (paths.fetch(id) & marked).any? }
              assert_equal expected, join.is_enabled?(visit),
                -> { "#{kind}, arcs #{links.inspect}, marks #{marked.inspect}, active #{active.inspect}" }
              checks += 1
            end
          end
        end
      end
      assert_equal 7168, checks
    end

    it "joins exactly once after three independent loops in every completion order across snapshots" do
      ids = %w[a b c]
      paths = ids.map do |id|
        route = "route_#{id}"
        %(<task id="#{id}"/><exclusiveGateway id="#{route}" default="#{route}_join"/>) +
          edge("s", id) + edge(id, route) + edge(route, id, "again") + edge(route, "join")
      end.join
      xml = model('<startEvent id="s"/>' + paths + gateway(:inclusive) + edge("join", "ship") + '<task id="ship"/>')
      compiled = engine.compile(xml)
      ids.permutation.each do |order|
        root = engine.start(compiled)
        (order + order.reverse).each_with_index do |id, i|
          root = engine.restore(compiled, execution_state: root.serialize)
          assert_nil root.child_by_step_id("ship")
          root.child_by_step_id(id).signal("again" => i < 3)
        end
        assert_equal 1, root.children_by_step_id("ship").size
        root.child_by_step_id("ship").signal
        assert root.completed?
      end
    end

    it "holds an inclusive merge until the remaining parallel instantiation arrives" do
      xml = model(<<~XML, '<message id="x" name="X"/><message id="y" name="Y"/>')
        <eventBasedGateway id="g" instantiate="true" eventGatewayType="Parallel"/>
        <receiveTask id="a" messageRef="x"/><receiveTask id="b" messageRef="y"/>
        #{edge("g", "a")}#{edge("g", "b")}#{edge("a", "join")}#{edge("b", "join")}
        #{gateway(:inclusive)}#{edge("join", "ship")}<task id="ship"/>
      XML
      root = engine.context(xml).start_with_message(message_name: "X").first
      assert_nil root.child_by_step_id("ship")
      root = engine.restore(xml, execution_state: root.serialize)
      root.accept_start("b")
      assert_equal 1, root.children_by_step_id("ship").size
      root.child_by_step_id("ship").signal
      assert root.completed?
    end

    it "evaluates waitingForStart during activation and refreshes reset counters for late arrivals" do
      xml = model(<<~XML)
        <startEvent id="s"/><task id="a"/><task id="b"/>
        #{edge("s", "a")}#{edge("s", "b")}#{edge("a", "join")}#{edge("b", "join")}
        <complexGateway id="join"><activationCondition>waitingForStart and a_join = 1</activationCondition></complexGateway>
        #{edge("join", "first", "waitingForStart")}<task id="first"/>
        #{edge("join", "reset", "not(waitingForStart) and b_join = 1 and a_join = 0")}<task id="reset"/>
      XML
      root = engine.start(xml)
      root.child_by_step_id("a").signal
      assert_equal %w[b first], root.waiting_tasks.map { |task| task.step.id }.sort
      snapshot = JSON.parse(root.serialize)
      [false, true].each do |legacy|
        visit = snapshot.fetch("children").find { |node| node["step_id"] == "join" }
        assert_equal ["a_join"], visit.fetch("consumed_edges")
        visit.delete("consumed_edges") if legacy
        resumed = engine.restore(xml, execution_state: snapshot)
        resumed.child_by_step_id("b").signal
        assert_equal %w[first reset], resumed.waiting_tasks.map { |task| task.step.id }.sort
        resumed.waiting_tasks.each(&:signal)
        assert resumed.completed?
      end
    end

    it "rechecks data-dependent complex joins inside an active subprocess after an enclosing write" do
      xml = model(<<~XML)
        <startEvent id="s"/><task id="release"/>#{edge("s", "release")}#{edge("s", "inner")}
        <subProcess id="inner">
          <startEvent id="begin"/>#{edge("begin", "join")}
          <complexGateway id="join"><activationCondition>allowed</activationCondition></complexGateway>
          #{edge("join", "first", "waitingForStart")}<task id="first"/>
        </subProcess>
      XML
      root = engine.start(xml, variables: {allowed: false})
      root = engine.restore(xml, execution_state: root.serialize)
      inner = root.child_by_step_id("inner")
      assert_empty inner.waiting_tasks
      root.child_by_step_id("release").signal("allowed" => true)
      assert_equal ["first"], inner.waiting_tasks.map { |task| task.step.id }
      inner.child_by_step_id("first").signal
      assert root.completed?
    end
  end
end
