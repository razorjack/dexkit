---
description: "Dex::Event publishes a fact such as an order placement to handlers that run inline or through Active Job."
---

# Dex::Event

Publish an event when other parts of the application need to know about a change. Here checkout publishes `Order::Placed` and a handler decides what to do with the order.

## Quick Start

### 1. Define an event

```ruby
class Order::Placed < Dex::Event
  prop :order_id, Integer
  prop :total, BigDecimal
  prop? :coupon_code, String
end
```

### 2. Define a handler

```ruby
class NotifyWarehouse < Dex::Event::Handler
  on Order::Placed

  def perform
    WarehouseApi.notify(event.order_id)
  end
end
```

### 3. Publish

```ruby
Order::Placed.publish(order_id: 1, total: BigDecimal("99.99"))
```

Rails must [load the handlers](#loading-handlers-in-rails) before the first publication. Each handler chooses [when to run](/event/handling#execution-mode).

Dex freezes the event and copies and freezes its hashes, arrays and strings. Other objects, including models, may still change. Include the values you need at publication time, such as the order total.

[Publishing](/event/publishing) covers context and storage. [Tracing](/event/tracing) shows how to follow related events or suppress them in a block. See [Testing](/event/testing) for assertions.

## Description

Use `description` for the event and `desc:` for individual props.

```ruby
class Order::Placed < Dex::Event
  description "Fired when an order is successfully placed"

  prop :order_id, Integer, desc: "The placed order's ID"
  prop :total, BigDecimal, desc: "Order total in base currency"
  prop? :coupon_code, String, desc: "Applied coupon code, if any"
end
```

## Registry

Dex registers named event classes as they load.

```ruby
Dex::Event.registry
# => #<Set: {Order::Placed, Order::Cancelled, ...}>

Dex::Event::Handler.registry
# => #<Set: {NotifyWarehouse, SendConfirmation, ...}>
```

See [Registry & Export](/tooling/registry) for details on deregistering, Zeitwerk compatibility, and the `dex:export` rake task.

## Export

Inspect an event class with `to_h` or `to_json_schema`.

```ruby
Order::Placed.to_h
# => {
#   name: "Order::Placed",
#   description: "Fired when an order is ...",
#   props: {
#     order_id: {
#       type: "Integer", required: true,
#       desc: "The placed order's ID"
#     },
#     total: {
#       type: "BigDecimal", required: true,
#       desc: "Order total in base currency"
#     },
#     coupon_code: {
#       type: "Nilable(String)", required: false,
#       desc: "Applied coupon code, if any"
#     }
#   }
# }

Order::Placed.to_json_schema
# => { "$schema": "...", type: "object",
#      title: "Order::Placed", ... }
```

Export the registered events together.

```ruby
Dex::Event.export(format: :hash)
Dex::Event.export(format: :json_schema)
```

Handlers also support `to_h` and bulk export.

```ruby
NotifyWarehouse.to_h
# => { name: "NotifyWarehouse",
#      events: ["Order::Placed"],
#      mode: :async, retries: 3, transaction: false,
#      pipeline: [...] }

Dex::Event::Handler.export(format: :hash)
```

## App base classes

Use a common base for callbacks, transaction settings or custom layers that apply to several handlers.

```ruby
# app/events/event.rb
class Event < Dex::Event
  # shared across all events (rare – events are usually just value objects)
end

# app/event_handlers/handler.rb
class Handler < Dex::Event::Handler
  # shared across all handlers (common – transaction default, metrics layer)
end
```

Inherit from these classes in your application.

```ruby
class Order::Placed < Event
  prop :order_id, Integer
end

class NotifyWarehouse < Handler
  on Order::Placed

  def perform
    WarehouseApi.notify(event.order_id)
  end
end
```

If `Event` is already in use, choose a name such as `ApplicationEvent`.

## Loading handlers in Rails

`on` registers a subscription when Ruby loads the handler class. In Rails, load the directory on boot and after each reload.

```ruby
# config/initializers/events.rb
Rails.application.config.to_prepare do
  Dex::Event::Bus.clear!
  Rails.autoloaders.main.eager_load_dir(
    Rails.root.join("app/event_handlers")
  )
end
```

See [Installation](/guide/installation#event-handler-loading) for the Rails configuration.

## Configuration

Configure only the settings your application needs.

```ruby
Dex.configure do |config|
  config.event_store = EventRecord              # persist events to DB
  config.event_handler_mode = :inline           # default mode (:inline or :async)
end
```
