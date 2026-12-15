---
description: "Dex::Operation checks the current principal's permissions before running guards. Configure policies, scoped references and identity in jobs."
---

# Authorization

A support agent may be allowed to cancel only orders in their own region. Declare that policy on the operation so controllers, jobs and tools all run the same check. Use a [guard](/operation/guards) for a separate rule such as whether the order has shipped.

## Identifying the caller

Set the principal with `Dex.with_actor` in the fiber handling the request.

```ruby
around_action { |_, blk| Dex.with_actor(current_user, &blk) }   # a human
Dex.with_actor(current_api_key) { dispatch_request }            # an API key
Dex.with_actor(Dex.system("nightly_cleanup")) { purge_carts }   # a system actor
```

Inside the block, `Dex.principal` is the object you supplied. `Dex.actor` is a frozen description of that object that Dex can serialize.

```ruby
Dex.with_actor(current_user) do
  Dex.principal   # => #<User id: 42>
  Dex.actor       # => { type: "user", id: "42" }
end
Dex.principal     # => nil, outside the block
```

Nested blocks use the innermost principal. Dex includes the actor in new [traces](/operation/tracing) and restores the previous identity on exit, even after an exception. Passing `nil` raises.

### Deriving the descriptor

For a named class, Dex converts the class path to snake case (`Billing::ApiKey` becomes `"billing/api_key"`) and converts the ID to a string. Define `to_dex_actor` for objects without a usable class name or ID.

```ruby
class ServiceAccount
  def to_dex_actor = { type: :service, id: name, region: region }
end
```

Return a hash with a nonblank `:type` and JSON-compatible values from `to_dex_actor`. You can also pass a hash directly.

```ruby
Dex.with_actor({ type: :agent, id: "bot-7", model: "sonnet" }) do
  run_agent
end
```

Dex checks any extra fields with `Dex::Wire::Strict`. Attempting to override the derived `type` or `id` raises an error.

```ruby
Dex.with_actor(admin, on_behalf_of: customer.id)   # impersonation metadata
```

`Dex.system(name)` returns a ready-made hash actor `{ type: "system", id: name }`.

### Reduced identity

Extra fields can contain email addresses or tokens. Dex uses only `type` and `id` in `Dex::NotAuthorized`, queued identity data and denial or dispatch notifications. A trace can still contain the full descriptor. Review those fields before logging traces.

Inside an operation, read the current identity with `principal` and `actor`. Both names are reserved.

```ruby
class Payroll::Export < Dex::Operation
  authorize { principal.clearance >= 3 }

  def perform
    actor   # => { type: "employee", id: "17" }
    Payroll.export_for(actor[:id])
  end
end
```

## Authorization settings {#stances}

Call `.authorization` to inspect the effective setting.

| Setting | Meaning |
|---|---|
| `:undeclared` | Direct calls run. A kiosk rejects the operation and `authorized?` returns false. |
| `:protected` | Dex evaluates the declared checks before running the pipeline. |
| `:open` | `authorize false` explicitly allows calls without a policy check. |

## The `authorize` DSL

```ruby
class Order::Cancel < Dex::Operation
  prop :order, _Ref(Order, scope: :authorized)

  authorize subject: Order, to: :cancel     # class check for visibility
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
| `authorize` | Checks the operation class by default. |
| `authorize subject: Order, to: :cancel` | Checks a subject without loading a record. A kiosk can use this for `visible: :authorized`. |
| `authorize { principal&.admin? == true }` | One unnamed block per class; must return exactly `true` / `false`. Calling `error!` / `success!` inside raises. |
| `authorize as: :staff_only do ... end` | A named block – required when a class declares more than one block. Names give blocks identity so subclasses can override them in place and `explain` can report them. |
| `authorize false` | Clears inherited and earlier checks and sets `:open`. |

Dex freezes declarations and evaluates inherited checks first. A subclass can replace a prop check or a named block in place. Repeating a prop and action, a block name or an unnamed block in one class raises. Protected anonymous classes must specify `to:` because Dex cannot derive an action from the class name.

## The bridge

A bridge adapts the check to your policy framework. Configure it for the application or override it on a base operation.

```ruby
Dex.configure { |c| c.authorize_with = Dex::Authorize::Pundit.new }

class Admin::Operation < Dex::Operation
  authorize_with AdminBridge.new   # inherited by subclasses
end
```

Implement `allowed?(check)` and return `true` or `false`. Implement `scope(request)` to support scoped references and kiosk queries. The frozen `Dex::Authorize::Check` includes the principal, operation, kind, action, target, subject, policy, namespace, policy context, prop and annotations. Use the principal to evaluate the policy.

Returning `false` denies the request. Returning a non-boolean or raising during evaluation produces `Dex::Authorize::EvaluationError`. This lets callers distinguish a broken policy from a refusal and from a business error.

### Bundled adapters

Dex includes adapters for Pundit and Action Policy. Add the policy gem you use to your Gemfile. Each adapter rejects options it doesn't support.

| Adapter | Honors | Notes |
|---|---|---|
| `Pundit` | `with:` (explicit policy class) | No namespace or typed/named scope concept – passing `namespace:` / `scope_type:` / `scope_name:` raises. Scopes use `Policy::Scope.new(user, base).resolve`. |
| `ActionPolicy` | `with:`, `namespace:`, `scope_type:`, `scope_name:` | The principal enters the policy as the reserved `:user` context key. Native named/typed relation scopes are supported. |

Custom bridges can also declare `capabilities` and `reserved_context_key`.

### Policy context

The function in `config.authorization_context` must return a hash. Dex takes one snapshot per evaluation so all checks see the same context.

```ruby
config.authorization_context = -> { { tenant: Current.tenant, region: Current.region } }
```

Dex copies and freezes the hash, array and string values. Other objects remain shared. Keys reserved for the principal, such as Action Policy's `:user`, raise an error.

## When checks run

Dex checks permission before entering the operation pipeline. Even a custom layer added with `at: :outer` runs after authorization.

```
authorize evaluator  →  [ Trace → Result → Guard → Transaction → Rescue → Callback → perform ]
      (executor)                          (user-composable pipeline)
```

If no principal is set, the policy receives `nil`. Decide explicitly whether anonymous callers may proceed.

## `Dex::NotAuthorized`

Both `call` and `call!` raise `Dex::NotAuthorized` on denial.

```ruby
Order::Cancel.call(order: 7)     # raises Dex::NotAuthorized, not an Err
```

The exception includes `operation` (class name), `action`, `actor_descriptor` (type and ID) and `target_descriptor` (class name and optional ID). The operation's `rescue_from` cannot convert it to a business error. Handle it in the controller, [kiosk](/tooling/kiosk) or worker.

## Preflight

Check whether the current principal can run the operation without calling `perform`.

```ruby
Order::Cancel.authorized?(order: 7)   # permission checks
Order::Cancel.executable?(order: 7)   # permissions and guards
Order::Cancel.explain(order: 7)       # full introspection, incl. an :authorization section
```

`authorized?` returns false for undeclared operations, even though a direct call can run. [`explain`](/operation/explain) includes declarations and individual check results.

These checks resolve [scoped references](#scoped-references) again under the current principal, even if you supply a loaded record. If the record is unavailable, `authorized?` and `executable?` return false, including for open operations.

## Scoped references

Use `_Ref(Model, scope: :authorized)` to look up IDs through the current principal's scope.

```ruby
class Invoice::Show < Dex::Operation
  prop :invoice, _Ref(Invoice, scope: :authorized, to: :show)
  def perform = invoice
end
```

Dex finds the ID in the intersection of the model relation and `bridge.scope(request)`. Missing and inaccessible records both raise `Dex::Authorize::ScopedRefNotFound`. The operation's `rescue_from` cannot convert that failure. Dex checks adapter support for `to:`, `with:`, `namespace:`, `scope_name:` and `scope_type:`.

At call time, Dex reloads the record by its original ID under the current principal. Unsaved changes to an earlier instance don't carry over. A scoped reference requires a saved record with an ID and disallows custom coercion. Only operations support `scope:` on `_Ref`.

### Scoped refs under lock

With `_Ref(Model, scope: :authorized, lock: true)`, Dex locks the row in the transaction and repeats the record checks.

```
evaluator → guards → transaction opens → scoped locked refs reacquired
via a fresh, intersect-scoped relation .lock.find(id), prop values replaced,
record checks re-run under the lock → callbacks → perform
```

A check under lock can still deny an operation that passed the earlier checks. This requires the built-in transaction layer. Disabling transactions, removing that layer or replacing it with another layer under the same name causes the call to raise.

## Identity in background jobs

Configure a loader so the worker can find the current principal from the queued type and ID.

```ruby
config.principal_loader = ->(descriptor) {
  case descriptor[:type]
  when "user" then User.find_by(id: descriptor[:id])
  when "api_key" then ApiKey.find_by(id: descriptor[:id])
  when "system" then Dex.system(descriptor[:id])   # you decide what system claims are valid
  end
}
```

Dex sends `identity: { v: 1, descriptor: { type:, id: } }`. The worker restores trace history, loads the principal, checks that the descriptor matches and resolves scoped inputs under that identity. It evaluates the current policies when it runs the operation.

- If the loader returns `nil` or the descriptor differs, Dex denies the call. A loader exception can trigger a retry.

- Without a loader, Dex omits identity from the job. Enqueueing a protected operation directly raises. Don't assume a nested operation has the original caller's identity.

- Dex discards denied jobs without retrying. For a [stored ticket](/operation/async), `outcome`, `wait` and `wait!` raise the reconstructed `Dex::NotAuthorized`.

## Wire

[`Dex::Wire.execute`](/tooling/wire-format) encodes denial with `status: "denied"` and reduced descriptors. `Wire.decode` raises the reconstructed exception. A [kiosk](/tooling/kiosk) returns `Err(:not_authorized)`, which encodes as `status: "error", code: "not_authorized"`.

## Testing

Set the principal in each test with `Dex.with_actor`.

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

`assert_operation_denied` accepts a class and props or a block. It checks for `Dex::NotAuthorized`. Use `assert_operation_authorized` to check that the policy allows a call.
