---
description: Rendering Dex::Lifecycle history as an audit trail – a human-readable timeline of states, actors, and reasons from the record itself.
---

# Audit Trail

The history is self-contained – every entry carries the state, the transition, the timestamp, the metadata, and the actor. Rendering a timeline needs no joins and no extra queries:

```ruby
class Order::Timeline
  Entry = Data.define(:at, :label, :actor, :reason)

  def self.for(order)
    order.lifecycle.history.map do |entry|
      Entry.new(
        at: entry.at,
        label: entry.via || "created",
        actor: actor_label(entry.trace),
        reason: entry.meta&.fetch("reason", nil)
      )
    end
  end

  def self.actor_label(trace)
    actor = trace&.find { it["type"] == "actor" }
    return "system" unless actor

    "#{actor["actor_type"]} ##{actor["id"]}"
  end
end
```

```erb
<ul class="timeline">
  <% Order::Timeline.for(@order).each do |entry| %>
    <li>
      <time><%= entry.at.strftime("%b %-d, %H:%M") %></time>
      <strong><%= entry.label.humanize %></strong>
      by <%= entry.actor %>
      <% if entry.reason %><em>– <%= entry.reason %></em><% end %>
    </li>
  <% end %>
</ul>
```

```
Jun 9, 10:00  Created      by system
Jun 9, 10:05  Submit       by user #42
Jun 9, 11:30  Confirm      by user #7
Jun 9, 14:02  Cancel       by user #42 – customer request
```

Two declarations make the trail complete:

- `history :transitions, seed_initial: true` so the record's birth is the first entry.
- A consistent `meta:` convention – this recipe assumes `meta: { reason: "..." }` on transitions where a human gave one.

When the operation matters too ("cancelled through `Order::Refund`, not the admin panel"), pull the operation frame the same way:

```ruby
operation = entry.trace&.find { it["type"] == "operation" }
operation&.fetch("class")   # => "Order::Refund"
```

If the trail must be tamper-evident rather than merely informative, this recipe is not enough – the history is a mutable column. See the [comparison page](/lifecycle/comparison#when-statesman-wins) for when an append-only transition table is the right architecture.
