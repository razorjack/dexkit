# Dex::Operation — LLM Reference

Compact reference for AI coding agents. Full docs: https://dex.razorjack.net/operation/ · Source: https://github.com/razorjack/dexkit

Install with `rake dex:guides` or copy manually to `app/operations/AGENTS.md`.

---

## Reference Operation

All examples below build on this operation unless noted otherwise:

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

Build with `new`, then call it. Chain `.meta`, `.async`, or any other modifier onto the instance. `.call` returns `Ok`/`Err` (only `Dex::Error` is captured; other exceptions propagate). `.call!` returns the raw value or raises. For one-off calls with no chaining, `.call(kwargs)` / `.call!(kwargs)` are class-level shortcuts.

**Fire-and-forget warning:** if you ignore the return value of `.call` and the operation fails, the `Err` is silently dropped. For cron jobs, `after_commit` hooks, or any place you're not going to inspect the result, use `.call!` so failures raise and your error tracker catches them.

---

## App Base Class

When multiple operations share configuration (callbacks, guards, custom layers), hoist onto a shared base class.

- **Canonical path:** `app/operations/operation.rb`
- **Canonical name:** `Operation` (bare singular — no `Application` prefix)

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

Most operations inherit directly from `Dex::Operation` until a shared concern shows up. If top-level `Operation` collides with a gem constant, qualify it: `class MyApp::Operation < Dex::Operation`, then `class Order::Place < MyApp::Operation`.

Custom layers live in `app/lib/layers/` under the `Layers::*` namespace — see the Pipeline section.

---

## Properties

Define typed inputs with `prop` (required) and `prop?` (optional — nilable, defaults to `nil`). Access directly as reader methods (`name`, `user`). Invalid values raise `Literal::TypeError`. The type argument is validated at declaration: a literal value (`prop :age, 123`) or a missing type (`prop :age, nil`) raises `ArgumentError` — a type must implement `===` (Class, Literal type, Range, Regexp, ...), not be a value.

Reserved names: `call`, `call!`, `perform`, `async`, `meta`, `initialize`, `props_to_h`, `after_commit`.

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

Accepts model instances or IDs, coerces IDs via `Model.find(id)`. Supported shapes: `_Ref(M)`, `_Nilable(_Ref(M))`, `_Array(_Ref(M))` (element-wise), `_Nilable(_Array(_Ref(M)))`, `_Array(_Nilable(_Ref(M)))` – on every primitive with props. A `_Ref` nested in anything else (`_Set`, nested `_Array`, `_Union`, `_Hash`, `_Map`, ...) raises `ArgumentError` at declaration. With `lock: true`, the record is row-locked (`SELECT FOR UPDATE` via `lock!`) **inside the operation's transaction**, right after it opens and before `perform` runs – not during `new(...)`, so the lock actually protects `perform`. `lock!` also reloads, so `perform` sees fresh data under the lock. Multiple lock-flagged props lock in prop-declaration order (deterministic, reduces deadlock risk). Instances passed directly are re-locked too. `lock: true` is only supported on `Dex::Operation` (Func/Event/Query reject it at declaration – no transaction pipeline); with the transaction disabled it raises `ArgumentError` at call time. Requires a model that responds to `.lock` (ActiveRecord); Mongoid documents do not support row locks and raise `ArgumentError` at declaration time. In serialization (async), stores model ID only via `id.as_json`, so Mongoid BSON::ObjectId values are safe in ActiveJob payloads too. IDs are treated as strings in JSON Schema – this supports integer PKs, UUIDs, and Mongoid BSON::ObjectId equally.

Outside the class body (e.g., in tests), use `Dex::RefType.new(Model)` instead of `_Ref(Model)`.

---

## Contract

Optional declarations documenting intent and catching mistakes at runtime.

**`success(type)`** — takes a type like `prop` does (`nil`, `false`, and literal values such as `123` raise at declaration); validates return value (raises `ArgumentError` on mismatch). `nil` is validated too: if the declared type doesn't accept `nil`, returning `nil` raises — declare `success _Nilable(User)` when `nil` is valid. Validation runs after the transaction commits — a violation reports a broken contract, it does not roll back completed work:

```ruby
success _Ref(User)             # perform must return a User
success _Nilable(_Ref(User))   # perform may return a User or nil
```

**`error(*codes)`** — restricts which codes `error!` accepts (raises `ArgumentError` on undeclared):

```ruby
error :email_taken, :invalid_email
error :not_found, "No such order"   # optional default message
```

A trailing String is a default message for that code, used by `error!(:code)` when no message is passed (an explicit `error!` message still wins; a subclass redeclaring the code overrides the message). A message takes exactly one code — `error :a, :b, "msg"` raises. Both inherit from parent class. Without `error` declaration, any code is accepted. Guards auto-declare their code with their message. `error!(code)` message precedence: call-site message → nearest `error code, "msg"` → effective guard's message (a child guard redeclared without a message does not inherit the parent's) → `code.to_s`. A failing guard uses its own message → declared message → code (same in `callable`, `explain`, and `call`). `rescue_from message:` applies only to converted exceptions (default: the exception's message), never to manual `error!`.

**Introspection:** `MyOp.contract` returns a frozen `Data` with `params`, `success`, `errors`, `guards` fields. Supports pattern matching and `to_h`.

---

## Ambient Context

Map props to ambient context keys so they auto-fill from `Dex.with_context` when not passed explicitly. Explicit kwargs always win.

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

**In tests** — just pass everything explicitly. No `Dex.with_context` needed:

```ruby
Order::Place.new(product: product, customer: customer, locale: :en).call
```

**Nesting** supported — inner blocks merge with outer, restore on exit. Nested operations inherit the same ambient context.

**Snapshots** — `with_context` stores frozen copies of Hash/Array/String values (a `HashWithIndifferentAccess` keeps its class); `Dex.context` is frozen. A context-filled prop gets the frozen copy (`dup` before mutating). Models and other objects are shared unfrozen.

**Works with guards** — context-mapped props are available in guard blocks and `callable?`:

```ruby
Dex.with_context(current_customer: customer) do
  Order::Place.callable?(product: product)
end
```

**Works with optional props** (`prop?`) — if ambient context has the key, it fills in. If not, the prop is nil.

**Introspection:** `MyOp.context_mappings` returns `{ customer: :current_customer, locale: :locale }`.

**DSL validation:** `context user: :current_user` raises `ArgumentError` if no `prop :user` has been declared. Context declarations must come after the props they reference.

---

## Guards

Inline precondition checks. The guard name is the error code, the block detects the **threat** (truthy = threat detected = operation fails):

```ruby
class PublishPost < Dex::Operation
  prop :post, _Ref(Post)
  prop :user, _Ref(User)

  guard :unauthorized, "Only the author or admins can publish" do
    !user.admin? && post.author != user
  end

  guard :already_published, "Post must be in draft state" do
    post.published?
  end

  def perform
    post.update!(published_at: Time.current)
    post
  end
end
```

- Guards run in declaration order, before `perform`. They sit above `transaction` and `rescue` in the pipeline, but a guard block that raises is still converted by a matching `rescue_from` (the exception is converted before it leaves the guard layer)
- All independent guards run – failures are collected, not short-circuited
- Guard names are auto-declared as error codes (no separate `error :unauthorized` needed)
- Same error code usable with `error!` in `perform`

**Name guards as failure modes, not preconditions.** The guard name becomes the error code, so a positively-framed name produces a backwards error. Think `:unauthorized`, `:out_of_stock`, `:already_published` – not `:authorized`, `:in_stock`, `:draft`. The block always detects the threat; the name must describe that threat.

```ruby
# Wrong – :authorized fires precisely when user is NOT authorized.
# Callers see Err(code: :authorized) for the unauthorized case.
guard :authorized do
  !user.admin?
end

# Right – code matches the failure.
guard :unauthorized do
  !user.admin?
end
```

**Dependencies:** skip dependent guards when a dependency fails:

```ruby
guard :missing_author, "Author must be present" do
  author.blank?
end

guard :unpaid_author, "Author must be a paid subscriber", requires: :missing_author do
  author.free_plan?
end
```

If author is nil: only `:missing_author` is reported. `:unpaid_author` is skipped.

**Introspection** – check guards without running `perform`:

```ruby
PublishPost.callable?(post: post, user: user)           # => true/false
PublishPost.callable?(:unauthorized, post: post, user: user) # check specific guard (a guard skipped by a failed `requires:` dependency reports false)
result = PublishPost.callable(post: post, user: user)   # => Ok or Err with details
result.details  # => [{ guard: :unauthorized, message: "..." }, ...]
```

`callable` bypasses the pipeline – no locks, transactions, or callbacks. Cheap and side-effect-free.

**Contract:** `contract.guards` returns guard metadata. `contract.errors` includes guard codes.

**Inheritance:** parent guards run first, child guards appended. A subclass may redeclare an inherited guard to override it – the child's block wins and the guard keeps the parent's evaluation position.

**DSL validation:** code must be Symbol, block required, `requires:` must reference previously declared guards, duplicates within one class raise `ArgumentError` (a subclass may redeclare an inherited guard to override it, keeping its position – its `requires:` may name only guards ahead of that position).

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

**Identity** – `Dex.with_actor(principal) { ... }` installs a fiber-local identity for the block. The principal is a model with `#id`, a Hash with at least `:type`, or any object implementing `#to_dex_actor`. Nesting pushes; innermost wins. `Dex.principal` returns the live principal (or nil); `Dex.actor` the canonical frozen descriptor (`{ type:, id:, ... }`); `Dex.system("cron")` builds a system-actor descriptor. No `with_actor` means a nil principal – NOT a pass; the bridge or block sees nil and decides.

**DSL forms** (declaration-time validated):

```ruby
authorize :order                        # record check on a prop; action derived from class name
authorize :order, to: :cancel           # explicit action
authorize                               # targetless; subject = the operation class
authorize subject: Order, to: :cancel   # targetless, explicit subject
authorize { principal&.admin? }         # inline block – must return exactly true/false
authorize(as: :staff_only) { ... }      # named block (one unnamed block max per class)
authorize false                         # clear everything so far → stance :open
authorize :order, to: :cancel, with: OrderPolicy, namespace: Admin  # bridge options
```

**Stances** (`Op.authorization`): `:undeclared` – no stance; direct internal calls work, but kiosks refuse it and preflight returns false. `:protected` – declarations present, enforced on every call. `:open` – `authorize false`, explicitly opted out. Declarations inherit; a subclass may redeclare a key to override in place, or `authorize false` to reset.

**Bridges** – Dex owns *when* checks run; a bridge decides. `Dex.configure { |c| c.authorize_with = Dex::Authorize::Pundit.new }` (or `Dex::Authorize::ActionPolicy.new`, or any object implementing `allowed?(check)` – plus `scope(request)` for scoped refs). Per-hierarchy override: `authorize_with MyBridge.new` class DSL. Blocks need no bridge. A bridge must return exactly true/false; anything else (or a raise) is `Dex::Authorize::EvaluationError` – a failure to decide, never a denial and never an `Err`. `config.authorization_context = -> { { ... } }` is snapshotted once per evaluation into `check.policy_context`.

**Denial** – raises `Dex::NotAuthorized` from BOTH `.call` and `.call!`. It is not a business error: never an `Err`, and `rescue_from Dex::NotAuthorized` raises at declaration. Carries only safe data: `operation`, `action`, `actor_descriptor` (reduced `{ type:, id: }`), `target_descriptor`. Each denial emits `:operation_denied` instrumentation (`class:`, `phase:` `:enqueue`/`:execute`, `execution_id:`, `trace_id:`, `action:`, `actor:`).

**Scoped refs** – `_Ref(Order, scope: :authorized)` resolves external IDs through the bridge's scope for the current principal (intersected with `Model.all`), so an unauthorized ID and a nonexistent one are the identical not-found (`Dex::Authorize::ScopedRefNotFound`). Options: `to:`, `with:`, `namespace:`, `scope_name:`, `scope_type:` (capability-validated against the bridge), and `lock: true` (reacquired under a row lock inside the transaction; requires the canonical Transaction layer with transactions enabled). Scoped refs are re-resolved under the current principal at call time – a record loaded under actor A is never what `perform` sees under actor B.

**Async** – `.async` evaluates authorization at enqueue (`phase: :enqueue`) and again in the worker. A `:protected` operation with `async` requires `config.principal_loader`: identity crosses the queue as a reduced `{ type, id }` envelope and is re-resolved through the loader – queued claims never become authority directly. Worker denials are discarded, never retried.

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

Full preflight check — resolves context, coerces props, evaluates guards, reports settings. No side effects, `perform` never runs.

```ruby
info = Order::Place.explain(product: product, customer: customer, quantity: 2)
```

Returns a frozen Hash:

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

- Invalid props (`Literal::TypeError`, `ArgumentError`) return a partial result with `info[:error]` — class-level info still available, instance-dependent sections degrade to empty/nil. Context source uses `:missing` for props without defaults. Other errors propagate normally
- `info[:callable]` is a full preflight verdict — checks guard statuses; always `false` when props are invalid
- Guard results include `message:` on failures and `skipped: true` when a guard was skipped via `requires:` dependency
- Custom layers can contribute via `explain(ctx)` method — returns a hash that appears in explain output under the layer's pipeline name

**Use cases:** console debugging, admin tooling, LLM agent preflight, test assertions.

---

## Flow Control

All three halt execution immediately via non-local exit (work from `perform`, helpers, and callbacks).

**`error!(code, message = nil, details: nil)`** — halt with failure, roll back transaction, raise `Dex::Error`:

```ruby
error!(:not_found, "User not found")
error!(:validation_failed, details: { field: "email" })
```

**`success!(value = nil, **attrs)`** — halt with success, commit transaction:

```ruby
success!(user)                      # return value early
success!(name: "John", age: 30)    # kwargs become Hash
```

**Dex::Error** has `code` (Symbol), `message` (String, defaults to code.to_s), `details` (any). Pattern matching:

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

**Key differences:** `error!` rolls back transaction, skips `after` callbacks. `success!` commits, runs `after` callbacks.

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
- Hash: `in Dex::Ok(key:)` — destructures value's keys. `in Dex::Err(code:, message:)` — named error fields.
- Array: `in Dex::Ok[value]` — binds entire value. `in Dex::Err[error]` — binds the `Dex::Error` instance.

**Exhaustive matching:** `case/in` raises `NoMatchingPatternError` when no branch matches. `Ok`/`Err` include rich `inspect` showing the source class, error code, message, and all declared error codes — making unhandled errors immediately actionable. Works automatically, no opt-in needed.

---

## Rescue Mapping

Map exceptions to structured `Dex::Error` codes — eliminates begin/rescue boilerplate:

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
- `around` return value is ignored — the operation always returns `perform`'s result. Not yielding skips `perform` (operation returns nil)
- `before` calling `error!` stops everything; `after` skipped on error
- Callbacks run **inside** the transaction — errors trigger rollback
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

Callbacks are always deferred — they run after the outermost operation boundary succeeds:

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

Attach runtime key-value pairs that travel with the execution context. Metadata is available to layers via `ctx.meta` and serialized in async job payloads:

```ruby
op = CreateUser.new(email: "a@b.com", name: "Alice")
op.meta(request_id: "req_abc", ip: "1.2.3.4")
op.call
```

`meta` with no arguments returns the live meta hash, so `perform` can read it (`meta[:request_id]`) and mutate it (`meta[:key] = v`). Meta persists across calls on the same instance – it is not consumed by `call`. Layers see `ctx.meta`, a frozen deep-copied snapshot taken at call start, so mutations during `perform` don't reach layers mid-flight.

Metadata is distinct from props — it carries operational context (request IDs, IP addresses, feature flags) that should not be part of the operation's typed contract.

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

Props serialize/deserialize automatically (Date, Time, BigDecimal, Symbol, `_Ref` — all handled). Serialized props and `meta` are checked with `Dex::Wire::Strict` at enqueue: anything the queue can't carry (non-primitive objects, NaN/Infinity, non-String/Symbol keys, cycles) raises `ArgumentError` naming the path.

### Ticket

`async.call` returns a `Dex::Operation::Ticket` with `record` (ticket record if `ticket_class` configured) and `job` (the enqueued job). If ActiveJob reports the enqueue as failed (`perform_later` returns false: a `before_enqueue` abort or an adapter `EnqueueError`), it raises `ActiveJob::EnqueueError` and removes the pending ticket record.

When `ticket_class` is configured, Dex creates a ticket record in the database and uses `TicketJob` to track execution status. Without `ticket_class`, Dex uses `DirectJob` — params are serialized directly into the job payload.

```ruby
ticket.id              # record PK (record.id — integer, UUID, etc.)
ticket.execution_id    # the "op_..." string (record.execution_id)
ticket.operation_name  # operation class name
ticket.status          # "pending"/"running"/"completed"/"error"/"failed"
ticket.recorded?       # true if ticket_class was configured
ticket.pending?        # status predicates
ticket.terminal?       # completed? || error? || failed?
ticket.reload          # calls record.reload, returns self
ticket.to_param        # record.to_param (Rails path helpers)
ticket.as_json         # { "id": ..., "execution_id": ..., "name": ...,
                       #   "status": ..., "result"?: ..., "error"?: ... }
```

`Ticket.from_record(record)` constructs from any ticket record (for polling endpoints/dashboards).

Record-dependent methods raise `ArgumentError` when `record` is nil (direct strategy without `ticket_class`).

### Outcome Reconstruction

`ticket.outcome` reconstructs `Ok`/`Err` from the record — same types as `.call`:

- `completed` → `Ok(result)` with deep-symbolized keys
- `error` → `Err(Dex::Error)` with symbolized code/details
- `failed`/`pending`/`running` → `nil`

Never raises, never reloads. Call `reload` first for fresh data.

### wait / wait!

Speculative sync — poll until terminal or timeout:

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
Neither inherits `Dex::Error` — `rescue Dex::Error` never catches them.

`async.call!` raises `NoMethodError` with a prescriptive message — async returns a Ticket, use `ticket.wait!` for raw-or-raise retrieval.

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

Actor frames come from the identity stack: `Dex.with_actor(principal) { ... }` installs the identity, and traces mirror it as `Frame::Actor` history. `Dex::Trace.start(trace_id: nil)` takes no actor – history mirrors authority, never the other way around, and `Trace.restore` never installs authority.

`Dex.actor` returns the canonical frozen descriptor of the innermost identity, or `nil`. Use it in `perform` when you need to write actor info into domain models.

`Dex.system(name = nil)` builds a system-actor descriptor for background jobs: `Dex.with_actor(Dex.system("payroll")) { ... }`.

Tracing is always on – no opt-in needed. Async operations serialize and restore the trace automatically.

IDs are generated by `Dex::Id` – a general-purpose Stripe-style ID generator. Use it for your own models: `Dex::Id.generate("ord_")`. Parse with `Dex::Id.parse(id)` to extract prefix, timestamp, and random components.

`Dex::Id.scope_key(namespace, **components)` builds canonical scoped keys: `Dex::Id.scope_key("ChargeOrder", order_id: 123)` → `"ChargeOrder/order_id=123"`. Useful for idempotency keys, cache keys, or lock keys in custom layers.

---

## ResultCoder

`Dex::Operation::ResultCoder` encodes and decodes operation results for storage. Public API:

```ruby
ResultCoder.encode(result, operation_class)   # → JSON-safe value
ResultCoder.decode(stored, operation_class)    # → reconstructed value
```

Typed results (when `success` is declared) use the operation's type serialization. Untyped results are deep-sanitized via `Dex::Wire::Sanitizer.call` — Hash keys round-trip as strings, objects fall back to `as_json`/`to_s`. Call `Dex::Wire::Sanitizer.call(value)` directly when you need the normalizer without the ResultCoder type-coercion wrapping.

---

## Pipeline

The execution pipeline is a stack of `Dex::Layer` subclasses. The default pipeline (6 layers):

```
trace > result > guard > transaction > rescue > callback
```

Each layer wraps execution with `call(ctx, &next_step)`. The `ctx` is a `Dex::Execution` with `.operation` (the instance), `.id` (execution ID), and `.meta` (runtime metadata hash).

### Custom Layers

Subclass `Dex::Layer` and define `call(ctx, &next_step)`. Canonical home is `app/lib/layers/`, namespaced under `Layers::` – Zeitwerk autoloads `app/lib/` out of the box, and the `Layers::` qualifier signals "pipeline wiring":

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

**`capture_outcome(next_step) { |outcome| ... }`** — runs the next step, captures the outcome, yields it to the block, then re-propagates errors/exceptions unchanged. Outcome shapes:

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

**`replay_outcome(record, operation_class)`** — re-injects a stored outcome into the pipeline. Returns the decoded result on `:completed`; raises `Dex::Error` on `:error`. Only terminal statuses; `:failed` or non-terminal raise `ArgumentError`.

Copy-ready implementations of idempotency, advisory locking, and outcome recording live at https://dex.razorjack.net/operation/recipes/ – starting points to copy into `app/lib/layers/` and adapt. Position matters: advisory lock `before: :transaction`; idempotency (pre-execution claim, replays successes and business errors, never crashes) and recording `after: :trace`, outside `:result`, guards, and the transaction.

---

## Configuration

```ruby
# config/initializers/dexkit.rb
Dex.configure do |config|
  config.ticket_class = OperationTicket  # model for async ticket tracking (default: nil)
end
```

All DSL methods validate arguments at declaration time — typos and wrong types raise `ArgumentError` immediately (e.g., `error "string"`, `async priority: 5`, `transaction :redis`). Only `:active_record` is a valid transaction adapter.

---

## Testing

```ruby
# test/test_helper.rb
require "dex/operation/test_helpers"

class Minitest::Test
  include Dex::Operation::TestHelpers
end
```

Not autoloaded — stays out of production. TestLog and stubs are auto-cleared in `setup`.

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
assert_callable(post: post, user: user)                          # all guards pass
assert_callable(PublishPost, post: post, user: user)             # explicit class
refute_callable(:unauthorized, post: post, user: user)           # specific guard fails
refute_callable(PublishPost, :unauthorized, post: post, user: user)
```

Guard failures on the normal `call` path produce `Dex::Error`, so `assert_err` also works.

### Async Assertions

Requires `ActiveJob::TestHelper`:

```ruby
assert_enqueues_operation(CreateUser) { CreateUser.new(email: "a@b.com", name: "Alice").async.call }
refute_enqueues_operation { do_something }
```

### Stubbing

Replace an operation within a block. Bypasses all wrappers, not recorded in TestLog:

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

Global log of all operation calls:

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

Only named, reachable classes are included. Anonymous classes and stale objects from code reloads are excluded. Populates lazily via `inherited` — in Rails, `eager_load!` to get the full list.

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

Operations are exposed to LLMs through `Dex::Kiosk` – the declared, actor-aware exposure boundary – rendered by `Dex::Tool.for(kiosk)`:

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

Operations need an authorization stance (`authorize ...` or `authorize false`) before a kiosk accepts them. Requires `gem 'ruby_llm'` in your Gemfile (lazy-loaded).

See `TOOL.md` for the full Kiosk + Tool reference including query items.

---

## Dex::Func — Computations

`Dex::Func` is a computation primitive. Same `prop`, `error!`, `success!`, `call`, `call!` — but with a 1-layer pipeline (Result only). No transactions, callbacks, guards, async, or tracing. Use it when a class computes a value and doesn't need the mutation machinery.

```ruby
class Shipping::Estimate < Dex::Func
  prop :cart, Cart
  prop :destination, String

  error :embargoed_country, :oversized

  def perform
    error!(:embargoed_country) if restricted?(destination)
    error!(:oversized) if cart.total_weight > MAX_WEIGHT

    ShippingPlan.new(method: select_method, cost: calculate_cost, eta: estimate_delivery)
  end
end

plan = Shipping::Estimate.new(cart: cart, destination: "DE").call!
```

**Tandem pattern — Func decides, Operation executes:**

```ruby
plan = Shipping::Estimate.new(
  cart: cart, destination: address.country
).call!
Shipping::Arrange.new(plan: plan, order: order).call  # Operation with transaction
```

**What Func has:** `prop`/`prop?`, `error`/`error!`, `success`/`success!`, `call` (Ok/Err), `call!` (raw or raises), `context`, `description`, `contract`/`to_h`/`to_json_schema`, registry (`Dex::Func.registry`, separate from Operation).

**What Func does NOT have:** `transaction`, `after_commit`, `guard`, `before`/`after`/`around`, `rescue_from`, `async`, tracing, `explain`, `use`. Calling `use` raises `NoMethodError`.

Funcs typically live alongside operations in `app/operations/` (same namespace — `Shipping::Estimate` next to `Shipping::Arrange`). Execution IDs use `fn_` prefix.

See `FUNC.md` for the full reference.

---

**End of reference.**
