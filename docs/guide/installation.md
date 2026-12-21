---
description: "Install dexkit in a Rails app and configure transactions, jobs, event handlers, webhooks and tests as needed."
---

# Installation

Use Ruby 3.2 or newer. Add dexkit to your Gemfile and run `bundle install`.

```ruby
gem "dexkit"
```

You can now define operations, functions, forms and queries. The examples below cover features that depend on your database, queue or Rails configuration.

## Configuration

Use an initializer for settings shared across the app.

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

## Transactions

Operations use transactions by default when Active Record has a connection pool. Active Record callbacks registered with `after_commit` require Rails 7.2 or newer.

Dex does not start Mongoid transactions. In Mongoid-only apps, `after_commit` runs after successful execution. Call `Mongoid.transaction` in `perform` if you need to group writes. See [Transactions](/operation/transactions).

## Async operations

Configure an Active Job adapter for [`.async.call`](/operation/async). Protected operations also need a [principal loader](/operation/async#identity-transport) so the worker can check permissions again.

## Ticket tracking (optional)

To poll for job status or use `wait` and `wait!`, configure a ticket model. Without one you still get a ticket with the enqueued job.

### Migration

This PostgreSQL example keeps the table's primary key separate from the operation's string `execution_id`.

```ruby
create_table :operation_tickets do |t|
  t.string :execution_id, null: false  # Dex execution ID (op_...)
  t.string :name, null: false          # operation class name
  t.jsonb :params                      # serialized props
  t.jsonb :result                      # serialized return value
  t.string :status, null: false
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

### Configuration

```ruby
# config/initializers/dex.rb
Dex.configure do |config|
  config.ticket_class = OperationTicket
end
```

## Event handler loading

A handler subscribes when Ruby evaluates its `on` declaration. Referencing the event in a publisher doesn't load its handlers. In Rails, load them on boot and after each code reload.

```ruby
# config/initializers/events.rb
Rails.application.config.to_prepare do
  Dex::Event::Bus.clear!
  Rails.autoloaders.main.eager_load_dir(
    Rails.root.join("app/event_handlers")
  )
end
```

Adjust the directory if your handlers live elsewhere. After `Bus.clear!`, a plain `require` skips previously loaded files and leaves their subscriptions missing. Zeitwerk's `eager_load_dir` reloads the handler classes. See [Handling events](/event/handling).

## Event persistence

By default, publishing an event dispatches its handlers without storing a history. To retain events, configure a model that supports `create!`.

```ruby
Dex.configure do |config|
  config.event_store = EventRecord
end
```

Dex omits columns the model lacks. For PostgreSQL, use a string primary key for the event ID.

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

For Mongoid, define the fields on a document.

```ruby
class EventRecord
  include Mongoid::Document
  include Mongoid::Timestamps

  field :_id, type: String, overwrite: true
  field :trace_id, type: String
  field :actor_type, type: String
  field :actor_id, type: String
  field :trace, type: Array
  field :event_type, type: String
  field :payload, type: Hash
  field :metadata, type: Hash
end
```

See [Publishing events](/event/publishing) for the order of persistence and dispatch.

## Webhooks

Generate the files for your provider. This example uses Stripe.

```bash
bin/rails generate dex:webhook stripe
```

The first run sets up `WebhookDelivery` and the initializer. Each provider gets a class, a route and a verifier test. Fill in the verification block and replace the fixture placeholder using a [provider recipe](/webhook/recipes/). Run the generated migration if you use Active Record.

```ruby
# config/initializers/webhooks.rb
Rails.application.config.to_prepare do
  Dex.configure { |config| config.webhook_store = WebhookDelivery }
  Dex::Webhook.reset_routing!
  Rails.autoloaders.main.eager_load_dir(Rails.root.join("app/webhooks"))
end
```

The initializer loads routed classes as well as the class in the routes file. A store is required for deduplication and async delivery. A single inline endpoint with `dedup false` can run without one. See [Webhooks](/webhook/).

## LLM tools

Add the following dependency for [`Dex::Tool`](/tool/) and run `bundle install`.

```ruby
gem "ruby_llm"
```

[`Dex::Kiosk`](/tooling/kiosk) works without RubyLLM.

## Test setup

Include the Minitest helpers for the features you test.

### Operation test helpers

```ruby
# test/test_helper.rb
require "dex/operation/test_helpers"

class Minitest::Test
  include Dex::Operation::TestHelpers
end
```

See [Testing operations](/operation/testing) for assertions, stubs and spies.

### Event test helpers

```ruby
# test/test_helper.rb
require "dex/event/test_helpers"

class Minitest::Test
  include Dex::Event::TestHelpers
end
```

[Capture events](/event/testing) to inspect published data without dispatching handlers. Outside capture, each handler uses its configured mode.

### All helpers

For operations, functions, events and webhooks together, use the combined module.

```ruby
# test/test_helper.rb
require "dex/test_helpers"

class Minitest::Test
  include Dex::TestHelpers
end
```

`testing` then accepts an operation, function or webhook class. A test class can set one default of each kind.

## AI coding agents

On `master`, `bin/rails dex:guides` prints the locations of the bundled guides. In 0.14.0 it writes files into your application. For the listing task, put the following block in your root `AGENTS.md` or `CLAUDE.md` and remove patterns your app doesn't use.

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

See [LLM Guides](/tooling/llm-guides) for the guide contents and locations.
