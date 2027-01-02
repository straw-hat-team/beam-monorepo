defmodule Trogon.Test do
  @opts_schema NimbleOptions.new!(
                 verify_mailbox_on_exit: [
                   type: :boolean,
                   default: true,
                   doc: """
                   Runs `verify_mailbox_on_exit!/1` for every test in the module. Pass `false`
                   to leave a suite that does not assert every recorded call yet unchecked
                   while it migrates.
                   """
                 ]
               )

  @moduledoc """
  Sets a test module up to use every `Trogon.Test` mock, and holds the
  assertions they share.

  `use Trogon.Test` next to any case template, your own `DataCase` included, or
  once inside that template's `using` block:

      defmodule MyApp.BillingTest do
        use ExUnit.Case, async: true
        use Trogon.Test

        test "charges the configured tax rate" do
          TestApplication.expect_get_env(times: 1, returns: 0.07)

          tax_rate = MyApp.Billing.tax_rate()

          assert tax_rate == 0.07
          TestApplication.assert_received_get_env(:my_app, :tax_rate)
          Trogon.Test.assert_empty_mailbox()
        end
      end

  It aliases and requires every `Trogon.Test.Test*` helper and `Trogon.Test`,
  sets Mox to private mode for an `async: true` test and to global mode
  otherwise, verifies every Mox expectation when the test exits, runs
  `verify_mailbox_on_exit!/1`, and stubs each
  mock to call the real module until the test expects a call. `Trogon.Test.TestUUID`
  and `Trogon.Test.TestTelemetry` are included when the project depends on
  `:uniq` and `:telemetry`, `Trogon.Test.TestTaskSupervisor` when it depends on
  `:opentelemetry_process_propagator`, and `Trogon.Test.TestGRPC` when it depends on
  `:grpc_server` and `:mock_grpc`, and `Trogon.Test.TestOpenTelemetry` when it
  depends on `:opentelemetry`.

  Every expected call a mock records lands in the test's mailbox under the
  `Trogon.Test` tag, whichever mock recorded it. Each `assert_received_*` macro
  takes one of them out, so a test that ends with `assert_empty_mailbox/0`
  proves it asserted on every call the code under test made.
  `verify_mailbox_on_exit!/1` runs that check for every test when it exits.

  ## Options

  #{NimbleOptions.docs(@opts_schema)}

  An expected call rejects arguments of a type the real function never takes,
  and an `expect_*` function given `:returns` rejects a value the real function
  never returns, so a test cannot pass on a call production would never see.

  A library can define mocks of its own that record into the same mailbox. See
  `Trogon.Test.Recorder`.
  """

  defmacro __using__(opts) do
    opts = NimbleOptions.validate!(opts, @opts_schema)

    quote do
      require Trogon.Test
      unquote(Trogon.Test.__require_helpers__())
      setup {Mox, :set_mox_from_context}
      setup {Mox, :verify_on_exit!}
      unquote(Trogon.Test.__verify_mailbox_on_exit__(opts[:verify_mailbox_on_exit]))
      unquote(Trogon.Test.__stub_mocks__())
    end
  end

  @doc false
  def __require_helpers__ do
    requires =
      for helper <- helpers() do
        quote do
          alias unquote(helper)
          require unquote(helper)
        end
      end

    quote do: (unquote_splicing(requires))
  end

  @doc false
  def __verify_mailbox_on_exit__(true) do
    quote do
      setup {Trogon.Test, :verify_mailbox_on_exit!}
    end
  end

  def __verify_mailbox_on_exit__(false) do
    nil
  end

  @doc false
  def __stub_mocks__ do
    stubs =
      for helper <- stubbed() do
        quote do: setup({unquote(helper), :stub})
      end

    quote do: (unquote_splicing(stubs))
  end

  alias Trogon.Test.Recorder

  @typedoc """
  A process to allow: its pid, or the name it registers under.
  """
  @type process :: pid() | atom() | {:global, term()} | {:via, module(), term()}

  @allow_opts_schema NimbleOptions.new!(
                       owner: [
                         type: :pid,
                         doc: """
                         The test process that set the expectations and stubs. Defaults to the
                         calling process. Pass it when the caller is not the test, such as a
                         callback that runs in another process.
                         """
                       ],
                       mocks: [
                         type: {:list, :atom},
                         default: [],
                         doc: """
                         Mox mocks defined outside `Trogon.Test` to allow alongside its own, such
                         as a project's own `Mox.defmock/2` modules.
                         """
                       ]
                     )

  @doc """
  Allows a process to use the expectations and stubs a test set on every
  `Trogon.Test` mock.

  The test is the calling process unless given `:owner`.

  The test's `$callers`, such as a `Task`, need no allowance. A process started
  another way, such as a `GenServer` under a supervisor, does. A name is looked
  up each time the process calls a mock, so a test can allow a process before
  it starts:

      Trogon.Test.allow(MyApp.Worker)
      start_supervised!(MyApp.Worker)

  A process spawned outside the test, where the caller is not the test, names
  the test as `:owner`, and lists the project's own mocks in `:mocks`:

      test_pid = self()

      Trogon.Test.allow(worker_pid, owner: test_pid, mocks: [MyApp.MockMailer])

  ## Options

  #{NimbleOptions.docs(@allow_opts_schema)}
  """
  @spec allow(process(), keyword()) :: :ok
  def allow(process, opts \\ []) do
    opts = NimbleOptions.validate!(opts, @allow_opts_schema)
    owner = Keyword.get_lazy(opts, :owner, &self/0)
    Enum.each(mocks() ++ opts[:mocks], &Mox.allow(&1, owner, fn -> GenServer.whereis(process) end))
  end

  @doc """
  Fails the test when it exits if a call a `Trogon.Test` mock recorded was never
  asserted with an `assert_received_*` macro.

  `use Trogon.Test` runs it for every test unless given `verify_mailbox_on_exit: false`.
  A module that opts out, or does not `use Trogon.Test`, can still opt in per
  module or per `describe`, before the test expects any call:

      setup {Trogon.Test, :verify_mailbox_on_exit!}

  The check runs after the test process exits, so it cannot see the mailbox.
  It counts the calls each `assert_received_*` macro takes out, so a call
  consumed with a plain `assert_received/1` still counts as unasserted. Tests
  that assert with plain `assert_received/1` end with `assert_empty_mailbox/0`
  instead.

  Takes the test context so it can be given to `setup/1`.
  """
  @spec verify_mailbox_on_exit!(map()) :: :ok
  def verify_mailbox_on_exit!(_context \\ %{}) do
    tracker = Recorder.start_tracking()

    ExUnit.Callbacks.on_exit(fn ->
      try do
        Recorder.verify!(tracker)
      after
        Recorder.stop_tracking(tracker)
      end
    end)
  end

  @doc """
  Asserts that the test asserted on every call a `Trogon.Test` mock recorded.

  Messages that no `Trogon.Test` mock sent are left alone.
  """
  defmacro assert_empty_mailbox do
    quote do
      ExUnit.Assertions.refute_received({Trogon.Test, _})
    end
  end

  defp mocks do
    [
      Trogon.Test.MockApplication,
      Trogon.Test.MockDateTime,
      Trogon.Test.MockEnum,
      Trogon.Test.MockProcess,
      Trogon.Test.MockRand,
      Trogon.Test.MockTask
    ] ++ uniq_mocks() ++ otel_task_supervisor_mocks()
  end

  defp stubbed do
    [
      Trogon.Test.TestApplication,
      Trogon.Test.TestDateTime,
      Trogon.Test.TestEnum,
      Trogon.Test.TestProcess,
      Trogon.Test.TestRand,
      Trogon.Test.TestTask
    ] ++ uniq_stubbed() ++ otel_task_supervisor_stubbed()
  end

  defp helpers do
    stubbed() ++ telemetry_helpers() ++ grpc_helpers() ++ open_telemetry_helpers()
  end

  if Code.ensure_loaded?(Uniq.UUID) do
    defp uniq_mocks, do: [Trogon.Test.MockUUID]
    defp uniq_stubbed, do: [Trogon.Test.TestUUID]
  else
    defp uniq_mocks, do: []
    defp uniq_stubbed, do: []
  end

  if Code.ensure_loaded?(OpentelemetryProcessPropagator.Task.Supervisor) do
    defp otel_task_supervisor_mocks, do: [Trogon.Test.MockTaskSupervisor]
    defp otel_task_supervisor_stubbed, do: [Trogon.Test.TestTaskSupervisor]
  else
    defp otel_task_supervisor_mocks, do: []
    defp otel_task_supervisor_stubbed, do: []
  end

  if Code.ensure_loaded?(GRPC.Server.Stream) and Code.ensure_loaded?(MockGRPC) do
    defp grpc_helpers, do: [Trogon.Test.TestGRPC]
  else
    defp grpc_helpers, do: []
  end

  if Code.ensure_loaded?(:otel_span_processor) do
    defp open_telemetry_helpers, do: [Trogon.Test.TestOpenTelemetry]
  else
    defp open_telemetry_helpers, do: []
  end

  if Code.ensure_loaded?(:telemetry) do
    defp telemetry_helpers, do: [Trogon.Test.TestTelemetry]
  else
    defp telemetry_helpers, do: []
  end
end
