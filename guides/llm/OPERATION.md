# Dex::Operation

Use an operation for one business action. Declare its inputs and errors on the class and implement the action in `perform`. See the [operation guide](https://dex.razorjack.net/operation/) for examples and `bin/rails dex:guides` for the installed references.

## Creating a user

```ruby
class CreateUser < Dex::Operation
  prop :email, String
  prop :name, String
  prop? :role, _Union("admin", "member"), default: "member"

  success _Ref(User)
  error :email_taken, :invalid_email

  def perform
    error!(:invalid_email) unless email.include?("@")
    error!(:email_taken) if User.exists?(email: email)

    user = User.create!(email: email, name: name, role: role)

    after_commit { WelcomeMailer.with(user: user).deliver_later }

    user
  end
end
```

**Calling:**

```ruby
CreateUser.new(email: "a@b.com", name: "Alice").call         # Ok/Err
CreateUser.new(email: "a@b.com", name: "Alice").call!        # raw value or raises Dex::Error
CreateUser.new(email: "a@b.com", name: "Alice").async.call   # background job → Ticket
CreateUser.call(email: "a@b.com", name: "Alice")             # shortcut for .new(...).call
CreateUser.call!(email: "a@b.com", name: "Alice")            # shortcut for .new(...).call!
```

`call` returns an `Ok` or `Err`. Inspect the result, especially in jobs where ignoring an error can mark the job successful. Use `call!` for the value or a raised `Dex::Error`. Other exceptions propagate from either method. Build an instance first if you need `meta` or `async`.

---

## App Base Class

Use an application base class for settings shared by several operations.

```ruby
# app/operations/operation.rb
class Operation < Dex::Operation
  # shared callbacks, guards, layers
end

# app/operations/order/place.rb
class Order::Place < Operation
  # ...
end
```

If `Operation` is already defined, use a name such as `ApplicationOperation`.

Custom layers live in `app/lib/layers/` under the `Layers::*` namespace – see the Pipeline section.

---

## Properties

Define typed inputs with `prop` (required) and `prop?` (optional – nilable, defaults to `nil`). Access directly as reader methods (`name`, `user`). Invalid values raise `Literal::TypeError`. The type argument is validated at declaration: a literal value (`prop :age, 123`) or a missing type (`prop :age, nil`) raises `ArgumentError` – a type must implement `===` (Class, Literal type, Range, Regexp, ...), not be a value.

Reserved names: `call`, `call!`, `perform`, `async`, `meta`, `initialize`, `props_to_h`, `after_commit`, `principal` and `actor`.

`reader: :private` (or `:protected`) hides the reader from callers; Dex still reads the prop through it (an override applies) in `props_to_h`/async, `explain`, record authorization, and locked refs. `reader: false` props are read from the instance variable.

### Literal Types Cheatsheet

Types use `===` for validation. All constructors available in the operation class body:

| Constructor | Description | Example |
|-------------|-------------|---------|
| Plain class | Matches with `===` | `String`, `Integer`, `Float`, `Hash`, `Array` |
| `_Integer(range)` | Constrained integer | `_Integer(1..)`, `_Integer(0..100)` |
| `_String(constraints)` | Constrained string | `_String(length: 1..500)` |
| `_Array(type)` | Typed array | `_Array(Integer)`, `_Array(String)` |
| `_Union(*values)` | Enum of values | `_Union("USD", "EUR", "GBP")` |
| `_Nilable(type)` | Nilable wrapper | `_Nilable(String)` |
| `_Ref(Model)` | Model reference | `_Ref(User)`, `_Ref(Account, lock: true)` |

```ruby
prop :name, String                       # any String
prop :count, Integer                      # any Integer
prop :amount, Float                        # any Float
prop :amount, BigDecimal                   # any BigDecimal
prop :data, Hash                         # any Hash
prop :items, Array                        # any Array
prop :active, _Boolean                     # true or false
prop :role, Symbol                       # any Symbol
prop :count, _Integer(1..)                # Integer >= 1
prop :count, _Integer(0..100)             # Integer 0–100
prop :name, _String(length: 1..255)      # String with length constraint
prop :score, _Float(0.0..1.0)             # Float in range
prop :tags, _Array(String)               # Array of Strings
prop :ids, _Array(Integer)              # Array of Integers
prop :matrix, _Array(_Array(Integer))      # nested typed arrays
prop :currency, _Union("USD", "EUR", "GBP")  # enum of values
prop :id, _Union(String, Integer)      # union of types
prop :label, _Nilable(String)             # String or nil
prop :meta, _Hash(Symbol, String)        # Hash with typed keys+values
prop :pair, _Tuple(String, Integer)      # fixed-size typed array
prop :name, _Frozen(String)              # must be frozen
prop :handler, _Callable                    # anything responding to .call
prop :handler, _Interface(:call, :arity)    # responds to listed methods
prop :user, _Ref(User)                   # Dex-specific: model by instance or ID
prop :account, _Ref(Account, lock: true)    # Dex-specific: with row lock
prop :title, String, default: "Untitled"  # default value
prop? :note, String                       # optional (nilable, default: nil)
```

### _Ref(Model)

Pass an instance or ID. Dex converts IDs with `Model.find` for ordinary references. You can wrap a reference in `_Nilable` or `_Array`, including `_Nilable(_Array(_Ref(M)))` and `_Array(_Nilable(_Ref(M)))`. Other nesting raises `ArgumentError` at declaration.

For an Active Record operation, `lock: true` calls `lock!` inside the transaction before `perform`, including on loaded records. It reloads records in prop declaration order. Recheck mutable conditions under the lock. Disabling the transaction raises at call time. Mongoid models, functions, events and queries reject this option at declaration.

Jobs serialize references by ID using `id.as_json`. The schema describes IDs as strings to accommodate integer keys, UUIDs and BSON IDs.

Outside the class body (e.g., in tests), use `Dex::RefType.new(Model)` instead of `_Ref(Model)`.

---

## Contract

Optional declarations documenting intent and catching mistakes at runtime.

**`success(type)`** accepts a type like `prop`. Literal values such as `nil`, `false` or `123` raise at declaration. A return value outside the type raises `ArgumentError` after the transaction commits, so a mismatch does not roll back completed work. Declare `success _Nilable(User)` to allow a `nil` result.

```ruby
success _Ref(User)             # perform must return a User
success _Nilable(_Ref(User))   # perform may return a User or nil
```

**`error(*codes)`** – restricts which codes `error!` accepts (raises `ArgumentError` on undeclared):

```ruby
error :email_taken, :invalid_email
error :not_found, "No such order"   # optional default message
```

A trailing String supplies the default message for exactly one code. `error :a, :b, "msg"` raises. Codes and messages are inherited. Guards declare their codes automatically. With no declared codes, `error!` accepts any Symbol.

The same check applies to a `Dex::Error` that escapes `perform` another way (a nested `call!`, a direct `raise`): with declared codes, an undeclared escaping code raises `ArgumentError` from both `call` and `call!` instead of becoming an `Err`. `rescue_from` codes count as declared. Declare the inner code, or `rescue Dex::Error` and call `error!` with your own.

- `error!(code)` uses the explicit call-site message, then the nearest `error code, "msg"`, then the effective guard's message, then `code.to_s`.
- A failing guard uses its own message, then the declared message, then the code in `callable`, `explain` and `call`. A replacement guard without a message discards the parent guard's text.
- `rescue_from message:` applies only to converted exceptions and defaults to the exception's message.

**Introspection:** `MyOp.contract` returns a frozen `Data` with `params`, `success`, `errors`, `guards` fields. Supports pattern matching and `to_h`.

---

## Ambient Context

Use `context` to fill in omitted arguments from `Dex.context`. Explicit arguments take precedence.

```ruby
class Order::Place < Dex::Operation
  prop :product, _Ref(Product)
  prop :customer, _Ref(Customer)
  prop :locale, Symbol

  context customer: :current_customer   # prop :customer ← Dex.context[:current_customer]
  context :locale                       # shorthand: prop :locale ← Dex.context[:locale]
end
```

**Setting context** (controller, middleware):

```ruby
Dex.with_context(current_customer: customer, locale: I18n.locale) do
  Order::Place.new(product: product).call   # customer + locale auto-filled
end
```

**Resolution order:** explicit kwarg → ambient context → prop default → TypeError (if required).

**In tests** – just pass everything explicitly. No `Dex.with_context` needed:

```ruby
Order::Place.new(product: product, customer: customer, locale: :en).call
```

**Nesting** supported – inner blocks merge with outer, restore on exit. Nested operations inherit the same ambient context.

**Context snapshots** are read-only. `with_context` copies and freezes hashes, arrays and strings. `HashWithIndifferentAccess` keeps its class. Copy the values you need to change, including values injected into props. Models and other objects stay shared and unfrozen.

**Works with guards** – context-mapped props are available in guard blocks and `callable?`:

```ruby
Dex.with_context(current_customer: customer) do
  Order::Place.callable?(product: product)
end
```

If the context omits an optional prop, the prop keeps its default.

**Introspection:** `MyOp.context_mappings` returns `{ customer: :current_customer, locale: :locale }`.

**DSL validation:** `context user: :current_user` raises `ArgumentError` if no `prop :user` has been declared. Context declarations must come after the props they reference.

---

## Guards

A truthy guard result stops the operation. Name the guard after the failure. It also declares the corresponding error code.

```ruby
class Order::Cancel < Dex::Operation
  prop :order, _Ref(Order)
  guard :already_shipped, "The order has shipped" do
    order.shipped?
  end

  def perform
    order.update!(status: "cancelled")
    order
  end
end

Order::Cancel.callable?(order: order)
Order::Cancel.callable?(:already_shipped, order: order)
result = Order::Cancel.callable(order: order)
result.details if result.err?
```

Dex runs independent guards in declaration order before opening the transaction. A matching `rescue_from` can convert a guard exception. A failed prerequisite skips the dependent guard (`requires: :earlier_guard`). Asking `callable?` about a skipped guard returns false.

`callable` returns `Ok` or an `Err` with the first code and all failures in `details`. Neither method checks permission or calls `perform`. Guards and prop resolution can read the database. Use `executable?` to include permission checks.

**Contract:** `contract.guards` returns guard metadata. `contract.errors` includes guard codes.

Inherited guards run first. A subclass can replace a guard at its existing position. Use a symbol code, a block and only earlier guards in `requires:`. Duplicate declarations in one class raise `ArgumentError`.

---

## Authorization

Who may run the operation. Enforced by the executor before the pipeline – no custom layer (even `at: :outer`) can precede, wrap, or swallow the checkpoint.

```ruby
class Order::Cancel < Dex::Operation
  prop :order, _Ref(Order, scope: :authorized)

  authorize :order, to: :cancel

  def perform = order.cancel!
end

Dex.with_actor(current_user) do
  Order::Cancel.call(order: 42)
end
```

Use `Dex.with_actor(principal)` to set identity for the current fiber. `Dex.principal` returns the object, and `Dex.actor` returns the frozen descriptor. Private operation readers have the same names. Both names are reserved. With no principal, the policy receives `nil`.

**DSL forms** (declaration-time validated):

```ruby
authorize :order                        # record check on a prop; action derived from class name
authorize :order, to: :cancel           # explicit action
authorize                               # targetless; subject = the operation class
authorize subject: Order, to: :cancel   # targetless, explicit subject
authorize { principal&.admin? == true }         # inline block – must return exactly true/false
authorize(as: :staff_only) { principal&.staff? == true }      # named block (one unnamed block max per class)
authorize false                         # clear everything so far → stance :open
authorize :order, to: :cancel, with: OrderPolicy, namespace: Admin  # bridge options
```

`Op.authorization` returns `:undeclared` by default. Direct calls can run, but `authorized?` returns false and kiosks reject the class. Declaring checks gives `:protected`. `authorize false` clears the checks and gives `:open`.

Configure `Dex.configure { |c| c.authorize_with = Dex::Authorize::Pundit.new }`, use `Dex::Authorize::ActionPolicy` or implement `allowed?(check)`. A bridge can also implement `scope(request)`. Override it per class with `authorize_with`. Policy context comes from `config.authorization_context` once per evaluation. A policy exception or a non-boolean answer raises `Dex::Authorize::EvaluationError`.

Both call methods raise `Dex::NotAuthorized` on denial before the pipeline starts. Handle it outside the operation. It includes `operation`, `action`, `actor_descriptor` and `target_descriptor`. An operation's `rescue_from` cannot intercept it.

`_Ref(Order, scope: :authorized)` looks up the original ID again under the current principal when execution starts. Missing and inaccessible records give the same failure. Use a saved record or ID without a custom coercion block. With `lock: true` Dex reacquires the record through the authorized scope and repeats record checks under lock. This requires the built-in transaction layer.

Protected async calls require `config.principal_loader`. Dex checks permission before enqueue. The worker uses the queued type and ID to reload the principal and checks permission again. A missing principal or descriptor mismatch denies the job. A loader exception can trigger a retry.

**Preflight:**

```ruby
Order::Cancel.authorized?(order: 42)   # authorization only; :undeclared → false, :open → true
Order::Cancel.executable?(order: 42)   # stance + authorization + guards, one instance
```

Preflight (`authorized?`, `executable?`, `explain`) re-resolves scoped refs under the current principal, like execution: a loaded record and its ID give the same answer, and an unresolvable scoped ref means `false` for every stance (including `:open`).

`explain` output includes `info[:authorization]` (`stance:`, `declarations:`, `checks:`, `authorized:`) and `info[:executable]`.

**Testing:**

```ruby
error = assert_operation_denied(Order::Cancel, order: 42)   # returns the Dex::NotAuthorized
assert_operation_denied { Order::Cancel.call!(order: 42) }  # block form
assert_operation_authorized(Order::Cancel, order: 42)       # uses authorized?
```

**Annotations** – `annotate audience: "agents"` declares JSON-safe class metadata (inherited-merged, deep-frozen); it flows into every `check.annotations` and `contract.annotations`.

---

## Explain

`explain` returns the resolved inputs, authorization decisions, guard results and active layer settings. It skips `perform` but runs your policy, guard and inspection code. Treat the returned values as application data.

```ruby
info = Order::Place.explain(product: product, customer: customer, quantity: 2)
```

The report is a frozen hash. This example shows selected fields.

```ruby
info = Order::Place.explain(product: product, customer: customer, quantity: 2)
# => {
#   operation: "Order::Place",
#   props: { product: #<Product>, customer: #<Customer>, quantity: 2 },
#   context: {
#     resolved: { customer: #<Customer> },
#     mappings: { customer: :current_customer },
#     source: { customer: :ambient }   # :ambient, :explicit, or :default
#   },
#   guards: {
#     passed: true,
#     results: [{ name: :out_of_stock, passed: true }, ...]
#   },
#   transaction: { enabled: true },
#   rescue_from: { "Stripe::CardError" => :card_declined },
#   callbacks: { before: 1, after: 2, around: 0 },
#   pipeline: [:trace, :result, :guard, :transaction, :rescue, :callback],
#   callable: true
# }
```

- Invalid props (`Literal::TypeError`, `ArgumentError`) return a partial result with `info[:error]` – class-level info still available, instance-dependent sections degrade to empty/nil. Context source uses `:missing` for props without defaults. Other errors propagate normally
- `info[:callable]` reports guard success. `info[:executable]` also requires a declared permission setting and successful authorization.
- Guard results include `message:` on failures and `skipped: true` when a guard was skipped via `requires:` dependency
- Custom layers can contribute via `explain(ctx)` method – returns a hash that appears in explain output under the layer's pipeline name

---

## Flow Control

`error!` and `success!` can stop execution from helper methods as well as `perform`.

**`error!(code, message = nil, details: nil)`** – halt with failure, roll back transaction, raise `Dex::Error`:

```ruby
error!(:not_found, "User not found")
error!(:validation_failed, details: { field: "email" })
```

**`success!(value = nil, **attrs)`** – halt with success, commit transaction:

```ruby
success!(user)                      # return value early
success!(name: "John", age: 30)    # kwargs become Hash
```

`Dex::Error` has a symbol `code`, a string `message` and optional `details`. Message precedence is explicit text, the nearest declared message, the current guard message, then the code as a string.

```ruby
begin
  CreateUser.new(email: "bad", name: "A").call!
rescue Dex::Error => e
  case e
  in { code: :not_found } then handle_not_found
  in { code: :validation_failed, details: { field: } } then handle_field(field)
  end
end
```

---

## Ok/Err Results

`.call` returns `Ok` on success, `Err` on `Dex::Error`. Non-Dex exceptions propagate in both `.call` and `.call!`.

```ruby
result = CreateUser.new(email: "a@b.com", name: "Alice").call

# Ok
result.ok?     # => true
result.value   # => User instance
result.error   # => nil (symmetric with Err#error)

# Err
result.error?  # => true
result.error   # => the Dex::Error
result.code    # => :email_taken
result.message # => "email_taken"
result.details # => nil or Hash
result.value!  # re-raises Dex::Error
```

Both `Ok` and `Err` respond to `error`, so `result.error&.code` works on either branch.

**Pattern matching:**

```ruby
case CreateUser.new(email: "a@b.com", name: "Alice").call
in Dex::Ok(name:) then puts "Created #{name}"
in Dex::Err(code: :email_taken) then puts "Already exists"
in Dex::Err(code:, message:) then puts "#{code}: #{message}"
end
```

`Ok`/`Err` are available inside operations without prefix. In other contexts (controllers, POROs), use `Dex::Ok`/`Dex::Err` or `include Dex::Match`.

**Deconstruct forms:**
- Hash: `in Dex::Ok(key:)` – destructures value's keys. `in Dex::Err(code:, message:)` – named error fields.
- Array: `in Dex::Ok[value]` – binds entire value. `in Dex::Err[error]` – binds the `Dex::Error` instance.

**Exhaustive matching:** `case/in` raises `NoMatchingPatternError` when no branch matches. `Ok`/`Err` include rich `inspect` showing the source class, error code, message, and all declared error codes – making unhandled errors immediately actionable. Works automatically, no opt-in needed.

---

## Rescue Mapping

Use `rescue_from` to convert specific exceptions to named business errors.

```ruby
class ChargeCard < Dex::Operation
  rescue_from Stripe::CardError, as: :card_declined
  rescue_from Stripe::RateLimitError, as: :rate_limited
  rescue_from Net::OpenTimeout, Net::ReadTimeout, as: :timeout
  rescue_from Stripe::APIError, as: :provider_error, message: "Stripe is down"

  def perform
    Stripe::Charge.create(amount: amount, source: token)
  end
end
```

- `as:` (required): error code Symbol. `message:` (optional): overrides exception message
- Only `StandardError` descendants can be registered – the layer rescues `StandardError`, so non-`StandardError` classes (signals, exits) are unrescuable and raise `ArgumentError` at declaration. `Dex::Error` (and subclasses) also raise: business errors are already results, use `error`/`error!`
- Original exception preserved in `err.details[:original]`
- Subclass exceptions match parent handlers; the most specific matching handler wins regardless of declaration order. Re-declaring the same exception class overrides the earlier handler
- Converted errors trigger transaction rollback and become `Err` in `call` (consistent with `error!`)

---

## Callbacks

```ruby
class ProcessOrder < Dex::Operation
  before :validate_stock            # symbol → instance method
  before -> { log("starting") }     # lambda (instance_exec'd)
  after :send_confirmation         # runs after successful perform
  around :with_timing               # wraps everything, must yield

  def validate_stock
    error!(:out_of_stock) unless in_stock?
  end

  def with_timing
    start = Time.now
    result = yield
    puts Time.now - start
    result
  end
end
```

- **Order:** `around` wraps → `before` → `perform` → `after`
- Each declaration takes exactly one of a Symbol, a Proc, or a block; a Symbol/Proc plus a block raises
- `around` with proc/lambda: receives continuation arg, call `cont.call`
- `around` return value is ignored – the operation always returns `perform`'s result. Not yielding skips `perform` (operation returns nil)
- `before` calling `error!` stops everything; `after` skipped on error
- Callbacks run **inside** the transaction – errors trigger rollback
- Inheritance: parent callbacks run first, then child

---

## Transactions

Operations run inside database transactions when Dex has an active transaction adapter. ActiveRecord is auto-detected. In Mongoid-only apps, no adapter is active, so transactions are automatically disabled – but `after_commit` still works (callbacks fire immediately after success). If you need Mongoid transactions, use `Mongoid.transaction` directly inside `perform`.

```ruby
transaction false        # disable
transaction :active_record  # explicit adapter
```

Child classes can re-enable: `transaction true`. Passing the adapter twice (`transaction :active_record, adapter: ...`), `adapter:` with `transaction false`, or a non-Symbol/String adapter raises.

### after_commit

Register blocks to run after the transaction commits. Use for side effects that should only happen on success (emails, webhooks, cache invalidation):

```ruby
def perform
  user = User.create!(name: name, email: email)
  after_commit { WelcomeMailer.with(user: user).deliver_later }
  after_commit { Analytics.track(:user_created, user_id: user.id) }
  user
end
```

Callbacks are always deferred – they run after the outermost operation boundary succeeds:

- **Transactional operations:** deferred until the DB transaction commits.
- **Non-transactional operations (including Mongoid-only):** queued in memory, flushed after the operation pipeline completes successfully.
- **Non-transactional op inside an ambient transaction:** even a `transaction false` op defers to the outermost real commit (Rails 7.2+, adapter present) and drops its callbacks on rollback – it tracks the real transaction boundary, not the op's setting. On older Rails with no ambient transaction, it flushes at pipeline end.
- **Nested operations:** callbacks queue up and flush once at the outermost successful boundary.
- **On error (`error!` or exception):** queued callbacks are discarded.
- **A raising callback doesn't stop the rest:** every queued callback runs; the first exception is re-raised after all have run, extra failures are logged via `Dex.warn`. Calling `error!`/`success!` inside an after_commit callback raises `ArgumentError` (the transaction already committed).

Multiple blocks run in registration order.

**ActiveRecord:** requires Rails 7.2+ (`after_all_transactions_commit`).

---

## Runtime Metadata

Use `meta` for values that a layer needs from the caller, such as a request ID.

```ruby
op = CreateUser.new(email: "a@b.com", name: "Alice")
op.meta(request_id: "req_abc", ip: "1.2.3.4")
op.call
```

`meta` with no arguments returns the live meta hash, so `perform` can read it (`meta[:request_id]`) and mutate it (`meta[:key] = v`). Meta persists across calls on the same instance – it is not consumed by `call`. Layers see `ctx.meta`, a frozen deep-copied snapshot taken at call start, so mutations during `perform` don't reach layers mid-flight.

Metadata is distinct from props – it carries operational context (request IDs, IP addresses, feature flags) that should not be part of the operation's typed contract.

---

## Props Serialization

`props_to_h` returns a JSON-safe hash of the operation's props. Useful for logging, auditing, or custom persistence:

```ruby
op = CreateUser.new(email: "a@b.com", name: "Alice")
op.props_to_h  # => { "email" => "a@b.com", "name" => "Alice", "role" => "member" }
```

`_Ref` props serialize to their ID. Dates, times, and symbols are coerced to JSON-safe representations.

---

## Async Execution

Enqueue as background jobs (requires ActiveJob):

```ruby
ticket = CreateUser.new(email: "a@b.com", name: "Alice").async.call
ticket = CreateUser.new(email: "a@b.com", name: "Alice").async(queue: "urgent").call
ticket = CreateUser.new(email: "a@b.com", name: "Alice").async(in: 5.minutes).call
ticket = CreateUser.new(email: "a@b.com", name: "Alice").async(at: 1.hour.from_now).call
```

Class-level defaults: `async queue: "mailers"`. Runtime options override. `queue:` is a non-blank Symbol/String, `in:` a non-negative number of seconds or `ActiveSupport::Duration`, `at:` a `Time`/`DateTime`/`TimeWithZone`; `nil` clears a default. Invalid values and merged `in:`+`at:` conflicts raise `ArgumentError` before the class settings change.

Dex converts dates, times, decimals, symbols and references for the job (`Symbol`, `Date`, `Time`, `DateTime`, `BigDecimal`, `_Ref`, and `_Array`/`_Nilable` of those). Every other prop type (`Hash`, bare `Array`, `_Hash`, `_Union`, ...) reaches the worker exactly as JSON parses it, so its value must already be JSON data with String keys and no Symbols. `async.call` checks each value before enqueueing and raises `ArgumentError` naming the prop and path – a bare `Array` of models or a Symbol-keyed Hash would otherwise arrive changed. It also rejects a `DateTime` in a `Date` prop, a `_Ref` record without an ID, and a value that the prop's coercion block would change when the worker runs it again (blocks must be idempotent). Times keep nanoseconds and `BigDecimal` keeps `Infinity`. `Dex::Wire::Strict` also checks the metadata. The worker runs the job's `class_name` only when it names a `Dex::Operation` subclass; any other constant raises `ArgumentError`.

**Retries.** `error!` business errors and denials end the job: Dex discards them instead of letting the backend retry. Other exceptions propagate to the backend unless the class declares `retries count, wait:` (same DSL as event handlers; `wait:` is seconds or `->(attempt) { ... }`, default `2**(attempt - 1)`). Dex then re-enqueues on the same queue, emits `:operation_retrying` (`class:`, `execution_id:`, `attempt_number:`, `delay:`, `error:`), and raises to the backend after the last retry. A ticket returns to `pending` during a retry and becomes `failed` after the last one.

```ruby
class Order::SyncToErp < Dex::Operation
  retries 5, wait: ->(attempt) { 2**attempt }
end
```

### Ticket

After a successful enqueue, `async.call` returns a `Dex::Operation::Ticket` with `job` and an optional `record`. If Active Job reports failure, Dex removes the pending record and raises `ActiveJob::EnqueueError`.

When `ticket_class` is configured, Dex creates a ticket record in the database and uses `TicketJob` to track execution status. Without `ticket_class`, Dex uses `DirectJob` – params are serialized directly into the job payload.

```ruby
ticket.id              # record PK (record.id – integer, UUID, etc.)
ticket.execution_id    # the "op_..." string (record.execution_id)
ticket.operation_name  # operation class name
ticket.status          # pending, running, completed, error, failed or denied
ticket.recorded?       # true if ticket_class was configured
ticket.pending?        # status predicates
ticket.terminal?       # completed?, error?, failed? or denied?
ticket.reload          # calls record.reload, returns self
ticket.to_param        # record.to_param (Rails path helpers)
ticket.as_json         # { "id": ..., "execution_id": ..., "name": ...,
                       #   "status": ..., "result"?: ..., "error"?: ... }
```

`Ticket.from_record(record)` constructs from any ticket record (for polling endpoints/dashboards).

Record-dependent methods raise `ArgumentError` when `record` is nil (direct strategy without `ticket_class`).

### Outcome Reconstruction

`ticket.outcome` reads the current record without reloading it.

- `completed` → `Ok(result)` with deep-symbolized keys
- `error` → `Err(Dex::Error)` with symbolized code/details
- `failed`/`pending`/`running` → `nil`

- `denied` raises the reconstructed `Dex::NotAuthorized`

Use `reload` for fresh data. `as_json` omits exception details for failures and denials.

### wait / wait!

Both wait methods poll the stored ticket and block the caller. A denied job raises `Dex::NotAuthorized`. A failed job raises `Dex::OperationFailed`.

```ruby
# Ok/Err/nil
case ticket.wait(3.seconds)
in Dex::Ok(url:)
  redirect_to url
in Dex::Err(code:, message:)
  flash[:error] = message
  redirect_to fallback_path
else
  redirect_to pending_path(ticket)
end

# Strict mode (value or exception)
result = ticket.wait!(3.seconds)
redirect_to result[:url]
```

| | Success | Business Error | Infra Crash | Timeout |
|---|---|---|---|---|
| `call` | `Ok` | `Err` | exception | n/a |
| `call!` | value | `Dex::Error` | exception | n/a |
| `wait!(t)` | value | `Dex::Error` | `OperationFailed` | `Dex::Timeout` |
| `wait(t)` | `Ok` | `Err` | `OperationFailed` | `nil` |

Options: `wait(timeout, interval: 0.2)`. Interval accepts a number or callable (`->(n) { ... }`).

`Dex::OperationFailed` (inherits `StandardError`): `operation_name`, `exception_class`, `exception_message`.
`Dex::Timeout` (inherits `StandardError`): `timeout`, `ticket_id`, `operation_name`.
Neither inherits `Dex::Error` – `rescue Dex::Error` never catches them.

Use `ticket.wait!` to retrieve the value or raise. There is no `async.call!`.

### Ticket Model Setup

```ruby
# config/initializers/dexkit.rb
Dex.configure do |config|
  config.ticket_class = OperationTicket
end
```

```ruby
create_table :operation_tickets, id: :string do |t|
  t.string :execution_id, null: false  # "op_..." execution ID
  t.string :name, null: false          # operation class name
  t.jsonb :params                      # serialized props
  t.jsonb :result                      # serialized return value
  t.string :status, null: false        # pending/running/completed/error/failed
  t.string :error_code                 # Dex::Error code or exception class
  t.string :error_message              # human-readable message
  t.jsonb :error_details               # structured details hash
  t.timestamps
end

add_index :operation_tickets, :execution_id, unique: true
add_index :operation_tickets, :name
add_index :operation_tickets, :status
```

Required fields: `execution_id`, `name`, `status`, `params`, `result`, `error_code`, `error_message`, `error_details`. The model must respond to `create!`, `find`, `update!`, and `reload`.

---

## Execution Tracing

Every operation call gets an `op_...` execution ID and joins a fiber-local trace shared across operations, handlers, and async jobs.

```ruby
Dex.with_actor(current_user) do
  Order::Place.new(product: product, customer: customer, quantity: 2).call
end

Dex::Trace.trace_id   # => "tr_..."
Dex::Trace.current    # => [Frame::Actor, Frame::Operation, ...]
Dex::Trace.to_s       # => "user:42 > Order::Place(op_2nFg7K)"
Dex.actor             # => { type: "user", id: "123" } or nil
```

A trace records the sequence of calls and actor frames. `Dex::Trace.initiator` and `Dex::Trace.current_actor` return historical frames. Restoring a trace in a worker doesn't install a principal. Use `Dex.with_actor` or the configured principal loader for that.

`Dex.system("cleanup")` describes an application task. Use `Dex::Id.generate` for prefixed IDs. The timestamp gives approximate ordering within a prefix.

`Dex::Id.scope_key(namespace, **components)` builds a deterministic key. For example, `Dex::Id.scope_key("ChargeOrder", order_id: 123)` → `"ChargeOrder/order_id=123"`. Useful for idempotency keys, cache keys, or lock keys in custom layers.

---

## ResultCoder

`Dex::Operation::ResultCoder` encodes and decodes operation results for storage. Public API:

```ruby
ResultCoder.encode(result, operation_class)   # → JSON-safe value
ResultCoder.decode(stored, operation_class)    # → reconstructed value
```

Typed results (when `success` is declared) use the operation's type serialization. Untyped results are deep-sanitized via `Dex::Wire::Sanitizer.call` – Hash keys round-trip as strings, objects fall back to `as_json`/`to_s`. Call `Dex::Wire::Sanitizer.call(value)` directly when you need the normalizer without the ResultCoder type-coercion wrapping.

---

## Pipeline

The execution pipeline is a stack of `Dex::Layer` subclasses. The default pipeline (6 layers):

```
trace > result > guard > transaction > rescue > callback
```

Each layer wraps execution with `call(ctx, &next_step)`. The `ctx` is a `Dex::Execution` with `.operation` (the instance), `.id` (execution ID), and `.meta` (runtime metadata hash).

### Custom Layers

Implement `call(ctx, &next_step)` on a `Dex::Layer` subclass. Put application layers under `app/lib/layers/`.

```ruby
# app/lib/layers/instrumentation.rb
module Layers
  class Instrumentation < Dex::Layer
    def call(ctx, &next_step)
      ActiveSupport::Notifications.instrument(
        "dex.operation", operation: ctx.operation.class.name
      ) { next_step.call }
    end
  end
end
```

Register with `use` on your app's operation base class:

```ruby
# app/operations/operation.rb
class Operation < Dex::Operation
  use Layers::Instrumentation, at: :outer
end
```

Layers can optionally define a `DSL` module (class-level declarations, extended onto Operation), an `InstanceMethods` module (included into Operation), and an `explain(ctx)` method (appears in `explain` output). `use` accepts `at: :outer | :inner`, `before: :step`, `after: :step`, and `as: :name` (a Symbol). Step names are unique: reusing one raises – pass a distinct `as:`.

### Layer Primitives

`Dex::Layer` provides two helpers for layers that observe or replay outcomes:

**`capture_outcome(next_step) { |outcome| ... }`** – runs the next step, captures the outcome, yields it to the block, then re-propagates errors/exceptions unchanged. Outcome shapes:

- `{ status: :completed, result: value }`
- `{ status: :error, code: :symbol, message: "...", details: ... }`
- `{ status: :failed, exception: exception }`

A business error is `:error` whether it arrives as a thrown `error!` halt or a raised `Dex::Error` (above `:result`, nested `call!`, `rescue_from` conversion); `message` falls back to `code.to_s`. The outcome reflects the layer's position: a `rescue_from`-mapped exception is still `:failed` for a layer `at: :inner`, below `:rescue`. Other exceptions are `:failed`.

```ruby
module Layers
  class Audit < Dex::Layer
    def call(ctx, &next_step)
      capture_outcome(next_step) do |outcome|
        AuditLog.record(ctx.operation.class.name, outcome[:status])
      end
    end
  end
end
```

**`replay_outcome(record, operation_class)`** – re-injects a stored outcome into the pipeline. Returns the decoded result on `:completed`; raises `Dex::Error` on `:error`. Only terminal statuses; `:failed` or non-terminal raise `ArgumentError`.

See the [operation recipes](https://dex.razorjack.net/operation/recipes/) for advisory locking, recording, idempotency and returning validation errors to a form.

---

## Configuration

```ruby
# config/initializers/dexkit.rb
Dex.configure do |config|
  config.ticket_class = OperationTicket  # model for async ticket tracking (default: nil)
end
```

Dex checks DSL arguments when the class loads. Invalid declarations raise before taking effect.

---

## Testing

```ruby
# test/test_helper.rb
require "dex/operation/test_helpers"

class Minitest::Test
  include Dex::Operation::TestHelpers
end
```

Require the helpers in your test suite. Dex clears the log and stubs between tests.

### Subject & Execution

```ruby
class CreateUserTest < Minitest::Test
  include Dex::Operation::TestHelpers

  testing CreateUser  # default for all helpers

  def test_example
    result = call_operation(email: "a@b.com", name: "Alice")   # => Ok or Err (safe)
    value = call_operation!(email: "a@b.com", name: "Alice")  # => raw value or raises
  end
end
```

All helpers accept an explicit class as first arg: `call_operation(OtherOp, name: "x")`.

### Result Assertions

```ruby
assert_ok result                        # passes if Ok
assert_ok result, user                  # checks value equality
assert_ok(result) { |val| assert val }  # yields value

assert_err result                       # passes if Err
assert_err result, :not_found           # checks code
assert_err result, :fail, message: "x"  # checks message (String or Regex)
assert_err result, :fail, details: { field: "email" }
assert_err(result, :fail) { |err| assert err } # yields Dex::Error
```

### Guard Assertions

```ruby
assert_callable(Order::Cancel, order: pending_order)

refute_callable(Order::Cancel, :already_shipped, order: shipped_order)

```

Guard failures on the normal `call` path produce `Dex::Error`, so `assert_err` also works.

### Async Assertions

Requires `ActiveJob::TestHelper`:

```ruby
assert_enqueues_operation(CreateUser) { CreateUser.new(email: "a@b.com", name: "Alice").async.call }
refute_enqueues_operation { do_something }
```

### Stubbing

Stub an operation for the duration of a block. Nested stubs restore the previous stub on exit. `Dex::TestLog` includes stubbed calls and their results.

```ruby
stub_operation(SendWelcomeEmail, returns: "fake") do
  call_operation!(email: "a@b.com", name: "Alice")
end

stub_operation(SendWelcomeEmail, error: :not_found) do
  # raises Dex::Error(code: :not_found)
end

stub_operation(SendWelcomeEmail, error: { code: :fail, message: "oops" }) do
  # raises Dex::Error with code and message
end
```

### Spying

Observe real execution without modifying behavior:

```ruby
spy_on_operation(SendWelcomeEmail) do |spy|
  CreateUser.new(email: "a@b.com", name: "Alice").call

  spy.called?                          # => true
  spy.called_once?                     # => true
  spy.call_count                       # => 1
  spy.last_result                      # => Ok or Err
  spy.called_with?(email: "a@b.com")   # => true (subset match)
end
```

### TestLog

Inspect the calls recorded in the current test.

```ruby
Dex::TestLog.calls                               # all entries
Dex::TestLog.find(CreateUser)                    # filter by class
Dex::TestLog.find(CreateUser, email: "a@b.com")  # filter by class + params
Dex::TestLog.size
Dex::TestLog.empty?
Dex::TestLog.clear!
Dex::TestLog.summary                             # human-readable for failure messages
```

Each entry has: `name`, `operation_class`, `params`, `result` (Ok/Err), `duration`, `execution_id`, `trace_id`, `trace`.

### Complete Test Example

```ruby
class CreateUserTest < Minitest::Test
  include Dex::Operation::TestHelpers

  testing CreateUser

  def test_contract
    contract = CreateUser.contract
    assert_equal %i[name email role], contract.params.keys
    assert_equal %i[email_taken invalid_email], contract.errors
  end

  def test_creates_user
    result = call_operation(email: "a@b.com", name: "Alice")
    assert_ok(result) { |user| assert_equal "Alice", user.name }
  end

  def test_rejects_bad_email
    result = call_operation(email: "bad", name: "A")
    assert_err result, :invalid_email
  end

  def test_stubs_dependency
    stub_operation(SendWelcomeEmail, returns: true) do
      call_operation!(email: "a@b.com", name: "Alice")
    end
  end

  def test_spies_on_dependency
    spy_on_operation(SendWelcomeEmail) do |spy|
      call_operation!(email: "a@b.com", name: "Alice")
      assert spy.called_once?
    end
  end
end
```

---

## Registry, Export & Description

### Description

Operations can declare a human-readable description. Props can include `desc:`:

```ruby
class Order::Place < Dex::Operation
  description "Places a new order, charges payment, and schedules fulfillment"

  prop :product, _Ref(Product), desc: "Product to order"
  prop :quantity, _Integer(1..), desc: "Number of units"
end
```

Descriptions appear in `contract.to_h`, `to_json_schema`, `explain`, and LLM tool definitions.

### Registry

```ruby
Dex::Operation.registry          # => #<Set: {Order::Place, Order::Cancel, ...}>
Dex::Operation.deregister(klass) # remove from registry (useful in tests)
Dex::Operation.clear!            # empty the registry
```

Only named, reachable classes are included. Anonymous classes and stale objects from code reloads are excluded. Populates lazily via `inherited` – in Rails, `eager_load!` to get the full list.

### Export

```ruby
Order::Place.contract.to_h
# => { name: "Order::Place", description: "...", params: { product: { type: "Ref(Product)", required: true, desc: "..." } }, ... }

Order::Place.contract.to_json_schema                    # params input schema (default)
Order::Place.contract.to_json_schema(section: :success) # success return schema
Order::Place.contract.to_json_schema(section: :errors)  # error catalog schema
Order::Place.contract.to_json_schema(section: :full)    # everything

Dex::Operation.export                          # all operations as hashes
Dex::Operation.export(format: :json_schema)    # all as JSON Schema
```

### LLM Tools (ruby-llm integration)

A kiosk lists operations and queries for a caller. `Dex::Tool` converts that list to RubyLLM tools.

```ruby
class AgentKiosk < Dex::Kiosk
  operation Order::Place, as: "place_order", visible: true, params: :all,
    serialize: ->(o) { { "id" => o.id } }, errors: :all
end

Dex.with_actor(user) do
  chat = RubyLLM.chat.with_tools(*Dex::Tool.for(AgentKiosk))
  chat.ask("Place an order for 2 units of product #42")
end
```

Every operation on a kiosk must declare `authorize` checks or `authorize false`. Set visibility, arguments, serialization and public errors on the item.

See `TOOL.md` for the full Kiosk + Tool reference including query items.

---

## Sharing calculations

For a calculation used in a preview and an operation, define a `Dex::Func` and call it from both places. Functions share the prop and result APIs and skip the operation's transaction and callbacks. See `FUNC.md`.
