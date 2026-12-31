# frozen_string_literal: true

require "json"
require "nokogiri"
require "active_support"
require "active_support/time"
require "active_support/core_ext/hash"
require "active_support/core_ext/object/deep_dup"
require "active_support/core_ext/array/wrap"
require "active_support/core_ext/object/json"
require "active_support/core_ext/module/delegation"
require "fugit"

module BPM
end

module BPM::BPMN
  VERSION = "0.1.0"
end

require_relative "bpmn/errors"
require_relative "bpmn/registry"
require_relative "bpmn/engine"
require_relative "bpmn/element"
require_relative "bpmn/item_types"
require_relative "bpmn/xpath_bindings"
require_relative "bpmn/data"
require_relative "bpmn/correlation"
require_relative "bpmn/collaboration"
require_relative "bpmn/step"
require_relative "bpmn/flow"
require_relative "bpmn/event_definition"
require_relative "bpmn/compensation"
require_relative "bpmn/event"
require_relative "bpmn/gateway"
require_relative "bpmn/task"
require_relative "bpmn/process"
require_relative "bpmn/definitions"
require_relative "bpmn/xml/document"
require_relative "bpmn/xml/schema_set"
require_relative "bpmn/xml/execution_rules"
require_relative "bpmn/xml/model"
require_relative "bpmn/xml/extensions"
require_relative "bpmn/xml/data"
require_relative "bpmn/xml/compiler"
require_relative "bpmn/context"
require_relative "bpmn/execution"
