---
description: "Dex::Form checks submitted values with Active Model validators. Add cross-field checks, conditional requirements and database uniqueness checks."
---

# Validation

Use Active Model validators for individual fields. For a rule that involves several fields, add a validation method.

## Standard validators

```ruby
class Employee::Form < Dex::Form
  field :email, :string
  field :name, :string
  field? :age, :integer
  field :role, :string

  validates :email, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :name, length: { minimum: 2, maximum: 100 }
  validates :age, numericality: { greater_than: 0 }, allow_nil: true
  validates :role, inclusion: { in: %w[admin user] }
end
```

## Checking validity

```ruby
form = Employee::Form.new(email: "", name: "A")

form.valid?    # => false
form.invalid?  # => true

form.errors[:email]         # => ["can't be blank", "is invalid"]
form.errors[:name]          # => ["is too short (minimum is 2 characters)"]
form.errors.full_messages
# => ["Email can't be blank", "Email is invalid", ...]
```

## Custom validators

```ruby
class Leave::RequestForm < Dex::Form
  field :start_date, :date
  field :end_date, :date

  validate :end_date_after_start_date

  private

  def end_date_after_start_date
    return if start_date.blank? || end_date.blank?
    errors.add(:end_date, "must be after start date") if end_date <= start_date
  end
end
```

## Validation contexts

```ruby
class Product::Form < Dex::Form
  field :title, :string
  field? :description, :string

  validates :description, presence: true, on: :launch
end

form = Product::Form.new(title: "Draft")
form.valid?          # => true (description not required)
form.valid?(:launch) # => false (description required for launch)
```

A presence validator with a condition or validation context leaves the requirement from `field` in place.

```ruby
class Product::Form < Dex::Form
  field :title, :string
  validates :title, presence: true, on: :publish
end

Product::Form.new.valid?          # => false
Product::Form.new.valid?(:publish) # => false
```

If a field is required only in a particular context, use `field?` with a presence validator for that context.

## Uniqueness

The uniqueness validator checks for an existing record with the submitted value.

```ruby
class Employee::Form < Dex::Form
  model Employee

  field :email, :string
  validates :email, uniqueness: true
end
```

The validator queries the model declared with `model` to check for duplicates. When the form has a `record` (editing an existing entry), that record is automatically excluded from the check.

### Options

| Option | Description | Example |
|--------|-------------|---------|
| `model:` | Explicit model class (overrides `model` DSL) | `uniqueness: { model: Employee }` |
| `attribute:` | Column name when it differs from the form attribute | `uniqueness: { attribute: :email }` |
| `scope:` | Scope the check to other attributes | `uniqueness: { scope: :tenant_id }` |
| `case_sensitive:` | Case-insensitive comparison (`LOWER()` on ActiveRecord, regex on Mongoid) | `uniqueness: { case_sensitive: false }` |
| `conditions:` | Additional query constraints | `uniqueness: { conditions: -> { where(active: true) } }` |
| `message:` | Custom error message | `uniqueness: { message: "already registered" }` |

### Model resolution

Dex looks for a model in this order.

1. The `model:` option on the validator itself
2. The class-level `model` declaration
3. The form class name without a trailing `Form`, for example `EmployeeForm` becomes `Employee`

If Dex can't resolve the model, it skips the check. Declare `model Employee` explicitly on `Employee::Form`. Use a unique database index to handle simultaneous submissions.

### Scoped uniqueness

```ruby
class Employee::InviteForm < Dex::Form
  model Employee

  field :email, :string
  field :department_id, :integer

  validates :email, uniqueness: { scope: :department_id }
end
```

### Case-insensitive

```ruby
validates :email, uniqueness: { case_sensitive: false }
```

With ActiveRecord, this generates a `LOWER(column) = LOWER(value)` query. With Mongoid, dexkit uses a case-insensitive exact-match regex.

## ValidationError

To raise an exception when validation fails, use `Dex::Form::ValidationError`.

```ruby
form = Employee::Form.new(email: "")
form.valid?

error = Dex::Form::ValidationError.new(form)
error.message  # => "Validation failed: Email can't be blank"
error.form     # => the form instance
```
