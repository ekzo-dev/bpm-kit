# frozen_string_literal: true

module BPM::DMN
  # Read declarations before linking references. Model A may import B while B
  # imports A as long as their executable dependencies are acyclic.
  class Loader
    def initialize(engine, rules, sources)
      @engine = engine
      @rules = rules
      @sources = sources
      @compilers = []
      @models = {}
    end

    def compile(source)
      return source if @engine.model?(source)

      root = read(source)
      @compilers.each { |compiler| compiler.load_imports { |uri| resolve(uri) } }
      @compilers.each(&:compile_nodes)
      @compilers.each { |compiler| compiler.model.resolve_dependencies }
      @compilers.each { |compiler| compiler.model.finish }
      root
    end

    private

    def resolve(namespace)
      @models.fetch(namespace) do
        source = @sources.fetch(namespace) { raise InvalidDefinition, "Missing import #{namespace.inspect}" }
        if @engine.model?(source)
          model = source
          nodes = model.decisions + model.inputs + model.business_knowledge_models + model.decision_services
          @models[namespace] = [model, nodes.map(&:name)]
        else
          model = read(source)
        end
        raise InvalidDefinition, "Expected imported namespace #{namespace.inspect}" unless model.namespace == namespace
        @models.fetch(namespace)
      end
    end

    def read(source)
      compiler = Compiler.new(@engine, @rules)
      model = compiler.read(source)
      @compilers << compiler
      @models[model.namespace] = [model, compiler.exported_names]
      model
    end
  end
end
