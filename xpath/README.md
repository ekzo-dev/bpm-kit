# bpm-xpath

Use XPath 1.0 through Nokogiri without loading BPMN or FEEL.

```ruby
require "bpm/xpath"
BPM::XPath.evaluate("sum($lines/amount)", variables: {lines: [{amount: 2}, {amount: 3}]})
```

Register with `config.language BPM::XPath`. Set `default: true` only in
an XPath-based profile. For an explicit expression use
`language="http://www.w3.org/1999/XPath"`. XML namespace bindings come from
the expression. Each evaluation creates its own document rooted at
`/variables`. Simple field names become elements. Arrays use repeated
siblings. XPath variables bind numbers, booleans and strings as scalars,
hashes as elements and missing values as empty node sets. Use an explicit
boolean expression for a condition. One selected node returns its text and
other node sets return arrays of text values. XPath numbers use double
precision. Use FEEL for exact decimal arithmetic. The standalone provider has
no BPMN dependency. Remote documents and XPath 2.0 are unsupported.

## BPMN expressions

With this provider registered, `bpm-bpmn` binds the eight accessors from
[BPMN 2.0.2 §10.4.3](https://www.omg.org/spec/BPMN/2.0.2/PDF#page=255).
Use literal names. A prefix must resolve to the BPMN model namespace.

* `getDataObject('order')/items[2]/total` selects a field. Supply the enclosing
  process name first to read a parent object. Registered XML elements retain
  their namespace, so a child can use a prefix declared on the expression.
* `getDataInput('price') + getDataOutput('paid')` reads the current task.
* `getProcessProperty('tenant')`, `getActivityProperty('Verify', 'zone')`
  and `getEventProperty('arrival', 'code')` read declared properties.
* `getProcessInstanceAttribute('state')` and
  `getActivityInstanceAttribute('Verify', 'numberOfCompletedInstances')`
  read state and selected loop counters in the current execution tree.

Direct XPath variables also respect declared item types. For a boolean
`$approved`, the XML values `false` and `0` both yield a false condition.
A collection of registered XML elements can be queried with
`sum($orders/o:amount)`. The original XML stays in the checkpoint.

Unknown names yield an empty node set. A dynamic name or a foreign function
prefix fails compilation. The standalone `BPM::XPath.evaluate` has no execution
context and accepts none of those calls.
