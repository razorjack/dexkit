---
description: "How dexkit's explicit APIs and consistent conventions make it a natural fit for AI coding agents and LLM tool integration."
---

# DX Meets AI

dexkit's [design principles](/guide/philosophy) – explicit declarations, typed contracts, prescriptive errors – were chosen for developers. But there's a second audience that benefits just as much: coding agents. The same properties that make code pleasant to read and maintain are exactly what make it easy for an AI to work with.

## The research problem

When a coding agent hits a typical Rails codebase, it scans 3–5 existing service objects to learn the team's patterns. It notices inconsistencies – one returns a hash, another raises, another returns a boolean. It makes judgment calls about which to follow. If the team uses a niche gem, the agent may hallucinate its API entirely. Then it repeats the whole process for tests.

With dexkit, that research phase almost disappears. The DSL *is* the convention – every operation has the same shape, so learning one means knowing them all.

## Guides for coding agents

Run `rake dex:guides` to put the relevant `AGENTS.md` in each existing app directory that the task supports. For example, an agent working on an order operation can read the operation DSL and its test helpers in `app/operations/AGENTS.md`. Re-run the task after upgrading dexkit. [LLM Guides](/tooling/llm-guides) lists the installation paths and the reference-only guides for Func, Tool and integration primitives.

## Code as documentation

```ruby
class Order::Place < Dex::Operation
  description "Place a new order for a customer"

  prop :customer, _Ref(Customer), desc: "The customer placing the order"
  prop :product, _Ref(Product, scope: :authorized)
  prop :quantity, _Integer(1..)
  prop? :note, String

  context customer: :current_customer

  authorize :product, to: :order

  success _Ref(Order)
  error :out_of_stock

  guard :active_customer, "Customer account must be active" do
    !customer.suspended?
  end
end
```

Without reading `perform`, an agent (or a human) knows: what the operation does, what it accepts, which inputs are optional, what types are expected, which prop comes from ambient context, who may run it, what it returns, which errors it can raise, and under what preconditions it refuses to run. A typical service object requires tracing the entire method body for half of that information.

## Quick feedback

Agents hallucinate, and the best defense is catching mistakes immediately. `error!(:wrong_code)` raises `ArgumentError` if the code isn't declared. `prop :email, 123` raises because that's not a valid type. Each error message tells the agent exactly how to fix it – read, correct, move on. No silent failures that pass review and break at runtime.

## Prescribed architecture

Controller → Form (validates, normalizes) → Operation (transacts, persists) → Model. The agent never has to decide "should the form save directly?" or "who validates?" – the answers are built in.

## Operations as LLM tools

dexkit doesn't just play well with coding agents – it integrates directly with LLMs at runtime. The boundary is [Dex::Kiosk](/tooling/kiosk): a declared, validated, actor-aware set of operations and queries. [Dex::Tool.for](/tool/) renders a kiosk as RubyLLM tools:

```ruby
class AgentKiosk < Dex::Kiosk
  description "Customer support tools"

  operation Order::Place, as: "place_order",
    visible: true, params: :all,
    serialize: ->(order) { { "id" => order.id, "status" => order.status } },
    errors: { out_of_stock: "Product is out of stock" }

  query Order::Query, as: "search_orders",
    visible: true, params: %i[status],
    scope: :authorized, subject: Order,
    serialize: ->(o) { { "id" => o.id, "status" => o.status } }

  explain true
end

chat = RubyLLM.chat(model: "gpt-5-mini")

Dex.with_actor(current_user) do
  chat.with_tools(*Dex::Tool.for(AgentKiosk))
  chat.ask("Place an order for product 7, quantity 2")
end
```

The LLM sees typed parameters derived from the projection, error codes in the tool description, and gets structured feedback on every call. Nothing is exposed by accident – every item declares its visibility, input projection (`params:`), output projection (`serialize:`), and error projection (`errors:`) explicitly, with no defaults to forget.

The security story runs deeper than the schema:

- **Stance** – an operation with no [authorization](/operation/authorization) declaration can't be exposed at all. Declare checks, or opt out loudly with `authorize false`.
- **Visibility** – each item decides per-actor whether it exists. Invisible and unknown items produce identical answers, so the tool set itself leaks nothing.
- **Scoped refs** – external record IDs resolve through `_Ref(scope: :authorized)`, the caller's authorized scope. An unauthorized ID and a nonexistent one are indistinguishable.
- **Scrubbing** – `Kiosk.call` always returns `Ok` or `Err`. Denials, unprojected errors, and crashes collapse into four reserved codes; runtime messages and exception details never reach the model.
- **Context injection** – context-mapped props like `current_customer` resolve from ambient context. The LLM never sees or provides them.

`explain true` adds a preflight item the LLM can call before acting – is this item visible, authorized, and callable with these params? – without side effects.

One contract to know: identity is fiber-local. Sequential tool execution inside `Dex.with_actor` just works, but concurrent executors (threads, fibers) don't inherit it – each concurrent execution context must install `Dex.with_actor` itself, or calls fail closed as unauthenticated.

## Why it compounds

Without structure, ten agent-generated service objects will have ten slightly different patterns. With dexkit, you can't write an inconsistent operation when `prop`, `error`, `success`, and `perform` are the only moving parts. Conventions aren't in a style guide; they're baked into the framework.

Don't document rules – enforce them mechanically. Make error messages prescriptive so agents self-correct. Build on well-understood technology that's everywhere in training data. Keep specs in the repo, not in someone's head. OpenAI's [Harness Engineering](https://openai.com/index/harness-engineering) article lays out these principles for agent-heavy teams. dexkit was designed around them.
