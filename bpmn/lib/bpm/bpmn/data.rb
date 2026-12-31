# frozen_string_literal: true

module BPM::BPMN
  IOSet = Data.define(:items, :required) do
    def available?(values, aggregate = nil) = required.all? { |item| item == aggregate || values.key?(item.variable_name) }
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
          links.each { |link| local!(link) }
          output_links[item] = links
        end
      end
      step.io_sets.fetch("inputSet").each_with_index do |group, index|
        @inputs << members.fetch(group, []).map do |item|
          associations = step.input_associations.select { |link| link.target == item }
          item.invalid!("Multiple active input bindings") if associations.length > 1
          link = associations.first
          local!(link) if link
          [link, item]
        end
        choices = step.io_rules ? step.io_rules.fetch(index) : step.io_sets.fetch("outputSet")
        # A value specific to one alternative must wait for final selection.
        # A transformation cannot expose an unmarked source indirectly.
        shared = choices.map { |set| members.fetch(set, []) }.reduce(:&) || []
        @outputs << shared.to_h do |item|
          links = output_links.fetch(item).select { |link| (link.sources - shared).empty? }
          [item.variable_name, links]
        end
      end
    end

    def input_values(execution, index, visible)
      inputs.fetch(index).each_with_object({}) do |(link, item), values|
        if link
          next unless link.sources.all? { |source| visible.key?(source.variable_name) }
          value = link.value(execution, visible: visible)
        else
          next unless visible.key?(item.variable_name)
          value = item.convert(visible[item.variable_name])
        end
        values[item.variable_name] = value.deep_dup
      end
    end

    private

    def local!(link)
      if (link.sources + [link.target]).any? { |item| (item.target || item).kind == "dataStore" }
        link.invalid!("Active I/O requires local data")
      end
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

    def read(execution, visible: nil)
      return convert(target.read(execution, visible: visible)) if target
      return convert(execution.context.registry.stores.fetch(id).read(execution)) if kind == "dataStore"
      convert((visible || execution.scope_variables)[variable_name])
    end

    def write(execution, value)
      value = convert(value)
      return target.write(execution, value) if target
      return execution.context.registry.stores.fetch(id).write(execution, value) if kind == "dataStore"
      execution.write_output(variable_name, value)
    end
  end

  # Hash and array writes use deterministic field paths. Typed XML
  # assignments run XPath against the declared target document only.
  class AssignmentPath
    FIELD = /(?:[[:alpha:]_][[:alnum:]_-]*:)?[[:alpha:]_][[:alnum:]_-]*/
    SEGMENT = /\A(@?#{FIELD})(?:\[([1-9]\d*)\])?\z/

    ACCESSORS = { "getDataObject" => "dataObject", "getDataInput" => "dataInput",
      "getProcessProperty" => "property" }.freeze

    def initialize(path, namespaces, owner, xpath: false)
      @namespaces, @path, @xpath = namespaces, path, xpath
    end

    def validate_target!(target, owner)
      item = target.target || target
      path = @path
      if @xpath && (call = /\A#{XPathBindings::CALL}(?:\/|\z)/.match(path))
        prefix, function, arguments = call.captures
        @kind = ACCESSORS[function]
        names = arguments.scan(XPathBindings::STRING)
        unless @kind && names.one? && (!prefix || @namespaces[prefix] == XML::Document::MODEL)
          owner.invalid!("Invalid assignment accessor")
        end
        unless item.kind == @kind && [item.id, item.variable_name].include?(names.first[1...-1])
          owner.invalid!("Assignment accessor does not match targetRef")
        end
        path = call.post_match
        return @parts = [] unless call[0].end_with?("/")
        path = "./#{path}" if path.start_with?("/")
      end
      if @xpath && (target.item_type || item.item_type)&.xml_payload?
        return bind_xml(path, target, owner)
      end
      @parts = path.delete_prefix("=").delete_prefix("$").delete_prefix("/").split(/[.\/]/, -1).map do |part|
        match = SEGMENT.match(part)
        owner.invalid!("Expected a field path") unless match
        name, position = match.captures
        owner.invalid!("An attribute assignment requires an XML item") if name.start_with?("@")
        if name.include?(":") && !@namespaces.key?(name.split(":").first)
          owner.invalid!("Unknown namespace in assignment path")
        end
        [name, position&.to_i]
      end
      owner.invalid!("Empty assignment path") if @parts.empty?
    end

    def bind_xml(path, target, owner)
      if !@kind && (ref = /\A\$([[:alpha:]_][[:alnum:]_.-]*)(?=\/|\z)/.match(path))
        unless [target.id, target.variable_name, target.target&.id].include?(ref[1])
          owner.invalid!("Assignment variable does not match targetRef")
        end
        return @parts = [] if ref.post_match.empty?
        path = ".#{ref.post_match}"
      end
      if path.empty? || path.match?(%r{@#{FIELD}\s*/}) || path.match?(/\[0\]/)
        owner.invalid!("Invalid XML assignment path")
      end
      @xml_query = path
      @bindings = []
      template = path.gsub(XPathBindings::TOKEN) do |token|
        name = Regexp.last_match(4)
        @bindings << name if name
        name ? "''" : token
      end
      result = Nokogiri::XML("<target/>").root.xpath(template, @namespaces)
      owner.invalid!("Expected an XPath node set") unless result.is_a?(Nokogiri::XML::NodeSet)
      @parts = [[path, nil]]
    rescue Nokogiri::XML::XPath::SyntaxError => error
      owner.invalid!("Invalid XPath target: #{error.message}")
    end
    private :bind_xml

    def parts(target)
      return @parts if @kind || @xml_query
      name, position = @parts.first
      [target.id, target.variable_name].include?(name) && !position ? @parts.drop(1) : @parts
    end

    def write(target, current, value, values)
      path = parts(target)
      return value.deep_dup if path.empty?
      if (target.item_type || target.target&.item_type)&.xml_payload?
        raise ExecutionError, "Missing XML assignment target" unless current.is_a?(String)
        return write_xml(current, path, value, values)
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

    def write_xml(current, path, value, values)
      document = XML::Document.parse(current)
      query = @xml_query || path.map { |name, pos| pos ? "#{name}[#{pos}]" : name }.join("/")
      bindings = Array(@bindings).to_h do |name|
        input = values.fetch(name) { raise ExecutionError, "Unknown XPath variable #{name}" }
        raise ExecutionError, "Expected scalar XPath variable #{name}" if input.is_a?(Array) || input.is_a?(Hash)
        [name, input.to_s]
      end
      nodes = document.root.xpath(query, @namespaces, bindings)
      unless nodes.one? && (nodes.first.is_a?(Nokogiri::XML::Element) || nodes.first.is_a?(Nokogiri::XML::Attr) || nodes.first.is_a?(Nokogiri::XML::Text))
        raise ExecutionError, "An XML assignment must select one element, attribute or text node"
      end
      raise ExecutionError, "An XML text assignment requires a scalar" if value.is_a?(Array) || value.is_a?(Hash)
      nodes.first.content = value.to_s
      document.root.to_xml
    rescue Nokogiri::XML::XPath::SyntaxError => error
      raise ExecutionError, error.message
    end
  end

  class DataAssociation < Element
    attr_accessor :sources, :target, :transformation, :assignments

    def bind_target(item)
      assignments&.each { |_, path| path.validate_target!(item, self) }
      self.target = item
    end

    # A live input must read the enclosing scope. Reading this execution's
    # mapped inputs here would both shadow the sources and recurse.
    def value(execution, visible: nil)
      return target.convert(sources.first.read(execution, visible: visible).deep_dup) unless transformation || assignments

      values = visible ? visible.dup : execution.scope_variables
      sources.each do |source|
        value = source.read(execution, visible: visible)
        values[source.variable_name] = value
        values[source.id] = value if source.id
      end
      # §10.4.2. A transformation replaces the value, then assignments
      # update it in document order. Only a plain association copies a source.
      if transformation
        result = execution.evaluate_expression(transformation, variables: values).deep_dup
      elsif assignments.first.last.parts(target).any?
        result = if target.kind == "dataInput"
          (visible || execution.local_variables)[target.variable_name].deep_dup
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
        result = path.write(target, result, field, values)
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
