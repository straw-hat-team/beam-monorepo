defmodule Trogon.Credo.Check.Absinthe.ResolverModule do
  use Credo.Check,
    base_priority: :high,
    category: :design,
    run_on_all: true,
    param_defaults: [
      field_macros: [:field],
      allowed_fields: [],
      namespaces: [],
      operation_namespaces: [Query, Mutation, Subscription],
      hint: nil
    ],
    explanations: [
      check: """
      A resolver is a use case, and a use case gets its own module. A module
      that resolves several fields grows into a god module, and an inline
      function or a function of the schema module cannot be given the
      identity a module name carries. The structure stays flat, so finding a
      resolver never means walking a tree of namespaces.

          # preferred
          field :initiate_transfer, non_null(:transfer) do
            resolve &Mutation.InitiateTransfer.resolve/3
          end

          # NOT preferred
          field :initiate_transfer, non_null(:transfer) do
            resolve fn _parent, args, _resolution -> {:ok, args} end
          end

      The convention is the GraphQL Resolver Naming Convention ADR, at
      https://github.com/straw-hat-team/adr/blob/main/src/adrs/4615273139/README.md

      This check reports an anonymous function or a local capture such as
      `&resolve_transfer/3` given to `resolve` or `config`, and a module that
      more than one field captures for `resolve` anywhere in the analyzed files,
      reporting each occurrence after the first and naming where the first is. A
      call such as `dataloader(...)` returns a resolver and is not reported.

      With `namespaces` set, each captured module must also be `Root.Name`, or
      `Root.Operation.Name` where `Operation` is one of `operation_namespaces`,
      for one of the configured roots. A module outside every root, or nested
      deeper than that, is reported. The operation namespace is optional, and
      every root is one the project names, so any application prefix works.

          {Trogon.Credo.Check.Absinthe.ResolverModule,
           [namespaces: [MyApp.Web.Graphql.Resolver]]}

      A field is declared with `field`, with any macro listed in `field_macros`,
      or with `connection field` from Absinthe.Relay. A module written through an
      alias is read as the module it resolves to where it is written, and code
      inside a `quote` block is not analyzed, since it belongs to wherever the
      macro expands.

      Fields that already violate the convention can be listed in `allowed_fields`
      as `{"parent.field", reason}` tuples, so the check can be adopted on a
      baseline. Every rule of this check skips a listed field, and a listed field
      that no longer violates is reported as stale so the baseline shrinks. The
      plugin does not forward it, since a baseline belongs to one check: list the
      check in `checks:` with its own `allowed_fields`.

          {Trogon.Credo.Check.Absinthe.ResolverModule,
           allowed_fields: [
             {"deposit_account.primary_owner", "Rename scheduled with the owners rework."}
           ]}
      """,
      params: [
        field_macros: """
        A list of macros that declare a field. Defaults to `[:field]`. Add a
        project-defined macro that expands to `field` to have its fields read
        as well.
        """,
        namespaces: """
        A list of resolver root modules. Defaults to `[]`, which leaves the
        flat structure part of the check inert.
        """,
        operation_namespaces: """
        A list of the segments allowed between a root and the resolver module
        name. Defaults to `[Query, Mutation, Subscription]`, the singular forms
        the ADR names. Add the plural forms, such as `Queries`, to accept them.
        """,
        allowed_fields: """
        Fields this check skips, given as `{"parent.field", reason}` tuples, so a
        project can adopt the check with known violations on a baseline. The parent
        is the name of the object the field is declared in, as the source writes it,
        such as `"deposit_account.primary_owner"`. A field declared directly in a
        `query`, `mutation` or `subscription` block uses that word as the parent,
        such as `"query.deposit_account"`. The reason is a non-blank string that
        documents why the field is allowed; an entry without one, or a name that is
        not `parent.field`, raises `ArgumentError`. A listed field that no longer
        violates the check is reported as stale, so the baseline only shrinks. A run
        narrowed to part of the project, with files given on the command line or a
        directory other than the working directory, reports no stale entry, since a
        field outside of it would look gone, and still skips the violations.
        Defaults to `[]`.
        """,
        hint: """
        A sentence appended to the message of every issue this check reports, so a
        project can say in its own words what to do instead. Skipped when set to
        `nil`, the default.
        """
      ]
    ]

  alias Trogon.Credo.AbsintheResolvers
  alias Trogon.Credo.ModuleName

  @functions %{resolve: "resolve/3", config: "config/2"}

  @doc false
  @impl true
  def run_on_all_source_files(exec, source_files, params) do
    macros = params |> Params.get(:field_macros, __MODULE__) |> List.wrap()

    context = %{
      params: params,
      hint: Params.get(params, :hint, __MODULE__),
      allowed: params |> Params.get(:allowed_fields, __MODULE__) |> AbsintheResolvers.allowed_fields!(),
      roots: params |> Params.get(:namespaces, __MODULE__) |> List.wrap() |> Enum.map(&name/1),
      operations: params |> Params.get(:operation_namespaces, __MODULE__) |> List.wrap() |> Enum.map(&name/1)
    }

    analyses = source_files |> Enum.sort_by(& &1.filename) |> Enum.map(&AbsintheResolvers.analyze(&1, macros))
    entries = Enum.flat_map(analyses, & &1.fields)
    decls = Enum.flat_map(analyses, & &1.decls)

    violations =
      Enum.flat_map(entries, &inline_issues(&1, context)) ++
        duplicate_issues(entries, context) ++
        Enum.flat_map(entries, &structure_issues(&1, context))

    {issues, stale} = AbsintheResolvers.apply_allowed(violations, decls, context.allowed, exec)

    append_issues_and_timings(issues ++ Enum.map(stale, &stale_issue(&1, context)), exec)

    :ok
  end

  defp inline_issues(%{resolver: :inline} = entry, context) do
    [local_issue(entry, "an anonymous function", context)]
  end

  defp inline_issues(%{resolver: :local} = entry, context) do
    [local_issue(entry, "a local function capture", context)]
  end

  defp inline_issues(_entry, _context), do: []

  defp local_issue(entry, what, context) do
    message =
      "The `#{entry.kind}` of field `#{entry.field}` is #{what}. " <>
        "Move it to its own module that defines `#{Map.fetch!(@functions, entry.kind)}`."

    {entry, issue(entry, message, "#{entry.kind}", context)}
  end

  defp duplicate_issues(entries, context) do
    entries
    |> Enum.filter(&match?(%{kind: :resolve, resolver: {:remote, _, _, _}}, &1))
    |> Enum.group_by(fn %{resolver: {:remote, module, _, _}} -> module end)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.flat_map(fn {module, [first | rest]} ->
      Enum.map(rest, fn entry ->
        message =
          "The resolver module `#{module}` already resolves field `#{first.field}` at " <>
            "#{first.source_file.filename}:#{first.meta[:line]}. Give field `#{entry.field}` a module of its own."

        {entry, issue(entry, message, module, context)}
      end)
    end)
  end

  defp structure_issues(%{resolver: {:remote, module, _, _}} = entry, %{roots: [_ | _]} = context) do
    if Enum.any?(context.roots, &flat?(module, &1, context.operations)) do
      []
    else
      roots = Enum.map_join(context.roots, ", ", &"`#{&1}`")

      message =
        "The resolver module `#{module}` of field `#{entry.field}` must be `Root.Name` or " <>
          "`Root.Operation.Name`, with `Operation` one of #{Enum.map_join(context.operations, ", ", &"`#{&1}`")} " <>
          "and `Root` one of #{roots}."

      [{entry, issue(entry, message, module, context)}]
    end
  end

  defp structure_issues(_entry, _context), do: []

  defp flat?(module, root, operations) do
    prefix = root <> "."

    if String.starts_with?(module, prefix) do
      case module |> String.replace_prefix(prefix, "") |> String.split(".") do
        [_name] -> true
        [operation, _name] -> operation in operations
        _deeper -> false
      end
    else
      false
    end
  end

  defp stale_issue(entry, context) do
    format_issue(
      IssueMeta.for(entry.source_file, context.params),
      message: append_hint(AbsintheResolvers.stale_message(entry, __MODULE__), context.hint),
      trigger: Atom.to_string(entry.field),
      line_no: entry.meta[:line]
    )
  end

  defp issue(entry, message, trigger, context) do
    format_issue(
      IssueMeta.for(entry.source_file, context.params),
      message: append_hint(message, context.hint),
      trigger: trigger,
      line_no: entry.meta[:line],
      column: entry.meta[:column] + 1
    )
  end

  defp name(name) when is_binary(name), do: name
  defp name(name), do: ModuleName.full(name)

  defp append_hint(message, nil), do: message
  defp append_hint(message, hint), do: "#{message} #{hint}"
end
