# DMN TCK for FEEL

Run the [DMN TCK](https://github.com/dmn-tck/tck) compliance levels 2 and 3
from the repository root with the development bundle installed.

```sh
bundle exec rake tck:feel
FILTER=0072-feel-in bundle exec rake tck:feel
TCK_PROFILE=diagnostic bundle exec rake tck:feel
STRICT=1 FILTER=0105-feel-math bundle exec rake tck:feel
bundle exec rake tck:compare
```

`cases/` holds the models (`.dmn`) and test cases (`*-test-*.xml`) at the
revision in `cases/REVISION` (Apache License 2.0, `cases/LICENSE`).

The [translator](runner.rb) converts boxed expressions to FEEL text and
compiles it with `version: "1.5"` to match the pinned models. It covers
contexts, invocations, lists, relations, function definitions, conditionals,
filters, iterations and decision tables with all hit policies. BKMs become
FEEL functions. Model names containing spaces, such as `Full Name`, are
escaped with backticks. The translator has no dependency on the DMN engine.
Its limitations include decision services, imports, external Java functions
and coercion to declared DMN types.

Both runners use the same [scoring profiles](../../../dmn/test/tck/README.md#shared-scoring-profiles)
and compare numbers with a tolerance below 0.00000001. The default profile
checks values. The diagnostic profile enables strict evaluation and requires
a domain exception for a result marked `errorResult="true"`.

| Profile | Pass / total | Expected failures | Report |
| --- | ---: | --- | --- |
| values | 3,306 / 3,407 | [expected_failures.txt](expected_failures.txt) | `feel/tmp/tck_results.tsv` |
| diagnostic | 3,244 / 3,407 | [diagnostic_failures.txt](diagnostic_failures.txt) | `feel/tmp/diagnostic/tck_results.tsv` |

A new failure, a changed status, a missing listed case or an unexpected pass
fails the check. `STRICT=1` also fails on known gaps in either profile.
`FILTER` matches a substring of the relative test XML path. Filtered reports
use a separate `filtered/` subdirectory. Empty selections fail.

After reviewing changes, use `bundle exec ruby feel/test/tck/run.rb --accept`
to refresh the full baseline for the selected `TCK_PROFILE`. Review the diff.
Use `rake tck:compare` to [compare results by file and ID](../../../dmn/test/tck/README.md#regression-checks-and-reports)
against DMN 1.5 in the same profile.
