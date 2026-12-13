---
description: dexkit ships LLM guides inside the gem. rake dex:guides lists them with paths and sizes, and an AGENTS.md block tells coding agents when to read them.
---

# LLM Guides

dexkit is too new to be in most models' training data, so the gem ships eight compact guides written for coding agents. The guides stay in the gem – nothing is copied into your app – so an agent always reads the guide for the dexkit version in your `Gemfile.lock`.

## Listing the guides

```bash
bin/rails dex:guides
```

```
dexkit 0.14.0 guides for coding agents

Read a pattern's guide before you write, call or test code that uses it.

...

FUNC.md (441 lines, 14 KB)
  Dex::Func: typed computations with props, errors and results, testing
  /path/to/gems/dexkit-0.14.0/guides/llm/FUNC.md

...
```

Each entry has the guide's size and its absolute path. An agent reads the file straight from the gem, and the size tells it up front whether to read the guide whole or in parts.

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

Outside Rails, the same files are under `guides/llm/` in the directory that `bundle info --path dexkit` prints.

## Telling your agent

An agent runs the task only when something it always reads tells it to. Paste this block into your app's root `AGENTS.md` (or `CLAUDE.md`):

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

Then make the list yours. Which patterns the app uses is your decision, so delete the line for every pattern you don't use. The closing sentence keeps agents away from the patterns you removed – handy when the app already has its own event bus or form objects. Add a line of your own if you want to say what to use instead.

The block has no version-specific content. You write it once, and it stays correct across dexkit upgrades.

## Docs as Markdown

This site publishes a Markdown copy of every page for agents that fetch documentation. Replace `.html` with `.md`, or append `.md` to a section index without its trailing slash:

| HTML | Markdown |
|---|---|
| `https://dex.razorjack.net/operation/callbacks.html` | `https://dex.razorjack.net/operation/callbacks.md` |
| `https://dex.razorjack.net/operation/` | `https://dex.razorjack.net/operation.md` |

[llms.txt](https://dex.razorjack.net/llms.txt) lists every page with its description. [llms-full.txt](https://dex.razorjack.net/llms-full.txt) holds the whole site in one file of about 120k tokens.

The site documents the current dexkit. The guides in the gem match the version in your `Gemfile.lock`, so prefer the guides when your app is on an older release.
