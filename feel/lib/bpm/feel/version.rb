# frozen_string_literal: true

module BPM
end

module BPM::FEEL
  VERSION = "0.5.0"

  # Editions of DMN that define the FEEL language. Independent of gem releases.
  STANDARD_VERSIONS = %w[1.3 1.4 1.5 1.6].freeze
  DEFAULT_VERSION = STANDARD_VERSIONS.last
  BFEEL_URI = "https://www.omg.org/spec/DMN/20240513/B-FEEL/"

  module Semantics
    def self.language(name, version)
      case name
      when :feel, "feel" then :feel
      when :bfeel, "bfeel"
        raise ArgumentError, "B-FEEL requires DMN 1.6" unless version == "1.6"
        :bfeel
      else raise ArgumentError, "Unknown FEEL language #{name.inspect}"
      end
    end
  end
end
