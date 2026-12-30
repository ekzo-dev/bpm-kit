# BPMN comparison

Run from the repository root with the original workflow-kit checkout next to this
repository. The baseline uses a separate bundle to isolate its XML and DMN libraries.
The BPM Kit implementation and normal tests can run without the original checkout.

```sh
BUNDLE_GEMFILE=benchmark/Gemfile.kit bundle install
BUNDLE_GEMFILE=benchmark/Gemfile.kit ITERATIONS=4 SAMPLES=1 SIZES=16 bundle exec ruby benchmark/compare.rb kit
ITERATIONS=4 SAMPLES=1 SIZES=16 bundle exec ruby benchmark/compare.rb bpm
BUNDLE_GEMFILE=benchmark/Gemfile.kit bundle exec ruby benchmark/compare.rb kit
bundle exec ruby benchmark/compare.rb bpm
```

The default run reports the median of five samples after two warm-ups. Each sample
measures 40 calls for validation, runtime compilation and restore. Sequential loops
run twice for 16 items and once for 64 and 256 items per sample. Each loop verifies
the entire output collection. The clock is monotonic. Allocations come from
`GC.stat(:total_allocated_objects)` and exclude native XML allocations.

Local run on Ruby 3.4.11, x86_64 macOS, with baseline `e8d104f` and the corresponding FEEL
interpreter in each bundle. Times and allocations are per operation.

| Operation | workflow-kit ms | bpm-kit ms | workflow-kit objects | bpm-kit objects |
| --- | ---: | ---: | ---: | ---: |
| Validate XML | 3.2606 | 3.1012 | 8,568 | 6,174 |
| Compile runtime XML | 1.2453 | 1.2273 | 4,110 | 1,578 |
| Restore a waiting instance | 0.0719 | 0.0754 | 165 | 160 |
| Sequential loop, 16 items | 1.9270 | 1.2045 | 1,733 | 1,056 |
| Sequential loop, 64 items | 21.7750 | 3.9860 | 9,317 | 3,648 |
| Sequential loop, 256 items | 955.4150 | 12.7490 | 85,733 | 14,016 |

The first two rows use the same 10,824-byte `hello_world.bpmn` input. The others
use `multi_instance_execution.bpmn` with an already compiled model and a fresh context.
The loop benchmark signals the latest waiting child directly. It isolates the work
of completing iterations, including output mapping and child creation. The new
execution maintains a remaining count and skips unrelated boundary scans.

These are in-process measurements on one machine. They exclude database I/O, queues,
connectors, broker calls and application-level lookups. Small timing differences
can vary between runs. Allocation counts describe Ruby object counts only.
