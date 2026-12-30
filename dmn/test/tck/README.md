# DMN engine conformance tests

Run from the repository root with the development bundle installed. All three corpora
are available offline.

```sh
bundle exec rake tck:dmn
DMN_VERSION=1.5 FILTER=0111-first bundle exec rake tck:dmn
TCK_PROFILE=diagnostic bundle exec rake tck:dmn
STRICT=1 FILTER=0105-feel-math bundle exec rake tck:dmn
bundle exec rake tck:compare
bundle exec rake tck
```

## Shared scoring profiles

The [FEEL translator](../../../feel/test/tck/README.md) and DMN engine share
[test value decoding](../../../test/tck/values.rb) and [scoring](../../../test/tck/profile.rb).
Each runner sets FEEL options locally. Input validation, table policies and
allowed values apply in both profiles. The DMN engine also applies the
[selected diagnostic policy](../../README.md#conformance) to result conversions.

* `TCK_PROFILE=values` (default) evaluates with strict FEEL diagnostics disabled.
  A result flagged `errorResult="true"` with an explicit expected null accepts
  either a returned null or a domain evaluation exception.
* `TCK_PROFILE=diagnostic` enables strict FEEL evaluation, including null
  argument checks. A flagged result requires a domain evaluation exception.
* Both profiles reject a non-null return for a flagged result. If the expected
  element is absent, only a flagged result with a domain exception can pass.
  An ordinary expected null requires a returned null. A lookup failure, syntax
  error or unsupported instruction cannot satisfy an expected error. Unexpected
  Ruby exceptions abort the run.

Section 10.3.2.16 of [OMG DMN 1.3](https://www.omg.org/spec/DMN/1.3/PDF#page=146)
and [OMG DMN 1.5](https://www.omg.org/spec/DMN/1.5/PDF#page=143) requires a
built-in function to return null for arguments outside its domain and
recommends reporting diagnostics where appropriate. The
[TCK schema](https://github.com/dmn-tck/tck/blob/83608b156ec261462f55d9826ea11bc44f3d9c7d/TestCases/testCases.xsd#L36-L41)
records the expected value and the error flag separately. All flagged results
in our pinned corpora specify an expected null. Scoring is a local policy.
The [Camunda Scala runner](https://github.com/dmn-tck/tck/blob/83608b156ec261462f55d9826ea11bc44f3d9c7d/runners/dmn-tck-runner-camunda-dmn-scala/src/test/java/org/omg/dmn/tck/runner/camunda/DmnScalaTCKTest.java#L201-L219)
compares returned values and accepts expected exceptions. The
[jDMN runner](https://github.com/dmn-tck/tck/blob/83608b156ec261462f55d9826ea11bc44f3d9c7d/runners/dmn-tck-runner-jdmn/src/test/java/org/omg/dmn/tck/runner/jdmn/JDMNTckTest.java#L127-L139)
also checks reported errors.

## Regression checks and reports

`rake tck:dmn` checks every file, case ID, outcome and reason against
`baseline-<version>.tsv` or `diagnostic-<version>.tsv`. An improvement,
regression, new case, missing case or changed failure category requires review.
`STRICT=1` additionally requires every selected case to pass under the chosen
profile. `FILTER` matches a substring of the relative test file path. An empty
selection fails. To refresh the chosen profile after reviewing all three suites,
run `bundle exec ruby dmn/test/tck/run.rb --accept` with no filters, version
selection or `STRICT=1`. Inspect the resulting diff before committing it.

Reports go to `dmn/tmp/` for values and `dmn/tmp/diagnostic/` for diagnostics.
Filtered runs use a `filtered/` subdirectory. Each run writes
`tck-<version>.tsv` with case IDs, diagnostics and model features, plus
`tck-<version>-features.tsv` with counts by XML construct.

`rake tck:compare` runs the full FEEL and DMN 1.5 suites in separate processes
and joins their reports by relative XML path and case ID in `comparison-1.5.tsv`.
The corpora have different revisions. A shared ID identifies a corresponding
test and does not guarantee byte-for-byte identical fixtures.

| Profile | Both pass | Only FEEL passes | Only DMN passes among shared IDs | Neither passes | Additional DMN cases passing |
| --- | ---: | ---: | ---: | ---: | ---: |
| values | 3,306 | 0 | 83 | 18 | 32 / 32 |
| diagnostic | 3,258 | 0 | 81 | 68 | 32 / 32 |

Each edition has 18 unsupported external Java calls in both profiles.
[Diagnostic differences](../../CONFORMANCE.md#strict-diagnostics) account for
the remaining cases that pass only in the values profile.

| Edition | Diagnostic pass / total | Unexpected exception | Missing exception |
| --- | ---: | ---: | ---: |
| 1.3 | 2,941 / 3,003 | 32 | 12 |
| 1.4 | 3,186 / 3,250 | 33 | 13 |
| 1.5 | 3,371 / 3,439 | 34 | 16 |

## Results

These numbers are regression baselines for the values profile. They provide no
certification under [OMG DMN 1.3](https://www.omg.org/spec/DMN/1.3/PDF),
[OMG DMN 1.4](https://www.omg.org/spec/DMN/1.4/PDF) or
[OMG DMN 1.5](https://www.omg.org/spec/DMN/1.5/PDF).
The two editions share many cases and their counts should be read independently.

| XML | TCK folder | Cases | Pass | Fail | Compile error | Unsupported |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| 1.3 | Level 2 | 116 | 116 | 0 | 0 | 0 |
| 1.3 | Level 3 | 2,887 | 2,869 | 0 | 0 | 18 |
| 1.3 | Total | 3,003 | 2,985 | 0 | 0 | 18 |
| 1.4 | Level 2 | 116 | 116 | 0 | 0 | 0 |
| 1.4 | Level 3 | 3,134 | 3,116 | 0 | 0 | 18 |
| 1.4 | Total | 3,250 | 3,232 | 0 | 0 | 18 |
| 1.5 | Level 2 | 116 | 116 | 0 | 0 | 0 |
| 1.5 | Level 3 | 3,323 | 3,305 | 0 | 0 | 18 |
| 1.5 | Total | 3,439 | 3,421 | 0 | 0 | 18 |

125 of 126 test files for 1.3, 142 of 143 for 1.4 and 171 of 172 for 1.5
pass in full. Large literal-expression suites have a disproportionate effect
on the overall case count. For example, the 1.5 arithmetic file alone has 1,087 cases.

### Coverage of decision models

Each row counts cases whose primary model contains the element in its DMN
namespace. The groups overlap. A model may use a construct in another decision
that the case never evaluates. A dash means the corpus has no such primary model.

| Model contains | Passing / total 1.3 | Passing / total 1.4 | Passing / total 1.5 |
| --- | ---: | ---: | ---: |
| Decision table | 102 / 102 | 102 / 102 | 102 / 102 |
| Required decision | 109 / 109 | 141 / 141 | 179 / 179 |
| Input data | 704 / 704 | 707 / 707 | 392 / 392 |
| Item definition | 754 / 754 | 785 / 785 | 804 / 804 |
| Output values | 46 / 46 | 46 / 46 | 46 / 46 |
| Default output entry | 19 / 19 | 19 / 19 | 19 / 19 |
| Business knowledge model | 87 / 87 | 90 / 90 | 106 / 106 |
| Context | 139 / 157 | 172 / 190 | 240 / 258 |
| Decision service | 91 / 91 | 94 / 94 | 109 / 109 |
| Import | 3 / 3 | 3 / 3 | 57 / 57 |
| Invocation | 47 / 47 | 50 / 50 | 62 / 62 |
| Function definition | 22 / 40 | 22 / 40 | 22 / 40 |
| List | 19 / 19 | 19 / 19 | 21 / 21 |
| Relation | 4 / 4 | 4 / 4 | 4 / 4 |
| Conditional | — | 3 / 3 | 3 / 3 |
| Filter | — | 4 / 4 | 4 / 4 |
| For | — | 2 / 2 | 2 / 2 |
| Some | — | 5 / 5 | 5 / 5 |
| Every | — | 5 / 5 | 5 / 5 |

### Remaining differences

The 18 cases of `0076-feel-external-java` account for all unsupported
cases in each edition. The compiler rejects external Java execution.
All other cases pass under `values`. The diagnostic profile additionally
reports differences in error signaling for arithmetic, null arguments,
boolean operations, property lookup and type conversions. The detailed
results remain in the profile-specific reports.

## Model execution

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
  0.00000001.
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
* [DMNv1.4](https://github.com/dmn-tck/tck/tree/adc63514b60011c6b9d8fd9b08704ca31efba1b6/TestCases)
  is stored in `cases-1.4/` (147 models and 143 test files). All paths and
  file contents were verified against the upstream Git tree.
* [DMN 1.5 corpus](https://github.com/dmn-tck/tck/tree/83608b156ec261462f55d9826ea11bc44f3d9c7d/TestCases)
  contains 211 models and 172 test files. Unchanged folders are shared with
  [the FEEL corpus](../../../feel/test/tck/README.md) at revision `0456e1a2fa5b`.
  Complete folders in `cases-1.5/` add or replace the decision service and import
  suites. The combined files were verified byte for byte against the pinned archive.
  The unit test checks a SHA-256 digest over sorted relative paths and original
  bytes, each followed by a zero byte. When updating a corpus, calculate the new
  digest independently from the upstream archive and verify the assembled files.
