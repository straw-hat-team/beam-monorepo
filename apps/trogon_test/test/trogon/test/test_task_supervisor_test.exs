defmodule Trogon.Test.TestTaskSupervisorTest do
  use ExUnit.Case, async: true
  use Trogon.Test

  alias Trogon.Test.MockDateTime
  alias Trogon.Test.MockTaskSupervisor

  @ctx_key :trogon_test_task_supervisor_test

  setup context do
    supervisor = start_supervised!(Task.Supervisor)
    full = if context[:max_children], do: start_supervised!({Task.Supervisor, max_children: 0}, id: :full)
    {:ok, supervisor: supervisor, full: full}
  end

  @doc false
  def report(test, value), do: send(test, {:reported, value})

  @doc false
  def report_now(test), do: send(test, {:reported, MockDateTime.utc_now()})

  @doc false
  def report_context(test), do: send(test, {:reported, OpenTelemetry.Ctx.get_value(@ctx_key, :missing)})

  @doc false
  def report_callers(test), do: send(test, {:reported, Process.get(:"$callers")})

  describe "stub/1" do
    test "starts a real child running the function", %{supervisor: supervisor} do
      assert {:ok, pid} = MockTaskSupervisor.start_child(supervisor, __MODULE__, :report, [self(), :real], [])

      assert is_pid(pid)
      assert_receive {:reported, :real}
    end

    test "starts a real child for the default options", %{supervisor: supervisor} do
      assert {:ok, pid} = MockTaskSupervisor.start_child(supervisor, __MODULE__, :report, [self(), :real])

      assert is_pid(pid)
      assert_receive {:reported, :real}
    end

    test "starts the child with the caller in its $callers", %{supervisor: supervisor} do
      test = self()

      MockTaskSupervisor.start_child(supervisor, __MODULE__, :report_callers, [test])

      assert_receive {:reported, callers}
      assert callers == [test]
    end
  end

  describe "expect_start_child/1" do
    test "records the call even when the real call exits" do
      TestTaskSupervisor.expect_start_child(times: 1)

      assert {:noproc, _} =
               catch_exit(
                 MockTaskSupervisor.start_child(:unregistered_supervisor, __MODULE__, :report, [self(), :x], [])
               )

      TestTaskSupervisor.assert_received_start_child(:unregistered_supervisor, __MODULE__, :report, [self(), :x], [])
      Trogon.Test.assert_empty_mailbox()
    end

    test "starts a real child and records the call", %{supervisor: supervisor} do
      TestTaskSupervisor.expect_start_child(times: 1)

      assert {:ok, pid} =
               MockTaskSupervisor.start_child(supervisor, __MODULE__, :report, [self(), :real], shutdown: 500)

      assert is_pid(pid)
      assert_receive {:reported, :real}
      TestTaskSupervisor.assert_received_start_child(supervisor, __MODULE__, :report, [self(), :real], shutdown: 500)
      Trogon.Test.assert_empty_mailbox()
    end

    test "covers start_child/4, recording the empty options", %{supervisor: supervisor} do
      TestTaskSupervisor.expect_start_child(times: 1)

      assert {:ok, _pid} = MockTaskSupervisor.start_child(supervisor, __MODULE__, :report, [self(), :real])

      assert_receive {:reported, :real}
      TestTaskSupervisor.assert_received_start_child(supervisor, __MODULE__, :report, [self(), :real], [])
      Trogon.Test.assert_empty_mailbox()
    end

    test "runs the child with the caller in its $callers, so the mocks it calls reach the test", %{
      supervisor: supervisor
    } do
      TestTaskSupervisor.expect_start_child(times: 1)
      TestDateTime.expect_utc_now(times: 1, returns: ~U[2026-01-01 00:00:00.000000Z])

      MockTaskSupervisor.start_child(supervisor, __MODULE__, :report_now, [self()])

      assert_receive {:reported, ~U[2026-01-01 00:00:00.000000Z]}
      TestTaskSupervisor.assert_received_start_child(supervisor, __MODULE__, :report_now, [self()], [])
      TestDateTime.assert_received_utc_now()
      Trogon.Test.assert_empty_mailbox()
    end

    test "propagates the caller's OpenTelemetry context to the child", %{supervisor: supervisor} do
      TestTaskSupervisor.expect_start_child(times: 1)
      OpenTelemetry.Ctx.set_value(@ctx_key, :from_test)

      MockTaskSupervisor.start_child(supervisor, __MODULE__, :report_context, [self()])

      assert_receive {:reported, :from_test}
      TestTaskSupervisor.assert_received_start_child(supervisor, __MODULE__, :report_context, [self()], [])
      Trogon.Test.assert_empty_mailbox()
    end

    test "covers one call by default", %{supervisor: supervisor} do
      TestTaskSupervisor.expect_start_child()

      MockTaskSupervisor.start_child(supervisor, __MODULE__, :report, [self(), :first])

      assert_raise Mox.UnexpectedCallError, fn ->
        MockTaskSupervisor.start_child(supervisor, __MODULE__, :report, [self(), :second])
      end

      assert_receive {:reported, :first}
      refute_receive {:reported, :second}, 20
      TestTaskSupervisor.assert_received_start_child(supervisor, __MODULE__, :report, [self(), :first], [])
      Trogon.Test.assert_empty_mailbox()
    end

    test "covers as many calls as times", %{supervisor: supervisor} do
      TestTaskSupervisor.expect_start_child(times: 2)

      MockTaskSupervisor.start_child(supervisor, __MODULE__, :report, [self(), :first])
      MockTaskSupervisor.start_child(supervisor, __MODULE__, :report, [self(), :second], [])

      assert_receive {:reported, :first}
      assert_receive {:reported, :second}
      TestTaskSupervisor.assert_received_start_child(supervisor, __MODULE__, :report, [self(), :first], [])
      TestTaskSupervisor.assert_received_start_child(supervisor, __MODULE__, :report, [self(), :second], [])
      Trogon.Test.assert_empty_mailbox()
    end

    test "rejects a :times that is not a non-negative integer" do
      for times <- [-1, 1.5, :once] do
        assert_raise ArgumentError, ~r/:times/, fn -> TestTaskSupervisor.expect_start_child(times: times) end
        assert_raise ArgumentError, ~r/:times/, fn -> TestTaskSupervisor.expect_start_child_error(times: times) end
      end
    end
  end

  describe "expect_start_child_error/1" do
    test "returns {:error, :max_children} by default and starts no child", %{supervisor: supervisor} do
      TestTaskSupervisor.expect_start_child_error(times: 1)

      assert MockTaskSupervisor.start_child(supervisor, __MODULE__, :report, [self(), :real], []) ==
               {:error, :max_children}

      refute_receive {:reported, _value}, 20
      assert Task.Supervisor.children(supervisor) == []
      TestTaskSupervisor.assert_received_start_child(supervisor, __MODULE__, :report, [self(), :real], [])
      Trogon.Test.assert_empty_mailbox()
    end

    test "returns the reason it was given", %{supervisor: supervisor} do
      TestTaskSupervisor.expect_start_child_error(times: 1, reason: :boom)

      assert MockTaskSupervisor.start_child(supervisor, __MODULE__, :report, [self(), :real]) == {:error, :boom}

      refute_receive {:reported, _value}, 20
      TestTaskSupervisor.assert_received_start_child(supervisor, __MODULE__, :report, [self(), :real], [])
      Trogon.Test.assert_empty_mailbox()
    end

    test "covers one call by default", %{supervisor: supervisor} do
      TestTaskSupervisor.expect_start_child_error()

      MockTaskSupervisor.start_child(supervisor, __MODULE__, :report, [self(), :real])

      assert_raise Mox.UnexpectedCallError, fn ->
        MockTaskSupervisor.start_child(supervisor, __MODULE__, :report, [self(), :real])
      end

      TestTaskSupervisor.assert_received_start_child(supervisor, __MODULE__, :report, [self(), :real], [])
      Trogon.Test.assert_empty_mailbox()
    end
  end

  describe "real supervisor" do
    @tag :max_children
    test "returns the error the mock returns for a supervisor at its limit", %{full: full} do
      real = OpentelemetryProcessPropagator.Task.Supervisor.start_child(full, __MODULE__, :report, [self(), :real], [])
      TestTaskSupervisor.expect_start_child_error(times: 1)

      mocked = MockTaskSupervisor.start_child(full, __MODULE__, :report, [self(), :real])

      assert real == {:error, :max_children}
      assert mocked == real
      TestTaskSupervisor.assert_received_start_child(full, __MODULE__, :report, [self(), :real], [])
      Trogon.Test.assert_empty_mailbox()
    end
  end

  describe "OpentelemetryProcessPropagator.Task.Supervisor contract" do
    test "rejects arguments that are not a list, as the real function does", %{supervisor: supervisor} do
      TestTaskSupervisor.expect_start_child(times: 1)
      TestTaskSupervisor.expect_start_child_error(times: 1)

      assert_raise FunctionClauseError, fn ->
        MockTaskSupervisor.start_child(supervisor, __MODULE__, :report, %{test: self()}, [])
      end

      assert_raise FunctionClauseError, fn ->
        MockTaskSupervisor.start_child(supervisor, __MODULE__, :report, %{test: self()}, [])
      end

      Trogon.Test.assert_empty_mailbox()
    end

    test "rejects a function name that is not an atom and options that are not a list", %{supervisor: supervisor} do
      TestTaskSupervisor.expect_start_child(times: 2)

      assert_raise FunctionClauseError, fn ->
        MockTaskSupervisor.start_child(supervisor, __MODULE__, "report", [], [])
      end

      assert_raise FunctionClauseError, fn ->
        MockTaskSupervisor.start_child(supervisor, __MODULE__, :report, [], %{shutdown: 500})
      end

      Trogon.Test.assert_empty_mailbox()
    end

    test "rejects a module that is not an atom", %{supervisor: supervisor} do
      TestTaskSupervisor.expect_start_child(times: 1)

      assert_raise FunctionClauseError, fn ->
        MockTaskSupervisor.start_child(supervisor, "module", :report, [], [])
      end

      Trogon.Test.assert_empty_mailbox()
    end
  end

  describe "assert_received_start_child/5" do
    test "fails on other arguments", %{supervisor: supervisor} do
      TestTaskSupervisor.expect_start_child(times: 1)
      MockTaskSupervisor.start_child(supervisor, __MODULE__, :report, [self(), :real])

      assert_raise ExUnit.AssertionError, fn ->
        TestTaskSupervisor.assert_received_start_child(supervisor, __MODULE__, :report, [self(), :other], [])
      end

      TestTaskSupervisor.assert_received_start_child(supervisor, __MODULE__, :report, [self(), :real], [])
      Trogon.Test.assert_empty_mailbox()
    end

    test "fails when no call was made", %{supervisor: supervisor} do
      assert_raise ExUnit.AssertionError, fn ->
        TestTaskSupervisor.assert_received_start_child(supervisor, __MODULE__, :report, [], [])
      end
    end
  end

  describe "process ownership" do
    test "reaches the test's $callers", %{supervisor: supervisor} do
      TestTaskSupervisor.expect_start_child(times: 1)

      test = self()

      Task.await(
        Task.async(fn -> MockTaskSupervisor.start_child(supervisor, __MODULE__, :report, [test, :nested], []) end)
      )

      assert_receive {:reported, :nested}
      TestTaskSupervisor.assert_received_start_child(supervisor, __MODULE__, :report, [test, :nested], [])
      Trogon.Test.assert_empty_mailbox()
    end
  end
end
