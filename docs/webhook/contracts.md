---
description: "Dex::Webhook exports handler declarations and a JSON Schema for the fields each handler extracts from a request."
---

# Contracts & Export

Use `Dex::Webhook.export` to see which provider events your application handles and which fields it reads from each payload.

## Registry

`Dex::Webhook.registry` includes concrete handlers and excludes dispatchers and abstract classes.

```ruby
Dex::Webhook.registry
# => #<Set: {Stripe::ChargeSucceeded, Stripe::ChargeRefunded, ...}>
```

See [Registry and export](/tooling/registry) for deregistration and Rails reloading.

## contract and to_h

```ruby
Stripe::ChargeSucceeded.to_h   # == .contract.to_h
# => {
#   name: "Stripe::ChargeSucceeded",
#   description: "Stripe confirmed a charge was collected",
#   source: :stripe,
#   on: ["charge.succeeded"],
#   props: {
#     charge_id: {
#       type: "String", required: true, at: "data.object.id"
#     },
#     amount: {
#       type: "Integer", required: true, at: "data.object.amount"
#     },
#     receipt_email: {
#       type: "Nilable(String)", required: false,
#       at: "data.object.receipt_email"
#     }
#   },
#   discard: [:unknown_order],
#   dedup: true,
#   mode: :inline
# }
```

`dedup` is true when the class declares a block. `failure` lists codes for `fail!`, including those declared by `rescue_from ... as:`. The contract includes the effective `mode`, `queue` and `retries` settings.

## JSON Schema

`contract.to_json_schema(section: :props)` describes the values available to `perform` after extraction and conversion. Each property includes its source path in `x-dex-at`.

```ruby
Stripe::ChargeSucceeded.contract.to_json_schema(section: :props)
# => {
#   "$schema": "https://json-schema.org/draft/2020-12/schema",
#   type: "object",
#   title: "Stripe::ChargeSucceeded",
#   properties: {
#     "charge_id" => {
#       type: "string", "x-dex-at": "data.object.id"
#     },
#     "amount" => {
#       type: "integer", "x-dex-at": "data.object.amount"
#     },
#     "receipt_email" => {
#       oneOf: [{ type: "string" }, { type: "null" }],
#       "x-dex-at": "data.object.receipt_email"
#     }
#   },
#   required: ["charge_id", "amount"],
#   additionalProperties: false
# }
```

The schema covers only the [fields you declare](/webhook/props). Use the provider's documentation for the complete request format.

## Bulk export

```ruby
Dex::Webhook.export                         # all concrete classes as hashes
Dex::Webhook.export(format: :json_schema)   # all as JSON Schema
```

Results are sorted by class name.

## Rake tasks

```bash
rake dex:export SECTION=webhooks
rake dex:export SECTION=webhooks FORMAT=json_schema FILE=tmp/webhooks.json
```

The Rake task eager loads the application before reading the registry.
