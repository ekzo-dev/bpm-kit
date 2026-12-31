# frozen_string_literal: true

module BPM::BPMN
  IOSet = Data.define(:items, :required) do
    def available?(values) = required.all? { |item| values.key?(item.variable_name) }
  end

  # Tables 10.61–62. An embedded scope can read the enclosing variables
  # and publish intermediate writes without an external worker protocol.
  class ActiveIO
    attr_reader :inputs, :outputs

    def initialize(step, members)
      @inputs, @outputs = [], []
      output_links = {}
      step.io_sets.fetch("outputSet").each do |group|
        members.fetch(group, []).each do |item|
          links = step.output_associations.select { |link| link.sources.include?(item) }
          item.invalid!("Missing active output association") if links.empty?
          output_links[item] = links.map { |link| direct!(link) }
        end
      end
      step.io_sets.fetch("inputSet").each_with_index do |group, index|
        @inputs << members.fetch(group, []).map do |item|
          associations = step.input_associations.select { |link| link.target == item }
          item.invalid!("Multiple active input bindings") if associations.length > 1
          source = associations.empty? ? item : direct!(associations.first).sources.first
          [source, item]
        end
        choices = step.io_rules ? step.io_rules.fetch(index) : step.io_sets.fetch("outputSet")
        # A value specific to one alternative must wait for final selection.
        shared = choices.map { |set| members.fetch(set, []) }.reduce(:&) || []
        @outputs << shared.to_h { |item| [item.variable_name, output_links.fetch(item)] }
      end
    end

    def input_values(index, visible)
      inputs.fetch(index).each_with_object({}) do |(source, item), values|
        next unless visible.key?(source.variable_name)
        value = visible[source.variable_name]
        value = source.target.convert(value) if source.target
        value = source.convert(value) unless source.equal?(item)
        values[item.variable_name] = item.convert(value).deep_dup
      end
    end

    private

    def direct!(link)
      if !link.direct_copy? ||
          [link.sources.first, link.target].any? { |item| (item.target || item).kind == "dataStore" }
        link.invalid!("Active I/O requires a direct local association")
      end
      link
    end
  end

  class DataItem < Element
    attr_accessor :kind, :reference, :target, :collection, :item_subject_ref, :item_type

    def resolve_type(definitions)
      return unless item_subject_ref
      @item_type = definitions.item_definition_by_id(item_subject_ref)
      invalid!("Unknown item definition #{item_subject_ref.inspect}") unless item_type
      item_type.validate_type!
    end

    def convert(value)
      return value unless item_type || collection
      return value if value.nil?
      if collection || item_type&.collection
        raise ExecutionError, "Expected collection for #{id}" unless value.is_a?(Array)
        return item_type ? value.map { |entry| item_type.convert(entry) } : value
      end
      item_type.convert(value)
    end

    def variable_name = target ? target.variable_name : (name.presence || id)

    def available?(execution)
      return target.available?(execution) if target
      kind == "dataStore" || execution.scope_variables.key?(variable_name)
    end

    def read(execution)
      return convert(target.read(execution)) if target
      return convert(execution.context.registry.stores.fetch(id).read(execution)) if kind == "dataStore"
      convert(execution.scope_variables[variable_name])
    end

    def write(execution, value)
      value = convert(value)
      return target.write(execution, value) if target
      return execution.context.registry.stores.fetch(id).write(execution, value) if kind == "dataStore"
      execution.write_output(variable_name, value)
    end
  end

  # A writable target is a deterministic path. The XPath subset is limited
  # to child elements and positive positions, so no expression can select
  # an arbitrary document or create a sparse array.
  class AssignmentPath
    FIELD = /(?:[[:alpha:]_][[:alnum:]_-]*:)?[[:alpha:]_][[:alnum:]_-]*/
    SEGMENT = /\A(@?#{FIELD})(?:\[([1-9]\d*)\])?\z/

    ACCESSORS = { "getDataObject" => "dataObject", "getDataInput" => "dataInput",
      "getProcessProperty" => "property" }.freeze

    def initialize(path, namespaces, owner, xpath: false)
      @namespaces = namespaces
      if xpath && (call = /\A#{XPathBindings::CALL}(?:\/|\z)/.match(path))
        prefix, function, arguments = call.captures
        @kind = ACCESSORS[function]
        names = arguments.scan(XPathBindings::STRING)
        unless @kind && names.one? && (!prefix || namespaces[prefix] == XML::Document::MODEL)
          owner.invalid!("Invalid assignment accessor")
        end
        @name = names.first[1...-1]
        path = call.post_match
        unless call[0].end_with?("/")
          @parts = []
          return
        end
        owner.invalid!("Invalid assignment path") if path.start_with?("/")
      end
      @absolute = path.start_with?("/")
      @parts = path.delete_prefix("=").delete_prefix("$").delete_prefix("/").split(/[.\/]/, -1).map do |part|
        match = SEGMENT.match(part)
        owner.invalid!("Expected a field path") unless match
        name, position = match.captures
        if name.include?(":") && !namespaces.key?(name.delete_prefix("@").split(":").first)
          owner.invalid!("Unknown namespace in assignment path")
        end
        [name, position&.to_i]
      end
      owner.invalid!("Empty assignment path") if @parts.empty?
      @parts.each_with_index do |(key, pos), index|
        next unless key.start_with?("@")
        unless xpath && !pos && index == @parts.size - 1
          owner.invalid!("An attribute must be the final XPath assignment step")
        end
      end
    end

    def validate_target!(target, owner)
      item = target.target || target
      if @parts.last&.first&.start_with?("@") && !(target.item_type || item.item_type)&.xml_payload?
        owner.invalid!("An attribute assignment requires an XML item")
      end
      return unless @kind
      unless item.kind == @kind && [item.id, item.variable_name].include?(@name)
        owner.invalid!("Assignment accessor does not match targetRef")
      end
    end

    def parts(target)
      return @parts if @kind
      name, position = @parts.first
      [target.id, target.variable_name].include?(name) && !position ? @parts.drop(1) : @parts
    end

    def write(target, current, value)
      path = parts(target)
      return value.deep_dup if path.empty?
      if (target.item_type || target.target&.item_type)&.xml_payload? && current.is_a?(String)
        return write_xml(current, path, value)
      end

      current = {} if current.nil?
      cursor = current
      path.each_with_index do |(key, position), index|
        raise ExecutionError, "Expected object at assignment #{key}" unless cursor.is_a?(Hash)
        if position
          cursor = cursor[key]
          unless cursor.is_a?(Array) && position <= cursor.size
            raise ExecutionError, "No element at #{key}[#{position}]"
          end
          key = position - 1
        end
        if index == path.size - 1
          cursor[key] = value.deep_dup
        else
          cursor[key] = {} if cursor[key].nil?
          cursor = cursor[key]
        end
      end
      current
    end

    private

    def write_xml(current, path, value)
      document = XML::Document.parse(current)
      query = path.map { |name, pos| pos ? "#{name}[#{pos}]" : name }.join("/")
      query = "/#{query}" if @absolute && path.equal?(@parts)
      nodes = document.root.xpath(query, @namespaces)
      raise ExecutionError, "An XML assignment must select one element or attribute" unless nodes.one?
      raise ExecutionError, "An XML text assignment requires a scalar" if value.is_a?(Array) || value.is_a?(Hash)
      nodes.first.content = value.to_s
      document.root.to_xml
    end
  end

  class DataAssociation < Element
    attr_accessor :sources, :target, :transformation, :assignments

    # Validation checks the source without retaining a compiled program.
    # An explicitly assigned nil still means a transformation was declared.
    def direct_copy? = sources.one? && !defined?(@transformation) && !assignments

    def bind_target(item)
      assignments&.each { |_, path| path.validate_target!(item, self) }
      self.target = item
    end

    def value(execution)
      return target.convert(sources.first.read(execution).deep_dup) unless transformation || assignments

      values = execution.scope_variables
      sources.each do |source|
        value = source.read(execution)
        values[source.variable_name] = value
        values[source.id] = value if source.id
      end
      # §10.4.2. A transformation replaces the value, then assignments
      # update it in document order. Only a plain association copies a source.
      if transformation
        result = execution.evaluate_expression(transformation, variables: values).deep_dup
      elsif assignments.first.last.parts(target).any?
        result = if target.kind == "dataInput"
          execution.local_variables[target.variable_name].deep_dup
        else
          target.read(execution.parent || execution).deep_dup
        end
      end
      staged = transformation ? target : nil
      assignments&.each do |expression, path|
        if staged
          values[target.variable_name] = result
          values[target.id] = result if target.id
        end
        field = execution.evaluate_expression(expression, variables: values, staged: staged)
        result = path.write(target, result, field)
        staged = target
      end
      target.convert(result)
    end
  end

  class Operation < Element
    attr_accessor :contract, :input_ref, :output_ref, :input, :output, :error_refs, :implementation_ref

    def resolve(definitions)
      @input = definitions.message_by_id(input_ref)
      @output = definitions.message_by_id(output_ref) if output_ref
      invalid!("Unknown operation message") if !input || (output_ref && !output)
      error_refs.each { |ref| invalid!("Unknown error #{ref.inspect}") unless definitions.error_by_id(ref) }
    end
  end

  class Interface < Element
    attr_accessor :operations, :implementation_ref
  end

  OperationBinding = Data.define(:type) do
    def run(execution)
      service = execution.context.registry.services[type]
      raise ExecutionError, "No service registered for #{type.inspect}" unless service
      service.call(execution.scope_variables, execution.step.headers || {})
    end
  end

  class Variable < Element
    attr_accessor :variable_name
    def evaluate(variables) = variables[variable_name]
  end
end
