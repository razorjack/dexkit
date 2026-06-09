---
description: Dex::Lifecycle history – self-contained audit entries on the record with state, transition, timestamp, metadata, and trace snapshots.
---

# History

Declare a history column and every transition appends an entry to it:

```ruby
class Order::Lifecycle < Dex::Lifecycle
  model Order
  history :transitions
  # ...
end
```

```ruby
order.lifecycle.submit!(meta: { source: "web" })
order.lifecycle.history
# => [#<HistoryEntry state="pending" via="submit"
#       at=2026-06-09 10:05:00.123456 UTC
#       meta={"source"=>"web"} trace=[...]>]
```

## Storage format

The column holds a JSON array (`jsonb` on PostgreSQL, `json` on MySQL/SQLite, BSON `Array` on Mongoid), identical in shape on every backend:

```json
[
  { "state": "draft", "at": "2026-06-09T10:00:00.000000Z" },
  {
    "state": "pending",
    "via": "submit",
    "at": "2026-06-09T10:05:00.123456Z",
    "meta": { "source": "web" },
    "trace": [
      { "type": "actor", "actor_type": "user", "id": "42" },
      { "type": "operation", "class": "Order::Submit", "id": "op_8f3k" }
    ]
  }
]
```

| Field | Always? | Content |
|---|---|---|
| `state` | yes | state after this entry |
| `via` | on transitions | transition name; absent on the seed entry |
| `at` | yes | `Time.now.utc.iso8601(6)` – UTC, microseconds, independent of the app time zone |
| `meta` | if provided | the `meta:` hash, string keys all the way down |
| `trace` | if trace active | snapshot of `Dex::Trace.current` |

Keys – including nested meta keys and symbol values – are coerced to strings on write, so an entry read back before save is identical to one read after a JSON round-trip. `entry.meta[:reason]` is always `nil`; read with string keys.

## Reading history

`order.lifecycle.history` returns frozen `HistoryEntry` Data objects with `state`, `via`, `at` (a `Time` in UTC), `meta`, and `trace` accessors. Two instance-level helpers answer the common questions:

```ruby
order.lifecycle.history                  # all entries, chronological
order.lifecycle.last_entry_for(:pending) # most recent entry in that state
order.lifecycle.last_entry_for(:pending)&.at  # "when was it last pending?"
```

For cross-record questions ("which orders were ever cancelled by agent 7?") use the [`history_contains` scope](/lifecycle/scopes#history-contains).

## Trace snapshots

When [`Dex::Trace`](/operation/tracing) is active – a controller seeded an actor, an Operation is on the stack – the current trace is snapshotted into the entry. The history answers "who did this and through what code path" without joining any other table:

```ruby
order.lifecycle.history.each do |entry|
  actor = entry.trace&.find { |f| f["type"] == "actor" }
  puts "#{entry.at} #{entry.via || "created"} -> #{entry.state}" \
       "#{" by #{actor["actor_type"]} ##{actor["id"]}" if actor}"
end
```

When no trace is active (console, batch import), the field is simply absent. For staged transitions the snapshot is taken at stage time – the actor who staged the change is the one recorded, not whoever later triggered the save.

## The seed entry

By default a fresh record has an empty history – it was born in its initial state, no transition produced it. If you want every history to start with the record's birth:

```ruby
history :transitions, seed_initial: true
```

The seed entry (`via` is `nil`) is written by a `before_create` hook, so it rides the INSERT. Records created through `insert_all` or raw SQL skip callbacks and therefore skip the seed.

## Honest limitations

**The history is mutable.** It's a column on the row, protected by nothing but discipline – `update_column`, a console session, or a stray `record.transitions = []` can rewrite it. If your domain requires a tamper-evident, append-only audit trail, a separate transition table (statesman's model) is the better design – see the [comparison](/lifecycle/comparison).

**The history grows with the row.** Every transition appends an entry, and on PostgreSQL every UPDATE rewrites the whole row. Records with tens of transitions are a non-issue; records with thousands (a retried job flapping a state) will bloat the table. If a record class transitions at high frequency, cap the cause, or store history elsewhere.

**Concurrent appends can lose entries** on records without optimistic locking – two processes that read, modify, and write the same array can clobber each other. See [Concurrency](/lifecycle/concurrency).
