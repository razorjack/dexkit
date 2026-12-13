# dexkit

dexkit provides Rails application patterns under the `Dex` namespace. Target Ruby 3.2 and newer. Use `dexkit.gemspec` for the Ruby minimum and runtime dependencies, and `Gemfile` for development dependencies.

## Core Values

1. **Beautiful Ruby.** The public API is the product. Make it a pleasure to read, write and discover.
2. **Correctness first.** Never sacrifice correctness for elegance. Find a design that delivers both.
3. **Short but unambiguous.** Prefer concise names and familiar Ruby idioms.
4. **Consistency across primitives.** Give the same concept the same name and behavior throughout dexkit.
5. **Batteries included, opt-out possible.** Make common cases work by default and allow explicit overrides.
6. **Fail fast, fail loud.** Reject invalid usage early with errors that explain how to fix it.
7. **Declare intent, enforce mechanically.** Express contracts in code and enforce them at runtime.
8. **Own the mechanics, leave the domain to the application.** Dex manages execution. Applications decide business behavior.
9. **Defend boundaries, trust internals.** Validate inputs, protect shared state and isolate execution.
10. **Every abstraction earns its place.** Avoid thin wrappers, redundant mechanisms and speculative features.
11. **Prefer primitives and recipes.** Keep core focused on broadly useful mechanics that applications cannot easily implement themselves.

## API and scope decisions

While dexkit is pre-1.0, replace or remove weaker APIs without maintaining compatibility shims or migration paths. Document breaking changes.

- Write DSL methods as declarations. Pass behavior in blocks and configuration as values. Prefer keywords for multiple arguments. Follow established positional forms within a DSL family, such as `guard(code, message, requires: ...)`.
- Explicit arguments and ambient context can coexist when they have distinct roles. Before adding a mechanism, check whether an existing one already covers the use case.
- Keep execution order, callbacks and transactions in Dex. Leave domain decisions in `perform`. A helper should improve diagnostics, manage setup and cleanup, or compose meaningful steps.
- For narrower needs, expose the reusable primitive and publish a copyable recipe in `docs/<section>/recipes/`. For example, `Dex::Id.scope_key` supports application-specific idempotency and `capture_outcome` supports recording. Wait for demonstrated demand before promoting a recipe to core.

## Architecture

- Start at `lib/dexkit.rb` for loading and configuration. Pattern entry points under `lib/dex/` load related files from matching directories, as in `lib/dex/operation.rb` and `lib/dex/operation/`. Check `lib/dex/support/` for shared behavior before adding another implementation.
- `lib/dex/support/executable.rb` defines execution and inheritance. `lib/dex/support/pipeline.rb` orders layers. `lib/dex/execution.rb` provides the per-call context. Read the owner's class body for its actual layer order.
- Operation and Func use `Executable::Callable`. They expose `.call`, `.call!` and their serialized variants, and provide a private no-op `perform`. **Func has a fixed result-only pipeline.** `lib/dex/func.rb` rejects both `.use` and `#meta`.
- Event handlers and webhooks use `Executable::Dispatched`. The framework calls them, `call` and `call!` are private, subclasses must implement `perform`, and instrumentation uses the owner's lifecycle events.
- Add layers as `Dex::Layer` subclasses under `lib/dex/layer/`. Implement `call(ctx, &next_step)`. The owner's `use` extends the class with the layer's `DSL` and includes its `InstanceMethods` when present. Keep internal state readers and helpers on the layer class. Operation, Event::Handler and Webhook share the transaction and callback layers.
- Prefix framework methods that could collide with methods on user subclasses with `_`, including methods added by included or extended modules. Choose visibility separately. Prefer private methods, but hooks called across objects such as `Query._filter_registry` and `Webhook#_record_disposition` need public visibility. They remain internal. Use plain names on standalone objects and layer classes.
- `test/test_helper.rb` loads shared helpers from `test/support/`. Keep tests grouped by feature under `test/<area>/`. The `Rakefile` defines suite membership. `bin/ci` mirrors `.github/workflows/main.yml` locally via mise.

## Implementation rules

- **Validate at the public boundary.** Enforce class-level contracts at runtime. Reject invalid DSL arguments with `ArgumentError` at declaration time, before changing class state. The low-level `set` method deliberately accepts arbitrary settings. Validate inputs to `new` and `call` according to their contracts, then let internal methods trust validated data. Preserve deliberate differences such as permissive `Query.from_params` and strict `Query.from_serialized`.
- **Make errors actionable.** Identify the class, offending input and valid alternatives when safe. Reject undeclared codes and type mismatches promptly. Keep sensitive input values out of diagnostics.
- **Protect shared state.** Copy mutable data before exposing it or store a frozen snapshot on entry. `Dex::Deep.frozen_copy` copies Hash, Array and String structure and shares domain objects. Readers may return immutable snapshots such as `Dex.context` directly. `Operation#meta` intentionally exposes live per-instance data, while layers read a snapshot from `ctx.meta`.
- **Isolate execution state.** Use fiber-local storage for scoped state. Restore previous values and pair each push with a pop in `ensure`. Pass data explicitly or use the owning module, such as `Dex::Trace`, to access another component's state.
- **Keep optional integrations optional.** Core behavior must work without optional dependencies. Omit unavailable optional columns where the adapter allows it. Report missing prerequisites when the caller explicitly requests a capability that requires them.

## Tests

Write concise examples through the owner's public entry point. Exercise layers through an operation or function call, event dispatch or webhook receipt as appropriate. For shared code, check each affected owner.

Cover valid and invalid declarations for every DSL method. Assert the error message and verify that a rejected declaration leaves existing configuration intact. Include relevant edge cases such as nil, empty collections, missing columns and concurrent access.

## Documentation and releases

- For new features or significant changes, update `README.md`, the affected site pages and the corresponding guides in `guides/llm/`. Keep example code and testing guidance in sync with behavior. Read `docs/AGENTS.md` before editing the site.
- For new patterns or concepts, update `docs/guide/introduction.md`. Document each integration primitive at its natural location and link it from `docs/tooling/integration.md`. Test primitives to the same standard as core features.
- The guides in `guides/llm/` ship inside the gem. The `dex:guides` task prints `Dex::Guides.index` from `lib/dex/guides.rb`, which lists each guide with its path and size. Event covers both events and handlers, and Tool covers Kiosk and Tool. When adding a guide, add it to `Dex::Guides::ALL`, to the table in `docs/tooling/llm-guides.md`, and to the `AGENTS.md` block published in that page, `docs/guide/installation.md` and `README.md`.
- Update `CHANGELOG.md` for every behavior change or new feature. Consolidate `[Unreleased]` into the net change since the last release. Remove superseded entries. Under `### Breaking`, explain what unchanged user code did before, what it does now and what users need to adjust. Include changed defaults, callback timing and return values.

## Verification by task

Apply all relevant rows. Run commands from the repository root. Check the final diff with `git diff --check` after edits.

| Task | Checks |
|---|---|
| Read-only investigation or review | Inspect the relevant sources. Run checks needed to verify findings. No routine full CI run. |
| Instructions, README or LLM guides | Check paths, commands and claims against their sources. |
| Documentation site | Run `npm --prefix docs run docs:build` and check affected examples and links. |
| Recipe pages, including prose-only changes | Follow `docs/AGENTS.md`. Update the page's Minitest block when the implementation, fixture or behavior changes. Run `bundle exec rake test` and `bundle exec rake test:recipes` in addition to the site build. Only the recipe job executes all published tests against PostgreSQL and MongoDB. |
| Implementation, tests, dependencies or CI | Run `bundle exec rake test` during development and `bin/ci` before finishing. Run `bundle exec rubocop` after Ruby changes. Use `bundle exec rubocop -a` for safe corrections and review the diff. |

For Markdown with Ruby snippets, `bundle exec rubocop -c .rubocop-md.yml` checks only files selected by that config. It excludes `README.md`, `guides/llm/` and `docs/`. Use the checks above for those files.

Keep checks free of errors, warnings and unexpected output. Investigate and fix the cause. Never hide diagnostics with redirects. Report any failed or skipped checks as unverified, even if the command exits successfully.

### Database checks

The default suite excludes live MongoDB tests and subprocess probes. During development, run `bundle exec rake test:mongoid` only for Mongoid-specific work or when requested. For the default suite plus live MongoDB tests, use `DEX_MONGOID_TESTS=1 bundle exec rake test`.

For Mongoid-only compatibility, boot behavior or optional dependency detection, run the no-ActiveRecord probes against a live test MongoDB:

```bash
BUNDLE_GEMFILE=gemfiles/mongoid_no_ar.gemfile DEX_MONGOID_TESTS=1 bundle exec rake test:probe
```

`bin/ci` runs both database jobs and the recipes automatically. It uses `DEX_MONGODB_URI`, a local MongoDB on port 27017 or a temporary Docker container. Use a dedicated test database because tests clear collections. Missing MongoDB, PostgreSQL tools or npm can cause local jobs to skip. See `docs/AGENTS.md` for the recipe database options.

## Versioning

A version bump is its own commit, touching four files and nothing else. `bin/ci` must pass first.

- **Commit message** – the `major.minor` number alone: `0.13`. No `v`, no patch digit, no prose.
- **`lib/dex/version.rb`** – the full three-part version: `0.13.0`.
- **`CHANGELOG.md`** – insert `## [X.Y.Z] - YYYY-MM-DD` directly under `## [Unreleased]`, leaving the accumulated entries beneath it. `[Unreleased]` stays as an empty heading.
- **`Gemfile.lock` and `gemfiles/mongoid_no_ar.gemfile.lock`** – regenerate with `bundle exec rake lockfiles:refresh`; never hand-edit. The diff must touch only the `dexkit` version lines.
- **Tag** – annotated, on the version commit: `git tag -a vX.Y.Z -m "Version X.Y.Z"`. Tags carry the `v` and the full three-part version, unlike the commit message.
- **Push** – name the refs explicitly: `git push origin master vX.Y.Z`. Never `--tags`.
