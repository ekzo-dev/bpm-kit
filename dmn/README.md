# bpm-dmn

Compile a DMN 1.3 XML document into a reusable decision model. The gem uses
`bpm-feel` for expressions and unary tests. BPMN, Rails and a process instance
are unnecessary.

```ruby
require "bpm/dmn"

xml = <<~XML
  <definitions xmlns="https://www.omg.org/spec/DMN/20191111/MODEL/"
               name="Pricing" namespace="urn:pricing">
    <decision id="total" name="total">
      <literalExpression><text>price * quantity</text></literalExpression>
    </decision>
  </definitions>
XML

model = BPM::DMN::Engine.new.compile(xml)
raise unless model.evaluate("total", variables: { price: 7, quantity: 6 }) == 42
```

`BPM::DMN.definitions_from_xml` and `BPM::DMN.decide` provide convenience entry points.
Supply a compiled model as `definitions:` or original XML as `definitions_xml:`.
The compiler accepts XML strings, IO or an already parsed Nokogiri document.
The former XML-to-hash representation is outside this API.

## Supported decisions

* Literal expressions and decision tables with FEEL inputs, optional input domains,
  unary tests, named or nested outputs and single unnamed scalar outputs.
* UNIQUE detects overlaps. ANY requires equal results. FIRST takes the earliest match.
  RULE ORDER and unaggregated COLLECT return matching results in document order.
  No match returns nil.
* Local required inputs and decisions. The compiler checks IDs, dependencies, cycles,
  column counts and FEEL syntax before evaluation. Each call computes only reachable
  prerequisites, once per call, without writing intermediate values to the caller's hash.
* The supported subset excludes imports, non-FEEL languages, other boxed expressions,
  aggregators, priority policies and default output entries. Unsupported instructions
  fail at load time. Type references remain metadata. The compiler does not implement
  general DMN type checking.

## XML extensions and failures

The namespace URI and case-sensitive local name identify each instruction. Attributes
are checked individually. Unknown instructions are rejected even in schema wildcards.
Presentation data in DMNDI is outside the execution graph. DTDs are rejected.

```ruby
engine = BPM::DMN::Engine.new do |config|
  config.use BPM::DMN::CamundaModeler
  config.attribute("urn:example", "id", on: "decision", as: :external_id, &:itself)
  config.element("urn:example", "note", on: "decision", as: :note, &:strip)
end
```

The example registers two Camunda Modeler metadata attributes on definitions and
two application metadata handlers. Custom handlers receive a string from an attribute
or a text-only leaf inside `extensionElements` on a decision or definitions. Read the
result from `extensions` on the owner. Use pure handlers and immutable metadata.

`BPM::DMN::InvalidDefinition` and `BPM::DMN::UnsupportedInstruction` identify structural failures.
They inherit from `BPM::DMN::SyntaxError`, which also covers FEEL compilation errors. Structural
diagnostics expose line and element information when available. Evaluation can raise
`BPM::DMN::EvaluationError` or a FEEL error.

## Sources

The model and tests derive from the [workflow-kit DMN gem](https://github.com/ekzobrain/workflow-kit/tree/e8d104fbf88f14981cfc2468a152e31d5b0783ce/dmn).
The XML compiler uses four unmodified files from the Object Management Group's
[DMN 1.3 specification](https://www.omg.org/spec/DMN/1.3/).
[DMN13.xsd](https://www.omg.org/spec/DMN/20191111/DMN13.xsd),
[DMNDI13.xsd](https://www.omg.org/spec/DMN/20191111/DMNDI13.xsd),
[DC.xsd](https://www.omg.org/spec/DMN/20180521/DC.xsd) and
[DI.xsd](https://www.omg.org/spec/DMN/20180521/DI.xsd) resolve locally.
See MIT-LICENSE for the Ruby source notice.
