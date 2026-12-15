---
description: "Dex::Webhook tests can check a handler with parsed data or verify a signed request using a raw fixture."
---

# Testing

Load the helpers explicitly in your test suite.

```ruby
# test/test_helper.rb
require "dex/webhook/test_helpers"

class Minitest::Test
  include Dex::Webhook::TestHelpers
end
```

## Testing a handler

Create an order with `stripe_charge_id: "ch_9"` for the first test. If the provider deduplicates deliveries, configure the [test store](#store-backed-tests) first.

```ruby
class ChargeSucceededTest < Minitest::Test
  include Dex::Webhook::TestHelpers

  testing Stripe::ChargeSucceeded

  def test_marks_order_paid
    receipt = deliver_verified(payload: {
      "id" => "evt_1", "type" => "charge.succeeded",
      "data" => { "object" => { "id" => "ch_9", "amount" => 4999 } }
    })

    assert_handled receipt
    assert Order.find_by!(stripe_charge_id: "ch_9").paid?
  end

  def test_unknown_charge_is_discarded
    receipt = deliver_verified(payload: {
      "id" => "evt_2", "type" => "charge.succeeded",
      "data" => { "object" => { "id" => "ch_missing", "amount" => 4999 } }
    })

    assert_discarded receipt, :unknown_order
  end
end
```

`testing` sets the default class. Override it with `to:` for one request. When you specify `Stripe::ChargeSucceeded`, the request still enters through `StripeWebhook` and has to match the route.

## The two delivery helpers

`deliver_verified` skips signature verification. Dex still parses the request, checks the route and delivery key, extracts props and runs the handler.

Use `deliver_webhook` to test verification too. The [Stripe recipe](/webhook/recipes/stripe) includes a signed request and tests for a changed body and an expired timestamp.

Pass either a request from `fixture_request` or keyword arguments.

| Kwarg | Content |
|---|---|
| `payload:` | a Hash, JSON-encoded for you |
| `body:` | raw body bytes (not combinable with `payload:`) |
| `headers:` | header Hash |
| `method:` | HTTP method (default `"POST"`) |
| `url:` | the request URL |
| `content_type:` | Content-Type (default `"application/json"`) |
| `to:` | webhook class, overriding `testing` |

## Raw fixtures

`fixture_request("stripe/charge_succeeded.raw")` reads the bytes in `test/fixtures/webhooks/stripe/charge_succeeded.raw`. Sign synthetic data with a test key. Reformatting JSON or adding a newline changes the signature. For a timestamped signature, freeze time at the fixture timestamp.

Start with an optional request line, then add headers, a blank line and the exact body bytes.

```text
POST /webhooks/stripe HTTP/1.1
Host: app.example.com
Stripe-Signature: t=1492774577,v1=5257a869e7ecebeda32affa62cdca3fa51cad7e77a0e56ff536d0ce8e108d8bd

{"id":"evt_1","type":"charge.succeeded","data":{"object":{"id":"ch_9","amount":4999}}}
```

You can also supply the body alone. Override `webhook_fixture_path` to use another directory.

```ruby
def webhook_fixture_path
  File.join(Dir.pwd, "spec", "fixtures", "webhooks")
end
```

## Assertions

```ruby
assert_handled receipt
assert_accepted receipt          # async: 202 after claim + snapshot + enqueue
assert_discarded receipt, :code  # code optional
assert_unmatched receipt
assert_duplicate receipt
assert_rejected receipt
assert_malformed receipt
assert_failed receipt, :code     # optional failure code
assert_unauthorized receipt
assert_oversized receipt
assert_concurrent receipt
```

Each status has an assertion. On failure, the message includes the actual status and code. For `:failed` it also includes the captured exception.

```text
Expected receipt status :handled, got :failed
Captured exception: NoMethodError: undefined method `paid!' for nil
```

## Store-backed tests

An inline webhook with `dedup false` needs no store. For a `dedup` block or `mode :async`, set `webhook_store` to a fresh in-memory store in each test.

```ruby
def setup
  @store = Dex::Webhook::Store::Memory.new
  Dex.configuration.webhook_store = @store
end

def teardown
  @store.clear!
  Dex.configuration.webhook_store = nil
end

def test_replay_is_a_duplicate
  payload = {
    "id" => "evt_9", "type" => "charge.succeeded",
    "data" => { "object" => { "id" => "ch_9", "amount" => 4999 } }
  }

  assert_handled deliver_verified(payload: payload)
  assert_duplicate deliver_verified(payload: payload)
end
```

`Dex::Webhook::Store::Memory` is thread-safe. It loses all entries on restart and cannot share claims between processes. Use the generated Active Record or Mongoid model in production and in tests that check persisted deliveries.
