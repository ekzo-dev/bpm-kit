# frozen_string_literal: true

module BPM::BPMN
  class Step < Element
    attr_accessor :incoming, :outgoing, :default, :default_ref, :multi_instance
    attr_reader :attachments

    def initialize(**attributes)
      super
      @incoming, @outgoing, @attachments = [], [], []
    end

    def multi_instance? = !multi_instance.nil?
    def diverging? = outgoing.length > 1
    def converging? = incoming.length > 1

    def leave(execution)
      return execution.end(true) if execution.multi_instance_instance
      return execution.end_path if outgoing.empty?

      execution.end(false)
      execution.take_all(outgoing_flows(execution))
    end

    def outgoing_flows(execution)
      flows = outgoing.select { |flow| flow != default && flow.evaluate(execution) }
      flows.empty? && default ? [default] : flows
    end

    def input_mappings = extensions[:mapping]&.inputs || []
    def output_mappings = extensions[:mapping]&.outputs || []
    def input_mappings_expression = extensions[:mapping]&.input_expression
    def output_mappings_expression = extensions[:mapping]&.output_expression
    def propagate_unmapped_variables? = output_mappings_expression.nil?
    def input_collection_expression = multi_instance&.input_expression
    def output_element_expression = multi_instance&.output_expression
  end

  class Activity < Step; end

  class MultiInstance < Element
    attr_accessor :sequential, :cardinality, :owner

    def sequential? = sequential
    def input_collection = extensions[:loop]&.input_collection
    def input_element = extensions[:loop]&.input_element
    def output_collection = extensions[:loop]&.output_collection
    def output_element = extensions[:loop]&.output_element
    def input_expression = extensions[:loop]&.input_expression
    def output_expression = extensions[:loop]&.output_expression
  end
end
