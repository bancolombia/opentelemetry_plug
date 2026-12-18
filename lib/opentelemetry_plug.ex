defmodule OpentelemetryPlug do
  @moduledoc """
  OpenTelemetry instrumentation for Plug applications on Cowboy.

  Call `setup/0` once at application startup. It installs
  `:opentelemetry_cowboy` for the server HTTP span and attaches handlers to
  Plug router telemetry events to enrich that span (name, headers, errors, and
  exceptions).

  See `OpentelemetryPlug.Propagation` for optional W3C trace context on
  responses.
  """

  alias OpenTelemetry.Tracer

  alias OpenTelemetry.SemConv.Incubating.HTTPAttributes, as: IncubatingHTTPAttributes

  alias OpenTelemetry.Span

  @default_request_headers_to_trace [
    "accept",
    "content-type",
    "origin",
    "traceparent",
    "tracestate",
    "x-forwarded-for",
    "x-forwarded-proto",
    "x-request-id",
    "x-sre-trace"
  ]

  @default_response_headers_to_trace [
    "content-type",
    "x-request-id"
  ]

  defmodule Propagation do
    @moduledoc """
    Adds OpenTelemetry context propagation headers to the Plug response.

    ### WARNING

    These context headers are potentially dangerous to expose to third-parties.
    W3C recommends against including them except in cases where both client and
    server participate in the trace.

    See https://www.w3.org/TR/trace-context/#other-risks for more information.
    """

    @behaviour Plug
    import Plug.Conn, only: [register_before_send: 2, merge_resp_headers: 2]

    @impl true
    def init(opts) do
      opts
    end

    @impl true
    def call(conn, _opts) do
      register_before_send(conn, fn conn ->
        case OpentelemetryPlug.body_size(conn, :response) do
          nil ->
            :ok

          size ->
            Tracer.set_attribute(IncubatingHTTPAttributes.http_response_body_size(), size)
        end

        merge_resp_headers(conn, :otel_propagator_text_map.inject([]))
      end)
    end
  end

  @doc """
  Installs Cowboy HTTP instrumentation and Plug router telemetry handlers.

  Invokes `:opentelemetry_cowboy.setup/0` and attaches to
  `[:plug, :router_dispatch, :start | :stop | :exception]`. Call from your
  application `start/2` before the HTTP listener starts.

  ## Example

      OpentelemetryPlug.setup()

  """
  def setup do
    :opentelemetry_cowboy.setup()

    :telemetry.attach(
      {__MODULE__, :plug_router_start},
      [:plug, :router_dispatch, :start],
      &__MODULE__.handle_start/4,
      nil
    )

    :telemetry.attach(
      {__MODULE__, :plug_router_stop},
      [:plug, :router_dispatch, :stop],
      &__MODULE__.handle_stop/4,
      nil
    )

    :telemetry.attach(
      {__MODULE__, :plug_router_exception},
      [:plug, :router_dispatch, :exception],
      &__MODULE__.handle_exception/4,
      nil
    )
  end

  @spec handle_start(
          any,
          any,
          %{:conn => Plug.Conn.t(), :route => any, optional(any) => any},
          any
        ) ::
          :undefined
          | {:span_ctx, non_neg_integer, non_neg_integer, integer,
             [
               {binary | maybe_improper_list(any, binary | []),
                binary | maybe_improper_list(any, binary | [])}
             ], false | true | :undefined, boolean, false | true | :undefined,
             :undefined | {atom, any}}
  @doc false
  def handle_start(_, _measurements, %{conn: conn, route: route}, _) do
    parent_ctx = OpentelemetryProcessPropagator.fetch_parent_ctx()
    OpenTelemetry.Ctx.attach(parent_ctx)

    # setup OpenTelemetry context based on request headers
    :otel_propagator_text_map.extract(conn.req_headers)

    name = span_name(conn.method, "#{route}", conn.request_path)

    attributes = extract_headers(conn, :request)

    Tracer.update_name(name)
    Tracer.set_attributes(attributes)
  end

  @doc false
  def handle_stop(_, _measurements, %{conn: conn}, _) do
    is_error? = conn.status >= 400

    if is_error? do
      Tracer.set_status(OpenTelemetry.status(:error, ""))
    end

    extract_headers(conn, :response)
    |> Enum.each(fn {key, value} -> Tracer.set_attribute(key, value) end)
  end

  @doc false
  def handle_exception(_, _measurements, %{} = metadata, _) do
    %{kind: kind, stacktrace: stacktrace} = metadata
    # # This metadata key changed from :error to :reason in Plug 1.10.3
    reason = metadata[:reason] || metadata[:error]

    exception = Exception.normalize(kind, reason, stacktrace)

    Span.record_exception(
      Tracer.current_span_ctx(),
      exception,
      stacktrace
    )

    Tracer.set_status(OpenTelemetry.status(:error, Exception.message(exception)))
  end

  defp span_name(method, "/*_path", path), do: "#{method} #{path}"
  defp span_name(method, route, _path), do: "#{method} #{route}"

  defp extract_headers(conn, type) do
    headers_to_trace(type)
    |> Enum.map(&map_header(&1, conn, type))
    |> Enum.reject(&is_nil(elem(&1, 1)))
    |> Enum.into(%{})
  end

  defp map_header("x-sre-trace", conn, type) do
    value = header_or_nil(conn, "x-sre-trace", type)
    {"x-sre-trace", value}
  end

  defp map_header(header, conn, type) do
    value = header_or_nil(conn, header, type)
    {"http.#{type}.header.#{String.downcase(header)}", value}
  end

  defp header_or_nil(conn, header, :request) do
    Plug.Conn.get_req_header(conn, String.downcase(header))
    |> clean_header()
  end

  defp header_or_nil(conn, header, :response) do
    Plug.Conn.get_resp_header(conn, String.downcase(header))
    |> clean_header()
  end

  defp clean_header(header) do
    case header do
      [] ->
        nil

      ["" | _] ->
        nil

      [value | _] ->
        value
    end
  end

  def body_size(conn, type) do
    case header_or_nil(conn, "content-length", type) do
      nil ->
        body_size_from_conn(conn, type)

      value ->
        case Integer.parse(value) do
          {size, _} -> size
          :error -> nil
        end
    end
  end

  defp body_size_from_conn(conn, type) do
    case type do
      :request ->
        nil

      :response ->
        case conn.resp_body do
          nil -> nil
          body -> IO.iodata_length(body)
        end
    end
  end

  defp headers_to_trace(:request) do
    Application.get_env(
      :opentelemetry_plug,
      :request_headers_to_trace,
      @default_request_headers_to_trace
    ) ++
      Application.get_env(:opentelemetry_plug, :extra_request_headers_to_trace, [])
  end

  defp headers_to_trace(:response) do
    Application.get_env(
      :opentelemetry_plug,
      :response_headers_to_trace,
      @default_response_headers_to_trace
    ) ++
      Application.get_env(:opentelemetry_plug, :extra_response_headers_to_trace, [])
  end
end
