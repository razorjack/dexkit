---
description: "Dex::Operation saves an Active Record model and returns its validation errors as an Err, so the controller can render the form again."
---

# Validation errors

An operation that saves a model fails in a way the form needs to show: the record and its errors. Keep the record in hand and report the failure as a declared error.

## Updating a record

Declare the record as a `_Ref` prop. When the caller passes the record itself, the operation works on that same instance, so the controller's object already carries the errors after a failed save.

<!-- recipe: rename -->
```ruby
class Employee::Rename < Dex::Operation
  prop :employee, _Ref(Employee)
  prop :name, String

  success _Ref(Employee)
  error :invalid, "Check the highlighted fields"

  def perform
    employee.name = name
    error!(:invalid) unless employee.save
    employee
  end
end
```

The controller re-renders the form with the instance it already holds. `include Dex::Match` lets it write `Ok` and `Err` without the namespace.

<!-- example: Controller using the operation -->
```ruby
def update
  @employee = Employee.find(params[:id])
  result = Employee::Rename.call(
    employee: @employee, name: params[:employee][:name]
  )

  case result
  in Ok then redirect_to @employee
  in Err(code: :invalid, message:)
    flash.now[:alert] = message
    render :edit, status: :unprocessable_entity
  end
end
```

## Creating a record

A new record only exists inside `perform`. Return it in the error's details so the form can show what the user typed.

<!-- recipe: onboard -->
```ruby
class Employee::Onboard < Dex::Operation
  prop :name, String

  success _Ref(Employee)
  error :invalid

  def perform
    employee = Employee.new(name: name)
    return employee if employee.save

    error!(:invalid, employee.errors.full_messages.to_sentence,
      details: { employee: employee })
  end
end
```

<!-- example: Controller using the operation -->
```ruby
case Employee::Onboard.call(name: params[:employee][:name])
in Ok(employee) then redirect_to employee
in Err(code: :invalid, details: { employee: })
  @employee = employee
  render :new, status: :unprocessable_entity
end
```

Details holding a model stay in the process. An async operation's ticket stores only JSON-safe details, so keep this pattern for inline calls.

## Errors raised deeper down

When the save happens in a callee that uses `save!`, convert the exception with `rescue_from`. The original exception, and its `record`, is in `details[:original]`.

<!-- recipe: promote -->
```ruby
class Employee::Promote < Dex::Operation
  prop :employee, _Ref(Employee)
  prop :title, String

  rescue_from ActiveRecord::RecordInvalid, as: :invalid

  def perform
    employee.update!(name: "#{title} #{employee.name}")
  end
end
```

## Testing

<!-- recipe: test -->
```ruby
class ValidationErrorsTest < ActiveSupport::TestCase
  test "update keeps the errors on the caller's record" do
    employee = Employee.create!(name: "Alice")

    result = Employee::Rename.call(employee: employee, name: "")
    assert_equal :invalid, result.code
    assert_equal "Check the highlighted fields", result.message
    assert_equal ["Name can't be blank"], employee.errors.full_messages
    assert_equal "Alice", employee.reload.name

    renamed = Employee::Rename.call(employee: employee, name: "Alicia")
    assert_equal "Alicia", renamed.value.reload.name
  end

  test "create returns the unsaved record in details" do
    result = Employee::Onboard.call(name: "")
    assert_equal "Name can't be blank", result.message
    assert_predicate result.details[:employee], :new_record?
    assert_equal 0, Employee.count

    assert_predicate Employee::Onboard.call(name: "Bob").value, :persisted?
  end

  test "rescue_from exposes the invalid record" do
    employee = Employee.create!(name: "Bob")

    result = Employee::Promote.call(employee: employee, title: "Distinguished")
    assert_equal :invalid, result.code
    assert_same employee, result.details[:original].record
    assert_equal "Bob", employee.reload.name

    assert Employee::Promote.call(employee: employee, title: "Dr.").ok?
  end
end
```
