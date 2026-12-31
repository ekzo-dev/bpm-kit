# frozen_string_literal: true

require "test_helper"

module BPM::BPMN
  describe "Nested multi-instance compensation" do
    def path(*ids)
      ids.each_cons(2).map { |a, b| %(<sequenceFlow id="f_#{a}_#{b}" sourceRef="#{a}" targetRef="#{b}"/>) }.join
    end

    def iterations(sequential)
      <<~XML
        <multiInstanceLoopCharacteristics isSequential="#{sequential}">
          <loopCardinality>2</loopCardinality>
        </multiInstanceLoopCharacteristics>
      XML
    end

    def recovery(id, target)
      <<~XML
        <subProcess id="recover_#{id}" triggeredByEvent="true">
          <startEvent id="catch_#{id}"><compensateEventDefinition/></startEvent>
          #{path("catch_#{id}", "reverse_#{id}")}
          <endEvent id="reverse_#{id}"><compensateEventDefinition activityRef="#{target}"/></endEvent>
        </subProcess>
      XML
    end

    def model(outer, inner, handlers)
      <<~XML
        <definitions xmlns="#{XML::Document::MODEL}" xmlns:xsi="#{XML::Document::XSI}" targetNamespace="urn:orders">
          <process id="p" isExecutable="true">
            <startEvent id="s"/>#{path("s", "batch", "rollback", "again")}
            <subProcess id="batch">
              #{iterations(outer)}
              <startEvent id="begin"/>#{path("begin", "order", "done")}<endEvent id="done"/>
              <subProcess id="order">
                #{iterations(inner)}
                <startEvent id="open"/>#{path("open", "pay", "paid")}<task id="pay"/><endEvent id="paid"/>
                #{recovery("order", "pay") if handlers.include?(:inner)}
                <boundaryEvent id="onUndo" attachedToRef="pay"><compensateEventDefinition/></boundaryEvent>
                <task id="refund" isForCompensation="true"/>
                <association sourceRef="onUndo" targetRef="refund" associationDirection="One"/>
              </subProcess>
              #{recovery("batch", "order") if handlers.include?(:outer)}
            </subProcess>
            <intermediateThrowEvent id="rollback"><compensateEventDefinition activityRef="batch"/></intermediateThrowEvent>
            <endEvent id="again"><compensateEventDefinition/></endEvent>
          </process>
        </definitions>
      XML
    end

    def schedules(outer, inner)
      [[0, 0], [0, 1], [1, 0], [1, 1]].permutation.select do |order|
        next false if outer && order.map(&:first) != [0, 0, 1, 1]
        !inner || order.group_by(&:first).values.all? { |pairs| pairs.map(&:last) == [0, 1] }
      end
    end

    def pending(node)
      return [] if node.ended?
      return [node] if node.step.is_a?(Task) && node.waiting?
      node.children.flat_map { |child| pending(child) }
    end

    def charge(root, i, j)
      order = root.child_by_step_id("batch").children.fetch(i).child_by_step_id("order")
      order.children.fetch(j).child_by_step_id("pay").signal("ticket" => "#{i}.#{j}")
    end

    [true, false].repeated_permutation(2) do |outer, inner|
      it "isolates all valid completion orders for sequential flags #{outer}/#{inner}" do
        [[], [:outer], [:inner], [:inner, :outer]].each do |handlers|
          compiled = engine.compile(model(outer, inner, handlers))
          schedules(outer, inner).each do |order|
            root = engine.start(compiled)
            order.each do |i, j|
              root = engine.restore(compiled, execution_state: root.serialize)
              charge(root, i, j)
            end
            # A completed batch registers its own sequence of completed
            # orders. Never unwind an adjacent batch's partial state.
            expected = order.group_by(&:first).values.sort_by { |batch| order.index(batch.last) }.flatten(1).reverse
            expected.each do |i, j|
              root = engine.restore(compiled, execution_state: root.serialize)
              tasks = pending(root)
              assert_equal ["refund"], tasks.map { |task| task.step.id }
              assert_equal "#{i}.#{j}", tasks.first.scope_variables["ticket"], "#{handlers} #{order}"
              tasks.first.signal
            end
            assert root.completed?, "Duplicate compensation for #{handlers} #{order}"
          end
        end
      end
    end

    it "does not leak a canceled inner group into either outer compensation snapshot" do
      xml = model(false, false, [:inner, :outer])
      index = xml.index("</multiInstanceLoopCharacteristics>", xml.index('<subProcess id="order">'))
      xml.insert(index, "<completionCondition>numberOfCompletedInstances = 1</completionCondition>")
      root = engine.start(xml)
      charge(root, 1, 0)
      root = engine.restore(xml, execution_state: root.serialize)
      charge(root, 0, 1)
      assert_empty pending(root)
      assert root.completed?
    end
  end
end
