defmodule Trogon.Commanded.GuardTest do
  use ExUnit.Case, async: true

  import Trogon.Commanded.Guard

  doctest Trogon.Commanded.Guard

  describe "is_aggregate_contention/1" do
    test "returns true for Commanded contention reasons" do
      assert is_aggregate_contention(:too_many_attempts)
      assert is_aggregate_contention(:aggregate_execution_timeout)
    end

    test "returns false for any other reason" do
      refute is_aggregate_contention(:consistency_timeout)
      refute is_aggregate_contention(:unregistered_command)
      refute is_aggregate_contention(%RuntimeError{})
    end

    test "can be used in guard clauses" do
      assert classify(:too_many_attempts) == :contention
      assert classify(:unregistered_command) == :other
    end
  end

  defp classify(reason) when is_aggregate_contention(reason), do: :contention
  defp classify(_reason), do: :other
end
