defmodule Trogon.Credo.Check.Absinthe.ResolverFunctionNameTest do
  use Credo.Test.Case

  alias Trogon.Credo.Check.Absinthe.ResolverFunctionName

  test "reports a resolve function that is not resolve/3" do
    """
    defmodule MyApp.Schema do
      object :deposit_account do
        field :transactions, list_of(:transaction) do
          resolve &Query.TransactionsOfDepositAccount.fetch/3
        end
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverFunctionName)
    |> assert_issue(fn issue ->
      assert issue.check == ResolverFunctionName
      assert issue.category == ResolverFunctionName.category()
      assert issue.line_no == 4
      assert issue.trigger == "Query.TransactionsOfDepositAccount.fetch/3"

      assert issue.message ==
               "The `resolve` of field `transactions` must be `resolve/3`: expected " <>
                 "`&Query.TransactionsOfDepositAccount.resolve/3`, found `&Query.TransactionsOfDepositAccount.fetch/3`."
    end)
  end

  test "reports a resolve function with the wrong arity" do
    """
    defmodule MyApp.Schema do
      query do
        field :deposit_account, :deposit_account do
          resolve &Query.DepositAccount.resolve/2
        end
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverFunctionName)
    |> assert_issue(fn issue -> assert issue.message =~ "found `&Query.DepositAccount.resolve/2`" end)
  end

  test "reports a config function that is not config/2" do
    """
    defmodule MyApp.Schema do
      subscription do
        field :transfer_updated, :transfer do
          config &Subscription.TransferUpdated.config/3
          resolve &Subscription.TransferUpdated.resolve/3
        end
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverFunctionName)
    |> assert_issue(fn issue ->
      assert issue.message ==
               "The `config` of field `transfer_updated` must be `config/2`: expected " <>
                 "`&Subscription.TransferUpdated.config/2`, found `&Subscription.TransferUpdated.config/3`."
    end)
  end

  test "reports the keyword form" do
    """
    defmodule MyApp.Schema do
      query do
        field :deposit_account, :deposit_account, resolve: &Query.DepositAccount.get/3
      end

      subscription do
        field :transfer_updated, :transfer, config: &Subscription.TransferUpdated.setup/2
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverFunctionName)
    |> assert_issues(fn issues -> assert length(issues) == 2 end)
  end

  test "reports a connection field" do
    """
    defmodule MyApp.Schema do
      query do
        connection field :transfers, node_type: :transfer do
          resolve &Query.Transfers.list/3
        end
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverFunctionName)
    |> assert_issue(fn issue -> assert issue.message =~ "field `transfers`" end)
  end

  test "resolves the module through the aliases in effect" do
    """
    defmodule MyApp.Schema do
      alias MyApp.Web.Graphql.Resolver.Query

      query do
        field :deposit_account, :deposit_account do
          resolve &Query.DepositAccount.get/3
        end
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverFunctionName)
    |> assert_issue(fn issue ->
      assert issue.message =~ "`&MyApp.Web.Graphql.Resolver.Query.DepositAccount.resolve/3`"
    end)
  end

  test "reports a field declared with a configured macro" do
    source = """
    defmodule MyApp.Schema do
      query do
        banking_field :deposit_account, :deposit_account do
          resolve &Query.DepositAccount.get/3
        end
      end
    end
    """

    source |> to_source_file() |> run_check(ResolverFunctionName) |> refute_issues()

    source
    |> to_source_file()
    |> run_check(ResolverFunctionName, field_macros: [:field, :banking_field])
    |> assert_issue()
  end

  test "does not report the conventional functions" do
    """
    defmodule MyApp.Schema do
      subscription do
        field :transfer_updated, :transfer do
          config &Subscription.TransferUpdated.config/2
          resolve &Subscription.TransferUpdated.resolve/3
        end
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverFunctionName)
    |> refute_issues()
  end

  test "does not report local captures, anonymous functions or calls" do
    """
    defmodule MyApp.Schema do
      query do
        field :balance, :balance do
          resolve &fetch_balance/3
        end

        field :statement, :statement do
          resolve fn _, _, _ -> {:ok, nil} end
        end

        field :card, :card do
          resolve dataloader(MyApp.Ledger, :card)
        end
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverFunctionName)
    |> refute_issues()
  end

  test "does not analyze a quote block" do
    """
    defmodule MyApp.SchemaMacro do
      defmacro __using__(_opts) do
        quote do
          field :balance, :balance do
            resolve &Query.Balance.fetch/3
          end
        end
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverFunctionName)
    |> refute_issues()
  end

  test "appends the hint to the message" do
    """
    defmodule MyApp.Schema do
      query do
        field :balance, :balance, resolve: &Query.Balance.fetch/3
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverFunctionName, hint: "See the guide.")
    |> assert_issue(fn issue -> assert String.ends_with?(issue.message, " See the guide.") end)
  end

  describe "allowed_fields" do
    @source """
    defmodule MyApp.Schema do
      query do
        field :deposit_account, :deposit_account, resolve: &Query.DepositAccount.fetch/3
      end

      object :deposit_account do
        field :primary_owner, :user, resolve: &Query.PrimaryOwnerOfDepositAccount.fetch/3
        field :transactions, list_of(:transaction), resolve: &Query.TransactionsOfDepositAccount.fetch/3
      end
    end
    """

    test "skips a listed field and still reports an unlisted one" do
      allowed = [{"deposit_account.primary_owner", "Rename scheduled."}]

      @source
      |> to_source_file()
      |> run_check(ResolverFunctionName, allowed_fields: allowed)
      |> assert_issues(fn issues ->
        assert issues |> Enum.map(& &1.line_no) |> Enum.sort() == [3, 8]
      end)
    end

    test "names a field of a root block after the block" do
      allowed = [{"query.deposit_account", "Baseline."}]

      @source
      |> to_source_file()
      |> run_check(ResolverFunctionName, allowed_fields: allowed)
      |> assert_issues(fn issues -> assert length(issues) == 2 end)
    end

    test "reports an allowed field that no longer violates" do
      """
      defmodule MyApp.Schema do
        query do
          field :deposit_account, :deposit_account, resolve: &Query.DepositAccount.resolve/3
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverFunctionName, allowed_fields: [{"query.deposit_account", "Baseline."}])
      |> assert_issue(fn issue ->
        assert issue.message ==
                 "The allowed field `query.deposit_account` no longer violates " <>
                   "`Trogon.Credo.Check.Absinthe.ResolverFunctionName`. Remove it from `allowed_fields`."
      end)
    end

    test "does not report an allowed field the analyzed files do not declare" do
      @source
      |> to_source_file()
      |> run_check(ResolverFunctionName, allowed_fields: [{"loan.balance", "Baseline."}])
      |> assert_issues(fn issues -> assert length(issues) == 3 end)
    end

    test "raises on a malformed entry" do
      for entry <- [
            "deposit_account.primary_owner",
            {"deposit_account", "Why."},
            {"deposit_account.balance", ""},
            {"deposit_account.balance", 1},
            {"deposit_account.balance.amount", "Why."}
          ] do
        assert_raise ArgumentError, ~r/invalid allowed_fields entry/, fn ->
          ResolverFunctionName.run_on_all_source_files(nil, [to_source_file(@source)], allowed_fields: [entry])
        end
      end
    end
  end

  describe "stale allowed_fields without a recognized handler" do
    test "reports an allowed field that exists with a dataloader handler" do
      """
      defmodule MyApp.Schema do
        object :deposit_account do
          field :balance, :string, resolve: dataloader(Ledger)
          field :owner, :user
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverFunctionName,
        allowed_fields: [{"deposit_account.balance", "Baseline."}, {"deposit_account.owner", "Baseline."}]
      )
      |> assert_issues(fn issues -> assert length(issues) == 2 end)
    end
  end

  describe "alias targets and field block aliases" do
    test "resolves an alias written through another alias" do
      """
      defmodule MyApp.Schema do
        alias MyApp.Banking.Resolver, as: R
        alias R.Query, as: Q

        query do
          field :deposit_account, :deposit_account, resolve: &Q.DepositAccount.fetch/3
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverFunctionName)
      |> assert_issue(fn issue -> assert issue.trigger =~ "MyApp.Banking.Resolver.Query.DepositAccount" end)
    end

    test "reads a root block with attributes" do
      """
      defmodule MyApp.Schema do
        query name: "RootQuery" do
          field :deposit_account, :deposit_account, resolve: &Query.DepositAccount.fetch/3
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverFunctionName)
      |> assert_issue()
    end
  end

  describe "allowed_fields across files" do
    test "does not report an allowance as stale when another file still violates it" do
      violating =
        to_source_file(
          """
          defmodule MyApp.Schema.Retail do
            query do
              field :balance, :string, resolve: &Query.Balance.fetch/3
            end
          end
          """,
          "lib/retail.ex"
        )

      declaring =
        to_source_file(
          """
          defmodule MyApp.Schema.Branch do
            query do
              field :balance, :string
            end
          end
          """,
          "lib/branch.ex"
        )

      [violating, declaring]
      |> run_check(ResolverFunctionName, allowed_fields: [{"query.balance", "Baseline."}])
      |> refute_issues()
    end
  end

  describe "literal module atoms and partial runs" do
    test "reads a capture of a module written as a literal atom" do
      """
      defmodule MyApp.Schema do
        query do
          field :deposit_account, :deposit_account, resolve: &:"Elixir.Query.DepositAccount".fetch/3
          field :loan, :loan, resolve: dataloader(Ledger)
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverFunctionName)
      |> assert_issue(fn issue ->
        assert issue.message =~ "expected `&Query.DepositAccount.resolve/3`, found `&Query.DepositAccount.fetch/3`"
      end)
    end

    @source """
    defmodule MyApp.Schema do
      query do
        field :deposit_account, :deposit_account, resolve: &Query.DepositAccount.resolve/3
      end
    end
    """

    test "reports no stale allowance when files were given" do
      exec = Credo.Execution.build()
      exec = %{exec | cli_options: %Credo.CLI.Options{path: File.cwd!(), switches: %{files_included: ["lib/a.ex"]}}}

      ResolverFunctionName.run_on_all_source_files(exec, [to_source_file(@source)],
        allowed_fields: [{"query.deposit_account", "Baseline."}]
      )

      assert Credo.Execution.get_issues(exec) == []
    end

    test "appends the hint to a stale allowance" do
      @source
      |> to_source_file()
      |> run_check(ResolverFunctionName, allowed_fields: [{"query.deposit_account", "Baseline."}], hint: "Use the ADR.")
      |> assert_issue(fn issue -> assert issue.message =~ ~r/Remove it from `allowed_fields`\. Use the ADR\.$/ end)
    end
  end

  describe "nested modules" do
    test "resolves the implicit alias of a nested module after its definition" do
      """
      defmodule MyApp.Banking do
        defmodule Schema do
        end

        query do
          field :deposit_account, :deposit_account, resolve: &Schema.fetch/3
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverFunctionName)
      |> assert_issue(fn issue ->
        assert issue.message =~ "found `&MyApp.Banking.Schema.fetch/3`"
      end)
    end
  end
end
