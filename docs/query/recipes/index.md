---
description: Dex::Query recipes – copy-ready patterns built on the public Query API. Composing sub-searches, full-text filters, SQL-expression columns, and association joins.
---

# Recipes

Query recipes are working patterns built on dexkit's public Query API – `scope`, `filter` blocks, direction-aware `sort` blocks, and `from_params`. Copy them as-is, adapt them to your app, or read them as case studies for keeping a query's surface explicit while reaching for something the built-in strategies don't cover.

These exist because some patterns are real but too narrow or too composition-shaped to be a core feature. A cross-collection lookup, an accent-insensitive match, an association join – each is a few lines of ordinary Ruby once you know where it goes. The recipe shows you where.

CI runs the Minitest examples on each page. The composition tests use Mongoid. The other recipes run on PostgreSQL, with the `unaccent` extension for accent folding and a generated `tsvector` column for full-text search.

## Available recipes

- [Composing queries](/query/recipes/composing-queries) – reusable sub-searches, cross-collection `pluck`-and-`IN`, and result-model-differs-from-filter-model orchestration.
- [Full-text search as a filter](/query/recipes/custom-full-text-search) – wrap a model's existing tokenized or trigram search scope as a single filter.
- [SQL-expression columns](/query/recipes/expression-columns) – accent-insensitive and functional-column matching with a block filter.
- [Association filters and sorts](/query/recipes/association-filters) – filter and toggle-sort across an association with `joins` on ActiveRecord.

## When a recipe instead of a feature

Query is a **declared, closed surface**: explicit props, explicit filters and sorts, one base scope, one model out. That closed surface is the product – it's what makes a query secure, testable, and obvious. A capability that would force the surface open (arbitrary predicate pass-through, multi-collection join orchestration) stays a recipe so the core stays honest.

The dividing line: if a pattern composes the public primitives in ~30 lines that belong in *your* app, it's a recipe. If it owns genuinely hard mechanics across both backends, it earns a place in core – like [multi-column OR filtering](/query/filtering#multiple-columns-or) and [compound sorts](/query/sorting#compound-sorts), which graduated from these same two production apps.

## Where recipe code lives

Recipes are your code, so they live in your app's `app/queries/`, right next to the rest of your queries. A reusable base search is just a `Dex::Query` subclass others inherit from; a one-off composition is a `scope` or `filter` block inside the query that needs it. Nothing here installs into dexkit.
