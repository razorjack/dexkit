---
description: "Write Rails service objects with typed inputs, handle events and webhooks, build queries and validate forms with dexkit."
layout: home

hero:
  name: dexkit
  text: Service objects for Rails
  tagline: "Declare what an operation accepts and what it returns. Use the same Ruby class from a controller, a background job or a webhook."
  actions:
    - theme: brand
      text: Get Started
      link: /guide/introduction
    - theme: alt
      text: View on GitHub
      link: https://github.com/razorjack/dexkit

features:
  - title: Dex::Operation
    details: Run a business action in a transaction and handle expected errors by name.
    link: /operation/
    linkText: Read the guide
  - title: Dex::Func
    details: Calculate a price or check eligibility with typed inputs and a return value.
    link: /func/
    linkText: Read the guide
  - title: Dex::Event
    details: Publish an event once and let each subscriber choose whether to run inline or in a job.
    link: /event/
    linkText: Read the guide
  - title: Dex::Query
    details: Define the filters and sort orders available to a search form or API.
    link: /query/
    linkText: Read the guide
  - title: Dex::Form
    details: Validate fields from several models in one Rails form and show errors beside each field.
    link: /form/
    linkText: Read the guide
  - title: Dex::Webhook
    details: Verify requests, identify duplicate deliveries and handle each provider event separately.
    link: /webhook/
    linkText: Read the guide
  - title: Dex::Kiosk
    details: Choose which operations and queries a caller can see and which data they can receive.
    link: /tooling/kiosk
    linkText: Read the guide
  - title: Dex::Tool
    details: Give a RubyLLM chat access to the tools available to the current user.
    link: /tool/
    linkText: Read the guide
---
