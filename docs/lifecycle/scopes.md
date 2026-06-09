---
description: Dex::Lifecycle scopes – in_state, not_in_state, and history_contains with adapter-native SQL on PostgreSQL, MySQL, SQLite, and Mongoid.
---

# Scopes

The mixin installs three scopes on the model. They're query helpers, so they live on the model class directly, and they chain with everything else:

```ruby
Order.in_state(:pending)
Order.in_state(:shipped, :delivered)
Order.not_in_state(:cancelled)

Order.history_contains(state: "pending")
Order.history_contains(via: "submit")
Order.history_contains(state: "cancelled", meta: { agent_id: 7 })

Order.in_state(:pending).history_contains(via: "submit").limit(20)
```

`in_state` / `not_in_state` are plain `WHERE state IN (...)` / `$in` queries – symbols or strings both work.

## `history_contains`

Answers set questions about the past: which records were *ever* in a state, went *through* a transition, or carry specific metadata. It accepts any subset of `state:`, `via:`, and `meta:` (anything else raises), and generates adapter-native containment:

| Backend | Query |
|---|---|
| PostgreSQL | `transitions @> '[{"state":"pending"}]'::jsonb` |
| MySQL | `JSON_CONTAINS(transitions, '{"state":"pending"}', '$')` |
| SQLite | `EXISTS (SELECT 1 FROM json_each(transitions) WHERE ...)` |
| Mongoid | `{ transitions: { "$elemMatch" => { state: "pending" } } }` |

Conditions match within a single entry: `history_contains(state: "cancelled", meta: { agent_id: 7 })` finds records with one entry that is both – not records cancelled once and touched by agent 7 some other time.

## Indexing

`in_state` wants a plain B-tree index on the state column. For `history_contains` on hot paths:

```ruby
# PostgreSQL -- GIN index covers @> containment
add_index :orders, :transitions, using: :gin, opclass: :jsonb_path_ops
```

```ruby
# Mongoid
index({ "transitions.state": 1 })
```

MySQL and SQLite scan the JSON – fine for admin screens and batch jobs, not for request-path hot loops. For an adapter-specific optimization (an indexed generated column, a hand-tuned `jsonb_path_query`), write the WHERE clause by hand; `history_contains` is the portable default.
