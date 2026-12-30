# frozen_string_literal: true

module BPM::BPMN
  class Context
    attr_reader :engine, :processes, :decisions, :executions, :bpmn_definitions, :decision_models

    def initialize(sources = [], engine: nil, processes: [])
      @engine = engine || processes.first&.engine || Engine.new
      @processes = processes.dup
      @bpmn_definitions, @decision_models, @decisions, @executions = [], [], [], []
      @models_by_decision, @decisions_by_id = {}, {}
      provider = registry.decisions
      Array.wrap(sources).each do |source|
        if provider.respond_to?(:model?) && provider.model?(source)
          add_decision_model(source)
          next
        elsif source.is_a?(Definitions)
          definition = source
        else
          xml = XML::Document.parse(source)
          if provider.respond_to?(:accept?) && provider.accept?(xml.root)
            add_decision_model(provider.compile(xml))
            next
          end
          definition = @engine.compile(xml)
        end
        @bpmn_definitions << definition
        @processes.concat(definition.processes)
      end
      @processes.each do |model|
        raise ArgumentError, "Definition belongs to a different engine" unless model.engine.equal?(@engine)
        raise ArgumentError, "Validation models cannot run" unless model.frozen?
      end
    end

    def registry = engine.registry

    def start(process_id: nil, start_event_id: nil, variables: {})
      process = process_id ? process_by_id(process_id) : default_process
      raise ExecutionError.new(process_id ? "Process #{process_id} not found." : "No default process found.") if process.blank?
      execution = Execution.start(context: self, process: process, start_event_id: start_event_id, variables: variables)
      execution
    end

    def start_with_message(message_name:, variables: {})
      [].tap do |executions|
        processes.map do |process|
          process.start_events.map do |start_event|
            start_event.message_event_definitions.map do |message_event_definition|
              if message_name == message_event_definition.message_name
                Execution.start(context: self, process: process, variables: variables, start_event_id: start_event.id).tap { |execution| executions.push execution }
              end
            end
          end
        end
      end
    end

    def restore(execution_state)
      Execution.deserialize(execution_state, context: self).tap do |execution|
        executions << execution
      end
    end

    def notify_listener(*args)
      registry.listener&.call(args)
    end

    def default_process
      raise "Multiple processes defined, must identify process" if processes.size > 1
      processes.first
    end

    def process_by_id(id)
      processes.each do |process|
        return process if process.id == id

        found = process.element_by_id(id)
        return found if found.is_a?(SubProcess)
      end
      nil
    end

    def element_by_id(id)
      processes.each do |process|
        element = process.element_by_id(id)
        return element if element
      end
      nil
    end

    def execution_by_id(id)
      executions.find { |e| e.id == id }
    end

    def execution_by_step_id(step_id)
      executions.find { |e| e.step.id == step_id }
    end

    def decision_by_id(id) = @decisions_by_id[id]
    def decision_model(id) = @models_by_decision[id]

    def add_decision_model(model)
      model.decisions.each do |decision|
        if @decisions_by_id.key?(decision.id)
          raise InvalidDefinitionError, "Duplicate decision #{decision.id.inspect} across documents"
        end
        @models_by_decision[decision.id] = model
        @decisions_by_id[decision.id] = decision
        @decisions << decision
      end
      @decision_models << model
    end
    private :add_decision_model

    def inspect
      parts = ["#<Context"]
      parts << "@processes=#{processes.inspect}" if processes.present?
      parts << "@decisions=#{decisions.size}" if decisions.present?
      parts << "@executions=#{executions.inspect}" if executions.present?
      parts.join(" ") + ">"
    end
  end
end
