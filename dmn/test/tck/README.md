# DMN engine conformance tests

Run from the repository root with the development bundle installed. Both corpora
are available offline. The FEEL suite has its own translator and baseline.

```sh
bundle exec rake tck:dmn
DMN_VERSION=1.5 FILTER=0111-first bundle exec rake tck:dmn
STRICT=1 bundle exec rake tck:dmn
bundle exec rake tck:feel
bundle exec rake tck
```

The normal DMN task checks every file, case ID, outcome and reason against
`baseline-1.3.tsv` and `baseline-1.5.tsv`. An improvement, regression, new case,
missing case or changed failure category requires review. Unexpected Ruby errors
abort the run. `STRICT=1` also fails if any selected case is unsuccessful.
`FILTER` matches a substring of the relative test file path. An empty selection
fails. Run `bundle exec ruby dmn/test/tck/run.rb --accept` only after reviewing
all changes to both full suites. Inspect the resulting diff before committing it.

Each execution writes `dmn/tmp/tck-<version>.tsv` with case IDs, diagnostics and
model features. The companion `tck-<version>-features.tsv` counts test files and
outcomes by XML construct. Filtered runs write to `dmn/tmp/filtered/`.

## Results

These numbers are regression baselines. They provide no certification under
[OMG DMN 1.3](https://www.omg.org/spec/DMN/1.3/PDF) or
[OMG DMN 1.5](https://www.omg.org/spec/DMN/1.5/PDF).
The two editions share many cases and their counts should be read independently.

| XML | TCK folder | Cases | Pass | Fail | Compile error | Unsupported |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| 1.3 | Level 2 | 116 | 107 | 9 | 0 | 0 |
| 1.3 | Level 3 | 2,887 | 2,795 | 74 | 0 | 18 |
| 1.3 | Total | 3,003 | 2,902 | 83 | 0 | 18 |
| 1.5 | Level 2 | 116 | 107 | 9 | 0 | 0 |
| 1.5 | Level 3 | 3,323 | 3,219 | 86 | 0 | 18 |
| 1.5 | Total | 3,439 | 3,326 | 95 | 0 | 18 |

105 of 126 test files for 1.3 and 144 of 172 for 1.5 pass in full. Large
literal-expression suites have a disproportionate effect on the overall case
count. For example, the 1.5 arithmetic file alone has 1,087 cases.

### Coverage of decision models

Each row counts cases whose primary model contains the element in its DMN
namespace. The groups overlap. A model may use a construct in another decision
that the case never evaluates. A dash means the corpus has no such primary model.

| Model contains | Passing / total 1.3 | Passing / total 1.5 |
| --- | ---: | ---: |
| Decision table | 102 / 102 | 102 / 102 |
| Required decision | 109 / 109 | 171 / 179 |
| Item definition | 754 / 754 | 802 / 804 |
| Output values | 46 / 46 | 46 / 46 |
| Default output entry | 19 / 19 | 19 / 19 |
| Business knowledge model | 87 / 87 | 104 / 106 |
| Context | 139 / 157 | 235 / 258 |
| Decision service | 91 / 91 | 107 / 109 |
| Import | 3 / 3 | 57 / 57 |
| Invocation | 47 / 47 | 60 / 62 |
| Function definition | 22 / 40 | 22 / 40 |
| List | 19 / 19 | 21 / 21 |
| Relation | 4 / 4 | 4 / 4 |
| Conditional | — | 3 / 3 |
| Filter | — | 4 / 4 |
| For | — | 2 / 2 |
| Some | — | 5 / 5 |
| Every | — | 5 / 5 |

### Remaining differences

* The external Java model `0076` accounts for all 18 unsupported cases per
  edition. The compiler rejects external code execution. No other model in
  either corpus fails to compile.
* In 1.5, 37 evaluated cases lack an expected error, 55 raise an unexpected
  evaluation error and 3 return an incorrect value. The corresponding 1.3 counts
  are 23, 53 and 7. The suites exercise FEEL as well as model execution.
* Level 2 expects null for division by zero and eight arithmetic expressions
  with null in `0105-feel-math`. Level 3 expects errors on null arithmetic in
  `0100-arithmetic`. Both run under the same strict engine policy. The eight
  null cases passed under the original policy that treated null operands as
  warnings. The strict profile now reports them as failures.
* In 1.5, the two nonpassing cases in models with BKMs, services and invocations
  are `0082/decision_context_03` and `1157/002_a`. Expected results are null.
  Type validation rejects a missing context field and conversion of a list
  with two strings to a scalar. Other differences involve FEEL equality,
  list filters, logical operations and built-in function diagnostics.

## Execution and scoring

* The runner parses each test envelope by namespace. It loads the referenced
  file from `modelName` and sends its original bytes to `BPM::DMN::Engine#compile`
  once per test file. Imports are resolved by namespace from sibling models.
  Decisions run through `Engine#decide`, BKMs and services through
  `Definitions#invoke`. Qualified inputs retain the supplied namespace. Only
  test inputs populate variables. The inventory reads model tags separately
  for reporting. No XML is rewritten or translated to another language.
* The [test profile](runner.rb) registers specific Trisotech, Drools, BFS and
  embedded TCK metadata fields. It opts into the FEEL 1.6 type language used
  by one declaration in the 1.5 model `1157`. The base engine rejects foreign
  metadata and mixed language revisions by default. Schema hints are inert.
* Each case passes only if every result matches. The adapter unwraps the public
  API's named binding for a literal decision with a variable. It compares all keys
  in contexts, list order, typed temporal values and numeric differences below
  0.00000001. The test engine enables strict FEEL evaluation locally. Only a
  domain evaluation exception satisfies `errorResult="true"`. A null value,
  missing decision, compilation failure or unexpected Ruby exception cannot pass
  a negative test.
* `UNSUPPORTED` records a rejected instruction or unsupported invocation contract.
  `COMPILE_ERROR` records other model or expression compilation failures. `FAIL`
  records evaluation, lookup and comparison failures. A rejected model affects
  every case in its file. The runner never falls back to the FEEL translator.

## Corpus provenance

The [DMN TCK](https://github.com/dmn-tck/tck) fixtures retain their Apache 2.0
licenses. The suite includes every `.dmn` and `.xml` file from the two compliance
directories at the pinned revisions. Examples and non-compliant folders are outside
these suites. The fixtures are excluded from the gem package.

* [DMNv1.3](https://github.com/dmn-tck/tck/tree/92fb3a16a37b51e471d2d98b42ffc65893414adc/TestCases)
  is stored in `cases-1.3/` (130 models and 126 test files).
* [DMN 1.5 corpus](https://github.com/dmn-tck/tck/tree/83608b156ec261462f55d9826ea11bc44f3d9c7d/TestCases)
  contains 211 models and 172 test files. Unchanged folders are shared with
  [the FEEL corpus](../../../feel/test/tck/README.md) at revision `0456e1a2fa5b`.
  Complete folders in `cases-1.5/` add or replace the decision service and import
  suites. The combined files were verified byte for byte against the pinned archive.
  The unit test checks a SHA-256 digest over sorted relative paths and original
  bytes, each followed by a zero byte. When updating a corpus, calculate the new
  digest independently from the upstream archive and verify the assembled files.
