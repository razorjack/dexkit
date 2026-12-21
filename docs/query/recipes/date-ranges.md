---
description: "Dex::Query filters timestamp columns by Date props, so a date range includes the whole last day in the application's time zone."
---

# Date ranges

A search form usually asks for dates, while the table stores timestamps. A `Date` prop compared to a timestamp column means midnight at the start of that day. A `:lte` filter therefore drops everything from the last day of the range:

<!-- example: The pitfall this recipe avoids -->
```ruby
prop? :shipped_to, Date
filter :shipped_to, :lte, column: :shipped_at  # misses the whole last day
```

## Whole days

Turn each date into the boundary of a day. The upper bound stops before midnight of the next day, so it covers the last day regardless of timestamp precision.

<!-- recipe: schema -->
```ruby
create_table :shipments do |t|
  t.datetime :shipped_at
end
```

<!-- recipe: query -->
```ruby
class Shipment::Query < Dex::Query
  scope { Shipment.all }

  prop? :shipped_from, Date
  prop? :shipped_to,   Date

  filter(:shipped_from) do |scope, value|
    scope.where(shipped_at: value.beginning_of_day..)
  end

  filter(:shipped_to) do |scope, value|
    scope.where(shipped_at: ...value.next_day.beginning_of_day)
  end
end
```

`beginning_of_day` uses `Time.zone`, so a day means a day in the application's time zone. Rails sets it from `config.time_zone`. Use `Time.use_zone` around the call to search in a user's own zone.

<!-- example: Call illustrated in the tests below -->
```ruby
Shipment::Query.call(
  shipped_from: Date.new(2026, 3, 1),
  shipped_to: Date.new(2026, 3, 31)
)
```

## Other date formats

`from_params` parses ISO dates such as `2026-03-31`. If the form's date picker sends another format, parse it with a `coerce:` hook. An unparseable value raises, so `from_params` drops it like any other malformed field.

<!-- recipe: format -->
```ruby
class Shipment::Query
  prop? :shipped_on, Date,
    coerce: ->(value) { Date.strptime(value, "%m/%d/%Y") }

  filter(:shipped_on) do |scope, value|
    scope.where(shipped_at: value.all_day)
  end
end
```

## Testing

<!-- recipe: test -->
```ruby
class DateRangesTest < ActiveSupport::TestCase
  test "includes the whole last day" do
    Time.use_zone("Europe/Warsaw") do
      day = Time.zone.local(2026, 3, 31)
      first = Shipment.create!(shipped_at: day.beginning_of_day)
      last = Shipment.create!(shipped_at: day.end_of_day)
      Shipment.create!(shipped_at: day.next_day.beginning_of_day)
      Shipment.create!(shipped_at: day.beginning_of_day - 1)

      shipments = Shipment::Query.call(
        shipped_from: Date.new(2026, 3, 31),
        shipped_to: Date.new(2026, 3, 31)
      )
      assert_equal [first, last], shipments.order(:shipped_at).to_a
    end
  end

  test "parses the form's date format" do
    Time.use_zone("UTC") do
      shipped = Shipment.create!(shipped_at: Time.zone.local(2026, 3, 9, 15))
      Shipment.create!(shipped_at: Time.zone.local(2026, 9, 3, 15))

      query = Shipment::Query.from_params({ shipped_on: "03/09/2026" })
      assert_equal Date.new(2026, 3, 9), query.shipped_on
      assert_equal [shipped], query.resolve.to_a
      assert_nil Shipment::Query.from_params({ shipped_on: "2026-13-45" }).shipped_on
    end
  end
end
```
