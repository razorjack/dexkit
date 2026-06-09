---
description: Dex::Lifecycle in Rails controllers – safe-mode transitions with pattern matching, no rescue blocks, prescriptive flash messages.
---

# Controller Pattern

Safe mode is made for controllers: the transition returns `Ok` or `Err`, the error carries a code and a human-readable message, and no rescue block is needed.

```ruby
class OrdersController < ApplicationController
  include Dex::Match

  def submit
    order = current_user.orders.find(params[:id])

    case order.lifecycle.submit(meta: { source: "web" })
    in Ok[_]
      redirect_to order, notice: "Order submitted"
    in Err(code: :no_items)
      redirect_to order, alert: "Add at least one item first"
    in Err[error]
      redirect_to order, alert: error.message
    end
  end
end
```

Match specific codes for the failures you want custom copy for, and let `error.message` cover the rest – every lifecycle error message is written to be shown to a human.

## Buttons that know their state

`available_transitions` and `can_x?` drive the UI without duplicating the rules:

```erb
<% if @order.lifecycle.can_submit? %>
  <%= button_to "Submit", submit_order_path(@order) %>
<% end %>

<% if @order.lifecycle.can_cancel? %>
  <%= button_to "Cancel", cancel_order_path(@order) %>
<% end %>
```

These evaluate guard blocks, so on index pages with many rows prefer rendering from `order.state` directly and let the controller action be the enforcement point – a user who clicks a stale button gets the prescriptive error message, which is the correct outcome.

## With the actor traced

Seed the trace once, in a `before_action`, and every transition in the request records who did it:

```ruby
class ApplicationController < ActionController::Base
  around_action :trace_actor

  private

  def trace_actor(&)
    return yield unless current_user

    Dex::Trace.start(actor: { type: "user", id: current_user.id }, &)
  end
end
```
