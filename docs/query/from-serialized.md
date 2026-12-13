---
description: "Dex::Query.from_serialized – the strict query boundary: unknown keys, unparseable values, and invalid sorts raise Dex::InvalidInput."
---

# from_serialized

`from_serialized` is the strict sibling of [`from_params`](/query/rails#from_params). It builds a query from a flat serialized hash – an agent tool call, an API body, an MCP request – and nothing is silently dropped: every problem raises a typed `Dex::InvalidInput`.

```ruby
class Employee::Query < Dex::Query
  scope { Employee.all }
  prop? :role, String
  prop? :min_age, Integer
  filter :role
  filter(:min_age) { |scope, value| scope.where(age: value..) }
  sort :name, :age, default: "name"
end

Employee::Query.from_serialized(
  { "role" => "manager", "min_age" => "30", "sort" => "-age" }
).resolve
```

The signature is `from_serialized(hash, scope:)`, where `scope:` is optional. The hash owns query props and `sort`, keyed by String or Symbol – there is no `param_key` nesting, no direction-param folding, no blank-string leniency.

## Everything raises

All failures are `Dex::InvalidInput` – a subclass of `ArgumentError` carrying `path` and `expected`, and value-blind: the message names the path and the expected type, never the offending value.

| Input | `from_params` | `from_serialized` |
|---|---|---|
| Unknown key | ignored | raises |
| Same key as String and Symbol | last one wins | raises |
| Unparseable value (`"ten"` for Integer) | dropped | raises |
| Blank string for an optional Integer | clears the prop | raises |
| Blank string for an optional String | clears the prop | keeps `""` |
| Invalid sort token | falls back to default | raises |
| `sort: false` | falls back to default | raises (`nil` means the default) |
| Wrong-typed value (`[25]` for Integer) | dropped | raises |
| Value outside a constraint (`"0"` for `_Integer(1..)`) | dropped | raises |
| `coerce:` hook returns `nil` for a present value | dropped | raises |
| Invalid array element | that element dropped | raises at `$.name[index]` |
| Required external prop missing | raises | raises |

```ruby
Employee::Query.from_serialized({ "min_age" => "ten" })
# => raises Dex::InvalidInput:
#    "Employee::Query received an invalid value for :min_age.
#     Expected Nilable(Integer)."  (path: "$.min_age" – "ten" is never echoed)

Employee::Query.from_serialized({ "sort" => "salary" })
# => raises Dex::InvalidInput:
#    "Employee::Query received an invalid sort. Valid sorts:
#     :name, :age (prefix with \"-\" for descending)."
```

Wrong-shaped values never escape as `Literal::TypeError` – Literal's message echoes the value, so `from_serialized` converts every type failure into a value-blind `InvalidInput` first.

## Coercion

Values convert to their declared prop types with the same rules as `from_params` (see [Value conversion](/query/rails#value-conversion)): strings parse into `Integer`, `Float`, `Symbol`, `Date`, `Time`, `DateTime`, `BigDecimal`, `_Boolean` tokens, `_Union` members, and constrained types, and the per-prop `coerce:` hook takes precedence. The converted value is then checked against the declared type. The difference is failure mode: every failure raises instead of dropping.

Array props require an actual array. Dex converts each element using its declared type and reports failures at the element's index. For example, `_Array(_Nilable(_Boolean))` converts `["0", nil, "on"]` to `[false, nil, true]`.

```ruby
# Given prop? :ages, _Array(_Integer(1..))
Employee::Query.from_serialized({ "ages" => %w[25 30] })   # fine
Employee::Query.from_serialized({ "ages" => ["25", "x"] })
# => raises Dex::InvalidInput, path: "$.ages[1]"
Employee::Query.from_serialized({ "ages" => [25, 0] })
# => raises Dex::InvalidInput, path: "$.ages[1]" (constraint)
Employee::Query.from_serialized({ "ages" => "25" })
# => raises Dex::InvalidInput, path: "$.ages" (not an Array)
```

An explicit `nil` clears an optional prop; `nil` for a required prop is the same typed failure as any wrong-shaped value. A required external prop that the hash omits raises `Dex::InvalidInput` at its path (`$.name`). Required context-mapped and `_Ref` props are not external input: when ambient context does not supply them, the constructor raises its own `ArgumentError`.

## What is external input

Ref-backed props (`_Ref`) hold model instances and context-mapped props carry ambient identity – neither is external input. Both are excluded from the projection and rejected as unknown keys:

```ruby
class LeaveRequest::Query < Dex::Query
  scope { LeaveRequest.all }
  prop? :status, String
  prop? :employee_id, Integer
  context :employee_id
  filter :status
end

LeaveRequest::Query.from_serialized({ "employee_id" => 99 })
# => raises Dex::InvalidInput: unknown key "employee_id"
```

Ambient context still injects – the boundary rejects external attempts to set identity, not identity itself:

```ruby
Dex.with_context(employee_id: 7) do
  query = LeaveRequest::Query.from_serialized({ "status" => "pending" })
  query.employee_id  # => 7
end
```

## Injecting a scope

`scope:` narrows the query exactly as it does on `new` and `from_params`:

```ruby
LeaveRequest::Query.from_serialized(
  input, scope: current_department.leave_requests
).resolve
```

An explicit `scope: nil` raises `ArgumentError` – see [Scope injection](/query/#scope-injection).

## When to use which

`from_params` is for Rails controllers: user-facing search forms where a mistyped filter should degrade gracefully, not 500. `from_serialized` is for machine callers – agents, APIs, MCP servers – where silent dropping would hide bugs and every rejection should be a precise, relayable error. [Kiosk](/tooling/kiosk) query dispatch is built on it.
