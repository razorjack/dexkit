---
description: Dex::Operation recipes — copy-ready extensions built on the public layer API. Advisory locking, idempotency, outcome recording, and more.
---

# Recipes

Operation recipes are fully working extensions built on dexkit's public operation APIs. Copy them as-is, modify them to fit, or read them as case studies for designing your own layers. Everything here started as production code in real apps.

Each recipe is a complete dish – ingredients, steps, and plating. A reader who only wants to copy scrolls to the code block; a reader who wants to learn reads the narrative.

## Available recipes

- [Advisory Locking](/operation/recipes/advisory-lock) – serialize concurrent calls with database advisory locks. ActiveRecord-backed, with a note on the Mongoid swap.
- [Idempotency](/operation/recipes/idempotency) – run-once semantics with a scoped key and a replay path for repeat calls.
- [Outcome Recording](/operation/recipes/recording) – persist every operation execution (params, result, error) to a database table for audit or replay.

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
  use Layers::AdvisoryLock
end
```

If only some operations need it, `use` the layer inside those operations directly.

## Building your own

Recipes use the same primitives available in [Middleware](/operation/pipeline):

- `Dex::Layer` – base class with `capture_outcome` and `replay_outcome` helpers.
- `use` – registers a layer in the pipeline, with positioning via `before:`, `after:`, `at:`.
- `ctx.operation`, `ctx.id`, `ctx.meta` – the per-execution context.
- `Dex::Id.scope_key` – deterministic key builder for idempotency or cache keys.
- `Dex::Operation::ResultCoder` – encode and decode typed results through the pipeline's type coercion layer.

Write a layer, wire it with `use`, and it composes naturally with everything else.
