# frozen_string_literal: true

module BPM::DMN
  module ExpressionCompiler
    EXPRESSIONS = %w[literalExpression decisionTable context invocation list relation functionDefinition
      conditional filter for some every].freeze
    BOXED_CHILDREN = {
      "context" => %w[contextEntry], "contextEntry" => %w[variable] + EXPRESSIONS,
      "invocation" => %w[binding] + EXPRESSIONS, "binding" => %w[parameter] + EXPRESSIONS,
      "functionDefinition" => %w[formalParameter] + EXPRESSIONS,
      "encapsulatedLogic" => %w[formalParameter] + EXPRESSIONS,
      "list" => EXPRESSIONS, "relation" => %w[column row], "row" => EXPRESSIONS,
      "conditional" => %w[if then else], "filter" => %w[in match],
      "for" => %w[in return], "some" => %w[in satisfies], "every" => %w[in satisfies],
      "if" => EXPRESSIONS, "then" => EXPRESSIONS, "else" => EXPRESSIONS, "in" => EXPRESSIONS,
      "match" => EXPRESSIONS, "satisfies" => EXPRESSIONS, "return" => EXPRESSIONS
    }.freeze

    private

    def expressions(node)
      node.element_children.select { |entry| EXPRESSIONS.include?(entry.name) && entry.namespace&.href == @vocabulary.model }
    end

    def body(node, location, optional: false)
      entry = expressions(node).first
      return boxed(entry, location) if entry
      invalid!(node, "Missing expression in #{location}") unless optional
    end

    def boxed(node, location)
      logic = case node.name
      when "literalExpression" then expression(node, "decision #{location.inspect}")
      when "decisionTable" then decision_table(node, location)
      when "context" then context(node, location)
      when "invocation" then invocation(node, location)
      when "functionDefinition", "encapsulatedLogic" then function(node, location)
      when "list" then Boxed::List.new(expressions(node).map { |item| boxed(item, location) })
      when "relation" then relation(node, location)
      when "conditional"
        parts = %w[if then else].map { |branch| body(child(node, branch), location) }
        Boxed::Conditional.new(*parts)
      when "filter", "for", "some", "every"
        branch = { "filter" => "match", "for" => "return" }.fetch(node.name, "satisfies")
        iterator = node["iteratorVariable"]
        invalid!(node, "Missing iterator variable") if node.name != "filter" && iterator.blank?
        input = child(node, "in")
        result = child(node, branch)
        needs_partial = node.name == "for" && result.content.include?("partial")
        Boxed::Iteration.new(node.name, body(input, location), iterator, body(result, location),
          type_ref(input), @types, needs_partial)
      else unsupported!(node)
      end
      ref = type_ref(node)
      ref ? Boxed::Typed.new(logic, ref, @types) : logic
    end

    def parameters(node, tag)
      params = children(node, tag).map { |param| Variable.new(param["id"], param["name"], type_ref(param)) }
      index(params, node)
      params
    end

    def function(node, location)
      unsupported!(node.attribute("kind")) unless [nil, "FEEL"].include?(node["kind"])
      params = parameters(node, "formalParameter")
      previous = @locals
      @locals = params.map(&:name).select { |name| name.include?(".") }
      Boxed::Function.new(params, body(node, location), @types)
    ensure
      @locals = previous
    end

    def invocation(node, location)
      bindings = {}
      children(node, "binding").each do |binding|
        parameter = child(binding, "parameter")
        name = parameter["name"]
        invalid!(binding, "Invalid or duplicate parameter #{name.inspect}") if name.blank? || bindings.key?(name)
        argument = body(binding, location)
        ref = type_ref(parameter)
        bindings[name] = ref ? Boxed::Typed.new(argument, ref, @types) : argument
      end
      target = expressions(node).first
      if target&.name == "literalExpression"
        name = child(target, "text")&.content&.strip
        options = expression_options(target)
        if name.present? && BPM::FEEL::RootScope.function(name, @vocabulary.version, options[:language])
          # A built-in may have spaces in its name and can be shadowed
          # by a model function in the current scope.
          callee = BPM::FEEL::LiteralExpression.new(text: "`#{name}`", **options)
          return Boxed::Invocation.new(BPM::DMN.compile!(callee, location), bindings, name)
        end
      end
      Boxed::Invocation.new(body(node, location), bindings, nil)
    end

    def context(node, location)
      entries = children(node, "contextEntry").map { |entry| [variable(entry), body(entry, location)] }
      invalid!(node, "Only the last entry may be unnamed") if entries[0...-1].any? { |var, _| var.nil? }
      index(entries.map(&:first).compact, node)
      Boxed::Context.new(entries, @types)
    end

    def relation(node, location)
      columns = parameters(node, "column")
      rows = children(node, "row").map do |row|
        cells = expressions(row)
        invalid!(row, "Relation row does not match columns") unless cells.size == columns.size
        cells.map { |entry| boxed(entry, location) }
      end
      Boxed::Relation.new(columns, rows, @types)
    end
  end
end
