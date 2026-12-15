---
description: "Dex::Form leaves persistence to the application. Define .for to load initial values and save to update a record or call an operation."
---

# Conventions

This page uses two application methods. `.for` builds a form from a record, and `save` validates the form and writes the changes. Define them on the forms that need them.

## .for – loading from a record

Copy the editable attributes into the form, then bind the record.

```ruby
class Employee::Form < Dex::Form
  model Employee

  field :name, :string
  field :email, :string

  def self.for(employee)
    new(name: employee.name, email: employee.email).with_record(employee)
  end
end
```

```ruby
@form = Employee::Form.for(@employee)
```

`with_record` delegates `persisted?` to the bound record and lets the uniqueness validator exclude it.

### Multi-model forms

When a form edits several records, `.for` can collect fields from each of them.

```ruby
class Employee::OnboardingForm < Dex::Form
  field :first_name, :string
  field :last_name, :string
  field :email, :string
  field :department, :string
  field :position, :string
  field :start_date, :date

  normalizes :email, with: ->(value) { value&.strip&.downcase.presence }

  validates :email, uniqueness: { model: Employee }

  nested_one :address do
    field :street, :string
    field :city, :string
    field? :postal_code, :string
    field :country, :string
  end

  nested_many :emergency_contacts do
    field :name, :string
    field :phone, :string
  end

  def self.for(employee)
    new(
      first_name: employee.first_name,
      last_name: employee.last_name,
      email: employee.email,
      department: employee.department.name,
      position: employee.position.title,
      start_date: employee.start_date,
      address: {
        street: employee.address.street,
        city: employee.address.city,
        postal_code: employee.address.postal_code,
        country: employee.address.country
      },
      emergency_contacts: employee.emergency_contacts.map { |c|
        { name: c.name, phone: c.phone }
      }
    ).with_record(employee)
  end
end
```

## #save – persisting with an Operation

Return early if validation fails. Delegate a change that spans several records to an operation.

```ruby
class Employee::OnboardingForm < Dex::Form
  # ... attributes, validations, nested forms ...

  def save
    return false unless valid?

    case operation.call
    in Ok then true
    in Err => e then errors.add(:base, e.message) and false
    end
  end

  private

  def operation
    Employee::Onboard.new(
      employee: record, first_name:, last_name:, email:,
      department:, position:, start_date:,
      address: address.to_h,
      emergency_contacts: emergency_contacts.map(&:to_h)
    )
  end
end
```

The operation can update the employee and related records in one transaction.

```ruby
class Employee::Onboard < Dex::Operation
  prop :employee, _Nilable(Employee)
  prop :first_name, String
  prop :last_name, String
  prop :email, String
  prop :department, String
  prop :position, String
  prop :start_date, Date
  prop :address, Hash
  prop :emergency_contacts, _Array(Hash)

  def perform
    emp = self.employee || Employee.new
    emp.update!(first_name:, last_name:, email:)

    dept = Department.find_or_create_by!(name: department)
    emp.update!(
      department: dept,
      position: Position.find_by!(title: position),
      start_date:
    )

    sync_emergency_contacts(emp)

    emp
  end
end
```

### Simple persistence

A form that edits one record can write it directly.

```ruby
def save
  return false unless valid?

  target = record || Employee.new
  target.update(name:, email:)
end
```

## Controller pattern

The form accepts the submitted parameter group. Bind the record separately for updates.

```ruby
class EmployeesController < ApplicationController
  def new
    @form = Employee::OnboardingForm.new
  end

  def create
    @form = Employee::OnboardingForm.new(params.require(:employee))

    if @form.save
      redirect_to dashboard_path
    else
      render :new, status: :unprocessable_entity
    end
  end

  def edit
    @form = Employee::OnboardingForm.for(@employee)
  end

  def update
    @form = Employee::OnboardingForm.new(params.require(:employee))
      .with_record(@employee)

    if @form.save
      redirect_to dashboard_path
    else
      render :edit, status: :unprocessable_entity
    end
  end
end
```

## Testing

Test the submitted values, validation errors and saved records with Minitest.

```ruby
class EmployeeOnboardingFormTest < Minitest::Test
  def test_validates_required_fields
    form = Employee::OnboardingForm.new
    assert form.invalid?
    assert form.errors[:email].any?
    assert form.errors[:first_name].any?
  end

  def test_normalizes_email
    form = Employee::OnboardingForm.new(email: "  ALICE@EXAMPLE.COM  ")
    assert_equal "alice@example.com", form.email
  end

  def test_nested_validation
    form = Employee::OnboardingForm.new(
      first_name: "Alice", last_name: "Smith",
      email: "alice@example.com",
      department: "Engineering", position: "Dev",
      start_date: Date.today,
      address: { street: "", city: "", country: "" }
    )
    assert form.invalid?
    assert form.errors[:"address.street"].any?
  end

  def test_serialization
    form = Employee::OnboardingForm.new(
      first_name: "Alice", email: "alice@example.com",
      address: { street: "123 Main", city: "NYC" }
    )
    h = form.to_h
    assert_equal "Alice", h[:first_name]
    assert_equal "123 Main", h[:address][:street]
  end
end
```
