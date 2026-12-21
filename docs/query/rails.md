---
description: "Dex::Query.from_params reads search fields from a Rails request. Bind the query to a form, convert values and preserve filters in links."
---

# Rails Integration

Build a query with `from_params` and keep it for `form_with`. Call `resolve` to get the matching records.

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

Pass the Rails parameters and any arguments your controller supplies directly.

```ruby
Employee::Query.from_params(params)
Employee::Query.from_params(params, scope: current_department.employees)
Employee::Query.from_params(
  params,
  scope: current_department.employees,
  department: current_department
)
```

Omit `scope:` to use the base scope. Passing `nil` raises `ArgumentError`. See [Scope injection](/query/#scope-injection).

Dex reads `params[param_key]`, falling back to flat params if the key is absent. An unknown sort falls back to the default. For filter values, the differences between a missing field, a blank field and a typo matter.

- Dex strips surrounding whitespace from string values, including array elements and `sort`. `" ali "` becomes `"ali"`.

- An absent field keeps its default. A blank or whitespace-only string clears an optional field to `nil` even if it has a default.

- If [conversion](#value-conversion) fails, Dex drops the invalid value and keeps the default. For arrays it removes blank strings and invalid elements individually.

- Supply `_Ref` values as keyword arguments. Controller overrides take precedence and go directly to the constructor, which checks their types.

- If a required external prop is still missing, Dex raises `Dex::InvalidInput` with a path such as `$.name`. The constructor checks required references and context values.

## Value conversion

`from_params` and [`from_serialized`](/query/from-serialized) use the same conversions for string values. The former drops invalid values. The latter raises.

| Declared type | Accepted input |
|---|---|
| `Integer`, `Float`, `BigDecimal` | numeric strings (`Integer` is base 10) |
| `Symbol` | any string |
| `Date`, `Time`, `DateTime` | strings their `parse` understands |
| `_Boolean` | `1`, `true`, `on` / `0`, `false`, `off`, case-insensitive |
| `_Union(...)` | the first member the string converts to (`"fast"` → `:fast` for `_Union(:fast, :full)`) |
| constrained types such as `_Integer(1..)` | the base type's input, then the constraint is checked (`"0"` fails) |

A `coerce:` hook can replace the parser. Dex checks the result against the declared type.

## Sort direction param

By default `sort: "-email"` means descending email order. If your table headers send the column and direction separately, declare the parameter name with `sort_param`.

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

The direction param can't be named `sort` or share a prop's name. Dex recognizes `desc` regardless of case. Other values leave the column ascending. An invalid combination, such as `desc` on a one-argument custom sort, falls back to the default sort. Subclasses inherit this setting. [`to_params`](#to-params) writes the same two params back.

`sort_name` and `sort_direction` give a table header what it needs to mark the active column and link to the opposite direction.

```erb
<% next_direction = @query.sort_direction == :asc ? "desc" : "asc" %>
<%= link_to "Salary", employees_path(
      @query.to_params.merge(sort: "salary", direction: next_direction)
    ) %>
<%= "▲" if @query.sort_name == :salary && @query.sort_direction == :asc %>
```

## Custom coercion

For a form that expects dates such as `12/31/2020`, specify the format explicitly. The hook receives the value after Dex strips its surrounding whitespace. Dex uses `coerce:` to parse strings for that prop.

```ruby
class Order::Query < Dex::Query
  scope { Order.all }

  prop? :since, Date, coerce: ->(raw) { Date.strptime(raw, "%m/%d/%Y") }
  filter(:since) { |scope, value| scope.where("placed_at >= ?", value) }
end
```

For arrays, the hook runs on each element. Returning `nil` or a value of the wrong type, or raising `ArgumentError` or `TypeError`, counts as a failed conversion. `from_params` drops the value. `from_serialized` raises `Dex::InvalidInput` at its path.

Dex checks that the hook is callable when you declare the prop. Subclasses inherit the hook. `new` and `call` expect typed values and skip conversion.

## Search forms

Use the query instance as the model for `form_with`.

```erb
<%= form_with model: @query, url: employees_path, method: :get do |f| %>
  <%= f.text_field :name, placeholder: "Search by name" %>
  <%= f.select :status, %w[active inactive], include_blank: "Any status" %>
  <%= f.hidden_field :sort, value: @query.sort %>
  <%= f.submit "Search" %>
<% end %>
```

## param_key

The class name determines the default key. For example, `Employee::Query` uses `employee_query`. Set `param_key` to shorten the URL.

```ruby
class Employee::Query < Dex::Query
  param_key :q
  # params[:q][:name] instead of params[:employee_query][:name]
end
```

Subclasses inherit the parent's `param_key` and can override it with their own.

## to_params

Use `to_params` to keep non-nil filters and the current sort in pagination links.

```ruby
query = Employee::Query.new(name: "ali", sort: "-name")
query.to_params  # => { name: "ali", sort: "-name" }
```

With a [direction param](#sort-direction-param), the sort goes out as two values that `from_params` reads back.

```ruby
query.to_params  # => { name: "ali", sort: "name", direction: "desc" }
```

To link to a variant of the current search, build it with [`with`](/query/#deriving-a-query-with-with) first.

```ruby
employees_path(@query.with(status: "active").to_params)
```

```erb
<%= link_to "Sort by name", employees_path(@query.to_params.merge(sort: "name")) %>
```

## model_name

Derived from the class name by default. When `param_key` is set explicitly, `model_name` adapts to match. Anonymous classes fall back to `"Query"`.
