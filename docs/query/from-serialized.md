---
description: "Dex::Query.from_serialized checks API input and reports invalid fields with their paths. Compare its behavior with Rails search forms."
---

# from_serialized

Use `from_serialized` when dropping an invalid filter could return the wrong records. It returns a query instance. Call `resolve` to get the relation.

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

Supply a flat hash with string or symbol keys for filters and `sort`. Use `"-name"` for descending order. Pass `scope:` separately. Rails form nesting and separate direction parameters belong to [`from_params`](/query/rails#from_params).

## Invalid input

Invalid external fields raise `Dex::InvalidInput`, a subclass of `ArgumentError`. Inspect `path` and `expected` for the location and expected type. Dex omits the submitted value from the diagnostic. An invalid application scope or a missing required reference or context value can raise `ArgumentError` separately.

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

## Coercion

Dex uses the [same conversions as Rails search forms](/query/rails#value-conversion), including any custom `coerce:` hook. It checks each result against the declared type.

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

`nil` clears an optional field. A missing or invalid required external field raises `Dex::InvalidInput` at the field's path.

## What is external input

Dex rejects `_Ref` and context-mapped props as unknown keys in the input hash. The application supplies those values.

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

The query can still read the employee ID from `Dex.context`.

```ruby
Dex.with_context(employee_id: 7) do
  query = LeaveRequest::Query.from_serialized({ "status" => "pending" })
  query.employee_id  # => 7
end
```

## Injecting a scope

Pass a scope to limit which rows the query can return.

```ruby
LeaveRequest::Query.from_serialized(
  input, scope: current_department.leave_requests
).resolve
```

An explicit `scope: nil` raises `ArgumentError` – see [Scope injection](/query/#scope-injection).
