if Code.ensure_loaded?(:otel_batch_processor) do
  defmodule Trogon.Test.TestOpenTelemetry do
    @moduledoc """
    Helpers that assert on the OpenTelemetry spans a test caused.

    Available when the project depends on `:opentelemetry` 1.2 or later.

    Export spans with the simple processor in `config/test.exs`, so each span
    is exported as it ends instead of in batches every few seconds:

        config :opentelemetry,
          traces_exporter: :none,
          processors: [{:otel_simple_processor, %{}}]

    `capture_spans/0` points the processor the project runs at the test's
    mailbox. The exporter is global: it receives the spans every process ends,
    not only the test's, so a test that captures spans runs with `async: false`:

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

    @processors [
      {:otel_simple_processor, :otel_simple_processor_global},
      {:otel_batch_processor, :otel_batch_processor_global}
    ]

    @doc """
    Exports every span that ends to the test's mailbox, through the simple or
    batch processor the running `:opentelemetry` application started.

    It leaves the application and its configuration alone. Once the test
    exits, the spans go to a process that no longer exists and are dropped,
    until another test captures them.

    The batch processor exports every few seconds, so assert on spans with
    `assert_receive_span/1`, which waits, rather than `assert_received/1`.

    Raises `ArgumentError` when neither processor is running.
    """
    @spec capture_spans() :: :ok
    def capture_spans do
      processors = for {module, name} <- @processors, Process.whereis(name), do: module

      if processors == [] do
        raise ArgumentError, """
        expected :opentelemetry to run :otel_simple_processor or :otel_batch_processor, \
        start :opentelemetry and configure, in config/test.exs:

            config :opentelemetry,
              traces_exporter: :none,
              processors: [{:otel_simple_processor, %{}}]
        """
      end

      for module <- processors, do: :ok = module.set_exporter(:otel_exporter_pid, self())
      :ok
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
    def events(span(events: events)), do: events |> :otel_events.list() |> Enum.reverse()

    @doc """
    Returns the links of a `span` record, in the order they were given.
    """
    @spec links(tuple()) :: [tuple()]
    def links(span(links: links)), do: links |> :otel_links.list() |> Enum.reverse()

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
