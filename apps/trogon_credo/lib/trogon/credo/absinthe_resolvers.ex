defmodule Trogon.Credo.AbsintheResolvers do
  @moduledoc false

  alias Credo.SourceFile
  alias Trogon.Credo.ModuleName

  @operations [:query, :mutation, :subscription]
  @scopes [:object, :interface]

  # What a source file declares about Absinthe fields, as a map with:
  #
  #   * `:fields` - one entry per `resolve` or `config` of a field, in source
  #     order, carrying an `:id` shared by the entries of one field, the field name,
  #     the parent it is declared in, the kind of resolver and where it is
  #     written.
  #   * `:imports` - the `{parent, name}` pairs of each `import_fields`, with the
  #     parent it is written in and the object name it imports.
  #
  # A parent is `{:root_block, operation}` for a `query do`, `mutation do` or `subscription do`
  # block, `{:object, name}` for an `object`, `interface` or `extend` of one, and
  # `nil` outside of any of them. A resolver is `{:remote, module, function, arity}`
  # for a captured function of another module, `:local` for a captured function of
  # the current one and `:inline` for an anonymous function. Anything else, such as
  # a call to `dataloader`, is not collected.
  #
  # Aliases are resolved lexically, so an `alias` reaches the expressions after it
  # in the same block and nothing outside of it. Code inside a `quote` is skipped,
  # since it belongs to wherever the macro expands.
  def analyze(source_file, field_macros) do
    ctx = %{parent: nil, aliases: %{}, macros: field_macros, source_file: source_file}
    {{fields, imports}, _aliases} = source_file |> SourceFile.ast() |> walk(ctx, {[], []})

    %{fields: Enum.reverse(fields), imports: Enum.reverse(imports)}
  end

  # The names of the objects flattened into a root: the ones a root context
  # imports, and transitively the ones a flattened object imports. An
  # `import_fields` inside a regular object does not flatten what it imports,
  # since that object keeps its own parent when used elsewhere.
  def flattened(imports, suffixes) do
    seed = for {parent, name} <- imports, root?(parent, MapSet.new(), suffixes), into: MapSet.new(), do: name
    expand(imports, seed)
  end

  defp expand(imports, flattened) do
    grown =
      for {{:object, parent}, name} <- imports, parent in flattened, into: flattened, do: name

    if MapSet.size(grown) == MapSet.size(flattened), do: flattened, else: expand(imports, grown)
  end

  def root?({:root_block, _operation}, _imports, _suffixes), do: true
  def root?(nil, _imports, _suffixes), do: false

  def root?({:object, name}, imports, suffixes) do
    name in @operations or name in imports or
      Enum.any?(suffixes, &String.ends_with?(Atom.to_string(name), &1))
  end

  # The `parent.field` name a field is listed under in `allowed_fields`, with the
  # operation standing in for the parent of a field in a root block.
  def field_key(%{parent: {:root_block, operation}, field: field}), do: "#{operation}.#{field}"
  def field_key(%{parent: {:object, parent}, field: field}), do: "#{parent}.#{field}"
  def field_key(_entry), do: nil

  # The `allowed_fields` param as a map from `parent.field` to its reason. Like
  # `allowed_files` of `SystemEnvRead`, an entry must be a `{name, reason}` tuple
  # with a non-blank reason, and a malformed one raises `ArgumentError`.
  def allowed_fields!(value) do
    value |> List.wrap() |> Map.new(&allowed_field!/1)
  end

  defp allowed_field!({name, reason} = entry) when is_binary(name) and is_binary(reason) do
    with true <- String.trim(reason) != "",
         [parent, field] when parent != "" and field != "" <- String.split(name, ".") do
      {name, reason}
    else
      _invalid -> invalid_allowed_field!(entry)
    end
  end

  defp allowed_field!(entry), do: invalid_allowed_field!(entry)

  defp invalid_allowed_field!(entry) do
    raise ArgumentError,
          "invalid allowed_fields entry #{inspect(entry)}: expected a {\"parent.field\", reason} tuple " <>
            "with a non-blank reason string, such as " <>
            ~s({"deposit_account.primary_owner", "Renaming the resolver is scheduled."})
  end

  # Splits the violations, as `{field entry, issue}` pairs, into the issues of
  # fields that are not allowed and the allowed entries that suppressed nothing.
  # Only a field the analyzed files declare can go stale, so a run over a subset
  # of the files never reports an entry for a field it did not see.
  def apply_allowed(violations, fields, allowed) do
    suppressed =
      for {entry, _issue} <- violations,
          Map.has_key?(allowed, field_key(entry)),
          into: MapSet.new(),
          do: field_key(entry)

    kept = for {entry, issue} <- violations, not Map.has_key?(allowed, field_key(entry)), do: issue

    stale =
      fields
      |> Enum.filter(&(Map.has_key?(allowed, field_key(&1)) and field_key(&1) not in suppressed))
      |> Enum.uniq_by(&field_key/1)

    {kept, stale}
  end

  def stale_message(entry, check) do
    "The allowed field `#{field_key(entry)}` no longer violates `#{inspect(check)}`. " <>
      "Remove it from `allowed_fields`."
  end

  def parent_name({:root_block, _operation}), do: nil
  def parent_name({:object, name}), do: Atom.to_string(name)

  defp walk({:quote, _meta, _args}, ctx, acc), do: {acc, ctx.aliases}

  defp walk({:alias, _meta, args} = ast, ctx, acc) when is_list(args) do
    {acc, Map.merge(ctx.aliases, Map.new(ModuleName.alias_bindings(ast)))}
  end

  defp walk({:import_fields, _meta, [name | _]}, ctx, {fields, imports}) when is_atom(name) do
    {{fields, [{ctx.parent, name} | imports]}, ctx.aliases}
  end

  defp walk({:connection, _meta, [{macro, _, field_args} | rest]}, ctx, acc)
       when is_atom(macro) and is_list(field_args) do
    if macro in ctx.macros do
      {field(field_args ++ rest, ctx, acc), ctx.aliases}
    else
      {acc, _aliases} = walk_list([{macro, [], field_args} | rest], ctx, acc)
      {acc, ctx.aliases}
    end
  end

  defp walk({:extend, _meta, [{kind, _, [name | _]} | _] = args}, ctx, acc)
       when kind in @scopes and is_atom(name) do
    {scoped(args, {:object, name}, ctx, acc), ctx.aliases}
  end

  defp walk({kind, _meta, [name | _] = args}, ctx, acc) when kind in @scopes and is_atom(name) do
    {scoped(args, {:object, name}, ctx, acc), ctx.aliases}
  end

  defp walk({operation, _meta, [[{:do, body}]]}, ctx, acc) when operation in @operations do
    {walk_scope(body, %{ctx | parent: {:root_block, operation}}, acc), ctx.aliases}
  end

  defp walk({macro, _meta, [name | _] = args}, ctx, acc) when is_atom(macro) and is_atom(name) and name != nil do
    if macro in ctx.macros do
      {field(args, ctx, acc), ctx.aliases}
    else
      {acc, _aliases} = walk_list(args, ctx, acc)
      {acc, ctx.aliases}
    end
  end

  defp walk({_form, _meta, args}, ctx, acc) when is_list(args) do
    {acc, _aliases} = walk_list(args, ctx, acc)
    {acc, ctx.aliases}
  end

  defp walk({left, right}, ctx, acc) do
    {acc, aliases} = walk(left, ctx, acc)
    walk(right, %{ctx | aliases: aliases}, acc)
  end

  defp walk(list, ctx, acc) when is_list(list), do: walk_list(list, ctx, acc)
  defp walk(_ast, ctx, acc), do: {acc, ctx.aliases}

  defp walk_list(list, ctx, acc) do
    Enum.reduce(list, {acc, ctx.aliases}, fn ast, {acc, aliases} -> walk(ast, %{ctx | aliases: aliases}, acc) end)
  end

  defp walk_scope(body, ctx, acc) do
    {acc, _aliases} = walk(body, ctx, acc)
    acc
  end

  defp scoped(args, parent, ctx, acc) do
    args
    |> do_bodies()
    |> Enum.reduce(acc, &walk_scope(&1, %{ctx | parent: parent}, &2))
  end

  defp field([name | rest], ctx, {fields, imports}) when is_atom(name) do
    keywords = Enum.filter(rest, &keyword_list?/1)

    options = for kw <- keywords, {kind, value} <- kw, kind in [:resolve, :config], do: {kind, value}

    statements =
      for body <- do_bodies(rest),
          {kind, _, [value]} <- statements(body),
          kind in [:resolve, :config],
          do: {kind, value}

    id = make_ref()

    entries =
      for {kind, value} <- options ++ statements,
          resolver = resolver(value, ctx.aliases),
          do: %{
            id: id,
            field: name,
            kind: kind,
            parent: ctx.parent,
            resolver: resolver,
            meta: elem(value, 1),
            source_file: ctx.source_file
          }

    {Enum.reverse(entries, fields), imports}
  end

  defp field(_args, _ctx, acc), do: acc

  defp resolver({:&, _, [{:/, _, [{{:., _, [{:__aliases__, _, parts}, function]}, _, []}, arity]}]}, aliases)
       when is_atom(function) and is_integer(arity) do
    if Enum.all?(parts, &is_atom/1) do
      case ModuleName.resolve(parts, aliases) do
        nil -> nil
        module -> {:remote, module, function, arity}
      end
    end
  end

  defp resolver({:&, _, [{:/, _, [{function, _, context}, arity]}]}, _aliases)
       when is_atom(function) and is_atom(context) and is_integer(arity),
       do: :local

  defp resolver({:fn, _, _}, _aliases), do: :inline
  defp resolver(_ast, _aliases), do: nil

  defp do_bodies(args) do
    for kw <- args, keyword_list?(kw), {:do, body} <- kw, do: body
  end

  defp statements({:__block__, _, statements}), do: statements
  defp statements(nil), do: []
  defp statements(statement), do: [statement]

  defp keyword_list?(list), do: is_list(list) and list != [] and Keyword.keyword?(list)
end
