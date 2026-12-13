---
description: Dex::Query in Rails — parse controller params with from_params, bind to search forms, and persist filter state across requests.
---

# Rails Integration

Queries integrate with Rails forms and controllers through ActiveModel compatibility – `model_name`, `to_params`, and the `from_params` boundary method.

## Controller pattern

```ruby
class EmployeesController < ApplicationController
  def index
    @query = Employee::Query.from_params(params, scope: policy_scope(Employee))
    @employees = pagy(@query.resolve)
  end
end
```

## from_params

`from_params` handles the messy work of extracting search parameters from a controller request:

```ruby
Employee::Query.from_params(params)
Employee::Query.from_params(params, scope: current_department.employees)
Employee::Query.from_params(
  params,
  scope: current_department.employees,
  department: current_department
)
```

`scope:` is optional, but an explicit `nil` raises `ArgumentError` instead of running unscoped – see [Scope injection](/query/#scope-injection).

Here's what it does, in order:

1. **Extracts** the nested hash from `params[param_key]` (e.g., `params[:employee_query]`). Falls back to flat params if the key is missing.
2. **Pulls out** the `sort` value and validates it against declared sorts. Invalid sorts are silently dropped (falls back to default).
3. **Strips** blank strings to `nil` for optional props – a blank field explicitly clears the value, overriding any prop default. Absent params are left alone, so prop defaults still apply.
4. **Compacts** array blanks – `["admin", ""]` becomes `["admin"]`.
5. **Converts** each value to its declared type (see [Value conversion](#value-conversion)). A value that doesn't convert is dropped as if it were absent, so the prop default applies; an invalid array element is dropped on its own.
6. **Skips** `_Ref` typed props entirely – they must be passed as keyword overrides. This prevents ID injection from user input.
7. **Merges** keyword overrides last, so controller-pinned values always win. Overrides are passed to `new` as given, so a wrong-typed override still raises.
8. **Checks** required props: a required external prop that is still missing (absent, or dropped as malformed) raises `Dex::InvalidInput` with `path: "$.name"`. Context-mapped and `_Ref` props are not external input, so their absence is left to the constructor.
9. **Returns** a query instance (not a relation – call `.resolve` to execute).

## Value conversion

`from_params` and [`from_serialized`](/query/from-serialized) convert values with the same rules; only the failure handling differs – `from_params` drops, `from_serialized` raises. For String input:

| Declared type | Accepted input |
|---|---|
| `Integer`, `Float`, `BigDecimal` | numeric strings (`Integer` is base 10) |
| `Symbol` | any string |
| `Date`, `Time`, `DateTime` | strings their `parse` understands |
| `_Boolean` | `1`, `true`, `on` / `0`, `false`, `off`, case-insensitive |
| `_Union(...)` | the first member the string converts to (`"fast"` → `:fast` for `_Union(:fast, :full)`) |
| constrained types such as `_Integer(1..)` | the base type's input, then the constraint is checked (`"0"` fails) |

A `coerce:` hook replaces the built-in parser. Whatever produced the value, the declared type is checked afterwards, and `nil` from a present value counts as a failure. Non-String input must already match the type, so `false` stays `false` and `[25]` for an `Integer` prop fails. Ordinary `new` / `call` kwargs never go through this conversion.

## Sort direction param

Query encodes sort direction in the token itself (`sort: "-email"`). But the dominant Rails sortable-header idiom sends sort and direction as two separate params. `sort_param direction:` teaches `from_params` to read the direction param and fold it into the signed token:

```ruby
class Employee::Query < Dex::Query
  sort_param direction: :direction
  sort :name, :salary
end
```

```
?employee_query[sort]=salary&employee_query[direction]=desc
# => sort "-salary"
```

`desc` (case-insensitive) signs the token; `asc`, an absent param, or any other value leaves it ascending. An invalid combination – `desc` on a one-argument custom sort, for instance – fails validation and falls back to the default, same as any other invalid sort. Subclasses inherit the setting like `param_key`.

This is purely a second input encoding. The sort surface is unchanged: you still declare the same sorts, and `to_params` still emits the signed token.

## Custom coercion

The built-in `Date.parse` only understands ISO-ish formats, so a localized input like `12/31/2020` gets dropped, taking its filter with it.

Declare a `coerce:` hook on the prop to handle non-default formats. It runs instead of the built-in parser for String input:

```ruby
class Order::Query < Dex::Query
  scope { Order.all }

  prop? :since, Date, coerce: ->(raw) { Date.strptime(raw, "%m/%d/%Y") }
  filter(:since) { |scope, value| scope.where("placed_at >= ?", value) }
end
```

The hook's result is type-checked like a built-in parse. Returning `nil`, raising `ArgumentError` or `TypeError`, or returning a wrong-typed value is a failed conversion: `from_params` drops the value so the prop default applies (and a malformed param never crashes the controller), while `from_serialized` raises `Dex::InvalidInput` at the value's path. For an `_Array` prop the hook runs on each element. The hook is validated as callable at declaration time and inherited by subclasses.

The hook only fires at the params boundary. A value passed straight to `.new` or `.call` is already typed and skips coercion entirely.

## Search forms

Queries work with `form_with` for search forms:

```erb
<%= form_with model: @query, url: employees_path, method: :get do |f| %>
  <%= f.text_field :name, placeholder: "Search by name" %>
  <%= f.select :status, %w[active inactive], include_blank: "Any status" %>
  <%= f.hidden_field :sort, value: @query.sort %>
  <%= f.submit "Search" %>
<% end %>
```

## param_key

By default, the param key derives from the class name (`Employee::Query` → `employee_query`). Override it when you want shorter URLs:

```ruby
class Employee::Query < Dex::Query
  param_key :q
  # params[:q][:name] instead of params[:employee_query][:name]
end
```

Subclasses inherit the parent's `param_key` and can override it with their own.

## to_params

Returns a hash of non-nil prop values plus the current sort – useful for generating links that preserve search state. `_Ref` props are skipped, mirroring `from_params` (they're controller territory, not URL state):

```ruby
query = Employee::Query.new(name: "ali", sort: "-name")
query.to_params  # => { name: "ali", sort: "-name" }
```

```erb
<%= link_to "Sort by name", employees_path(@query.to_params.merge(sort: "name")) %>
```

## model_name

Derived from the class name by default. When `param_key` is set explicitly, `model_name` adapts to match. Anonymous classes fall back to `"Query"`.
