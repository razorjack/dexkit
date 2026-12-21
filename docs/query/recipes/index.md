---
description: "Dex::Query examples combine searches, filter associated records and use database functions for text search."
---

# Recipes

Each example uses a query class in `app/queries/`. Choose the approach that fits how your application stores and indexes its data.

CI runs the Minitest examples on each page. The composition tests use Mongoid. The other recipes run on PostgreSQL, with the `unaccent` extension for accent folding and a generated `tsvector` column for full-text search.

## Available recipes

- [Composing queries](/query/recipes/composing-queries) – reuse a customer search to find matching orders in another Mongoid collection, or hold it as a prop of an order query.
- [Full-text search as a filter](/query/recipes/custom-full-text-search) – call a model's existing search scope from a filter.
- [SQL expressions](/query/recipes/expression-columns) – use PostgreSQL's `unaccent` to match names with or without accents.
- [Association filters and sorts](/query/recipes/association-filters) – use an Active Record join to filter and sort orders by customer name.
- [Date ranges](/query/recipes/date-ranges) – filter timestamp columns by `Date` props so a range includes its whole last day.
