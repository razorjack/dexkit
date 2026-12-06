dexkit. Module name: `Dex`

Ruby library providing base classes for service/operation, event, and form object patterns in Rails apps.

## Pre-1.0 Policy

dexkit is pre-1.0. Backwards compatibility is not a concern. There is no migration path obligation between versions. Redundant features, mediocre APIs, and even good features should be removed without hesitation if replaced by a great feature that does the same thing better. Be bold in design decisions — backwards compatibility considerations must not slow down development while we're pre-1.0.

## Design Philosophy

The public API is the product. The internals are the engineering. Never sacrifice DX for implementation convenience — but never sacrifice correctness for a prettier surface. When these forces conflict, find a design that satisfies both. If forced to choose: correctness wins, then find a way to make the correct thing beautiful.

## Core Values

### API — what users see

1. **Beautiful Ruby API** — must read and feel good. The DSL is the first thing users encounter and the reason they stay.
2. **Short over verbose, but unambiguous** — naming should be compact yet clear. `Dex::Tool` not `Dex::OperationToRubyLLMMapper`. `error!` not `raise_business_error!`.
3. **Batteries included, opt-out possible** — sensible defaults that work without configuration. Every default is overridable.
4. **Consistency across primitives** — Operation, Func, Event, Form, Query should feel like one library. Same concept, same word, same behavior. If Operation has `prop`, Event has `prop`.
5. **Progressive disclosure** — the 80% use case requires zero configuration. Complex cases are possible without contortion.

### Engineering — what we build

6. **Fail fast, fail loud** — invalid inputs, undeclared codes, type mismatches raise immediately. No silent failures.
7. **Prescriptive error messages** — every error tells the user what they did, why it's wrong, and what to do instead. Include the class name, the invalid value, and the valid options. `"Orders::Place declares unknown error code :not_found. Declared codes: [:out_of_stock, :payment_failed]"` — not just `"unknown error code"`.
8. **Declare intent, enforce mechanically** — contracts are declared at the class level and enforced at runtime. Rules live in code, not in documentation.
9. **Own the mechanics, not the domain** — Dex decides pipeline order, when callbacks fire, how transactions wrap. It never decides what a valid order is or how to charge a payment. `perform` is the user's territory.
10. **Defend boundaries, trust internals** — validate at every public entry point (DSL methods, `new`, `call`). Inside the implementation, trust that validated data is correct. Deep-copy mutable state when exposing it through public readers.
11. **Isolate state** — fiber-local storage, no global mutation, `ensure` blocks for cleanup. Every `push` has a `pop`. Every state change is reversible on error.
12. **No thin wrappers** — don't ship a helper that replaces one line of normal Ruby with one line of Dex-flavored Ruby. A helper earns its place by providing meaningfully better error messages, encapsulating non-trivial setup/teardown, or composing multiple steps. If the vanilla Ruby version is equally readable, the wrapper is dead weight.

### Scope – what we ship (and what we don't)

dexkit is not a feature junk drawer. A capability that looks useful isn't automatically worth shipping as a feature. Two design tools keep core lean while still serving advanced users:

13. **Ship primitives, not features for the 5%** – when a proposed capability serves only a narrow audience, identify and expose the primitive that lets that audience roll their own. `capture_outcome` / `replay_outcome` exist instead of a `record_all_calls true` DSL. `Dex::Id.scope_key` exists instead of `idempotent true`. `Dex::Wire`, `Dex::Instrumentation`, `Frame::External`, `.call_serialized` – `docs/tooling/integration.md` is the hub. Primitives are tested to the same bar as features; every primitive gets a dedicated doc page. The library owns the genuinely hard parts (cross-backend dispatch, fiber-local state, canonical serialization), and the user owns the composition.
14. **Recipes, not features, for ~30-line patterns** – when an implementation is small enough to paste into the user's codebase, ship a recipe instead of a feature. Advisory locking, idempotency, outcome recording – all live under `docs/<section>/recipes/` as copy-ready code with narrative, built on the public primitives. See `docs/operation/recipes/` for the template. Copy-in beats depend-on when the audience is narrow: users fork and modify the recipe to fit their app, and we don't commit to API stability for code we never shipped as a feature.
15. **Every feature in core earns its place** – broad applicability AND ownership of mechanics that can't honestly compress into a recipe. If the proposed feature is mostly "convenience wrapper around primitives X and Y", it's probably a recipe. If fewer than ~20% of users would reach for it, it's probably a recipe. Speculative features – "we might want this later" – get removed. When in doubt: ship the primitive, write the recipe, let real usage prove whether the pattern deserves promotion to core.

## API Design

**DSL methods are declarations, not commands.** `error :not_found` declares an error code. `transaction true` declares transactional behavior. They read as "this operation *is*" not "do this."

**Kwargs over positional for 2+ arguments.** Single boolean/symbol arguments are fine positional: `transaction false`, `async :sidekiq`.

**Blocks for behavior, values for configuration.** `guard :insufficient_funds, "message" do ... end` (behavior) vs `transaction true` (configuration).

**One mechanism per concern.** If there are two ways to set a value (explicit kwarg + implicit context), that's acceptable — two clear mechanisms with distinct roles. Three overlapping ways is one too many. Remove the weakest.

## Implementation Standards

- **Validate at entry, not deep inside.** DSL methods validate arguments at declaration time. Public methods validate at the top. Internal methods trust their callers.
- **Deep-copy mutable state on public readers.** Methods that return internal state (context hashes) return copies. Trace frames are typed frozen Data classes (`Dex::Trace::Frame::Actor`, `Operation`, `Handler`) — no deep-copy needed. Internal methods can read `_state` directly.
- **`ensure` for cleanup.** Every `push` must have a `pop` in `ensure`. Every fiber-local write must have a restore path. No relying on happy-path cleanup.
- **Graceful degradation for optional infrastructure.** The `safe_attributes` pattern: if a DB column or optional feature isn't available, silently omit it. Core functionality works without optional dependencies.
- **No ambient coupling.** Don't read from fiber keys you didn't define. If module A needs data from module B, pass it explicitly or go through a shared module (like `Dex::Trace`).

## Testing

**Tests read like examples** — succinct, no bloat. A new user should be able to understand a feature by reading its test file.

**Every DSL method gets a positive and negative test.** `error :foo` works; `error 123` raises `ArgumentError` with the expected message.

**Test the error messages.** `assert_match /declared codes/, error.message` — the message *is* the DX when something breaks.

**Integration over isolation for layers.** A layer is meaningless in isolation. Test it through `Operation#call`.

**Edge cases are first-class.** Nil inputs, empty collections, missing columns, concurrent access patterns. Not afterthoughts.

Tests are scoped per-area, each area in a separate file. Example: `test/operation/test_params.rb` for testing params.

## File Structure

```
lib/
  dexkit.rb              # Entry point, configuration, require_relative loader
  dex/
    # === Feature Areas ===
    layer.rb             # Dex::Layer base class
    execution.rb         # Dex::Execution (per-execution context for layers)
    layer/
      trace.rb           # Dex::Layer::Trace
      result.rb          # Dex::Layer::Result (error!/success! DSL + halt interception)
      guard.rb           # Dex::Layer::Guard (inline preconditions)
      transaction.rb     # Dex::Layer::Transaction (DB transactions + after_commit)
      rescue.rb          # Dex::Layer::Rescue (exception → Dex::Error conversion)
      callback.rb        # Dex::Layer::Callback (before/after/around)
      webhook_disposition.rb # Dex::Layer::WebhookDisposition (webhook discard!/fail!/reply! channel)
      webhook_rescue.rb  # Dex::Layer::WebhookRescue (rescue_from → fail! dispositions)
    halt.rb              # Dex::Halt (flow-control throw primitive)
    halt_interceptor.rb  # Dex::HaltInterceptor (catch wrapper for halt flow-control)
    operation.rb         # Operation class orchestrator (requires all parts)
    operation/
      contract.rb        # Dex::Operation::Contract (introspection Data class)
      async_wrapper.rb   # Dex::Operation::AsyncWrapper (async DSL + proxy factory, not a pipeline layer)
      explain.rb         # Dex::Operation::Explain (preflight introspection)
      export.rb          # Dex::Operation::Export (contract.to_h, to_json_schema)
      async_proxy.rb     # Operation::AsyncProxy
      result_coder.rb    # Dex::Operation::ResultCoder (encode/decode results for storage)
      transaction_adapter.rb # Operation::TransactionAdapter (ActiveRecord adapter)
      jobs.rb            # const_missing + lazy DirectJob/TicketJob
      ticket.rb          # Dex::Operation::Ticket (async handle, outcome reconstruction, wait/wait!)
      test_helpers.rb    # Dex::Operation::TestHelpers + Dex::Operation::TestWrapper
      test_helpers/
        execution.rb     # call_operation, call_operation!
        assertions.rb    # All assertion methods
        stubbing.rb      # stub_operation, spy_on_operation, Spy class
    func.rb              # Func class orchestrator (computations without mutation machinery)
    func/
      export.rb          # Dex::Func::Export (to_h, to_json_schema)
      contract.rb        # Dex::Func::Contract (introspection Data class)
      test_helpers.rb    # Dex::Func::TestHelpers (call_func, call_func!)
    event.rb             # Event class orchestrator (requires all parts)
    event/
      metadata.rb        # Dex::Event::Metadata (id, timestamp, trace_id, caused_by_id, context)
      reconstruct.rb     # Dex::Event::Reconstruct (Event.reconstruct + frozen-event allocation helpers)
      suppression.rb     # Dex::Event::Suppression (block-scoped suppression)
      bus.rb             # Dex::Event::Bus (global pub/sub, sync/async dispatch, persistence)
      handler.rb         # Dex::Event::Handler (on, retries, callbacks, transaction, pipeline)
      processor.rb       # Dex::Event::Processor (ActiveJob, lazy-loaded via const_missing)
      mode_override.rb   # Dex::Event::ModeOverride (with_handler_mode block override)
      export.rb          # Dex::Event::Export (to_h, to_json_schema)
      test_helpers.rb    # Dex::Event::TestHelpers + EventTestWrapper
      test_helpers/
        assertions.rb    # assert_event_published, refute_event_published, etc.
    form.rb              # Form class orchestrator (requires all parts)
    form/
      field_def.rb       # Dex::Form::FieldDef, FIELD_DEFAULT_UNSET
      validation_error.rb # Dex::Form::ValidationError
      context.rb         # Dex::Form::Context (context DSL + ActiveModel attribute check)
      export.rb          # Dex::Form::Export (to_h, to_json_schema)
      nesting.rb         # Dex::Form::Nesting (nested_one, nested_many DSL)
      uniqueness_validator.rb # Dex::Form::UniquenessValidator (validates :x, uniqueness: true)
    webhook.rb           # Webhook class orchestrator (requires all parts, extends DSL + Roles)
    webhook/
      dsl.rb             # Dex::Webhook::DSL (class-level declaration DSL + validation)
      roles.rb           # Dex::Webhook::Roles (role resolution, ancestry readers, receive/endpoint/recover/prune)
      halt.rb            # Dex::Webhook::Halt (tagged disposition halt: discard/fail/reply)
      request.rb         # Dex::Webhook::Request (request contract: body/headers/url/query/payload)
      extraction.rb      # Dex::Webhook::Extraction (prop at:/coerce: extraction)
      routing.rb         # Dex::Webhook::Routing (dispatcher tables + validation)
      receipt.rb         # Dex::Webhook::Receipt (frozen outcome value object, predicate per status)
      response.rb        # Dex::Webhook::Response (constrained respond surface)
      snapshot.rb        # Dex::Webhook::Snapshot (immutable delivery snapshot codec, payload-only)
      store.rb           # Dex::Webhook::Store (AR + Mongoid delivery store adapters)
      store/
        memory.rb        # Dex::Webhook::Store::Memory (in-memory test store, its own adapter)
      delivery.rb        # Dex::Webhook::Delivery (leased/fenced claims, singleton Heartbeat, recover, prune)
      receiver.rb        # Dex::Webhook::Receiver (fixed receive phases + finalization)
      endpoint.rb        # Dex::Webhook::Endpoint (Rack callable for routes)
      contract.rb        # Dex::Webhook::Contract (to_h + normalized-props JSON Schema)
      job.rb             # const_missing + lazy Dex::Webhook::Job (async worker)
      test_helpers.rb    # Dex::Webhook::TestHelpers (deliver_webhook, deliver_verified)
      test_helpers/
        assertions.rb    # assert_handled, assert_discarded, assert_rejected, etc.
    query.rb             # Query class orchestrator (requires all parts)
    query/
      backend.rb         # Dex::Query::Backend (AR + Mongoid adapters, strategy implementations)
      export.rb          # Dex::Query::Export (to_h, to_json_schema)
      filtering.rb       # Dex::Query::Filtering (filter DSL, registry, _apply_filters)
      sorting.rb         # Dex::Query::Sorting (sort DSL, registry, _apply_sort)
      param_coercion.rb  # Dex::Query::ParamCoercion (type coercion for from_params)
    tool.rb              # Dex::Tool (ruby-llm integration, lazy-loaded)
    kiosk.rb             # Dex::Kiosk orchestrator (declared, actor-aware exposure of operations/queries)
    kiosk/
      dispatch.rb        # Dex::Kiosk::Dispatch (call resolution + interceptors)
      item.rb            # Dex::Kiosk::Item (exposed operation/query entry)
      manifest.rb        # Dex::Kiosk::Manifest (export of the exposed set)
    authorize.rb         # Dex::Authorize (authorization contract + Check)
    authorize/
      evaluator.rb       # Dex::Authorize::Evaluator (runs the configured bridge)
      ref_resolver.rb    # Dex::Authorize::RefResolver (scoped _Ref resolution)
      pundit.rb          # Dex::Authorize::Pundit bridge
      action_policy.rb   # Dex::Authorize::ActionPolicy bridge

    # === Standalone Features ===
    id.rb                # Dex::Id (Stripe-style prefixed ID generator)
    identity.rb          # Dex::Identity (fiber-local trusted identity stack, with_actor)
    input.rb             # Dex::Input (strict input preparation, separate from execution)
    annotate.rb          # Dex::Annotate (class-level JSON-safe frozen metadata)
    instrumentation.rb   # Dex::Instrumentation (lifecycle notification bus, subscribe/notify)
    trace.rb             # Dex::Trace orchestrator (unified fiber-local trace stack)
    trace/
      frame.rb           # Dex::Trace::Frame (typed Data classes: Actor, Operation, Handler, External)
      event_context.rb   # Dex::Trace::EventContext (active event context Data class)
    wire.rb              # Dex::Wire (wire-format codec for Ok/Err/failed outcomes)
    wire/
      sanitizer.rb       # Dex::Wire::Sanitizer (recursive JSON-safe normalizer)
      failed_outcome.rb  # Dex::Wire::FailedOutcome, NotFound, MalformedResponse exceptions
      strict.rb          # Dex::Wire::Strict (JSON-primitive-only projection check)
    ok.rb                # Dex::Ok (standalone result class)
    err.rb               # Dex::Err (standalone result class)
    match.rb             # Dex::Match (pattern matching module, references Dex::Ok and Dex::Err)

    # === Exceptions ===
    error.rb             # Dex::Error
    invalid_input.rb     # Dex::InvalidInput (strict input failure)
    not_authorized.rb    # Dex::NotAuthorized (authorization denial)
    operation_failed.rb  # Dex::OperationFailed (async infrastructure crash exception)
    timeout.rb           # Dex::Timeout (wait! deadline exceeded exception)

    # === Testing ===
    test_helpers.rb      # Dex::TestHelpers (convenience, includes Operation + Event helpers)
    test_log.rb          # Dex::TestLog (global activity log for tests)

    # === System ===
    railtie.rb           # Dex::Railtie (rake tasks, auto-loaded in Rails)
    version.rb           # Version constant

    # === Internal Infrastructure (support/) ===
    support/
      concern.rb           # Dex::Concern (module inclusion helper)
      hash_access.rb       # Dex::HashAccess (symbol-or-string key hash lookup)
      deep.rb              # Dex::Deep (freeze!, frozen_copy, symbolize_keys for Hash/Array data)
      ref_type.rb          # Dex::RefType (Literal::Type for model references)
      type_coercion.rb     # Dex::TypeCoercion (shared serialization/coercion for Operation + Event)
      props_setup.rb       # Dex::PropsSetup (shared prop/prop?/_Ref DSL for Operation + Event)
      context_dsl.rb       # Dex::ContextDSL (shared context DSL base module)
      context_setup.rb     # Dex::ContextSetup (context DSL + injection for Operation + Event)
      settings.rb          # Dex::Settings (set, settings_for, validate_options!)
      retry_policy.rb      # Dex::RetryPolicy (retries validation + retry delay for Handler and Webhook)
      pipeline.rb          # Dex::Pipeline (shared execution pipeline)
      executable.rb        # Dex::Executable (shared skeleton: Settings, Pipeline, use DSL; Callable + Dispatched variants)
      registry.rb          # Dex::Registry (shared subclass registry) + Registry::Export (registry-wide export)
      description.rb       # Dex::Description (inherited class description DSL)
      type_serializer.rb   # Dex::TypeSerializer (type → string and type → JSON Schema)
      props_export.rb      # Dex::PropsExport (shared props → hash and JSON Schema for Event + Query exports)
      contract_export.rb   # Dex::ContractExport (shared contract → hash and JSON Schema for Operation + Func exports)
  generators/
    dex/webhook/webhook_generator.rb  # rails g dex:webhook

test/
  test_helper.rb         # Minitest setup
  test_*.rb              # Top-level tests (Id, Wire, Instrumentation, Layer, actor, configuration)
  support/
    operation_helpers.rb # define_operation(), with_ticket_class()
    database_helpers.rb  # setup_test_database()
    event_helpers.rb     # define_event(), build_event(), define_handler(), build_handler()
    form_helpers.rb      # define_form(), build_form()
    query_helpers.rb     # define_query(), build_query(), setup_query_database()
    func_helpers.rb      # define_func(), build_func()
    kiosk_helpers.rb     # define_kiosk(), build_kiosk()
    webhook_helpers.rb   # define_webhook(), webhook_env(), setup_webhook_database()
    webhook_store_conformance.rb # shared WebhookDelivery store conformance suite
    mongoid_helpers.rb   # setup_mongoid_*_database() (gated by DEX_MONGOID_TESTS)
    mongoid_warnings.rb  # loads Mongoid with its harmless warnings filtered
    temporary_constants.rb # tracked Object constants with automatic cleanup
  fixtures/
    webhooks/            # raw-byte webhook delivery fixtures (*.raw)
  operation/
    test_*.rb            # Per-feature test files
  event/
    test_*.rb            # Per-feature event test files
  form/
    test_*.rb            # Per-feature form test files
  query/
    test_*.rb            # Per-feature query test files
  webhook/
    test_*.rb            # Per-feature webhook test files (incl. store conformance hosts)
  func/
    test_*.rb            # Per-feature func test files
  tool/
    test_*.rb            # Per-feature tool test files
  kiosk/
    test_*.rb            # Per-feature kiosk test files
  authorize/
    test_*.rb            # Pundit and ActionPolicy bridge tests
  trace/
    test_*.rb            # Trace frame tests
  mongoid_only/
    support/probe_helper.rb # Minitest setup without ActiveRecord
    test_*.rb            # Probe tests without ActiveRecord (gated by DEX_PROBE_TESTS)
  test_helpers/
    test_*.rb            # Per-feature operation test helper tests
  event_test_helpers/
    test_*.rb            # Per-feature event test helper tests
  func_test_helpers/
    test_*.rb            # Per-feature func test helper tests
  types/
    test_*.rb            # Per-type test files
```

## Ruby Version

**Minimum: Ruby 3.2.** No support for 3.1 or earlier. This lets us use `Fiber.[]` storage and other 3.2+ features without fallbacks.

## Core Dependencies

**Runtime:** `activemodel`, `literal`

**Development:** `activejob`, `activerecord`, `mongoid` (for testing Rails/Mongoid integration)

## Development Conventions

`Dex::Executable` (`lib/dex/support/executable.rb`) is the shared execution skeleton providing Settings, Pipeline, `use` DSL, `inherited` hook, and `call`. `Dex::Operation`, `Dex::Func`, `Dex::Event::Handler`, and `Dex::Webhook` include it, plus one of two variants: `Executable::Callable` (Operation, Func: public `Klass.call` and `Klass.call_serialized`, private no-op `perform`) or `Executable::Dispatched` (Handler, Webhook: private `call`, required `perform`, no `:operation_*` lifecycle events). `Dex::Pipeline` (`lib/dex/support/pipeline.rb`) is the shared pipeline class. `Dex::Execution` (`lib/dex/execution.rb`) is the per-execution context passed to layers.

Pipeline behaviors are implemented as `Dex::Layer` subclasses under `lib/dex/layer/`. Each layer is a class with `call(ctx, &next_step)` that wraps execution. `ctx` is a `Dex::Execution` with `.operation` (the instance) and `.id` (execution ID). Layers provide DSL via a `DSL` module (extended onto Operation by `use`) and user-facing methods via an `InstanceMethods` module (included into Operation by `use`). Layer classes shared between Operation and Handler (currently `Layer::Transaction` and `Layer::Callback`) are used by both via `use`. New layers go in `lib/dex/layer/` as their own file. See existing layers for reference.

**Naming internal methods**: The `_underscore` prefix is used exclusively on private methods that end up in a class the user inherits from — `Dex::Operation`, `Dex::Event`, `Dex::Event::Handler`, `Dex::Form`, or `Dex::Query`. This includes modules `extend`ed onto those classes (e.g., `Operation::Explain`) and direct definitions on those classes. The prefix prevents collisions with user-defined methods in subclasses. Layer classes themselves (`Dex::Layer::Guard`, etc.) use plain method names — `evaluate`, `definitions`, `handlers` — because they have full namespace isolation. Layer DSL modules only expose the user-facing DSL methods (`guard`, `before`, `after`, `error`, `success`, etc.) — internal state readers and helpers live as class methods on the Layer class, not on the user's class. Standalone classes and modules that users never inherit from (e.g., `Ticket`, `AsyncProxy`, `Pipeline`, `Tool`, `TypeSerializer`, `Trace`, `TestLog`) use plain method names — no underscore prefix.

## Process

When you're done adding a new feature or significantly modifying existing one:
1. Update `README.md` accordingly.
2. Update the corresponding file in `guides/llm/` — these are LLM-optimized docs copied into apps that use dexkit. They must be thorough, compact, accurate, and in sync with implementation. Current files: `guides/llm/OPERATION.md` (includes testing), `guides/llm/FUNC.md` (includes testing), `guides/llm/EVENT.md` (includes testing), `guides/llm/FORM.md` (includes testing), `guides/llm/QUERY.md` (includes testing), `guides/llm/WEBHOOK.md` (includes testing), `guides/llm/TOOL.md` (Operation + Query tool integration).
3. Update `CHANGELOG.md` for any behavior change or new feature. The `[Unreleased]` section must be **consolidated** — it represents the delta from the last release, not a list of commits. If change A is added, then later invalidated by change C, remove A from the changelog entirely. The reader should see only the final state of what changed. **Breaking changes require extra care.** A change is breaking if existing user code, without modification, would behave differently after upgrading — e.g., a callback that previously fired immediately now fires later, a method that returned a value now returns `nil`, or a default that changed. Label these under `### Breaking` (not just `### Changed`) and explain the before/after behavior so users know what to adjust.
4. Update the documentation site in `docs/`. New features must be documented in the appropriate section (`docs/operation/`, `docs/func/`, `docs/event/`, `docs/form/`, `docs/query/`, `docs/tool/`). New patterns or concepts should also be added to the Introduction page (`docs/guide/introduction.md`). For behavior changes, scan existing documentation pages and update any affected content. Keeping documentation in sync with implementation is critical.

## Code Quality

**Clean output is mandatory.** Every check — tests, rubocop, markdown rubocop — must produce zero warnings, zero errors, and zero extraneous noise. Work is not done until the output is clean. If a check emits unexpected output (deprecation warnings, Ruby warnings, noisy gems, spurious stderr), investigate and fix the root cause. Do not ignore it, do not suppress it with redirects, do not leave it for later.

**Always run the full test suite** (`bundle exec rake test`) — it finishes in under 2 seconds. Don't bother targeting individual test files.

**Rubocop is mandatory.** After modifying any Ruby files:

```bash
bundle exec rubocop
```

Auto-fix: `bundle exec rubocop -a`

For markdown files with Ruby snippets:

```bash
bundle exec rubocop -c .rubocop-md.yml
```

### Mongoid test suite

Mongoid tests are **optional** and **not part of the default local run**. Do not run them manually unless:
- the user explicitly asks for Mongoid coverage, or
- you are working on Mongoid-specific behavior.

The final `bin/ci` run (see Finishing Up) covers them automatically – the rules above are about the inner development loop.

Mongoid tests run against a standalone `mongod` instance (no replica set required — Dex does not manage Mongoid transactions). The file lists live in the `Rakefile`; tests that need a live server are excluded from the default `rake test` so it reports zero skips.

Run only Mongoid-focused tests (the task sets `DEX_MONGOID_TESTS=1` itself; `DEX_MONGODB_URI` overrides the default `mongodb://127.0.0.1:27017`):

```bash
bundle exec rake test:mongoid
```

If needed, run the full suite including Mongoid tests:

```bash
DEX_MONGOID_TESTS=1 \
bundle exec rake test
```

### Probe tests (`test/mongoid_only/`)

Tests that verify dexkit works without ActiveRecord. Excluded from the default `rake test` (slow locally — subprocess-per-test). When working on Mongoid-only compatibility, boot behavior, or optional dependency detection, run them under the no-ActiveRecord gemfile against a live MongoDB:

```bash
BUNDLE_GEMFILE=gemfiles/mongoid_no_ar.gemfile DEX_MONGOID_TESTS=1 bundle exec rake test:probe
```

CI runs these automatically.

**DSL validation:** All DSL methods (`error`, `rescue_from`, `async`, `before`/`after`/`around`, `transaction`, etc.) validate their arguments at declaration time, raising `ArgumentError` for invalid inputs. The low-level `set` method stays unvalidated — it's the extensible foundation. When adding new DSL methods, always validate arguments early.

## Finishing Up

**Run `bin/ci` before calling the work finished.** It mirrors the GitHub Actions suite locally via mise: `rake test` on every supported Ruby version, RuboCop once, the Mongoid and no-ActiveRecord probe jobs, and the VitePress docs build. It takes about a minute. The MongoDB-dependent jobs reuse a `mongod` on 127.0.0.1:27017 or start a throwaway docker container; if neither is available they are reported as `SKIP`, as is the docs build when `npm` is missing – treat skips as unverified, not as passing. `bundle exec rake test` remains the fast inner-loop check during development; `bin/ci` is the final gate.

When work is done, end with a short one-sentence summary appropriate for a commit message.

## Versioning

A version bump is its own commit, touching four files and nothing else. `bin/ci` must pass first.

- **Commit message** – the `major.minor` number alone: `0.13`. No `v`, no patch digit, no prose.
- **`lib/dex/version.rb`** – the full three-part version: `0.13.0`.
- **`CHANGELOG.md`** – insert `## [X.Y.Z] - YYYY-MM-DD` directly under `## [Unreleased]`, leaving the accumulated entries beneath it. `[Unreleased]` stays as an empty heading.
- **`Gemfile.lock` and `gemfiles/mongoid_no_ar.gemfile.lock`** – regenerate with `bundle exec rake lockfiles:refresh`; never hand-edit. The diff must touch only the `dexkit` version lines.
- **Tag** – annotated, on the version commit: `git tag -a vX.Y.Z -m "Version X.Y.Z"`. Tags carry the `v` and the full three-part version, unlike the commit message.
- **Push** – name the refs explicitly: `git push origin master vX.Y.Z`. Never `--tags`.
