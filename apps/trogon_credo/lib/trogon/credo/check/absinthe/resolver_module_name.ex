defmodule Trogon.Credo.Check.Absinthe.ResolverModuleName do
  use Credo.Check,
    base_priority: :high,
    category: :readability,
    run_on_all: true,
    param_defaults: [
      field_macros: [:field],
      allowed_fields: [],
      root_object_suffixes: [],
      config_module_suffixes: [],
      hint: nil
    ],
    explanations: [
      check: """
      A resolver is found by looking at the graph: the field name is the module
      name. A root field, one under `query`, `mutation` or `subscription`, is
      resolved by a module named after the field, and a field nested under an
      object is resolved by a module named `[Field Name]Of[Parent Object Name]`,
      so the same field on two objects does not share a name.

          # preferred
          object :deposit_account do
            field :transactions, list_of(:transaction) do
              resolve &Query.TransactionsOfDepositAccount.resolve/3
            end
          end

          query do
            field :deposit_account, non_null(:deposit_account) do
              resolve &Query.DepositAccount.resolve/3
            end
          end

      A subscription field is resolved by `resolve/3` and configured by `config/2`.
      The `config` function must be captured from the same module as `resolve`,
      so the whole use case lives in one place. A field with no captured
      `resolve` names its `config` module like any other resolver. A project that
      keeps the configuration in a sibling module can list suffixes in
      `config_module_suffixes`, and a module named after the resolver followed by
      one of them is accepted too.

      This check compares the last segment of the module captured for `resolve`
      or `config` with that name. The convention is the GraphQL Resolver Naming
      Convention ADR, at
      https://github.com/straw-hat-team/adr/blob/main/src/adrs/4615273139/README.md

      A field is in a root context when it is declared in a `query do`,
      `mutation do` or `subscription do` block, in an object named `:query`,
      `:mutation` or `:subscription`, in an object whose name ends with one of
      `root_object_suffixes` when the project sets any, or in an object that a root context imports with
      `import_fields`, directly or through other flattened objects. Such an
      object is flattened into a root, so its fields lose the parent and take no
      `Of` suffix. The `only:` and `except:` options of `import_fields` are
      honored per field, at each hop, so a field the import filters out keeps its
      parent. An `import_fields` written inside a regular object does not
      flatten what it imports, since that object is still a normal type with its
      own parent elsewhere. Since `import_fields` may be written in another file
      than the object, this check reads every analyzed file at once. Imports are
      scoped per schema, a module that `use Absinthe.Schema` plus the modules it
      reaches through `import_types`, grouped imports and their `only:` and
      `except:` options included, an object that such a filter leaves out is not
      flattened by that schema, and an object in a module no schema reaches
      falls back to every import of the analyzed files.

      A field is declared with `field`, with any macro listed in `field_macros`,
      or with `connection field` from Absinthe.Relay. A module written through an
      alias is read as the module it resolves to where it is written.
      `resolve dataloader(...)` and other calls are skipped, local captures and
      anonymous functions are left to
      `Trogon.Credo.Check.Absinthe.ResolverModule`, and code inside a `quote`
      block is not analyzed, since it belongs to wherever the macro expands.

      Fields that already violate the convention can be listed in `allowed_fields`
      as `{"parent.field", reason}` tuples, so the check can be adopted on a
      baseline. Every rule of this check skips a listed field, and a listed field
      that no longer violates is reported as stale so the baseline shrinks. The
      plugin does not forward it, since a baseline belongs to one check: list the
      check in `checks:` with its own `allowed_fields`.

          {Trogon.Credo.Check.Absinthe.ResolverModuleName,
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
        root_object_suffixes: """
        A list of suffixes. An object whose name ends with one of them is
        treated as a root context, for a project that names the objects it
        groups root fields in for `import_fields`, such as `"_queries"`.
        Defaults to `[]`, so only `import_fields` written inside a root context
        flattens an object.
        """,
        config_module_suffixes: """
        A list of suffixes. A `config` module named after the expected resolver
        name followed by one of them is accepted. Defaults to `[]`, which
        requires `config` to be captured from the same module as `resolve`.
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

  @doc false
  @impl true
  def run_on_all_source_files(exec, source_files, params) do
    macros = params |> Params.get(:field_macros, __MODULE__) |> List.wrap()
    suffixes = params |> Params.get(:root_object_suffixes, __MODULE__) |> List.wrap()

    context = %{
      params: params,
      hint: Params.get(params, :hint, __MODULE__),
      allowed: params |> Params.get(:allowed_fields, __MODULE__) |> AbsintheResolvers.allowed_fields!(),
      config_suffixes: params |> Params.get(:config_module_suffixes, __MODULE__) |> List.wrap()
    }

    analyses = Enum.map(source_files, &AbsintheResolvers.analyze(&1, macros))
    exposures = AbsintheResolvers.exposures(analyses, suffixes)

    violations =
      for analysis <- analyses,
          {_id, entries} <- group_fields(analysis.fields),
          violation <- field_issues(entries, exposures, suffixes, context),
          do: violation

    fields = Enum.flat_map(analyses, & &1.decls)
    {issues, stale} = AbsintheResolvers.apply_allowed(violations, fields, context.allowed, exec)

    append_issues_and_timings(issues ++ Enum.map(stale, &stale_issue(&1, context)), exec)

    :ok
  end

  defp group_fields(fields) do
    fields
    |> Enum.group_by(& &1.id)
    |> Enum.sort_by(fn {_id, [first | _]} -> {first.meta[:line], first.meta[:column]} end)
  end

  defp field_issues([%{parent: nil} | _], _exposures, _suffixes, _context), do: []

  defp field_issues([%{parent: parent} = first | _] = entries, exposures, suffixes, context) do
    root? = AbsintheResolvers.root_field?(first, exposures, suffixes)
    expected = expected(first.field, parent, root?)
    resolve = Enum.find(entries, &match?(%{kind: :resolve, resolver: {:remote, _, _, _}}, &1))

    for %{resolver: {:remote, module, _function, _arity}} = entry <- entries,
        issue = entry_issue(entry, module, resolve, expected, context),
        do: {entry, issue_for(entry, module, issue, first, context)}
  end

  defp entry_issue(%{kind: :resolve}, module, _resolve, expected, context) do
    found = last_segment(module)

    unless same?(found, expected, context), do: {:name, expected, found}
  end

  defp entry_issue(%{kind: :config}, module, nil, expected, context) do
    found = last_segment(module)

    unless same?(found, expected, context) or suffixed?(found, expected, context) do
      {:name, expected, found}
    end
  end

  defp entry_issue(%{kind: :config}, module, %{resolver: {:remote, resolve_module, _, _}}, expected, context) do
    found = last_segment(module)

    unless module == resolve_module or suffixed?(found, expected, context) do
      {:config, resolve_module, expected}
    end
  end

  defp issue_for(entry, module, {:name, expected, found}, first, context) do
    emit(entry, module, name_message(first, entry.parent, expected, found), context)
  end

  defp issue_for(entry, module, {:config, resolve_module, expected}, _first, context) do
    suffixes = Enum.map_join(context.config_suffixes, ", ", &"`#{expected}#{&1}`")

    also = if suffixes == "", do: "", else: " or be named #{suffixes}"

    message =
      "The `config` of field `#{entry.field}` must live in the resolver module `#{resolve_module}` " <>
        "next to `resolve/3`#{also}, found `#{module}`."

    emit(entry, module, message, context)
  end

  defp stale_issue(entry, context) do
    format_issue(
      IssueMeta.for(entry.source_file, context.params),
      message: append_hint(AbsintheResolvers.stale_message(entry, __MODULE__), context.hint),
      trigger: Atom.to_string(entry.field),
      line_no: entry.meta[:line]
    )
  end

  defp emit(entry, module, message, context) do
    format_issue(
      IssueMeta.for(entry.source_file, context.params),
      message: append_hint(message, context.hint),
      trigger: module,
      line_no: entry.meta[:line],
      column: entry.meta[:column] + 1
    )
  end

  defp last_segment(module), do: module |> String.split(".") |> List.last()

  defp same?(found, expected, _context), do: found == expected

  defp suffixed?(found, expected, context) do
    Enum.any?(context.config_suffixes, &same?(found, expected <> &1, context))
  end

  defp expected(field, _parent, true), do: Macro.camelize(Atom.to_string(field))

  defp expected(field, {:object, parent}, false) do
    Macro.camelize(Atom.to_string(field)) <> "Of" <> Macro.camelize(Atom.to_string(parent))
  end

  defp name_message(entry, parent, expected, found) do
    where =
      case AbsintheResolvers.parent_name(parent) do
        nil -> "a root field"
        name -> "a field of `#{name}`"
      end

    "The resolver module of field `#{entry.field}`, #{where}, must be named `#{expected}`: " <>
      "expected `#{expected}`, found `#{found}`."
  end

  defp append_hint(message, nil), do: message
  defp append_hint(message, hint), do: "#{message} #{hint}"
end
