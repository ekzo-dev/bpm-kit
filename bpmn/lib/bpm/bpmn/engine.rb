# frozen_string_literal: true

module BPM::BPMN
  class Engine
    attr_reader :registry

    def self.build(&block) = new(&block)

    def initialize
      config = Registry.new
      yield config if block_given?
      @registry = config.freeze
      freeze
    end

    def read(source) = XML::Model.new(source)

    # Publication checks individual expression sources without filling shared
    # caches. Runtime loading still enforces the entire XML vocabulary.
    def compile(source, mode: :both)
      Definitions.from_xml(source, engine: self, mode: mode)
    end

    def validate(source) = compile(source, mode: :validate)

    def context(sources = [], processes: [])
      Context.new(sources, engine: self, processes: processes)
    end

    def start(source, **options) = context(source).start(**options)

    def restore(source, execution_state:) = context(source).restore(execution_state)

    def language(uri = nil)
      uri ||= registry.default_language
      provider = registry.languages[uri]
      provider || raise(UnsupportedInstruction, "Unsupported expression language #{uri || 'for this profile'}")
    end
  end

  # Constants in the standard profile do not require a scripting engine.
  Literal = Data.define(:text) do
    def evaluate(_variables = {}) = text
    def expression? = false
    def variable_name = nil
  end
end
