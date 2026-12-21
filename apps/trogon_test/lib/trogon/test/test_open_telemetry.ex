if Code.ensure_loaded?(:otel_batch_processor) do
  defmodule Trogon.Test.TestOpenTelemetry do
    @moduledoc """
    Helpers that assert on the OpenTelemetry spans a test caused.

    Available when the project depends on `:opentelemetry`.

    `capture_spans/0` restarts the `:opentelemetry` application so every span
    that ends is exported to the test's mailbox. The exporter is global: it
    receives the spans every process ends, not only the test's, so a test that
    captures spans runs with `async: false`:

        use ExUnit.Case, async: false
        use Trogon.Test

        test "traces the charge" do
          TestOpenTelemetry.capture_spans()

          MyApp.Billing.charge(100)

          span = TestOpenTelemetry.assert_receive_span(TestOpenTelemetry.span(name: "billing.charge"))
          assert %{"billing.amount" => 100} = TestOpenTelemetry.attributes(span)
        end

    The spans are Erlang records. This module defines the `span`, `span_ctx`,
    `link`, `event` and `status` record macros from the OpenTelemetry headers,
    so a test matches on them with `TestOpenTelemetry.span(name: "billing.charge")`,
    or reads a field with `TestOpenTelemetry.span(span, :parent_span_id)`,
    without extracting the records itself.

    Spans go to the test's mailbox under their own tag, so
    `Trogon.Test.assert_empty_mailbox/0` and
    `Trogon.Test.verify_mailbox_on_exit!/1` never count them.
    """

    require Record

    for {name, spec} <- Record.extract_all(from_lib: "opentelemetry/include/otel_span.hrl"),
        name in [:span, :link, :event] do
      Record.defrecord(name, spec)
    end

    for {name, spec} <- Record.extract_all(from_lib: "opentelemetry_api/include/opentelemetry.hrl"),
        name in [:span_ctx, :status] do
      Record.defrecord(name, spec)
    end

    @doc """
    Restarts `:opentelemetry` to export every span that ends to the test's
    mailbox. Once the test exits, the spans go to a process that no longer
    exists and are dropped, until another test captures them.

    Spans are exported in batches every millisecond, so assert on them with
    `assert_receive_span/1`, which waits, rather than `assert_received/1`.
    """
    @spec capture_spans() :: :ok
    def capture_spans do
      _ = Application.stop(:opentelemetry)
      Application.put_env(:opentelemetry, :tracer, :otel_tracer_default)
      Application.put_env(:opentelemetry, :traces_exporter, :none)
      Application.put_env(:opentelemetry, :processors, [{:otel_batch_processor, %{scheduled_delay_ms: 1}}])
      {:ok, _} = Application.ensure_all_started(:opentelemetry)

      :otel_batch_processor.set_exporter(:otel_exporter_pid, self())
    end

    @doc """
    Returns the attributes of a `span`, `link` or `event` record as a map.
    """
    @spec attributes(tuple()) :: map()
    def attributes(span(attributes: attributes)), do: :otel_attributes.map(attributes)
    def attributes(link(attributes: attributes)), do: :otel_attributes.map(attributes)
    def attributes(event(attributes: attributes)), do: :otel_attributes.map(attributes)

    @doc """
    Returns the events recorded on a `span` record, in the order they were added.
    """
    @spec events(tuple()) :: [tuple()]
    def events(span(events: events)), do: :otel_events.list(events)

    @doc """
    Returns the links of a `span` record.
    """
    @spec links(tuple()) :: [tuple()]
    def links(span(links: links)), do: :otel_links.list(links)

    @doc """
    Asserts a span matching the pattern is exported within the `assert_receive`
    timeout, and returns it.
    """
    defmacro assert_receive_span(pattern) do
      quote do
        {:span, span} = ExUnit.Assertions.assert_receive({:span, unquote(pattern)})
        span
      end
    end

    @doc """
    Asserts a span matching the pattern is exported within `timeout`
    milliseconds, and returns it.
    """
    defmacro assert_receive_span(pattern, timeout) do
      quote do
        {:span, span} = ExUnit.Assertions.assert_receive({:span, unquote(pattern)}, unquote(timeout))
        span
      end
    end

    @doc """
    Asserts no span matching the pattern has been exported.

    Spans are exported in batches, so a span that ended an instant ago may not
    have arrived yet. Refute after asserting on a span that ended later.
    """
    defmacro refute_received_span(pattern) do
      quote do
        ExUnit.Assertions.refute_received({:span, unquote(pattern)})
      end
    end
  end
end
