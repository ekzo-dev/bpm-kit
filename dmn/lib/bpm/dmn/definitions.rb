# frozen_string_literal: true

module BPM::DMN
  class Definitions
    Link = Data.define(:model, :target, :prefix) do
      def name
        prefix.present? ? "#{prefix}.#{target.name}" : target.name
      end
    end
    ServiceLinks = Data.define(:inputs, :outputs, :encapsulated)

    attr_reader :types, :engine, :language, :id, :name, :namespace, :exporter, :exporter_version, :extensions,
      :decisions, :inputs, :business_knowledge_models, :decision_services

    def self.from_xml(source, engine: Engine.new, imports: {}) = engine.compile(source, imports: imports)

    def initialize(engine:, types:, id:, name:, namespace:, exporter:, exporter_version:, extensions:, language: :feel)
      @language = language
      @types = types
      @engine = engine
      @id, @name, @namespace = id, name, namespace
      @exporter, @exporter_version, @extensions = exporter, exporter_version, extensions
    end

    def set_nodes(decisions:, inputs:, business_knowledge_models:, decision_services:)
      @decisions, @inputs = decisions, inputs
      @business_knowledge_models, @decision_services = business_knowledge_models, decision_services
      @by_name = decisions.to_h { |decision| [decision.name, decision] }.freeze
      @by_id = decisions.to_h { |decision| [decision.id, decision] }.freeze
      @nodes = (decisions + inputs + business_knowledge_models + decision_services).to_h { |node| [node.id, node] }.freeze
    end

    def resolve_dependencies
      nodes = decisions + business_knowledge_models + decision_services
      if (nodes + inputs).map(&:name).uniq.size != nodes.size + inputs.size
        raise InvalidDefinition, "Duplicate DRG element name"
      end
      @services = decision_services.to_h do |service|
        args, results, internal = [service.inputs, service.outputs, service.encapsulated].map do |refs|
          refs.map { |ref| link(ref) }
        end
        if results.empty? || [args, results].any? { |set| set.map(&:name).uniq.size != set.size }
          raise InvalidDefinition, "Invalid inputs or outputs of #{service.name}"
        end
        [service.id, ServiceLinks.new(args, results, internal)]
      end
      @dependencies = (decisions + business_knowledge_models).to_h do |node|
        refs = node.is_a?(Decision) ? node.information_requirements.map(&:reference) : []
        edges = (refs + node.knowledge).map { |ref| link(ref) }
        validate_bindings(node, edges)
        [node.id, edges]
      end
    end

    def finish
      check_cycles(decisions + business_knowledge_models + decision_services)
      freeze_model
      freeze
    end

    def execution_platform = extensions[:execution_platform]
    def execution_platform_version = extensions[:execution_platform_version]
    def decision_by_id(id) = @by_id[id]
    def decision_by_name(name) = @by_name[name]
    def imports = types.imports
    def item_definitions = types.items
    def node_by_id(id) = @nodes[id]
    def dependencies(node) = @dependencies.fetch(node.id)
    def service_links(service) = @services.fetch(service.id)

    def evaluate(decision_id, variables: {}, inputs_by_namespace: {}, warnings: nil)
      root = decision_by_id(decision_id)
      raise EvaluationError, "Decision #{decision_id.inspect} not found" unless root

      BPM::FEEL::Diagnostics.collecting(warnings) do
        root.present(Evaluation.new(self, variables, inputs_by_namespace).value(self, root))
      end
    end

    def invoke(name, variables: {}, inputs_by_namespace: {}, warnings: nil)
      BPM::FEEL::Diagnostics.collecting(warnings) do
        invoke_in_scope(name, variables, inputs_by_namespace)
      end
    end

    private

    def invoke_in_scope(name, variables, inputs_by_namespace)
      service = decision_services.find { |entry| entry.name == name }
      evaluation = Evaluation.new(self, variables, inputs_by_namespace)
      return evaluation.service_outputs(self, service) if service

      bkm = business_knowledge_models.find { |entry| entry.name == name }
      raise EvaluationError, "Unknown invocable #{name.inspect}" unless bkm
      evaluation.value(self, bkm).call_named(variables)
    end

    # FEEL owns its compiled trees. Keep the model's source strings, indexes
    # and collections immutable while leaving FEEL's internal memoization alone.
    def freeze_model
      pending = [types, id, name, namespace, exporter, exporter_version, extensions, decisions, inputs,
        business_knowledge_models, decision_services, @services, @dependencies]
      seen = {}.compare_by_identity
      until pending.empty?
        item = pending.pop
        next if seen.key?(item)
        seen[item] = true
        case item
        when Definitions then next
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

    def link(reference)
      uri = reference.namespace
      if uri && uri != namespace
        entry = imports.fetch(uri) { raise InvalidDefinition, "Undeclared import #{uri.inspect}" }
      end
      owner = entry ? entry.model : self
      target = owner.node_by_id(reference.id) unless reference.id.start_with?("name:")
      valid = case reference.kind
      when :input then target.is_a?(InputData)
      when :decision then target.is_a?(Decision)
      when :knowledge then target.is_a?(Knowledge) || target.is_a?(DecisionService)
      end
      raise InvalidDefinition, "Unknown #{reference.kind} #{reference.id.inspect} in #{owner.namespace}" unless valid

      Link.new(owner, target, entry&.name)
    end

    def validate_bindings(node, edges)
      bindings = {}
      edges.each do |edge|
        names = [edge.target.name, edge.target.variable&.name].compact
        names.each do |name|
          key = [edge.prefix.presence, name]
          if bindings.key?(key) && !bindings[key].equal?(edge.target)
            raise InvalidDefinition, "Ambiguous dependency #{name.inspect} of #{node.name}"
          end
          bindings[key] = edge.target
        end
      end
      edges.each do |edge|
        if edge.prefix.present? && bindings.key?([nil, edge.prefix])
          raise InvalidDefinition, "Import name #{edge.prefix.inspect} conflicts with a dependency of #{node.name}"
        end
      end
    end

    # Cycles in the document import graph are legal. Only cycles between
    # executable nodes are errors. Node identity distinguishes repeated IDs.
    def check_cycles(nodes)
      states = {}.compare_by_identity
      stack = nodes.map { |node| [self, node, false] }
      until stack.empty?
        owner, node, leaving = stack.pop
        next if states[node] == :done
        if leaving
          states[node] = :done
        else
          raise InvalidDefinition, "Cyclic dependency at #{node.id.inspect}" if states[node] == :visiting
          states[node] = :visiting
          stack << [owner, node, true]
          edges = node.is_a?(DecisionService) ? owner.service_links(node).outputs : owner.dependencies(node)
          edges.each do |edge|
            stack << [edge.model, edge.target, false] unless edge.target.is_a?(InputData)
          end
        end
      end
    end
  end
end
