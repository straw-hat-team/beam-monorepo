if Code.ensure_loaded?(OpentelemetryProcessPropagator.Task.Supervisor) do
  Mox.defmock(Trogon.Test.MockTaskSupervisor,
    for: Trogon.Test.Behaviour.TaskSupervisor,
    moduledoc: """
    The Mox mock for `Trogon.Test.TestTaskSupervisor`.

    Stub it with `Trogon.Test.TestTaskSupervisor.stub/1`, then expect calls with
    `Trogon.Test.TestTaskSupervisor.expect_start_child/1`.
    """
  )
end
