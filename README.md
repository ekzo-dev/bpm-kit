# BPM Kit

BPM Kit provides three independent entry points and a Zeebe extension.
The four gems share the Ruby namespace `BPM`. Each can be installed from this
repository with its own dependencies. The root Gemfile is for development.

| Gem | Require | Ruby API | Dependencies within this repository |
| --- | --- | --- | --- |
| [bpm-feel](feel/README.md) | `bpm/feel` | `BPM::FEEL` | None |
| [bpm-dmn](dmn/README.md) | `bpm/dmn` | `BPM::DMN` | bpm-feel |
| [bpm-bpmn](bpmn/README.md) | `bpm/bpmn` | `BPM::BPMN` | None |
| [bpm-bpmn-zeebe](bpmn-zeebe/README.md) | `bpm/bpmn/zeebe` | `BPM::BPMN::Zeebe` | bpm-bpmn |

The FEEL interpreter and grammar come from the Ekzo workflow-kit fork. DMN has
a standalone XML compiler and uses FEEL to evaluate decisions. DMN 1.6 can
select [B-FEEL](dmn/README.md#b-feel) per model or expression. BPMN supports
pluggable languages, decision providers and extensions. Installing or requiring
a gem leaves the vocabulary of existing engines unchanged. Register
[optional FEEL function sets](feel/README.md#extensions) explicitly to enable
Camunda functions or add your own.

## Installation from Git

Include the gems your application uses. Bundler resolves their dependencies
from the same revision. For example, an application using just FEEL can keep
only the `bpm-feel` line in this block.

```ruby
git "https://github.com/ekzo-dev/bpm-kit.git", branch: "main", glob: "*/*.gemspec" do
  gem "bpm-feel", require: "bpm/feel"
  gem "bpm-dmn", require: "bpm/dmn"
  gem "bpm-bpmn", require: "bpm/bpmn"
  gem "bpm-bpmn-zeebe", require: "bpm/bpmn/zeebe"
end
```

## Local development

```sh
bundle install
bundle exec rake test
bundle exec rake tck
TCK_PROFILE=diagnostic bundle exec rake tck
bundle exec rake tck:compare
bundle exec rake packages
bundle exec ruby examples/lookup.rb
bundle exec ruby examples/ekzo.rb
```

The suites run in separate processes to detect unintended dependencies.
[`rake tck:feel`](feel/test/tck/README.md) translates the models to FEEL.
[`rake tck:dmn`](dmn/test/tck/README.md) compiles the original DMN 1.3, 1.4 and 1.5
XML and checks the public decision API. Both use the same scoring rules with
independent baselines. [DMN 1.6](dmn/CONFORMANCE.md) has separate XML, FEEL
and [B-FEEL](feel/README.md#b-feel) regression tests. `rake tck` checks values by default. Set
`TCK_PROFILE=diagnostic` for strict evaluation and error checks. Each profile
includes known gaps. Set `STRICT=1` to require every selected case to pass.
`rake tck:compare` compares FEEL and DMN 1.5 results by test file and case ID.

`rake build` writes four gems to `pkg/`. The `packages` task also installs the artifacts
locally in a temporary directory, then checks each entry point outside the source bundle.

## Standard process

```ruby
require "bpm/bpmn"

engine = BPM::BPMN::Engine.new
xml = <<~XML
  <definitions xmlns="http://www.omg.org/spec/BPMN/20100524/MODEL" targetNamespace="urn:orders">
    <process id="order" isExecutable="true">
      <startEvent id="start"/>
      <sequenceFlow id="a" sourceRef="start" targetRef="review"/>
      <userTask id="review"/>
      <sequenceFlow id="b" sourceRef="review" targetRef="end"/>
      <endEvent id="end"/>
    </process>
  </definitions>
XML

model = engine.compile(xml)
run = engine.start(model, variables: { order: 42 })
snapshot = run.serialize
resumed = engine.restore(model, execution_state: snapshot)
resumed.waiting_tasks.first.signal("approved" => true)
raise unless resumed.completed? && resumed.variables["approved"]
```

Keep the XML and an immutable version identifier in application storage. A strict Nokogiri
DOM is temporary. The compiler checks the bundled OMG schemas, validates the supported
vocabulary and resolves references. It retains an indexed Ruby graph with ordered flows.
JSON stores execution state. Each start or restore gets a fresh context. Reuse models
only with the engine that compiled them, and resume with the matching definition version.

| API | Use |
| --- | --- |
| `engine.compile(xml)` | Validate and prepare an immutable, runnable model |
| `engine.validate(xml)` | Check individual expression sources without filling shared FEEL caches. The returned model is for inspection only |
| `engine.compile(xml, mode: :runtime)` | Prepare a previously validated version. XML, namespace and graph checks still run |
| `engine.context([xml, dmn_xml])` | Load documents into one execution context with the configured providers |

Publication hosts should also check their deployment rules. Workflow requires one executable
process with an ID and calls `process.validate_start_and_end_events!` in every scope.
A cache key must distinguish version, checksum and profile when several profiles coexist.

## Language and decision providers

An engine selects the provider by the exact language URI. The `language` attribute
of a formal expression overrides `definitions.expressionLanguage`, which overrides
the profile default. A script uses `scriptFormat`. Unknown languages fail during
compilation. No XML string is evaluated as Ruby.

[Lookup](examples/lookup.rb) implements a small dotted-path language with no FEEL
dependency. The same [process](examples/review.bpmn) follows different branches for
approved and unapproved orders.

```ruby
require_relative "examples/lookup"

engine = BPM::BPMN::Engine.build do |config|
  config.language(Lookup::URI, Lookup, default: true)
end
model = engine.compile(File.read("examples/review.bpmn"))
run = engine.start(model, variables: { order: { approved: true } })
raise unless run.completed?
```

A language provides `validate!(source, element:, attribute:)` and
`compile(source, element:, attribute:)`. The compiled object implements
`evaluate(variables)`. Languages can implement `formal_source(source, explicit:)`
to adapt their syntax and `shared?(object)` to protect their own internal caches.
The compiled object should have no per-execution state. Providers can be used
for conditions, loop cardinalities, timers and script tasks. The standalone
`BPM::FEEL` module supplies a compiler and a typed variable codec. Registering
it with `default: true` also enables FEEL for unqualified formal expressions.
The FEEL provider accepts a leading `=` in formal expressions. In attributes
the marker distinguishes expressions from static strings.

### B-FEEL in BPMN

Register [B-FEEL](feel/README.md#b-feel) separately to let a model opt in.
Both providers use the same typed variable codec. No DMN engine is required.

```ruby
require "bpm/bpmn"
require "bpm/feel"

engine = BPM::BPMN::Engine.build do |config|
  config.language BPM::FEEL, default: true
  config.language BPM::FEEL::BFEEL
end
```

For one gateway condition, declare the formal expression type and set
`language`. This condition is true for `price = 120` and `discount = null`.

```xml
<bpmn:conditionExpression
    xmlns:bpmn="http://www.omg.org/spec/BPMN/20100524/MODEL"
    xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
    xsi:type="bpmn:tFormalExpression"
    language="https://www.omg.org/spec/DMN/20240513/B-FEEL/">
  price - discount &gt; 100
</bpmn:conditionExpression>
```

To select B-FEEL for all formal expressions in a document, use
`expressionLanguage="https://www.omg.org/spec/DMN/20240513/B-FEEL/"` on
`definitions`. To switch one expression back to FEEL, set
`language="https://www.omg.org/spec/DMN/20191111/FEEL/"` on that expression.
Timers and loop cardinalities use the same precedence. A BPMN script task
selects its provider using `scriptFormat`. Zeebe mappings and Zeebe scripts
always use their registered FEEL provider. Each DMN document chooses its own
expression language.

### Decision providers

A decision provider implements `decide(id, definitions:, variables:)`. Providers
that load documents implement `accept?(root)` and `compile(document)`. A provider
can also recognize its own compiled models with `model?(source)`. For remote
lookups, `definitions` can be nil. The local DMN engine accepts precompiled
definitions from the same engine. A context rejects duplicate decision IDs
across documents. Installing a decision provider leaves the language choice
independent.

## Extension registration

Requiring a plugin makes it available. Each engine has a separate registry which is sealed
after construction. XML prefixes are aliases. The lookup key includes the namespace URI,
case-sensitive local name and node kind. The handler also declares its allowed BPMN owners.
A foreign attribute cannot replace an unqualified attribute. A nested child must belong to
its parent's registered namespace. Unused namespace declarations are harmless.

```ruby
require "bpm/bpmn/zeebe"
require "bpm/feel"
require "bpm/dmn"
require_relative "examples/ekzo"

engine = BPM::BPMN::Engine.build do |config|
  config.language BPM::FEEL, default: true
  config.decisions = BPM::DMN::Engine.new { |dmn| dmn.use BPM::DMN::CamundaModeler }
  config.use BPM::BPMN::Zeebe
  config.use ExampleEkzo
  config.service("echo", ->(variables, _headers) { { "echo" => variables["value"] } })
end
```

[ExampleEkzo](examples/ekzo.rb) registers a sample vocabulary for
[order.bpmn](examples/order.bpmn). The example deliberately shares the name
`taskDefinition` with Zeebe and the attribute name `id` with BPMN. Replace the illustrative
URI and instructions with your application's contract.

```ruby
config.namespace("urn:example:ekzo") do |ns|
  ns.attribute "id", on: "serviceTask", as: :external_id, &:text
  ns.element "taskDefinition", on: "serviceTask", as: :executor,
    required: %w[type] do |instruction|
    ExampleEkzo::Job.new(instruction["type"])
  end
end
```

* An element rule describes a child of BPMN `extensionElements`. Use `attributes:`,
  `required:`, `text:` and `children: { "entry" => %w[key value] }` to describe its syntax.
  Nested entries are attribute-only leaves. A handler receives the owner, attributes,
  children, text, line and compilation mode. Keep handlers deterministic and free of I/O.
* The handler's result goes into `element.extensions[role]`. A service task uses the
  `:executor` role. Its `run(execution)` method returns a result for the waiting task.
  Use your own role names for metadata. Repeated roles fail unless the same rule provides
  a merge function. Compiled extension values are frozen with the model.
* Applications decide when to run a task or supply its result. Services are explicitly
  registered callables. XML never resolves a Ruby class name. Listener, publisher and
  mapping warning hooks are per engine. Host services and callbacks must be thread safe.
* Catch `BPM::BPMN::InvalidDefinitionError` for structural failures, including
  `UnsupportedInstruction`, `UnsupportedExtension` and `ExtensionConflict`.
  Errors can provide `namespace`, `instruction`, `element_id`, `line` and schema `details`.
  The FEEL provider raises `BPM::FEEL::SourceError` with the original attribute and expression.

## Execution coverage

This release implements a subset of BPMN 2.0.2. Schema validity alone does not imply
execution support.

* Processes and embedded subprocesses, call activities, sequence flows, tasks, user,
  service, receive, script and business rule tasks. References are resolved within
  their scope. Plain IDs and qualified references to the target namespace are supported.
  Explicit incoming and outgoing lists must agree with the endpoints. Outgoing order
  determines exclusive gateway priority.
* Exclusive, parallel, inclusive and event-based gateways. None, message, signal,
  error, escalation, timer, link and terminate events in supported positions. The host
  owns scheduling, cross-instance delivery, persistence, connectors and retries.
  Repeating timer intervals use their duration. Finite cycle counts and fixed cycle
  start dates are not tracked by the scheduler helper.
* Numeric loop cardinality and plugin-provided collections with sequential and parallel
  execution. The per-loop limit defaults to 10,000 and can be set with
  `config.max_instances`. Apply application-specific resource and execution limits too.
* The standard profile recognizes integer cardinalities and the XPath constants
  `true()` and `false()`. Other expressions require a language provider.
  Zeebe adds job types and headers, I/O mappings, properties, assignments, schedules,
  forms, subscriptions, loop collections, scripts, calls and decision bindings.
* Imports, cross-document BPMN references, general XPath, conditional events,
  compensation, executable ad-hoc and event subprocesses, and Camunda 7 are outside
  this subset. BPMNDI and documentation are non-executable. Editing and lossless XML
  round trips require the original document. DTDs are rejected.

## Verification and provenance

See the [comparison benchmark](benchmark/README.md) for timings and the
[core source notes](bpmn/README.md#sources) for schema provenance. The execution code
and regression suites derive from workflow-kit revision `e8d104f`. See the [DMN source notes](dmn/README.md#sources) for the DMN 1.3 through 1.6 schemas. The Connected Bits
license is retained in each component. The test corpus includes corrected XML fixtures
and one intentionally unsupported conditional event.
