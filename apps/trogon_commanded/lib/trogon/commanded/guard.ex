defmodule Trogon.Commanded.Guard do
  @moduledoc """
  Guards for classifying the results of dispatching a command.

      import Trogon.Commanded.Guard, only: [is_aggregate_contention: 1]

      case MyApp.Router.dispatch(command) do
        :ok -> :ok
        {:error, reason} when is_aggregate_contention(reason) -> {:snooze, 5}
        {:error, reason} -> {:error, reason}
      end
  """

  @doc """
  Returns `true` when Commanded gave up on the aggregate rather than on the command.

  Commanded returns `:too_many_attempts` once it runs out of retries on a stream
  conflict, and `:aggregate_execution_timeout` when the aggregate does not answer in
  time. Both are transient contention, so retrying the same command later can succeed.

  ## Examples

      iex> import Trogon.Commanded.Guard
      iex> is_aggregate_contention(:too_many_attempts)
      true
      iex> is_aggregate_contention(:aggregate_execution_timeout)
      true
      iex> is_aggregate_contention(:consistency_timeout)
      false
  """
  defguard is_aggregate_contention(reason)
           when reason in [:too_many_attempts, :aggregate_execution_timeout]
end
