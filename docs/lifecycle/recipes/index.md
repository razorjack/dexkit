---
description: Dex::Lifecycle recipes – copy-ready patterns for operations, controllers, audit trails, bulk updates, and Mongoid CAS.
---

# Lifecycle Recipes

Worked patterns built on the lifecycle's public API. Recipes are copy-in code: paste them into your app, rename to taste, and adapt – they're yours, not the library's.

| Recipe | What it shows |
|---|---|
| [Operations That Transition](/lifecycle/recipes/operations-that-transition) | The flagship composition – an Operation drives the transition and the history records it automatically |
| [Controller Pattern](/lifecycle/recipes/controller-pattern) | Safe-mode transitions in controllers, no rescue blocks |
| [Audit Trail](/lifecycle/recipes/audit-trail) | Rendering history as a human-readable timeline |
| [Bulk Update](/lifecycle/recipes/bulk-update) | A project wrapper around `update_attrs_for` + `update_all` |
| [Mongoid CAS](/lifecycle/recipes/mongoid-cas) | Compare-and-swap transitions for concurrent Mongoid writers |
