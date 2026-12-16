if Code.ensure_loaded?(OpentelemetryProcessPropagator.Task.Supervisor) do
  defmodule Trogon.Test.TestTaskSupervisor.PropagatorTaskSupervisor do
    @moduledoc false
    @behaviour Trogon.Test.Behaviour.TaskSupervisor

    alias Trogon.Test.MockTaskSupervisor

    # The short arity calls the mock with the default options, so an
    # expectation on `start_child/5` covers the shorter call too.
    @impl true
    def start_child(supervisor, module, function_name, args) do
      MockTaskSupervisor.start_child(supervisor, module, function_name, args, [])
    end

    @impl true
    defdelegate start_child(supervisor, module, function_name, args, opts),
      to: OpentelemetryProcessPropagator.Task.Supervisor
  end
end
