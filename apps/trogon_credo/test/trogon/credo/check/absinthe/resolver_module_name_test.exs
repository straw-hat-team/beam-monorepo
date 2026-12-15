defmodule Trogon.Credo.Check.Absinthe.ResolverModuleNameTest do
  use Credo.Test.Case

  alias Trogon.Credo.Check.Absinthe.ResolverModuleName

  test "reports a root field whose module is not named after the field" do
    """
    defmodule MyApp.Schema do
      query do
        field :deposit_account, :deposit_account do
          resolve &Query.GetDepositAccount.resolve/3
        end
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModuleName)
    |> assert_issue(fn issue ->
      assert issue.check == ResolverModuleName
      assert issue.category == ResolverModuleName.category()
      assert issue.line_no == 4
      assert issue.trigger == "Query.GetDepositAccount"

      assert issue.message ==
               "The resolver module of field `deposit_account`, a root field, must be named " <>
                 "`DepositAccount`: expected `DepositAccount`, found `GetDepositAccount`."
    end)
  end

  test "does not report a root field named after the field" do
    """
    defmodule MyApp.Schema do
      query do
        field :deposit_account, :deposit_account do
          resolve &Query.DepositAccount.resolve/3
        end
      end

      mutation do
        field :initiate_transfer, :transfer, resolve: &Mutation.InitiateTransfer.resolve/3
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModuleName)
    |> refute_issues()
  end

  test "requires the Of suffix on a field nested in an object" do
    """
    defmodule MyApp.Schema do
      object :deposit_account do
        field :transactions, list_of(:transaction) do
          resolve &Query.Transactions.resolve/3
        end
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModuleName)
    |> assert_issue(fn issue ->
      assert issue.message ==
               "The resolver module of field `transactions`, a field of `deposit_account`, must be named " <>
                 "`TransactionsOfDepositAccount`: expected `TransactionsOfDepositAccount`, found `Transactions`."
    end)
  end

  test "does not report a nested field with the Of suffix, or an interface and extended object" do
    """
    defmodule MyApp.Schema do
      object :deposit_account do
        field :transactions, list_of(:transaction) do
          resolve &Query.TransactionsOfDepositAccount.resolve/3
        end
      end

      interface :account do
        field :owner, :user, resolve: &Query.OwnerOfAccount.resolve/3
      end

      extend object :user do
        field :accounts, list_of(:account), resolve: &Query.AccountsOfUser.resolve/3
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModuleName)
    |> refute_issues()
  end

  test "reports the Of suffix on a root field" do
    """
    defmodule MyApp.Schema do
      query do
        field :deposit_account, :deposit_account do
          resolve &Query.DepositAccountOfQuery.resolve/3
        end
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModuleName)
    |> assert_issue()
  end

  test "treats objects named query, mutation and subscription as roots" do
    """
    defmodule MyApp.Schema do
      object :query do
        field :deposit_account, :deposit_account, resolve: &Query.DepositAccount.resolve/3
      end

      object :mutation do
        field :initiate_transfer, :transfer, resolve: &Mutation.InitiateTransfer.resolve/3
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModuleName)
    |> refute_issues()
  end

  test "treats objects with a root suffix as roots only when configured" do
    source = """
    defmodule MyApp.Schema do
      object :banking_queries do
        field :pending_transfers, list_of(:transfer), resolve: &Query.PendingTransfers.resolve/3
      end

      object :banking_mutations do
        field :close_account, :account, resolve: &Mutation.CloseAccount.resolve/3
      end
    end
    """

    source
    |> to_source_file()
    |> run_check(ResolverModuleName)
    |> assert_issues(fn issues -> assert length(issues) == 2 end)

    source
    |> to_source_file()
    |> run_check(ResolverModuleName, root_object_suffixes: ["_queries", "_mutations"])
    |> refute_issues()
  end

  test "treats an object imported with import_fields in another file as a root" do
    object =
      to_source_file(
        """
        defmodule MyApp.Schema.Banking do
          object :banking do
            field :pending_transfers, list_of(:transfer), resolve: &Query.PendingTransfers.resolve/3
          end
        end
        """,
        "lib/banking.ex"
      )

    schema =
      to_source_file(
        """
        defmodule MyApp.Schema do
          query do
            import_fields(:banking)
          end
        end
        """,
        "lib/schema.ex"
      )

    [object, schema] |> run_check(ResolverModuleName) |> refute_issues()
    [object] |> run_check(ResolverModuleName) |> assert_issue()
  end

  test "does not flatten an object imported only by a regular object" do
    """
    defmodule MyApp.Schema do
      object :loan do
        field :balance, :string, resolve: &Query.BalanceOfLoan.resolve/3
      end

      object :secured_loan do
        import_fields :loan
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModuleName)
    |> refute_issues()

    """
    defmodule MyApp.Schema do
      object :loan do
        field :balance, :string, resolve: &Query.Balance.resolve/3
      end

      object :secured_loan do
        import_fields :loan
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModuleName)
    |> assert_issue(fn issue -> assert issue.message =~ "expected `BalanceOfLoan`" end)
  end

  test "flattens transitively through imported objects, including parenthesized and optioned forms" do
    """
    defmodule MyApp.Schema do
      object :loan_terms do
        field :pending_transfers, :transfer, resolve: &Query.PendingTransfers.resolve/3
      end

      object :account_holder do
        field :closed_accounts, :account, resolve: &Query.ClosedAccounts.resolve/3
        import_fields(:loan_terms)
      end

      query do
        import_fields :account_holder, except: [:balance]
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModuleName)
    |> refute_issues()
  end

  test "terminates on cyclic imports" do
    """
    defmodule MyApp.Schema do
      object :branch do
        field :balance, :balance, resolve: &Query.Balance.resolve/3
        import_fields :card
      end

      object :card do
        field :statement, :statement, resolve: &Query.StatementOfCard.resolve/3
        import_fields :branch
      end

      query do
        import_fields :branch
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModuleName)
    |> assert_issue(fn issue -> assert issue.message =~ "expected `Statement`" end)
  end

  test "reports an acronym written in capitals, showing the camelized expected name" do
    """
    defmodule MyApp.Schema do
      object :deposit_account do
        field :iban, :string, resolve: &Query.IBANOfDepositAccount.resolve/3
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModuleName)
    |> assert_issue(fn issue ->
      assert issue.message =~ "expected `IbanOfDepositAccount`, found `IBANOfDepositAccount`"
    end)
  end

  describe "config module" do
    @subscription """
    defmodule MyApp.Schema do
      subscription do
        field :transfer_updated, :transfer do
          config &Subscription.TransferUpdated.config/2
          resolve &Subscription.TransferUpdated.resolve/3
        end
      end
    end
    """

    test "is accepted in the module of resolve" do
      @subscription |> to_source_file() |> run_check(ResolverModuleName) |> refute_issues()
    end

    test "is reported when it lives in another module" do
      """
      defmodule MyApp.Schema do
        subscription do
          field :transfer_updated, :transfer do
            config &Subscription.TransferUpdatedConfig.config/2
            resolve &Subscription.TransferUpdated.resolve/3
          end
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverModuleName)
      |> assert_issue(fn issue ->
        assert issue.trigger == "Subscription.TransferUpdatedConfig"

        assert issue.message ==
                 "The `config` of field `transfer_updated` must live in the resolver module " <>
                   "`Subscription.TransferUpdated` next to `resolve/3`, found `Subscription.TransferUpdatedConfig`."
      end)
    end

    test "is accepted in a module with a configured suffix" do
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

      source |> to_source_file() |> run_check(ResolverModuleName, config_module_suffixes: ["Config"]) |> refute_issues()

      source
      |> to_source_file()
      |> run_check(ResolverModuleName, config_module_suffixes: ["Setup"])
      |> assert_issue(fn issue -> assert issue.message =~ "or be named `TransferUpdatedSetup`" end)
    end

    test "follows the field naming when there is no captured resolve" do
      source = """
      defmodule MyApp.Schema do
        subscription do
          field :transfer_updated, :transfer, config: &Subscription.%s.config/2
        end
      end
      """

      String.replace(source, "%s", "TransferUpdated")
      |> to_source_file()
      |> run_check(ResolverModuleName)
      |> refute_issues()

      String.replace(source, "%s", "Statement") |> to_source_file() |> run_check(ResolverModuleName) |> assert_issue()

      String.replace(source, "%s", "TransferUpdatedConfig")
      |> to_source_file()
      |> run_check(ResolverModuleName, config_module_suffixes: ["Config"])
      |> refute_issues()
    end
  end

  test "reports a connection field" do
    """
    defmodule MyApp.Schema do
      query do
        connection field :transfers, node_type: :transfer do
          resolve &Query.ListTransfers.resolve/3
        end
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModuleName)
    |> assert_issue(fn issue -> assert issue.message =~ "expected `Transfers`, found `ListTransfers`" end)
  end

  test "checks the config module of a subscription" do
    """
    defmodule MyApp.Schema do
      subscription do
        field :transfer_updated, :transfer do
          config &Subscription.TransferChanged.config/2
        end
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModuleName)
    |> assert_issue()
  end

  test "resolves the module through aliases and compares the last segment" do
    """
    defmodule MyApp.Schema do
      alias MyApp.Resolver.Query.DepositAccount, as: Account

      query do
        field :deposit_account, :deposit_account, resolve: &Account.resolve/3
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModuleName)
    |> refute_issues()
  end

  test "skips dataloader calls, local captures and anonymous functions" do
    """
    defmodule MyApp.Schema do
      object :deposit_account do
        field :owner, :user, resolve: dataloader(MyApp.Source)
        field :balance, :balance, resolve: &fetch/3
        field :statement, :statement, resolve: fn _, _, _ -> {:ok, nil} end
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModuleName)
    |> refute_issues()
  end

  test "reports a dataloader module that is captured" do
    """
    defmodule MyApp.Schema do
      object :deposit_account do
        field :owner, :user, resolve: &Dataloader.Owner.resolve/3
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModuleName)
    |> assert_issue()
  end

  test "honors the configured field macros" do
    source = """
    defmodule MyApp.Schema do
      query do
        banking_field :deposit_account, :deposit_account, resolve: &Query.Statement.resolve/3
      end
    end
    """

    source |> to_source_file() |> run_check(ResolverModuleName) |> refute_issues()

    source
    |> to_source_file()
    |> run_check(ResolverModuleName, field_macros: [:banking_field])
    |> assert_issue()
  end

  test "does not analyze a quote block" do
    """
    defmodule MyApp.SchemaMacro do
      defmacro __using__(_opts) do
        quote do
          query do
            field :balance, :balance, resolve: &Query.Statement.resolve/3
          end
        end
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModuleName)
    |> refute_issues()
  end

  test "appends the hint to the message" do
    """
    defmodule MyApp.Schema do
      query do
        field :balance, :balance, resolve: &Query.Statement.resolve/3
      end
    end
    """
    |> to_source_file()
    |> run_check(ResolverModuleName, hint: "See the guide.")
    |> assert_issue(fn issue -> assert String.ends_with?(issue.message, " See the guide.") end)
  end

  describe "allowed_fields" do
    @source """
    defmodule MyApp.Schema do
      query do
        field :deposit_account, :deposit_account, resolve: &Query.GetDepositAccount.resolve/3
      end

      object :deposit_account do
        field :primary_owner, :user, resolve: &Query.PrimaryOwner.resolve/3
        field :transactions, list_of(:transaction), resolve: &Query.Transactions.resolve/3
      end
    end
    """

    test "skips a listed field and still reports an unlisted one" do
      @source
      |> to_source_file()
      |> run_check(ResolverModuleName, allowed_fields: [{"deposit_account.primary_owner", "Rename scheduled."}])
      |> assert_issues(fn issues -> assert issues |> Enum.map(& &1.line_no) |> Enum.sort() == [3, 8] end)
    end

    test "names a field of a root block after the block" do
      @source
      |> to_source_file()
      |> run_check(ResolverModuleName, allowed_fields: [{"query.deposit_account", "Baseline."}])
      |> assert_issues(fn issues -> assert length(issues) == 2 end)
    end

    test "skips a listed config that lives in another module" do
      """
      defmodule MyApp.Schema do
        subscription do
          field :transfer_updated, :transfer do
            config &Subscription.TransferUpdatedConfig.config/2
            resolve &Subscription.TransferUpdated.resolve/3
          end
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverModuleName, allowed_fields: [{"subscription.transfer_updated", "Baseline."}])
      |> refute_issues()
    end

    test "skips a field imported across files into a root" do
      object =
        to_source_file(
          """
          defmodule MyApp.Banking do
            object :banking do
              field :pending_transfers, list_of(:transfer), resolve: &Query.Transfer.resolve/3
            end
          end
          """,
          "lib/banking.ex"
        )

      schema =
        to_source_file(
          """
          defmodule MyApp.Schema do
            query do
              import_fields :banking
            end
          end
          """,
          "lib/schema.ex"
        )

      [object, schema] |> run_check(ResolverModuleName) |> assert_issue()

      [object, schema]
      |> run_check(ResolverModuleName, allowed_fields: [{"banking.pending_transfers", "Baseline."}])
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
      |> run_check(ResolverModuleName, allowed_fields: [{"query.deposit_account", "Baseline."}])
      |> assert_issue(fn issue ->
        assert issue.message =~ "The allowed field `query.deposit_account` no longer violates"
      end)
    end

    test "raises on a malformed entry" do
      for entry <- [
            "query.deposit_account",
            {"deposit_account", "Why."},
            {"deposit_account.balance", " "},
            {:balance, "Why."}
          ] do
        assert_raise ArgumentError, ~r/invalid allowed_fields entry/, fn ->
          ResolverModuleName.run_on_all_source_files(nil, [to_source_file(@source)], allowed_fields: [entry])
        end
      end
    end
  end

  describe "alias targets" do
    test "resolves an alias written through another alias" do
      """
      defmodule MyApp.Schema do
        alias MyApp.Banking.Resolver, as: R
        alias R.Query, as: Q

        subscription do
          field :transfer_posted, :transfer do
            config &MyApp.Banking.Resolver.Query.TransferPosted.config/2
            resolve &Q.TransferPosted.resolve/3
          end
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverModuleName)
      |> refute_issues()
    end

    test "resolves a plain alias through another alias" do
      """
      defmodule MyApp.Schema do
        alias MyApp.Banking.Resolver, as: R
        alias R.Query

        subscription do
          field :transfer_posted, :transfer do
            config &MyApp.Banking.Resolver.Query.TransferPosted.config/2
            resolve &Query.TransferPosted.resolve/3
          end
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverModuleName)
      |> refute_issues()
    end
  end

  describe "import_fields filters" do
    defp object_file do
      to_source_file(
        """
        defmodule MyApp.Schema.DepositAccount do
          object :deposit_account do
            field :id, :id, resolve: &Query.Id.resolve/3
            field :balance, :string, resolve: &Query.Balance.resolve/3
          end
        end
        """,
        "lib/deposit_account.ex"
      )
    end

    defp schema_file(import) do
      to_source_file(
        """
        defmodule MyApp.Schema do
          query do
            #{import}
          end
        end
        """,
        "lib/schema.ex"
      )
    end

    test "flattens only the fields that only: lets through" do
      [object_file(), schema_file("import_fields :deposit_account, only: [:id]")]
      |> run_check(ResolverModuleName)
      |> assert_issue(fn issue ->
        assert issue.message =~ "expected `BalanceOfDepositAccount`, found `Balance`"
      end)
    end

    test "flattens every field that except: leaves in" do
      [object_file(), schema_file("import_fields :deposit_account, except: [:balance]")]
      |> run_check(ResolverModuleName)
      |> assert_issue(fn issue ->
        assert issue.message =~ "expected `BalanceOfDepositAccount`, found `Balance`"
      end)
    end

    test "applies the filters at each hop of a chain" do
      loan =
        to_source_file(
          """
          defmodule MyApp.Schema.Loan do
            object :loan do
              import_fields :deposit_account, only: [:id]
            end
          end
          """,
          "lib/loan.ex"
        )

      [object_file(), loan, schema_file("import_fields :loan")]
      |> run_check(ResolverModuleName)
      |> assert_issue(fn issue ->
        assert issue.message =~ "expected `BalanceOfDepositAccount`"
      end)
    end
  end

  describe "root blocks and objects" do
    test "reads a root block that has attributes" do
      """
      defmodule MyApp.Schema do
        query name: "RootQuery" do
          field :deposit_account, :deposit_account, resolve: &Query.Balance.resolve/3
        end

        mutation name: "RootMutation" do
          field :initiate_transfer, :transfer, resolve: &Mutation.InitiateTransfer.resolve/3
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverModuleName)
      |> assert_issue(fn issue -> assert issue.message =~ "a root field" end)
    end

    test "requires the Of suffix on a field of a Relay node object" do
      """
      defmodule MyApp.Schema do
        node object :deposit_account do
          field :balance, :string, resolve: &Query.Balance.resolve/3
        end

        node object :loan, id_fetcher: &Loans.fetch/2 do
          field :balance, :string, resolve: &Query.Balance.resolve/3
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverModuleName)
      |> assert_issues(fn issues ->
        assert [deposit_account, loan] = Enum.sort_by(issues, & &1.line_no)
        assert deposit_account.message =~ "expected `BalanceOfDepositAccount`"
        assert loan.message =~ "expected `BalanceOfLoan`"
      end)
    end

    test "reads the fields of a Relay node object" do
      """
      defmodule MyApp.Schema do
        node object :deposit_account do
          field :balance, :string, resolve: &Query.BalanceOfDepositAccount.resolve/3
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverModuleName)
      |> refute_issues()
    end
  end

  describe "aliases in a field block" do
    test "applies an alias to the resolve after it and not outside the field" do
      """
      defmodule MyApp.Schema do
        query do
          field :deposit_account, :deposit_account do
            alias MyApp.Banking.Query.DepositAccount, as: Account
            resolve &Account.resolve/3
          end

          field :transfer, :transfer do
            resolve &Query.Transfer.resolve/3
          end
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverModuleName)
      |> refute_issues()
    end

    test "does not leak a field block alias to the next field" do
      """
      defmodule MyApp.Schema do
        query do
          field :deposit_account, :deposit_account do
            alias MyApp.Banking.Query
            resolve &Query.DepositAccount.resolve/3
          end

          field :transfer, :transfer do
            resolve &Query.Balance.resolve/3
          end
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverModuleName)
      |> assert_issue(fn issue -> assert issue.trigger == "Query.Balance" end)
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
      |> run_check(ResolverModuleName,
        allowed_fields: [{"deposit_account.balance", "Baseline."}, {"deposit_account.owner", "Baseline."}]
      )
      |> assert_issues(fn issues ->
        assert length(issues) == 2
        assert Enum.all?(issues, &(&1.message =~ "no longer violates"))
      end)
    end
  end

  describe "per-schema root imports" do
    defp type_module do
      to_source_file(
        """
        defmodule MyApp.Schema.Types.Banking do
          use Absinthe.Schema.Notation

          object :deposit_account do
            field :balance, :string, resolve: &Query.Balance.resolve/3
          end
        end
        """,
        "lib/types/banking.ex"
      )
    end

    defp schema(name, body) do
      to_source_file(
        """
        defmodule MyApp.#{name} do
          use Absinthe.Schema
          #{body}
        end
        """,
        "lib/#{String.downcase(name)}.ex"
      )
    end

    test "flattens an object only in the schema that imports it into a root" do
      retail =
        schema("Retail", "import_types MyApp.Schema.Types.Banking\nquery do\nimport_fields :deposit_account\nend")

      branch = schema("Branch", "import_types MyApp.Schema.Types.Banking")

      assert [type_module(), retail] |> run_check(ResolverModuleName) |> refute_issues()

      [type_module(), branch, retail]
      |> run_check(ResolverModuleName)
      |> refute_issues()
    end

    test "does not flatten an object into a schema that reaches it without importing it into a root" do
      retail = schema("Retail", "import_types MyApp.Schema.Types.Banking")
      branch = schema("Branch", "query do\nimport_fields :deposit_account\nend")

      [type_module(), retail, branch]
      |> run_check(ResolverModuleName)
      |> assert_issue(fn issue -> assert issue.message =~ "expected `BalanceOfDepositAccount`" end)
    end

    test "falls back to every import for a module no schema reaches" do
      branch = schema("Branch", "query do\nimport_fields :deposit_account\nend")

      [type_module(), branch]
      |> run_check(ResolverModuleName)
      |> refute_issues()
    end
  end

  describe "absolute alias targets" do
    test "does not expand an explicit Elixir target through an alias" do
      """
      defmodule MyApp.Schema do
        alias Other.Banking, as: Banking
        alias Elixir.Banking.Resolver.Query, as: Q

        subscription do
          field :transfer_posted, :transfer do
            config &Elixir.Banking.Resolver.Query.TransferPosted.config/2
            resolve &Q.TransferPosted.resolve/3
          end
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverModuleName)
      |> refute_issues()
    end

    test "still expands a relative target through an alias" do
      """
      defmodule MyApp.Schema do
        alias Other.Banking, as: Banking
        alias Banking.Resolver.Query, as: Q

        subscription do
          field :transfer_posted, :transfer do
            config &Other.Banking.Resolver.Query.TransferPosted.config/2
            resolve &Q.TransferPosted.resolve/3
          end
        end
      end
      """
      |> to_source_file()
      |> run_check(ResolverModuleName)
      |> refute_issues()
    end
  end

  describe "schema detection" do
    defp banking_types do
      to_source_file(
        """
        defmodule MyApp.Schema.Types.Banking do
          use Absinthe.Schema.Notation

          object :deposit_account do
            field :balance, :string, resolve: &Query.Balance.resolve/3
          end
        end
        """,
        "lib/types/banking.ex"
      )
    end

    defp module_file(name, body) do
      to_source_file("defmodule MyApp.#{name} do\n#{body}\nend\n", "lib/#{String.downcase(name)}.ex")
    end

    defp assert_balance_of_deposit_account(files) do
      files
      |> run_check(ResolverModuleName)
      |> assert_issue(fn issue -> assert issue.message =~ "expected `BalanceOfDepositAccount`" end)
    end

    test "reads a use written through an alias of Absinthe.Schema" do
      retail =
        module_file("Retail", """
        alias Absinthe.Schema, as: Schema
        use Schema
        import_types MyApp.Schema.Types.Banking
        """)

      branch =
        module_file("Branch", """
        use Absinthe.Schema
        query do
          import_fields :deposit_account
        end
        """)

      assert_balance_of_deposit_account([banking_types(), retail, branch])
    end

    test "follows every module of a grouped import_types" do
      retail =
        module_file("Retail", """
        use Absinthe.Schema
        import_types MyApp.Schema.Types.{Banking, Cards}
        """)

      branch =
        module_file("Branch", """
        use Absinthe.Schema
        query do
          import_fields :deposit_account
        end
        """)

      assert_balance_of_deposit_account([banking_types(), retail, branch])
    end

    test "does not reach an object that an only: filter of import_types leaves out" do
      retail =
        module_file("Retail", """
        use Absinthe.Schema
        import_types MyApp.Schema.Types.Banking, only: [:loan]
        query do
          import_fields :deposit_account
        end
        """)

      branch =
        module_file("Branch", """
        use Absinthe.Schema
        import_types MyApp.Schema.Types.Banking
        """)

      assert_balance_of_deposit_account([banking_types(), retail, branch])
    end

    test "does not reach an object that an except: filter of import_types removes" do
      retail =
        module_file("Retail", """
        use Absinthe.Schema
        import_types MyApp.Schema.Types.Banking, except: [:deposit_account]
        query do
          import_fields :deposit_account
        end
        """)

      branch =
        module_file("Branch", """
        use Absinthe.Schema
        import_types MyApp.Schema.Types.Banking
        """)

      assert_balance_of_deposit_account([banking_types(), retail, branch])
    end
  end

  describe "types excluded by a schema" do
    test "does not use the global fallback for a type that import_types leaves out" do
      types_a =
        to_source_file(
          """
          defmodule MyApp.Schema.Types.Loans do
            use Absinthe.Schema.Notation

            object :loan do
              field :id, :id, resolve: &Query.IdOfLoan.resolve/3
            end

            object :deposit_account do
              field :balance, :string, resolve: &Query.BalanceOfDepositAccount.resolve/3
            end
          end
          """,
          "lib/types/loans.ex"
        )

      types_b =
        to_source_file(
          """
          defmodule MyApp.Schema.Types.Branches do
            use Absinthe.Schema.Notation

            object :deposit_account do
              field :balance, :string, resolve: &Query.Balance.resolve/3
            end
          end
          """,
          "lib/types/branches.ex"
        )

      schema =
        to_source_file(
          """
          defmodule MyApp.Schema do
            use Absinthe.Schema
            import_types MyApp.Schema.Types.Loans, only: [:loan]
            import_types MyApp.Schema.Types.Branches

            query do
              import_fields :deposit_account
            end
          end
          """,
          "lib/schema.ex"
        )

      [types_a, types_b, schema] |> run_check(ResolverModuleName) |> refute_issues()
    end
  end

  describe "partial runs and hints" do
    defp partial_exec do
      exec = Credo.Execution.build()
      %{exec | cli_options: %Credo.CLI.Options{path: File.cwd!(), switches: %{files_included: ["lib/retail.ex"]}}}
    end

    @stale_source """
    defmodule MyApp.Schema do
      query do
        field :deposit_account, :deposit_account, resolve: &Query.DepositAccount.resolve/3
      end
    end
    """

    test "keeps suppressing violations but reports no stale allowance when files were given" do
      exec = partial_exec()
      allowed = [{"query.deposit_account", "Baseline."}, {"query.loan", "Baseline."}]

      ResolverModuleName.run_on_all_source_files(exec, [to_source_file(@stale_source)], allowed_fields: allowed)

      assert Credo.Execution.get_issues(exec) == []
    end

    test "reports a stale allowance on a complete run" do
      exec = Credo.Execution.build()
      allowed = [{"query.deposit_account", "Baseline."}]

      ResolverModuleName.run_on_all_source_files(exec, [to_source_file(@stale_source)], allowed_fields: allowed)

      assert [issue] = Credo.Execution.get_issues(exec)
      assert issue.message =~ "no longer violates"
    end

    test "appends the hint to a stale allowance" do
      @stale_source
      |> to_source_file()
      |> run_check(ResolverModuleName, allowed_fields: [{"query.deposit_account", "Baseline."}], hint: "Use the ADR.")
      |> assert_issue(fn issue -> assert issue.message =~ ~r/Remove it from `allowed_fields`\. Use the ADR\.$/ end)
    end
  end
end
