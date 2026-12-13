# Dex::Query — LLM Reference

Compact reference for AI coding agents. Full docs: https://dex.razorjack.net/query/ · Source: https://github.com/razorjack/dexkit

This guide ships inside the gem and matches the installed dexkit version. `bin/rails dex:guides` lists every guide with its path and size.

---

## Reference Query

All examples below build on this query unless noted otherwise:

```ruby
class UserSearch < Dex::Query
  description "Search and filter users"

  scope { User.all }

  prop? :q,       String
  prop? :role,    _Array(String)
  prop? :age_min, Integer
  prop? :status,  String
  prop? :tenant,  String

  context tenant: :current_tenant

  filter :q,       :contains, columns: [:name, :email]
  filter :role,    :in
  filter :age_min, :gte, column: :age
  filter :status

  sort :name, :created_at, default: "-created_at"
  sort :last_name, then: :first_name
  sort(:relevance) { |scope| scope.order(Arel.sql("LENGTH(name)")) }
end
```

---

## App Base Class

Canonical path `app/queries/query.rb`, named `Query` — bare singular, no `Application` prefix. Subclasses: `class Employee::Query < Query`. Most queries inherit directly from `Dex::Query` until a shared concern (e.g., a tenant context mapping) shows up. Qualify on collision: `class MyApp::Query < Dex::Query`.

```ruby
# app/queries/query.rb
class Query < Dex::Query
  prop :tenant, _Ref(Tenant)          # declare the prop before mapping it
  context tenant: :current_tenant
end

# app/queries/employee/query.rb
class Employee::Query < Query
  scope { Employee.all }
  # ...
end
```

---

## Defining Queries

Queries declare a base scope, typed props for filter inputs, filter strategies, and sort columns.

```ruby
class ProjectSearch < Dex::Query
  scope { Project.where(archived: false) }

  prop? :name, String
  filter :name, :contains

  sort :name, :created_at, default: "name"
end
```

### `scope { ... }`

Required. Defines the base relation. The block is `instance_exec`'d so props are accessible:

```ruby
class TaskSearch < Dex::Query
  scope { project.tasks }

  prop :project, _Ref(Project)
  prop? :status, String
  filter :status
end
```

### Props

Uses the same `prop`/`prop?`/`_Ref` DSL as Operation and Event (powered by Literal):

```ruby
prop :project,  _Ref(Project)       # required, auto-finds by ID
prop? :name,    String               # optional (nil by default)
prop? :roles,   _Array(String)       # optional array
prop? :age_min, Integer              # optional integer
```

Reserved prop names: `scope`, `sort`, `resolve`, `call`, `from_params`, `to_params`, `param_key`, `to_model`, `to_key`, `to_param`, `to_partial_path`.

`reader: :private` props work with filters and `to_params` (Dex reads them through the reader, honoring an override; `reader: false` reads the instance variable).

### Description

```ruby
class UserSearch < Dex::Query
  description "Search and filter users"
end
```

### Context

Same `context` DSL as Operation and Event. Auto-fills props from `Dex.with_context`:

```ruby
class UserSearch < Dex::Query
  prop? :tenant, String
  context tenant: :current_tenant
end

# In a controller around_action:
Dex.with_context(current_tenant: current_tenant) do
  UserSearch.call(name: "ali")  # tenant auto-filled
end
```

Identity shorthand: `context :locale` maps prop `:locale` to context key `:locale`.

Explicit values always win over ambient context. Inheritance merges parent + child mappings.

---

## Registry & Export

Queries extend `Registry` — same API as Operation, Event, and Form:

```ruby
Dex::Query.registry                     # => Set of all named Query subclasses
UserSearch.description                   # => "Search and filter users"

UserSearch.to_h                          # => { name:, description:, props:, filters:, sorts:, context: }
UserSearch.to_json_schema                # => JSON Schema (Draft 2020-12)

Dex::Query.export(format: :hash)         # => sorted array of all query to_h
Dex::Query.export(format: :json_schema)  # => sorted array of all query to_json_schema
```

---

## Filters

### Built-in Strategies

| Strategy | SQL | Example |
|----------|-----|---------|
| `:eq` (default) | `= value` | `filter :status` |
| `:not_eq` | `!= value` | `filter :status, :not_eq` |
| `:contains` | `LIKE %value%` | `filter :name, :contains` |
| `:starts_with` | `LIKE value%` | `filter :name, :starts_with` |
| `:ends_with` | `LIKE %value` | `filter :name, :ends_with` |
| `:gt` | `> value` | `filter :age, :gt` |
| `:gte` | `>= value` | `filter :age_min, :gte, column: :age` |
| `:lt` | `< value` | `filter :age, :lt` |
| `:lte` | `<= value` | `filter :age, :lte` |
| `:in` | `IN (values)` | `filter :roles, :in, column: :role` |
| `:not_in` | `NOT IN (values)` | `filter :roles, :not_in, column: :role` |

String strategies (`:contains`, `:starts_with`, `:ends_with`) use case-insensitive matching. With ActiveRecord, this uses Arel `matches` (LIKE); with Mongoid, case-insensitive regex. Wildcards in values are auto-sanitized. The adapter is auto-detected from the scope, and Mongoid association scopes/proxies are normalized to `Mongoid::Criteria` automatically.

### Column Mapping

Map a prop name to a different column:

```ruby
prop? :age_min, Integer
filter :age_min, :gte, column: :age
```

### Multi-Column (OR)

`columns:` applies a strategy across several columns with OR semantics. The feature owns the per-column wildcard sanitization and OR composition (Arel `.or` on ActiveRecord, `any_of` on Mongoid):

```ruby
filter :q,     :contains, columns: [:name, :email, :nickname]
filter :owner, :eq,       columns: [:owner_id, :delegate_id]
filter :ids,   :in,       columns: [:primary_id, :secondary_id]
```

Allowed strategies: `:eq`, `:contains`, `:starts_with`, `:ends_with`, `:in`, `:gt`, `:gte`, `:lt`, `:lte` (the positive-match strategies, where OR is unambiguous). `:not_eq` and `:not_in` are rejected with `columns:` – use a custom block for negation across columns. `columns:` can't be combined with `column:` or a block. Nil and empty-`:in` values skip the filter, same as single-column.

### Custom Filter Blocks

For complex logic, use a block (blocks run in instance context, so other props are accessible). A block can't be combined with a strategy or `column:`. Sanitize LIKE wildcards manually (built-in strategies handle this automatically):

```ruby
prop? :search, String
filter(:search) do |scope, value|
  sanitized = ActiveRecord::Base.sanitize_sql_like(value)
  scope.where("name LIKE ? OR email LIKE ?", "%#{sanitized}%", "%#{sanitized}%")
end
```

### Nil Skipping

- Optional props (`prop?`) skip their filter when nil
- `:in` / `:not_in` strategies also skip when value is nil or empty array
- Block filters skip on nil but not on an empty collection (the block owns its logic) – guard with `next scope if value.blank?` when reading an array prop

---

## Sorting

### Column Sorts

```ruby
sort :name, :created_at, :age       # multiple columns at once
sort :email                          # or one at a time
```

At call time, prefix with `-` for descending:

```ruby
UserSearch.call(sort: "name")        # ASC
UserSearch.call(sort: "-created_at") # DESC
```

### Compound Sorts (tiebreakers)

`then:` adds tiebreak columns that travel with the primary sort and inherit its direction. The `-` prefix flips the whole group:

```ruby
sort :last_seen_at, then: :email            # ORDER BY last_seen_at, email
sort :last_name, then: [:first_name, :id]    # multi-column tiebreak
# call(sort: "-last_name") => last_name DESC, first_name DESC, id DESC
```

Tiebreak columns aren't independently selectable sorts (don't appear in `sorts`). `then:` takes exactly one primary column and can't combine with a block. A default pointing at a compound sort applies its tiebreakers.

### Custom Sorts

```ruby
sort(:relevance) { |scope| scope.order(Arel.sql("LENGTH(name)")) }
```

An arity-1 block bakes its direction in and rejects the `-` prefix. Declare a second parameter to opt into direction – the block receives `(scope, descending)` and `-` becomes valid:

```ruby
sort(:author_name) do |scope, descending|
  scope.joins(:author).order("authors.name" => descending ? :desc : :asc)
end
# call(sort: "author_name")  => authors.name ASC
# call(sort: "-author_name") => authors.name DESC
```

### Default Sort

```ruby
sort :name, :created_at, default: "-created_at"
sort default: "-created_at"   # standalone form, references a declared sort
```

Only one default per class; subclasses can override the inherited default. Applied when no sort is provided. Sort names are non-blank Symbols/Strings without a leading `-`; `default:` must be a Symbol/String naming a declared sort. A declaration is validated whole before anything registers (`sort :a, :b, default: :unknown` adds nothing). A `-` default is valid for column sorts, compound sorts, and direction-aware blocks, but not for arity-1 custom blocks.

---

## Calling Queries

### `.call`

Returns a queryable scope (`ActiveRecord::Relation` or `Mongoid::Criteria`). Association scopes like `current_user.posts` work too:

```ruby
users = UserSearch.call(name: "ali", role: %w[admin], sort: "-name")
users.each { |u| puts u.name }
```

### Shortcuts

```ruby
UserSearch.count(role: %w[admin])
UserSearch.exists?(name: "Alice")
UserSearch.any?(status: "active")
```

### Scope Injection

Narrow the base scope without modifying the query class:

```ruby
active_users = User.where(active: true)
UserSearch.call(scope: active_users, name: "ali")
```

The result is the intersection of the query's result and the injected scope (primary-key subquery on ActiveRecord, `$and` on Mongoid). It is applied last, after filters and sort, so a custom filter/sort block cannot return rows outside the injected scope. Model must match. With `scope:` injected, filter/sort blocks must return a queryable scope – an Array raises `ArgumentError`.

`scope:` is optional on `new`/`call`/`from_params`/`from_serialized`, but an explicit `scope: nil` or `scope: false` raises `ArgumentError` (a policy scope returning `nil`, or `team&.users` with no team, must not return every row). Omit `scope:` for the base scope; pass `Model.none` for no rows; for optional narrowing write both branches (`scope: team ? team.users : User.all`) or use a prop in the `scope` block.

### Instance Usage

```ruby
query = UserSearch.new(name: "ali", sort: "-name")
query.name    # => "ali"
query.sort    # => "-name"
result = query.resolve
```

---

## `from_params` — HTTP Boundary

Extracts, coerces, and validates params from a controller:

```ruby
UserSearch.from_params(params)
UserSearch.from_params(params, scope: current_team.users)
UserSearch.from_params(params, scope: current_team.users, project: current_project)
```

### What it does

1. Extracts the nested hash from `params[param_key]` (e.g., `params[:user_search]`); falls back to flat params if the nested key is absent
2. Extracts `sort` from that hash
3. Strips blank strings to nil for optional props (a blank field explicitly clears the value, overriding any prop default; absent params leave defaults intact)
4. Compacts array blanks (`["admin", ""]` → `["admin"]`)
5. Converts each value to the declared type (see Value Conversion). An invalid scalar is omitted so the prop default applies. Invalid array elements are dropped individually.
6. Skips `_Ref` typed props (must be passed as keyword overrides)
7. Drops invalid sort values (falls back to default)
8. Applies keyword overrides (pinned values, passed to `new` unconverted – a wrong-typed override still raises)
9. Raises `Dex::InvalidInput` (path `$.name`) when a required external prop is still missing; context-mapped and `_Ref` props are left to the constructor
10. Returns a query instance

### Value Conversion

`from_params` and `from_serialized` share one per-value converter; only the failure handling differs (drop vs raise). For String input, the `coerce:` hook runs if declared, otherwise the built-in parser: Integer, Float, Symbol, Date, Time, DateTime, BigDecimal; `_Boolean` accepts `1`/`true`/`on` and `0`/`false`/`off` (case-insensitive); `_Union` tries each member (`"fast"` → `:fast` for `_Union(:fast, :full)`). Constrained types parse through their base class, then the full type is checked, so `"0"` fails `_Integer(1..)`. Non-String input must already match the type (`false` stays `false`). A hook or parser returning `nil` for a present value is a failure. Ordinary `new`/`call` kwargs never go through this converter.

### Controller Pattern

```ruby
class UsersController < ApplicationController
  def index
    query = UserSearch.from_params(params, scope: policy_scope(User))
    @users = pagy(query.resolve)
  end
end
```

### Two-Param Sort

By default the direction lives inside the sort token (`sort: "-email"`). Many UIs send a separate sort + direction pair (the Rails sortable-header idiom). `sort_param direction:` folds the two into the signed token:

```ruby
class UserSearch < Dex::Query
  sort_param direction: :direction
  sort :email
end
# ?user_search[sort]=email&user_search[direction]=desc => sort "-email"
```

`desc` (case-insensitive) signs the token; `asc`/absent/anything-else leaves it ascending. An invalid combination (e.g. `desc` on a non-direction-aware custom sort) falls back to the default. Inherited by subclasses like `param_key`.

### Custom Coercion

For non-default formats, declare a `coerce:` hook on the prop – it runs instead of the built-in parser for String input:

```ruby
prop? :since, Date, coerce: ->(raw) { Date.strptime(raw, "%m/%d/%Y") }
```

The hook's result is type-checked like a built-in parse. Returning `nil`, raising `ArgumentError`/`TypeError`, or returning a wrong-typed value is a conversion failure: `from_params` drops the value (the default applies), `from_serialized` raises at its path. For `_Array` props the proc runs per element. The proc runs at the params boundary only. Validated as callable at declaration; inherited by subclasses.

---

## `from_serialized` – Strict Boundary

Strict sibling of `from_params` for serialized boundaries (agents, APIs, MCP). Where `from_params` is lenient (drops what it can't use), `from_serialized` fails fast: nothing is silently dropped, and every failure is a `Dex::InvalidInput` (an `ArgumentError` subclass) carrying `path`/`expected` but never the offending value.

```ruby
UserSearch.from_serialized({ "role" => ["admin"], "sort" => "-name" })
UserSearch.from_serialized({ role: ["admin"] }, scope: current_team.users)
# => query instance; chain .resolve
```

Rules (contrast with `from_params`):

- No `param_key` nesting, no direction folding, no blank-string leniency.
- Accepts only query props + `sort`. Unknown keys, duplicate String/Symbol keys, and non-String/Symbol keys raise.
- Ref-backed and context-mapped props are NOT external input – rejected as unknown keys. Ambient `Dex.with_context` still injects context-mapped props.
- Values are strict-normalized (JSON primitives only) then converted (see Value Conversion); an unparseable, wrong-shaped, constraint-violating, or hook-rejected value raises instead of being dropped (value-blind – the message names the path, e.g. `$.age_min`, `$.role[1]`). `_Array` props require an actual Array (`{ "role" => ["admin"] }`, not `"admin"`); each element is checked.
- Invalid sorts raise (listing valid sorts) instead of falling back to the default; `sort: false` is invalid, `sort: nil` means the default.
- Explicit `nil` clears an optional prop; `nil` for a required prop is the same typed failure. An omitted required external prop raises at `$.name`.
- `scope:` injects a scope, same as `call`/`from_params` (explicit `nil`/`false` raises).

`Dex::Kiosk` query items dispatch through `from_serialized` – see `TOOL.md`.

---

## Form Binding

Queries work with `form_with` for search forms:

```ruby
# Controller
@query = UserSearch.from_params(params)

# View
<%= form_with model: @query, url: users_path, method: :get do |f| %>
  <%= f.text_field :name %>
  <%= f.select :role, %w[admin user], include_blank: true %>
  <%= f.hidden_field :sort, value: @query.sort %>
  <%= f.submit "Search" %>
<% end %>
```

### `param_key`

Override the default param key:

```ruby
class UserSearch < Dex::Query
  param_key :q
  # params[:q][:name] instead of params[:user_search][:name]
end
```

### `model_name`

Derives from the class name by default; adapts when `param_key` is set. Anonymous classes fall back to `"Query"` (param key `"query"`).

### `to_params`

Returns a hash of non-nil prop values + current sort. `_Ref` props are skipped (mirroring `from_params`):

```ruby
query = UserSearch.new(name: "ali", sort: "-name")
query.to_params  # => { name: "ali", sort: "-name" }
```

### `persisted?`

Always returns `false` (queries are never persisted).

---

## Inheritance

Subclasses inherit props, filters, sorts, the default sort, the scope, context mappings, and the param key. They can add new declarations, override inherited filters, sorts, and the default sort, or replace the scope:

```ruby
class AdminUserSearch < UserSearch
  scope { User.where(admin: true) }  # replaces parent scope

  prop? :department, String
  filter :department
end
```

---

## Testing

Queries return standard scopes (`ActiveRecord::Relation` or `Mongoid::Criteria`). Test them with plain Minitest:

```ruby
class UserSearchTest < Minitest::Test
  def setup
    User.create!(name: "Alice", role: "admin", age: 30)
    User.create!(name: "Bob", role: "user", age: 25)
  end

  def test_filters_by_role
    result = UserSearch.call(role: %w[admin])
    assert_equal 1, result.count
    assert_equal "Alice", result.first.name
  end

  def test_contains_search
    result = UserSearch.call(name: "li")
    assert_equal 1, result.count
  end

  def test_sorting
    result = UserSearch.call(sort: "name")
    assert_equal %w[Alice Bob], result.map(&:name)
  end

  def test_default_sort
    result = UserSearch.call
    assert_equal "Bob", result.first.name  # -created_at = newest first
  end

  def test_scope_injection
    active = User.where(active: true)
    result = UserSearch.call(scope: active, role: %w[user])
    assert_equal 1, result.count
  end

  def test_from_params
    params = ActionController::Parameters.new(
      user_search: { q: "ali", sort: "-name" }
    )
    query = UserSearch.from_params(params)
    assert_equal "ali", query.q
    assert_equal "-name", query.sort
  end

  def test_to_params
    query = UserSearch.new(q: "ali", sort: "-name")
    assert_equal({ q: "ali", sort: "-name" }, query.to_params)
  end
end
```

---

## LLM Tools

To expose a query as an LLM-callable tool, see `TOOL.md`.
