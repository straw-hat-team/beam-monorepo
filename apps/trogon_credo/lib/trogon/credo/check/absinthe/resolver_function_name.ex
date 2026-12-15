defmodule Trogon.Credo.Check.Absinthe.ResolverFunctionName do
  use Credo.Check,
    base_priority: :high,
    category: :readability,
    run_on_all: true,
    param_defaults: [
      field_macros: [:field],
      allowed_fields: [],
      hint: nil
    ],
    explanations: [
      check: """
      A resolver module exposes one function, and its name says which role the
      module plays without opening it: `resolve/3` for the function that
      resolves a field, and `config/2` for the function that configures a
      subscription. A project that names them anything else gives every
      resolver a different shape for the platform level code that wraps them.

      This check reports a captured function given to `resolve` that is not
      `resolve/3`, and one given to `config` that is not `config/2`, whether it
      is written as a statement in the field's `do` block or as a `resolve:` or
      `config:` option.

          # preferred
          field :deposit_account, non_null(:deposit_account) do
            resolve &Query.DepositAccount.resolve/3
          end

          # NOT preferred
          field :deposit_account, non_null(:deposit_account) do
            resolve &Query.DepositAccount.fetch/3
          end

      The convention is the GraphQL Resolver Naming Convention ADR, at
      https://github.com/straw-hat-team/adr/blob/main/src/adrs/4615273139/README.md

      A field is declared with `field`, with any macro listed in
      `field_macros`, or with `connection field` from Absinthe.Relay. A module
      written through an alias is read as the module it resolves to where it is
      written. Local captures, anonymous functions and calls such as
      `dataloader(...)` are not reported here, and code inside a `quote` block
      is not analyzed, since it belongs to wherever the macro expands.

      Fields that already violate the convention can be listed in `allowed_fields`
      as `{"parent.field", reason}` tuples, so the check can be adopted on a
      baseline. Every rule of this check skips a listed field, and a listed field
      that no longer violates is reported as stale so the baseline shrinks. The
      plugin does not forward it, since a baseline belongs to one check: list the
      check in `checks:` with its own `allowed_fields`.

          {Trogon.Credo.Check.Absinthe.ResolverFunctionName,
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

  @expected %{resolve: {:resolve, 3}, config: {:config, 2}}

  @doc false
  @impl true
  def run_on_all_source_files(exec, source_files, params) do
    macros = params |> Params.get(:field_macros, __MODULE__) |> List.wrap()
    allowed = params |> Params.get(:allowed_fields, __MODULE__) |> AbsintheResolvers.allowed_fields!()
    context = %{params: params, hint: Params.get(params, :hint, __MODULE__)}

    analyses = Enum.map(source_files, &AbsintheResolvers.analyze(&1, macros))
    violations = for %{fields: fields} <- analyses, entry <- fields, issue <- issue(entry, context), do: {entry, issue}
    decls = Enum.flat_map(analyses, & &1.decls)
    {issues, stale} = AbsintheResolvers.apply_allowed(violations, decls, allowed, exec)

    append_issues_and_timings(issues ++ Enum.map(stale, &stale_issue(&1, context)), exec)

    :ok
  end

  defp stale_issue(entry, context) do
    format_issue(
      IssueMeta.for(entry.source_file, context.params),
      message: append_hint(AbsintheResolvers.stale_message(entry, __MODULE__), context.hint),
      trigger: Atom.to_string(entry.field),
      line_no: entry.meta[:line]
    )
  end

  defp issue(%{resolver: {:remote, module, function, arity}} = entry, context) do
    {expected_function, expected_arity} = Map.fetch!(@expected, entry.kind)

    if {function, arity} == {expected_function, expected_arity} do
      []
    else
      expected = "&#{module}.#{expected_function}/#{expected_arity}"
      found = "&#{module}.#{function}/#{arity}"

      message =
        "The `#{entry.kind}` of field `#{entry.field}` must be `#{expected_function}/#{expected_arity}`: " <>
          "expected `#{expected}`, found `#{found}`."

      [
        format_issue(
          IssueMeta.for(entry.source_file, context.params),
          message: append_hint(message, context.hint),
          trigger: "#{module}.#{function}/#{arity}",
          line_no: entry.meta[:line],
          column: entry.meta[:column] + 1
        )
      ]
    end
  end

  defp issue(_entry, _context), do: []

  defp append_hint(message, nil), do: message
  defp append_hint(message, hint), do: "#{message} #{hint}"
end
