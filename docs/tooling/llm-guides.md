---
description: "Find the guides bundled with your installed dexkit gem and tell coding agents which ones to use in your Rails app."
---

# LLM Guides

The gem includes a reference for each pattern. When a project uses an older version of dexkit, prefer the files in the installed gem to the current website.

## Listing the guides

On `master`, this command prints each guide's absolute path, line count and size.

```bash
bin/rails dex:guides
```

In 0.14.0 the task copies files into application directories. To read the guides without writing files, run `bundle info --path dexkit` and look under `guides/llm/`. This also works outside Rails.

The current guides cover the following topics.

| Guide | Covers |
|---|---|
| `OPERATION.md` | `Dex::Operation` |
| `FUNC.md` | `Dex::Func` |
| `EVENT.md` | `Dex::Event` and `Dex::Event::Handler` |
| `FORM.md` | `Dex::Form` |
| `QUERY.md` | `Dex::Query` |
| `WEBHOOK.md` | `Dex::Webhook` |
| `TOOL.md` | `Dex::Kiosk` and `Dex::Tool` with RubyLLM |
| `PRIMITIVES.md` | Integration APIs: wire formats, strict input, instrumentation, identity |

## Telling your agent

For versions with the listing task, paste this block into the project's root `AGENTS.md` or `CLAUDE.md`. Remove the lines for patterns your app doesn't use.

```markdown
## dexkit

This app uses [dexkit](https://dex.razorjack.net) for the patterns listed
below. Your training data may not cover dexkit, and its API changes between
releases. Before you write, call or test code that uses one of these
patterns, run `bin/rails dex:guides` and read the guide named next to it.

- `Dex::Operation` – `OPERATION.md`
- `Dex::Func` – `FUNC.md`
- `Dex::Event` and `Dex::Event::Handler` – `EVENT.md`
- `Dex::Form` – `FORM.md`
- `Dex::Query` – `QUERY.md`
- `Dex::Webhook` – `WEBHOOK.md`
- `Dex::Kiosk` and `Dex::Tool` – `TOOL.md`
- Wire formats, strict input, instrumentation – `PRIMITIVES.md`

This list is complete. Do not introduce a dexkit pattern that is missing
from it.
```

## Docs as Markdown

Replace `.html` with `.md` for an individual page. For a section index, replace the trailing slash with `.md`.

| HTML | Markdown |
|---|---|
| `https://dex.razorjack.net/operation/callbacks.html` | `https://dex.razorjack.net/operation/callbacks.md` |
| `https://dex.razorjack.net/operation/` | `https://dex.razorjack.net/operation.md` |

[llms.txt](https://dex.razorjack.net/llms.txt) lists the pages and their descriptions. [llms-full.txt](https://dex.razorjack.net/llms-full.txt) contains the text of the site in one file.
