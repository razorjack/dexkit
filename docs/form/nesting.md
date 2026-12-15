---
description: "Dex::Form groups related fields in a nested form and validates each member of a collection. Read nested errors and export the submitted values."
---

# Nested Forms

Use `nested_one` for a single address and `nested_many` for a collection such as line items. Each nested form declares its own fields and validations.

## nested_one

```ruby
class Order::Form < Dex::Form
  field? :notes, :string

  nested_one :shipping_address do
    field :street, :string
    field :city, :string
    field :zip, :string
  end
end
```

```ruby
form = Order::Form.new(
  notes: "Leave at door",
  shipping_address: { street: "123 Main", city: "NYC", zip: "10001" }
)

form.shipping_address.street  # => "123 Main"
form.shipping_address.class   # => Order::Form::ShippingAddress
```

### Hash coercion

The setter converts a hash to an instance of the nested form.

```ruby
form.shipping_address = { street: "456 Oak", city: "LA", zip: "90001" }
form.shipping_address.city  # => "LA"
```

### Default initialization

If you omit the address, Dex builds an empty nested form.

```ruby
form = Order::Form.new
form.shipping_address        # => an empty ShippingAddress (not nil)
form.shipping_address.street # => nil
```

### Building nested forms

```ruby
form.build_shipping_address(street: "789 Pine", city: "SF")
form.shipping_address.city  # => "SF"
```

## nested_many

```ruby
class Order::InvoiceForm < Dex::Form
  field :number, :string

  nested_many :line_items do
    field :description, :string
    field :quantity, :integer
    field :price, :decimal
  end
end
```

```ruby
form = Order::InvoiceForm.new(line_items: [
  { description: "Widget", quantity: 2, price: "9.99" },
  { description: "Gadget", quantity: 1, price: "24.99" }
])

form.line_items.size              # => 2
form.line_items[0].description    # => "Widget"
form.line_items[0].price          # => #<BigDecimal: 9.99>
```

### Default initialization

An omitted collection defaults to an empty array.

```ruby
form = Order::InvoiceForm.new
form.line_items  # => []
```

### Building items

```ruby
form.build_line_item(description: "New item", quantity: 1, price: "5.00")
form.line_items.size  # => 1
```

### Rails numbered hash format

Dex accepts the numbered hashes that Rails form builders submit.

```ruby
form = Order::InvoiceForm.new(line_items: {
  "0" => { description: "Widget", quantity: "2", price: "9.99" },
  "1" => { description: "Gadget", quantity: "1", price: "24.99" }
})
form.line_items.size  # => 2
```

### _destroy support

Dex omits an item when its `_destroy` value casts to true. This only removes the item from the form. Your application decides whether to delete any stored record.

```ruby
form = Order::InvoiceForm.new(line_items: [
  { description: "Keep this", quantity: 1, price: "10.00" },
  { description: "Remove this", quantity: 1, price: "5.00", _destroy: "1" }
])
form.line_items.size  # => 1
```

Dex uses the Active Model boolean type, which accepts `"1"`, `"true"` and `true`.

## Validation propagation

When a nested form fails validation, Dex adds the field's path to the parent error.

```ruby
form = Order::Form.new(shipping_address: { street: "", city: "", zip: "" })
form.valid?  # => false

form.errors[:"shipping_address.street"]  # => ["can't be blank"]
form.errors[:"shipping_address.city"]    # => ["can't be blank"]
```

For `nested_many`, the path includes the item's index.

```ruby
form = Order::InvoiceForm.new(line_items: [
  { description: "Good", quantity: 1, price: "10.00" },
  { description: "", quantity: nil, price: nil }
])
form.valid?  # => false

form.errors[:"line_items[1].description"]  # => ["can't be blank"]
form.errors[:"line_items[1].quantity"]     # => ["can't be blank"]
```

## Constant naming

`nested_one :address` defines `Address` under the form class. `nested_many :line_items` uses the singular name `LineItem`. Override either with `class_name:`.

```ruby
nested_one :address, class_name: "HomeAddress" do
  field :street, :string
end
# Creates Order::Form::HomeAddress instead of Order::Form::Address
```

## Serialization

`to_h` converts nested forms to hashes and collections to arrays of hashes.

```ruby
form.to_h
# => {
#   number: "INV-001",
#   line_items: [
#     { description: "Widget", quantity: 2, price: #<BigDecimal: 9.99> },
#     { description: "Gadget", quantity: 1, price: #<BigDecimal: 24.99> }
#   ]
# }
```

Class exports include nested field definitions.

```ruby
Order::Form.to_h
# => {
#   fields: { ... },
#   nested: {
#     shipping_address: {
#       type: :one,
#       fields: { ... },
#       nested: { ... }
#     }
#   }
# }

Dex::Form.export(format: :hash)
# => [{ name: "Order::Form", fields: { ... }, nested: { ... } }]
```

`Dex::Form.export` includes top-level named forms only. Nested helper classes stay inside the parent form's export.

## Inheritance

Subclasses inherit nested forms. Adding a nested form to a subclass leaves its parent unchanged.

```ruby
class Order::ShippingForm < Dex::Form
  nested_one :address do
    field :street, :string
  end
end

class Order::CheckoutForm < Order::ShippingForm
  nested_one :billing do
    field :card_number, :string
  end
end

Order::ShippingForm._nested_ones.keys  # => [:address]
Order::CheckoutForm._nested_ones.keys  # => [:address, :billing]
```
