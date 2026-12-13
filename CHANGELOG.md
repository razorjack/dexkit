## [Unreleased]

### Breaking
- **Event payloads are frozen copies.** `Event.new` and `Event.reconstruct` copy and freeze the Hash, Array, and String structure of prop values, and metadata values are frozen too. Previously only the event object was frozen, so `event.tags << "x"` changed a published event, and so did mutating the caller's array after `new`. Async handlers serialize the event after commit, so they could see those changes. Such mutations now raise `FrozenError` or leave the event unchanged. Models and other objects are shared, not frozen. `reconstruct` also rejects a payload that gives a prop under both a String and a Symbol key; it used to keep the Symbol value silently.
- **`Dex::Operation::Job` and `Execution#ticketed?` are removed.** `Job` was an alias – reference `Dex::Operation::DirectJob` instead. `ctx.ticketed?` in custom layers had no remaining consumer after the built-in recording layer was removed; a layer that needs to know about tickets should check `Dex.ticket_class` itself.
- **A `_Ref` nested in an unsupported wrapper raises at declaration.** The supported shapes are `_Ref(M)`, optionally wrapped in `_Nilable` and/or one `_Array`. Anything else – `_Set(_Ref(M))`, `_Array(_Array(_Ref(M)))`, `_Union(_Ref(M), String)`, `_Hash(String, _Ref(M))` – now raises `ArgumentError` when the prop is declared. Previously `_Set` and nested `_Array` props raised only when an Operation was instantiated, and a `_Ref` inside `_Union`, `_Hash`, or `_Map` was accepted silently: with `scope: :authorized` or `lock: true`, neither the scoped lookup nor the row lock ran. On Func/Event/Query such props type-checked instances without ever coercing IDs.

- **An injected Query scope is applied after filters and sort.** `Query#resolve` used to intersect `scope:` with the base scope first and then run filters and sort, so a custom filter or sort block that returned a different relation (`QueryUser.where(...)`, `scope.or(...)`) could return rows outside the injected scope – including through a Kiosk query item, whose authorized scope is injected this way. The injected scope is now intersected with the final relation. Results change only for queries whose blocks replaced or widened the relation. With `scope:` injected, a filter or sort block that returns a non-relation (an Array) now raises `ArgumentError`.
- **An explicit `scope: nil` or `scope: false` on a Query raises.** `Query.new`, `call` (and `count` / `exists?` / `any?`), `from_params`, and `from_serialized` treated a falsy `scope:` as "no scope", so `scope: policy_scope(Employee)` or `scope: team&.users` evaluating to `nil` returned every row. They now raise `ArgumentError`. Omit `scope:` to query the base scope, pass `Model.none` to return no rows, and write both branches when narrowing is optional (`scope: team ? team.users : User.all`). A non-relation `scope:` is also rejected at `new` instead of at `resolve`.
- **`capture_outcome` reports raised business errors as `:error`.** A layer above `:result`, a nested `call!` failure, and a `rescue_from` conversion all deliver a business error as a raised `Dex::Error`, which `capture_outcome` used to classify as `{ status: :failed, exception: }`. These now yield `{ status: :error, code:, message:, details: }`, the same shape as a thrown `error!` halt, and a halt without a message reports `message: code.to_s` instead of `nil`. Observers that matched `:failed` and inspected a `Dex::Error` should match `:error` instead. Propagation is unchanged: the same exception, with its backtrace, still reaches the caller.
- **`Dex::Tool.from` returns `nil` for an item the current principal cannot see.** It always rendered a tool, so an item hidden by `visible:` still exposed its name, description, and params schema; only `execute` answered `unknown_item`. It now renders from the actor-specific manifest like `Tool.for`. With `visible: true` nothing changes; with conditional visibility, call it inside `Dex.with_actor` and `compact` the result.

### Added

- **`Dex::Webhook` – the inbound machine boundary.** A boundary translator for foreign webhook deliveries, sibling to `Dex::Form` (human input): verified, parsed, routed, deduplicated, typed translation of provider payloads before anything internal runs. The endpoint owner declares the envelope resolved before routing (`source`, `verify`, `parses`, `route`, `dedup`, `unmatched`, `external_url`); the matched target declares its event (`on`, `prop ... at:`, `discard`/`failure`, `actor`, `mode`, `queue`, `retries`, `respond`, `perform`). Declaring an envelope-owner DSL on a routed leaf raises – it resolves on the owner before routing, so it could never take effect. Highlights:
  - **Strictly boolean `verify`** – `true` proceeds, `false` answers 401, anything else (nil included) is a verifier bug answered 500; a raising verifier is a failure, never a rejection. Verification is required on every endpoint; `verify false` is the explicit, greppable opt-out. The verify surface is the full request contract (`raw_body`, `headers`, `url`, `method`, `content_type`, `query`, lazily parsed `payload`, `secure_compare`) – proxy-aware `url` (with an `external_url` override) and stdlib-parsed `query` make correct Twilio verification and query-challenge handshakes possible.
  - **Typed extraction from the foreign document** – `prop :amount, Integer, at: "data.object.amount"` is simultaneously extraction, type validation, and documentation of the payload slice consumed. Dot paths index arrays (`"data.lines.0.id"`); the Array form expresses dotted and numeric hash keys. Strings coerce through the shared serialized-boundary scalar table; `coerce:` failures, missing required paths, and type mismatches are `:malformed` (422), reported value-blind via `Dex::InvalidInput`. `_Ref` props are rejected at declaration – webhook payloads carry the provider's identifiers, resolved inside authorized operations.
  - **The `WebhookDelivery` claim protocol** – required `dedup` stance backed by leased, fenced claims on a single store (ActiveRecord and Mongoid adapters, one conformance suite): atomic insert-or-takeover, `503 + Retry-After` for concurrent deliveries under a live lease, compare-and-swap terminal transitions on a rotating `whc_` fencing token, and `Dex::Webhook.recover` / `Dex::Webhook.prune` (plus `dex:webhooks:recover` / `dex:webhooks:prune` rake tasks) re-driving expired leases and due retries and enforcing retention windows. Long-running work keeps its lease alive through a single process-wide heartbeat scheduler (fork-safe), not a thread per delivery. `Dex::Webhook::Store::Memory` is an instantiable in-memory store (its own adapter) for unit-testing dedup and async webhooks with no database.
  - **Durable async mode** – `mode :async, queue:` answers 202 only after the claim and the immutable snapshot commit in one atomic write and the enqueue is confirmed; the job carries the delivery key and claim token, never a live request. The snapshot stores the parsed payload only – workers re-extract and revalidate props against the current contract, restore the trace, and reinstall identity through the identity contract: the default `webhook:<source>` actor is reconstructed from class config, custom `actor` blocks restore reduced `{type, id}` through `principal_loader` (fail-closed). `retries` records attempts and `next_retry_at` on the claim.
  - **Declared dispositions on a tagged channel** – `discard!(code)` (terminal, 200) and `fail!(code)` (declared retryable failure, 500) ride a webhook-specific halt, so an escaped `Dex::Error` from nested `call!` is always an unexpected failure and a returned `Dex::Err` is rejected prescriptively. The bang/DSL pair is `failure :code` / `fail!(:code)` – deliberately not Operation's `error`/`error!`, because on a webhook a failure is *retryable* (redelivered) while `discard!` is terminal, the opposite retry semantics of Operation's terminal `error!`. `Dex::NotAuthorized` from downstream is terminal `:unauthorized`, acknowledged 200. `rescue_from` feeds the channel as declared `fail!` dispositions.
  - **Receiving** – `post "webhooks/stripe", to: StripeWebhook.endpoint` (Rack-callable, mount-time validation, reload-safe: it re-resolves the class by name every call so it follows Zeitwerk reloads) or `StripeWebhook.receive(request)` / `receive!` in a controller; `receive` never raises – even a `NotImplementedError` (unimplemented `#perform`) becomes a `:failed` receipt. Every outcome is a frozen `Dex::Webhook::Receipt` (status, code, HTTP rendering, identification, captured exception) with a predicate per status. Response rendering is provider-tunable via `respond` (constrained status/header/body setters) and inline `reply!` for handshake protocols.
  - **Introspection & tooling** – concrete-only registry, `contract` / `to_h`, normalized-props JSON Schema with `x-dex-at` payload paths, `rake dex:export SECTION=webhooks`, and instrumentation: `:webhook_received`, `:webhook_finished` (every inline and worker run, worker runs carrying `attempt:`), `:webhook_failed` (whenever a delivery fails terminally, including a declared `fail!` with `exception: nil`), `:webhook_retrying`, `:webhook_fenced`, and `:webhook_recovered` / `:webhook_pruned` (once per `recover` / `prune`). A `dex:webhook` generator scaffolds the store migration + model, initializer, provider base, route, and first verifier test.
  - **Test helpers** – `Dex::Webhook::TestHelpers` with `testing`, `deliver_webhook` (real flow, verification included), `deliver_verified` (explicit-by-name bypass), raw-byte `fixture_request`, and receipt assertions (`assert_handled`, `assert_accepted`, `assert_discarded`, `assert_unmatched`, `assert_duplicate`, `assert_rejected`, `assert_malformed`, `assert_failed`, `assert_unauthorized`, `assert_oversized`, `assert_concurrent`).
  - New configuration: `webhook_store` (accepts the generated model or a `Store::Memory`), `webhook_queue`, `webhook_max_body_size`, `webhook_lease`, `webhook_completed_retention`, `webhook_abandoned_retention`. New ID prefixes: `wh_` (webhook executions), `whc_` (claim tokens).

### Fixed

- **A Kiosk query whose scope provider returns `nil` no longer runs unscoped** – a bridge `scope` or a `scope:` lambda that returned `nil` or `false` (a policy scope with a missing branch) was treated as "no scope", and the query returned every row of its base scope. A scope provider must now return a relation or criteria; anything else is `dispatch_failed` with a `Dex::Authorize::EvaluationError` in `:kiosk_dispatch_failed`. `Model.none` remains the way to authorize zero rows.
- **Preflight agrees with execution for scoped refs** – `authorized?`, `executable?`, and `explain` used the record instance they were given, while `call` re-resolves a `_Ref(scope: :authorized)` prop under the current principal. Passing a loaded record the principal cannot see returned `true` from preflight and then raised `ScopedRefNotFound` on `call`. Preflight now re-resolves scoped refs first, so a loaded record and its ID give the same answer and checks see the freshly loaded record. `authorized?` on an `:open` operation with scoped refs also resolves them now; it used to return `true` without looking.
- **The Kiosk `explain` item reports guards only to authorized callers** – it evaluated guards and returned their names and pass/fail values even when an authorization check had failed, so a caller could learn business state of a record they may not act on. Guards now run only when authorization passes; every denial returns `authorized: false, callable: false, executable: false, guards: []`.
- **The Kiosk `explain` item checks query targets** – it returned `executable: true` for any visible query, including with unknown params or when the scope provider failed. It now prepares the input and obtains the authorized scope the way dispatch does (without loading rows) and reports `executable: false` when either fails.
- **Kiosk bridge visibility uses the evaluator's rules** – `visible: :authorized` re-implemented the operation's targetless checks, and `visible: { subject:, to: }` asked the bridge directly. Neither validated bridge capabilities, a bridge returning a truthy non-boolean hid the item with no signal, and a missing bridge was a silent `false`. Both forms now go through the evaluator: an item is still hidden in those cases, but `:kiosk_dispatch_failed` reports a `Dex::Authorize::EvaluationError`, and an item whose `namespace:` / `with:` the bridge cannot honor is no longer listed. A bridge that raises during a visibility check is reported with that same error class instead of its own.
- **Wrapped refs coerce IDs on Func, Event, and Query** – `prop :x, _Nilable(_Ref(M))` and `prop :x, _Array(_Ref(M))` rejected IDs with a type error outside Operation; only bare `_Ref(M)` and `prop? :x, _Ref(M)` coerced. Every supported shape now coerces, as on Operation.
- **Async enqueue rejects payloads the queue can't carry** – params and `meta` are validated with `Dex::Wire::Strict`, so NaN/Infinity, non-String/Symbol hash keys, and cyclic data raise `ArgumentError` naming the path at `.async.call`. Previously they passed the check and failed inside the queue adapter (or recursed forever on a cycle).
- **Async enqueue reports failures it used to hide** – when `perform_later` returns false (a `before_enqueue` callback aborted, or the adapter raised `ActiveJob::EnqueueError`), `.async.call` raises `ActiveJob::EnqueueError` and removes the pending ticket record. It used to fire `:operation_enqueued` and return a Ticket for a job that never ran. A raising `:operation_enqueued` subscriber no longer destroys the ticket record of a job that was already queued, and calling a kept proxy again enqueues the props' current values instead of the first call's.
- **Overriding an inherited guard or `rescue_from` is reflected everywhere** – the error catalog (`contract.error_definitions`, Kiosk `errors: :all`) reported an overridden guard's code as ambiguous with no message, and kept codes from `rescue_from` mappings a subclass had replaced. A redeclared guard's `requires:` may now name only guards that run before its inherited position; requiring a later guard or itself raises `ArgumentError` instead of running the guard before its dependency.
- **A nested lock misconfiguration no longer drops the outer operation's `after_commit` callbacks** – when an inner operation raised for `_Ref(lock: true)` with its transaction disabled, the transaction layer emptied the whole deferred-callback queue, including callbacks the enclosing operation had already registered.

## [0.14.0] - 2026-07-18

### Breaking

- **`Dex::Trace.start(actor:)` is removed; actors are installed with `Dex.with_actor`.** Identity is now a trusted fiber-local stack, separate from trace history. Replace `Dex::Trace.start(actor: current_user) { ... }` with `Dex.with_actor(current_user) { ... }` (which auto-mirrors the actor into any trace that starts inside it). `Dex::Trace.start` keeps `trace_id:` only.
- **`Dex::Trace.actor` is split into `Dex::Trace.initiator` and `Dex::Trace.current_actor`.** The old single reader returned the first actor frame; under nesting that is the initiator, not who is acting now. `initiator` is the first actor frame (who started the trace), `current_actor` the innermost (on whose authority the latest work ran). Neither confers authority – that is `Dex.principal` / `Dex.actor`, read from the identity stack. `Dex::Trace.restore` (untrusted history) never touches the identity stack.
- **Event persistence records the innermost actor, not the first.** Under nested `with_actor`, `Bus#actor_from_trace` previously persisted the initiator as if it acted; it now records the current (innermost) actor.
- **`Dex.actor` returns the canonical descriptor `{ type:, id:, ... }` with String values; `Dex.system` changed shape.** `Dex.actor` now reads the identity stack (the innermost `with_actor`), returning the deep-frozen canonical descriptor, or `nil` with no identity installed. `Dex.system("nightly")` now returns `{ type: "system", id: "nightly" }` (was `{ type: :system, name: "nightly" }`); the name lives under `:id`, and blank names raise.
- **`principal` and `actor` are reserved Operation prop names.** Operations gain private `principal` / `actor` readers (the live object and its descriptor); declaring a prop with either name raises `ArgumentError`.
- **Injected Query scopes intersect instead of merging.** `Query.call(scope:)` (and the internal `_merge_injected_scope`) previously used ActiveRecord `merge`, which is last-writer-wins on conflicting predicates over the same column – an injected `where(role: "user")` would silently drop a base `where(role: "admin")`. Injected scopes now intersect via `Query::Backend.intersect_scopes` (a primary-key subquery on ActiveRecord, `$and` on Mongoid): an injected predicate can only narrow, never replace. Composite primary keys are rejected loudly.
- **`Dex::Tool.from` requires a full projection; `Tool.all`, `Tool.from_namespace`, and the global explain tool are removed.** `Dex::Tool` is now a renderer over `Dex::Kiosk`: `Tool.from(Op, visible:, params:, serialize:, errors:, ...)` builds a single-item kiosk and cannot express an item kiosk validation would reject. Tool names come from the kiosk item name (no `dex_` prefix). Registry-wide exposure (`Tool.all`, `Tool.from_namespace`) and the class-name-searching global explain tool are gone – expose a `Dex::Kiosk` and render it with `Tool.for(kiosk)`.
- **Guards are feasibility-only, not authorization.** `callable?` / `callable` answer "can this run for these inputs" (business preconditions), never "may this caller do this". Move access decisions to `authorize`. Guard behavior is unchanged; the guidance is.

### Added

- **Authorization (`authorize`)** – declare who may run an operation, enforced by an executor-owned evaluator that no pipeline layer can precede, reorder, or swallow. `authorize :order` (record-level), `authorize subject: Order, to: :cancel` (targetless), `authorize { principal.admin? }` (block), `authorize false` (explicitly open). Stances (`:undeclared` / `:protected` / `:open`) via `.authorization`. Denial raises `Dex::NotAuthorized` from both `call` and `call!` – never a pattern-matchable `Err`, never convertible by `rescue_from`. Decisions come from a bridge (`config.authorize_with` or per-hierarchy `authorize_with`); `Dex::Authorize::Pundit` and `Dex::Authorize::ActionPolicy` ship with capability validation, and any object implementing `allowed?(check)` works. `config.authorization_context` feeds a per-evaluation policy-context snapshot. A bridge/block malfunction raises `Dex::Authorize::EvaluationError` (not a `Dex::Error`, not a denial).
- **Identity stack (`Dex.with_actor` / `Dex.principal` / `Dex.actor`)** – a trusted fiber-local stack pairing the live principal with its canonical, deep-frozen, JSON-safe descriptor (named classes derive `{ type:, id: }`; anything else implements `to_dex_actor`). `with_actor` nests (innermost wins), mirrors into trace history, and pops on error. Hash actors and `**extra` metadata are strict-validated; `extra` cannot override `:type` / `:id`.
- **Scoped references (`_Ref(Model, scope: :authorized)`)** – Operation ref props that resolve through the principal's authorized scope (bridge `scope(request)` intersected with the model's relation), so unauthorized and nonexistent IDs are the identical public not-found (`Dex::Authorize::ScopedRefNotFound`, internal). The evaluator re-resolves scoped refs at call time and replaces the prop value, so an instance built under one actor never hands its records to `perform` under another. `to:`, `with:`, `namespace:`, `scope_name:`, `scope_type:` pass through to the bridge. `lock: true` reacquires under the row lock inside the transaction and re-runs record checks – validated to require the canonical `Layer::Transaction`. The resolver also gives every ref shape (`_Nilable(_Ref)`, `_Array(_Ref)`) automatic ID coercion, which bare-`_Ref`-only coercion previously skipped.
- **Async identity transport** – configure `config.principal_loader` to carry a reduced identity envelope (`{ type:, id: }` lookup data, never claims) across the queue; the worker re-resolves the principal through the loader and re-runs the evaluator under current policy state. A loader `nil`/mismatch denies; a loader exception is a retryable infrastructure failure. Enqueuing a `:protected` operation without a loader raises. Denials are discarded, never retried, and produce a `denied` ticket.
- **`Dex::Kiosk`** – an actor-aware collection of operations and queries safely invokable across an external boundary (AI agents, MCP, APIs, CLIs). Every item declares a full projection (`visible:`, `params:`, `serialize:`, `errors:`, `returns:`); `Kiosk.call` always returns `Ok` or `Err`, scrubbing everything into four reserved codes (`unknown_item`, `invalid_params`, `not_authorized`, `dispatch_failed`); `manifest` returns the visible-to-this-actor items through `Wire::Strict`. `around_dispatch` intercepts on prepared external data (IDs, never loaded models) with a single-use, thread-and-fiber-bound continuation. Inheritance with `remove`; an opt-in `explain` item.
- **Strict integration primitives** – `Dex::Wire::Strict` (strict JSON projection: rejects models, `Time`/`Date`/`BigDecimal`, `NaN`/`Infinity`, duplicate keys, cycles, excess depth, path-named), `Dex::Input.prepare` (value-blind input preparation, no coercion side effects) with the typed `Dex::InvalidInput`, `Query.from_serialized` (strict sibling of `from_params` for serialized boundaries), and `Query::Backend.intersect_scopes`.
- **Error catalog & annotations on the contract** – `contract.error_definitions` returns the complete public error catalog (declared / guard-auto-declared / `rescue_from as:` codes) with static messages, source tags, and ambiguity flags; `contract.authorization` (stance) and `contract.annotations` join it. `annotate destructive: true` declares JSON-safe, inherited-merged class metadata that flows into checks, scope requests, and exports.
- **Preflight & test helpers** – `authorized?(**props)` and `executable?(**props)` (declared stance AND authorized AND guards pass); `explain` reports authorization stance, declarations, and per-check results. `assert_operation_denied` / `assert_operation_authorized`. `Ticket#denied?`; `terminal?` includes it.

- **Query multi-column filters (`columns:`)** – `filter :q, :contains, columns: [:name, :email]` applies a strategy across several columns with OR semantics, owning the per-column wildcard sanitization and the OR composition (Arel `.or` on ActiveRecord, `any_of` on Mongoid). Supports the positive-match strategies (`:eq`, `:contains`, `:starts_with`, `:ends_with`, `:in`, `:gt`, `:gte`, `:lt`, `:lte`); `:not_eq` / `:not_in` are rejected with `columns:` (negation across columns is ambiguous – use a custom block). Mutually exclusive with `column:` and with a block
- **Query compound (tiebreak) sorts (`then:`)** – `sort :last_name, then: [:first_name, :id]` declares tiebreak columns that travel with the primary sort and inherit its direction; the `-` prefix flips the whole group. Tiebreak columns are not independently selectable sorts. A default pointing at a compound sort applies its tiebreakers
- **Query direction-aware custom sort blocks** – a `sort` block that declares a second parameter receives `(scope, descending)` and may be reversed with the `-` prefix: `sort(:author_name) { |scope, descending| scope.joins(:author).order("authors.name" => descending ? :desc : :asc) }`. Arity-1 blocks keep their baked-in direction and still reject `-`
- **Query `sort_param direction:`** – teaches `from_params` to read a separate direction param and fold it into the signed sort token, matching the common Rails sortable-header convention: `?q[sort]=email&q[direction]=desc` becomes `"-email"`. `desc` (case-insensitive) signs the token, anything else leaves it ascending; an invalid combination falls back to the default. Inherited by subclasses like `param_key`
- **Query `coerce:` prop hook** – `prop? :since, Date, coerce: ->(raw) { Date.strptime(raw, "%m/%d/%Y") }` lets `from_params` parse non-default input formats. The proc runs before the built-in type switch; returning `nil` drops the filter. Validated as callable at declaration, inherited by subclasses

## [0.13.0] - 2026-07-17

### Fixed

- **`callable?(:guard)` reports a skipped guard as not callable** – a guard skipped because its `requires:` dependency failed never runs, but `callable?(:that_guard)` previously returned `true` (it was excluded from the failure list), wrongly signalling the operation could run through it. It now returns `false` unless the guard actually passed.
- **Stubbed operations are recorded to `TestLog`** – `stub_operation` short-circuits the pipeline before the `:operation_finished` notification fires, so `spy_on_operation` reported `called? == false` for stubbed calls and TestLog never saw them. Stubbed calls are now recorded directly to `TestLog` (without fabricating an instrumentation event), so spies and TestLog assertions see them with their stubbed `Ok`/`Err` result.
- **Nested `stub_operation` restores the outer stub** – nesting two `stub_operation` blocks for the same class previously cleared the stub entirely when the inner block exited, so the remainder of the outer block hit the real operation instead of the outer stub. The inner block now restores the outer stub on exit.
- **`refute_callable` checks every code given** – `refute_callable(Op, :a, :b)` previously only verified the first code (`:a`) failed and silently ignored the rest. It now asserts that each given code appears among the failed guards.
- **`after_commit` is a reserved Operation prop name** – `prop :after_commit, String` silently shadowed the transaction layer's `after_commit` deferral hook, so calling `after_commit { ... }` inside `perform` returned the prop value and discarded the block. Declaring it now raises `ArgumentError`. (Func and Event have no transaction layer, so it is not reserved there.)
- **`Event#publish` returns the event** – previously it leaked the Bus's internal dispatch result (an array of handler classes, or `nil`), so `placed = Order::Placed.publish(...)` followed by `placed.id` crashed. Both `publish` forms now return the event; `Dex::Event.dispatch_received` returns the dispatched clone (or `nil` when suppressed) instead of internals
- **Duplicate `on` declarations no longer duplicate `handled_events`** – the Bus already deduplicated the subscription, but `to_h[:events]` listed the event twice. `on` with no arguments now raises `ArgumentError` instead of silently doing nothing
- **`refute_event_published` rejects prop filters without an event class** – `refute_event_published(order_id: 1)` now raises `ArgumentError` (previously the props were silently ignored and the assertion checked that no events were published at all)
- **Nested `error!` now rolls back its writes** – operation transactions use savepoints (`requires_new: true`), so an operation running inside another transaction (an outer operation's, or one you opened yourself) rolls back its own writes on `error!` even when the caller handles the `Err` and commits. Previously the joined transaction silently swallowed the rollback and the inner writes persisted
- **Repeat calls on the same instance get fresh execution IDs** – calling `call`/`call!` twice on one operation instance previously reused the first call's `op_...` execution ID in traces, instrumentation, and the TestLog
- **`prop?` with `desc:` no longer loses the description when overriding an inherited prop** – previously redeclaring a parent's prop via `prop? :name, String, desc: "..."` dropped both the new and the inherited description from `prop_descriptions`
- **`assert_enqueues_operation` actually checks the operation class** – previously it passed when any operation job was enqueued, even if the named class never was. The failure message now lists which operations were enqueued
- **`Ticket#to_param` raises without a ticket record** – it was the only record-dependent method missing the prescriptive `ArgumentError`; with ActiveSupport loaded it silently returned `nil` to Rails path helpers
- **`Query.from_params` handles index-keyed array params** – Rails form arrays submitted as `{"0" => "a", "1" => "b"}` now coerce to `["a", "b"]` for `_Array` props instead of producing an opaque `Literal::TypeError`
- **`Query#to_params` skips `_Ref` props** – it previously included the full model instance in the params hash, even though `from_params` deliberately ignores ref props, so the round trip silently dropped the value anyway
- **Query `param_key` is inherited by subclasses** – it was the only piece of Query configuration that didn't inherit (scope, filters, sorts, context, and description all do), so a subclass of a `param_key :q` query silently read its params from the wrong key. Subclasses can still override it
- **`Query.from_params` no longer wipes prop defaults for absent params** – every optional prop missing from the request was set to an explicit `nil`, suppressing its declared default, so `from_params({})` and `new` disagreed. Absent params now leave the default intact; a blank string still explicitly clears the value to `nil`
- **Query base scope is validated on every resolve** – a scope block returning a non-queryable value now raises the prescriptive `ArgumentError` regardless of whether a scope is injected. Previously the check only ran on the injection path, so a bad scope flowed through unfiltered queries untouched or crashed with a bare `NoMethodError` inside a filter. A model class returned from the scope block (`scope { Employee }`) now normalizes to `Employee.all`, so it works with scope injection too

### Changed

- **All `after_commit` callbacks run even when one raises** – previously the first raising callback skipped every later one, so an independent side effect (email, webhook) queued after a failing one was silently lost. Every callback now runs; the first exception is re-raised after all have run, and additional failures are logged via `Dex.warn`.
- **`error!` / `success!` inside an `after_commit` callback raises `ArgumentError`** – the transaction has already committed when after_commit callbacks run, so a halt there can't change the outcome. Previously `after_commit { error!(:late) }` produced a misleading `Err(:late)` returned to the caller even though the work was committed. It now raises, pointing you at raising an exception or handling the failure inside the callback.
- **Subclasses can override inherited guards** – redeclaring a parent's guard name in a child previously raised `"duplicate guard name"`. The duplicate check now applies only within a single class; a subclass redeclaring an inherited guard overrides it, keeping the parent's evaluation position (consistent with `rescue_from`, settings, and Query filters/sorts). Duplicates within one class still raise.
- **`meta` persists across calls on the same instance** – previously the ensure in `call!` cleared attached meta after the first call, so `op.meta(x: 1).call; op.call` ran the second time with no meta. Meta now survives; only the execution identity (execution id, ticketed flag) is consume-once.
- **`rescue_from` rejects classes it can never catch** – the layer only rescues `StandardError`, so `rescue_from SignalException, as: :x` was a silently dead declaration; it now raises `ArgumentError` at load. `rescue_from Dex::Error` (or a subclass) also raises – the layer re-raises `Dex::Error` before consulting handlers, so those were dead too, and business errors should be declared with `error` and raised with `error!`. Previously both forms were accepted and never fired.
- **`error!` validates the code is a Symbol** – calling `error!("not_found")` now raises `ArgumentError` at the call site (previously the String code flowed through into `Dex::Error` and `Err#code`)
- **Undeclared error code message names the operation** – `error!` with an undeclared code now raises `"Orders::Place called error! with undeclared code :surprise. Declared codes: [...]"` instead of the class-less `"Undeclared error code"`
- **`success!` rejects a value and keyword attributes together** – `success!(user, name: "x")` now raises `ArgumentError` (previously the value was silently dropped and the attrs hash won)
- **`async` rejects `in:` and `at:` together across merged declarations** – async settings merge over every `async` declaration and inheritance, so `async in: 300` then `async at: t` (same class, or a parent `in:` plus a child `at:`) now raises `ArgumentError` at declaration instead of only exploding at enqueue time. A single call with both still raises, a class default colliding with a runtime option still raises at the `.async(...)` call, and `in: nil` (or `at: nil`) clears an inherited value. Nil counts as absent everywhere. Previously the merged conflict slipped past declaration and the enqueue-time message wrongly blamed "runtime options"
- **Anonymous operation classes fail fast at async enqueue** – `async.call` on a class without a name raises `ArgumentError` immediately (previously the job enqueued with a nil class name and crashed with `NoMethodError` in the worker)
- **`callable` results carry the operation class** – the `Ok`/`Err` returned by `callable` now inspect with the source class label and declared error codes, matching `call` results
- **`Dex.warn` falls back to `Kernel.warn` outside Rails** – internal warnings (failed ticket cleanup, raising `capture_outcome` observers, long `wait` timeouts) now reach stderr in non-Rails apps instead of being silently dropped
- **Operation calls skip instrumentation payloads when nobody listens** – the deep-copied params snapshot and lifecycle notifications are now built only when a subscriber is registered for `:operation_started` / `:operation_finished`. New `Dex::Instrumentation.interested?(*events)` exposes the same check for user code with expensive payloads
- **`stub_operation` rejects `returns:` and `error:` together** – raises `ArgumentError` (previously `error:` silently won)
- **Query subclasses can override inherited filters, sorts, and the default sort** – redeclaring an inherited name previously raised `"already declared"` / `"Default sort is already set"`; the duplicate guard now applies only within a single class. Filter and sort registries are late-bound (merged from the ancestor chain at read time, like context mappings), so declarations added to a reopened parent class propagate to existing subclasses
- **Query reserves the ActiveModel form-binding prop names** – `to_model`, `to_key`, `to_param`, and `to_partial_path` now raise `ArgumentError` when declared as props. A prop with one of those names silently overrode `ActiveModel::Conversion` and broke `form_with` and URL generation
- **Query sort values are validated at construction** – `Query.new(sort: "bogus")` (and `call`) now raises `ArgumentError` immediately instead of deferring the error to `resolve`. `from_params` still silently drops invalid user-supplied sorts and falls back to the default
- **Query `filter` rejects a block combined with a strategy or `column:`** – `filter(:name, :contains) { ... }` now raises `ArgumentError` at declaration. Previously the strategy and column were silently ignored and the block won
- **Handler `retries` rejects unknown options** – `retries 3, watt: 10` (a `wait:` typo) now raises `ArgumentError` at declaration instead of silently falling back to exponential backoff
- **`Event.publish` validates `caused_by:`** – passing anything but a `Dex::Event` (an event id string, for instance) now raises a prescriptive `ArgumentError` at the publish call instead of a bare `NoMethodError` inside the trace machinery
- **`Event.reconstruct` validates its input** – unknown payload keys, missing required props, mistyped values, and metadata without `id` / `timestamp` / `trace_id` now raise prescriptive `ArgumentError`s. Previously malformed payloads silently produced frozen events with `nil` or mistyped props
- **Anonymous event and handler classes fail fast at async dispatch** – publishing an event that fans out to a `mode :async` handler now raises `ArgumentError` at publish when either class has no name (previously the job enqueued with a nil class name and crashed with `TypeError` in the worker)
- **`:event_received` notifications carry `trace_id:`** – matching the `:event_published` payload shape
- **`as_json` and `props_to_h` are reserved prop names** – `as_json` (Event) and `props_to_h` (Event, Operation, Func) back payload serialization; a prop with either name silently corrupted persisted events, async job payloads, and ticket params by shadowing the method. Declaring one now raises `ArgumentError`
- **Event suppression, mode override, and test capture state are fiber-local** – moved from `ActiveSupport::IsolatedExecutionState` / `Thread.current` to `Fiber[]` storage, matching `Dex.with_context` and `Dex::Trace`. Child fibers and threads now inherit suppression, override, and capture scope the same way they inherit ambient context

### Added

- **`prop` / `prop?` validate the type argument at declaration** – passing a literal value (`prop :email, 123`, `prop :x, "s"`, `prop :x, :sym`, `prop :x, true`) or `nil` now raises `ArgumentError` with a prescriptive message, instead of silently accepting the value as a type that only matches itself via `===`. Shared across `Dex::Operation`, `Dex::Event`, `Dex::Func`, and `Dex::Query`. Classes, Ranges, Regexps, Literal type constructors, and `_Ref` still work.
- **Default messages on declared error codes** – `error :not_found, "No such order"` attaches a human message to a code. `error!(:not_found)` (no message) falls back to it, so the copy lives in one place instead of at every call site. An explicit `error!` message still wins, and a subclass redeclaring the code overrides the inherited message. A message takes exactly one code (`error :a, :b, "msg"` raises); the multi-code form `error :a, :b` is unchanged. Guards auto-declare their code with their message, so `error!(:guard_code)` from `perform` inherits the guard's copy.
- **`:operation_enqueued` instrumentation event** – fires after an operation is enqueued via `async`, with `class:`, `execution_id:` (the ticket's id, or `nil` for fire-and-forget), `queue:`, `scheduled_in:`, `scheduled_at:`, `ticketed:`, and `trace_id:`. For fire-and-forget async (no `ticket_class`), enqueue was previously the only in-process moment with no observable signal.
- **`call_serialized!`** – strict twin of `call_serialized` on `Dex::Operation` and `Dex::Func`. Returns the raw value or raises `Dex::Error`, mirroring the library-wide `call` / `call!` duality, with the same coercion and unknown-key rules.
- **`Dex::Ok#error`** – returns `nil`, symmetric with `Dex::Err#error`, so uniform handling like `result.error&.code` works on both branches without a `NoMethodError` on the success path.
- **`meta` is readable inside `perform`** – `meta` with no arguments now returns the live meta hash, so an operation can read (`meta[:request_id]`) and mutate (`meta[:key] = v`) its own metadata. With values it still merges and returns self for chaining (`op.meta(a: 1).call`).
- **Query `sort default:` standalone form** – `sort default: "-created_at"` (no new columns) sets the default referencing an already-declared sort. Previously the default could only be set while declaring at least one new sort column, so a subclass that just wanted a different default had to declare a throwaway column
- **Handler `to_h` exports the retry wait** – `retry_wait: 10` for a numeric wait, `retry_wait: "custom"` for a Proc; omitted when retries use the default exponential backoff. Previously introspection could not distinguish backoff strategies
- **`:handler_retrying` notification** – fired when an async handler attempt fails and a retry is scheduled, with `class:`, `event_class:`, `event_id:`, `attempt_number:`, `delay:`, and the swallowed `error:`. Retried attempts look like successful runs to the queue backend (each retry is a fresh job), so this is the failure signal for error trackers; the final attempt still raises to the backend
- **`Dex::Trace.with_frame` accepts `trace_id:`** – when the frame auto-starts a trace, the given id seeds it, so a boundary frame can continue a trace id carried by an incoming payload. Ignored when a trace is already active
- **`Dex::Wire`** – canonical outcome codec. `Wire.execute { ... }` captures a block's outcome (Ok, Err, or uncaught exception) into a wire-safe hash; `Wire.encode` / `Wire.decode` handle the direct path; `Wire.not_found(key:)` is the routing-layer sentinel. `FailedOutcome`, `NotFound`, and `MalformedResponse` are the decode-side exception classes. Useful for audit trails, async job results, replay-from-storage, and cross-process outcome serialization over any transport
- **`Dex::Instrumentation`** – lightweight pub/sub notification bus. `subscribe(:name) { ... }`, `subscribe_all { ... }`, `notify(:name, **payload)`, `clear!`. Zero cost when nobody is listening. Built-in notifications: `:operation_started`, `:operation_finished`, `:event_published`, `:event_received`, `:handler_started`, `:handler_finished`. Payloads carry `Dex::Ok` / `Dex::Err` / raw `Exception` as the outcome, so subscribers can pattern-match to branch. Enables custom logging, metrics, OpenTelemetry bridges, and debug overlays without reaching into dexkit's internals
- **`Dex::Event.reconstruct(class_or_name, payload, metadata)`** – public event reconstruction from a serialized payload and metadata hash. String- or symbol-keyed hashes both accepted. String class names resolve via `const_get`. Replaces the previous private `Handler._event_reconstruct`, which is now a thin delegator
- **`Dex::Event.dispatch_received(event, origin:)`** – run handlers for an event without triggering publish-side effects (no persistence, no `:event_published` notification). Intended for custom message-queue consumers and event replay tooling. Emits `:event_received` and stamps `origin_service` onto the dispatched event's metadata. Suppression still applies
- **`Dex::Operation.call_serialized(hash)`** and **`Dex::Func.call_serialized(hash)`** – execute from a string- or symbol-keyed hash of params. Only present keys are coerced, so ambient context injection and prop defaults still apply. Useful as a first-class public entry point for JSON dispatch (webhooks, queue messages, replay-from-log, admin tooling)
- **`Dex.configuration.service_name`** – top-level service identity. `nil` by default; setter validates to a non-empty String. Used by `Dex::Wire.execute` to enrich failed-outcome hashes and available generally for log context and multi-service correlation
- **`Dex::Trace::Frame::External`** – generic boundary frame for opaque external invocations (webhooks, scheduled batches, third-party API calls). Fields: `id`, `kind`, `target`, `duration_ms`. Serializes and restores via `Trace.dump` / `Trace.restore`. Dispatches via `Frame.build(hash)` with `type: :external`
- **`Dex::Event::Metadata#origin_service`** – new attribute, nil by default, set when an event is dispatched via `dispatch_received(origin:)`. Not included in `as_json`

### Breaking

- **`_Ref(lock: true)` acquires the row lock inside the transaction, not during `new(...)`** – previously the lock was taken by `Model.lock.find(id)` while coercing the prop, before the pipeline opened its transaction. On PostgreSQL the `FOR UPDATE` ran in an implicit auto-commit statement and released immediately, leaving `perform` unprotected. Now the lock is acquired via `lock!` right after the transaction begins and before `perform` runs, so it actually protects the work. `lock!` also reloads the record (fresh data under lock), multiple lock-flagged props lock in prop-declaration order (deterministic, reduces deadlock risk), and instances passed directly are now re-locked too (before, they passed through unlocked). `_Ref(lock: true)` is now rejected at declaration on `Dex::Func`, `Dex::Event`, and `Dex::Query` (no transaction pipeline), and raises `ArgumentError` at call time on an operation whose transaction is disabled. If you relied on the old construction-time lock or on instances skipping the lock, review those call sites.
- **A declared `success` type now validates `nil` too** – previously a `nil` return skipped success-type validation entirely, so `success String` with a `perform` returning `nil` silently produced `Ok(nil)` and `_Nilable` success types were meaningless. `nil` is now checked against the declared type: if the type doesn't accept `nil`, returning `nil` raises `ArgumentError` with a message pointing at `_Nilable`. Operations that relied on `nil` slipping past a non-nilable success type must declare `success _Nilable(...)`. Before: `success String` + `perform { nil }` returned `Ok(nil)`; after: it raises.
- **`rescue_from` now converts exceptions raised by guard blocks and by `_Ref(lock: true)` acquisition** – the guard and transaction layers sit above `rescue` in the pipeline, so an exception raised inside a `guard` block, or by a lock's `lock!` (e.g. `ActiveRecord::RecordNotFound`), previously propagated raw past any declared `rescue_from`. It is now converted to the mapped error before it leaves the layer, so it comes back as an `Err` (with the original exception under `details[:original]`), matching how `rescue_from` handles exceptions from `perform`. Unmatched exceptions still propagate raw. Before: a guard block raising `RuntimeError` under `rescue_from RuntimeError, as: :oops` raised; after: it returns `Err(:oops)`.
- **`after_commit` defers to an ambient transaction even when the operation's own transaction is disabled** – a `transaction false` operation run inside a user-opened `ActiveRecord::Base.transaction` previously flushed its `after_commit` callbacks immediately, so they fired even if the surrounding transaction later rolled back. Callbacks now defer to the outermost real commit and are dropped on rollback, tracking the actual transaction boundary rather than the operation's setting (Rails 7.2+; on older Rails a disabled-transaction op with no ambient transaction still flushes at pipeline end). If you relied on immediate firing inside an ambient transaction, that side effect now waits for the commit.
- **Async handler enqueue defers until the surrounding DB transaction commits** – publishing an event inside an open ActiveRecord transaction (an operation's `transaction true`, or one you opened yourself) no longer enqueues `mode :async` jobs immediately. The enqueue happens after the outermost transaction commits, and is dropped on rollback. Before: jobs could run against uncommitted data, and a rollback left ghost jobs running for an event whose store row was rolled back. After: handlers see committed state, rolled-back events dispatch nothing. If you relied on enqueue-before-commit (e.g., a job that polls for the row), enqueue it explicitly outside the transaction. Deferral requires Rails 7.2+ (`ActiveRecord.after_all_transactions_commit`); on older versions or without ActiveRecord, enqueue stays immediate. Publishing outside a transaction is unchanged
- **Around callbacks no longer replace the operation's return value** – previously, on the normal (non-`success!`) path, the outermost around callback's return value became the operation's result, so a timing callback ending in a log statement silently turned the result into `nil`/`true`. The operation now always returns `perform`'s result; whatever an around callback returns is ignored, and an around that never yields skips `perform` and returns `nil`. If you relied on an around callback transforming the result, move that logic into `perform` or a custom layer.
- **`rescue_from` picks the most specific matching handler** – previously the last-declared matching handler won, so `rescue_from Stripe::CardError, as: :card_declined` followed by `rescue_from Stripe::StripeError, as: :provider_error` silently mapped card errors to `:provider_error`. Now the handler with the most specific exception class wins regardless of declaration order; among handlers for the same exception class, the latest declaration wins (subclasses can still override inherited mappings). Review any operation that declared a general handler after a specific one and relied on the general one winning.
- **Advisory locking removed from the core library** – `Dex::Layer::Lock`, the `advisory_lock` DSL, the `:lock_timeout` error code, and the `lock` pipeline step are gone. Default pipeline drops from 7 to 6 layers: `trace > result > guard > transaction > rescue > callback`. `explain` no longer reports a `lock:` key, and `contract.to_h[:pipeline]` no longer includes `:lock`. **Migration:** the feature is recast as an [Operation Recipe](/operation/recipes/advisory-lock) – copy the ~30-line layer into your app and `use` it with `before: :transaction`. The DSL shape and `Dex::Error(code: :lock_timeout)` semantics are preserved, only ownership changes. Rationale: the previous layer was a thin wrapper around an external gem that wasn't in the gemspec, and users own the tradeoffs better than the library does. Same rationale that drove `once` and `record` out of core in 0.9.
- **`.call` now returns `Ok`/`Err` by default; `.call!` raises** – `Dex::Operation` and `Dex::Func` swap their calling convention. `.call` is now the safe path (returns `Dex::Ok` on success, `Dex::Err` on `Dex::Error`). `.call!` is the strict path (returns the raw value or raises `Dex::Error`). Non-Dex exceptions propagate in both cases. Both forms work at class and instance level: `Order::Place.call(...)`, `Order::Place.call!(...)`, `op.call`, `op.call!`.
  - **Fire-and-forget regression**: code that previously did `Order::Place.call(...)` in a cron job, after_commit hook, or any place the return value was ignored relied on raises to surface failures. After this change, an ignored `Err` is a silent drop — your error tracker never sees it. **Migrate fire-and-forget callers to `call!`.**
  - `.safe` is removed entirely — `.safe.call` becomes `.call`, the `SafeProxy` / `SafeWrapper` classes and the `.safe` instance method are gone. `safe` is no longer a reserved prop name; `call!` now is.
  - `async.call` still returns a `Ticket`. `async.call!` raises `NoMethodError` with a prescriptive message pointing at `ticket.wait!` — the raw-or-raise choice happens at retrieval time.
  - `Dex::Query` (`Query.call` returns a relation) and `Dex::Event` (events use `publish`) are unaffected — no hidden breakage there.
  - Test helpers follow the same rename: `call_operation` / `call_func` return `Ok`/`Err`, `call_operation!` / `call_func!` return raw/raise.
- **Event handler execution mode moved from the publisher to the handler.** `Dex::Event.publish(sync:)` and `event.publish(sync:)` no longer accept the `sync:` kwarg. Each `Dex::Event::Handler` subclass declares its own mode with `mode :inline` or `mode :async`. Publishers call `Event.publish(...)` with no mode flag; one publish call can fan out to handlers running in different modes.
  - **Default mode changed from async to `:inline`.** Every pre-existing handler that relied on implicit async dispatch will now run inline in the publisher's call stack after upgrade, sharing the publisher's transaction. Apps that want the old behavior must either add `async` to each affected handler class or set `Dex.configure { |c| c.event_handler_mode = :async }`. This is the single biggest behavior change in this release – review every handler before deploying.
  - Resolution order: explicit DSL > inherited from parent > `Dex.configuration.event_handler_mode` > `:inline`.
  - Dispatch order inside `Bus.publish` is now: all async handlers enqueue first (fire-and-forget), then inline handlers run. Prevents a crashing inline handler from silently dropping downstream async subscribers.
  - Declaring `mode :async` without ActiveJob loaded raises `LoadError` at handler class-load time (was: runtime `LoadError` at publish time). `Dex.configuration.event_handler_mode = :async` enforces the same check at config time.
  - Declaring `retries` on an inline handler raises `ArgumentError` at declaration (either order). When a child handler overrides a parent's `mode :async` to `mode :inline`, the inherited retry config reports as `nil` from `_event_handler_retry_config` and `to_h` drops the `:retries` key, so introspection can't lie about unreachable retries.
  - `Handler.to_h` now includes a `:mode` key (`:inline` or `:async`).
  - `sync` is no longer a reserved event prop name.
  - **New:** `Dex::Event.with_handler_mode(:inline|:async) { ... }` block override for bulk operations. Inside the block, every handler for every published event runs in the given mode, ignoring its declared mode. Restores previous value on exit (also on exception), nests sanely, and raises `LoadError` if set to `:async` without ActiveJob loaded. Suppression still takes precedence.
  - **Migration:** for each handler, declare `mode :inline` or `mode :async` explicitly. For each `publish(sync: true)` call site, drop the kwarg and ensure the relevant handlers declare `mode :inline` (now the default).

## [0.12.0] - 2026-04-16

### Breaking

- **`Dex::Ok` and `Dex::Err` are now standalone classes** -- previously `Dex::Operation::Ok` / `Dex::Operation::Err` with aliases. `Dex::Operation::Ok` and `Dex::Operation::Err` are no longer defined. Use `Dex::Ok` / `Dex::Err` directly
- **`Ok` no longer delegates method calls to the wrapped value** -- `method_missing` / `respond_to_missing?` removed from `Dex::Ok`. Use pattern matching (`in Ok[value]` or `in Ok(key:)`) or explicit unwrapping (`.value` / `.value!`) instead
- **`zeitwerk` runtime dependency removed** -- it was imported but never used

### Removed

- **Thin test helper wrappers removed** — `assert_params`, `assert_accepts_param`, `assert_success_type`, `assert_error_codes`, `assert_contract`, `assert_invalid_params`, `assert_valid_params`, `refute_ok`, `refute_err`, `assert_rolls_back`, `assert_commits`, `assert_event_trace`, `assert_same_trace` removed. Each was a one-liner over standard Minitest assertions or `op.contract` accessors -- the wrappers added indirection without meaningful DX improvement

### Added

- **`Dex::Func`** – computation primitive. Same props, error handling, and `call` convention as Operation, but with a minimal 1-layer pipeline (Result only). No transactions, callbacks, guards, async, or tracing – the minimal API surface signals "this class computes a value." Supports `safe.call` (Ok/Err), ambient context, contract/export, and registry. `use` raises `NoMethodError` with a prescriptive message pointing to Operation
- **`Dex::Halt` / `Dex::HaltInterceptor`** -- halt flow-control primitives moved from `Dex::Operation::Halt` to top-level `Dex::Halt` (`halt.rb`) and `Dex::HaltInterceptor` (`halt_interceptor.rb`), shared by Operation and Func pipelines
- **`Dex::Layer#capture_outcome`** – layer helper that observes the outcome of inner pipeline execution with correct halt/exception re-propagation. Yields the raw return value and any `Dex::Error` to a block, then re-raises the halt or exception so the pipeline continues normally. Use this in custom layers that need to observe outcomes without intercepting them
- **`Dex::Layer#replay_outcome`** – layer helper that re-injects a stored outcome into the pipeline. Given a value, returns it as the pipeline result. Given a `Dex::Error`, re-raises it as a halt. Use this in custom layers that replay cached or stored results
- **`ctx.meta` and `op.meta(**kv)`** – call-site metadata via `op.meta(key: value)` set before `call`, serialized across async job boundaries. Layers read `ctx.meta` for user-defined concerns (idempotency keys, correlation IDs, etc.)
- **`Dex::Id.scope_key(namespace, **components)`** – canonical key builder for constructing namespaced keys with URL-escaped components. `Dex::Id.scope_key("lock", order_id: 42, region: "us/east")` produces `"lock/order_id=42/region=us%2Feast"`
- **`props_to_h`** – public method on operations that serializes the operation's props to a plain hash. Useful for logging, debugging, and custom persistence
- **`Dex::Operation::ResultCoder`** – public API for encoding and decoding operation results through the pipeline's type coercion layer. Used by ticket tracking and available for custom persistence integrations
- **Prescriptive `Ok`/`Err` inspect** – `Ok` and `Err` now include rich `inspect` (and `to_s`) output showing the source operation/func class, error code, message, and all declared error codes. Combined with Ruby's exhaustive `case/in` (which raises `NoMatchingPatternError` on unmatched patterns), every unhandled error code produces an immediately actionable crash message – no opt-in needed
- **`Dex::Func::TestHelpers`** – `call_func` (safe, returns Ok/Err) and `call_func!` (raw value or raises) mirror the operation test helpers. Supports `testing MyFunc` subject declaration. Available standalone via `require "dex/func/test_helpers"` or bundled via `Dex::TestHelpers`
- **`assert_publishes`** – event test helper that combines `capture_events` and `assert_event_published` in one call. `assert_publishes(Order::Placed, order_id: 1) { Order::Place.call(...) }` captures events from the block and asserts the expected event was published. Only events published inside the block are checked

### Changed

- **`assert_enqueues_operation` now takes a block** – wraps arbitrary code that should enqueue an operation job. Before: `assert_enqueues_operation(op, name: "Alice")` (called the operation itself). After: `assert_enqueues_operation(MyOp) { MyOp.new(name: "Alice").async.call }`. This is consistent with `refute_enqueues_operation` and allows testing side-effect enqueuing
- **Pipeline middleware is now `Dex::Layer` classes** — each pipeline behavior (tracing, transactions, guards, callbacks, etc.) is now its own class inheriting from `Dex::Layer`, replacing the previous wrapper module pattern. The user-facing DSL is unchanged (`transaction`, `guard`, `error!`, `success!`, `after_commit`, etc.). **Custom middleware authors** must rewrite wrapper modules as Layer subclasses: `module MyWrapper` with `_name_wrap` becomes `class MyLayer < Dex::Layer` with `call(ctx, &next_step)`. `ClassMethods` becomes `module DSL`. `self` (the operation) is now `ctx.operation`. Pipeline inspection uses `.pipeline.layers` instead of `.pipeline.steps`, and entries have `.layer` instead of `.method`. See the [Middleware docs](/operation/pipeline) for the new pattern
- **Layer internal methods moved from DSL modules to Layer class methods** — internal reader methods like `_guard_list`, `_callback_list`, `_rescue_handlers`, `_declared_errors`, `_success_type`, and `_has_declared_errors?` are no longer mixed into Operation/Handler classes via DSL modules. They are now class methods on the Layer class itself: `Layer::Guard.definitions(klass)`, `Layer::Callback.list(klass, type)`, `Layer::Callback.any?(klass)`, `Layer::Rescue.handlers(klass)`, `Layer::Result.declared_errors(klass)`, `Layer::Result.success_type(klass)`. Code that called these methods on Operation classes directly (e.g. `MyOp._declared_errors`) must use the Layer class method instead (e.g. `Dex::Layer::Result.declared_errors(MyOp)`)
- **Explain private helpers moved off Operation** — the `_explain_*` private methods are no longer mixed into Operation's singleton class. They are now private class methods on the `Explain` module itself. The public `Operation.explain(**kwargs)` API is unchanged
- **Pipeline order** — trace > result > guard > lock > transaction > rescue > callback
- **Typed trace frames** — `Dex::Trace.current` now returns frozen `Data` objects (`Dex::Trace::Frame::Actor`, `Frame::Operation`, `Frame::Handler`) instead of mutable hashes. Each frame has typed accessors (`.type`, `.id`, `.class_name`, `.actor_type`, `.event_class`, etc.) and polymorphic `.to_s`. `push` still accepts hashes (converted internally). `dump` still returns serializable hashes. Code that reads frame fields via `frame[:class]` should use `frame.class_name`; `frame[:type]` becomes `frame.type`. Recorded traces (DB JSON column) are unaffected — they remain hash arrays

## [0.11.0] - 2026-03-14

### Breaking

- **`Dex::Event::Trace` removed** – the shim module was a pure pass-through to `Dex::Trace`. All callers should use `Dex::Trace` directly: `Dex::Trace.with_event_context(event)`, `Dex::Trace.current_event_id`, `Dex::Trace.trace_id`, `Dex::Trace.dump`, `Dex::Trace.restore(data)`, `Dex::Trace.clear!`
- **`event_context` / `restore_event_context` configuration removed** – the legacy dual context system for capturing arbitrary metadata at publish time and restoring ambient state in async handlers has been removed. Before: `config.event_context = -> { { user_id: Current.user&.id } }` captured an untyped hash into event metadata, and `config.restore_event_context` restored it before async handler execution. After: use `Dex.with_context` with typed event props via the `context` DSL instead — context values are captured as regular props at publish time, serialized automatically, and available on the event in handlers without ambient state restoration. `Metadata.context` field has been removed from event metadata and serialization
- **`event.context` instance method removed** – the metadata delegate that returned the `event_context` config output is gone. Context data should be declared as typed props with the `context` DSL

### Removed

- **`assert!` removed from operations** — `assert!(:code) { value }` and `assert!(value, :code)` are no longer available. Use `error!(:code) unless value` instead – it's equally concise and doesn't require learning a separate method
- **`assert_all_succeed` / `assert_all_fail` removed from test helpers** — use a simple loop with `assert_ok` / `assert_err` instead
- **`dex/event_test_helpers` shim removed** — use `require "dex/event/test_helpers"` directly
- **`assert_operation` / `assert_operation_error` removed from test helpers** — use `call_operation` + `assert_ok` / `assert_err` instead, which are more composable
- **`assert_trace_includes` / `assert_trace_actor` / `assert_trace_depth` removed from test helpers** — use `Dex::Trace.current`, `Dex::Trace.actor` directly with standard Minitest assertions

### Added

- **`Dex::Id.parse`** – parse a Stripe-style ID back into prefix, timestamp, and random components. Returns `Dex::Id::Parsed` (a `Data.define` value object)
- **`Dex::Id.generate` now validates prefix format** – prefix must match `/\A[a-z][a-z0-9_]*_\z/` (lowercase alphanumeric with internal underscores, ending in underscore). Internal prefixes (`op_`, `ev_`, `tr_`, `hd_`) already comply
- **`Dex::Id.generate` accepts `random:` width option** – controls the number of random suffix characters (default 12, minimum 8). `Dex::Id.generate("ord_", random: 16)` produces a longer ID with more collision resistance
- **`Dex::Tool.from` accepts Query classes** – `Dex::Tool.from(Order::Query, scope: -> { ... }, serialize: -> { ... })` turns a `Dex::Query` into an LLM-callable tool with mandatory scope injection, serialization, and result limiting. Supports `limit:`, `only_filters:`, `except_filters:`, and `only_sorts:` for fine-grained control. Context-mapped and `_Ref` props are auto-excluded from the tool schema. Returns paginated results with `{ records:, total:, limit:, offset: }`. All options are validated at registration time with prescriptive error messages. Excluded filters are enforced at runtime — the agent cannot bypass filter restrictions even by sending unlisted params
- **Ticket tracking for async operations** – `ticket_class` configuration option enables persistent ticket tracking. `async.call` returns a `Dex::Operation::Ticket` wrapping the ticket record and the enqueued job. Delegated accessors: `id`, `operation_name`, `status`, `error_code`, `error_message`, `error_details`. Predicate methods: `completed?`, `error?`, `failed?`, `pending?`, `running?`, `terminal?`. `reload` refreshes from the database. `to_param` returns the ID for Rails path helpers. `as_json` provides a ready-made JSON representation for polling endpoints. `Ticket.from_record(record)` constructs a ticket from any ticket record for status pages and admin dashboards. Ticket schema: `execution_id` (string PK), `name`, `status` (`pending`/`running`/`completed`/`error`/`failed`), `params`, `result`, `error_code`, `error_message`, `error_details`
- **Outcome reconstruction** – `ticket.outcome` reconstructs `Ok` or `Err` from a terminal ticket's business outcome. `completed` records produce `Ok(result)` with deep-symbolized keys for pattern matching, `error` records produce `Err(Dex::Error)` with symbolized code and details, and non-terminal or `failed` records return `nil`. Result hashes wrapped in `_dex_value` are transparently unwrapped
- **`ticket.wait(timeout, interval:)` and `ticket.wait!(timeout, interval:)`** – speculative sync for async operations. `wait` polls the ticket until a business outcome is available or the timeout expires, returning `Ok`/`Err` or `nil` on timeout. `wait!` unwraps `Ok` and re-raises `Err`, raising `Dex::Timeout` on timeout. Both raise `Dex::OperationFailed` if the operation crashed (infrastructure failure). Interval accepts a fixed number or a callable for backoff strategies. Timeouts above 10 seconds emit a warning
- **`Dex::OperationFailed`** – new exception class (inherits `StandardError`, not `Dex::Error`) raised by `wait`/`wait!` when an async operation crashed with an infrastructure failure (status `"failed"`). Exposes `operation_name`, `exception_class`, and `exception_message`
- **`Dex::Timeout`** – new exception class (inherits `StandardError`, not `Dex::Error`) raised by `wait!` when the timeout expires without the operation reaching a terminal state. Exposes `timeout`, `ticket_id`, and `operation_name`
- **`Dex.actor`** – convenience reader for the current trace actor. Returns the actor hash in the same shape you passed to `Dex::Trace.start` (e.g. `{ type: "user", id: "42" }`), or `nil` when no actor is set. Symmetric with `Dex.context`
- **`Dex.system(name = nil)`** – convenience helper for building system actor hashes. `Dex.system` returns `{ type: :system }`, `Dex.system("payroll")` returns `{ type: :system, name: "payroll" }`. Use with `Dex::Trace.start(actor: Dex.system("nightly_cleanup"))`
- **`Ok#deconstruct` and `Err#deconstruct`** – array deconstruct support for pattern matching. `in Dex::Ok[value]` binds the raw value; `in Dex::Err[error]` binds the `Dex::Error` instance. Complements the existing hash deconstruct (`in Dex::Ok(key:)`, `in Dex::Err(code:)`)

### Changed

- **`async.call` returns `Ticket` instead of ActiveJob instance** – callers that previously captured the return value of `async.call` to access the raw job must use `ticket.job` instead. The job is still accessible via the ticket. Code that ignores the return value (`op.async.call` without assignment) is unaffected
- **`safe` and `async` are non-composable** – `op.safe.async` raises `NoMethodError` with a prescriptive message guiding toward `wait`/`wait!`. `op.async.safe` raises the same. Previously both raised generic `NoMethodError`

## [0.10.0] - 2026-03-09

### Added

- **`field` / `field?` DSL for forms** – `field :name, :string` declares a required field with auto-presence validation; unconditional explicit presence validators deduplicate with it, while scoped/conditional validators still layer on top. `field? :notes, :string` declares an optional field (nil by default). Both support `desc:` for metadata and `default:` for defaults. Raw `attribute` remains available as an escape hatch
- **Form registry and description** – `Dex::Form` now extends `Registry`, giving forms `description`, `Dex::Form.registry`, and `deregister` – the same ecosystem as Operation, Event, and Handler
- **Form ambient context** – forms support the same `context` DSL as Operation and Event. `context :locale` auto-fills from `Dex.context` during initialization. Uses the same shared `ContextDSL` module with Form-specific injection
- **Form export** – `Form.to_h` (class-level schema), `Form.to_json_schema`, and `Dex::Form.export(format:)` for bulk export. Nested forms are recursively included in both formats, and bulk export returns top-level named forms without listing nested helper classes separately
- **Query registry, description, context, and export** – `Dex::Query` now extends `Registry` (giving `description`, `Dex::Query.registry`, `deregister`), includes `ContextSetup` (enabling `context :tenant` to auto-fill from `Dex.with_context`), and adds `Query.to_h`, `Query.to_json_schema`, `Dex::Query.export(format:)`. Query is now a full citizen alongside Operation, Event, and Form

### Changed

- **Shared context DSL** – extracted `Dex::ContextDSL` as a shared module used by both `ContextSetup` (Operation/Event) and `Form::Context`. No behavior change for Operation or Event

## [0.9.0] - 2026-03-09

### Breaking

- **Unified execution tracing replaces event-only tracing** – `Dex::Trace` is a new fiber-local trace that spans operations, events, and handlers. Operations get `op_...` execution IDs, events get `ev_...` IDs (replacing UUIDs), handlers get `hd_...` IDs, and traces are correlated with `tr_...` IDs. `event.trace { }` is removed – use `caused_by:` for explicit event causality and `Dex::Trace.start(actor:)` at request/job boundaries
- **Operation record primary keys are now string IDs** – records use the operation's `op_...` execution ID as a string primary key instead of auto-increment integers. The recording schema adds `trace_id`, `actor_type`, `actor_id`, and `trace` columns. Existing tables need a migration to adopt the new schema
- **Mongoid transaction support removed** — `transaction :mongoid` and `config.transaction_adapter = :mongoid` are no longer valid. Dex no longer ships a Mongoid transaction adapter. Before: Mongoid transactions could be enabled via configuration or per-operation DSL. After: both forms raise `ArgumentError` immediately at declaration/configuration time. Mongoid-only apps continue to work — transactions are automatically disabled (no adapter detected), and `after_commit` fires immediately after success. If you need Mongoid multi-document transactions, call `Mongoid.transaction` directly inside `perform`
- **Recording backends now validate required attributes before use** — Dex no longer silently drops missing `params`, `result`, `status`, or `once` attributes from `record_class`. Before: partial ActiveRecord/Mongoid recording models could appear to work while losing status transitions, replay data, or async params. After: Dex raises `ArgumentError` naming the missing attributes required by core recording, async record jobs, or `once`. Apps using minimal recording models must add the required columns/fields or explicitly disable the features that need them

### Added

- **`Dex::Trace` API** – `start(actor:, trace_id:)`, `.trace_id`, `.current`, `.current_id`, `.actor`, `.to_s`, `.dump`, `.restore`. Fiber-local, auto-starts when no trace is active, serializes across async job boundaries
- **Trace persistence** – operation records and event stores persist `id`, `trace_id`, `actor_type`, `actor_id`, and `trace` when the columns exist. Event metadata includes `event_ancestry` for materialized-path tree queries
- **`Dex::Id`** – Stripe-style prefixed ID generation with embedded timestamps for sortability

### Fixed

- **Mongoid-only Rails compatibility** — Dex boots and runs cleanly in Mongoid-only Rails apps without `activerecord` loaded, with prescriptive `LoadError`s for unsupported paths such as `advisory_lock` and async event dispatch without `ActiveJob`
- **ActiveRecord transaction auto-detection is stricter** — Dex now enables the ActiveRecord transaction adapter only when an ActiveRecord connection pool actually exists. Before: merely loading `activerecord` could make Mongoid-backed operations try to open an ActiveRecord transaction and fail with `ActiveRecord::ConnectionNotDefined`. After: unconfigured ActiveRecord no longer activates transactions implicitly
- **Mongoid async/recording serialization** — `_Ref(Model)` serializes IDs via `id.as_json`, so `BSON::ObjectId` values round-trip through async operations, async events, and recording without `ActiveJob::SerializationError`. Recording and `once` sanitize untyped Mongoid document results to JSON-safe payloads
- **Mongoid query and form parity** — query adapter detection and scope merging normalize Mongoid association scopes to `Mongoid::Criteria`, uniqueness validation excludes persisted Mongoid records correctly and uses a case-insensitive regex path for `case_sensitive: false`, and `_Ref(lock: true)` fails fast for model classes that do not support `.lock`

## [0.8.0] - 2026-03-09

### Added

- **Registry** — `Dex::Operation.registry`, `Dex::Event.registry`, and `Dex::Event::Handler.registry` return frozen Sets of all named subclasses. Populated automatically via `inherited`; anonymous and stale (unreachable after code reload) classes are excluded. `deregister(klass)` removes entries. `clear!` empties the registry. Zeitwerk-compatible — registries reflect loaded classes; eager-load to get the full list
- **Description & prop descriptions** — `description "text"` class-level DSL for operations and events. `desc:` keyword on `prop`/`prop?` for per-property descriptions (validated as String). Both appear in `contract.to_h`, `to_json_schema`, and `explain` output. Optional — no error or warning when omitted
- **`contract.to_h` export** — serializes the full operation contract to a plain Ruby Hash: `name`, `description`, `params` (with typed strings and `desc`), `success`, `errors`, `guards`, `context`, `pipeline`, `settings`. Types are human-readable strings (`"String"`, `"Integer(1..)"`, `"Ref(Product)"`, `"Nilable(String)"`). Omits nil/empty fields
- **`contract.to_json_schema` export** — generates JSON Schema (Draft 2020-12) from the operation contract. Default section is `:params` (input schema for LLM tools, form generation, API validation). Also supports `:success`, `:errors`, and `:full` sections
- **Event export** — `Event.to_h` and `Event.to_json_schema` class methods for serializing event definitions. Same type serialization as operations
- **Handler export** — `Handler.to_h` returns name, events (array), retries, transaction, and pipeline metadata. `handled_events` returns all subscribed event classes
- **Bulk export** — `Dex::Operation.export(format: :hash|:json_schema)`, `Dex::Event.export(format: :hash|:json_schema)`, `Dex::Event::Handler.export(format: :hash)`. Returns arrays sorted by name — directly serializable with `JSON.generate`
- **`Dex::Tool` — ruby-llm integration** — bridges dexkit operations to [ruby-llm](https://rubyllm.com/) tools. `Dex::Tool.from(Op)` generates a `RubyLLM::Tool` from an operation's contract. `Dex::Tool.all` converts all registered operations. `Dex::Tool.from_namespace("Order")` filters by namespace. `Dex::Tool.explain_tool` provides a built-in preflight check tool. Lazy-loaded — ruby-llm is only required when you call `Dex::Tool`
- **`Dex::TypeSerializer`** — converts Literal types to human-readable strings and JSON Schema. Handles `String`, `Integer`, `Float`, `Boolean`, `Symbol`, `Hash`, `Date`, `Time`, `DateTime`, `BigDecimal`, `_Nilable`, `_Array`, `_Union`, `_Ref`, and range-constrained types (`_Integer(1..)`)
- **Rake task `dex:export`** — `rake dex:export` with `FORMAT=hash|json_schema`, `SECTION=operations|events|handlers`, `FILE=path` environment variables. Auto-loaded via Railtie in Rails apps
- **Rake task `dex:guides`** — `rake dex:guides` installs LLM-optimized guides as `AGENTS.md` files in app directories (`app/operations/`, `app/events/`, `app/event_handlers/`, `app/forms/`, `app/queries/`). Only writes to directories that exist. Stamps each file with the installed dexkit version. The event guide is installed to both `app/events/` and `app/event_handlers/` when either exists. Existing hand-written `AGENTS.md` files are detected and skipped (`FORCE=1` to overwrite). Override paths with `OPERATIONS_PATH`, `EVENTS_PATH`, `EVENT_HANDLERS_PATH`, `FORMS_PATH`, `QUERIES_PATH` environment variables
- **`explain` includes `description`** — `explain` output now contains `:description` when set on the operation
- **`explain` class method for operations** — `MyOp.explain(**kwargs)` returns a frozen Hash with the full preflight state: resolved props, context source tracking (`:explicit`/`:ambient`/`:default`), per-guard pass/fail results with messages, once key and status (`:fresh`/`:exists`/`:expired`/`:pending`/`:invalid`/`:misconfigured`/`:unavailable`), advisory lock key, record/transaction/rescue/callback settings, pipeline steps, and overall `callable` verdict (accounts for both guard failures and once blocking statuses). No side effects — `perform` is never called. Gracefully handles invalid props — returns partial results with `error` key instead of raising, class-level information always available. Respects pipeline customization — removed steps report inactive. Custom middleware can contribute via `_name_explain` class methods

### Breaking

- **`contract.to_h` returns rich format** — `contract.to_h` now returns a comprehensive serialized Hash with string-typed params, description, context, pipeline, and settings instead of the raw `Data#to_h` shape. Before: `contract.to_h[:success]` returned `String` (the class). After: it returns `"String"` (a string). Code doing type comparisons like `contract.to_h[:success] == String` must update to use `contract.success` (which still returns raw types) or compare against `"String"`. The raw Ruby types remain accessible via `contract.params`, `contract.success`, `contract.errors`, `contract.guards`
- **`_Ref` JSON Schema type changed from `"integer"` to `"string"`** — `_Ref(Model)` now serializes as `{ type: "string" }` in JSON Schema. IDs are treated as opaque strings to support Mongoid BSON::ObjectId, UUIDs, and other non-integer primary key formats. Code that relied on `type: "integer"` for Ref params must update

### Fixed

- **`Handler.deregister` now unsubscribes from Bus** — `Dex::Event::Handler.deregister(klass)` removes the handler from both the registry and the event Bus. Previously, deregistered handlers remained subscribed and would still fire on published events
- **Registry prunes stale entries** — `registry` now removes unreachable class references from the backing Set during each call, preventing memory leaks from code reload cycles
- **`description(false)` and `desc: false` now raise `ArgumentError`** — previously accepted as "missing" values due to falsey evaluation. Both DSL methods now validate with `!text.nil?` / `!desc.nil?` to enforce the String requirement, matching the library's fail-fast convention
- **`prop_descriptions` no longer leaks parent descriptions for redeclared props** — when a child class redefines a prop without `desc:`, the parent's description is cleared instead of being inherited. Providing a new `desc:` on the child works as before
- **Rake task validates handler format** — `rake dex:export SECTION=handlers FORMAT=json_schema` now raises a clear error instead of hitting `Handler.export`'s `ArgumentError`

## [0.7.0] - 2026-03-08

### Breaking

- **Operation record schema refactored** — the `response` column is renamed to `result`, the `error` column is split into `error_code`, `error_message`, and `error_details`, `params` no longer has `default: {}` (nil means "not captured"), and `status` is now `null: false`. The `record response: false` DSL option is now `record result: false`. Status value `done` is renamed to `completed`, and a new `error` status represents business errors via `error!`
- **All outcomes now recorded** — previously, only successful operations were recorded in the sync path. Now business errors (`error!`) record with status `error` and populate `error_code`/`error_message`/`error_details`, and unhandled exceptions record with status `failed`
- **Recording moved outside transaction** — operation records are now persisted outside the database transaction, so error and failure records survive rollbacks. Previously, records were created inside the transaction and would be rolled back alongside the operation's side effects
- **Pipeline order changed** — `RecordWrapper` now runs before `TransactionWrapper` (was after). The pipeline order is now: result → once → lock → record → transaction → rescue → guard → callback
- **`Operation.contract` shape changed** — `Contract` gains a fourth field `:guards`. Code using positional destructuring (`in Contract[params, success, errors]`) must be updated to include the new field. Keyword-based access (`.params`, `.errors`, etc.) is unaffected

### Added

- **Ambient context** — `Dex.with_context(current_user: user) { ... }` sets fiber-local ambient state. The `context` DSL on operations and events maps props to ambient keys, auto-filling them when not passed explicitly. Explicit kwargs always win. Works with guards (`callable?`), events (captured at publish time), and nested operations. Introspection via `context_mappings`
- **`guard` DSL for precondition checks** — named, inline preconditions that detect threats (conditions under which the operation should not proceed). Guards auto-declare error codes, support dependencies (`requires:`), collect all independent failures, and skip dependent guards when a dependency fails. `callable?` and `callable` class methods check guards without running `perform` – useful for UI show/hide, disabled buttons with reasons, and API pre-validation. Contract introspection via `contract.guards`. Test helpers: `assert_callable`, `refute_callable`
- **`once` DSL for operation idempotency** — ensures an operation executes at most once for a given key, replaying stored results on subsequent calls. Supports prop-based keys (`once :order_id`), composite keys, block-based custom keys, call-site keys (`.once("key")`), optional expiry (`expires_in:`), and `clear_once!` for key management. Business errors are replayed; exceptions release the key for retry. Works with `.safe.call` and `.async.call`
- **`error_code`, `error_message`, `error_details` columns** — structured error recording replaces the single `error` string column
- **Recommended indexes** — `name`, `status`, `[:name, :status]` composite index, and unique partial index on `once_key` in the migration schema

## [0.6.0] - 2026-03-07

### Added

- **Handler callbacks** — `Dex::Event::Handler` now supports `before`, `after`, and `around` callbacks, same DSL as operations
- **Handler transactions** — `Dex::Event::Handler` supports `transaction` and `after_commit` DSL. Transactions are disabled by default on handlers (opt in with `transaction`)
- **Handler pipeline** — `Dex::Event::Handler` supports `use` for adding custom wrapper modules, same as operations
- **`Dex::Executable`** — shared execution skeleton (Settings, Pipeline, `use` DSL) extracted from Operation and used by both Operation and Handler

### Breaking

- **`transaction false` fully opts out** — operations with `transaction false` no longer route `after_commit` through the database adapter. Previously, `after_commit` on a non-transactional operation would still detect and defer to ambient database transactions (e.g., `ActiveRecord::Base.transaction { op.call }`); now it fires callbacks directly after the pipeline completes. To restore ambient transaction awareness, remove `transaction false` or use `transaction` (enabled)

## 0.5.0 - 2026-03-05

### Added

- **Verified Mongoid support** — operations (transactions, recording, async) and queries now have dedicated Mongoid test coverage running against a MongoDB replica set
- **CI workflow for Mongoid** — GitHub Actions matrix includes a MongoDB replica-set job that runs Mongoid-specific tests

### Breaking

- **`after_commit` now always defers** — non-transactional operations queue callbacks in memory and flush them after the operation pipeline succeeds, matching the behavior of transactional operations. Previously, `after_commit` fired immediately inline when no transaction was active — code that relied on immediate execution (e.g., reading side effects of the callback later in `perform`) must account for the new deferred timing. Callbacks are discarded on `error!` or exception. Nested operations flush once at the outermost successful boundary. Ambient database transactions (e.g., `ActiveRecord::Base.transaction { op.call }`) are still respected via the adapter.

### Fixed

- **Mongoid async recording** — `record_id` is now serialized with `.to_s` so BSON::ObjectId values pass through ActiveJob correctly
- **Mongoid transaction adapter** — simplified nesting logic; the outermost `Mongoid.transaction` block now reliably owns callback flushing, fixing edge cases where nested rollbacks could leak callbacks

## [0.4.1] - 2026-03-04

### Added

- **`after_commit` in operations** — `after_commit { ... }` defers a block until the surrounding database transaction commits
  - ActiveRecord adapter uses `ActiveRecord.after_all_transactions_commit` (requires Rails 7.2+)
  - Mongoid adapter manually tracks callbacks and fires them after the outermost `Mongoid.transaction` commits
  - If called outside a transaction, the block executes immediately

## [0.4.0] - 2026-03-04

### Added

- **Query objects** — `Dex::Query` base class for encapsulating database queries with filtering, sorting, and parameter binding
  - Typed properties via `prop`/`prop?` DSL (same as Operation and Event)
  - `scope { Model.all }` DSL for declaring the base scope
  - **Filter DSL** — `filter :name, :strategy` with built-in strategies: `eq`, `not_eq`, `contains`, `starts_with`, `ends_with`, `gt`, `gte`, `lt`, `lte`, `in`, `not_in`
  - Custom filter blocks: `filter(:name) { |scope, value| ... }`
  - Optional filters (nilable props) are automatically skipped when `nil`
  - **Sort DSL** — `sort :col1, :col2` for column sorts with automatic `asc`/`desc` via `"-col"` prefix convention
  - Custom sort blocks: `sort(:name) { |scope| ... }`
  - Default sort: `sort :name, default: "-created_at"`
  - **Backend adapters** for both ActiveRecord and Mongoid (auto-detected from scope)
  - `scope:` injection for pre-scoping (e.g., `current_user.posts`)
  - `from_params` for binding from controller params with automatic type coercion and sort validation
  - `to_params` for round-tripping query state back to URL params
  - `param_key` DSL for customizing the params namespace
  - ActiveModel::Naming / ActiveModel::Conversion for Rails form compatibility
  - Convenience class methods: `.call`, `.count`, `.exists?`, `.any?`
  - Inheritance support — filters, sorts, and scope are inherited by subclasses
- `Dex::Match` is now included in `Dex::Form` — `Ok`/`Err` are available without prefix inside forms

## [0.3.0] - 2026-03-03

### Added

- **Form objects** — `Dex::Form` base class for user-facing input handling
  - Typed attributes via ActiveModel (`attribute :name, :string`)
  - Normalization on assignment (`normalizes :email, with: -> { _1&.strip&.downcase }`)
  - Full ActiveModel validation support, including custom `uniqueness` validator with scope, case-insensitive matching, conditions, and record exclusion
  - `model` DSL for binding a form to an ActiveRecord model class (drives `model_name`, `persisted?`, `to_key`, `to_param`)
  - `record` reader and `with_record` chainable method for edit/update forms — record is excluded from form attributes and protected from mass assignment
  - `nested_one` / `nested_many` DSL for nested form objects with auto-generated constants, `build_` methods, and `_attributes=` setters
  - Hash coercion, Rails numbered hash format, and `_destroy` filtering in nested forms
  - Validation propagation from nested forms with prefixed error keys (`address.street`, `documents[0].doc_type`)
  - `ActionController::Parameters` support — strong parameters (`permit`) not required; the form's attribute declarations are the whitelist
  - `to_h` / `to_hash` serialization including nested forms
  - `ValidationError` for bang-style save patterns
  - Full Rails `form_with` / `fields_for` compatibility
- **Form uniqueness validator** — `validates :email, uniqueness: true`
  - Model resolution chain: explicit `model:` option, `model` DSL, or infer from class name (`UserForm` → `User`)
  - Options: `scope`, `case_sensitive`, `conditions` (zero-arg or form-arg lambda), `attribute` mapping, `message`
  - Excludes current record via model's `primary_key` (not hardcoded `id`)
  - Declaration-time validation of `model:` and `conditions:` options
- Added `actionpack` as development dependency for testing Rails controller integration
- Added `activemodel >= 6.1` as runtime dependency

### Changed

- `Dex::Match` is now included in `Dex::Operation` – `Ok`/`Err` are available without prefix inside operations. External contexts (controllers, POROs) can still use `Dex::Ok`/`Dex::Err` or `include Dex::Match`.

## [0.2.0] - 2026-03-02

### Added

- **Event system** — typed, immutable event value objects with publish/subscribe
  - Typed properties via `prop`/`prop?` DSL (same as Operation)
  - Sync and async publishing (`event.publish`, `Event.publish(sync: true)`)
  - Handler DSL: `on` for subscription, `retries` with exponential/fixed/custom backoff
  - Async dispatch via ActiveJob (`Dex::Event::Processor`, lazy-loaded)
  - Causality tracing: `event.trace { ... }` and `caused_by:` link events into chains with shared `trace_id`
  - Block-scoped suppression: `Dex::Event.suppress(SomeEvent) { ... }`
  - Optional persistence via `event_store` configuration
  - Context capture across async boundaries via `Dex.with_context` and the `context` DSL
- **Event test helpers** — `Dex::Event::TestHelpers` module
  - `capture_events` block for inspecting published events without dispatching
  - `assert_event_published`, `refute_event_published`, `assert_event_count`
  - `assert_event_trace`, `assert_same_trace` for causality assertions

### Changed

- Extracted shared `validate_options!` helper for DSL option validation
- Added `Dex.warn` for unified warning logging
- Added `Dex::Concern` to reduce module inclusion boilerplate
- Simplified internal method names in standalone classes (AsyncProxy, Pipeline, Jobs, Processor)

### Fixed

- `_Array(_Ref(...))` props now serialize and deserialize correctly in both Operation and Event (array of model references was crashing on `value.id` called on Array)

### Changed

- Extracted `Dex::TypeCoercion` — shared module for prop serialization and coercion, used by both Operation and Event. Eliminates duplication of `_serialized_coercions`, ref type detection, and value coercion logic.
- Extracted `Dex::PropsSetup` — shared `prop`/`prop?`/`_Ref` DSL wrapping Literal's with reserved name validation, public reader default, and automatic RefType coercion. Eliminates duplication between Operation and Event.

## [0.1.0] - 2026-03-01

- Initial public release
- **Operation** base class with typed properties (via `literal` gem), structured errors, and Ok/Err result pattern
- Contract DSL: `success` and `error` declarations with runtime validation
- Safe execution: `.safe.call` returns Ok/Err instead of raising
- Rescue mapping: `rescue_from` to convert exceptions into typed errors
- Callbacks: `before`, `after`, `around` lifecycle hooks
- Async execution via ActiveJob (`async` DSL)
- Transaction support for ActiveRecord and Mongoid
- Advisory locking via `with_advisory_lock` gem
- Operation recording (persistence of execution results to DB)
- `Dex::RefType` — model reference type with automatic `find` coercion
- **Test helpers**: `call_operation`, `call_operation!`, result/contract/param assertions, async and transaction assertions, batch assertions
- **Stubbing & spying**: `stub_operation`, `spy_on_operation`
- **TestLog**: global activity log for test introspection
