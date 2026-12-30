# DMN 1.6 execution review

This review covers clauses 6–11 of the [final OMG DMN 1.6 specification](https://www.omg.org/spec/DMN/1.6/).
It describes the Ruby execution engine. It makes no claim of formal certification.
The [pinned TCK suites](test/tck/README.md) execute original models from editions
1.3, 1.4 and 1.5. No separate 1.6 release was found in the
[upstream TCK](https://github.com/dmn-tck/tck/tags) during this review.

## What the tests establish

| Clause | Execution path and evidence | Boundaries |
| --- | --- | --- |
| [6.2–6.3, requirements and definitions](https://www.omg.org/spec/DMN/1.6/PDF#page=31) | [Compiler tests](test/compiler_test.rb) cover namespace selection, XML schemas, extensions and invalid references. [Graph tests](test/graph_test.rb) cover imports, knowledge models, cycles, input decisions and service boundaries. | The host supplies imports by namespace. Diagram layout, authority and business metadata have no executable semantics here. There is no diagram editor or round-trip XML exporter. |
| [7.2–7.3, decision logic](https://www.omg.org/spec/DMN/1.6/PDF#page=62) | [Execution tests](test/execution_test.rb) cover types, constraints, conversions, named bindings, invocation and closures. [1.6 XML tests](test/dmn_16_test.rb) combine typed inputs, dependencies and boxed FEEL. | The model language determines the expression edition, including across imports. Foreign language URIs and unknown extension instructions fail compilation by default. See the diagnostic limitations below. |
| [8.2–8.3, tables](https://www.omg.org/spec/DMN/1.6/PDF#page=78) | [Policy tests](test/compiler_test.rb) and [output tests](test/execution_test.rb) cover all seven hit policies, defaults, output domains, repeated values and all four collect operators. ANY and ranked outputs use FEEL equality. MIN and MAX find comparable extrema in one pass. | FEEL SUM requires numbers. B-FEEL SUM skips other values. Aggregations require one output. Rankings use literal output values, including temporal literals. There is no static analysis of all possible rule gaps or overlaps. |
| [9.2–9.5, S-FEEL](https://www.omg.org/spec/DMN/1.6/PDF#page=93) | The same FEEL URI covers S-FEEL. [1.6 table tests](test/dmn_16_test.rb) exercise a unary domain and an interval through a service. The [TCK](test/tck/README.md) covers comparisons, wildcards, lists of tests and negation. | There is no separate validator to restrict an expression to the S-FEEL subset. |
| [10.2, 10.4–10.5, boxed expressions and services](https://www.omg.org/spec/DMN/1.6/PDF#page=99) | [Execution tests](test/execution_test.rb) exercise context, list, relation, functions, invocation, conditional, filter, for, some and every. [1.6 XML tests](test/dmn_16_test.rb) exercise imported editions, unary tests, named overloads and service invocation. | The public service API returns a hash of named outputs. Inside FEEL a single output is unwrapped. |
| [10.3, FEEL](https://www.omg.org/spec/DMN/1.6/PDF#page=112) | [FEEL 1.6 tests](../feel/test/feel/dmn_16_test.rb) exercise the standard examples, failures, version isolation, first-class functions and syntax tree round trips. [Semantic tests](../feel/test/feel/dmn_semantics_test.rb) cover ranges, filters and temporal comparisons. | Compilation is deterministic. Standalone multi-word references require backticks. The DMN compiler escapes declared XML names. The host supplies Ruby input values. There is no automatic conversion from arbitrary XSD-typed XML data per §10.3.3. |

For compound OUTPUT ORDER tables the engine follows [§8.2.11.1](https://www.omg.org/spec/DMN/1.6/PDF#page=85),
which explicitly describes left-to-right ranking. This is more permissive than
the single-output restriction in [§10.3.2.10](https://www.omg.org/spec/DMN/1.6/PDF#page=130).
Equal priorities retain rule order.

## Edition changes

* A single open null boundary in 1.3 and 1.4 denotes an unbounded interval.
  Editions 1.5 and 1.6 return null for this expression. The strings
  `range("[2..)")` and `range("(..2)")` omit one endpoint entirely, as allowed
  by [grammar rule 66](https://www.omg.org/spec/DMN/1.6/PDF#page=116).
* [Rule 68](https://www.omg.org/spec/DMN/1.6/PDF#page=146) adds `context...key`.
  The implementation visits entries in order, then descends into their values,
  including contexts in lists. A match with a null value contributes one item.
* [Tables 66–67](https://www.omg.org/spec/DMN/1.6/PDF#page=145) expose temporal
  `.value`. A date represents UTC midnight. An unzoned date-time uses its
  clock fields as UTC for a deterministic epoch value. A time uses seconds
  from local midnight. Durations use seconds or months according to their kind.
* [Table 73](https://www.omg.org/spec/DMN/1.6/PDF#page=151) adds numeric
  identity for `number` and a three-argument `date and time`. The third
  argument accepts an offset or IANA zone with an unzoned time.
  The numeric `time` constructor truncates fractional components under note 2.
  String conversion preserves fractional seconds.
* [§10.3.4.5](https://www.omg.org/spec/DMN/1.6/PDF#page=158) adds one-argument
  rounding. The [1.5 signatures](https://www.omg.org/spec/DMN/1.5/PDF#page=153)
  require the scale. In 1.6 only an omitted scale defaults to zero.

A separate migration experiment switched only the MODEL and FEEL edition URIs
in memory for the 1.5 corpus, including imported sources. Of 3,439 cases, 3,420
kept passing and 18 still required Java. One expectation changed in
`0007-date-time` case `001`, decision `Time3`. Numeric seconds `1.3` become
`1` in 1.6. This experiment measures compatibility with 1.5 expectations.
It is excluded from all official fixture counts and baselines.

## B-FEEL

[Clause 11](https://www.omg.org/spec/DMN/1.6/PDF#page=179) defines a second
expression language for DMN 1.6. FEEL is the default. The following cases
have local regression tests independent of the pinned 1.3–1.5 TCK suites.

| Clauses | Coverage |
| --- | --- |
| 11.1 | [XML tests](test/bfeel_test.rb) cover language selection on models and expressions, imports, service calls, warnings and rejection of the URI on earlier editions or as a type language. |
| 11.2 | [Operator tests](../feel/test/feel/bfeel_test.rb) cover incompatible comparisons, logical operators, range membership, unary tests and boolean built-ins. |
| 11.3 | Numeric functions default to zero. Numeric aggregates other than count skip incompatible items. A table uses its model's language for COLLECT SUM. |
| 11.4–11.8 | [Function tests](../feel/test/feel/bfeel_test.rb) exercise defaults for strings, time, date, date-time, durations, collections and the empty range. Mode ignores non-numeric entries. |
| 11.9–11.11 | Both evaluation paths test arithmetic conversions, including string precedence, mixed numeric types, dates, durations and exponentiation. |

The engine applies ordinary FEEL arithmetic first, then the conversions in
clause 11. Where the specification leaves the fallback ambiguous, a division
by zero returns zero in the result's unit and a non-real power returns zero.
Both produce warnings. An invalid generic `duration` defaults to zero months.
Context-producing built-ins use an empty context. Functions with an
undetermined result type (`min`, `max` and `get value`) keep FEEL behavior.
The dialect leaves variable references and application functions unchanged.
See the [FEEL examples](../feel/README.md#b-feel) and [DMN API](README.md#b-feel).

## Strict diagnostics

The values profile passes every executable case in all three suites.
The diagnostic profile also compares whether evaluation raises a domain
exception with the TCK `errorResult` flag. The following counts exclude the
18 external Java cases per edition. Each row groups actual failures in the
per-edition diagnostic TSV, with no case-specific behavior in either runner.

| TCK folders | Observed behavior in strict mode | 1.3 | 1.4 | 1.5 |
| --- | --- | ---: | ---: | ---: |
| 0105, 0077, 0078 | Null arithmetic and division by zero raise. The cases expect an ordinary null. | 12 | 12 | 12 |
| 0064, 0065 | Non-boolean operands of `and` or `or` raise a type error. | 16 | 16 | 16 |
| 0069 | Missing fields in filters and projections raise. | 4 | 4 | 4 |
| 0082, 1157 | An incomplete typed context or a non-singleton list for a scalar raises. | 0 | 1 | 2 |
| **Unexpected exception** | | **32** | **33** | **34** |
| 0051, 0063, 0094 | Negative square root, insufficient samples for standard deviation and an empty product return null. The cases request an exception. | 4 | 5 | 5 |
| 0059, 0060 | `all(null)` and `any(null)` propagate null under three-valued logic. | 4 | 4 | 4 |
| 0057, 0071, 0072 | Paths through null and null comparisons in `between` and interval membership propagate null. | 4 | 4 | 7 |
| **Missing exception** | | **12** | **13** | **16** |
| **Total** | | **44** | **46** | **50** |

An invalid temporal literal, an invalid iteration range, calling null, an
out-of-domain logarithm and a missing argument list for numeric aggregates
now produce diagnostics. [Strict-mode tests](../feel/test/feel/strict_test.rb)
distinguish missing arguments from valid empty lists. For instance, `product()`
is missing its input, while [table 76](https://www.omg.org/spec/DMN/1.6/PDF#page=156)
defines a null result for `product([])`.

[DMN 1.6 §7.3.8](https://www.omg.org/spec/DMN/1.6/PDF#page=73) describes collecting
diagnostics and returning null on semantic errors, with strict evaluation
halting at the first error. The current DMN API exposes strict errors as Ruby
exceptions. A caller can pass `warnings:` to collect FEEL warnings across
evaluated dependencies. A warning can include an expression and source span.
Boxed calls and table aggregates can lack that span. There is no structured
report identifying the owning decision and rule yet.

External Java, PMML and ONNX execution are outside this review. [Clause 2.1](https://www.omg.org/spec/DMN/1.6/PDF#page=11)
makes these optional for level 3.
