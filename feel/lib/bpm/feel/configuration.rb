# frozen_string_literal: true

module BPM::FEEL
  class Configuration
    DEFAULT_EXPRESSION_CACHE_SIZE = 1_000

    # Custom functions by name (String or Symbol keys), e.g.
    # `{ "reverse" => ->(s) { s.reverse } }`.
    attr_accessor :functions

    # Strict mode: an expression that can't be computed raises
    # FEEL::EvaluationError instead of returning null (see FEEL::Diagnostics).
    # The default of the `strict:` option of FEEL.evaluate. Default: false.
    attr_reader :strict

    def strict=(value)
      @strict = value
      Diagnostics.update
    end

    # The zone id (e.g. "Europe/Berlin") of `now()` and `today()`. Default:
    # nil, i.e. `Time.zone` of ActiveSupport if the application uses it, else
    # the system zone.
    attr_accessor :time_zone

    attr_reader :registry

    def extensions = registry.extensions

    def extensions=(sets)
      return if @registry && sets == extensions

      @registry = Extensions::Registry.new(sets)
    end

    def use(extension)
      return if extensions.include?(extension)

      @registry = Extensions::Registry.new([extension], base: registry)
    end

    attr_reader :expression_cache_size

    def initialize
      @functions = {}
      @strict = false
      @time_zone = nil
      self.extensions = []
      @expression_cache_size = DEFAULT_EXPRESSION_CACHE_SIZE
    end

    # Maximum number of compiled expressions kept by FEEL.compile (and so by
    # FEEL.evaluate / FEEL.test). 0 or nil disables the cache.
    def expression_cache_size=(size)
      @expression_cache_size = size
      BPM::FEEL.expression_cache.max_size = size
      BPM::FEEL.unary_tests_cache.max_size = size
      BPM::FEEL.tree_cache.max_size = size
      BPM::FEEL.unary_tests_tree_cache.max_size = size
    end
  end
end
