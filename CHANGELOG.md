# Changelog

The [original release notes](https://github.com/razorjack/dexkit/blob/befeb9a75c9c5565e5efde7e4cc1637932a673b7/CHANGELOG.md) include longer examples, configuration options and implementation details.

## [Unreleased]

### Breaking

#### Queries and references

- An injected `scope:` used to restrict the base query before filtering and sorting. A custom block could then widen the result. Dex now intersects the **final** relation with the injected scope, including for kiosk queries. Return a relation or criteria from custom filters and sorts. An array raises `ArgumentError`.
- `scope: nil` and `scope: false` used to run the base query. All query entry points now reject them with `ArgumentError`. Omit `scope:` for the base query or pass `Model.none` for no rows. Dex also rejects invalid scopes at construction instead of waiting for `resolve`.
- `from_params` now omits an invalid scalar so the prop default applies. Previously it set the prop to `nil`. Send a blank string to clear an optional field. `from_serialized` now raises `Dex::InvalidInput` for `sort: false` or a `coerce:` hook that returns `nil` for supplied data. Omit `sort` or pass `nil` for the default and return a typed value from the hook.
- Use `_Ref(M)` alone or with `_Nilable` and at most one `_Array`. Other wrappers now raise `ArgumentError` at declaration. Some used to fail at construction. Others skipped ID conversion, authorized lookups or locks.
- Column and compound sorts used to append to an order from the `scope` block, so the requested column only broke ties. They now use `reorder` and replace it. Without a sort, the scope's order still applies. Custom sort blocks still receive the scope's order; call `reorder` in the block to replace it.
- For an optional prop, every filter now skips an empty Array or Set, like `nil`. Custom blocks used to receive them. Remove `next if value.empty?` guards from optional props. A required prop's empty list still reaches the block, so declare the prop with `prop` when `[]` should match no records.
- `from_params` now strips surrounding whitespace from strings, array elements and `sort`, and a whitespace-only value clears an optional prop like a blank one. A `coerce:` hook receives the stripped value. `from_serialized` keeps values as given.
- With `sort_param direction:`, `to_params` used to write the signed token (`sort: "-email"`). It now writes `sort: "email", direction: "desc"`, the form `from_params` reads. A direction param named `sort` or after a prop now raises `ArgumentError`; previously one value overwrote the other.
- `with`, `sort_name` and `sort_direction` are now reserved query prop names. Rename props that use them.

#### Events, context and declarations

- Events and `Dex.with_context` now copy and freeze nested hashes, arrays and strings. Previously a mutation could change what later calls or async handlers saw. Copy values before editing them. Models stay shared, and context preserves indifferent access. Event metadata values are frozen too.
- `Event.reconstruct` now rejects a prop supplied under both String and Symbol keys. Previously the Symbol key won. Supply each prop once.
- Default error messages, sort tokens from `to_params` and guard dependency lists are now read-only. Mutating them used to affect later calls and now raises `FrozenError`. Edit a copy.
- Dex rejects invalid declarations before changing class settings. Give pipeline steps unique names with `as:`, pass a type to `success` and a Symbol to `error`, and specify one callback or block per declaration. Check for conflicting transaction adapters, incompatible async schedules and invalid query names, strategies or sort defaults. Rejected batches of sorts, prop overrides and schedules preserve the previous settings.

#### Operations, tools and guides

- `error!` used to choose the nearest error or guard message. It now prefers an explicit argument, then the declared error message, then the guard message, then the code. A failing guard still prefers its own message. Supply a message when overriding a guard if you want to keep the parent's text.
- `capture_outcome` now reports a raised `Dex::Error` as `:error`, including errors from nested `call!`, `rescue_from` and layers outside `:result`. Read `code`, `message` and `details` instead of matching `:failed` and inspecting the exception. A halt without a message uses `code.to_s`. Exceptions still propagate.
- An async run that ended with `error!` used to raise into the job backend, which retried it under its own policy. `DirectJob` and `TicketJob` now end the job without raising, and the ticket still records `"error"`. Raise an ordinary exception for failures that a retry can fix.
- `error!` and a `Dex::Error` escaping `perform` now check the same codes: `error` declarations, guards and `rescue_from` handlers. An escaping error from a nested `call!` or a `raise` used to become an `Err` even when its code wasn't declared; it now raises `ArgumentError` from `call` and `call!`. A class with only `rescue_from` declarations used to accept any `error!` code; it now accepts only its handlers' codes, as documented. Declare the codes you use, or rescue the error and call `error!` with a declared one.
- `async.call` now rejects values the worker can't rebuild unchanged. A bare `Array` of objects used to arrive as Hashes, and a `Hash` with Symbol keys, Symbols or dates arrived with Strings. A `DateTime` in a `Date` prop lost its time, a `_Ref` record without an ID arrived as `nil`, and a prop's coercion block ran a second time on the rebuilt value. Use typed props (`_Array(_Ref(Order))`, `Symbol`, `Date`) or JSON data with String keys, save records first and make coercion blocks idempotent. The `ArgumentError` names the prop and path.
- `Time` and `DateTime` props, event payloads and ticket results now serialize with nanoseconds instead of milliseconds, and `BigDecimal` keeps `Infinity` instead of becoming `nil`. Code that parses these strings itself sees more fractional digits.
- `retries wait:` on operations, event handlers and webhooks now rejects negative, infinite and NaN numbers. A `wait:` Proc that returns one raises `ArgumentError` when the retry is scheduled, and a ticket records `"failed"`.
- Replace the removed `Dex::Operation::Job` alias with `Dex::Operation::DirectJob`. Custom layers that used `ctx.ticketed?` can check `Dex.ticket_class` for ticket configuration.
- `Dex::Tool.from` previously rendered hidden items and rejected them only on execution. It now returns `nil` for hidden items. Build tools inside `Dex.with_actor` and call `compact` on lists with conditional visibility. `visible: true` is unchanged.
- `bin/rails dex:guides` now lists each bundled guide's path, line count and size. It no longer copies guides into your app or accepts `FORCE` and path overrides. Delete generated files starting with `<!-- dexkit v` and add the [guide list](https://dex.razorjack.net/tooling/llm-guides) to your root `AGENTS.md`, keeping the patterns you use.

### Added

[`Dex::Webhook`](https://dex.razorjack.net/webhook/) receives provider requests. Run `bin/rails generate dex:webhook stripe` to create the store, initializer, provider class, route and first verifier test.

- **Receiving requests.** Mount `StripeWebhook.endpoint` or call `receive` in a controller. The endpoint validates configuration at mount and follows Rails reloads. `receive` returns a frozen receipt, including on failure. `receive!` re-raises captured exceptions. Use `respond` for custom responses and `reply!` for inline handshakes.
- **Verification and routing.** Declare `source`, `verify`, parsing, routing and deduplication on the endpoint owner. `verify` must return `true` to proceed or `false` to reject (401). Other return values and verifier failures give 500. A malformed body gives 422 even when the verifier requests parsing. Use `verify false` to opt out. Verifiers can read the original bytes, headers, query, payload and external URL.
- **Handling deliveries.** Match events with `on` and extract typed fields with `prop ... at:`. Invalid required data gives 422 without exposing the value. Resolve provider IDs in operations, since webhook props reject `_Ref`. `discard!` and downstream authorization denials are terminal (200). `fail!` and `rescue_from` mark retryable failures (500 inline). An escaping `Dex::Error` or returned `Dex::Err` fails the delivery.
- **Duplicates and recovery.** Declare a delivery key with `dedup` or opt out with `dedup false`. Active Record and Mongoid stores use renewable leases and rotating tokens. Concurrent deliveries get 503 with `Retry-After`. A stale worker cannot overwrite another worker's result. Schedule `dex:webhooks:recover` for expired leases and due retries, and `dex:webhooks:prune` for retention.
- **Background jobs.** `mode :async` returns 202 only after storing the claim and snapshot together and confirming enqueue. Workers revalidate the payload against the current class, restore the trace and rebuild the default actor from `source`. Custom actors need `principal_loader`. Configure `queue` and `retries` per webhook.
- **Testing and inspection.** [Delivery helpers](https://dex.razorjack.net/webhook/testing) support raw fixtures, verification, receipt assertions and an in-memory store. [Export](https://dex.razorjack.net/webhook/contracts) concrete webhooks and payload paths with `dex:export SECTION=webhooks`. [Notifications](https://dex.razorjack.net/tooling/instrumentation) cover receipt, completion, failure, retries, lease takeovers, recovery and pruning.

- **Query variants and sort state.** `query.with(status: "active")` returns a copy with some props or the sort replaced, keeping the injected scope. `sort_name` and `sort_direction` split the current sort for table headers.
- **Async retries.** Declare `retries count, wait:` on an operation to re-enqueue failed async runs on the same queue. Each retried run emits `:operation_retrying`; a ticket returns to `"pending"` until the last attempt.
- **Recipes.** [Date ranges](https://dex.razorjack.net/query/recipes/date-ranges) filter timestamps by whole days, [composing queries](https://dex.razorjack.net/query/recipes/composing-queries#a-query-as-a-prop) nests one query in another, and [validation errors](https://dex.razorjack.net/operation/recipes/validation-errors) returns a model's errors to the form.

### Fixed

- **Async job class names.** `DirectJob` and `TicketJob` used to constantize `class_name` and instantiate whatever it named. They now run only `Dex::Operation` subclasses and raise `ArgumentError` for any other constant. A ticket records `"failed"`.
- **Mongoid scope injection.** `scope: Model.none` returned every record on Mongoid, because intersection read only the criteria's selector. It now returns no records, including through `with`.
- **Query conversion.** Both parsers now handle booleans, unions, constrained types and nullable array members consistently. `from_params` drops individual invalid elements. `from_serialized` identifies the failing index. Missing required external props raise `Dex::InvalidInput` with the path. Kiosks report missing projected inputs as `invalid_params` for operations and queries.
- **Inheritance.** Filters skip omitted props made optional by a subclass. Sort overrides preserve the direction of inherited defaults. The error catalog and kiosk `errors: :all` reflect guard and `rescue_from` overrides. An overridden guard may depend only on guards before its inherited position.
- **References and readers.** Func, Event and Query now resolve IDs inside all supported `_Ref` wrappers. Serialization, enqueue, preflight, locking and filtering honor private and overridden readers. Only `reader: false` reads the instance variable directly. Dex leaves caller-owned strings and arrays mutable when storing declarations, annotations, kiosk metadata and actor descriptors.
- **Authorization.** `authorized?`, `executable?` and `explain` reload scoped refs for the current principal, even for loaded records and open operations. Kiosk `explain` hides guards on denial and validates query input and scope without loading rows.
- **Kiosk scopes and visibility.** Invalid scope providers now yield `dispatch_failed` instead of exposing the base query. Return `Model.none` for no rows. Missing or incompatible bridges, exceptions and non-boolean visibility results hide the item. These configuration failures report `Dex::Authorize::EvaluationError` through `:kiosk_dispatch_failed`.
- **Async operations.** `.async.call` validates props and `meta` with `Dex::Wire::Strict` and names invalid paths in `ArgumentError`. If `perform_later` returns false, Dex removes the pending ticket, skips `:operation_enqueued` and raises `ActiveJob::EnqueueError`. Subscriber exceptions after enqueue preserve the ticket. Reusing an async proxy serializes current prop values.
- **Transactions.** An invalid nested `_Ref(lock: true)` with transactions disabled no longer clears the outer operation's `after_commit` callbacks.
- **Copied recipes.** Update both the schema and layer for [recording](https://dex.razorjack.net/operation/recipes/recording) and [idempotency](https://dex.razorjack.net/operation/recipes/idempotency). Recording covers guard failures, rollbacks and retries sharing an execution ID. Idempotency claims before guards, replays successes and business errors, raises `InProgress` for held keys, releases on exceptions and refreshes expired results.
- **Combined test helpers.** With `Dex::TestHelpers`, `testing Order::Place` was stored as the func subject, so `call_operation` raised "No operation class specified". `testing` now accepts an operation, func or webhook class and keeps one subject of each kind. It raises `ArgumentError` for any other value, including `nil`.
- **Recipe tests.** Add `line_item_sku` to the association filter and `tolerance: 300` to the Stripe verifier. CI runs published examples against PostgreSQL, MongoDB and synthetic deliveries. The default suite also tests recording and idempotency on SQLite.

## [0.14.0] - 2026-07-18

### Breaking

- **Identity.** Replace `Dex::Trace.start(actor: user)` with `Dex.with_actor(user)`. `Trace.start` accepts only `trace_id:`. `Dex.principal` returns the live object and `Dex.actor` its frozen descriptor with String values, or `nil` outside the block. Rename Operation props named `principal` or `actor` to avoid conflicts with the new readers.
- **Trace history.** Replace `Dex::Trace.actor` with `initiator` for the first actor or `current_actor` for the innermost. Events now persist the innermost actor. Restoring a trace does not set the current identity.
- **System actors.** `Dex.system("nightly")` changed from `{ type: :system, name: "nightly" }` to `{ type: "system", id: "nightly" }`. Read `:id` and supply a nonblank name.
- **Query scopes.** An injected predicate used to replace a conflicting base predicate. `scope:` now intersects them using a primary-key subquery on Active Record or `$and` on Mongoid. Review conflicting conditions. Composite primary keys are unsupported.
- **Tools.** Replace `Tool.all`, `Tool.from_namespace` and global explain with `Dex::Tool.for(kiosk)` and optional `explain true`. `Tool.from` requires the same visibility, inputs, serialization and error declarations as a kiosk item. Tool names now follow item names without the `dex_` prefix.

### Added

- **Authorization.** Declare record, class or block checks with `authorize`, or opt out with `authorize false`. Check `.authorization` for `:protected`, `:open` or `:undeclared`. Checks run before the pipeline. Both `call` and `call!` raise `Dex::NotAuthorized` on denial. `rescue_from` cannot convert it. Evaluation failures raise `Dex::Authorize::EvaluationError`. Guards still check business conditions. Move access decisions to `authorize`.
- **Policy adapters.** Set `authorize_with` globally or per hierarchy to use Pundit, Action Policy or a custom `allowed?(check)` implementation. `authorization_context` supplies a snapshot per evaluation. `_Ref(Model, scope: :authorized)` uses the current principal's scope on each call. Missing and unauthorized IDs look alike. `lock: true` repeats record checks under lock. Nullable and array references now resolve IDs.
- **Actors and jobs.** `Dex.with_actor` nests per fiber and records actor history in traces. Use a named object with an ID, a descriptor hash or `to_dex_actor`. Extra metadata cannot override type or ID. Protected jobs require `principal_loader`. Workers reload the principal by type and ID and recheck authorization. A missing or mismatched principal produces a terminal `denied` ticket. Loader exceptions remain retryable.
- **Preflight and contracts.** `authorized?` checks permission. `executable?` also requires passing guards. `explain` reports each check. Added authorization assertions, `Ticket#denied?`, `contract.authorization`, `contract.error_definitions` and inherited JSON-safe `annotate` metadata for policies and exports.
- **`Dex::Kiosk`.** Declare which operations and queries callers can see, what they can submit and what results and errors they receive. `manifest` lists visible items. `call` returns `Ok` or `Err`, reserving `unknown_item`, `invalid_params`, `not_authorized` and `dispatch_failed`. Intercept prepared inputs with `around_dispatch`, remove inherited items with `remove` and enable preflight with `explain true`.
- **Serialized data.** `Dex::Wire::Strict` rejects non-JSON values, collisions, cycles and excessive depth. `Dex::Input.prepare` and `Query.from_serialized` report invalid paths via `Dex::InvalidInput` without echoing values. `Query::Backend.intersect_scopes` combines restrictions.
- **Filtering and sorting.** `columns:` matches any listed column with a positive strategy. `then:` adds tiebreakers that reverse with the primary sort. Two-argument sort blocks receive `(scope, descending)`. One-argument blocks still reject `-`. `sort_param direction:` reads a separate direction parameter. A prop's `coerce:` hook can parse custom formats.

## [0.13.0] - 2026-07-17

### Breaking

#### Calling operations and functions

- **Check every call that ignores its result.** `call` used to raise on business errors. It now returns `Dex::Ok` or `Dex::Err` on classes and instances. Use `call!` for the raw value or a raised `Dex::Error`, especially in jobs and callbacks. Other exceptions still propagate. Queries and event publishing are unchanged.
- Replace `safe.call` with `call`. The `safe` method, `SafeProxy` and `SafeWrapper` are gone. `safe` is available as a prop name and `call!` is reserved. `call_operation` and `call_func` now return results. Their bang versions unwrap or raise.
- `async.call` still returns a ticket. Use `ticket.wait!` to unwrap the result or raise. `async.call!` raises `NoMethodError`.
- **Success types now check `nil`.** A method that returned `Ok(nil)` despite `success String` now raises `ArgumentError`. Declare `success _Nilable(String)` if `nil` is valid.
- **Around callbacks.** The outer callback's return value used to replace the normal result. Dex now uses `perform`'s result and ignores callback return values. An around callback that never yields skips `perform` and returns `nil`. Move transformations into `perform` or a layer.

#### Transactions and errors

- **Row locks.** `_Ref(lock: true)` used to lock during construction and skip supplied instances. Dex now calls `lock!` inside the transaction, reloading records in prop order before `perform`. Review code that relied on early locking or in-memory changes. Func, Event and Query reject locked refs at declaration. Operations with transactions disabled raise at call time.
- **Exception mapping.** `rescue_from` now converts matching exceptions from guards and lock acquisition as well as `perform`. Check the returned `Err` and `details[:original]` where you previously rescued the raw exception. The most specific exception class wins. Declaration order breaks ties only for the same class, with the last mapping winning.
- **Commit timing.** On Rails 7.2+ with Active Record, `after_commit` on a `transaction false` operation and enqueueing async event handlers now wait for the outermost commit. Previously both could run before commit. Rollback drops both. Move work outside the transaction if you need immediate enqueue. Without Active Record or on older Rails, handler enqueue remains immediate.
- **Advisory locking.** The default pipeline is now `trace > result > guard > transaction > rescue > callback`. Dex removed `Dex::Layer::Lock`, `advisory_lock`, `:lock_timeout` and the lock entries in `explain` and contract exports. Install the [advisory lock recipe](https://dex.razorjack.net/operation/recipes/advisory-lock) with `before: :transaction` to retain the DSL and timeout behavior.

#### Event handlers

- **Handlers now run inline by default.** Remove `sync:` from both forms of `publish`. To keep asynchronous dispatch, declare `mode :async` on each affected handler or set `config.event_handler_mode = :async`. Inline handlers share the publisher's transaction and propagate exceptions. `sync` is available as an event prop.
- Dex uses the handler's declared mode, then its inherited mode, then the global default. Dex schedules async handlers before running inline handlers. Selecting async mode without Active Job raises `LoadError` at declaration or configuration time.
- Remove `retries` from inline handlers. It now raises `ArgumentError`. Switching an inherited async handler to inline disables inherited retries. `Handler.to_h` reports `mode` and omits inactive retries.

### Added

- `Dex::Event.with_handler_mode(:inline)` or `:async` overrides all handler modes within a block. Overrides nest, restore on exceptions and respect suppression. Async requires Active Job.
- `call_serialized` and `call_serialized!` run operations and functions from String- or Symbol-keyed hashes. Only supplied values are coerced, preserving defaults and context. They follow `call` and `call!` respectively.
- `error :not_found, "No such order"` supplies a default message for one code. Subclasses can override it, explicit messages win and guards declare their own messages. `Dex::Ok#error` returns `nil`. Inside `perform`, `meta` returns live metadata. `meta(**values)` still merges and returns the instance.
- `sort default: "-created_at"` sets a query's default using an existing sort.
- `Dex::Instrumentation` adds `subscribe`, `subscribe_all`, `notify`, `interested?` and `clear!`. Notifications cover operation and handler execution, event publication and receipt. Outcomes carry `Ok`, `Err` or the exception. Operations skip building payloads without subscribers.
- `:operation_enqueued` reports the class, queue, schedule, ticket flag, execution ID when tracked and trace ID. `:handler_retrying` reports the handler, event, attempt, delay and exception. Each retry is a new job, so only the final failure reaches the queue backend. `Handler.to_h` exports numeric waits or `"custom"` and omits default backoff.
- `Dex::Event.reconstruct(class_or_name, payload, metadata)` rebuilds a serialized event. `dispatch_received(event, origin:)` respects suppression, skips persistence and `:event_published`, emits `:event_received` and dispatches a copy with `metadata.origin_service`. Local events default to `nil` and `as_json` omits this field.
- `Dex::Wire.execute` captures a result or exception for storage or transport. `encode` and `decode` convert results directly. `not_found(key:)` represents a missing route. Decode errors include `FailedOutcome`, `NotFound` and `MalformedResponse`. Optional `config.service_name` labels failures with a nonempty string.
- `Dex::Trace::Frame::External` records an external call's ID, kind, target and duration. `with_frame(trace_id:)` seeds a new trace only when none is active.

### Changed

- All `after_commit` callbacks now run even if one raises. Dex re-raises the first exception and logs the rest. Calling `error!` or `success!` there raises `ArgumentError` because the transaction has committed.
- Subclasses can replace inherited guards in place and override inherited filters, sorts and default sorts. Same-class duplicates still raise. Reopening a parent updates its existing query subclasses. Instance `meta` survives repeat calls.
- `prop` and `prop?` reject literal values and `nil` as types. `error!` requires a Symbol and names the operation for undeclared codes. `success!` rejects a positional value combined with keywords. `rescue_from` rejects exceptions outside `StandardError` and `Dex::Error` or its subclasses.
- Merged async schedules reject conflicting `in:` and `at:` options at declaration or override. Pass `nil` to clear a default. Anonymous operations, events and handlers fail before enqueue.
- Queries validate sorts at construction. `from_params` still falls back to the default. Custom filter blocks reject a strategy or `column:` in the same declaration.
- Events validate `caused_by:`, reconstructed props and required metadata (`id`, `timestamp`, `trace_id`). Handler `retries` rejects unknown options. Event suppression, mode overrides and test capture now use fiber-local storage. `:event_received` includes `trace_id:`.
- Rename props that conflict with newly reserved names. Operations reserve `after_commit` and events reserve `as_json`. Operations, events and functions also reserve `props_to_h`. Queries reserve `to_model`, `to_key`, `to_param` and `to_partial_path`.
- `Dex.warn` falls back to `Kernel.warn` outside Rails. `callable` results show the source class and declared codes.

### Fixed

- A nested operation now rolls back its own writes on `error!` using a savepoint, even if the outer caller handles the error and commits. Repeat calls get distinct execution IDs. `prop?` preserves its new `desc:` on override. `Ticket#to_param` raises `ArgumentError` without a record.
- `callable?(:guard)` returns false for a skipped guard. `refute_callable` checks every supplied code.
- Spies and `TestLog` include stubbed calls. Nested stubs restore the outer stub. `stub_operation` rejects simultaneous `returns:` and `error:`. `assert_enqueues_operation` checks the specified class.
- Both forms of `publish` return the event. `dispatch_received` returns the dispatched copy or `nil` when suppressed. Repeated `on` entries no longer duplicate `handled_events`. Empty `on` and prop filters without an event class in `refute_event_published` raise `ArgumentError`.
- `Query.from_params` accepts Rails index-keyed arrays and preserves defaults for absent params. Blank strings still clear optional values. `to_params` omits references and subclasses inherit `param_key`. Every `resolve` validates the base scope and converts model classes to `Model.all`.

## [0.12.0] - 2026-04-16

### Breaking

- Replace `Dex::Operation::Ok` and `Dex::Operation::Err` with `Dex::Ok` and `Dex::Err`. `Ok` no longer forwards method calls to its value. Use `value`, `value!` or pattern matching. Result inspection now includes the source and declared codes, so an unmatched `case/in` reports them in `NoMatchingPatternError`.
- Replace middleware modules and `_name_wrap` with `Dex::Layer` subclasses defining `call(ctx, &next_step)`. Rename `ClassMethods` to `DSL` and use `ctx.operation` for the operation instance. Inspect `pipeline.layers` and each entry's `layer` in place of `steps` and `method`. The order is `trace > result > guard > lock > transaction > rescue > callback`.
- Internal DSL readers moved to the layer classes. Use `Layer::Guard.definitions`, `Layer::Callback.list`, `Layer::Callback.any?`, `Layer::Rescue.handlers`, `Layer::Result.declared_errors` and `Layer::Result.success_type` with the owner class. Private explain helpers moved to `Explain`. Public DSL methods and `Operation.explain` are unchanged.
- `Dex::Trace.current` now returns frozen actor, operation and handler frames. Replace `frame[:class]` and `frame[:type]` with `frame.class_name` and `frame.type`. `push` still accepts hashes and `dump` still returns them.
- `assert_enqueues_operation` used to call the operation. Supply the enqueueing code in a block, as in `assert_enqueues_operation(MyOp) { MyOp.new(name: "Alice").async.call }`.
- Use Minitest assertions and `contract` readers in place of the removed helpers `assert_params`, `assert_accepts_param`, `assert_success_type`, `assert_error_codes`, `assert_contract`, `assert_invalid_params`, `assert_valid_params`, `refute_ok`, `refute_err`, `assert_rolls_back`, `assert_commits`, `assert_event_trace` and `assert_same_trace`.

### Added

- `Dex::Func` supports typed computations with Operation's props, errors, context, calls, contracts, registry and export. Its pipeline contains only the result layer. `use` raises `NoMethodError`. `Dex::Func::TestHelpers` adds `testing`, `call_func` and `call_func!`, also available via `Dex::TestHelpers`.
- Operations and functions share `Dex::Halt` and `Dex::HaltInterceptor`. Layers can observe and propagate outcomes with `capture_outcome` or replay stored results and errors with `replay_outcome`.
- Pass call metadata with `op.meta(**values)`. Layers read `ctx.meta`, including in async jobs. `props_to_h` serializes props, `Dex::Operation::ResultCoder` encodes and decodes typed results, and `Dex::Id.scope_key` builds namespaced keys with URL-escaped components.
- `assert_publishes` checks events captured within a block.

### Removed

- Dropped the unused `zeitwerk` runtime dependency.

## [0.11.0] - 2026-03-14

### Breaking

- Replace `Dex::Event::Trace` with `Dex::Trace`. Replace `event_context`, `restore_event_context`, `Metadata.context` and `event.context` with typed event props mapped through `context`. Set values with `Dex.with_context` and read the captured props from the event in handlers.
- `async.call` now returns a `Dex::Operation::Ticket`. Access the Active Job instance through `ticket.job`. Combining `safe` with `async` in either order raises `NoMethodError` with guidance on waiting for the result.
- Replace both forms of `assert!` with `error!(:code) unless value`. Require `dex/event/test_helpers` in place of `dex/event_test_helpers`.
- Replace `assert_operation` and `assert_operation_error` with `call_operation` plus `assert_ok` or `assert_err`. Loop over results instead of using `assert_all_succeed` or `assert_all_fail`. Replace `assert_trace_includes`, `assert_trace_actor` and `assert_trace_depth` with assertions on `Dex::Trace.current` and `Dex::Trace.actor`.

### Added

- Set `ticket_class` to persist execution ID, operation name, status, params, result and error fields. Tickets expose status predicates, `reload`, `to_param`, `as_json` and `Ticket.from_record`. `outcome` reconstructs `Ok` or `Err` with symbolized keys for completed or business-error records. It returns `nil` for failed or unfinished jobs.
- `ticket.wait(timeout, interval:)` polls for a result and returns `nil` on timeout. `wait!` unwraps or raises and times out with `Dex::Timeout`. Both raise `Dex::OperationFailed` for crashed jobs. These exceptions inherit from `StandardError` and carry operation and timeout or exception details. Poll at fixed or callable intervals. Timeouts above ten seconds trigger a warning.
- `Dex::Tool.from` accepts queries with required scope and serialization, bounded pagination, `only_filters:`, `except_filters:` and `only_sorts:`. Context and reference props are excluded. Results contain `records`, `total`, `limit` and `offset`.
- `Dex::Id.parse` returns the prefix, timestamp and random suffix. `generate` validates prefixes against `/\A[a-z][a-z0-9_]*_\z/` and accepts `random:` (default 12, minimum 8).
- `Dex.actor` reads the trace actor. `Dex.system` builds a system actor with an optional name. Array patterns `Ok[value]` and `Err[error]` bind the wrapped objects.

## [0.10.0] - 2026-03-09

### Added

- Forms support required `field` and optional `field?` with `desc:` and `default:`. Required fields check presence without duplicating unconditional validators. Conditional validators still apply. Raw `attribute` remains available.
- Forms and queries now support `description`, `registry`, `deregister`, `context`, `to_h`, `to_json_schema` and bulk `export`. Nested forms appear inside their parent schema. Sharing `Dex::ContextDSL` leaves Operation and Event behavior unchanged.

## [0.9.0] - 2026-03-09

### Breaking

- `Dex::Trace` now spans operations (`op_`), events (`ev_`, formerly UUIDs) and handlers (`hd_`) under a shared `tr_` ID. Replace `event.trace` with `caused_by:` and start request or job traces with `Dex::Trace.start(actor:)`.
- Migrate operation records from integer primary keys to string execution IDs. Add `trace_id`, `actor_type`, `actor_id` and `trace`. A recording model missing attributes needed for recording, async jobs or `once` now raises `ArgumentError` instead of losing data. Add the required `params`, `result`, `status` or `once` fields or disable the affected feature.
- `transaction :mongoid` and `config.transaction_adapter = :mongoid` now raise `ArgumentError`. In Mongoid-only apps, use `Mongoid.transaction` inside `perform`. Dex runs `after_commit` after the operation succeeds.

### Added

- Fiber-local traces start automatically, cross async jobs and support inspection, formatting, `dump` and `restore`. Event stores and operation records persist available trace and actor fields. Event metadata includes `event_ancestry`.
- `Dex::Id` generates prefixed IDs with embedded timestamps.

### Fixed

- Mongoid-only Rails apps boot without Active Record. Unsupported features such as advisory locks and async event dispatch without Active Job raise `LoadError`. Automatic Active Record transactions now require a configured connection pool.
- BSON IDs round-trip through references, async jobs, events and recording. Recording and `once` normalize untyped document results for JSON.
- Queries normalize Mongoid association scopes. Uniqueness checks exclude the edited document and handle case-insensitive matches. Locked references reject models without `.lock`.

## [0.8.0] - 2026-03-09

### Breaking

- `contract.to_h` now exports readable type strings and metadata, omitting empty fields. For raw types use `contract.params`, `success`, `errors` and `guards`. For example, compare `contract.success` with `String` or the exported value with `"String"`.
- JSON Schema now describes `_Ref` IDs as strings to support UUIDs and BSON IDs. Update consumers expecting integers.

### Added

- Operations, events and handlers track loaded named subclasses in frozen registry sets. Use `deregister` or `clear!` to remove entries. Eager-load before enumerating all classes. Handlers expose `handled_events`.
- `description` and prop `desc:` appear in operation and event exports. `Dex::TypeSerializer` converts Ruby and Literal types to strings and JSON Schema. Operation contracts support Draft 2020-12 schemas for `:params`, `:success`, `:errors` or `:full`. Events export hashes and schemas. Handlers export hashes.
- Bulk `export` sorts by class name. `rake dex:export` accepts `SECTION`, `FORMAT` and `FILE`. `rake dex:guides` writes versioned instructions to existing pattern directories, skips handwritten files unless `FORCE=1` and supports path overrides.
- `explain` returns a frozen report covering props, context sources, description, guards, idempotency, locks, settings, pipeline and callability without running `perform`. Invalid props give partial results. Custom middleware can contribute through `_name_explain`.
- `Dex::Tool` creates RubyLLM tools with `from`, `all`, `from_namespace` and `explain_tool`. RubyLLM loads on demand.

### Fixed

- Registries prune stale classes after reload. Deregistering a handler also unsubscribes it.
- `description` and `desc:` reject `false`. Redeclared props no longer inherit stale descriptions. The export task rejects JSON Schema for handlers.

## [0.7.0] - 2026-03-08

### Breaking

- Rename `response` to `result` in the recording table and DSL. Split `error` into `error_code`, `error_message` and `error_details`. Remove the empty-hash default from `params`, make `status` non-null and rename `done` to `completed`.
- Synchronous recording previously kept only successes. Recording now wraps the transaction so business errors (`error`) and exceptions (`failed`) survive rollback. The order is `result > once > lock > record > transaction > rescue > guard > callback`.
- Add a fourth field, `guards`, to positional matches on `Operation.contract`. Keyword access is unchanged.

### Added

- `Dex.with_context` supplies fiber-local defaults to operations, guards, nested calls and events via `context`. Explicit arguments win. Inspect mappings with `context_mappings`.
- Named guards declare error codes, collect independent failures and skip failed dependencies with `requires:`. Check them with `callable?`, `callable`, `assert_callable` or `refute_callable`.
- `once` supports prop, composite, block and caller-supplied keys, `expires_in:` and `clear_once!`. It replays successes and business errors and releases keys on exceptions, including with `safe.call` and `async.call`. Recommended indexes cover name, status, both together and a unique partial index on `once_key`.

## [0.6.0] - 2026-03-07

### Breaking

- `transaction false` now runs `after_commit` after the pipeline succeeds even inside an open database transaction. To keep waiting for the outer commit, remove `transaction false` or enable transactions explicitly.

### Added

- Event handlers share `Dex::Executable` with operations. Handlers support `before`, `after`, `around`, `after_commit`, custom middleware via `use` and opt-in transactions.

## 0.5.0 - 2026-03-05

### Breaking

- Outside a transaction, `after_commit` previously ran immediately. It now waits for the outermost successful operation and discards callbacks on errors or exceptions. Move any code that depends on a callback's effects out of `perform`. Open database transactions still defer callbacks until commit.

### Fixed

- Mongoid async recording stringifies `record_id` for Active Job. The outermost Mongoid transaction now controls callback execution on nested rollbacks.
- CI tests Mongoid transactions, recording, async execution and queries against a replica set.

## [0.4.1] - 2026-03-04

### Added

- `after_commit` runs after the outermost Active Record (Rails 7.2+) or Mongoid transaction commits. Outside a transaction it runs immediately.

## [0.4.0] - 2026-03-04

### Added

- `Dex::Query` supports typed props, inherited scopes, filters and sorts on Active Record and Mongoid. Built-in filters cover equality, comparisons, string matching and membership. Optional filters skip `nil`. Use blocks for custom filters and ordering, `-` for descending order and `default:` for the initial sort.
- Inject a scope with `scope:`. Use `from_params`, `to_params` and `param_key` for Rails forms and URLs. Class methods include `call`, `count`, `exists?` and `any?`.
- Forms include `Dex::Match` for unqualified `Ok` and `Err`.

## [0.3.0] - 2026-03-03

### Added

- `Dex::Form` supports Active Model attributes, normalization, validation, `ValidationError`, controller params, `form_with` and `fields_for`. Declared attributes restrict input. Use `model` for routing and `with_record` for edits.
- `nested_one` and `nested_many` generate classes, builders and attribute writers. They handle hashes, numbered collections and `_destroy`, prefix nested validation errors and serialize recursively with `to_h` or `to_hash`.
- The uniqueness validator accepts `model:`, `attribute:`, `scope:`, `case_sensitive:`, `conditions:` and `message:`. It checks the explicit model, declared model or inferred class and excludes the edited record by primary key.
- Added `activemodel >= 6.1` at runtime and `actionpack` for development.

### Changed

- Operations include `Dex::Match` for unqualified `Ok` and `Err`.

## [0.2.0] - 2026-03-02

### Added

- `Dex::Event` adds typed immutable events, synchronous and Active Job publishing, `on` subscriptions, retries with configurable backoff, `trace` and `caused_by:`, scoped suppression, optional persistence and context capture.
- `Dex::Event::TestHelpers` captures events without dispatch and adds publication, count and trace assertions.

### Changed

- Operations and events share `Dex::TypeCoercion`, `Dex::PropsSetup` and option validation. Added `Dex.warn` and `Dex::Concern` and simplified internal method names.

### Fixed

- `_Array(_Ref(...))` now serializes and reconstructs each reference in operations and events.

## [0.1.0] - 2026-03-01

The first release introduced `Dex::Operation` with typed Literal props, `Dex::RefType` lookups, runtime `success` and `error` checks, `safe.call` results and `rescue_from`. Operations support callbacks, Active Job, Active Record and Mongoid transactions, advisory locks and database recording.

Test support includes `call_operation`, `call_operation!`, result, contract, input, async, transaction and batch assertions, `stub_operation`, `spy_on_operation` and `TestLog`.
