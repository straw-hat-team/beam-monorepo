if Code.ensure_loaded?(OpentelemetryProcessPropagator.Task.Supervisor) do
  defmodule Trogon.Test.Behaviour.TaskSupervisor do
    @moduledoc """
    The `OpentelemetryProcessPropagator.Task.Supervisor` functions
    `Trogon.Test.MockTaskSupervisor` mocks.

    Only the `start_child` form that takes a module, a function name, and a list
    of arguments is mocked. Those three are plain data a test can assert on,
    which a closure is not, so the closure form and the `*_with_span` and
    `*_with_linked_span` variants are left out.
    """

    @callback start_child(
                supervisor :: Supervisor.supervisor(),
                module :: module(),
                function_name :: atom(),
                args :: [term()]
              ) :: DynamicSupervisor.on_start_child()
    @callback start_child(
                supervisor :: Supervisor.supervisor(),
                module :: module(),
                function_name :: atom(),
                args :: [term()],
                opts :: keyword()
              ) :: DynamicSupervisor.on_start_child()
  end
end
