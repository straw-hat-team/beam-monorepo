defmodule Trogon.Test.ExpectationTest do
  use ExUnit.Case, async: true

  alias Trogon.Test.Expectation

  describe "times!/1" do
    test "defaults to one call" do
      assert Expectation.times!([]) == 1
    end

    test "accepts a non-negative integer" do
      assert Expectation.times!(times: 0) == 0
      assert Expectation.times!(times: 3) == 3
    end

    test "rejects a times that is not a non-negative integer" do
      for times <- [-1, 1.5, :many] do
        assert_raise ArgumentError, ~r/expected :times to be a non-negative integer/, fn ->
          Expectation.times!(times: times)
        end
      end
    end
  end
end
