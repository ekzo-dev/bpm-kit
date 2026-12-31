# frozen_string_literal: true

module BPM::BPMN
  # BPMN 2.0.2 §10.4.3. Compile literal accessor calls to private XPath
  # variables. Neither expression text nor method names come from runtime data.
  class XPathBindings
    URI = "http://www.w3.org/1999/XPath"
    FUNCTIONS = {
      "getDataObject" => 1..2, "getDataInput" => 1..1, "getDataOutput" => 1..1,
      "getProcessProperty" => 1..2, "getActivityProperty" => 2..2, "getEventProperty" => 2..2,
      "getProcessInstanceAttribute" => 1..2, "getActivityInstanceAttribute" => 2..2
    }.freeze
    STRING = /'[^']*'|"[^"]*"/
    CALL = /(?<![[:alnum:]_.$:-])(?:([[:alpha:]_][[:alnum:]_.-]*):)?(#{Regexp.union(FUNCTIONS.keys)})\s*\(\s*(#{STRING}(?:\s*,\s*#{STRING})*)\s*\)/
    TOKEN = /#{STRING}|#{CALL}/
    STATES = { "activated" => "Ready", "ready" => "Ready", "started" => "Active", "waiting" => "Active",
      "completing" => "Completing", "completed" => "Completed", "terminated" => "Terminated", "failing" => "Failing" }.freeze

    Program = Data.define(:expression, :references) do
      def evaluate(variables, execution: nil, staged: nil)
        resolver = XPathBindings.new(execution, variables, staged)
        extra = references.transform_values { |function, args| resolver.read(function, args) }
        expression.evaluate(variables.merge(extra))
      end
    end

    class Provider
      def initialize(provider, namespaces)
        @provider, @namespaces = provider, namespaces
      end

      def compile(source, element: nil, attribute: nil)
        refs = {}
        prefix = "__bpmn_"
        prefix += "_" while source.include?("$#{prefix}")
        translated = source.gsub(TOKEN) do |token|
          ns, function, arguments = Regexp.last_match.captures
          next token unless function && (!ns || @namespaces[ns] == XML::Document::MODEL)

          args = arguments.scan(STRING).map { |arg| arg[1...-1] }
          unless FUNCTIONS.fetch(function).cover?(args.length)
            element.invalid!("Wrong number of arguments for #{function}")
          end
          key = "#{prefix}#{refs.size}"
          refs[key] = [function, args]
          "$#{key}"
        end
        program = @provider.compile(translated, element: element, attribute: attribute)
        refs.empty? ? program : Program.new(program, refs)
      end

      alias validate! compile
    end

    def initialize(execution, variables, staged)
      @execution, @variables = execution, variables
      @staged = staged&.target || staged
    end

    def read(function, args)
      name = args.last
      owner = args.first if args.size == 2
      scope, kind = case function
      when "getDataObject" then [find(Process, owner), "dataObject"]
      when "getProcessProperty" then [find(Process, owner), "property"]
      when "getActivityProperty" then [find([Activity, SubProcess], owner), "property"]
      when "getEventProperty" then [find(Event, owner), "property"]
      when "getDataInput" then [@execution, "dataInput"]
      when "getDataOutput" then [@execution, "dataOutput"]
      when "getActivityInstanceAttribute" then return attribute(find([Activity, SubProcess], owner), name)
      when "getProcessInstanceAttribute" then return attribute(find(Process, owner), name)
      end
      return unless scope

      item = scope.step.data_items.find { |entry| entry.kind == kind && named?(entry, name) }
      return unless item

      values = scope.equal?(@execution) || item.equal?(@staged) ? @variables : scope.scope_variables
      value = item.convert(values[item.variable_name])
      return if value.nil?
      return XML::Document.parse(value).root if item.item_type&.schema && value.is_a?(String)

      # Preserve node-set semantics, including empty and repeated values.
      value.is_a?(Array) ? value : [value]
    end

    private

    def named?(element, name)
      element.name == name || element.id == name
    end

    def find(types, name)
      node = @execution
      while node
        if Array(types).any? { |type| node.step.is_a?(type) } && (!name || named?(node.step, name))
          return node
        end
        node = node.parent
      end
      nil
    end

    def attribute(node, name)
      return unless node
      return STATES[node.status] if name == "state"
      return node.multi_instance_index + 1 if name == "loopCounter" && node.multi_instance_instance
      return unless node.step.multi_instance?

      body = node.multi_instance_instance ? node.parent : node
      completed = body.completed_instances || body.children.count(&:completed?)
      remaining = body.remaining_instances.to_i
      case name
      when "loopCounter" then completed
      when "numberOfCompletedInstances" then completed
      when "numberOfActiveInstances" then body.children.count { |child| !child.ended? }
      when "numberOfInstances" then completed + remaining
      when "numberOfTerminatedInstances" then body.children.count(&:terminated?)
      end
    end
  end
end
