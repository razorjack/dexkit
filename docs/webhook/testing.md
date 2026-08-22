---
description: "Dex::Webhook testing – deliver_verified and deliver_webhook helpers, raw fixtures for verifier tests, and receipt assertions."
---

# Testing

Webhook test helpers live in their own module – not autoloaded, so they stay out of production:

```ruby
# test/test_helper.rb
require "dex/webhook/test_helpers"

class Minitest::Test
  include Dex::Webhook::TestHelpers
end
```

## An example test class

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
    assert order.reload.paid?
  end

  def test_unknown_charge_is_discarded
    receipt = deliver_verified(payload: {
      "id" => "evt_2", "type" => "charge.succeeded",
      "data" => { "object" => { "id" => "ch_missing", "amount" => 4999 } }
    })

    assert_discarded receipt, :unknown_order
  end

  def test_signature_actually_verifies
    receipt = deliver_webhook(fixture_request("stripe/charge_succeeded.raw"))
    assert_handled receipt
  end
end
```

`testing` declares the subject class once; `to:` overrides per call. Both delivery helpers resolve the endpoint owner from a routed leaf automatically – delivering "to" `Stripe::ChargeSucceeded` enters through `StripeWebhook`'s endpoint, exactly like production.

## The two delivery helpers

**`deliver_verified(...)`** delivers as-if-already-verified. The bypass is explicit in the *name*, and it covers ONLY verification – parse, route, extract, dedup, and execution all run for real. This is the honest everyday unit-test tool: extraction and `perform` tests shouldn't have to compute real signatures. (A silent default bypass could green-light a misconfigured verifier – hence no such default exists.)

**`deliver_webhook(...)`** runs the real flow, verification included – the tool for verifier tests against raw fixtures.

Both take either a request positionally (a `fixture_request` result) or kwargs:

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

`fixture_request("stripe/charge_succeeded.raw")` reads raw bytes from `test/fixtures/webhooks/` – copy a real delivery from the provider dashboard once, replay it forever. Raw bytes are what make verifier tests possible at all: signatures are computed over the exact body bytes, and any re-serialization would break them.

The format is HTTP-message shaped – an optional request line, header lines, a blank line, then the exact body bytes:

```text
POST /webhooks/stripe HTTP/1.1
Host: app.example.com
Stripe-Signature: t=1492774577,v1=5257a869e7ecebeda32affa62cdca3fa51cad7e77a0e56ff536d0ce8e108d8bd

{"id":"evt_1","type":"charge.succeeded","data":{"object":{"id":"ch_9","amount":4999}}}
```

A file that is only body bytes (no header block) also works. Override `webhook_fixture_path` in the test class to relocate fixtures:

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
assert_failed receipt, :code     # code optional — the fail! disposition
assert_unauthorized receipt
assert_oversized receipt
assert_concurrent receipt
```

There is one assertion per receipt status.

Failure messages carry the receipt's actual status, its code, and – for `:failed` – the captured exception, so a surprising outcome explains itself:

```text
Expected receipt status :handled, got :failed
Captured exception: NoMethodError: undefined method `paid!' for nil
```

## Store-backed tests

Dedup and async behavior need a configured `webhook_store`. Without it, `dedup { }` and `mode :async` classes refuse to receive at all (that's the mount-time validation doing its job). The fastest way to get one in a unit test is the in-memory store – **unit-test dedup and async webhooks without a database**:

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

`Dex::Webhook::Store::Memory` is an instantiable, thread-safe, in-memory delivery store that satisfies the full claim protocol – the same conformance suite the ActiveRecord and Mongoid adapters pass. It is **test infrastructure, not a production store**: its state lives in one process's memory and vanishes on restart, so it offers no durability and no cross-process claims. Real deployments back the store with the generated model. For integration tests that assert on persisted rows, point `webhook_store` at that model instead.

Pure inline webhooks with `dedup false` test with zero setup.

## What's next

- [Receiving](/webhook/receiving) – the full receipt matrix behind the assertions
- [Verification](/webhook/verification) – what `deliver_webhook` exercises that `deliver_verified` skips
- [Recipes](/webhook/recipes/) – each recipe ends with a raw fixture and a verifier test
- [Overview](/webhook/) – the full picture
