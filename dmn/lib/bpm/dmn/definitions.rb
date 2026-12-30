# frozen_string_literal: true

module BPM::DMN
  class Definitions
    attr_reader :engine, :id, :name, :namespace, :exporter, :exporter_version, :extensions, :decisions, :inputs

    def self.from_xml(source, engine: Engine.new) = engine.compile(source)

    def initialize(engine:, id:, name:, namespace:, exporter:, exporter_version:, extensions:, decisions:, inputs:)
      @engine = engine
      @id, @name, @namespace = id, name, namespace
      @exporter, @exporter_version, @extensions = exporter, exporter_version, extensions
      @decisions, @inputs = decisions.freeze, inputs.freeze
      @by_id = decisions.to_h { |decision| [decision.id, decision] }.freeze
      resolve_dependencies
      freeze_model
      freeze
    end

    def execution_platform = extensions[:execution_platform]
    def execution_platform_version = extensions[:execution_platform_version]
    def decision_by_id(id) = @by_id[id]

    # Evaluate the reachable graph in dependency order. A diamond shares its
    # prerequisite only within this invocation. Caller-owned variables stay intact.
    def evaluate(decision_id, variables: {})
      root = decision_by_id(decision_id)
      raise EvaluationError, "Decision #{decision_id.inspect} not found" unless root

      scope = variables.with_indifferent_access
      visit([root]) do |decision|
        result = decision.evaluate(scope)
        return result if decision.equal?(root)

        if decision.variable && !decision.literal_expression
          scope[decision.variable.name] = result
        elsif result.is_a?(Hash)
          scope.merge!(result)
        else
          scope[decision.name] = result
        end
      end
    end

    private

    # FEEL owns its compiled trees. Keep the model's source strings, indexes
    # and collections immutable while leaving FEEL's internal memoization alone.
    def freeze_model
      pending = [id, name, namespace, exporter, exporter_version, extensions, decisions, inputs]
      seen = {}.compare_by_identity
      until pending.empty?
        item = pending.pop
        next if seen.key?(item)
        seen[item] = true
        case item
        when BPM::FEEL::LiteralExpression
          item.id&.freeze
          item.text&.freeze
          next
        when Data
          item.members.each { |key| pending << item.public_send(key) }
        when Rule
          pending.push(item.id, item.description, item.input_entries, item.output_entries)
        when Hash
          item.each { |key, value| pending.push(key, value) }
        when Array
          pending.concat(item)
        end
        item.freeze
      end
    end

    def resolve_dependencies
      input_ids = inputs.to_h { |input| [input.id, true] }
      @dependencies = decisions.to_h do |decision|
        dependencies = decision.information_requirements.filter_map do |requirement|
          if (id = requirement.required_decision_id)
            decision_by_id(id) || raise(InvalidDefinition, "Unknown decision #{id.inspect} required by #{decision.id}")
          elsif !input_ids.key?(requirement.required_input_id)
            raise InvalidDefinition, "Unknown input #{requirement.required_input_id.inspect} required by #{decision.id}"
          end
        end
        [decision.id, dependencies.freeze]
      end.freeze
      visit(decisions) {}
    end

    def visit(roots)
      states = {}
      stack = roots.reverse.map { |decision| [decision, false] }
      until stack.empty?
        decision, leaving = stack.pop
        id = decision.id
        next if states[id] == :done
        if leaving
          yield decision
          states[id] = :done
        else
          raise InvalidDefinition, "Cyclic decision dependency at #{id.inspect}" if states[id] == :visiting
          states[id] = :visiting
          stack << [decision, true]
          @dependencies.fetch(id).reverse_each { |child| stack << [child, false] }
        end
      end
    end
  end
end
