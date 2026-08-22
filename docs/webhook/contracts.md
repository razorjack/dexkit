---
description: "Dex::Webhook introspection – the concrete-only registry, contract.to_h, normalized-props JSON Schema with x-dex-at paths, and export."
---

# Contracts & Export

Every webhook class declares its full external dependency – which provider event it answers to, which field paths it reads, which types it expects. That makes the app's inbound surface machine-readable: `Dex::Webhook.export` is the inventory of every external event the app consumes.

## Registry

`Dex::Webhook.registry` lists **concrete webhook classes only** – dispatchers and `abstract` bases are excluded by explicit role filtering:

```ruby
Dex::Webhook.registry
# => #<Set: {Stripe::ChargeSucceeded, Stripe::ChargeRefunded, ...}>
```

Deregistering, Zeitwerk reload behavior, and the general registry mechanics are shared with the other primitives – see [Registry & Export](/tooling/registry).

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

- `dedup` is `true` for a block stance, `false` for `dedup false`.
- `failure:` lists declared `failure` codes (those `fail!` may use, including `rescue_from ... as:` codes) when present; `mode`, `queue`, and `retries` reflect the effective async configuration.
- Every prop carries its `at:` path – the contract documents exactly which slices of the provider's document the app depends on.

## JSON Schema

`contract.to_json_schema(section: :props)` describes the **normalized extracted props** – the shape `perform` sees – with each property carrying an `x-dex-at` extension recording its payload path:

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

A schema for the provider's foreign document is deliberately **not** offered – dexkit doesn't own that schema and won't pretend to. What it does own is the normalized shape after extraction, and `x-dex-at` records how each field maps back into the document.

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

The task eager-loads first, so the registry is complete regardless of autoloading state.

`rake dex:guides` installs the LLM-optimized webhook reference as `app/webhooks/AGENTS.md` (alongside the guides for the other primitives) – so AI coding agents working in your app know the webhook DSL without leaving the repo. See [LLM Guides](/tooling/llm-guides).

## What's next

- [Typed Extraction](/webhook/props) – where the `at:` paths come from
- [Registry & Export](/tooling/registry) – the shared registry and export mechanics
- [Testing](/webhook/testing) – proving the contract holds
- [Overview](/webhook/) – the full picture
