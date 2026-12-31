# bpm-bpmn

Ruby 3.3+ BPMN compiler and in-memory process execution. The core requires Nokogiri,
Active Support, Fugit and [ruby-xsd](https://github.com/ekzo-dev/ruby-xsd). It loads no Rails application, expression interpreter or vendor profile.

```ruby
require "bpm/bpmn"

engine = BPM::BPMN::Engine.new
model = engine.compile(File.read("order.bpmn"))
run = engine.start(model, process_id: "order", variables: { order: 42 })
snapshot = run.serialize
resumed = engine.restore(model, execution_state: snapshot)
resumed.waiting_tasks.first.signal("received" => true)
```

This example expects a standard process with a waiting task. Cache the compiled definitions
per engine and source version. Keep the original XML for storage and editing. Every start and
restore creates a fresh context. Use the same engine for compilation and execution.

The [repository README](../README.md) includes a language example and the optional decision provider contract.
The supported subset covers process and embedded subprocess scopes, activities, sequence
flows, gateways and common events. The default engine has no extension handlers. Add them
through the builder passed to `BPM::BPMN::Engine.build`. Unsupported instructions fail during
compilation, including in runtime mode. See the repository README for supported features,
limitations, diagnostics and the extension API.

The [execution matrix](CONFORMANCE.md) describes the model reader, registered
bindings, timer and correlation contracts, reference corpus and known gaps.

## Data associations

A plain association copies one typed source. A transformation can combine
multiple sources by name or ID. Assignments run in XML order and preserve
unrelated target fields. Use `$order/items[2]/total` for an indexed field.
With the [XPath provider](../xpath/README.md#bpmn-expressions) the target can
also start with `getDataObject('order')`, `getDataInput('price')` or
`getProcessProperty('tenant')` when it matches the association target.
Indexes start at one. Arrays must already contain the selected position.
For registered XML payloads, select one existing child or attribute, such
as `$order/@o:revision`. The final value is validated before it reaches the
enclosing scope. A registered XSD can supply a global element, a named
complex type for a wrapped XML value, or a named simple type for a scalar.
Global elements take precedence over types of the same name.

The first available input set supplies the task inputs. Use `outputSetRefs`
and `inputSetRefs` inside the corresponding sets to constrain the output
alternatives. A reference can appear at either end of a pair. When both
ends specify rules they must agree. Checkpoints for paired tasks retain the
selected input index so a later repair cannot change the active rule.

## Data during an embedded subprocess

A member listed in `whileExecutingInputRefs` reads current values from the
enclosing scope. Required inputs still gate the initial start. An optional
input can arrive later. A member of `whileExecutingOutputRefs` publishes
local changes through its output associations while work continues. When
several result sets remain possible, only an output marked in all of them
is eligible. A later interruption leaves published data in place and
discards unpublished results.

Local associations support copies, transformations and ordered assignments.
A multi-source output can publish early when every source is available and
allowed in every eligible set. Worker streams and external stores require
host support.

## XML Schema and XPath

Register the root and imported schemas by target namespace. Register included
documents by the exact `schemaLocation` key, including any path components.

```ruby
engine = BPM::BPMN::Engine.new do |config|
  config.import "urn:orders", orders_xml
  config.import "urn:common", common_xml
  config.import "lines.xsd", lines_xml
end
```

The registry supplies all schema text. File and network hints in documents
are never fetched. The compiler builds validators once per compilation.
An XML assignment can use a predicate such as
`$order/line[@sku=$selected]/price/text()`. Scalar values are bound as
XPath variables. Exactly one writable node must match, and the final
document must satisfy its registered schema.

## Sources

The runtime and tests derive from the [workflow-kit BPMN gem](https://github.com/ekzobrain/workflow-kit/tree/e8d104fbf88f14981cfc2468a152e31d5b0783ce/bpmn).
See MIT-LICENSE for the original copyright and permission notice.

The five bundled XML schemas are unmodified normative files from the Object Management
Group's [BPMN 2.0.2 specification](https://www.omg.org/spec/BPMN/2.0.2/).
They are distributed separately from the Ruby source license and retain their original
provenance. The entry point is [BPMN20.xsd](https://www.omg.org/spec/BPMN/20100501/BPMN20.xsd).
It resolves [Semantic.xsd](https://www.omg.org/spec/BPMN/20100501/Semantic.xsd),
[BPMNDI.xsd](https://www.omg.org/spec/BPMN/20100501/BPMNDI.xsd),
[DC.xsd](https://www.omg.org/spec/BPMN/20100501/DC.xsd) and
[DI.xsd](https://www.omg.org/spec/BPMN/20100501/DI.xsd) locally.
