if Code.ensure_loaded?(OpentelemetryProcessPropagator.Task.Supervisor) do
  defmodule Trogon.Test.TestTaskSupervisor do
    @moduledoc """
    Helpers for `Trogon.Test.MockTaskSupervisor`, the Mox mock of
    `OpentelemetryProcessPropagator.Task.Supervisor`, that expect a call and
    assert on what it was given.

    Available when the project depends on `:opentelemetry_process_propagator`.

    Code that calls `OpentelemetryProcessPropagator.Task.Supervisor.start_child/5`
    directly gives a test no way to assert which work it started, and the
    child runs on its own, so a test of what happens when the supervisor cannot
    start it has to overload a real supervisor. Start children through a facade
    the project compiles in, the real supervisor module in every environment but
    test:

        defmodule MyApp do
          @task_supervisor Application.compile_env(
                             :my_app,
                             [__MODULE__, :task_supervisor],
                             OpentelemetryProcessPropagator.Task.Supervisor
                           )

          defdelegate start_child(supervisor, module, function, args, opts \\\\ []), to: @task_supervisor
        end

    and in `config/test.exs`:

        config :my_app, MyApp, task_supervisor: Trogon.Test.MockTaskSupervisor

    Only the form that takes a module, a function name, and a list of arguments
    is mocked. Those are plain data a test can assert on, which a closure is
    not, so the closure form and the `*_with_span` and `*_with_linked_span`
    variants are left out. Delegate `start_child/4` or `start_child/5`, and the
    helpers below cover both.

    `use Trogon.Test` stubs the mock to start real children. An expected call
    starts a real child too, with the caller's OpenTelemetry context, and Mox
    fails the test when it exits if the code under test did not make the call as
    many times as expected:

        use Trogon.Test

        test "sends the receipt in the background" do
          start_supervised!({Task.Supervisor, name: MyApp.TaskSupervisor})
          TestTaskSupervisor.expect_start_child(times: 1)

          assert :ok = MyApp.Orders.place()

          TestTaskSupervisor.assert_received_start_child(
            MyApp.TaskSupervisor,
            MyApp.Receipts,
            :send,
            [1],
            []
          )
          Trogon.Test.assert_empty_mailbox()
        end

    Every `expect_*` function takes `:times`, how many calls the expectation
    covers, `1` by default. A call past `:times` raises `Mox.UnexpectedCallError`.

    `expect_start_child_error/1` starts nothing and returns `{:error, reason}`,
    `:max_children` by default, so a test can drive the code that handles a
    supervisor at its limit:

        test "gives up on the receipt when the supervisor is full" do
          TestTaskSupervisor.expect_start_child_error(times: 1, reason: :max_children)

          assert {:error, :receipt_not_sent} = MyApp.Orders.place()

          TestTaskSupervisor.assert_received_start_child(
            MyApp.TaskSupervisor,
            MyApp.Receipts,
            :send,
            [1],
            []
          )
          Trogon.Test.assert_empty_mailbox()
        end

    An expected call records the supervisor, the module, the function, the
    arguments, and the options it was given, in the mailbox of the test that set
    it, for `assert_received_start_child/5`. `start_child/4` records the empty
    options.

    The child runs with the caller in its `$callers`, so the mocks it calls reach
    the test's expectations without `Trogon.Test.allow/1`, as with
    `Task.async/1`. The expectations reach the test's `$callers`, such as a
    `Task`, and a process allowed with `Trogon.Test.allow/1`.

    `start_child` does not wait for the child. A test waits for an effect of the
    child, such as a message the child sends with `assert_receive/2`, before it
    asserts on what the child did.
    """

    alias OpentelemetryProcessPropagator.Task.Supervisor, as: PropagatorSupervisor
    alias Trogon.Test.Expectation
    alias Trogon.Test.MockTaskSupervisor
    alias Trogon.Test.Recorder

    @typedoc "Options every `expect_*` function takes."
    @type expect_opts :: [times: non_neg_integer()]

    @typedoc "Options `expect_start_child_error/1` takes."
    @type expect_error_opts :: [times: non_neg_integer(), reason: term()]

    @doc """
    Stubs `Trogon.Test.MockTaskSupervisor` to start real children.

    Takes the test context so it can be given to `setup/1` as
    `setup {Trogon.Test.TestTaskSupervisor, :stub}`.
    """
    @spec stub(map()) :: :ok
    def stub(_context \\ %{}) do
      Mox.stub_with(MockTaskSupervisor, __MODULE__.PropagatorTaskSupervisor)
      :ok
    end

    @doc """
    Expects `start_child/5` on the mock, starting a real child that runs the
    module, function, and arguments it was given, with the caller's
    OpenTelemetry context, and returning the real result.
    """
    @spec expect_start_child(expect_opts()) :: module()
    def expect_start_child(opts \\ []) do
      recorder = Recorder.new()

      Mox.expect(
        MockTaskSupervisor,
        :start_child,
        Expectation.times!(opts),
        fn supervisor, module, function, args, start_opts
           when is_atom(module) and is_atom(function) and is_list(args) and is_list(start_opts) ->
          # Record first, so the call is asserted even when the real call exits,
          # such as for a supervisor name nothing registered.
          Expectation.record(
            recorder,
            __MODULE__,
            {:start_child, [supervisor, module, function, args, start_opts]},
            :ok
          )

          PropagatorSupervisor.start_child(supervisor, module, function, args, start_opts)
        end
      )
    end

    @doc """
    Expects `start_child/5` on the mock, starting nothing and returning
    `{:error, reason}`.

    Takes `:reason`, `:max_children` by default, the error a supervisor at its
    `:max_children` limit returns.
    """
    @spec expect_start_child_error(expect_error_opts()) :: module()
    def expect_start_child_error(opts \\ []) do
      recorder = Recorder.new()
      reason = Keyword.get(opts, :reason, :max_children)

      Mox.expect(
        MockTaskSupervisor,
        :start_child,
        Expectation.times!(opts),
        fn supervisor, module, function, args, start_opts
           when is_atom(module) and is_atom(function) and is_list(args) and is_list(start_opts) ->
          Expectation.record(
            recorder,
            __MODULE__,
            {:start_child, [supervisor, module, function, args, start_opts]},
            {:error, reason}
          )
        end
      )
    end

    @doc """
    Asserts an expected `start_child/5` call was given `supervisor`, `module`,
    `function`, `args`, and `opts`.
    """
    defmacro assert_received_start_child(supervisor, module, function, args, opts) do
      quote bind_quoted: [supervisor: supervisor, module: module, function: function, args: args, opts: opts] do
        Recorder.asserted(
          ExUnit.Assertions.assert_received(
            {Trogon.Test,
             {Trogon.Test.TestTaskSupervisor, {:start_child, [^supervisor, ^module, ^function, ^args, ^opts]}}}
          )
        )
      end
    end
  end
end
