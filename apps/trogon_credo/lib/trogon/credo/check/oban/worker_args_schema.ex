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
    with_schema = source_file |> SourceFile.ast() |> schema_declarations({[], nil}, MapSet.new())

    source_file
    |> ModuleDeclaration.collect_module_declarations(using: for_use)
    |> Enum.reject(&MapSet.member?(with_schema, declaration_key(&1.namespace, &1.meta)))
    |> Enum.map(&issue_for(issue_meta, &1, hint))
  end

  # The `defmodule` declarations whose own body calls `args_schema`, keyed by
  # namespace and source position, so two declarations of the same module, one
  # per branch of a conditional for instance, do not share a schema. Namespaces
  # are computed the way `Trogon.Credo.ModuleDeclaration` computes them, so a
  # nested `defmodule` extends the namespace of the enclosing one.
  #
  # Function definitions are skipped as a whole: `args_schema` is a module body
  # macro, so a function named `args_schema` or a call inside a function body
  # declares nothing.
  defp schema_declarations({:defmodule, _meta, [{:__aliases__, meta, parts} | rest]}, {namespace, _key}, acc) do
    full_namespace = namespace ++ parts
    schema_declarations(rest, {full_namespace, declaration_key(full_namespace, meta)}, acc)
  end

  defp schema_declarations({:defmodule, _meta, [name | rest]}, _owner, acc) do
    schema_declarations(rest, {[name], nil}, acc)
  end

  defp schema_declarations({:quote, _meta, _args}, _owner, acc), do: acc

  defp schema_declarations({def, _meta, _args}, _owner, acc) when def in [:def, :defp, :defmacro, :defmacrop] do
    acc
  end

  defp schema_declarations({:args_schema, _meta, [[{:do, _block}]]}, {_namespace, key}, acc) when key != nil do
    MapSet.put(acc, key)
  end

  defp schema_declarations({_, _, args}, owner, acc) when is_list(args) do
    schema_declarations(args, owner, acc)
  end

  defp schema_declarations({left, right}, owner, acc) do
    schema_declarations(right, owner, schema_declarations(left, owner, acc))
  end

  defp schema_declarations(list, owner, acc) when is_list(list) do
    Enum.reduce(list, acc, &schema_declarations(&1, owner, &2))
  end

  defp schema_declarations(_ast, _owner, acc), do: acc

  defp declaration_key(namespace, meta), do: {namespace, meta[:line], meta[:column]}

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
