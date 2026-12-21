---
description: "Dex::Operation examples add advisory locks, idempotency and outcome recording to an application's pipeline."
---

# Recipes

Three of these examples use [middleware](/operation/pipeline). A lock prevents overlapping calls. An idempotency key lets a later call reuse an earlier result. A recording layer keeps a history of attempts. The fourth shows how an operation that saves a model hands its validation errors back to the form.

## Available recipes

- [Advisory Locking](/operation/recipes/advisory-lock) – serialize concurrent calls with database advisory locks. Uses ActiveRecord and the `with_advisory_lock` gem.
- [Idempotency](/operation/recipes/idempotency) – claim a scoped key before running and replay stored successes and business errors on repeat calls.
- [Outcome Recording](/operation/recipes/recording) – record pipeline attempts in a database table for debugging and analytics.
- [Validation Errors](/operation/recipes/validation-errors) – save an Active Record model and return its validation errors to the form.

## Where to put recipe code

Put the layers in `app/lib/layers/`. Register a layer on the application base class if all operations need it, or on an individual operation to limit where it runs.

```ruby
class Operation < Dex::Operation
  use Layers::AdvisoryLock, before: :transaction
end
```

Set the position explicitly. For example, `before: :transaction` lets a call wait for a lock without holding a transaction open.

To record both original calls and replays, place the recorder outside the idempotency layer. Use `after: :idempotency` instead if you only want to record attempts that run beyond the replay check.

```ruby
class Operation < Dex::Operation
  use Layers::Idempotency, after: :trace
  use Layers::Recording, before: :idempotency
  record
end
```

## Building your own

Each recipe uses the public [layer API](/operation/pipeline).

- `Dex::Layer` – base class with `capture_outcome` and `replay_outcome` helpers.
- `use` – registers a layer in the pipeline, with positioning via `before:`, `after:`, `at:`.
- `ctx.operation`, `ctx.id`, `ctx.meta` – the per-execution context.
- `Dex::Id.scope_key` – deterministic key builder for idempotency or cache keys.
- `Dex::Operation::ResultCoder` – encode and decode typed results through the pipeline's type coercion layer.
