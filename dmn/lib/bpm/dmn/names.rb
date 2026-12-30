# frozen_string_literal: true

module BPM::DMN
  # The FEEL lexer needs the boundaries of multi-word names declared in XML.
  # Protect strings, already quoted names and comments from substitution.
  class Names
    PROTECTED = %r{"(?:[^"\\]|\\.)*"|`[^`]*`|//[^\n]*|/\*.*?\*/}m

    def initialize(root, namespace, imported_names)
      declarations = root.xpath(".//m:*[not(ancestor::m:extensionElements)]", "m" => namespace)
      names = declarations.flat_map do |entry|
        name = entry["name"]
        name = nil if name&.include?(".") && %w[formalParameter parameter].include?(entry.name)
        [name, entry["iteratorVariable"]]
      end
      names.concat(imported_names)
      names = names.compact.uniq.select { |s| s.match?(/\A[[:alpha:]_]/) && s.match?(/[^[:alnum:]_]/) && !s.include?("`") }
      return if names.empty?

      alternatives = Regexp.union(names.sort_by { |name| -name.length })
      @pattern = /#{PROTECTED}|(?<![[:alnum:]_`])(#{alternatives})(?![[:alnum:]_`])/
    end

    def escape(source, locals)
      pattern = @pattern
      if locals&.any?
        extra = Regexp.union(locals.sort_by { |name| -name.length })
        local_names = /#{PROTECTED}|(?<![[:alnum:]_`])(#{extra})(?![[:alnum:]_`])/
        source = quote(source, local_names)
      end
      pattern ? quote(source, pattern) : source
    end

    private

    def quote(source, pattern)
      source.gsub(pattern) { |match| Regexp.last_match(1) ? "`#{match}`" : match }
    end
  end
end
