defmodule Trogon.Credo.Check.Absinthe.ResolverModuleTest do
  use Credo.Test.Case

  alias Trogon.Credo.Check.Absinthe.ResolverModule

  test "reports an inline function" do
    """
    defmodule MyApp.Schema do
      query do
        field :deposit_account, :deposit_account do
          resolve fn _parent, _args, _resolution -> {:ok, nil} end
        end
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModule)
    |> assert_issue(fn issue ->
      assert issue.check == ResolverModule
      assert issue.category == ResolverModule.category()
      assert issue.line_no == 4

      assert issue.message ==
               "The `resolve` of field `deposit_account` is an anonymous function. " <>
                 "Move it to its own module that defines `resolve/3`."
    end)
  end

  test "reports a local capture in a keyword option and a config" do
    """
    defmodule MyApp.Schema do
      query do
        field :deposit_account, :deposit_account, resolve: &resolve_account/3
      end

      subscription do
        field :transfer_updated, :transfer do
          config &config_transfer/2
        end
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModule)
    |> assert_issues(fn issues ->
      assert [first, second] = Enum.sort_by(issues, & &1.line_no)
      assert first.message =~ "is a local function capture"
      assert second.message =~ "The `config` of field `transfer_updated`"
      assert second.message =~ "defines `config/2`"
    end)
  end

  test "does not report calls that return a resolver" do
    """
    defmodule MyApp.Schema do
      object :deposit_account do
        field :owner, :user, resolve: dataloader(MyApp.Source)
        field :transfers, :transfer do
          resolve dataloader(MyApp.Source, :transfers)
        end
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModule)
    |> refute_issues()
  end

  test "reports a module captured for resolve by more than one field, across files" do
    first =
      to_source_file(
        """
        defmodule MyApp.SchemaA do
          query do
            field :deposit_account, :deposit_account, resolve: &Query.DepositAccount.resolve/3
          end
        end
        """,
        "lib/a.ex"
      )

    second =
      to_source_file(
        """
        defmodule MyApp.SchemaB do
          query do
            field :account, :deposit_account, resolve: &Query.DepositAccount.resolve/3
          end
        end
        """,
        "lib/b.ex"
      )

    [second, first]
    |> run_check(ResolverModule)
    |> assert_issue(fn issue ->
      assert issue.filename == "lib/b.ex"

      assert issue.message ==
               "The resolver module `Query.DepositAccount` already resolves field `deposit_account` at " <>
                 "lib/a.ex:3. Give field `account` a module of its own."
    end)
  end

  test "counts the same module reached through different aliases" do
    """
    defmodule MyApp.Schema do
      alias MyApp.Resolver.Query

      query do
        field :balance, :balance, resolve: &Query.Balance.resolve/3
        field :statement, :statement, resolve: &MyApp.Resolver.Query.Balance.resolve/3
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModule)
    |> assert_issue(fn issue -> assert issue.message =~ "`MyApp.Resolver.Query.Balance` already resolves" end)
  end

  test "does not report a subscription whose resolve and config share a module" do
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
    |> run_check(ResolverModule)
    |> refute_issues()
  end

  test "reports each extra occurrence of a module" do
    """
    defmodule MyApp.Schema do
      query do
        field :balance, :balance, resolve: &Query.Balance.resolve/3
        field :statement, :statement, resolve: &Query.Balance.resolve/3
        field :card, :card, resolve: &Query.Balance.resolve/3
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModule)
    |> assert_issues(fn issues -> assert length(issues) == 2 end)
  end

  describe "flat structure" do
    @roots [namespaces: [MyApp.Web.Graphql.Resolver]]

    defp schema(module) do
      """
      defmodule MyApp.Schema do
        query do
          field :deposit_account, :deposit_account, resolve: &#{module}.resolve/3
        end
      end
      """
      |> to_source_file()
    end

    test "is inert without namespaces" do
      "Ledger.Archive.DepositAccount" |> schema() |> run_check(ResolverModule) |> refute_issues()
    end

    test "accepts Root.Name and Root.Operation.Name" do
      for module <- ["DepositAccount", "Query.DepositAccount", "Mutation.DepositAccount", "Subscription.DepositAccount"] do
        "MyApp.Web.Graphql.Resolver.#{module}" |> schema() |> run_check(ResolverModule, @roots) |> refute_issues()
      end
    end

    test "reports a module outside every root" do
      "MyApp.Archive.DepositAccount"
      |> schema()
      |> run_check(ResolverModule, @roots)
      |> assert_issue(fn issue ->
        assert issue.trigger == "MyApp.Archive.DepositAccount"

        assert issue.message ==
                 "The resolver module `MyApp.Archive.DepositAccount` of field `deposit_account` must be " <>
                   "`Root.Name` or `Root.Operation.Name`, with `Operation` one of `Query`, `Mutation`, " <>
                   "`Subscription` and `Root` one of " <>
                   "`MyApp.Web.Graphql.Resolver`."
      end)
    end

    test "accepts the plural operation namespaces only when configured" do
      module = "MyApp.Web.Graphql.Resolver.Queries.DepositAccount"

      module |> schema() |> run_check(ResolverModule, @roots) |> assert_issue()

      module
      |> schema()
      |> run_check(ResolverModule, @roots ++ [operation_namespaces: [:Query, :Queries]])
      |> refute_issues()
    end

    test "reports a module nested deeper, or under an operation that is not allowed" do
      for module <- ["Query.Archive.DepositAccount", "Reports.DepositAccount", "Query.Archive.Legacy.DepositAccount"] do
        "MyApp.Web.Graphql.Resolver.#{module}" |> schema() |> run_check(ResolverModule, @roots) |> assert_issue()
      end
    end

    test "accepts any of several roots and custom operations" do
      params = [namespaces: ["MyApp.Banking", MyApp.Cards], operation_namespaces: [:Queries]]

      for module <- ["MyApp.Banking.Queries.Card", "MyApp.Cards.Card"] do
        module |> schema() |> run_check(ResolverModule, params) |> refute_issues()
      end

      "MyApp.Banking.Query.Card" |> schema() |> run_check(ResolverModule, params) |> assert_issue()
    end

    test "resolves the module through aliases" do
      """
      defmodule MyApp.Schema do
        alias MyApp.Web.Graphql.Resolver.Query

        query do
          field :deposit_account, :deposit_account, resolve: &Query.DepositAccount.resolve/3
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverModule, @roots)
      |> refute_issues()
    end
  end

  test "does not analyze a quote block" do
    """
    defmodule MyApp.SchemaMacro do
      defmacro __using__(_opts) do
        quote do
          query do
            field :balance, :balance, resolve: fn _, _, _ -> {:ok, nil} end
          end
        end
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModule)
    |> refute_issues()
  end

  test "reads a connection field and the configured field macros" do
    """
    defmodule MyApp.Schema do
      query do
        connection field :transfers, node_type: :transfer do
          resolve &list_transfers/3
        end

        banking_field :accounts, :account, resolve: &list_accounts/3
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModule, field_macros: [:field, :banking_field])
    |> assert_issues(fn issues -> assert length(issues) == 2 end)
  end

  test "appends the hint to the message" do
    """
    defmodule MyApp.Schema do
      query do
        field :balance, :balance, resolve: &fetch_balance/3
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModule, hint: "See the guide.")
    |> assert_issue(fn issue -> assert String.ends_with?(issue.message, " See the guide.") end)
  end

  describe "allowed_fields" do
    @source """
    defmodule MyApp.Schema do
      query do
        field :deposit_account, :deposit_account, resolve: &resolve_account/3
      end

      object :deposit_account do
        field :primary_owner, :user, resolve: fn _, _, _ -> {:ok, nil} end
      end
    end
    """

    test "skips a listed field and still reports an unlisted one" do
      @source
      |> to_source_file()
      |> run_check(ResolverModule, allowed_fields: [{"deposit_account.primary_owner", "Baseline."}])
      |> assert_issue(fn issue -> assert issue.line_no == 3 end)
    end

    test "names a field of a root block after the block" do
      @source
      |> to_source_file()
      |> run_check(ResolverModule, allowed_fields: [{"query.deposit_account", "Baseline."}])
      |> assert_issue(fn issue -> assert issue.line_no == 7 end)
    end

    test "skips the flat structure rule for a listed field" do
      """
      defmodule MyApp.Schema do
        query do
          field :deposit_account, :deposit_account, resolve: &Ledger.DepositAccount.resolve/3
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverModule,
        namespaces: [MyApp.Resolver],
        allowed_fields: [{"query.deposit_account", "Baseline."}]
      )
      |> refute_issues()
    end

    test "allowing the first occurrence of a shared module does not hide later ones" do
      source = """
      defmodule MyApp.Schema do
        query do
          field :deposit_account, :deposit_account, resolve: &Query.DepositAccount.resolve/3
          field :account, :deposit_account, resolve: &Query.DepositAccount.resolve/3
        end
      end
      """

      source
      |> to_source_file()
      |> run_check(ResolverModule, allowed_fields: [{"query.deposit_account", "Baseline."}])
      |> assert_issues(fn issues ->
        assert [stale, duplicate] = Enum.sort_by(issues, & &1.line_no)
        assert duplicate.message =~ "Give field `account` a module of its own"
        assert stale.message =~ "The allowed field `query.deposit_account` no longer violates"
      end)

      source
      |> to_source_file()
      |> run_check(ResolverModule, allowed_fields: [{"query.account", "Baseline."}])
      |> refute_issues()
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
      |> run_check(ResolverModule, allowed_fields: [{"query.deposit_account", "Baseline."}])
      |> assert_issue(fn issue -> assert issue.message =~ "no longer violates" end)
    end

    test "raises on a malformed entry" do
      for entry <- [
            "query.deposit_account",
            {"deposit_account", "Why."},
            {"deposit_account.balance", ""},
            {"deposit_account.balance", nil}
          ] do
        assert_raise ArgumentError, ~r/invalid allowed_fields entry/, fn ->
          ResolverModule.run_on_all_source_files(nil, [to_source_file(@source)], allowed_fields: [entry])
        end
      end
    end
  end

  describe "capture forms" do
    test "reports a capture of the schema module like a local capture" do
      """
      defmodule MyApp.Schema do
        query do
          field :deposit_account, :deposit_account, resolve: &__MODULE__.deposit_account/3
          field :transfer, :transfer do
            resolve &__MODULE__.transfer/3
          end
        end

        subscription do
          field :transfer_posted, :transfer do
            config &__MODULE__.config/2
            resolve &Subscription.TransferPosted.resolve/3
          end
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverModule)
      |> assert_issues(fn issues -> assert length(issues) == 3 end)
    end

    test "reports a capture operator anonymous function and not a factory call" do
      """
      defmodule MyApp.Schema do
        query do
          field :deposit_account, :deposit_account, resolve: &{:ok, {&1, &2, &3}}
          field :transfer, :transfer, resolve: dataloader(Ledger)
          field :loan, :loan, resolve: some_factory(:loan)
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverModule)
      |> assert_issue(fn issue ->
        assert issue.line_no == 3
        assert issue.message =~ "anonymous function"
      end)
    end
  end

  describe "stale allowed_fields without a recognized handler" do
    test "reports an allowed field that exists with a dataloader handler" do
      """
      defmodule MyApp.Schema do
        query do
          field :deposit_account, :deposit_account, resolve: dataloader(Ledger)
          field :transfer, :transfer
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverModule,
        allowed_fields: [{"query.deposit_account", "Baseline."}, {"query.transfer", "Baseline."}]
      )
      |> assert_issues(fn issues -> assert length(issues) == 2 end)
    end
  end

  describe "root blocks with attributes and node objects" do
    test "reads the fields of a root block with attributes and of a node object" do
      """
      defmodule MyApp.Schema do
        query name: "RootQuery" do
          field :deposit_account, :deposit_account, resolve: fn _, _, _ -> {:ok, nil} end
        end

        node object :loan do
          field :balance, :string, resolve: &__MODULE__.balance/3
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverModule)
      |> assert_issues(fn issues -> assert length(issues) == 2 end)
    end
  end

  test "reports resolve and config captured from the schema module itself" do
    """
    defmodule MyApp.Schema do
      subscription do
        field :transfer_posted, :transfer do
          config &__MODULE__.config/2
          resolve &__MODULE__.resolve/3
        end
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModule)
    |> assert_issues(fn issues ->
      assert [config, resolve] = Enum.sort_by(issues, & &1.line_no)
      assert config.message =~ "`config` of field `transfer_posted`"
      assert resolve.message =~ "`resolve` of field `transfer_posted`"
    end)
  end

  describe "receivers of the schema module" do
    test "reports a capture through an alias of the enclosing module" do
      """
      defmodule MyApp.Banking.Schema do
        alias MyApp.Banking.Schema, as: S

        subscription do
          field :transfer_posted, :transfer do
            config &S.config/2
            resolve &S.resolve/3
          end
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverModule)
      |> assert_issues(fn issues -> assert length(issues) == 2 end)
    end

    test "reports a capture written with the full name of the enclosing module" do
      """
      defmodule MyApp.Banking.Schema do
        query do
          field :deposit_account, :deposit_account, resolve: &MyApp.Banking.Schema.resolve/3
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverModule)
      |> assert_issue()
    end
  end

  describe "partial runs and hints" do
    @source """
    defmodule MyApp.Schema do
      query do
        field :deposit_account, :deposit_account, resolve: &Query.DepositAccount.resolve/3
      end
    end
    """

    test "keeps reporting violations but no stale allowance when files were given" do
      exec = Credo.Execution.build()
      exec = %{exec | cli_options: %Credo.CLI.Options{path: File.cwd!(), switches: %{files_included: ["lib/a.ex"]}}}

      ResolverModule.run_on_all_source_files(exec, [to_source_file(@source)],
        allowed_fields: [{"query.deposit_account", "Baseline."}]
      )

      assert Credo.Execution.get_issues(exec) == []
    end

    test "appends the hint to a stale allowance" do
      @source
      |> to_source_file()
      |> run_check(ResolverModule, allowed_fields: [{"query.deposit_account", "Baseline."}], hint: "Use the ADR.")
      |> assert_issue(fn issue -> assert issue.message =~ ~r/Remove it from `allowed_fields`\. Use the ADR\.$/ end)
    end
  end

  describe "nested modules" do
    test "reads a capture of the nested module through its implicit alias as local" do
      """
      defmodule MyApp.Banking do
        defmodule Schema do
          query do
            field :deposit_account, :deposit_account, resolve: &Schema.resolve/3
            field :loan, :loan, resolve: &Query.Loan.resolve/3
          end
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverModule)
      |> assert_issue(fn issue -> assert issue.line_no == 4 end)
    end
  end
end
