# frozen_string_literal: true

require "bpm/bpmn"
require_relative "mapping_expression"

module BPM::BPMN
  module CamundaModeler
    URI = "http://camunda.org/schema/modeler/1.0"

    def self.register(registry)
      registry.namespace(URI) do |ns|
        ns.attribute("executionPlatform", on: "definitions", as: :execution_platform, &:text)
        ns.attribute("executionPlatformVersion", on: "definitions", as: :execution_platform_version, &:text)
      end
    end
  end

  module Zeebe
    URI = "http://camunda.org/schema/zeebe/1.0"
    FEEL_URI = "https://www.omg.org/spec/DMN/20191111/FEEL/"
    ACTIVITIES = %w[task serviceTask userTask sendTask receiveTask businessRuleTask scriptTask callActivity subProcess].freeze
    EVENTS = %w[startEvent endEvent intermediateThrowEvent intermediateCatchEvent boundaryEvent].freeze

    Assignment = Data.define(:assignee, :candidate_groups, :candidate_users)
    Form = Data.define(:form_key, :form_id, :external_reference)
    Schedule = Data.define(:due_date, :follow_up_date)
    Subscription = Data.define(:correlation_key)
    Call = Data.define(:process_id, :propagate_all_parent_variables, :propagate_all_child_variables,
      :binding_type, :version_tag, :expression)
    Loop = Data.define(:input_collection, :input_element, :output_collection, :output_element,
      :input_expression, :output_expression)
    Parameter = Data.define(:source, :target)
    Mapping = Data.define(:inputs, :outputs, :input_expression, :output_expression)

    Job = Data.define(:type, :retries, :type_expression) do
      def run(execution)
        name = execution.evaluate_expression(type_expression)
        service = execution.context.registry.services[name]
        raise ExecutionError, "No service registered for #{name.inspect}" unless service

        service.call(execution.scope_variables, execution.step.headers || {})
      end
    end

    Script = Data.define(:expression, :result_variable, :program) do
      def run(execution) = execution.evaluate_expression(program)
    end

    Decision = Data.define(:decision_id, :result_variable, :expression) do
      def run(execution)
        id = execution.evaluate_expression(expression)
        execution.context.registry.decisions.decide(id, definitions: execution.context.decision_model(id),
          variables: execution.scope_variables)
      end
    end

    def self.register(config)
      config.use(CamundaModeler)
      config.namespace(URI) do |ns|
        ns.element "taskDefinition", on: "serviceTask", as: :executor,
          required: %w[type], attributes: %w[retries] do |i|
          expression(i, "retries")
          Job.new(i["type"], i["retries"], expression(i, "type"))
        end
        ns.element "script", on: "scriptTask", as: :executor, required: %w[expression resultVariable] do |i|
          Script.new(i["expression"], i["resultVariable"], expression(i, "expression"))
        end
        ns.element "calledDecision", on: "businessRuleTask", as: :executor, required: %w[decisionId resultVariable] do |i|
          i.element.invalid!("A decision provider is required") unless config.decisions
          Decision.new(i["decisionId"], i["resultVariable"], expression(i, "decisionId"))
        end
        ns.element "calledElement", on: "callActivity", as: :call, required: %w[processId],
          attributes: %w[propagateAllParentVariables propagateAllChildVariables bindingType versionTag] do |i|
          Call.new(i["processId"], boolean(i, "propagateAllParentVariables", true),
            boolean(i, "propagateAllChildVariables", false), i["bindingType"], i["versionTag"], expression(i, "processId"))
        end
        ns.element "loopCharacteristics", on: "multiInstanceLoopCharacteristics", as: :loop,
          required: %w[inputCollection], attributes: %w[inputElement outputCollection outputElement] do |i|
          output = expression(i, "outputElement")
          output&.variable_name
          Loop.new(i["inputCollection"], i["inputElement"], i["outputCollection"], i["outputElement"],
            expression(i, "inputCollection"), output)
        end
        ns.element "ioMapping", on: ACTIVITIES + EVENTS, as: :mapping,
          children: { "input" => %w[source target], "output" => %w[source target] }, &method(:mapping)
        ns.element "taskHeaders", on: "serviceTask", as: :headers, children: { "header" => %w[key value] } do |i|
          i.children.each_with_object({}.with_indifferent_access) do |header, headers|
            i.element.invalid!("Missing header key") if header["key"].blank?
            headers[header["key"]] = header["value"]
          end
        end
        ns.element "properties", on: ACTIVITIES + EVENTS + %w[process message], as: :properties,
          children: { "property" => %w[name value] }, merge: ->(first, second) { first.merge(second) } do |i|
          i.children.each_with_object({}.with_indifferent_access) do |entry, properties|
            properties[entry["name"]] = entry["value"] if entry["name"].present?
          end
        end
        ns.element "userTask", on: "userTask", as: :managed_user_task do
          true
        end
        ns.element "assignmentDefinition", on: "userTask", as: :assignment,
          attributes: %w[assignee candidateGroups candidateUsers] do |i|
          %w[assignee candidateGroups candidateUsers].each { |key| expression(i, key) }
          Assignment.new(i["assignee"], i["candidateGroups"], i["candidateUsers"])
        end
        ns.element "formDefinition", on: %w[userTask startEvent], as: :form,
          attributes: %w[formKey formId externalReference] do |i|
          expression(i, "externalReference")
          Form.new(i["formKey"], i["formId"], i["externalReference"])
        end
        ns.element "taskSchedule", on: "userTask", as: :schedule, attributes: %w[dueDate followUpDate] do |i|
          %w[dueDate followUpDate].each { |key| expression(i, key) }
          Schedule.new(i["dueDate"], i["followUpDate"])
        end
        ns.element "subscription", on: "message", as: :subscription, required: %w[correlationKey] do |i|
          expression(i, "correlationKey")
          Subscription.new(i["correlationKey"])
        end
      end
    end

    def self.boolean(instruction, key, default)
      case instruction[key]
      when nil then default
      when "true", "1" then true
      when "false", "0" then false
      else instruction.element.invalid!("Invalid #{key}")
      end
    end

    def self.expression(instruction, attribute)
      owner = instruction.element
      owner = owner.owner if owner.is_a?(MultiInstance)
      text = instruction[attribute]
      return if text.nil?
      provider = owner.engine.language(FEEL_URI) if text.start_with?("=")
      owner.prepare_expression(instruction.mode, "zeebe:#{instruction.name} #{attribute}", text, provider: provider)
    end

    def self.mapping(instruction)
      inputs, outputs = [], []
      instruction.children.each do |child|
        parameters = child.name == "input" ? inputs : outputs
        parameters << Parameter.new(child["source"], child["target"])
      end
      expressions = { input: inputs, output: outputs }.map do |direction, parameters|
        next if parameters.empty?
        MappingExpression.validate!(instruction.element, direction, parameters, syntax: instruction.mode != :runtime)
        MappingExpression.new(instruction.element, direction, parameters) unless instruction.mode == :validate
      end
      Mapping.new(inputs, outputs, *expressions)
    end
  end
end
