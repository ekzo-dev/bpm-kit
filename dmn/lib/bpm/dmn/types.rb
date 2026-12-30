# frozen_string_literal: true

module BPM::DMN
  ItemType = Data.define(:name, :reference, :collection, :components, :constraints, :signature)
  Signature = Data.define(:parameters, :result)

  # Each model owns its declarations, including type references to imported models.
  class Types < Data.define(:items, :imports, :strict)
    BUILTINS = %w[Any Null number string boolean date time duration list context function range].concat(
      ["date and time", "days and time duration", "years and months duration"]).freeze
    ALIASES = { "dateTime" => "date and time", "dayTimeDuration" => "days and time duration",
      "yearMonthDuration" => "years and months duration" }.freeze
    VALUES = Object.new.extend(BPM::FEEL::Values).freeze

    def validate!
      done = {}
      items.each_value { |item| check_declaration(item, {}, done) }
    end

    def resolve(name)
      builtin = ALIASES.fetch(name, name)
      return [self, builtin] if BUILTINS.include?(builtin) && !items.key?(name)
      prefix, _, local = name.partition(".")
      match = [self, items.fetch(name)] if items.key?(name)
      imports.each_value do |entry|
        imported = entry.model.types
        next if imported.equal?(self)
        if entry.name.empty? && imported.items.key?(name)
          raise InvalidDefinition, "Ambiguous DMN type #{name.inspect}" if match
          match = [imported, imported.items.fetch(name)]
        elsif entry.name == prefix && !local.empty?
          return imported.resolve(local)
        end
      end
      return match if match

      raise InvalidDefinition, "Unknown DMN type #{name.inspect}"
    end

    def coerce(value, reference, location, convert: true)
      return value if reference.blank? || reference == "Any"

      owner, type = resolve(reference)
      owner.apply(type, value, location, convert)
    end

    # An expression that cannot produce its declared shape yields null in
    # lenient mode. Input binding and allowedValues are always validated.
    def coerce_result(value, reference, location)
      coerce(value, reference, location)
    rescue TypeMismatch
      raise if strict || (strict.nil? && BPM::FEEL.config.strict)

      nil
    end

    # Structural conformance ignores allowedValues. The domain is checked
    # separately when binding an actual value.
    def feel_instance_of?(value, name)
      return BPM::FEEL::Types.instance_of?(value, name, self) if name.match?(/[<>]/)
      return VALUES.feel_instance_of?(value, name) if BUILTINS.include?(name)
      return false if value.nil?
      coerce(value, name, name, convert: false)
      true
    rescue EvaluationError, InvalidDefinition
      false
    end

    def signature(reference)
      return unless reference
      owner, type = resolve(reference)
      return unless type.is_a?(ItemType)
      return [owner, type.signature] if type.signature
      owner.signature(type.reference)
    end

    def arguments(signature, names, args)
      if signature.parameters.size != names.size
        raise EvaluationError, "Function arity does not match the declared signature"
      end
      names.zip(signature.parameters).to_h do |name, param|
        [name, coerce(args.fetch(name), param.type_ref, name)]
      end
    end

    def apply(type, value, location, convert)
      return nil if value.nil?
      if type.is_a?(String)
        if convert && value.is_a?(Array) && value.size == 1 && !%w[list Any].include?(type)
          value = value.first
        end
        if convert && type == "date and time" && value.instance_of?(Date)
          value = Time.utc(value.year, value.month, value.day)
        end
        return value if VALUES.feel_instance_of?(value, type)

        raise TypeMismatch, "#{location} requires #{type}"
      end

      if type.collection
        value = [value] if convert && !value.is_a?(Array)
        raise EvaluationError, "#{location} requires a collection" unless value.is_a?(Array)
        return value.map { |member| scalar(type, member, location, convert) }
      end
      scalar(type, value, location, convert)
    end

    private

    def scalar(type, value, location, convert)
      return nil if value.nil?
      if type.components.any?
        value = value.to_h if value.is_a?(BPM::FEEL::Scope)
        raise TypeMismatch, "#{location} requires a context" unless value.is_a?(Hash)
        value = value.transform_keys(&:to_s)
        type.components.each do |component|
          key = component.name
          raise TypeMismatch, "#{location} is missing #{key}" unless value.key?(key)

          value[key] = apply(component, value[key], "#{location}.#{key}", convert)
        end
      elsif type.signature
        arity = BPM::FEEL::Types.arity(value)
        parameters = type.signature.parameters
        unless BPM::FEEL::Types.function?(value) && (!arity || arity == parameters.size)
          raise EvaluationError, "#{location} requires a function with #{parameters.size} parameters"
        end
        if value.is_a?(BPM::FEEL::Function) && value.parameter_types
          parameters.zip(value.parameter_types).each do |formal, actual|
            next if actual.nil? || actual == "Any" || formal.type_ref.nil? || formal.type_ref == actual
            raise EvaluationError, "Incompatible parameter #{formal.name} for #{location}"
          end
        end
      else
        value = coerce(value, type.reference, location, convert: convert)
      end
      return value unless convert
      unless type.constraints.all? { |constraint| constraint.test(value) }
        raise EvaluationError, "#{location} is outside the domain of #{type.name}"
      end
      value
    end

    protected

    def check_declaration(item, active, done)
      return if done[item.object_id]
      raise InvalidDefinition, "Cyclic type #{item.name.inspect}" if active[item.object_id]

      active[item.object_id] = true
      item.components.each { |child| check_declaration(child, active, done) }
      refs = [item.reference]
      if item.signature
        refs.concat(item.signature.parameters.map(&:type_ref)) << item.signature.result
      end
      refs.compact.each do |ref|
        owner, target = resolve(ref)
        owner.check_declaration(target, active, done) if target.is_a?(ItemType)
      end
      active.delete(item.object_id)
      done[item.object_id] = true
    end
  end
end
