# OpentelemetryPlug

[![hex.pm version](https://img.shields.io/hexpm/v/otel_plug.svg?style=flat)](https://hex.pm/packages/otel_plug)
[![hex.pm downloads](https://img.shields.io/hexpm/dt/otel_plug.svg?style=flat)](https://hex.pm/packages/otel_plug)
[![Scorecards supply-chain security](https://github.com/bancolombia/opentelemetry_plug/actions/workflows/scorecards-analysis.yml/badge.svg)](https://github.com/bancolombia/opentelemetry_plug/actions/workflows/scorecards-analysis.yml)

OpenTelemetry instrumentation for Elixir applications that use [Plug](https://hex.pm/packages/plug) and [Plug.Cowboy](https://hex.pm/packages/plug_cowboy).

`OpentelemetryPlug.setup/0` registers [opentelemetry_cowboy](https://hex.pm/packages/opentelemetry_cowboy) for the server HTTP span (Cowboy semantic conventions, request lifecycle) and attaches telemetry handlers on [`:plug` router dispatch](https://hexdocs.pm/plug/Plug.Router.html#module-telemetry) events to:

- Attach the incoming trace context and rename the span to `METHOD route` (for example `GET /users/:id`)
- Copy configured request and response headers onto the span
- Set span status on HTTP error responses and record exceptions from the router

You do not need to call `opentelemetry_cowboy:setup/0` separately when using this library.

## Installation

Add `otel_plug` to your dependencies in `mix.exs`:

```elixir
def deps do
  [
    {:otel_plug, "~> 1.4"} # Check for latest version on Hex.pm
  ]
end
```

Configure OpenTelemetry in your application as usual (exporter, resource detectors, and so on). Then call `OpentelemetryPlug.setup/0` from your application callback before the HTTP endpoint starts, for example in `start/2`:

```elixir
def start(_type, _args) do
  OpentelemetryPlug.setup()

  children = [
    {Plug.Cowboy, scheme: :http, plug: MyApp.Router, options: [port: 4000]}
  ]

  Supervisor.start_link(children, strategy: :one_for_one, name: MyApp.Supervisor)
end
```

Server-span semantic attributes and optional Cowboy settings (opt-in attributes, public endpoints, and similar) are documented in [opentelemetry_cowboy](https://hex.pm/packages/opentelemetry_cowboy). `OpentelemetryPlug.setup/0` calls `:opentelemetry_cowboy.setup/0` with library defaults.

## Response propagation plug

To inject W3C trace context response headers and set response body size when possible, add `OpentelemetryPlug.Propagation` to your plug pipeline (see the module documentation for security notes):

```elixir
plug OpentelemetryPlug.Propagation
```

## Configuration

Header attributes are added on top of the Cowboy span via Plug router handlers. Configure them under `:opentelemetry_plug`:

```elixir
config :opentelemetry_plug,
  extra_request_headers_to_trace: [],
  extra_response_headers_to_trace: []
  # request_headers_to_trace: [
  #   "accept",
  #   "content-type",
  #   "origin",
  #   "traceparent",
  #   "tracestate",
  #   "x-forwarded-for",
  #   "x-forwarded-proto",
  #   "x-request-id",
  #   "x-sre-trace"
  # ],
  # response_headers_to_trace: [
  #   "content-type",
  #   "x-request-id"
  # ]
```

To reduce noise from endpoints such as health checks, use sampler or collector configuration rather than application-level route filtering (route-based span suppression was removed in favor of `opentelemetry_cowboy`).

## Dynatrace resource detector

The optional `OtelResourceDynatrace` module implements `:otel_resource_detector` for Dynatrace enrichment files on the host. Register it in your OpenTelemetry resource configuration when running on Dynatrace-managed infrastructure.