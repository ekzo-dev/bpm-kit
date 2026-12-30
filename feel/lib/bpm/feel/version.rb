# frozen_string_literal: true

module BPM
end

module BPM::FEEL
  VERSION = "0.5.0"

  # Editions of DMN that define the FEEL language. Independent of gem releases.
  STANDARD_VERSIONS = %w[1.3 1.4 1.5 1.6].freeze
  DEFAULT_VERSION = STANDARD_VERSIONS.last
end
