defmodule Trogon.Credo.Check.Oban.WorkerArgsSchemaTest do
  use Credo.Test.Case

  alias Trogon.Credo.Check.Oban.WorkerArgsSchema

  test "reports a Pro worker without args_schema" do
    """
    defmodule MyApp.Mailer.WelcomeEmailSender do
      use Oban.Pro.Worker, queue: :mailers

      def process(%Oban.Job{args: args}), do: deliver(args)
    end
    """
    |> to_source_file()
    |> run_check(WorkerArgsSchema)
    |> assert_issue(fn issue ->
      assert issue.check == WorkerArgsSchema
      assert issue.category == WorkerArgsSchema.category()
      assert issue.trigger == "MyApp.Mailer.WelcomeEmailSender"
      assert issue.line_no == 1

      assert issue.message ==
               "Worker module `MyApp.Mailer.WelcomeEmailSender` must declare its args with `args_schema`, " <>
                 "so a job with missing or mistyped args is rejected when it is inserted instead of " <>
                 "failing when it runs."
    end)
  end

  test "does not report a Pro worker that declares args_schema" do
    """
    defmodule MyApp.Mailer.WelcomeEmailSender do
      use Oban.Pro.Worker, queue: :mailers

      args_schema do
        field :user_id, :id, required: true
      end
    end
    """
    |> to_source_file()
    |> run_check(WorkerArgsSchema)
    |> refute_issues()
  end

  test "does not report a Pro worker that declares an empty args_schema" do
    """
    defmodule MyApp.Billing.OverdueInvoiceSweeper do
      use Oban.Pro.Worker, queue: :billing

      args_schema do
      end
    end
    """
    |> to_source_file()
    |> run_check(WorkerArgsSchema)
    |> refute_issues()
  end

  test "does not count a function named args_schema" do
    """
    defmodule MyApp.Mailer.WelcomeEmailSender do
      use Oban.Pro.Worker, queue: :mailers

      def args_schema, do: %{}
    end
    """
    |> to_source_file()
    |> run_check(WorkerArgsSchema)
    |> assert_issue(fn issue -> assert issue.trigger == "MyApp.Mailer.WelcomeEmailSender" end)
  end

  test "does not let one declaration of a module lend its schema to another" do
    """
    if Code.ensure_loaded?(Oban.Pro.Worker) do
      defmodule MyApp.Mailer.WelcomeEmailSender do
        use Oban.Pro.Worker, queue: :mailers

        args_schema do
          field :user_id, :id
        end
      end
    else
      defmodule MyApp.Mailer.WelcomeEmailSender do
        use Oban.Pro.Worker, queue: :mailers
      end
    end
    """
    |> to_source_file()
    |> run_check(WorkerArgsSchema)
    |> assert_issue(fn issue -> assert issue.line_no == 10 end)
  end

  test "does not report a plain Oban.Worker by default" do
    """
    defmodule MyApp.Mailer.WelcomeEmailSender do
      use Oban.Worker, queue: :mailers
    end
    """
    |> to_source_file()
    |> run_check(WorkerArgsSchema)
    |> refute_issues()
  end

  test "reports a use written through an alias" do
    """
    defmodule MyApp.Mailer.WelcomeEmailSender do
      alias Oban.Pro.Worker
      use Worker, queue: :mailers
    end
    """
    |> to_source_file()
    |> run_check(WorkerArgsSchema)
    |> assert_issue(fn issue -> assert issue.trigger == "MyApp.Mailer.WelcomeEmailSender" end)
  end

  test "does not count an args_schema written in a nested module" do
    """
    defmodule MyApp.Mailer.WelcomeEmailSender do
      use Oban.Pro.Worker, queue: :mailers

      defmodule Args do
        args_schema do
          field :user_id, :id
        end
      end
    end
    """
    |> to_source_file()
    |> run_check(WorkerArgsSchema)
    |> assert_issue(fn issue -> assert issue.trigger == "MyApp.Mailer.WelcomeEmailSender" end)
  end

  test "reports a nested worker under its full name" do
    """
    defmodule MyApp.Mailer do
      args_schema do
        field :user_id, :id
      end

      defmodule WelcomeEmailSender do
        use Oban.Pro.Worker, queue: :mailers
      end
    end
    """
    |> to_source_file()
    |> run_check(WorkerArgsSchema)
    |> assert_issue(fn issue ->
      assert issue.trigger == "WelcomeEmailSender"
      assert issue.message =~ "`MyApp.Mailer.WelcomeEmailSender`"
    end)
  end

  test "does not count an args_schema written inside a quote" do
    """
    defmodule MyApp.Mailer.WelcomeEmailSender do
      use Oban.Pro.Worker, queue: :mailers

      defmacro schema do
        quote do
          args_schema do
            field :user_id, :id
          end
        end
      end
    end
    """
    |> to_source_file()
    |> run_check(WorkerArgsSchema)
    |> assert_issue()
  end

  test "does not report a worker module that injects the use from a quote" do
    """
    defmodule MyApp.Worker do
      defmacro __using__(opts) do
        quote do
          use Oban.Pro.Worker, unquote(opts)
        end
      end
    end
    """
    |> to_source_file()
    |> run_check(WorkerArgsSchema)
    |> refute_issues()
  end

  test "reports only the configured worker modules when for_use is set" do
    """
    defmodule MyApp.Mailer.WelcomeEmailSender do
      use MyApp.Worker
    end

    defmodule MyApp.Billing.InvoiceReminder do
      use Oban.Pro.Worker
    end
    """
    |> to_source_file()
    |> run_check(WorkerArgsSchema, for_use: [MyApp.Worker])
    |> assert_issue(fn issue -> assert issue.trigger == "MyApp.Mailer.WelcomeEmailSender" end)
  end

  test "is inert with an empty for_use" do
    """
    defmodule MyApp.Mailer.WelcomeEmailSender do
      use Oban.Pro.Worker
    end
    """
    |> to_source_file()
    |> run_check(WorkerArgsSchema, for_use: [])
    |> refute_issues()
  end

  test "appends the hint to the message" do
    """
    defmodule MyApp.Mailer.WelcomeEmailSender do
      use Oban.Pro.Worker
    end
    """
    |> to_source_file()
    |> run_check(WorkerArgsSchema, hint: "See the jobs guide.")
    |> assert_issue(fn issue ->
      assert String.ends_with?(issue.message, "failing when it runs. See the jobs guide.")
    end)
  end
end
