---
description: Dex::Operation recipes — copy-ready extensions built on the public layer API. Advisory locking, idempotency, outcome recording, and more.
---

# Recipes

Operation recipes are extensions built on dexkit's public operation APIs. Copy them, modify them to fit, or read them as case studies for designing your own layers. They are starting points, not drop-in guarantees: each page states its pipeline position and its limits, and you own the code once it is in your app. Review it against your database, concurrency, and failure requirements. CI runs the published Minitest examples against PostgreSQL, including lock contention between two connections. The default test suite also exercises the idempotency and recording layers on SQLite with `json` in place of `jsonb`.

## Available recipes

- [Advisory Locking](/operation/recipes/advisory-lock) – serialize concurrent calls with database advisory locks. Uses ActiveRecord and the `with_advisory_lock` gem.
- [Idempotency](/operation/recipes/idempotency) – claim a scoped key before running and replay stored successes and business errors on repeat calls.
- [Outcome Recording](/operation/recipes/recording) – record pipeline attempts in a database table for debugging and analytics.

## The shared shape

Every recipe in this section follows the same template:

- **What it does** – the one-paragraph pitch.
- **When to reach for it** – concrete use cases.
- **The layer** – fully working, copy-pasteable code.
- **DSL usage** – an operation that uses it.
- **Testing** – a minimal test that proves it works.
- **Variations / notes** – pipeline position, adapters, alternatives.

## Where to put recipe code

Recipes are your code, so they live in your app – not in dexkit. The canonical home is `app/lib/layers/`, with classes namespaced under `Layers::`. Zeitwerk autoloads `app/lib/` out of the box, `Layers::` signals "pipeline wiring" at a glance, and the folder stays out of `app/` proper – layers are app-specific plumbing, not domain code.

If every operation uses the layer, wire it on your app's operation base class (`app/operations/operation.rb`):

```ruby
class Operation < Dex::Operation
  use Layers::AdvisoryLock, before: :transaction
end
```

Each recipe names the step it belongs next to (`before: :transaction` for the advisory lock, `after: :trace` for idempotency and recording). If only some operations need a layer, `use` it inside those operations directly, with the same position.

To record both original calls and replays, place the recorder outside the idempotency layer. Use `after: :idempotency` instead if you only want to record attempts that run beyond the replay check.

```ruby
class Operation < Dex::Operation
  use Layers::Idempotency, after: :trace
  use Layers::Recording, before: :idempotency
  record
end
```

## Building your own

Recipes use the same primitives available in [Middleware](/operation/pipeline):

- `Dex::Layer` – base class with `capture_outcome` and `replay_outcome` helpers.
- `use` – registers a layer in the pipeline, with positioning via `before:`, `after:`, `at:`.
- `ctx.operation`, `ctx.id`, `ctx.meta` – the per-execution context.
- `Dex::Id.scope_key` – deterministic key builder for idempotency or cache keys.
- `Dex::Operation::ResultCoder` – encode and decode typed results through the pipeline's type coercion layer.

Write a layer, wire it with `use`, and it composes naturally with everything else.
