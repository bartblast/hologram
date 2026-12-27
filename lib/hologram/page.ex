defmodule Hologram.Page do
  alias Hologram.Commons.KernelUtils
  alias Hologram.Commons.Types, as: T
  alias Hologram.Compiler.AST
  alias Hologram.Component
  alias Hologram.Entity.Validator
  alias Hologram.Page
  alias Hologram.Reflection
  alias Hologram.Router.Helpers, as: RouterHelpers
  alias Hologram.Server

  @doc """
  Handles a client-side action, typically triggered by a user interaction.
  """
  @callback action(atom, map, Component.t()) :: Component.t()

  @doc """
  Handles a server-side command dispatched from the client.
  """
  @callback command(atom, map, Server.t()) :: Server.t()

  @doc """
  Initializes the component and server structs on the server.

  Runs once per request, unless a layout's or component's `init/3` changes the logged-in user.
  Hologram may then render the page again for the new user, which runs it a second time.
  """
  @callback init(%{atom => any}, Component.t(), Server.t()) ::
              {Component.t(), Server.t()} | Component.t() | Server.t()

  @doc """
  Returns a template in the form of an anonymous function that given variable bindings returns a DOM.
  """
  @callback template() :: (map -> list)

  @optional_callbacks [action: 3, command: 3]

  @invalid_type_reason ", because it's of invalid type"

  @param_opt_keys [:default]

  defmacro __using__(_opts) do
    build_using(__CALLER__.file, layout: 1, layout: 2, param: 2, param: 3, route: 1)
  end

  defmacro __before_compile__(env) do
    validate_params!(env.module)

    template_clause = Component.maybe_build_colocated_template_clause(env, Page)

    params_clause =
      quote do
        @doc """
        Returns the list of param definitions for the compiled page.
        """
        @spec __params__() :: list({atom, atom, keyword})
        def __params__, do: Enum.reverse(@__params__)
      end

    state_clause = Component.build_state_clause()

    [template_clause, params_clause, state_clause | Component.Derived.reflection(env)]
  end

  @doc """
  Returns the AST of code that makes the module defined in the given file a page, with the given page
  macros imported.
  """
  @spec build_using(String.t(), keyword(arity)) :: list(AST.t() | nil)
  def build_using(file, macros) do
    template_path = Component.colocated_template_path(file)

    [
      quote do
        @behaviour Page

        use Hologram.Middleware.Builder

        import Hologram.Auth, only: [can?: 3, can?: 4, has_role?: 2, has_role?: 3]
        import Hologram.Entity, only: [included?: 1, server_only?: 1]

        import Hologram.Component,
          only:
            unquote(
              [derived: 3, ready?: 1, ready?: 2, state: 2, state: 3] ++
                Hologram.Component.__helper_imports__()
            )

        import Hologram.Page, only: unquote(macros)
        import Hologram.Router.Helpers, only: [asset_path: 1, page_path: 1, page_path: 2]
        import Hologram.Server, only: unquote(Hologram.Server.__helper_imports__())
        import Hologram.Template, only: [sigil_HOLO: 2, trust_html: 1]

        alias Hologram.Component
        alias Hologram.Component.Action
        alias Hologram.Component.Command
        alias Hologram.Page

        @before_compile Page

        @external_resource unquote(template_path)

        @doc """
        Returns true to indicate that the callee module is a page module (has "use Hologram.Page" or "use Hologram.ErrorPage" directive).

        ## Examples

            iex> __is_hologram_page__()
            true
        """
        @spec __is_hologram_page__() :: boolean
        def __is_hologram_page__, do: true

        @impl Page
        def init(_params, component, server), do: {component, server}

        defoverridable init: 3
      end,
      Component.maybe_register_colocated_template_markup(template_path),
      Page.register_params_accumulator(),
      Component.register_state_accumulator(),
      Component.Derived.register_accumulator()
    ]
  end

  @doc """
  Casts page params to types specified with param/2 macro.
  """
  @spec cast_params(%{(atom | String.t()) => any}, module) :: %{atom => any}
  def cast_params(params, page_module) do
    types =
      page_module.__params__()
      |> Enum.map(fn {name, type, _opts} -> {name, type} end)
      |> Enum.into(%{})

    params
    |> Enum.map(fn {name, value} ->
      name_atom = if is_atom(name), do: name, else: String.to_existing_atom(name)

      unless types[name_atom] do
        raise Hologram.ParamError,
          message:
            ~s/page "#{Reflection.module_name(page_module)}" doesn't expect "#{name_atom}" param/
      end

      {name_atom, cast_param(types[name_atom], value, name_atom, page_module)}
    end)
    |> Enum.into(%{})
  end

  @doc """
  Resolves the raw params of a request - path and query string params, as strings - into the
  page's params: the declared ones cast to their types, with defaults for the missing ones.

  An empty value counts as missing. A declared param that is missing and has no default raises.
  """
  @spec resolve_params(%{String.t() => String.t()}, module) :: %{atom => any}
  def resolve_params(raw_params, page_module) do
    param_defs = page_module.__params__()

    # Only the params the page declares are kept, compared as strings. A URL can carry query params
    # that belong to something else entirely - a tracking tag, a campaign id - which the page never
    # declared and cast_params/2 refuses, and keeping them would turn the request into a 500.
    # Comparing as strings also keeps undeclared names away from String.to_existing_atom/1.
    declared_names = Enum.map(param_defs, fn {name, _type, _opts} -> Atom.to_string(name) end)

    present_params =
      raw_params
      |> Map.take(declared_names)
      |> Enum.reject(fn {_name, value} -> value == "" end)
      |> Map.new()
      |> cast_params(page_module)

    Enum.reduce(param_defs, present_params, fn {name, _type, opts}, acc ->
      cond do
        Map.has_key?(acc, name) ->
          acc

        Keyword.has_key?(opts, :default) ->
          Map.put(acc, name, opts[:default])

        true ->
          raise Hologram.ParamError,
            message: ~s/page "#{Reflection.module_name(page_module)}" expects "#{name}" param/
      end
    end)
  end

  defp cast_param(:atom, value, _name, _page_module) when is_atom(value) do
    value
  end

  defp cast_param(:atom, value, name, page_module) when is_binary(value) do
    String.to_existing_atom(value)
  rescue
    ArgumentError ->
      message =
        cast_error_msg(name, value, :atom, page_module) <>
          ", because it's not an already existing atom"

      reraise Hologram.ParamError, [message: message], __STACKTRACE__
  end

  defp cast_param(:atom, value, name, page_module) do
    raise Hologram.ParamError,
      message: cast_error_msg(name, value, :atom, page_module) <> @invalid_type_reason
  end

  defp cast_param(:float, value, _name, _page_module) when is_float(value) do
    value
  end

  defp cast_param(:float, value, name, page_module) when is_binary(value) do
    case Float.parse(value) do
      {float, ""} ->
        float

      _error_or_remainder ->
        raise Hologram.ParamError, message: cast_error_msg(name, value, :float, page_module)
    end
  end

  defp cast_param(:float, value, name, page_module) do
    raise Hologram.ParamError,
      message: cast_error_msg(name, value, :float, page_module) <> @invalid_type_reason
  end

  # Only the 22-character entity id form passes, the same check an :id attribute makes, so a page
  # never reads an entity by a value no entity id can have.
  defp cast_param(:id, value, name, page_module) when is_binary(value) do
    if Validator.attribute_value_valid?(value, :id) do
      value
    else
      raise Hologram.ParamError, message: cast_error_msg(name, value, :id, page_module)
    end
  end

  defp cast_param(:id, value, name, page_module) do
    raise Hologram.ParamError,
      message: cast_error_msg(name, value, :id, page_module) <> @invalid_type_reason
  end

  defp cast_param(:integer, value, _name, _page_module) when is_integer(value) do
    value
  end

  defp cast_param(:integer, value, name, page_module) when is_binary(value) do
    case Integer.parse(value) do
      {integer, ""} ->
        integer

      _error_or_remainder ->
        raise Hologram.ParamError, message: cast_error_msg(name, value, :integer, page_module)
    end
  end

  defp cast_param(:integer, value, name, page_module) do
    raise Hologram.ParamError,
      message: cast_error_msg(name, value, :integer, page_module) <> @invalid_type_reason
  end

  # A query string is decoded with URI.decode_query/1, which doesn't check UTF-8, so a URL like
  # ?category=%E0%A4 would hand the page a string that isn't valid text.
  defp cast_param(:string, value, name, page_module) when is_binary(value) do
    if String.valid?(value) do
      value
    else
      raise Hologram.ParamError,
        message:
          cast_error_msg(name, value, :string, page_module) <> ", because it's not valid UTF-8"
    end
  end

  defp cast_param(:string, value, name, page_module) do
    raise Hologram.ParamError,
      message: cast_error_msg(name, value, :string, page_module) <> @invalid_type_reason
  end

  # Naming the page is what makes the message actionable: the same param name can be declared on
  # any number of pages, and the value alone doesn't say which route was being served.
  defp cast_error_msg(name, value, type, page_module) do
    ~s/can't cast param "#{name}" with value #{KernelUtils.inspect(value)} to #{type} / <>
      ~s/in page "#{Reflection.module_name(page_module)}"/
  end

  @doc """
  Defines page's layout metadata functions.
  """
  @spec layout(module, keyword) :: Macro.t()
  defmacro layout(module, props \\ []) do
    quote do
      @doc """
      Returns the page's layout module.

      ## Examples

          iex> __layout_module__()
          MyLayout
      """
      @spec __layout_module__() :: module
      def __layout_module__ do
        unquote(module)
      end

      @doc """
      Returns the page's layout props.

      ## Examples

          iex> __layout_props__()
          [a: 1, b: 2]
      """
      @spec __layout_props__() :: keyword
      def __layout_props__ do
        unquote(props)
      end
    end
  end

  @doc """
  Accumulates the given param definition in __params__ module attribute.
  """
  @spec param(atom, atom, T.opts()) :: Macro.t()
  defmacro param(name, type, opts \\ []) do
    validate_param_opts!(opts, name, __CALLER__.module)

    # A page's params are its props: the renderers hand them to init and to the template in the
    # props position, under any state entry of the same name.
    quote do
      param_name = unquote(name)

      Hologram.Component.validate_free_of_state!(param_name, "a param", __MODULE__)

      Module.put_attribute(__MODULE__, :__params__, {param_name, unquote(type), unquote(opts)})
    end
  end

  @doc """
  Returns the AST of code that registers __params__ module attribute.
  """
  @spec register_params_accumulator() :: AST.t()
  def register_params_accumulator do
    quote do
      Module.register_attribute(__MODULE__, :__params__, accumulate: true)
    end
  end

  @doc """
  Defines page's route metadata functions.
  """
  @spec route(String.t()) :: Macro.t()
  defmacro route(path) do
    # Kept for __before_compile__, which checks that no param named in the route has a default. Only
    # a literal route is kept: an expression would run in the module body, where a function the page
    # defines itself isn't callable yet, so such a route skips that check.
    route_attr =
      if is_binary(path) do
        quote do
          @__route__ unquote(path)
        end
      end

    quote do
      unquote(route_attr)

      @doc """
      Returns the page's route.

      ## Examples

          iex> __route__()
          "/my-path"
      """
      @spec __route__() :: String.t()
      def __route__ do
        unquote(path)
      end
    end
  end

  # Options reach the macro as AST, so only literals can be checked here - which is every
  # declaration written out. Options that aren't a literal are an expression, which says what it is
  # only once it runs, so they are checked in __before_compile__ instead, together with the checks
  # that need the evaluated default or the route.
  defp validate_param_opts!(opts, name, module) when is_list(opts) and is_atom(name) do
    Enum.each(opts, &validate_param_opt_entry!(&1, name, module))
  end

  # A literal that isn't a list can't become one at runtime, so it is rejected here.
  defp validate_param_opts!(opts, name, module) when is_atom(name) do
    if Macro.quoted_literal?(opts) do
      raise_param_opts_not_keyword_list!(Macro.to_string(opts), name, module)
    end

    :ok
  end

  defp validate_param_opts!(_opts, _name, _module), do: :ok

  defp validate_param_opt_entry!({key, _value}, name, module) when is_atom(key) do
    if key not in @param_opt_keys do
      raise_invalid_param_opt_key!(key, name, module)
    end

    :ok
  end

  # An entry that is a literal but not a {atom, value} pair can only be a mistake - a string key, a
  # bare atom in a list - so it is rejected rather than stored.
  defp validate_param_opt_entry!(entry, name, module) do
    if Macro.quoted_literal?(entry) do
      raise_invalid_param_opt_entry!(Macro.to_string(entry), name, module)
    end

    :ok
  end

  # Runs on the evaluated opts, so opts given as an expression get the same checks as literal ones.
  # Only a param the route doesn't name comes from the query string, so only it can be missing and
  # take a default. A non-string route is left alone here, the compiler rejects it later.
  defp validate_params!(module) do
    route = Module.get_attribute(module, :__route__)

    route_param_names =
      if is_binary(route), do: RouterHelpers.route_param_names(route), else: []

    module
    |> Module.get_attribute(:__params__)
    |> Enum.reverse()
    |> Enum.each(fn {name, type, opts} ->
      validate_evaluated_param_opts!(opts, name, module)

      case List.keyfind(opts, :default, 0) do
        {:default, default} ->
          validate_param_default_not_in_route!(name, route, route_param_names, module)
          validate_param_default_type!(default, type, name, module)

        nil ->
          :ok
      end
    end)
  end

  defp validate_evaluated_param_opts!(opts, name, module) when is_list(opts) do
    Enum.each(opts, fn
      {key, _value} when is_atom(key) ->
        if key not in @param_opt_keys do
          raise_invalid_param_opt_key!(key, name, module)
        end

      entry ->
        raise_invalid_param_opt_entry!(inspect(entry), name, module)
    end)
  end

  defp validate_evaluated_param_opts!(opts, name, module) do
    raise_param_opts_not_keyword_list!(inspect(opts), name, module)
  end

  defp validate_param_default_not_in_route!(name, route, route_param_names, module) do
    if name in route_param_names do
      raise Hologram.CompileError,
        message:
          ~s/param "#{name}" in #{inspect(module)} is named in the route "#{route}", / <>
            "so it can't have a default"
    end

    :ok
  end

  # A default is used as it is, without being cast, so it has to be of the param's type already. nil
  # fits every type, for a param that is optional with no value. An unknown type isn't checked here.
  defp validate_param_default_type!(default, type, name, module) do
    if not param_default_fits_type?(default, type) do
      raise Hologram.CompileError,
        message:
          ~s/the default #{inspect(default)} for param "#{name}" in #{inspect(module)} / <>
            "isn't of type #{inspect(type)}"
    end

    :ok
  end

  defp param_default_fits_type?(nil, _type), do: true
  defp param_default_fits_type?(default, :atom), do: is_atom(default)
  defp param_default_fits_type?(default, :float), do: is_float(default)

  defp param_default_fits_type?(default, :id),
    do: is_binary(default) and Validator.attribute_value_valid?(default, :id)

  defp param_default_fits_type?(default, :integer), do: is_integer(default)

  defp param_default_fits_type?(default, :string),
    do: is_binary(default) and String.valid?(default)

  defp param_default_fits_type?(_default, _type), do: true

  defp raise_invalid_param_opt_entry!(entry_str, name, module) do
    raise Hologram.CompileError,
      message:
        ~s/invalid option #{entry_str} for param "#{name}" in #{inspect(module)}, / <>
          "options must be given as a keyword list"
  end

  defp raise_invalid_param_opt_key!(key, name, module) do
    raise Hologram.CompileError,
      message:
        ~s/invalid option #{inspect(key)} for param "#{name}" in #{inspect(module)}, / <>
          "expected one of: " <> Enum.map_join(@param_opt_keys, ", ", &inspect/1)
  end

  defp raise_param_opts_not_keyword_list!(opts_str, name, module) do
    raise Hologram.CompileError,
      message:
        ~s/the options for param "#{name}" in #{inspect(module)} must be a keyword list, got: / <>
          opts_str
  end
end
