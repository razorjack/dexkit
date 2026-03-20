---
description: "Add dexkit to a Rails app — gem setup, configuration options, and enabling features like async ticket tracking, events, and test helpers."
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

## Advisory locking

The `advisory_lock` DSL wraps operations in database-level mutual exclusion. It is **ActiveRecord-only** and requires the [`with_advisory_lock`](https://github.com/ClosureTree/with_advisory_lock) gem – add it to your Gemfile:

```ruby
gem "with_advisory_lock"
```

No other setup needed. See [Advisory Locking](/operation/advisory-lock) for usage.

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
  handlers = Rails.root.join("app/event_handlers/**/*.rb")
  Dir.glob(handlers).each { |e| require(e) }
end
```

`to_prepare` runs on boot and on every code reload in development. `Bus.clear!` prevents duplicate subscriptions across reloads.

Place your handler files in `app/event_handlers/` (or wherever you prefer – just update the glob).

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

Install LLM-optimized guides as `AGENTS.md` files in your app directories:

```bash
rake dex:guides
```

This copies reference docs into `app/operations/`, `app/events/`, `app/event_handlers/`, `app/forms/`, and `app/queries/` (only directories that exist). Re-run after upgrading dexkit. See [LLM Guides](/tooling/llm-guides) for details.

## Setup checklist

A quick reference for what each feature needs:

| Feature | What to set up | Required? |
|---|---|---|
| Operations, Forms, Queries | `gem "dexkit"` | Yes |
| Transactions | Nothing (auto-detects ActiveRecord) | Zero-config for ActiveRecord |
| Ticket tracking | Migration + model + `config.ticket_class` | Only if you use `wait`/`wait!` |
| Advisory locking | `gem "with_advisory_lock"` | Only if you use `advisory_lock` |
| Async operations | ActiveJob + queue backend | Only if you use `.async.call` |
| Event handlers | Initializer to load handler files | Yes, if using events |
| Event persistence | Migration + model + `config.event_store` | Only if you want event history |
| LLM tools | `gem "ruby_llm"` | Only if you use `Dex::Tool` |
| Test helpers | `include Dex::Operation::TestHelpers`, `Dex::Event::TestHelpers`, or both via `Dex::TestHelpers` | Recommended |
| AI coding agents | `rake dex:guides` | Optional |
