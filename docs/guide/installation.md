---
description: "Add dexkit to a Rails app – gem setup, configuration options, and enabling features like async ticket tracking, events, webhooks, and test helpers."
---

# Installation

Add dexkit to your Gemfile:

```ruby
gem "dexkit"
```

Then run `bundle install`. That's all you need to start using `Dex::Operation`, `Dex::Event`, `Dex::Form`, and `Dex::Query`.

## Configuration

dexkit works out of the box with zero configuration. ActiveRecord transactions are auto-detected, and events dispatch without any wiring. Create an initializer only when you need to change defaults or enable optional features:

```ruby
# config/initializers/dex.rb
Dex.configure do |config|
  # Ticket tracking – set a model class to track async operation lifecycle
  # config.ticket_class = OperationTicket

  # Event persistence – set a model class to persist events to DB
  # config.event_store = EventRecord

  # Service identity – a short String used in log context,
  # outcome enrichment, and multi-service trace correlation
  # config.service_name = "orders"
end
```

The rest of this page walks through each feature that needs setup, roughly in the order you're likely to need them.

## Transactions

Operations run inside database transactions by default when Dex has an active transaction adapter. ActiveRecord is auto-detected – no configuration needed. In Mongoid-only apps, no transaction adapter is active, so transactions are automatically disabled. `after_commit` still works – callbacks fire immediately after the pipeline succeeds.

If you need Mongoid transactions, call `Mongoid.transaction` directly inside `perform`.

::: tip
ActiveRecord-backed `after_commit` blocks inside operations require **Rails 7.2+** (specifically `ActiveRecord.after_all_transactions_commit`).
:::

See [Transactions](/operation/transactions) for details.

## Ticket tracking (optional)

Track async operation lifecycle with status, outcome, and `wait`/`wait!` support. You need a migration, a model, and one line of config.

### Migration

The primary key format is your choice – dexkit passes Stripe-style string IDs (`op_...`) via the `execution_id` column.

```ruby
create_table :operation_tickets do |t|
  t.string :execution_id, null: false  # Dex execution ID (op_...)
  t.string :name, null: false          # operation class name
  t.jsonb :params                      # serialized props
  t.jsonb :result                      # serialized return value
  t.string :status, null: false        # pending/running/completed/error/failed
  t.string :error_code                 # Dex::Error code or exception class
  t.string :error_message              # human-readable message
  t.jsonb :error_details               # structured details hash
  t.timestamps
end

add_index :operation_tickets, :execution_id, unique: true
add_index :operation_tickets, :name
add_index :operation_tickets, :status
```

### Model

```ruby
# app/models/operation_ticket.rb
class OperationTicket < ApplicationRecord
end
```

### Config

```ruby
# config/initializers/dex.rb
Dex.configure do |config|
  config.ticket_class = OperationTicket
end
```

See [Async](/operation/async) for ticket usage, outcome reconstruction, and `wait`/`wait!`.

## Async operations

Running operations in the background with `.async.call` requires **ActiveJob** (ships with Rails). Your app needs a queue adapter configured – Sidekiq, GoodJob, Solid Queue, or any ActiveJob backend.

No dexkit-specific configuration is needed beyond having ActiveJob working. For status tracking and `wait`/`wait!`, configure a `ticket_class` (see above).

See [Async](/operation/async) for usage.

## Event handler loading

Handlers subscribe to events via the `on` DSL. There's no separate configuration file that maps events to handlers – the handler class *is* the glue. But **handlers** must be eager-loaded so their `on` declarations run and register subscriptions with the event bus. Events themselves don't need eager loading – they get loaded automatically when handlers reference them.

In Rails with Zeitwerk, add an initializer:

```ruby
# config/initializers/events.rb
Rails.application.config.to_prepare do
  Dex::Event::Bus.clear!
  Rails.autoloaders.main.eager_load_dir(
    Rails.root.join("app/event_handlers")
  )
end
```

`to_prepare` runs on boot and on every code reload in development. `Bus.clear!` prevents duplicate subscriptions across reloads, and `eager_load_dir` loads the handlers through Zeitwerk so reloading works – a plain `require` would no-op on the second `to_prepare` run (the files are already in `$LOADED_FEATURES`), leaving the bus empty after the first reload.

Place your handler files in `app/event_handlers/` (or wherever you prefer – just update the path).

See [Handling Events](/event/handling) for the full handler API.

## Event persistence

By default, events are fire-and-forget – published, dispatched to handlers, and gone. To persist events to a database table, set `event_store` in the initializer:

```ruby
Dex.configure do |config|
  config.event_store = EventRecord
end
```

The store model must respond to `create!`. Dex passes `id`, `trace_id`, `actor_type`, `actor_id`, `trace`, `event_type`, `payload`, and `metadata` – columns that don't exist on your model are silently omitted.

```ruby
# migration
create_table :event_records, id: :string do |t|
  t.string :trace_id
  t.string :actor_type
  t.string :actor_id
  t.jsonb :trace
  t.string :event_type, null: false
  t.jsonb :payload, null: false
  t.jsonb :metadata, null: false
  t.timestamps
end

add_index :event_records, :event_type
add_index :event_records, :trace_id
add_index :event_records, [:actor_type, :actor_id]
```

```ruby
# app/models/event_record.rb
class EventRecord < ApplicationRecord
end
```

Mongoid event stores work too:

```ruby
class EventRecord
  include Mongoid::Document
  include Mongoid::Timestamps

  field :_id, type: String
  field :trace_id, type: String
  field :actor_type, type: String
  field :actor_id, type: String
  field :trace, type: Array
  field :event_type, type: String
  field :payload, type: Hash
  field :metadata, type: Hash
end
```

See [Publishing](/event/publishing) for the publish flow and context capture.

## Webhooks

Webhooks are the most setup-heavy feature – store table, initializer, base class, route – so one generator does the ceremony:

```bash
bin/rails generate dex:webhook stripe
```

The first run creates the `WebhookDelivery` migration + model (ActiveRecord or Mongoid, detected from your app) and the webhooks initializer; every run creates `app/webhooks/stripe_webhook.rb` with a TODO verify block, adds the route line, and writes a first verifier test.

The generated initializer configures the store and keeps routing reload-safe:

```ruby
# config/initializers/webhooks.rb
Rails.application.config.to_prepare do
  Dex.configure { |config| config.webhook_store = WebhookDelivery }
  Dex::Webhook.reset_routing!
  Rails.autoloaders.main.eager_load_dir(Rails.root.join("app/webhooks"))
end
```

Same medicine as event handlers: referencing `StripeWebhook` in routes doesn't make Zeitwerk load the `Stripe::*` leaf classes, and without the eager load, development would report valid deliveries as unmatched after every reload.

Inline webhooks with `dedup false` need none of this – just the gem. The store is required for delivery deduplication and async mode. See [Webhook](/webhook/) for the full feature.

## LLM tools

`Dex::Tool` turns operations into tools that LLMs can call directly. It requires the [`ruby-llm`](https://github.com/crmne/ruby-llm) gem:

```ruby
gem "ruby_llm"
```

`Dex::Tool` is lazy-loaded – it only requires ruby-llm when you call it. If the gem isn't installed, you get a clear `LoadError`.

See [Tool](/tool/) for usage.

## Test setup

Each pattern has its own test helpers module – include only what you use.

### Operation test helpers

```ruby
# test/test_helper.rb
require "dex/operation/test_helpers"

class Minitest::Test
  include Dex::Operation::TestHelpers
end
```

This gives you `call_operation`, `assert_ok`, `assert_err`, `stub_operation`, `spy_on_operation`, and more. See [Testing](/operation/testing) for the full API.

### Event test helpers

```ruby
# test/test_helper.rb
require "dex/event/test_helpers"

class Minitest::Test
  include Dex::Event::TestHelpers
end
```

This gives you `capture_events`, `assert_event_published`, `refute_event_published`, and trace assertions. Events dispatch synchronously in tests – no ActiveJob needed. See [Testing Events](/event/testing) for the full API.

### Everything at once

If you use multiple patterns, `Dex::TestHelpers` is a convenience that includes all pattern helpers:

```ruby
# test/test_helper.rb
require "dex/test_helpers"

class Minitest::Test
  include Dex::TestHelpers
end
```

## AI coding agents

dexkit ships guides for coding agents inside the gem, and `bin/rails dex:guides` lists them with their paths and sizes. Tell your agent about them by pasting this block into your app's root `AGENTS.md` (or `CLAUDE.md`):

```markdown
## dexkit

This app uses [dexkit](https://dex.razorjack.net) for the patterns listed
below. Your training data may not cover dexkit, and its API changes between
releases. Before you write, call or test code that uses one of these
patterns, run `bin/rails dex:guides` and read the guide named next to it.

- `Dex::Operation` – `OPERATION.md`
- `Dex::Func` – `FUNC.md`
- `Dex::Event` and `Dex::Event::Handler` – `EVENT.md`
- `Dex::Form` – `FORM.md`
- `Dex::Query` – `QUERY.md`
- `Dex::Webhook` – `WEBHOOK.md`
- `Dex::Kiosk` and `Dex::Tool` – `TOOL.md`
- Wire formats, strict input, instrumentation – `PRIMITIVES.md`

This list is complete. Do not introduce a dexkit pattern that is missing
from it.
```

Delete the line for every pattern your app doesn't use – the closing sentence then keeps agents from introducing it. See [LLM Guides](/tooling/llm-guides) for details.

## Setup checklist

A quick reference for what each feature needs:

| Feature | What to set up | Required? |
|---|---|---|
| Operations, Forms, Queries | `gem "dexkit"` | Yes |
| Transactions | Nothing (auto-detects ActiveRecord) | Zero-config for ActiveRecord |
| Ticket tracking | Migration + model + `config.ticket_class` | Only if you use `wait`/`wait!` |
| Async operations | ActiveJob + queue backend | Only if you use `.async.call` |
| Event handlers | Initializer to load handler files | Yes, if using events |
| Event persistence | Migration + model + `config.event_store` | Only if you want event history |
| Webhooks | `bin/rails generate dex:webhook <provider>` | Only if you receive webhooks; store needed for dedup/async |
| LLM tools | `gem "ruby_llm"` | Only if you use `Dex::Tool` |
| Test helpers | `include Dex::Operation::TestHelpers`, `Dex::Event::TestHelpers`, or both via `Dex::TestHelpers` | Recommended |
| AI coding agents | dexkit block in `AGENTS.md` | Optional |
