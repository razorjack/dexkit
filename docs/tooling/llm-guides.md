---
description: Ship LLM-optimized reference docs as AGENTS.md files so AI coding agents get accurate dexkit context automatically.
---

# LLM Guides

dexkit ships eight guides in `guides/llm/`. The Rails task installs five of them as `AGENTS.md` files in your app. Three more are available for manual use.

## Installed guides

```bash
rake dex:guides
```

```
  app/operations/AGENTS.md      ← OPERATION.md
  app/events/AGENTS.md          ← EVENT.md
  app/event_handlers/AGENTS.md  ← EVENT.md
  app/forms/AGENTS.md            (skipped – directory not found)
  app/queries/AGENTS.md         ← QUERY.md
  app/webhooks/AGENTS.md        ← WEBHOOK.md

5 guide(s) installed.
```

The task writes one file per existing target directory and stamps each file with the installed dexkit version. The count is the number of files written. In this example, the task skips the missing forms directory and writes `EVENT.md` twice because the app has separate directories for events and handlers.

## Reference-only guides

`rake dex:guides` leaves these guides in the gem. Run `bundle info --path dexkit` to locate the installed version, then open the files under `guides/llm/` or copy the sections you need into your own instructions.

| Guide | Covers |
|---|---|
| `FUNC.md` | `Dex::Func` computations and tests |
| `TOOL.md` | `Dex::Kiosk` declarations and `Dex::Tool` integration with RubyLLM |
| `PRIMITIVES.md` | Integration APIs including identity, authorization, instrumentation and wire formats |

## Docs as Markdown

This site publishes a Markdown copy of every page for agents that fetch documentation. Replace `.html` with `.md`, or append `.md` to a section index without its trailing slash:

| HTML | Markdown |
|---|---|
| `https://dex.razorjack.net/operation/callbacks.html` | `https://dex.razorjack.net/operation/callbacks.md` |
| `https://dex.razorjack.net/operation/` | `https://dex.razorjack.net/operation.md` |

[llms.txt](https://dex.razorjack.net/llms.txt) lists every page with its description. [llms-full.txt](https://dex.razorjack.net/llms-full.txt) holds the whole site in one file of about 120k tokens.

The site documents the current dexkit. The guides in the gem match the version in your `Gemfile.lock`, so prefer the guides when your app is on an older release.

## Keeping guides in sync

Re-run `rake dex:guides` after upgrading dexkit. It replaces files with the dexkit marker on the first line and skips hand-written files unless you pass `FORCE=1`. Review any sections you copied manually when you upgrade.

## Custom paths

Override paths for non-standard directory names:

```bash
rake dex:guides OPERATIONS_PATH=app/services
```

| Env var | Default |
|---|---|
| `OPERATIONS_PATH` | `app/operations` |
| `EVENTS_PATH` | `app/events` |
| `EVENT_HANDLERS_PATH` | `app/event_handlers` |
| `FORMS_PATH` | `app/forms` |
| `QUERIES_PATH` | `app/queries` |
| `WEBHOOKS_PATH` | `app/webhooks` |
