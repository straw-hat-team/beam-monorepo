defmodule Trogon.Credo.Check.Oban.WorkerArgsSchema do
  use Credo.Check,
    base_priority: :high,
    category: :warning,
    param_defaults: [
      for_use: [Oban.Pro.Worker],
      hint: nil
    ],
    explanations: [
      check: """
      A job's `args` are a JSON map stored in `oban_jobs`, written by whoever
      inserts the job and read back by a worker that may be a later version of
      the code. Without a schema, nothing states which keys the worker expects:
      a typo in the inserting code, a missing key, or a value of the wrong type
      is inserted without complaint and only fails when the job runs, often
      after it has been retried a few times.

      `Oban.Pro.Worker` declares the shape of `args` with `args_schema`. The
      schema validates the args when the job is built, so a bad job is rejected
      at insert time, and it casts them into a struct, so `process/1` reads
      typed fields instead of string keys.

      This check reports a module that `use`s a worker module and does not call
      `args_schema` in its body.

          # preferred
          defmodule MyApp.Mailer.WelcomeEmailSender do
            use Oban.Pro.Worker, queue: :mailers

            args_schema do
              field :user_id, :id, required: true
            end

            @impl Oban.Pro.Worker
            def process(%Job{args: %__MODULE__{user_id: user_id}}), do: deliver(user_id)
          end

          # NOT preferred
          defmodule MyApp.Mailer.WelcomeEmailSender do
            use Oban.Pro.Worker, queue: :mailers

            @impl Oban.Pro.Worker
            def process(%Job{args: %{"user_id" => user_id}}), do: deliver(user_id)
          end

      A worker that takes no args, a cron job for instance, declares an empty
      schema. That is not an exemption: with no fields declared, every key is
      unexpected, so a job built with any args is rejected at insert time.

          defmodule MyApp.Billing.OverdueInvoiceSweeper do
            use Oban.Pro.Worker, queue: :billing

            args_schema do
            end
          end

      Only a call written directly in the module body counts. One written in a
      nested `defmodule` belongs to that module, and one written inside a
      `quote` block belongs to wherever the macro expands, so neither satisfies
      the module that writes it. A `use` written through an alias is matched
      under the module it resolves to.
      """,
      params: [
        for_use: """
        A list of worker modules. A module that `use`s one of them must call
        `args_schema`. Defaults to `[Oban.Pro.Worker]`, since `args_schema` is a
        feature of Oban Pro and `Oban.Worker` has no equivalent. A project that
        wraps `Oban.Pro.Worker` in a worker module of its own lists that module
        here. An empty list makes the check inert.
        """,
        hint: """
        A sentence appended to the message of every issue this check reports, so a
        project can say in its own words what to do instead. Skipped when set to
        `nil`, the default.
        """
      ]
    ]

  alias Credo.Code.Name
  alias Trogon.Credo.ModuleDeclaration
  alias Trogon.Credo.ModuleName

  @doc false
  @impl true
  def run(%SourceFile{} = source_file, params) do
    case params |> Params.get(:for_use, __MODULE__) |> List.wrap() do
      [] -> []
      for_use -> issues(source_file, params, for_use)
    end
  end

  defp issues(source_file, params, for_use) do
    issue_meta = IssueMeta.for(source_file, params)
    hint = Params.get(params, :hint, __MODULE__)
    with_schema = source_file |> SourceFile.ast() |> schema_namespaces([], MapSet.new())

    source_file
    |> ModuleDeclaration.collect_module_declarations(using: for_use)
    |> Enum.reject(&MapSet.member?(with_schema, &1.namespace))
    |> Enum.map(&issue_for(issue_meta, &1, hint))
  end

  # The namespaces of the modules whose own body calls `args_schema`, computed
  # the way `Trogon.Credo.ModuleDeclaration` computes them, so a nested
  # `defmodule` extends the namespace of the enclosing one.
  defp schema_namespaces({:defmodule, _meta, [{:__aliases__, _alias_meta, parts} | rest]}, namespace, acc) do
    schema_namespaces(rest, namespace ++ parts, acc)
  end

  defp schema_namespaces({:defmodule, _meta, [name | rest]}, _namespace, acc) do
    schema_namespaces(rest, [name], acc)
  end

  defp schema_namespaces({:quote, _meta, _args}, _namespace, acc), do: acc

  defp schema_namespaces({:args_schema, _meta, args}, namespace, acc) when is_list(args) do
    MapSet.put(acc, namespace)
  end

  defp schema_namespaces({_, _, args}, namespace, acc) when is_list(args) do
    schema_namespaces(args, namespace, acc)
  end

  defp schema_namespaces({left, right}, namespace, acc) do
    schema_namespaces(right, namespace, schema_namespaces(left, namespace, acc))
  end

  defp schema_namespaces(list, namespace, acc) when is_list(list) do
    Enum.reduce(list, acc, &schema_namespaces(&1, namespace, &2))
  end

  defp schema_namespaces(_ast, _namespace, acc), do: acc

  defp issue_for(issue_meta, module, hint) do
    message =
      "Worker module `#{ModuleName.full(module.namespace)}` must declare its args with " <>
        "`args_schema`, so a job with missing or mistyped args is rejected when it is " <>
        "inserted instead of failing when it runs."

    format_issue(
      issue_meta,
      message: append_hint(message, hint),
      trigger: Name.full(module.parts),
      line_no: module.meta[:line],
      column: module.meta[:column]
    )
  end

  defp append_hint(message, nil), do: message
  defp append_hint(message, hint), do: "#{message} #{hint}"
end
