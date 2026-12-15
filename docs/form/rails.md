---
description: "Dex::Form works with form_with and fields_for. Use a controller to bind the record for an update and pass submitted fields to the form."
---

# Rails Integration

Pass a `Dex::Form` instance to `form_with`. A form can represent a new record or edit an existing one.

## form_with

```erb
<%= form_with model: @form, url: employees_path do |f| %>
  <% if @form.errors.any? %>
    <ul>
      <% @form.errors.full_messages.each do |message| %>
        <li><%= message %></li>
      <% end %>
    </ul>
  <% end %>

  <%= f.text_field :first_name, placeholder: "First name" %>
  <%= f.text_field :last_name, placeholder: "Last name" %>
  <%= f.email_field :email, placeholder: "Email" %>
  <%= f.submit "Save" %>
<% end %>
```

## fields_for

Use `fields_for` for each nested form.

```erb
<%= form_with model: @form, url: employees_path do |f| %>
  <%= f.text_field :email %>

  <fieldset>
    <legend>Address</legend>
    <%= f.fields_for :address do |a| %>
      <%= a.text_field :street, placeholder: "Street" %>
      <%= a.text_field :city, placeholder: "City" %>
    <% end %>
  </fieldset>

  <fieldset>
    <legend>Emergency Contacts</legend>
    <%= f.fields_for :emergency_contacts do |c| %>
      <div>
        <%= c.text_field :name %>
        <%= c.text_field :phone %>
        <%= c.hidden_field :_destroy %>
        <button type="button"
          onclick="this.previousElementSibling.value='1'; this.parentElement.style.display='none'">
          Remove
        </button>
      </div>
    <% end %>
  </fieldset>

  <%= f.submit %>
<% end %>
```

Rails sends nested fields as `address_attributes` and `emergency_contacts_attributes` – the form handles both naming conventions automatically.

## model_name and routing

Declare `model Employee` to delegate `model_name` to `Employee.model_name`. Rails then uses the employee routes and parameter key in `form_with`.

```ruby
class Employee::Form < Dex::Form
  model Employee
  field :name, :string
end

form = Employee::Form.new(name: "Alice")
form.model_name.route_key  # => "employees"
form.model_name.param_key  # => "employee"
```

Without a `model` declaration, the form uses its own class name.

## persisted? and record

Bind an existing record with `with_record`. Rails uses `persisted?` to choose between POST for creation and PATCH for updates.

```ruby
form = Employee::Form.new(name: "Alice").with_record(@employee)
form.persisted?  # => true (if @employee is persisted)
form.to_key      # => @employee.to_key (for URL generation)
form.to_param    # => @employee.to_param
```

`with_record` returns the form so you can bind the record as you build it.

## Strong parameters are optional

When you pass `ActionController::Parameters` to `new`, Dex accepts only declared attributes and nested fields. You can pass the required parameter group directly.

```ruby
@form = Employee::Form.new(params.require(:employee))
```

Dex ignores unknown attributes. If only some of the declared fields are editable on this page, restrict them with `permit` or use a separate form.

## Controller patterns

### Create

```ruby
class EmployeesController < ApplicationController
  def new
    @form = Employee::Form.new
  end

  def create
    @form = Employee::Form.new(params.require(:employee))

    if @form.save
      redirect_to dashboard_path
    else
      render :new, status: :unprocessable_entity
    end
  end
end
```

### Edit / Update

```ruby
class EmployeesController < ApplicationController
  def edit
    @form = Employee::Form.for(@employee)
  end

  def update
    @form = Employee::Form.new(params.require(:employee)).with_record(@employee)

    if @form.save
      redirect_to employee_path(@employee)
    else
      render :edit, status: :unprocessable_entity
    end
  end
end
```

Define `.for` on your form to load the initial values. See [Conventions](/form/conventions).

## Why with_record? {#why-with-record}

The bound record determines `persisted?` and `to_key` and tells the uniqueness validator which record to exclude. Load the record in the controller using the current user's permissions. Bind it separately from the editable fields.

```ruby
# record comes from your controller, never from params
form = Employee::Form.new(params.require(:employee)).with_record(@employee)
```

In a test or script, you can pass an object that responds to `persisted?` as `record:`.

```ruby
form = Employee::Form.new(name: "Alice", record: employee)
```
