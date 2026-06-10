# Dex::Query — LLM Reference

Compact reference for AI coding agents. Full docs: https://dex.razorjack.net/query/ · Source: https://github.com/razorjack/dexkit

Install with `rake dex:guides` or copy manually to `app/queries/AGENTS.md`.

---

## Reference Query

All examples below build on this query unless noted otherwise:

```ruby
class UserSearch < Dex::Query
  description "Search and filter users"

  scope { User.all }

  prop? :name,   String
  prop? :role,   _Array(String)
  prop? :age_min, Integer
  prop? :status, String
  prop? :tenant, String

  context tenant: :current_tenant

  filter :name,    :contains
  filter :role,    :in
  filter :age_min, :gte, column: :age
  filter :status

  sort :name, :created_at, default: "-created_at"
  sort(:relevance) { |scope| scope.order(Arel.sql("LENGTH(name)")) }
end
```

---

## App Base Class

Canonical path `app/queries/query.rb`, named `Query` — bare singular, no `Application` prefix. Subclasses: `class Employee::Query < Query`. Most queries inherit directly from `Dex::Query` until a shared concern (e.g., a tenant context mapping) shows up. Qualify on collision: `class MyApp::Query < Dex::Query`.

```ruby
# app/queries/query.rb
class Query < Dex::Query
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

### Custom Sorts

```ruby
sort(:relevance) { |scope| scope.order(Arel.sql("LENGTH(name)")) }
```

Custom sorts cannot use the `-` prefix (direction is baked into the block).

### Default Sort

```ruby
sort :name, :created_at, default: "-created_at"
sort default: "-created_at"   # standalone form, references a declared sort
```

Only one default per class; subclasses can override the inherited default. Applied when no sort is provided.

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

The injected scope is merged via `.merge` — model must match.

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
5. Coerces strings to typed values (Integer, Date, etc.) — drops uncoercible to nil
6. Skips `_Ref` typed props (must be passed as keyword overrides)
7. Drops invalid sort values (falls back to default)
8. Applies keyword overrides (pinned values)
9. Returns a query instance

### Controller Pattern

```ruby
class UsersController < ApplicationController
  def index
    query = UserSearch.from_params(params, scope: policy_scope(User))
    @users = pagy(query.resolve)
  end
end
```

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
      user_search: { name: "ali", sort: "-name" }
    )
    query = UserSearch.from_params(params)
    assert_equal "ali", query.name
    assert_equal "-name", query.sort
  end

  def test_to_params
    query = UserSearch.new(name: "ali", sort: "-name")
    assert_equal({ name: "ali", sort: "-name" }, query.to_params)
  end
end
```

---

## LLM Tools

To expose a query as an LLM-callable tool, see `TOOL.md`.
