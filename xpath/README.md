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
precision. Use FEEL for exact decimal arithmetic. No XPath extension functions,
remote documents, XPath 2.0 or arbitrary XML updates are supplied.
