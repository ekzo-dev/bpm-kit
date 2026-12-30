# frozen_string_literal: true

module BPM::DMN
  # One cache per evaluation, indexed by the actual node, so equally named
  # decisions from different documents cannot share a result.
  class Evaluation
    def initialize(root, variables, inputs_by_namespace)
      @root = root
      @qualified = inputs_by_namespace
      @branches = {}.compare_by_identity
      @data = inputs_by_namespace.transform_values(&:with_indifferent_access)
      @data[root.namespace] = variables.with_indifferent_access.merge(@data.fetch(root.namespace, {}))
      @cache = {}.compare_by_identity
    end

    def value(model, root)
      stack = [[model, root, false]]
      until stack.empty?
        owner, node, ready = stack.pop
        next if @cache.key?(node)

        # A namespace-qualified input can supply a required decision of an
        # imported model. Unqualified caller variables never replace logic.
        if node.is_a?(Decision) && !owner.equal?(@root) && data(owner).key?(node.name)
          bind(owner, node, data(owner)[node.name])
          next
        end

        case node
        when InputData
          raw = data(owner)[node.name]
          @cache[node] = owner.types.coerce(raw, node.variable&.type_ref, node.name)
        when DecisionService
          @cache[node] = service_function(owner, node)
        else
          edges = owner.dependencies(node)
          if ready
            scope = bindings(owner, edges)
            @cache[node] = node.is_a?(Decision) ? node.result(scope) : knowledge_function(owner, node, scope)
          else
            stack << [owner, node, true]
            edges.reverse_each do |edge|
              stack << [edge.model, edge.target, false] unless branch(owner, edge)
            end
          end
        end
      end
      @cache.fetch(root)
    end

    def service_outputs(owner, service)
      args = owner.service_links(service).inputs.to_h do |edge|
        values = data(edge.model)
        raise EvaluationError, "Missing service input #{edge.name}" unless values.key?(edge.target.name)
        [edge.name, values[edge.target.name]]
      end
      run_service(owner, service, args)
    end

    private

    def data(model)
      @data[model.namespace] ||= ActiveSupport::HashWithIndifferentAccess.new
    end

    # A nested input context is specific to one import path. If B and C
    # both import A, callers may supply different A inputs through each path.
    # URI-qualified inputs alone keep the shared dependency cache.
    def branch(owner, edge)
      return if edge.prefix.blank?
      nested = data(owner)[edge.prefix]
      return unless nested.is_a?(Hash)

      branches = @branches[owner] ||= {}
      branches[edge.prefix] ||= Evaluation.new(edge.model, nested, @qualified)
    end

    def bindings(owner, edges)
      scope = data(owner).dup
      imported = {}
      edges.each do |edge|
        target = edge.target
        path = branch(owner, edge)
        result = path ? path.value(edge.model, target) : @cache.fetch(target)
        destination = edge.prefix.present? ? (imported[edge.prefix] ||= {}) : scope
        if target.is_a?(Decision) && !target.variable && result.is_a?(Hash)
          destination.merge!(result)
        end
        destination[target.name] = result
        destination[target.variable.name] = result if target.variable
      end
      scope.merge!(imported)
      BPM::FEEL::Scope.new(scope, type_resolver: owner.types)
    end

    def knowledge_function(owner, node, scope)
      fn = node.logic.evaluate(scope)
      types, signature = owner.types.signature(node.variable&.type_ref)
      return fn unless signature

      Callable.new(fn.params, parameter_types: signature.parameters.map(&:type_ref)) do |args|
        bindings = types.arguments(signature, fn.params, args)
        types.coerce(fn.call_named(bindings), signature.result, node.name)
      end
    end

    def service_function(owner, service)
      params = owner.service_links(service).inputs.map(&:name)
      Callable.new(params) do |args|
        results = run_service(owner, service, args)
        results.size == 1 ? results.values.first : results
      end
    end

    def run_service(owner, service, args)
      links = owner.service_links(service)
      types, signature = owner.types.signature(service.variable&.type_ref)
      args = types.arguments(signature, links.inputs.map(&:name), args) if signature
      data = {}
      links.inputs.each do |edge|
        group = data[edge.model.namespace] ||= {}
        group[edge.target.name] = args.fetch(edge.name)
      end
      evaluation = Evaluation.new(owner, {}, data)
      links.inputs.each do |edge|
        evaluation.bind(edge.model, edge.target, args.fetch(edge.name))
      end
      results = links.outputs.to_h { |edge| [edge.name, evaluation.value(edge.model, edge.target)] }
      return results unless signature

      if results.size == 1
        results.transform_values { |value| types.coerce(value, signature.result, service.name) }
      else
        types.coerce(results, signature.result, service.name)
      end
    end

    protected

    def bind(model, target, value)
      @cache[target] = model.types.coerce(value, target.variable&.type_ref, target.name)
    end
  end
end
