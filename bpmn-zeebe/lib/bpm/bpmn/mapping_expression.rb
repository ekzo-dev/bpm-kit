# frozen_string_literal: true

module BPM::BPMN
  # Positions refer to the combined FEEL text without its leading "=".
  # Keep the original FEEL diagnostic as well as the BPMN source location.
  MappingWarning = Struct.new(:element_id, :mapping, :target, :source,
    :reason, :message, :expression, :position, keyword_init: true)

  class MappingError < ExecutionError
    attr_reader :element_id, :mapping, :target, :source, :reason, :expression, :position

    def initialize(error, location)
      @element_id, @mapping, @target, @source = location.values_at(:element_id, :mapping, :target, :source)
      @reason, @expression, @position = error.reason, error.expression, error.position
      super("zeebe:#{mapping} #{target.inspect} on #{element_id.inspect}: #{error.message}")
    end
  end

  # Each mapping block is one FEEL context. Later fields can refer to earlier
  # ones. Rendering the tree also records which source owns each range, even
  # for identical expressions, nested targets and reordered sibling fields.
  class MappingExpression
    attr_reader :text

    def self.validate!(element, direction, parameters, syntax: true)
      return if parameters.empty?

      provider = element.engine.language(Zeebe::FEEL_URI)
      tree = {}
      parameters.each do |parameter|
        target = parameter.target.to_s
        label = "zeebe:#{direction} source (target #{target.inspect})"
        provider.validate!(parameter.source, element: element, attribute: label) if syntax

        parts = target.split(".", -1)
        if parts.empty? || parts.any?(&:blank?)
          raise InvalidDefinitionError, "Invalid zeebe:#{direction} target #{target.inspect} on #{element.id.inspect}"
        end
        leaf = parts.pop
        node = parts.reduce(tree) do |branch, key|
          break if branch[key].is_a?(Zeebe::Parameter)
          branch[key] ||= {}
        end
        # A repeated target keeps its last source, as in the runtime renderer.
        # Only a scalar vs context collision makes the path ambiguous.
        if !node || node[leaf].is_a?(Hash)
          raise InvalidDefinitionError, "Conflicting zeebe:#{direction} target #{target.inspect} on #{element.id.inspect}"
        end
        node[leaf] = parameter
      end
    end

    def initialize(element, direction, parameters)
      @registry = element.engine.registry
      @element_id = element.id
      @direction = direction
      @sources = {}
      tree = {}
      parameters.each do |parameter|
        segments = parameter.target.to_s.split(".")
        leaf = segments[0...-1].reduce(tree) { |node, key| node[key] ||= {} }
        leaf[segments.last] = parameter
      end
      @text = "=" + render(tree, +"")
      @program = element.engine.language(Zeebe::FEEL_URI).compile(text, element: element, attribute: "zeebe:#{direction}")
    end

    # Diagnostics belong to this invocation. Never store them on a shared step
    # or replay a mapping to find an error (it may call now() or uuid()).
    def evaluate(variables = {}, options = nil)
      listener = @registry.mapping_warning
      return @program.evaluate(variables) unless listener || options

      warnings = [] if listener || options&.[](:warnings)
      @program.evaluate(variables, strict: options&.[](:strict), warnings: warnings)
    rescue StandardError => error
      raise unless error.respond_to?(:position) && error.respond_to?(:reason) && error.respond_to?(:expression)
      raise MappingError.new(error, location(error.position))
    ensure
      warnings&.each do |warning|
        diagnostic = MappingWarning.new(**warning.to_h, **location(warning.position))
        options[:warnings] << diagnostic if options&.[](:warnings)
        listener&.call(diagnostic)
      end
    end

    private

    def location(position)
      parameter = @sources.find { |range, _| range.cover?(position.begin) }&.last if position
      { element_id: @element_id, mapping: @direction, target: parameter&.target, source: parameter&.source }
    end

    def render(tree, text)
      text << "{"
      tree.each_with_index do |(key, value), index|
        text << ", " unless index.zero?
        text << feel_string(key) << ": "
        if value.is_a?(Hash)
          render(value, text)
        elsif value.source.to_s.start_with?("=")
          text << "("
          start = text.length
          text << value.source.delete_prefix("=")
          @sources[start...text.length] = value
          text << "\n)" # end a trailing FEEL line comment before the closing parenthesis
        else
          text << feel_string(value.source.to_s)
        end
      end
      text << "}"
    end

    def feel_string(text)
      JSON.generate(text.to_s)
    end
  end
end
