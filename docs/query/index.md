---
description: "Dex::Query defines filters and sorts for an Active Record relation or Mongoid criteria. Use the same search from Rails forms and Ruby code."
---

# Dex::Query

Put the filters and sort orders for a search in a query class. The controller supplies the records the user may see. Other callers can use the same search with their own scopes.

## Quick start

```ruby
class Employee::Query < Dex::Query
  description "Search and filter employees"

  scope { Employee.all }

  prop? :name, String
  prop? :role, _Array(String)
  prop? :status, String
  prop? :tenant, String

  context tenant: :current_tenant

  filter :name, :contains
  filter :role, :in
  filter :status

  sort :name, :created_at, default: "-created_at"
end
```

```ruby
employees = Employee::Query.call(name: "ali", role: %w[admin], sort: "name")
employees.each { |e| puts e.name }
```

`call` returns an Active Record relation or Mongoid criteria. You can add conditions, paginate or count the results before loading records.

## Scope

Define the starting set of records with `scope`. The block can read the query's props.

```ruby
class LeaveRequest::Query < Dex::Query
  scope { department.leave_requests.where(archived: false) }

  prop :department, _Ref(Department)
  prop? :status, String
  filter :status
end
```

## Properties

Use `prop` for required arguments and `prop?` for optional ones. A `_Ref` accepts a model reference.

```ruby
prop :department, _Ref(Department)   # required model reference
prop? :name, String                  # optional string
prop? :roles, _Array(String)         # optional array
prop? :salary_min, Integer           # optional integer
```

Properties become instance methods with public readers by default.

Reserved names that can't be used as props: `scope`, `sort`, `sort_name`, `sort_direction`, `resolve`, `call`, `with`, `from_params`, `to_params`, `param_key`, plus the ActiveModel form-binding methods `to_model`, `to_key`, `to_param`, and `to_partial_path`.

## Description

The optional `description` appears in the query export. Subclasses inherit it.

```ruby
class Employee::Query < Dex::Query
  description "Search and filter employees"
end

Employee::Query.description  # => "Search and filter employees"
```

## Context

Use `context` to fill in omitted arguments from `Dex.context`.

```ruby
class Employee::Query < Dex::Query
  scope { Employee.all }

  prop? :tenant, String
  prop? :locale, Symbol
  context tenant: :current_tenant
  context :locale

  filter :tenant
end
```

```ruby
Dex.with_context(current_tenant: "acme", locale: :en) do
  Employee::Query.call(name: "ali")  # tenant and locale auto-filled
end
```

Explicit keyword arguments always win over ambient context. Inheritance merges parent and child mappings. `context_mappings` returns the full mapping hash for introspection.

## Registry & Export

Dex registers named query classes when they load.

```ruby
Dex::Query.registry  # => frozen Set of all named Query subclasses
```

Export a query or the entire registry.

```ruby
Employee::Query.to_h
# => { name: "Employee::Query",
#      description: "...", props: {...},
#      filters: [...], sorts: [...],
#      context: {...} }

Employee::Query.to_json_schema
# => JSON Schema (Draft 2020-12) with properties, required, additionalProperties

Dex::Query.export(format: :hash)         # sorted array of all query to_h
Dex::Query.export(format: :json_schema)  # sorted array of all query schemas
```

## Calling queries

```ruby
# Class-level – returns a relation
Employee::Query.call(name: "ali", sort: "-created_at")

# Shortcuts
Employee::Query.count(role: %w[admin])
Employee::Query.exists?(name: "Alice")
Employee::Query.any?(status: "active")

# Two-step – useful when you need the query instance
query = Employee::Query.new(name: "ali", sort: "-name")
query.name   # => "ali"
query.sort   # => "-name"
result = query.resolve
```

## Deriving a query with `with`

`with` returns a copy of the query with some props or the sort replaced. The injected scope and every other value carry over, so one search can produce variants for tabs, counts or links.

```ruby
query = Employee::Query.from_params(params, scope: policy_scope(Employee))

query.with(status: "active").resolve
query.with(status: nil).resolve.count
query.with(sort: "-salary").to_params
```

Dex builds the copy from the original constructor input, so coercion blocks and defaults run once. Pass `nil` to clear a prop, or `sort: nil` to return to the default sort. Unknown keys raise `ArgumentError`, and so does `scope:` – an injected scope often carries authorization, so a copy can't replace it. Build a new query for a different scope.

## Scope injection

Pass `scope:` to restrict a search to a department, tenant or policy scope.

```ruby
Employee::Query.call(scope: current_department.employees, name: "ali")
```

Dex applies this restriction after filtering and sorting. A row must belong to both the query result and the supplied scope. Even if a custom filter starts over from `Employee.all`, the example returns only employees in the current department.

Both scopes must query the same model. Returning an array from a filter or sort prevents Dex from applying the restriction. Either mistake raises `ArgumentError`.

Passing `scope: nil` or `scope: false` to `new`, `call`, `from_params` or `from_serialized` raises `ArgumentError`. This catches a missing return value from a policy or an expression such as `current_department&.employees` when no department exists.

```ruby
Employee::Query.call(scope: nil)
# => ArgumentError: Employee::Query received scope: nil. Omit scope:
#    to query the base scope, or pass a queryable scope (use `.none`
#    to return no rows).
```

Omit `scope:` to start with the base scope. Pass `Employee.none` to return no records. If a department is optional, choose the fallback explicitly.

```ruby
scope = department ? department.employees : Employee.all
Employee::Query.call(scope: scope, name: "ali")
```

If a query needs that choice on every call, declare a prop and make the choice in the query's own `scope` block.

## Inheritance

A subclass inherits props, filters, sorts, the default sort, scope, context mappings and parameter key. It can replace the scope and override inherited filters and sorts.

```ruby
class Employee::AdminQuery < Employee::Query
  scope { Employee.where(role: "admin") }

  prop? :department, String
  filter :department
end
```

Subclass declarations never affect the parent.

If a subclass makes a prop optional with `prop?`, the inherited filter skips `nil` values.



A replacement sort must still support the default. For example, a one-argument block cannot handle a default of `"-name"`. Change the default first or supply `default:` in the replacement declaration.

## Your app's Query base class

When several queries use the same tenant, put the context mapping in a base class.

```ruby
# app/queries/query.rb
class Query < Dex::Query
  prop :tenant, _Ref(Tenant)   # a context mapping needs a declared prop
  context tenant: :current_tenant
end

# app/queries/employee/query.rb
class Employee::Query < Query
  scope { Employee.all }
  # ...
end
```

## Further reading

See [Rails integration](/query/rails) for search forms and [serialized input](/query/from-serialized) for API requests. The [recipes](/query/recipes/) cover associations, full-text search and composing queries.
