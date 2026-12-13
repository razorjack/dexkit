---
description: Dex::Query — declarative query objects for ActiveRecord and Mongoid with typed filters, sorting, scope composition, and params coercion.
---

# Dex::Query

Query objects that turn filtering and sorting into a clean, declarative API. Define your scope, declare filters with built-in strategies, add sort columns – and get back a composable relation ready for pagination.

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

`call` returns a queryable scope (ActiveRecord relation or Mongoid criteria) – lazy, chainable, ready for `.limit`, `.offset`, or your pagination gem of choice.

## Scope

Every query needs a base scope. The block is evaluated in instance context, so props are accessible:

```ruby
class LeaveRequest::Query < Dex::Query
  scope { department.leave_requests.where(archived: false) }

  prop :department, _Ref(Department)
  prop? :status, String
  filter :status
end
```

## Properties

Same `prop` / `prop?` / `_Ref` DSL as Operation and Event – powered by Literal:

```ruby
prop :department, _Ref(Department)   # required model reference
prop? :name, String                  # optional string
prop? :roles, _Array(String)         # optional array
prop? :salary_min, Integer           # optional integer
```

Properties become instance methods with public readers by default.

Reserved names that can't be used as props: `scope`, `sort`, `resolve`, `call`, `from_params`, `to_params`, `param_key`, plus the ActiveModel form-binding methods `to_model`, `to_key`, `to_param`, and `to_partial_path`.

## Description

Document query intent with a human-readable description:

```ruby
class Employee::Query < Dex::Query
  description "Search and filter employees"
end

Employee::Query.description  # => "Search and filter employees"
```

Descriptions are optional, inherited by subclasses, and included in export output.

## Context

Queries support the same `context` DSL as Operation, Event, and Form. Map props to ambient context keys so they auto-fill from `Dex.with_context`:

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

Queries extend `Registry` – the same system as Operation, Event, and Form:

```ruby
Dex::Query.registry  # => frozen Set of all named Query subclasses
```

Export individual queries or bulk-export the entire registry:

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

## Scope injection

Narrow the base scope at call time without modifying the query class:

```ruby
Employee::Query.call(scope: current_department.employees, name: "ali")
```

The result is the intersection of the query's own result and the injected scope – a row is returned only if both include it. Dex applies the injected scope last, after filters and sort, so a custom filter or sort block that returns a different relation still cannot return rows outside it. That makes `scope:` safe for tenancy and authorization scopes such as `policy_scope(Employee)`.

Both scopes must query the same model – a mismatch raises `ArgumentError`. When a scope is injected, filter and sort blocks must return a queryable scope; a block that returns an Array raises `ArgumentError`.

An explicit `scope: nil` or `scope: false` raises `ArgumentError` on `new`, `call`, `from_params`, and `from_serialized`. A policy scope that returns `nil`, or `current_department&.employees` with no department, would otherwise return every row:

```ruby
Employee::Query.call(scope: nil)
# => ArgumentError: Employee::Query received scope: nil. Omit scope:
#    to query the base scope, or pass a queryable scope (use `.none`
#    to return no rows).
```

Omit `scope:` to query the base scope, and pass `Employee.none` to return no rows. When narrowing is optional, spell out both branches:

```ruby
scope = department ? department.employees : Employee.all
Employee::Query.call(scope: scope, name: "ali")
```

If a query needs that choice on every call, declare a prop and make the choice in the query's own `scope` block.

## Inheritance

Subclasses inherit props, filters, sorts, the default sort, the scope, context mappings, and the param key. They can add new declarations, override inherited filters, sorts, and the default sort, or replace the scope:

```ruby
class Employee::AdminQuery < Employee::Query
  scope { Employee.where(role: "admin") }

  prop? :department, String
  filter :department
end
```

Subclass declarations never affect the parent.

Inherited filters follow the effective prop: when a subclass redeclares a required prop as `prop?`, the inherited filter skips `nil` like any optional filter. A subclass that redeclares the sort its default refers to must keep that default valid – replacing a column sort with a one-argument block while the default is `"-name"` raises `ArgumentError`. Pass `default:` in the same declaration, or declare `sort default: ...` first.

## Your app's Query base class

When several queries share configuration – a tenant context mapping, a shared filter, a base scope contract – hoist it onto a shared base. The canonical home is `app/queries/query.rb`, named just `Query`:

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

`class Employee::Query < Query` resolves unambiguously – `< Query` evaluates in empty lexical scope and finds top-level `::Query`. Most apps don't need this base – inherit directly from `Dex::Query` until a shared concern shows up.

## Recipes

For patterns the built-in strategies don't cover – composing sub-searches, cross-collection lookups, full-text search, accent-insensitive matching, association joins – see the [Query recipes](/query/recipes/). They're copy-ready compositions of the public API, kept out of core so the surface stays closed and portable.
