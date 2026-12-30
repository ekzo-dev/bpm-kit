# bpm-dmn

Compile a DMN 1.3, 1.4, 1.5 or 1.6 XML document into a reusable decision model. The gem uses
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

* Literal FEEL expressions and decision tables support input and output domains,
  default output entries, single unnamed outputs and named outputs. Dotted output
  names build nested hashes. A literal decision with a variable returns a hash
  keyed by its variable name. Dependencies see the raw value.
* UNIQUE rejects overlaps, ANY requires equal results and FIRST stops on the first
  match. PRIORITY and OUTPUT ORDER use ordered literal output values. RULE ORDER
  and plain COLLECT preserve rule order. COLLECT supports SUM, MIN and
  MAX over mutually comparable FEEL values, and COUNT on one output. ANY and
  ordered policies use FEEL equality, including for temporal values. No match returns the default if present, otherwise nil.
* Boxed contexts, lists, relations, functions and invocations execute directly.
  Schemas that define them also support conditional, filter, for, some and every.
  A context evaluates entries in order. A last unnamed entry supplies its result.
* Item definitions support forward references, nested components, collections,
  allowed values, unary constraints and function signatures. The engine checks
  declared inputs when used and coerces typed bindings and results, including
  singleton lists and date to date and time at UTC midnight. FEEL `instance of`
  uses model-local types without enforcing the allowed value domain.
* Each call evaluates the reachable dependencies with its own cache. Compiled
  models are reusable. Look up a decision with `decision_by_id` or
  `decision_by_name`. A decision without an XML ID has the lookup key
  `name:<decision name>`. XML references still require actual IDs.

## Imports, knowledge models and services

Pass an explicit hash of model namespace URIs to XML sources or models compiled
by the same engine. The compiler does not open `locationURI`, access the network
or search a filesystem. It links declarations before checking the graph, allowing
mutual imports and rejecting cyclic computations and type definitions.

```ruby
engine = BPM::DMN::Engine.new(strict: true)
model = engine.compile(order_xml, imports: { "urn:prices" => price_xml })
model.evaluate("total", variables: { quantity: 3 },
  inputs_by_namespace: { "urn:prices" => { amount: 14 } })
model.invoke("Quote service", variables: { quantity: 3 })
```

A named import supplies a context under its alias. A namespace-qualified input
can supply an imported decision as well as an input data element. A nested input
hash under an alias is specific to that import path, even if different paths reach
the same document. Unqualified names from multiple dependencies must be unambiguous.

`model.invoke(name, variables:, inputs_by_namespace:)` calls a business knowledge
model (BKM) or a decision service by name. BKM arguments use parameter names.
Service inputs supply the declared input data and input decisions. An input
decision replaces its normal computation inside this invocation. The service
returns a hash keyed by output decision names. Within FEEL a service with one
output returns its scalar or structured value directly.

## Conformance

Each root namespace selects a bundled XSD, diagram namespace and FEEL URI.
DMN 1.6 also recognizes the [B-FEEL expression language](#b-feel).
Rules match namespace URIs, including on nested instructions. The default engine
rejects unknown language URIs, unregistered extensions and external Java, PMML and ONNX
execution. Diagram and business metadata do not affect evaluation. Schema hints
never control schema loading. This implementation covers a subset of DMN and
does not claim an OMG conformance level.

The default engine inherits FEEL diagnostics. `Engine.new(strict: true)` enables
strict FEEL diagnostics for that engine and reports invalid null arithmetic
and function arguments as evaluation errors. Logical null propagation remains
available. When a typed expression or decision result cannot be converted to
its declared shape, strict mode raises `BPM::DMN::TypeMismatch`, a subclass of
`EvaluationError`. Lenient evaluation returns null for that result. For example,
a singleton list converts to its scalar element, while a two-element list
cannot produce a scalar. Input binding, allowed values and table policies
remain enforced in both modes.

The compiler reads the DMN edition (1.3 through 1.6) from the XML model
namespace and passes it to [FEEL](../feel/README.md#feel-versions) when
compiling expressions and unary tests. Each imported model keeps its own
version. DMN 1.3 and 1.4 treat a single open null endpoint as unbounded.
DMN 1.5 and 1.6 return null for that interval. Version 1.6 adds recursive
property lookup, temporal values and additional function signatures.

The compiler escapes multi-word names declared in the XML, such as an input
named `unit price`, before parsing expressions. Adding keys to the input data
at evaluation time cannot change the parse. Use backticks to reference
undeclared names with spaces. [Optional FEEL functions](../feel/README.md#extensions)
are configured separately from XML extensions.

Run `bundle exec rake tck:dmn` from the repository root. See the
[DMN TCK results, gaps and commands](test/tck/README.md) for the independent
1.3, 1.4 and 1.5 suites. The [DMN 1.6 execution review](CONFORMANCE.md)
maps clauses 6–11 to code, tests and remaining gaps. The repository has
no dedicated upstream TCK corpus for 1.6.

## B-FEEL

DMN 1.6 selects [B-FEEL](../feel/README.md#b-feel) explicitly through
`expressionLanguage`. A literal expression or unary test may override its
model's default. Each imported model selects its own language. The default
remains FEEL. `typeLanguage` is independent and rejects the B-FEEL URI.

```ruby
xml = <<~XML
  <definitions xmlns="https://www.omg.org/spec/DMN/20240513/MODEL/"
               name="Pricing" namespace="urn:pricing"
               expressionLanguage="https://www.omg.org/spec/DMN/20240513/B-FEEL/">
    <decision id="net" name="Net price">
      <literalExpression><text>price - discount</text></literalExpression>
    </decision>
  </definitions>
XML

model = BPM::DMN::Engine.new(strict: true).compile(xml)
warnings = []
model.evaluate("net", variables: { price: 100, discount: nil }, warnings: warnings) # => 100
warnings.map(&:reason) # => [:null_operand]
```

Pass a fresh `warnings:` array to `evaluate`, `invoke`, `Engine#decide` or
`BPM::DMN.decide` to collect FEEL warnings across the call's dependencies.
Each warning includes a reason and message, with an expression and position
when available. A strict engine still enforces the declared types and
table constraints. In a B-FEEL model, COLLECT SUM ignores non-numeric
outputs after type checks. COUNT counts every matched rule. The table
uses its model's language even if an output has an explicit local override.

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
The registry also accepts an explicit `metadata_attribute(uri, name, on:)` or
`metadata_element(uri, name, on:)` for a known, ignorable vendor field. The latter
skips its entire subtree inside `extensionElements`. Register it only for metadata.
`feel_type_language(uri)` permits another bundled FEEL revision in `typeLanguage`
without changing the XML vocabulary or the expression language.

`BPM::DMN::InvalidDefinition` and `BPM::DMN::UnsupportedInstruction` identify structural failures.
They inherit from `BPM::DMN::SyntaxError`, which also covers FEEL compilation errors. Structural
diagnostics expose line and element information when available. Evaluation can raise
`BPM::DMN::EvaluationError` or a FEEL error.

## Sources

The model and tests derive from the [workflow-kit DMN gem](https://github.com/ekzobrain/workflow-kit/tree/e8d104fbf88f14981cfc2468a152e31d5b0783ce/dmn).
The XML compiler uses unmodified schemas from the Object Management Group. The
[DMN 1.3 specification](https://www.omg.org/spec/DMN/1.3/) supplies
[DMN13.xsd](https://www.omg.org/spec/DMN/20191111/DMN13.xsd) and
[DMNDI13.xsd](https://www.omg.org/spec/DMN/20191111/DMNDI13.xsd). The
[DMN 1.5 specification](https://www.omg.org/spec/DMN/1.5/) supplies
[DMN15.xsd](https://www.omg.org/spec/DMN/20230324/DMN15.xsd) and
[DMNDI15.xsd](https://www.omg.org/spec/DMN/20230324/DMNDI15.xsd).
[DMN 1.4](https://www.omg.org/spec/DMN/1.4/) supplies
[DMN14.xsd](https://www.omg.org/spec/DMN/20211108/DMN14.xsd) and reuses DMNDI13.
[DMN 1.6](https://www.omg.org/spec/DMN/1.6/) supplies
[DMN16.xsd](https://www.omg.org/spec/DMN/20240513/DMN16.xsd) and reuses DMNDI15.
All versions import the common diagram schemas
[DC.xsd](https://www.omg.org/spec/DMN/20180521/DC.xsd) and
[DI.xsd](https://www.omg.org/spec/DMN/20180521/DI.xsd) locally.
See MIT-LICENSE for the Ruby source notice.
