defmodule Trogon.Credo.Plugin.AbsintheTest do
  use Trogon.Credo.PluginCase, async: false

  alias Trogon.Credo.Check.Absinthe.ResolverFunctionName
  alias Trogon.Credo.Check.Absinthe.ResolverModule
  alias Trogon.Credo.Check.Absinthe.ResolverModuleName
  alias Trogon.Credo.Plugin.Absinthe, as: AbsintheClient

  @source """
  defmodule MyApp.Schema do
    query do
      field :deposit_account, :deposit_account, resolve: &Query.GetDepositAccount.fetch/3
      field :user, :user, resolve: fn _, _, _ -> {:ok, nil} end
    end

    object :banking_queries do
      banking_field :pending_transfers, list_of(:transfer), resolve: &Ledger.Statement.resolve/3
    end
  end
  """

  defp checks(issues), do: issues |> Enum.map(& &1.check) |> Enum.sort()

  test "enables its checks" do
    issues = run_credo(config([{AbsintheClient, []}]), [{"sample.ex", @source}])

    assert checks(issues) == Enum.sort([ResolverFunctionName, ResolverModuleName, ResolverModule])
  end

  test "enables its checks under a config selected with --config-name" do
    issues =
      run_credo(config([{AbsintheClient, []}], "%{extra: []}", "ci"), [{"sample.ex", @source}], [
        "--config-name",
        "ci"
      ])

    assert checks(issues) == Enum.sort([ResolverFunctionName, ResolverModuleName, ResolverModule])
  end

  test "forwards field_macros to every check" do
    plugins = [{AbsintheClient, [field_macros: [:banking_field]]}]
    issues = run_credo(config(plugins), [{"sample.ex", @source}])

    refute Enum.any?(issues, &(&1.check == ResolverFunctionName))
    assert Enum.count(issues, &(&1.check == ResolverModuleName)) == 1
  end

  test "forwards root_object_suffixes to ResolverModuleName" do
    source = """
    defmodule MyApp.Schema do
      object :banking_queries do
        field :pending_transfers, list_of(:transfer), resolve: &Query.PendingTransfers.resolve/3
      end
    end
    """

    assert [%{check: ResolverModuleName, message: message}] =
             run_credo(config([{AbsintheClient, []}]), [{"queries.ex", source}])

    assert message =~ "a field of `banking_queries`"

    plugins = [{AbsintheClient, [root_object_suffixes: ["_queries"]]}]
    assert [] = run_credo(config(plugins), [{"queries.ex", source}])
  end

  test "forwards config_module_suffixes to ResolverModuleName" do
    source = """
    defmodule MyApp.Schema do
      subscription do
        field :transfer_updated, :transfer do
          config &Subscription.TransferUpdatedConfig.config/2
          resolve &Subscription.TransferUpdated.resolve/3
        end
      end
    end
    """

    assert [%{check: ResolverModuleName, message: message}] =
             run_credo(config([{AbsintheClient, []}]), [{"subscription.ex", source}])

    assert message =~ "next to `resolve/3`"

    plugins = [{AbsintheClient, [config_module_suffixes: ["Config"]]}]
    assert [] = run_credo(config(plugins), [{"subscription.ex", source}])
  end

  test "forwards namespaces and operation_namespaces to ResolverModule" do
    plugins = [{AbsintheClient, [namespaces: [MyApp], operation_namespaces: [Queries]]}]
    issues = run_credo(config(plugins), [{"sample.ex", @source}])

    assert [%{message: message}] =
             Enum.filter(issues, &(&1.check == ResolverModule and &1.trigger == "Query.GetDepositAccount"))

    assert message =~ "`Queries`"

    issues = run_credo(config([{AbsintheClient, [namespaces: [MyApp]]}]), [{"sample.ex", @source}])

    assert [%{message: message}] =
             Enum.filter(issues, &(&1.check == ResolverModule and &1.trigger == "Query.GetDepositAccount"))

    assert message =~ "one of `Query`, `Mutation`, `Subscription` and"
  end

  test "keeps the project's own entry for a check it enables" do
    checks = "%{enabled: [{Trogon.Credo.Check.Absinthe.ResolverModule, false}]}"
    issues = run_credo(config([{AbsintheClient, []}], checks), [{"sample.ex", @source}])

    assert checks(issues) == Enum.sort([ResolverFunctionName, ResolverModuleName])
  end

  test "leaves out the checks named in except" do
    plugins = [{AbsintheClient, [except: [ResolverModule, ResolverModuleName]]}]

    assert [%{check: ResolverFunctionName}] = run_credo(config(plugins), [{"sample.ex", @source}])
  end

  test "does not forward allowed_fields, and the check listed by the project takes it" do
    plugins = [{AbsintheClient, [allowed_fields: [{"query.deposit_account", "Baseline."}]]}]
    assert Enum.count(run_credo(config(plugins), [{"sample.ex", @source}]), &(&1.check == ResolverModuleName)) == 1

    checks = """
    %{enabled: [{Trogon.Credo.Check.Absinthe.ResolverModuleName, allowed_fields: [{"query.deposit_account", "Baseline."}]}]}
    """

    issues = run_credo(config([{AbsintheClient, []}], checks), [{"sample.ex", @source}])

    refute Enum.any?(issues, &(&1.check == ResolverModuleName))
  end
end
