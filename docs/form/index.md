---
description: "Dex::Form validates submitted fields and nested records with Active Model. Render errors in Rails and decide how to save valid input."
---

# Dex::Form

An employee onboarding form might collect a name, an email address and a home address in one submission. Use `Dex::Form` to validate those fields together, even if they belong to different models.

## Quick Start

```ruby
class Employee::Form < Dex::Form
  description "Employee onboarding form"

  field :email, :string
  field :first_name, :string
  field :last_name, :string
  field :locale, :string
  field? :notes, :string

  context :locale

  normalizes :email, with: ->(email) { email&.strip&.downcase.presence }

  nested_one :address do
    field :street, :string
    field :city, :string
    field? :apartment, :string
  end
end
```

```ruby
Dex.with_context(locale: "en") do
  form = Employee::Form.new(
    email: "  ALICE@EXAMPLE.COM  ",
    first_name: "Alice",
    last_name: "Smith",
    address: { street: "123 Main", city: "NYC" }
  )

  form.email        # => "alice@example.com" (normalized)
  form.locale       # => "en" (from ambient context)
  form.valid?       # => true (required fields auto-validated)
  form.to_h      # => { email: "alice@example.com", first_name: "Alice", ... }
end

Employee::Form.to_json_schema
# => { type: "object", properties: { ... }, required: [...] }
```

## What happens on submission

Dex uses Active Model to cast the submitted values. `field` adds a presence check and `field?` makes the field optional. A missing email leaves you with a form you can render again. Call `valid?` to populate `errors`.

Casting can change or discard the original text. If you need to show exactly what someone typed, declare a string field and validate its format before converting it.

`form.to_h` includes the values of nested forms. `Employee::Form.to_json_schema` describes the fields declared on the class. Neither saves a record. Define [`save`](/form/conventions) in the application or pass the validated values to an operation.

## Your app's Form base class

Put validators or context mappings shared by several forms in a base class.

```ruby
# app/forms/form.rb
class Form < Dex::Form
  # shared configuration
end

# app/forms/employee/form.rb
class Employee::Form < Form
  field :email, :string
  # ...
end
```

If `Form` is already defined, use a name such as `ApplicationForm`.

## What's next

- [Fields & Normalization](/form/attributes) – declaring fields, type casting, and transforming values
- [Validation](/form/validation) – presence, format, uniqueness, and custom validators
- [Nested Forms](/form/nesting) – `nested_one`, `nested_many`, `_destroy`, error propagation
- [Rails Integration](/form/rails) – `form_with`, `fields_for`, controllers
- [Conventions](/form/conventions) – `.for`, `#save`, and working with `Dex::Operation`
