if Code.ensure_loaded?(:otel_span_processor) do
  defmodule Trogon.Test.TestOpenTelemetry do
    @moduledoc """
    Helpers that assert on the OpenTelemetry spans a test caused, from
    `async: true` tests.

    Available when the project depends on `:opentelemetry` 1.2 or later.

    An OpenTelemetry exporter is global: it receives the spans every process
    ends, so an exporter pointed at one test also hands it the spans every
    concurrent test ends. `Trogon.Test.TestOpenTelemetry.SpanProcessor` sends
    each span only to the test that caused it. Run it in `config/test.exs`:

        config :opentelemetry,
          traces_exporter: :none,
          processors: [{Trogon.Test.TestOpenTelemetry.SpanProcessor, %{}}]

    A test calls `capture_spans/0`, then asserts on the spans it caused:

        use ExUnit.Case, async: true
        use Trogon.Test

        test "traces the charge" do
          TestOpenTelemetry.capture_spans()

          MyApp.Billing.charge(100)

          span = TestOpenTelemetry.assert_receive_span(TestOpenTelemetry.span(name: "billing.charge"))
          assert %{"billing.amount" => 100} = TestOpenTelemetry.attributes(span)
        end

    A span belongs to the test when the test process, or a process with the
    test in its `$callers` such as a `Task`, starts or ends it, or when it is
    part of a trace one of those processes started. So a span another process
    ends, on a trace the test propagated to it through a job's metadata or a
    request's headers, reaches the test as well.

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

    alias Trogon.Test.TestOpenTelemetry.SpanProcessor

    for {name, spec} <- Record.extract_all(from_lib: "opentelemetry/include/otel_span.hrl"),
        name in [:span, :link, :event] do
      Record.defrecord(name, spec)
    end

    for {name, spec} <- Record.extract_all(from_lib: "opentelemetry_api/include/opentelemetry.hrl"),
        name in [:span_ctx, :status] do
      Record.defrecord(name, spec)
    end

    @doc """
    Sends every span the test causes from now on to the test's mailbox, until
    the test exits.

    Raises `ArgumentError` when `Trogon.Test.TestOpenTelemetry.SpanProcessor`
    is not running.
    """
    @spec capture_spans() :: :ok
    def capture_spans, do: SpanProcessor.capture(self())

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
    Returns every span that reaches the test until none arrives for `idle`
    milliseconds, in the order they arrived.

    Use it to take a whole trace whose spans other processes end, in no
    particular order.
    """
    @spec collect_spans(non_neg_integer()) :: [tuple()]
    def collect_spans(idle \\ 100) when is_integer(idle) and idle >= 0, do: collect_spans(idle, [])

    defp collect_spans(idle, acc) do
      receive do
        {__MODULE__, span} -> collect_spans(idle, [span | acc])
      after
        idle -> Enum.reverse(acc)
      end
    end

    @doc """
    Asserts a span matching the pattern arrives within the `assert_receive`
    timeout, and returns it.
    """
    defmacro assert_receive_span(pattern) do
      quote do
        {Trogon.Test.TestOpenTelemetry, span} =
          ExUnit.Assertions.assert_receive({Trogon.Test.TestOpenTelemetry, unquote(pattern)})

        span
      end
    end

    @doc """
    Asserts a span matching the pattern arrives within `timeout` milliseconds,
    and returns it.
    """
    defmacro assert_receive_span(pattern, timeout) do
      quote do
        {Trogon.Test.TestOpenTelemetry, span} =
          ExUnit.Assertions.assert_receive({Trogon.Test.TestOpenTelemetry, unquote(pattern)}, unquote(timeout))

        span
      end
    end

    @doc """
    Asserts `count` spans matching the pattern arrive within `timeout`
    milliseconds, the `assert_receive` timeout by default, and returns them in
    the order they arrived.

    Spans that do not match stay in the mailbox, and so do the ones that
    matched when fewer than `count` arrive.
    """
    defmacro assert_receive_spans(pattern, count, timeout \\ nil) do
      quote do
        unquote(__MODULE__).__receive_spans__(
          fn span -> match?(unquote(pattern), span) end,
          unquote(count),
          unquote(timeout),
          unquote(Macro.to_string(pattern))
        )
      end
    end

    @doc """
    Asserts no span matching the pattern has arrived.

    A span another process ends may not have arrived yet. Refute after
    asserting on a span that ended later.
    """
    defmacro refute_received_span(pattern) do
      quote do
        ExUnit.Assertions.refute_received({Trogon.Test.TestOpenTelemetry, unquote(pattern)})
      end
    end

    @doc false
    @spec __receive_spans__((tuple() -> boolean()), non_neg_integer(), timeout() | nil, String.t()) :: [tuple()]
    def __receive_spans__(matches?, count, timeout, pattern) when is_integer(count) and count >= 0 do
      timeout = timeout || Application.fetch_env!(:ex_unit, :assert_receive_timeout)
      deadline = System.monotonic_time(:millisecond) + timeout
      receive_spans(matches?, count, deadline, pattern, [], [])
    end

    defp receive_spans(_matches?, 0, _deadline, _pattern, found, skipped) do
      requeue(skipped)
      Enum.reverse(found)
    end

    defp receive_spans(matches?, count, deadline, pattern, found, skipped) do
      wait = max(deadline - System.monotonic_time(:millisecond), 0)

      receive do
        {__MODULE__, span} ->
          if matches?.(span) do
            receive_spans(matches?, count - 1, deadline, pattern, [span | found], skipped)
          else
            receive_spans(matches?, count, deadline, pattern, found, [span | skipped])
          end
      after
        wait ->
          requeue(skipped ++ found)

          ExUnit.Assertions.flunk("""
          expected #{count} more span(s) matching #{pattern}, received #{length(found)}:

          #{inspect(Enum.reverse(found), pretty: true)}
          """)
      end
    end

    defp requeue(skipped) do
      for span <- Enum.reverse(skipped), do: send(self(), {__MODULE__, span})
    end
  end

  defmodule Trogon.Test.TestOpenTelemetry.SpanProcessor do
    @moduledoc """
    An OpenTelemetry span processor that sends each span that ends to the
    test that caused it, for `Trogon.Test.TestOpenTelemetry`.

    Run it in `config/test.exs`:

        config :opentelemetry,
          traces_exporter: :none,
          processors: [{Trogon.Test.TestOpenTelemetry.SpanProcessor, %{}}]
    """

    @behaviour :otel_span_processor

    require Record

    for {name, spec} <- Record.extract_all(from_lib: "opentelemetry/include/otel_span.hrl"), name == :span do
      Record.defrecordp(name, spec)
    end

    @table __MODULE__

    @doc false
    @spec start_link(term()) :: Agent.on_start()
    def start_link(_config) do
      Agent.start_link(fn ->
        :ets.new(@table, [:named_table, :public, :set, read_concurrency: true, write_concurrency: true])
      end)
    end

    @doc false
    @spec capture(pid()) :: :ok
    def capture(test) do
      if :ets.whereis(@table) == :undefined do
        raise ArgumentError, """
        expected #{inspect(__MODULE__)} to be running, start :opentelemetry and configure, in config/test.exs:

            config :opentelemetry,
              traces_exporter: :none,
              processors: [{#{inspect(__MODULE__)}, %{}}]
        """
      end

      :ets.insert(@table, {{:test, test}, test})
      ExUnit.Callbacks.on_exit(fn -> release(test) end)
      :ok
    end

    defp release(test) do
      :ets.match_delete(@table, {:_, test})
    rescue
      ArgumentError -> :ok
    end

    @impl :otel_span_processor
    def on_start(_ctx, span, _config) do
      with test when is_pid(test) <- process_owner() do
        :ets.insert_new(@table, {{:trace, span(span, :trace_id)}, test})
      end

      span
    end

    @impl :otel_span_processor
    def on_end(span, _config) do
      with test when is_pid(test) <- trace_owner(span(span, :trace_id)) || process_owner() do
        send(test, {Trogon.Test.TestOpenTelemetry, span})
      end

      true
    end

    @impl :otel_span_processor
    def force_flush(_config), do: :ok

    defp trace_owner(trace_id) do
      case lookup({:trace, trace_id}) do
        [{_key, test}] -> test
        _none -> nil
      end
    end

    defp process_owner do
      Enum.find_value([self() | Process.get(:"$callers", [])], fn pid ->
        case lookup({:test, pid}) do
          [{_key, test}] -> test
          _none -> nil
        end
      end)
    end

    defp lookup(key) do
      :ets.lookup(@table, key)
    rescue
      ArgumentError -> []
    end
  end
end
