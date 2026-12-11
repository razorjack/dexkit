---
description: Dex::Operation authorization – the authorize DSL, identity stack, executor-owned evaluator, policy bridges, scoped references, and async identity transport.
---

# Authorization

Operations get called from more and more places: controllers with a session user, API endpoints with a key, AI agents and MCP servers with scoped grants, CLIs, jobs. Guards answer "can this run for these inputs?" – a business-feasibility question. Authorization answers a different one: "may *this caller* do this?"

dexkit does not decide what "admin" means or how your roles work. It provides the contract and the plumbing – *when* the question is asked, *what happens* on denial, and how identity crosses a queue – and wires it to a policy framework you already use (Pundit, Action Policy) or any object you write.

## Identity: who is acting

Identity is a trusted, fiber-local stack, installed with `Dex.with_actor`:

```ruby
around_action { |_, blk| Dex.with_actor(current_user, &blk) }   # a human
Dex.with_actor(current_api_key) { dispatch_request }            # an API key
Dex.with_actor(Dex.system("nightly_cleanup")) { purge_carts }   # a system actor
```

Inside the block, `Dex.principal` is the live object you passed, and `Dex.actor` is its **canonical descriptor** – a deep-frozen, JSON-safe `{ type:, id:, ... }`:

```ruby
Dex.with_actor(current_user) do
  Dex.principal   # => #<User id: 42>
  Dex.actor       # => { type: "user", id: "42" }
end
Dex.principal     # => nil, outside the block
```

`with_actor` nests – the innermost entry is the current authority. It mirrors the actor into any trace that starts inside it (see [Tracing](/operation/tracing)), and it pops on error. Passing `nil` raises.

### Deriving the descriptor

For a named class with an `id`, the descriptor is derived automatically: the type is the ActiveSupport underscore of the class path (`Billing::ApiKey` → `"billing/api_key"`), the id is stringified. Anything else – anonymous classes, objects without `id`, hash actors, blank ids – must implement `to_dex_actor`:

```ruby
class ServiceAccount
  def to_dex_actor = { type: :service, id: name, region: region }
end
```

`to_dex_actor` must return a Hash with at least a non-blank `:type`; its values are validated JSON-safe. Hash actors work directly:

```ruby
Dex.with_actor({ type: :agent, id: "bot-7", model: "sonnet" }) do
  run_agent
end
```

Extra metadata merges in but can never override the derived `:type` / `:id` (an attempt raises), and is strict-validated:

```ruby
Dex.with_actor(admin, on_behalf_of: customer.id)   # impersonation metadata
```

`Dex.system(name)` returns a ready-made hash actor `{ type: "system", id: name }`.

### Reduced identity

"JSON-safe" is not "safe to log". `extra` and `to_dex_actor` output can carry emails or tokens. Only the **reduced identity** `{ type, id }` enters `Dex::NotAuthorized`, async identity envelopes, and denial/dispatch instrumentation. The full descriptor exists only in trace history and any audit sink you configure explicitly.

Operations read identity through private `principal` / `actor` readers (both are reserved prop names):

```ruby
class Payroll::Export < Dex::Operation
  authorize { principal.clearance >= 3 }

  def perform
    actor   # => { type: "employee", id: "17" }
    Payroll.export_for(actor[:id])
  end
end
```

## Stances

Every operation has an authorization stance, read via `.authorization`:

| Stance | Meaning |
|---|---|
| `:undeclared` | No `authorize` declaration. Internal `.call` works; kiosks refuse to expose it; preflight returns false. |
| `:protected` | Declarations present; the evaluator enforces them before the pipeline runs. |
| `:open` | `authorize false` – explicitly ungated. |

Secure at the boundary, unobtrusive inside: an undeclared operation still runs when you call it directly. It is only [kiosks](/tooling/kiosk) that refuse to expose a stanceless operation.

## The `authorize` DSL

```ruby
class Order::Cancel < Dex::Operation
  prop :order, _Ref(Order, scope: :authorized)

  authorize subject: Order, to: :cancel     # targetless – gates visibility too
  authorize :order                          # record-level – OrderPolicy#cancel?

  def perform
    order.update!(status: :cancelled)
  end
end
```

| Declaration | Meaning |
|---|---|
| `authorize :order` | Record-level check on a prop. Action derived from the demodulized class name (`Order::Cancel` → `:cancel`). Skipped when the prop is `nil`. |
| `authorize :order, to: :update, with: OrderPolicy, namespace: Admin` | Explicit action (`:update?` is normalized to `:update`) and policy/namespace selection. |
| `authorize` | Targetless; `subject:` defaults to the operation class. |
| `authorize subject: Order, to: :cancel` | Targetless with an explicit policy subject. A kiosk's `visible: :authorized` consumes this form. |
| `authorize { principal.admin? }` | One unnamed block per class; must return exactly `true` / `false`. Calling `error!` / `success!` inside raises. |
| `authorize as: :staff_only do ... end` | A named block – required when a class declares more than one block. Names give blocks identity so subclasses can override them in place and `explain` can report them. |
| `authorize false` | Clears every declaration so far; stance becomes `:open`. |

Declarations are frozen, appended in order, and inherited parent-first. Same-class duplicates (same prop+action, a second unnamed block, a duplicate block name) raise; a child may redeclare a prop check or named block to override it in place. Anonymous classes have no derivable action, so protected anonymous operations must pass `to:` explicitly.

## The bridge

A bridge turns a check into a decision. Configure one globally, or override it per hierarchy:

```ruby
Dex.configure { |c| c.authorize_with = Dex::Authorize::Pundit.new }

class Admin::Operation < Dex::Operation
  authorize_with AdminBridge.new   # inherited by subclasses
end
```

A bridge implements `allowed?(check)` returning exactly `true` or `false`, and optionally `scope(request)` for scoped references and kiosk queries. The `check` is a frozen `Dex::Authorize::Check` carrying the principal, operation, kind, action, target, subject, policy, namespace, a per-evaluation `policy_context` snapshot, prop, and annotations. Bridges consume the **principal**, never audit metadata.

A non-boolean return, or any exception raised during evaluation, becomes a `Dex::Authorize::EvaluationError` – deliberately **not** a `Dex::Error` (which instance `call` would convert into a pattern-matchable `Err`) and **not** a `Dex::NotAuthorized`. Misconfiguration is an exception; denial is a denial; business errors are neither.

### Bundled adapters

`Dex::Authorize::Pundit` and `Dex::Authorize::ActionPolicy` ship with the gem (add the corresponding gem to your Gemfile). Each declares which optional check/request fields it honors and **rejects** unsupported ones rather than silently ignoring them:

| Adapter | Honors | Notes |
|---|---|---|
| `Pundit` | `with:` (explicit policy class) | No namespace or typed/named scope concept – passing `namespace:` / `scope_type:` / `scope_name:` raises. Scopes use `Policy::Scope.new(user, base).resolve`. |
| `ActionPolicy` | `with:`, `namespace:`, `scope_type:`, `scope_name:` | The principal enters the policy as the reserved `:user` context key. Native named/typed relation scopes are supported. |

Any object implementing `allowed?(check)` (and optionally `scope(request)`, `capabilities`, `reserved_context_key`) is a valid bridge; the adapters are just two of them.

### Policy context

`config.authorization_context` supplies extra context to every check, snapshotted **once per evaluation** (so every check in one operation sees the same context) and validated as a Hash:

```ruby
config.authorization_context = -> { { tenant: Current.tenant, region: Current.region } }
```

The snapshot is an immutable copy – it never freezes the objects your provider owns. Setting a key the adapter reserves for the principal (Action Policy's `:user`) raises.

## The evaluator, executor-owned

Authorization is **not** a pipeline layer. The pipeline is a user-composable continuation chain (`use MyLayer, at: :outer` legally wraps everything), so anything composed into it is not a security boundary. The `Dex::Authorize::Evaluator` runs in the executor, before the pipeline:

```
authorize evaluator  →  [ Trace → Result → Guard → Transaction → Rescue → Callback → perform ]
      (executor)                          (user-composable pipeline)
```

There is no entry to remove, reorder, shadow, or wrap; a custom layer can never precede it. The evaluator runs before guards (403 before 422) and outside any transaction. A `nil` principal is **not** a pass – the bridge or block sees `nil` and decides. Fail closed.

## `Dex::NotAuthorized`

Denial raises `Dex::NotAuthorized` from both `call` and `call!` – it never becomes an `Err`:

```ruby
Order::Cancel.call(order: 7)     # raises Dex::NotAuthorized, not an Err
```

It is a `StandardError` carrying `operation` (class-name String), `action`, `actor_descriptor` (reduced `{ type, id }`), and `target_descriptor` (class name plus an optional id – targets are never assumed to have one). `rescue_from` can never convert it (`handler_for` rejects it before ancestor matching, and declaring `rescue_from Dex::NotAuthorized` raises at declaration). Handle denial at the boundary – a controller `rescue_from`, a [kiosk](/tooling/kiosk), or a worker – not inside the operation.

## Preflight

Preflight answers "would this run?" without running it:

```ruby
Order::Cancel.authorized?(order: 7)   # stance + bridge/block result (undeclared => false)
Order::Cancel.executable?(order: 7)   # declared stance AND authorized AND guards pass
Order::Cancel.explain(order: 7)       # full introspection, incl. an :authorization section
```

`authorized?` returns `false` for `:undeclared` operations – preflight never blesses a stanceless operation, even though direct internal `.call` of one still works. `explain` reports the stance, declarations (including block names), and per-check results, sharing one instance and one evaluation with `executable?`.

Preflight evaluates the records execution would load. [Scoped references](#scoped-references) are re-resolved under the current principal, so passing an already-loaded record gives the same answer as passing its ID – an in-memory copy is never consulted. A scoped ref that doesn't resolve makes `authorized?` and `executable?` return `false`, on `:open` operations too.

## Scoped references

`_Ref(Model, scope: :authorized)` resolves an id through the principal's authorized scope instead of a global `Model.find`:

```ruby
class Invoice::Show < Dex::Operation
  prop :invoice, _Ref(Invoice, scope: :authorized, to: :show)
  def perform = invoice
end
```

Resolution intersects `bridge.scope(request)` with the model's relation, then finds the id. **Unauthorized and nonexistent ids are the identical public not-found** – both raise the internal `Dex::Authorize::ScopedRefNotFound`, so a caller can never use the ref as an existence oracle. `to:`, `with:`, `namespace:`, `scope_name:`, and `scope_type:` pass through to the scope request (adapter capability-checked).

Scoped refs are re-resolved **at call time**: the evaluator reloads by the recorded source id under the *current* principal and replaces the prop value. An instance built under actor A – possibly mutated in memory – is never the object `perform` sees under actor B. Custom coercion blocks on a scoped ref are rejected (they would bypass scoping), unsaved instances and nil ids fail prescriptively, and `scope:` is Operation-only (Event/Query props raise).

Like `ScopedRefNotFound`, a scoped-ref revocation is a denial, not a business error – `rescue_from` cannot convert it.

### Scoped refs under lock

`_Ref(Model, scope: :authorized, lock: true)` reacquires the row **under lock** inside the transaction and re-runs the record checks there:

```
evaluator → guards → transaction opens → scoped locked refs reacquired
via a fresh, intersect-scoped relation .lock.find(id), prop values replaced,
record checks re-run under the lock → callbacks → perform
```

The under-lock recheck can only tighten – it may deny after the evaluator passed, never authorize. Because the guarantee lives in the canonical `Layer::Transaction`, the executor validates it: `scope: :authorized, lock: true` requires the canonical transaction layer present and transactions enabled. `transaction false`, `pipeline.remove(:transaction)`, or a same-name replacement layer on such an operation raises at call – a security property never silently disappears.

## Async: identity across the queue

Identity crosses a queue only as lookup data in a versioned envelope, and every envelope is re-resolved on the other side. Enable transport by configuring the codec:

```ruby
config.principal_loader = ->(descriptor) {
  case descriptor[:type]
  when "user" then User.find_by(id: descriptor[:id])
  when "api_key" then ApiKey.find_by(id: descriptor[:id])
  when "system" then Dex.system(descriptor[:id])   # you decide what system claims are valid
  end
}
```

With a loader configured, `Op.async.call` attaches `identity: { v: 1, descriptor: { type:, id: } }` – reduced identity, lookup data, never claims. The worker restores trace history, resolves the principal through the loader, re-derives and verifies the descriptor, installs fresh authority, coerces params (scoped refs under that authority), and executes – where the evaluator runs again under current policy state.

- A loader `nil` return, or a re-derived-descriptor mismatch, is a **denial**.
- A loader **exception** is an infrastructure failure – retryable. Revocation and an outage are different events.
- With no loader configured, no envelope is attached; nested protected operations fail closed, and enqueuing a top-level `:protected` operation raises at enqueue.
- Denials are discarded, never retried. A ticketed async denial produces a `denied` ticket whose `outcome` / `wait` / `wait!` raise the reconstructed `Dex::NotAuthorized` (see [Async](/operation/async)).

## Wire

The raw [wire codec](/tooling/wire-format) treats denial as its own status: `Dex::Wire.execute` catches `Dex::NotAuthorized` and emits `status: "denied"` with the reduced descriptor fields; `Wire.decode` reconstructs and raises it. A [kiosk](/tooling/kiosk) is different by design – it scrubs denial into `Err(:not_authorized)`, so encoding a kiosk result yields a normal `status: "error", code: "not_authorized"`. There is no `Dex::Denied` result class.

## Testing

Install explicit principals with `Dex.with_actor`; there is no bridge-stubbing helper.

```ruby
def test_owner_may_cancel
  Dex.with_actor(users(:owner)) do
    assert_operation_authorized Order::Cancel, order: orders(:pending).id
  end
end

def test_stranger_denied
  Dex.with_actor(users(:stranger)) do
    assert_operation_denied Order::Cancel, order: orders(:pending).id
  end
end
```

`assert_operation_denied` accepts a class and props (or a block) and asserts a `Dex::NotAuthorized`; `assert_operation_authorized` asserts the operation is authorized for the current principal.
