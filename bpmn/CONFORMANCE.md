# BPMN 2.0.2 execution review

The implementation target is [OMG BPMN 2.0.2 §2.3](https://www.omg.org/spec/BPMN/2.0.2/PDF#page=40).
The [execution rules in chapter 13](https://www.omg.org/spec/BPMN/2.0.2/PDF#page=455)
guide the runtime tests. The engine implements a subset. No certification is claimed.
Modeling, choreography authoring, layout and BPEL mapping have separate obligations.

## Interchange and admission

```ruby
engine = BPM::BPMN::Engine.new
source = File.binread("order.bpmn")
view = engine.read(source)
view.processes.select(&:executable).map(&:id)
view.imports.map(&:namespace)
view.document     # a new namespaced Nokogiri DOM for inspection
view.to_xml       # original bytes

definitions = engine.compile(view.to_xml)
exchange = definitions.collaborations.first
exchange.participants.map { |pool| [pool.id, pool.process_ref, pool.black_box?] }
exchange.message_flows.map { |edge| [edge.source.id, edge.target.id] }
```

The reader validates the bundled schemas and preserves unknown data, including
BPMNDI. A read does not authorize execution. Compilation separately resolves
references and checks registered extension handlers by URI and owner. DTDs are
rejected. Neither schema locations nor import URLs are fetched. Register trusted
declaration XML as `config.import("urn:orders", xml)`. Qualified references to
imported messages can then bind by namespace. Arbitrary external process execution,
automatic discovery of resources and remote WSDL resolution are outside that contract.
Register XML Schema and WSDL 1.1 documents by namespace via the same import
registry. A global XSD element requires its declared QName. Named complex
types validate the contents of an XML wrapper, and named simple types
validate scalar lexical values. An element takes precedence if it has the
same QName as a type. Resolve XSD imports by registered namespace and includes by registered
location key. The XSD reader follows included declarations, including
schemas that adopt a namespace. Only generated paths in a private temporary
directory reach the validator. Redefine, override and XML base are refused. WSDL port
types expose operation signatures. No SOAP transport is inferred from XML.

## Execution conformance matrix

The reference is [OMG BPMN 2.0.2](https://www.omg.org/spec/BPMN/2.0.2/PDF).
Each row identifies a behavior, its boundary and a reproducible check. “Tested”
applies to the named cases only. Use `bundle exec rake test:core test:bpmn`.
In the table, O means [operational tests](../test/bpmn/operational_semantics_test.rb).
W means Workflow `spec/models/execution_semantics_spec.rb` and Z means
`spec/integration/execution_parity_spec.rb`. Workflow is a separate host.

| Rule | Engine | Workflow | Evidence or remaining work |
| --- | --- | --- | --- |
| §2.3.2 process and collaboration import | Explicit process type and definitional collaboration | One executable pool | MIWG reader, O explicit pool and invalid reference |
| §8.5 service contracts | Registered WSDL ports, operation messages | Connector selected by registered implementation URI | O WSDL, W explicit operation and XPath |
| §8.4.10 item definitions | XSD numerics, text, boolean, calendar, duration, identifiers, binary text, registered XML elements and named types | Typed association boundaries | O overflow and XML payloads, D lexical validation |
| §13.2 correlated creation | Multiple parallel start barrier and parallel gateway branches | Durable group per definition and key | O restore, W deferred pair and concurrent delivery in `message_delivery_race_spec.rb` |
| §9 conversations | Nested nodes, links and call mappings | Reuse an instance while it accepts related starts | O call cycle, W conversation join, queued arrivals during completion and key reuse |
| §9 directed messages | Resolved participant and node | Address retained through TTL buffering | W skip nonmatching envelope and deliver next |
| §13.3.1 outgoing activity conditions | Tested | Recoverable incident | W retries without redispatch |
| §13.3.2 startQuantity and completionQuantity | Tested on incoming and outgoing edges | Persisted token counts | O two arrivals and three outputs |
| §13.3.2 required and optional I/O sets | Ordered presence check with paired I/O rules | Resume on data change or incident repair | O alternatives and explicit null, W missing input and output |
| §10.4.2 associations and types | Partial | Host variables | O copy, D multi-source transformation, ordered writes to fields and XML |
| §13.3.7 multiple instances | All, One, None and conditional Complex | Signal dispatch through the host | O counters across restore, Z early completion and cancellation, R typed progress inputs |
| §13.4 joins and event races | Partial | Persisted | O excess arrivals, Z AND/OR and three race outcomes |
| §13.5 message, signal, condition and timer | Partial | Durable subscriptions | O and Z event subprocesses, repeated delivery and timers |
| §13.5 error and compensation | Partial | Persisted work queue | O unwind on escaping error, async throw, compensation event subprocess per iteration, Z explicit undo |
| §10.3.5 transaction | Compensation method | Local scope | O cancel after two activities. Store and Image require a recovery provider |
| §10 human work and resources | Host assignments | Forms, no identity binding | O required resource parameter bindings. Claim and candidate APIs require host policy |
| §§8.4.6, 10.4.3 expressions | Independent XPath 1.0 provider | Opt-in XPath alongside FEEL and B-FEEL | [XPath tests](../test/bpmn/xpath_test.rb), D literal accessors and scoped lookup, W resumed job |
| §13.1 non-operational constructs | Selected extensions | Manual tasks pass through | Ad-hoc selection needs host interaction |

## Coverage by rule

| Area | Behavior exercised | Boundary of the implementation |
| --- | --- | --- |
| §§9–10, collaboration | Participants, optional process references, multiplicity, nested lanes, associations, text annotations, conversations and typed message endpoints | A lane has no access-control semantics. Choreography and conversation transformations are outside execution. |
| §13.2, scopes | Explicit and implicit starts, embedded scopes, event handlers, call activities, termination and independent tokens | The host owns remote call selection and cancellation. The engine does not coordinate deployment versions. |
| §13.3, work | Manual pass-through, explicit receive instantiation, send publisher, service operations, global task references, resource roles and ad-hoc selection | A user task requires a host. Service keys, identity, transport and transactionality are host contracts. Some global task types, rendering, IAM resolution and complex ad-hoc behavior require a host. |
| §13.3, loops | Pre- and post-tested loops, maximum, sequential and parallel cardinality or collection, ordered output and early completion | The execution limit defaults to 10,000. Progress events support signal, escalation and message throws. Implicit inputs use the same supported data associations as tasks. |
| §13.4, gateways | AND consumes one token per incoming edge. OR rechecks live and pending paths. XOR and OR preserve a failed routing decision for retry. Complex activation and reset use two phases. Exclusive event races share an activation ID. | Complex activation exposes incoming edge IDs as counts, their sum as `activationCount` and the phase as `waitingForStart`. Parallel instantiating gateways track outstanding members. See the rule checks below. Forward reachability covers every directed three-node graph without self-loops in the generated suite. Larger graphs have scenario coverage. |
| §13.5, events | Signals, messages, conditional checks, referenced event definitions, alternative and parallel multiple catches, interrupting and non-interrupting event subprocesses, timer anchors and repeat counts | Multiple catches support message, signal, condition and timer definitions, plus escalation at boundaries and event subprocesses. Interrupting alternatives can catch an error. Multiple throws support messages, signals, escalations and compensation, plus a single terminal result on an end event. Top-level groups accept a trigger index. The host owns correlation, storage and delivery. Mixed conditional starts require external facts. Conditional starts use caller-supplied variables. |
| §§10, 13, data | Properties, data objects and references, ordered input/output sets with optional members and paired alternatives, single-source copies, transformations, store adapters, message retrieval and subscription bindings | Data names map to host variables. Assignments can replace an item, update a field or indexed child, or select one existing XML element, attribute or text node with an XPath predicate. Built-in types, registered global elements and named types cover a subset of XSD. |
| §§10, 13, recovery | Error and escalation propagation, retained uncaught error codes, cancellation, compensation of completed work in reverse completion order, persisted snapshots and handler progress | The transaction method is compensation. The nested cases below exercise both sequential and parallel scopes. Distributed commit and compensation across independent called instances require host contracts. No rollback of an external effect is implicit. |

## Checks by execution rule

O, W and Z refer to the suites above. J denotes [join reachability tests](../test/bpmn/join_reachability_test.rb). R denotes [recovery and event tests](../test/bpmn/recovery_and_events_test.rb). H denotes the persisted model checks in
Workflow `spec/models/bpmn_conformance_spec.rb`. D denotes [data binding tests](../test/bpmn/data_binding_test.rb). A check verifies the stated
case. It does not imply support for every combination in a clause.

| Clause | Rule and observable result | Evidence | Limit |
| --- | --- | --- | --- |
| §2.3.2, §8.2 | A reader preserves the original XML. A compiler resolves qualified references using registered documents. | MIWG corpus, O passive XML and imported message | The corpus measures interchange only |
| §8.4.2, §9 | A directed message reaches the selected participant. Related starts can use the same correlation key. | O directed message, W conversation and buffered delivery, Z `participant_message_flow` | One executable pool per Workflow publication |
| §8.5 | A trusted port and operation resolve to a registered implementation. | O WSDL, W explicit operation | No network discovery or implicit transport |
| §10.3.5 | Cancellation waits for the compensation job before continuing through the cancel boundary. A loop uses the boundary on the entire body and interrupts sibling iterations. | O reverse order, [transaction tests](../test/bpmn/transaction_outcomes_test.rb) across restore, W late sibling result, H `transaction_cancel` | Local compensation method. Z verifies broker rejection |
| §10.3.5 | An escaping error interrupts the transaction without running its compensation. Recovery of enclosing ordinary scopes remains available. | Transaction tests, H `transaction_hazard` | Z verifies broker rejection. No distributed transaction protocol |
| §10.4.1, Tables 10.61–62 | Input and output references constrain the permitted result sets. Only the first available alternative evaluates its mappings. The selection survives a retry. | D one-sided and reciprocal rules, invalid references, skipped transformation, W repair without redispatch | External workers have no streaming protocol |
| §10.4.1, Tables 10.61–62 | During an embedded subprocess, inputs marked for evaluation while executing see current values and marked outputs can wake sibling conditions. Other outputs stay local until completion. | [Active I/O tests](../test/bpmn/active_io_test.rb), W progress and connector input snapshots | Local copies, transformations and assignments. All sources must allow early publication in every eligible set |
| §10.4.2 | A plain association copies the source. A transformation reads typed sources. Ordered assignments see preceding writes and retain siblings. | D ordered assignments and indexed updates, W resumed typed job | Child paths and positive positions only. No sparse array growth |
| §10.4.2 | An XML write selects one element, attribute or text node by namespace, position or predicate. The final value satisfies its registered schema. | D scalar variables, ambiguous matches and constraints from registered imports and includes, O registered XSD | Single existing node, scalar replacement |
| §10.4.3 | Direct variables retain XSD scalar types and expose XML elements and collections as node sets. Complex type wrappers preserve their submitted root. | D named types, namespace checks, collection sum and restored attribute writes, W boolean lexical forms | Local schemas only. Workflow has no schema provisioning contract |
| §10.4.3, Tables 10.65–67 | XPath reads declared objects, inputs, outputs and process, activity and event properties. A parent object needs an explicit owner. | D restored scopes, namespace aliases, missing names and quoted literals | Literal names in enclosing scopes. The engine also accepts element IDs |
| §10.4.3, Table 10.68 | Process and activity state and live loop counters resolve on the current execution. | D restored process, completed activity and parallel early exit | Selected attributes only. No arbitrary instance inspection |
| §13.1 | Manual work can pass through without scheduling a connector. | O reusable manual task | No human work tracking for manual tasks |
| §13.2, §13.5.1 | Independent starts can run together. A parallel multiple start waits for all required members across restores. | O implicit starts and start barrier, W deferred pair | External correlation and expiry need host policy |
| §13.3.1 | An outgoing flow with a failed condition can be retried after variable repair. | W connector called once | Host incident policy |
| §13.3.2 | The activity consumes the required quantity and emits the configured number of tokens on each selected edge. Missing data can block a required set. | O quantities, alternative sets and null, W input and output repair | Presence and type checks cover the supported I/O subset |
| §13.3.3 | A receive task can instantiate on a message. The host dispatches a send. | O receive and send, W pool routing, Z `message_receive` | Transport is host-owned |
| §13.3.4 | Local errors bubble to a matching boundary and interruption cancels child work. | O escaping error, Z `call_error_specific`, `call_interrupted` | Remote version policy is outside the engine |
| §13.3.5 | The host can select work in a sequential ad-hoc scope. | O sequential selection | Workflow selection API pending |
| §13.3.6 | The loop counter survives restoration for pre-test and post-test loops. | O restored counter, H `standard_loop` | Z observes one iteration in this model, Workflow runs two |
| §13.3.7 | The body reads a typed collection once. Per-iteration input and output associations transform its items. The aggregate is published in input order after completion. | [Loop data tests](../test/bpmn/loop_data_test.rb) including empty collections, legacy snapshots and output retry, W reverse completion | The collection is an array held in memory |
| §§13.3.7, 13.5.5 | Cancellation compensates completed nested iterations exactly once using the values saved at completion. | [Generated compensation tests](../test/bpmn/generated_compensation_test.rb) with a restore between steps, W interleaved parallel batches | 140 combinations of completion order, loop modes and handler choices for two levels of two iterations |
| §13.3.7 | A Complex rule reads the completing iteration and explicitly mapped event inputs. One emits the first completion once across restores. | O counter cases, R signal mapping and referenced message | External transports require host bindings |
| §13.3.7 | An incomplete group registers no compensation. A fully completed group with a single attached handler invokes it once. | R sequential and parallel early completion, boundary compensation | A dedicated compensation event subprocess uses separate snapshots |
| §13.4.1 | One token per edge at an AND join. Excess arrivals survive a restore. | O excess arrivals, Z `and_finish_AB` | No fairness guarantee between independent branches |
| §13.4.2 | A failed conditional route can retry without completing the preceding job again. | W route repair, Z `exclusive_incident_retry` | Incident repair is host policy |
| §13.4.3 | An OR join waits while a live sibling can still exit a cycle to an unmarked input. | O loop exit after restore, H and Z `inclusive_loop` | Six Z and H completion orders with three independent loops |
| §13.4.3 | A path to both a marked and an unmarked edge permits activation. Pending implicit starts and failed activity routes still hold their positions. | J shared path and implicit entry order, W route repair before shipping, H and Z `inclusive_nested_loop` | Repair of incidents is host policy |
| §10.5, Table 10.98 | A link jump connects paths in the same scope, even across a loop upstream of a join. Definition QNames must agree with the linked pair. | J namespaced references, H and Z `inclusive_link_loop` | No cross-scope jumps |
| §§13.4.3, 13.4.5 | A token blocks an OR join or Complex reset only if it can reach an unmarked input but no marked input without crossing the join. | [Generated checks](../test/bpmn/generated_gateway_test.rb) compare backward traversal to an independent forward search | 64 graphs × 7 nonempty markings × 8 active subsets × 2 gateway types, 7,168 decisions |
| §13.4.4 | Pending message paths in a parallel instantiating gateway remain visible to downstream OR joins. | Generated checks, W both message orders | Message correlation belongs to the host |
| §13.4.4 | Only the winner continues and withdraws the other catches in its activation. | Z `race_signal`, `race_timer` and `race_message` | Broker comparison covers exclusive races |
| §13.4.5 | Activation sees the current phase and reacts to writes in an enclosing scope. Reset counters exclude already consumed tokens, even after restore. | Generated checks with current and previous snapshots | Triggered by process transitions |
| §13.4.5 | Activation counts include all queued tokens per edge. A single round consumes at most one per edge, remembers marked edges and resets before reevaluating surplus. | O duplicate inputs across restore, H `complex_repeated_tokens` | Z verifies broker rejection of this construct |
| §§10.5–6 | The compiler checks gateway direction, event race targets and incoming edges, event placement, forbidden flows and scoped link pairs. | [Executable model tests](../test/bpmn/event_combinations_test.rb), Workflow link diagnostics | Runtime loading retains compatibility with earlier snapshots |
| §§10.5, 13.5 | A multiple throw resumes after each blocking compensation without replay. An interrupting multiple catch can select an error after recovery. | [Multiple outcomes](../test/bpmn/event_combinations_test.rb), W child error and alternative signal | A terminal outcome runs last. Conflicting terminal results and parallel error catches are rejected |
| §13.5.2 | Intermediate catches respect alternative and parallel triggers. Sibling writes can satisfy a condition. | O multiple and conditional catches, H `multiple_catch` and `conditional_catch` | Z records two broker rejections |
| §13.5.3 | A winning message preserves an independent timer deadline and finite repetition budget. Escalation can win a multiple boundary catch. | R rearming and escalation, Z `finite_timer_boundary` | The host owns delivery timing |
| §13.5.3–4 | Error boundaries and error event subprocesses must interrupt their hosts. | Transaction tests reject non-interrupting errors | Error codes are host-supplied for external tasks |
| §13.5.4 | Non-interrupting event subprocesses accept repeated deliveries while ordinary paths run. Completing withdraws start subscriptions and waits for all active handlers. | R parallel paths, restore and missing output, Z and H `overlapping_event_handlers`, H `event_scope_completion` | Z confirms that Zeebe 8.7.32 starts another handler for a late signal. Workflow follows §13.5.4 |
| §13.5.4 | An interrupt stops the other paths, including pending fork branches. XPath reports Failing for errors and Terminating for other interrupts until the handler finishes. | R synchronous and suspended handlers, W queued conversation starts | External triggers need host delivery |
| §13.5.5 | Completed embedded work passes its default compensation to the enclosing scope in completion order. Unwind in reverse, retaining each snapshot. | R sequential and parallel, H and Z `nested_compensation`, W nested transaction cancellation | Only local scopes. No external compensation coordinator |
| §13.5.5 | A compensation event subprocess can address completed work in its parent by activity ID and unwind the remainder once. Each iteration gets its own stack and snapshot. | R sequential, parallel and asynchronous recursive handlers, W transaction reload, H `recursive_compensation` | Z verifies that Zeebe 8.7.32 rejects compensation starts inside event subprocesses. No cross-instance recovery |
| §13.5.6 | Termination ends sibling work in the current scope while a normal end lets the other branch continue. | Z `scope_terminate` and `scope_normal` | Separate scopes tested explicitly |

## Start groups

A parallel multiple start collects triggers before it takes its outgoing flows.
An instantiating parallel event gateway admits one path at a time. It keeps
the instance open until every path has started. Conversation membership alone
does not keep a finished process alive. For each member, look up its immutable
`start_group` on the compiled entry node. Select a live instance by definition,
group id and correlation information. Use `context.start(start_event_id: id,
start_trigger_index: index, variables: data)` for the first arrival and
`root.accept_start(id, index: index, variables: data)` for the next. The pending
members survive snapshot restoration. A repeated member cannot satisfy a different
member. A root with an `event_phase` in its snapshot is finishing and cannot
accept new starts. The host may open a second group with the same key.

Call conversations resolve participant associations and check references and
cycles. Automatic conversation expansion, selecting a participant from a pool
with multiplicity, and cross-deployment correlation require host decisions.
Workflow groups message triggers by the supplied key and unkeyed signals and
timers separately. Mixing both policies within a group is rejected.

## Host integration

* Configure `config.operation("operationId", service: "serviceKey")` and
  `config.service("serviceKey", callable)`. The callable receives scoped variables
  and headers. Data stores need `config.data_store("storeId", adapter)` with
  `read(execution)` and `write(execution, value)`. A declaration cannot install code.
* A send task requires `config.message_publisher` to accept the execution and
  resolved message. Inspect `execution.step.message_flows` to choose a route.
  Standard property bindings are available via `execution.correlation_key(message)`
  and `execution.correlation_key(message, outgoing: true)`. Reject missing keys.
  Delivery guarantees and durable buffering belong to the host.
* The host can inspect `execution.resource_assignments`. It must authenticate and
  authorize the actor before performing work. Select ad-hoc work explicitly via
  `scope.step.activate(scope, activity_id)`. External writes to the tree require
  `root.check_conditions` before persistence. Normal starts and signals do this
  automatically.
* With `config.external_calls = true`, set `context.external_escalation_handler`
  before starting or resuming a called instance. The host routes the uncaught
  code to the caller synchronously. Return `:interrupt` when the caller closes
  the call. A local boundary has priority over the callback.
* Multi-instance output follows input order. When a completion condition ends
  the loop early, unprocessed positions become null in the final array.
  Interrupting the entire activity discards its partial output.
* Use `timer.time_due(occurrence: n)` for the next start deadline after `n` firings.
  A nil deadline means the cycle has ended. For an anchored interval, the anchor
  is the first tick. Missed anchored ticks are skipped. The host persists the
  count and invalidates obsolete jobs.

## Reproduction

The runtime regression cases are in [operational_semantics_test.rb](../test/bpmn/operational_semantics_test.rb).
The Workflow service adds database, queue and integration tests in
`spec/models/execution_semantics_spec.rb` and `spec/integration`. Keep FEEL and
optional Zeebe behavior separate from the plain core.

```sh
bundle exec rake test:core test:bpmn
bundle exec ruby test/miwg.rb /path/to/bpmn-miwg-test-suite/Reference
```

The second command checks the Git blob identities in [miwg.json](../test/miwg.json)
against a local copy of the [MIWG reference files](https://github.com/bpmn-miwg/bpmn-miwg-test-suite/tree/master/Reference).
It runs no external model. The reviewed 22 files contain 39 processes. All 22
pass XSD validation and retain the original XML. The bare compiler admits four
documents (A.1.0, A.2.0, A.4.0 and C.2.0). Those four contain no executable
process. Workflow admits none of the 22 as a runnable upload. Vendor metadata,
unsupported instructions and model constraints are reported separately at
compile time. Use this evidence for interchange only.
