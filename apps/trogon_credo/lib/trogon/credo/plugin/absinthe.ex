defmodule Trogon.Credo.Plugin.Absinthe do
  @moduledoc """
  A Credo plugin that enables the checks under `Trogon.Credo.Check.Absinthe`, which
  enforce the GraphQL Resolver Naming Convention ADR at
  https://github.com/straw-hat-team/adr/blob/main/src/adrs/4615273139/README.md

      %{
        configs: [
          %{
            name: "default",
            plugins: [
              {Trogon.Credo.Plugin.Absinthe, [namespaces: [MyApp.Web.Graphql.Resolver]]}
            ]
          }
        ]
      }

  It enables:

    * `Trogon.Credo.Check.Absinthe.ResolverFunctionName`
    * `Trogon.Credo.Check.Absinthe.ResolverModuleName`
    * `Trogon.Credo.Check.Absinthe.ResolverModule`

  ## Params

    * `field_macros` - forwarded to every check above. A list of macros that declare
      a field, `[:field]` when left out. It accepts project-defined macros that
      expand to `field`.
    * `root_object_suffixes` - forwarded to `Trogon.Credo.Check.Absinthe.ResolverModuleName`.
      Left out, no object is a root because of its name.
    * `config_module_suffixes` - forwarded to `Trogon.Credo.Check.Absinthe.ResolverModuleName`.
      Left out, `config` must be captured from the module of `resolve`.
    * `namespaces` - forwarded to `Trogon.Credo.Check.Absinthe.ResolverModule`. Left out,
      its flat structure rule is inert.
    * `operation_namespaces` - forwarded to `Trogon.Credo.Check.Absinthe.ResolverModule`.
      Left out, `[Query, Mutation, Subscription]` applies.
    * `except` - a list of the checks above to leave disabled.

  ## Baselines

  Each check takes an `allowed_fields` param, a list of `{"parent.field", reason}`
  tuples that skips known violations so the check can be adopted on a baseline. The
  plugin does not forward it, since a baseline belongs to one check. List the check in
  `checks:` yourself with its own entry, which replaces the one the plugin would add:

      checks: %{
        extra: [
          {Trogon.Credo.Check.Absinthe.ResolverModuleName,
           allowed_fields: [
             {"deposit_account.primary_owner", "Rename scheduled with the owners rework."},
             {"query.deposit_account", "Fields of a query block use the block name as parent."}
           ]}
        ]
      }

  Params the plugin would have forwarded, such as `field_macros`, are not carried over
  to a check listed this way, so repeat the ones the check needs.

  A check the project configures in its own `.credo.exs` keeps that entry, params
  and all, instead of the one this plugin adds, so `{Trogon.Credo.Check.Absinthe.ResolverModule,
  false}` disables it as well. The plugin adds its checks after Credo has merged every
  config file, so this holds whether the project writes `checks: %{enabled: [...]}`,
  `checks: %{extra: [...]}`, or a plain list, and whichever config `--config-name`
  selects.
  """

  alias Trogon.Credo.Check.Absinthe.ResolverFunctionName
  alias Trogon.Credo.Check.Absinthe.ResolverModule
  alias Trogon.Credo.Check.Absinthe.ResolverModuleName
  alias Trogon.Credo.PluginSupport

  @doc false
  def init(exec) do
    PluginSupport.enable_checks(exec, __MODULE__, [
      {ResolverFunctionName, PluginSupport.check_params(exec, __MODULE__, [:field_macros])},
      {ResolverModuleName,
       PluginSupport.check_params(exec, __MODULE__, [
         :field_macros,
         :root_object_suffixes,
         :config_module_suffixes
       ])},
      {ResolverModule,
       PluginSupport.check_params(exec, __MODULE__, [:field_macros, :namespaces, :operation_namespaces])}
    ])
  end
end
