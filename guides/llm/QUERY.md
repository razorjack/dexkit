# Dex::Query

Define a base scope, filters and sort orders. `call` returns a relation or criteria. `from_params` and `from_serialized` return a query instance that you can bind to a form or resolve. See the [query guide](https://dex.razorjack.net/query/).

## Searching users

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

Use a base query for shared context, scope or filters.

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

Reserved prop names: `scope`, `sort`, `sort_name`, `sort_direction`, `resolve`, `call`, `with`, `from_params`, `to_params`, `param_key`, `to_model`, `to_key`, `to_param`, `to_partial_path`.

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

Queries extend `Registry` – same API as Operation, Event, and Form:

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

String strategies escape input wildcards. Active Record uses Arel `matches` and the database collation affects case sensitivity. Mongoid uses case-insensitive regular expressions.

### Column Mapping

Map a prop name to a different column:

```ruby
prop? :age_min, Integer
filter :age_min, :gte, column: :age
```

### Multi-Column (OR)

Use `columns:` to match any of several columns with the same input.

```ruby
filter :q,     :contains, columns: [:name, :email, :nickname]
filter :owner, :eq,       columns: [:owner_id, :delegate_id]
filter :ids,   :in,       columns: [:primary_id, :secondary_id]
```

Use `:eq`, `:contains`, `:starts_with`, `:ends_with`, `:in`, `:gt`, `:gte`, `:lt` or `:lte` with `columns:`. For negation, use a block that specifies which columns must differ.

### Custom Filter Blocks

Inside a filter block you can read props directly. Return a scope, or `nil` to keep the current scope.

```ruby
prop? :search, String
filter(:search) do |scope, value|
  sanitized = ActiveRecord::Base.sanitize_sql_like(value)
  scope.where("name LIKE ? OR email LIKE ?", "%#{sanitized}%", "%#{sanitized}%")
end
```

### Nil Skipping

- Optional props (`prop?`) skip their filter when nil or an empty Array/Set (nothing selected = no constraint), including block filters
- A required prop's empty list reaches a block filter, so `prop :ids, _Array(Integer)` with `where(id: ids)` matches nothing for `[]`
- `:in` / `:not_in` skip an empty list for any prop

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

Column and compound sorts use `reorder`, so they replace any order from the `scope` block. Without a sort, the scope's order stays. Custom sort blocks receive the scope with its order intact.

`query.sort_name` (`:created_at`) and `query.sort_direction` (`:asc`/`:desc`) split the current sort for table headers; both are `nil` when unsorted. A one-argument custom sort reports `:asc`.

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

A one-argument block defines a fixed direction and rejects a leading `-`. Add a second parameter to receive a boolean indicating descending order.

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

Dex intersects the injected scope with the final result after filtering and sorting. Both scopes must query the same model. Keep the result queryable so Dex can apply the restriction.

Omit `scope:` to start with the base scope. Passing `nil` or `false` raises `ArgumentError` on all four entry points. Use `Model.none` for an empty result.

### Instance Usage

```ruby
query = UserSearch.new(name: "ali", sort: "-name")
query.name    # => "ali"
query.sort    # => "-name"
result = query.resolve
```

### `with`

Returns a copy with some props or the sort replaced. The injected scope and the other values carry over.

```ruby
query.with(status: "active").resolve
query.with(status: nil, sort: "-created_at").to_params
```

`nil` clears a prop, `sort: nil` returns to the default. The copy is built from the original constructor input, so coercion blocks and defaults apply once. Unknown keys raise `ArgumentError`. `scope:` raises too – the injected scope may carry authorization, so build a new query instead.

---

## Rails search forms with `from_params`

Extracts, coerces, and validates params from a controller:

```ruby
UserSearch.from_params(params)
UserSearch.from_params(params, scope: current_team.users)
UserSearch.from_params(params, scope: current_team.users, project: current_project)
```

### What it does

1. Extracts the nested hash from `params[param_key]` (e.g., `params[:user_search]`); falls back to flat params if the nested key is absent
2. Extracts `sort` from that hash
3. Strips surrounding whitespace from strings (scalars, array elements and `sort`); a coerce hook receives the stripped value
4. Turns blank or whitespace-only strings into nil for optional props (a blank field explicitly clears the value, overriding any prop default; absent params leave defaults intact)
5. Compacts array blanks (`["admin", " "]` → `["admin"]`)
6. Converts each value to the declared type (see Value Conversion). An invalid scalar is omitted so the prop default applies. Invalid array elements are dropped individually.
7. Skips `_Ref` typed props (must be passed as keyword overrides)
8. Drops invalid sort values (falls back to default)
9. Applies keyword overrides (pinned values, passed to `new` unconverted – a wrong-typed override still raises)
10. Raises `Dex::InvalidInput` (path `$.name`) when a required external prop is still missing; context-mapped and `_Ref` props are left to the constructor
11. Returns a query instance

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

For links that send a separate direction, declare its parameter name. Dex normally reads the direction from the sort name, for example `"-email"`.

```ruby
class UserSearch < Dex::Query
  sort_param direction: :direction
  sort :email
end
# ?user_search[sort]=email&user_search[direction]=desc => sort "-email"
```

`desc` selects descending order regardless of case. Other values leave it ascending. An invalid combination falls back to the default. With `sort_param`, `to_params` writes the same two params back: `{ sort: "email", direction: "desc" }`. The direction param can't be named `sort` or share a prop's name; either declaration order raises `ArgumentError`.

### Custom Coercion

For non-default formats, declare a `coerce:` hook on the prop – it runs instead of the built-in parser for String input:

```ruby
prop? :since, Date, coerce: ->(raw) { Date.strptime(raw, "%m/%d/%Y") }
```

The hook's result is type-checked like a built-in parse. Returning `nil`, raising `ArgumentError`/`TypeError`, or returning a wrong-typed value is a conversion failure: `from_params` drops the value (the default applies), `from_serialized` raises at its path. For `_Array` props the proc runs per element. The proc runs at the params boundary only. Validated as callable at declaration; inherited by subclasses.

---

## API searches with `from_serialized`

A malformed filter raises `Dex::InvalidInput` with the location and expected type. Use this method when ignoring a typo could broaden an export or search.

```ruby
UserSearch.from_serialized({ "role" => ["admin"], "sort" => "-name" })
UserSearch.from_serialized({ role: ["admin"] }, scope: current_team.users)
# => query instance; chain .resolve
```

Supply a flat hash of filter arguments.

- No `param_key` nesting, no direction folding, no blank-string leniency.
- Accepts only query props + `sort`. Unknown keys, duplicate String/Symbol keys, and non-String/Symbol keys raise.
- Dex rejects context-mapped fields and model references as unknown keys. Supply context with `Dex.with_context`.

- Dex validates JSON values and converts each field to its declared type. Array props require an actual array. Errors identify the field or element, for example `$.role[1]`, and omit the submitted value.

- Invalid sorts raise (listing valid sorts) instead of falling back to the default; `sort: false` is invalid, `sort: nil` means the default.
- Explicit `nil` clears an optional prop; `nil` for a required prop is the same typed failure. An omitted required external prop raises at `$.name`.
- Pass `scope:` separately. An invalid scope or missing required context or reference can raise `ArgumentError`.

`Dex::Kiosk` query items dispatch through `from_serialized` – see `TOOL.md`.

---

## Form Binding

Queries work with `form_with` for search forms:

```ruby
# Controller
@query = UserSearch.from_params(params)

```

```erb
<%= form_with model: @query, url: users_path, method: :get do |f| %>
  <%= f.text_field :q %>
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
# with sort_param direction: :direction
query.to_params  # => { name: "ali", sort: "name", direction: "desc" }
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
