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
  #   * `:decls` - one entry per field declaration, whatever its handler is, such
  #     as `resolve dataloader(Ledger)` or none at all.
  #   * `:imports` - one map per `import_fields`, with the `:parent` it is written
  #     in, the object `:name` it imports and the `:filter` of its `only:` and
  #     `except:` options.
  #   * `:schemas` and `:type_imports` - the modules that `use Absinthe.Schema` and
  #     the `{module, imported module}` pairs of each `import_types`.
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
    ctx = %{parent: nil, aliases: %{}, macros: field_macros, source_file: source_file, module: nil}
    acc = %{fields: [], decls: [], imports: [], schemas: [], type_imports: []}
    {acc, _aliases} = source_file |> SourceFile.ast() |> walk(ctx, acc)

    Map.new(acc, fn {key, value} -> {key, Enum.reverse(value)} end)
  end

  # Which fields of each object a root exposes, as a map from object name to a
  # filter, computed from every `import_fields` transitively. An `import_fields`
  # inside a regular object only exposes what that object itself exposes, since
  # the object keeps its own parent when used elsewhere. A filter is `:all`,
  # `{:only, fields}` or `{:except, fields}`.
  #
  # The result holds one such map per schema, built from the imports of the
  # modules the schema reaches through `import_types`, and a global one built
  # from every import, for the objects of a module that no schema reaches.
  def exposures(analyses, suffixes) do
    imports = Enum.flat_map(analyses, & &1.imports)
    type_imports = Enum.flat_map(analyses, & &1.type_imports)

    schemas =
      for schema <- analyses |> Enum.flat_map(& &1.schemas) |> Enum.uniq() do
        members = grow(MapSet.new([schema]), type_imports)
        {members, exposure(Enum.filter(imports, &(&1.module in members)), suffixes)}
      end

    %{global: exposure(imports, suffixes), schemas: schemas}
  end

  defp grow(members, type_imports) do
    grown = for {from, to} <- type_imports, from in members, into: members, do: to

    if MapSet.size(grown) == MapSet.size(members), do: members, else: grow(grown, type_imports)
  end

  defp exposure(imports, suffixes), do: exposure(imports, suffixes, %{})

  defp exposure(imports, suffixes, exposed) do
    grown =
      Enum.reduce(imports, exposed, fn import, exposed ->
        case source_filter(import.parent, exposed, suffixes) do
          nil ->
            exposed

          source ->
            Map.update(exposed, import.name, inter(source, import.filter), &union(&1, inter(source, import.filter)))
        end
      end)

    if grown == exposed, do: exposed, else: exposure(imports, suffixes, grown)
  end

  defp source_filter({:root_block, _operation}, _exposed, _suffixes), do: :all
  defp source_filter(nil, _exposed, _suffixes), do: nil

  defp source_filter({:object, name}, exposed, suffixes) do
    if root_name?(name, suffixes), do: :all, else: Map.get(exposed, name)
  end

  defp inter(:all, filter), do: filter
  defp inter(filter, :all), do: filter
  defp inter({:only, a}, {:only, b}), do: {:only, MapSet.intersection(a, b)}
  defp inter({:only, a}, {:except, b}), do: {:only, MapSet.difference(a, b)}
  defp inter({:except, a}, {:only, b}), do: {:only, MapSet.difference(b, a)}
  defp inter({:except, a}, {:except, b}), do: {:except, MapSet.union(a, b)}

  defp union(:all, _filter), do: :all
  defp union(_filter, :all), do: :all
  defp union({:only, a}, {:only, b}), do: {:only, MapSet.union(a, b)}
  defp union({:only, a}, {:except, b}), do: {:except, MapSet.difference(b, a)}
  defp union({:except, a}, {:only, b}), do: {:except, MapSet.difference(a, b)}
  defp union({:except, a}, {:except, b}), do: {:except, MapSet.intersection(a, b)}

  defp exposed?(nil, _field), do: false
  defp exposed?(:all, _field), do: true
  defp exposed?({:only, fields}, field), do: field in fields
  defp exposed?({:except, fields}, field), do: field not in fields

  defp root_name?(name, suffixes) do
    name in @operations or Enum.any?(suffixes, &String.ends_with?(Atom.to_string(name), &1))
  end

  # Whether a field is a root field: declared in a root block, in an object named
  # as a root, or exposed to a root through `import_fields`. The imports of the
  # schemas that reach the module of the field decide, and every import decides
  # when no schema does.
  def root_field?(%{parent: {:root_block, _operation}}, _exposures, _suffixes), do: true
  def root_field?(%{parent: nil}, _exposures, _suffixes), do: false

  def root_field?(%{parent: {:object, name}, field: field, module: module}, exposures, suffixes) do
    root_name?(name, suffixes) or
      Enum.any?(exposure_maps(module, exposures), &exposed?(Map.get(&1, name), field))
  end

  defp exposure_maps(module, %{global: global, schemas: schemas}) do
    case for {members, exposed} <- schemas, module in members, do: exposed do
      [] -> [global]
      scoped -> scoped
    end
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

  defp push(acc, key, value), do: Map.update!(acc, key, &[value | &1])

  defp walk({:quote, _meta, _args}, ctx, acc), do: {acc, ctx.aliases}

  defp walk({:alias, _meta, args} = ast, ctx, acc) when is_list(args) do
    {acc, add_aliases(ctx.aliases, ast)}
  end

  defp walk({:defmodule, _meta, [{:__aliases__, _, parts}, [{:do, body}]]}, ctx, acc) do
    name = ModuleName.full(parts)
    module = if ctx.module, do: ctx.module <> "." <> name, else: name

    {walk_scope(body, %{ctx | module: module}, acc), ctx.aliases}
  end

  defp walk({:use, _meta, [{:__aliases__, _, [:Absinthe, :Schema]} | _]}, %{module: module} = ctx, acc)
       when is_binary(module) do
    {push(acc, :schemas, module), ctx.aliases}
  end

  defp walk({:import_types, _meta, [{:__aliases__, _, parts} | _]}, %{module: module} = ctx, acc)
       when is_binary(module) do
    case ModuleName.resolve(parts, ctx.aliases) do
      nil -> {acc, ctx.aliases}
      target -> {push(acc, :type_imports, {module, target}), ctx.aliases}
    end
  end

  defp walk({:import_fields, _meta, [name | rest]}, ctx, acc) when is_atom(name) do
    import = %{parent: ctx.parent, name: name, filter: import_filter(rest), module: ctx.module}
    {push(acc, :imports, import), ctx.aliases}
  end

  defp walk({:connection, meta, [{macro, _, field_args} | rest]}, ctx, acc)
       when is_atom(macro) and is_list(field_args) do
    if macro in ctx.macros do
      {field(field_args ++ rest, meta, ctx, acc), ctx.aliases}
    else
      {acc, _aliases} = walk_list([{macro, [], field_args} | rest], ctx, acc)
      {acc, ctx.aliases}
    end
  end

  defp walk({:extend, _meta, [{kind, _, [name | _]} | _] = args}, ctx, acc)
       when kind in @scopes and is_atom(name) do
    {scoped(args, {:object, name}, ctx, acc), ctx.aliases}
  end

  defp walk({:node, _meta, [{kind, _, [name | _] = args}]}, ctx, acc) when kind in @scopes and is_atom(name) do
    {scoped(args, {:object, name}, ctx, acc), ctx.aliases}
  end

  defp walk({kind, _meta, [name | _] = args}, ctx, acc) when kind in @scopes and is_atom(name) do
    {scoped(args, {:object, name}, ctx, acc), ctx.aliases}
  end

  defp walk({operation, _meta, [[{:do, body}]]}, ctx, acc) when operation in @operations do
    {walk_scope(body, %{ctx | parent: {:root_block, operation}}, acc), ctx.aliases}
  end

  defp walk({operation, _meta, [attributes, [{:do, body}]]}, ctx, acc)
       when operation in @operations and is_list(attributes) do
    {walk_scope(body, %{ctx | parent: {:root_block, operation}}, acc), ctx.aliases}
  end

  defp walk({macro, meta, [name | _] = args}, ctx, acc) when is_atom(macro) and is_atom(name) and name != nil do
    if macro in ctx.macros do
      {field(args, meta, ctx, acc), ctx.aliases}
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

  # The aliases after an `alias`, with its targets resolved through the aliases
  # in scope, since `alias R.Query, as: Q` after `alias MyApp.Banking.Resolver, as: R`
  # means `MyApp.Banking.Resolver.Query`.
  defp add_aliases(aliases, ast) do
    absolute? = absolute?(ast)

    ast
    |> ModuleName.alias_bindings()
    |> Enum.reduce(aliases, fn {name, target}, aliases ->
      target = if absolute?, do: target, else: resolve_target(target, aliases)
      Map.put(aliases, name, target)
    end)
  end

  # A target written with an explicit `Elixir.` prefix bypasses the aliases in
  # scope, which `ModuleName.alias_bindings/1` no longer shows once it strips it.
  defp absolute?({:alias, _, [{:__aliases__, _, [Elixir | _]} | _]}), do: true
  defp absolute?({:alias, _, [{{:., _, [{:__aliases__, _, [Elixir | _]}, :{}]}, _, _} | _]}), do: true
  defp absolute?(_ast), do: false

  defp resolve_target(target, aliases) do
    [head | rest] = String.split(target, ".")

    case Map.fetch(aliases, head) do
      {:ok, :ambiguous} -> :ambiguous
      {:ok, resolved} -> Enum.join([resolved | rest], ".")
      :error -> target
    end
  end

  # The `only:` and `except:` options of an `import_fields` as a filter on the
  # imported fields. An option that is not a literal list of names is ignored.
  defp import_filter(rest) do
    options = Enum.find(rest, [], &keyword_list?/1)

    [only: Keyword.get(options, :only), except: Keyword.get(options, :except)]
    |> Enum.flat_map(&literal_filter/1)
    |> Enum.reduce(:all, &inter/2)
  end

  defp literal_filter({kind, names}) when is_list(names) do
    if Enum.all?(names, &is_atom/1), do: [{kind, MapSet.new(names)}], else: []
  end

  defp literal_filter(_option), do: []

  defp field([name | rest], meta, ctx, acc) when is_atom(name) do
    keywords = Enum.filter(rest, &keyword_list?/1)

    options = for kw <- keywords, {kind, value} <- kw, kind in [:resolve, :config], do: {kind, value, ctx.aliases}

    statements =
      rest
      |> do_bodies()
      |> Enum.flat_map(&statements/1)
      |> Enum.reduce({ctx.aliases, []}, &block_statement/2)
      |> elem(1)
      |> Enum.reverse()

    id = make_ref()

    entries =
      for {kind, value, aliases} <- options ++ statements,
          resolver = resolver(value, aliases),
          do: %{
            id: id,
            field: name,
            kind: kind,
            parent: ctx.parent,
            resolver: resolver,
            meta: elem(value, 1),
            source_file: ctx.source_file,
            module: ctx.module
          }

    decl = %{
      id: id,
      field: name,
      parent: ctx.parent,
      meta: meta,
      source_file: ctx.source_file,
      module: ctx.module
    }

    acc = push(acc, :decls, decl)
    Enum.reduce(entries, acc, &push(&2, :fields, &1))
  end

  defp field(_args, _meta, _ctx, acc), do: acc

  # An `alias` in a field block applies, in order, to the `resolve` and `config`
  # after it in that block, and to nothing outside of it.
  defp block_statement({:alias, _, args} = ast, {aliases, found}) when is_list(args),
    do: {add_aliases(aliases, ast), found}

  defp block_statement({kind, _, [value]}, {aliases, found}) when kind in [:resolve, :config],
    do: {aliases, [{kind, value, aliases} | found]}

  defp block_statement(_statement, state), do: state

  defp resolver({:&, _, [{:/, _, [{{:., _, [{:__MODULE__, _, context}, function]}, _, []}, arity]}]}, _aliases)
       when is_atom(context) and is_atom(function) and is_integer(arity),
       do: :local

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

  defp resolver({:&, _, [body]}, _aliases), do: if(placeholder?(body), do: :inline)
  defp resolver({:fn, _, _}, _aliases), do: :inline
  defp resolver(_ast, _aliases), do: nil

  # A capture such as `&{:ok, {&1, &2, &3}}` is an anonymous function.
  defp placeholder?(body) do
    {_ast, found?} = Macro.prewalk(body, false, &placeholder/2)
    found?
  end

  defp placeholder({:&, _, [position]} = ast, _found) when is_integer(position), do: {ast, true}
  defp placeholder(ast, found), do: {ast, found}

  defp do_bodies(args) do
    for kw <- args, keyword_list?(kw), {:do, body} <- kw, do: body
  end

  defp statements({:__block__, _, statements}), do: statements
  defp statements(nil), do: []
  defp statements(statement), do: [statement]

  defp keyword_list?(list), do: is_list(list) and list != [] and Keyword.keyword?(list)
end
