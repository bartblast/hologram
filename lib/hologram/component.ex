defmodule Hologram.Component do
  alias Hologram.Commons.MapUtils
  alias Hologram.Commons.Types, as: T
  alias Hologram.Compiler.AST
  alias Hologram.Component
  alias Hologram.Component.Derived
  alias Hologram.Component.Metadata
  alias Hologram.Component.ReadyCheck
  alias Hologram.Realtime.Channel
  alias Hologram.Realtime.RemovalNotes
  alias Hologram.Server
  alias Hologram.Server.Broadcast

  defstruct derived: %{},
            emitted_context: %{},
            next_action: nil,
            next_command: nil,
            next_page: nil,
            props: %{},
            state: %{},
            __meta__: %Metadata{}

  defmodule Action do
    defstruct delay: 0, name: nil, params: %{}, target: nil

    @type t :: %__MODULE__{
            delay: non_neg_integer,
            name: atom(),
            params: %{atom => any},
            target: String.t() | nil
          }
  end

  defmodule Command do
    defstruct name: nil, params: %{}, target: nil

    @type t :: %__MODULE__{name: atom(), params: %{atom => any}, target: String.t() | nil}
  end

  @type t :: %__MODULE__{
          derived: %{atom => any},
          emitted_context: %{atom => any} | %{{module, atom} => any},
          next_action: Action.t() | nil,
          next_command: Command.t() | nil,
          next_page: module | {module, keyword},
          props: %{atom => any},
          state: %{atom => any},
          __meta__: Metadata.t()
        }

  @doc """
  Handles a client-side action, typically triggered by a user interaction.
  """
  @callback action(atom, %{atom => any}, Component.t()) :: Component.t()

  @doc """
  Handles a server-side command dispatched from the client.
  """
  @callback command(atom, %{atom => any}, Server.t()) :: Server.t()

  @doc """
  Initializes the component struct on the client.
  """
  @callback init(%{atom => any}, Component.t()) :: Component.t()

  @doc """
  Initializes the component and server structs on the server.

  Don't change the logged-in user here, do it in the page's middleware or in a command. Otherwise
  Hologram logs a warning and may render the page again, which runs every `init/3` so far twice.
  """
  @callback init(%{atom => any}, Component.t(), Server.t()) ::
              {Component.t(), Server.t()} | Component.t() | Server.t()

  @doc """
  Returns a template in the form of an anonymous function that given variable bindings returns a DOM.
  """
  @callback template() :: (map -> list)

  @optional_callbacks [action: 3, command: 3]

  @prop_opt_keys [:default, :from_context, :required, :values]

  @state_opt_keys [:default]

  @doc false
  @spec __helper_imports__() :: keyword
  def __helper_imports__ do
    [
      delete_subscription: 2,
      put_action: 2,
      put_action: 3,
      put_broadcast: 3,
      put_broadcast: 4,
      put_broadcast_except: 4,
      put_broadcast_except: 5,
      put_command: 2,
      put_command: 3,
      put_context: 3,
      put_page: 2,
      put_page: 3,
      put_state: 2,
      put_state: 3,
      put_subscription: 2
    ]
  end

  defmacro __using__(_opts) do
    template_path = colocated_template_path(__CALLER__.file)

    [
      quote do
        @behaviour Component

        use Hologram.Middleware.Builder

        import Hologram.Auth, only: [can?: 3, can?: 4, has_role?: 2, has_role?: 3]
        import Hologram.Entity, only: [included?: 1, server_only?: 1]

        import Hologram.Component,
          only:
            unquote(
              [derived: 3, prop: 2, prop: 3, ready?: 1, ready?: 2, state: 2, state: 3] ++
                __helper_imports__()
            )

        import Hologram.Router.Helpers, only: [asset_path: 1, page_path: 1, page_path: 2]
        import Hologram.Server, only: unquote(Hologram.Server.__helper_imports__())
        import Hologram.Template, only: [sigil_HOLO: 2, trust_html: 1]

        alias Hologram.Component
        alias Hologram.Component.Action
        alias Hologram.Component.Command

        @before_compile Component

        @external_resource unquote(template_path)

        @doc """
        Returns true to indicate that the callee module is a component module (has "use Hologram.Component" directive).

        ## Examples

            iex> __is_hologram_component__()
            true
        """
        @spec __is_hologram_component__() :: boolean
        def __is_hologram_component__, do: true

        @impl Component
        def init(_props, component), do: component

        @impl Component
        def init(_props, component, server), do: {component, server}

        defoverridable init: 2, init: 3
      end,
      maybe_register_colocated_template_markup(template_path),
      Derived.register_accumulator(),
      register_props_accumulator(),
      register_state_accumulator()
    ]
  end

  defmacro __before_compile__(env) do
    template_clause = maybe_build_colocated_template_clause(env, Component)

    props_clause =
      quote do
        @doc """
        Returns the list of property definitions for the compiled component.
        """
        @spec __props__() :: list({atom, atom, keyword})
        def __props__, do: Enum.reverse(@__props__)
      end

    state_clause = build_state_clause()

    Enum.concat([[template_clause, props_clause, state_clause], Derived.reflection(env)])
  end

  @doc """
  Returns the AST of the __state__/0 function.
  """
  @spec build_state_clause() :: AST.t()
  def build_state_clause do
    quote do
      @doc """
      Returns the list of state definitions for the compiled component or page.
      """
      @spec __state__() :: list({atom, atom, keyword})
      def __state__, do: Enum.reverse(@__state__)
    end
  end

  @doc """
  Resolves the colocated template path for the given component module given its file path.
  """
  @spec colocated_template_path(String.t()) :: String.t()
  def colocated_template_path(templatable_path) do
    Path.rootname(templatable_path) <> ".holo"
  end

  @doc """
  Removes the subscription on `channel` for the current handler's component.

  The subscription is scoped to the component whose handler is running - the
  page in a page handler, the layout in a layout handler, or the component in a
  component handler. Takes effect after the handler returns successfully. If the
  handler raises, it is discarded along with the rest of the changes. It is also
  discarded when middleware or a page's `init/3` ends a page request with a
  status, since the requested page never opens, also when an error page is shown
  in its place.

  Idempotent: removing a channel that is not subscribed is a no-op.
  """
  # Removes the {channel, server.cid} key from server.subscriptions and records
  # it as :delete in __meta__.subscription_ops; the framework drains
  # subscription_ops after a successful handler return to drive the
  # SubscriptionRegistry. The :delete op is recorded even when the key is absent
  # so the deletion still flushes to the registry. cid comes from server.cid,
  # set by the framework at handler entry ("page" / "layout" / component cid).
  @spec delete_subscription(Server.t(), atom | tuple) :: Server.t()
  def delete_subscription(server, channel) do
    Channel.validate!(channel)

    key = {channel, server.cid}

    new_subscriptions = List.delete(server.subscriptions, key)

    new_subscription_ops = Map.put(server.__meta__.subscription_ops, key, :delete)
    new_own_removals = Map.delete(server.__meta__.own_subscription_removals, key)

    new_meta = %{
      server.__meta__
      | own_subscription_removals: new_own_removals,
        subscription_ops: new_subscription_ops
    }

    %{server | subscriptions: new_subscriptions, __meta__: new_meta}
  end

  @doc """
  Builds the template clause for colocated template if markup is registered in module attribute.
  Returns nil if no colocated template is found.
  """
  @spec maybe_build_colocated_template_clause(Macro.Env.t(), module) :: AST.t()
  def maybe_build_colocated_template_clause(env, behaviour) do
    markup = Module.get_attribute(env.module, :__colocated_template_markup__)

    if markup do
      path =
        env.file
        |> colocated_template_path()
        |> Path.relative_to_cwd()

      quote do
        @impl unquote(behaviour)
        def template do
          Hologram.Template.__colocated_template__(unquote(markup), unquote(path))
        end
      end
    end
  end

  @doc """
  Registers colocated template markup in a module attribute if the template file exists.
  Returns nil if the template file doesn't exist.
  """
  @spec maybe_register_colocated_template_markup(String.t()) :: AST.t() | nil
  def maybe_register_colocated_template_markup(template_path) do
    if File.exists?(template_path) do
      markup = File.read!(template_path)

      quote do
        @__colocated_template_markup__ unquote(markup)
      end
    end
  end

  @doc """
  Accumulates the given property definition in __props__ module attribute.
  """
  @spec prop(atom, atom, T.opts()) :: Macro.t()
  defmacro prop(name, type, opts \\ []) do
    validate_prop_opts!(opts, name, __CALLER__.module)

    quote do
      prop_name = unquote(name)

      Hologram.Component.validate_free_of_state!(prop_name, "a prop", __MODULE__)

      Module.put_attribute(__MODULE__, :__props__, {prop_name, unquote(type), unquote(opts)})
    end
  end

  @doc """
  Declares a derived field: a value computed from the component's other fields, read-only, and
  computed again when what it reads changes. A page declares them too, from its params.

  The definition is a function whose arguments name what it reads - props (params on a page), state
  entries and other derived fields - and whose body reads only them. The body is any Elixir, and
  inside a query a bare name is the queried row's and `^name` pins an argument:

      derived :open_tasks, [Task], fn project_id, only_mine ->
        query = filter(Task, project_id == ^project_id)

        if only_mine, do: filter(query, mine == true), else: query
      end

      derived :summary, :string, fn open_tasks -> "\#{length(open_tasks)} open" end

  A capture of a zero-arity function stands for the function calling it, `&tags_query/0` for
  `fn -> tags_query() end`.

  The template reads a derived field like any other value, `{@summary}`, and a handler reads it as
  `component.derived.summary`.
  """
  @spec derived(atom, any, Macro.t()) :: Macro.t()
  defmacro derived(name, type, definition) do
    Derived.declaration(name, type, definition, __CALLER__)
  end

  @doc """
  In a template, returns whether the given derived field shows the answer to its current query, as
  `ready?(:products)`, or whether the given prop rests only on such fields. In an action, use
  `ready?/2`.

  A derived field whose query reads a lazy entity type (`sync_mode: :lazy`) shows its last answer
  until the browser has the answer to its current query, and an empty one when it has none to
  show: `[]` for a set of rows, nil for one row or a count. Any other field is always ready, and so
  is every field while the server renders. A field computed from a field or a prop that isn't ready
  isn't ready either.

  A prop isn't ready when the expression that sets it in the parent's template reads a field or a
  prop that isn't ready, directly or as the variable of a `{%for}` over it, so being ready or not
  goes with a value through any number of components:

      <ProductList products={@products} />

  In ProductList, `ready?(:products)` is the parent's `ready?(:products)`. A layout gets the page's
  derived fields as props the same way. A value that an action or `init` copied into state or
  context is always ready.

  The build warns about a field that is always ready, as far as its declared type tells.

      {%if ready?(:products) and @products == []}
        <p>No results</p>
      {/if}
  """
  @spec ready?(atom) :: Macro.t()
  defmacro ready?(name) do
    # A template is a function of its vars, which hold what the renderer says isn't ready.
    if Macro.Env.has_var?(__CALLER__, {:vars, nil}) do
      ReadyCheck.record(name, __CALLER__)

      quote do
        vars
        |> var!()
        |> Hologram.Component.ready_in_vars?(unquote(name))
      end
    else
      raise Hologram.CompileError,
        message:
          "ready?/1 reads the vars of a template, so it can only be called in a template - " <>
            "in an action, call ready?(component, #{Macro.to_string(name)})",
        file: __CALLER__.file,
        line: __CALLER__.line
    end
  end

  @doc """
  Returns whether the given derived field or prop of the given component struct is ready, as
  `ready?(component, :products)` in an action. See `ready?/1`.
  """
  @spec ready?(Component.t(), atom) :: boolean
  def ready?(%Component{} = component, name) when is_atom(name) do
    # The client renderer puts the names of the props and fields that aren't ready here. The server
    # answers every query in full, so it never puts any.
    not Map.has_key?(component.__meta__.unready, name)
  end

  @doc false
  @spec ready_in_vars?(map, atom) :: boolean
  def ready_in_vars?(vars, name) when is_map(vars) and is_atom(name) do
    # The client renderer puts the names ready?/2 reads from the struct under this key in the vars a
    # template gets, only when there are any.
    not (vars
         |> Map.get(:__hologram_unready__, %{})
         |> Map.has_key?(name))
  end

  @doc """
  Puts the given action spec to the component or server struct's next_action field.
  The client runs the next action after the specified delay (in milliseconds, defaults to 0).
  With no delay it runs right after the current action, before the browser paints, so two components a chain updates are never shown out of step.
  The browser paints once such a chain ends, or earlier while one of its actions awaits a task.
  An action still waiting out its delay is dropped when the page it was scheduled on is left, so it never runs against the page navigated to.
  """
  @spec put_action(Component.t() | Server.t(), atom | keyword) :: Component.t() | Server.t()
  def put_action(struct, name_or_spec)

  def put_action(struct, name) when is_atom(name) do
    %{struct | next_action: %Action{name: name}}
  end

  def put_action(struct, spec) when is_list(spec) do
    name = spec[:name]
    params = Map.new(spec[:params] || [])
    target = spec[:target]
    delay = spec[:delay] || 0

    %{struct | next_action: %Action{name: name, params: params, target: target, delay: delay}}
  end

  @doc """
  Puts the given action spec to the component or server struct's next_action field.
  The client runs the next action right after the current action, before the browser paints, so two components a chain updates are never shown out of step.
  The browser paints once such a chain ends, or earlier while one of its actions awaits a task.
  """
  @spec put_action(Component.t() | Server.t(), atom, keyword | map) :: Component.t() | Server.t()
  def put_action(struct, name, params) do
    %{struct | next_action: %Action{name: name, params: Map.new(params)}}
  end

  @doc """
  Queues an action broadcast to subscribers of `channel`.

  Sent after the handler returns successfully, also when middleware or a page's
  `init/3` ends the request with a status. If the handler raises, it is discarded
  along with the rest of the changes. When an error page is shown for that status,
  it is sent once the error page has rendered, and discarded if the error page
  raises. Delivered to every cid that subscribed to the channel via
  `put_subscription` on each receiving connection.
  """
  # Appended to server.broadcasts; the framework flushes the queue after a
  # successful handler return, or once middleware or a page's init/3 ended the
  # request (with an error page shown for it, once that page has rendered).
  @spec put_broadcast(Server.t(), atom | tuple, atom) :: Server.t()
  def put_broadcast(server, channel, action_name) when is_atom(action_name) do
    append_broadcast(server, channel, action_name, %{})
  end

  @doc """
  Queues an action broadcast to subscribers of `channel` with the given params.
  See `put_broadcast/3` for delivery semantics.
  """
  @spec put_broadcast(Server.t(), atom | tuple, atom, keyword | map) :: Server.t()
  def put_broadcast(server, channel, action_name, params) when is_atom(action_name) do
    append_broadcast(server, channel, action_name, params)
  end

  @doc """
  Queues an action broadcast that excludes one or more identities from delivery.

  Like `put_broadcast/3` but takes an `except` argument naming identities
  (`{:instance, id}`, `{:session, id}`, `{:user, id}`) that should not receive
  the broadcast. `except` accepts either a single identity tuple or a list of
  identity tuples.
  """
  @spec put_broadcast_except(
          Server.t(),
          Broadcast.identity() | [Broadcast.identity()],
          atom | tuple,
          atom
        ) :: Server.t()
  def put_broadcast_except(server, except, channel, action_name) when is_atom(action_name) do
    append_broadcast(server, channel, action_name, %{}, except)
  end

  @doc """
  Like `put_broadcast_except/4` but with explicit params.
  """
  @spec put_broadcast_except(
          Server.t(),
          Broadcast.identity() | [Broadcast.identity()],
          atom | tuple,
          atom,
          keyword | map
        ) :: Server.t()
  def put_broadcast_except(server, except, channel, action_name, params)
      when is_atom(action_name) do
    append_broadcast(server, channel, action_name, params, except)
  end

  @doc """
  Puts the given command spec to the component's next_command field.
  Next command will be sent asynchronously to the server.
  When put in `init/2` or `init/3`, it's sent once the component is live in the browser.
  The action the command's reply puts is dropped when the page the command was sent from is left before the reply arrives, so it never runs against the page navigated to; the command itself still runs on the server.
  """
  @spec put_command(Component.t(), atom | keyword) :: Component.t()
  def put_command(component, name_or_spec)

  def put_command(%Component{} = component, name) when is_atom(name) do
    %{component | next_command: %Command{name: name}}
  end

  def put_command(%Component{} = component, spec) when is_list(spec) do
    name = spec[:name]
    params = Map.new(spec[:params] || [])
    target = spec[:target]

    %{component | next_command: %Command{name: name, params: params, target: target}}
  end

  @doc """
  Puts the given command spec to the component's next_command field.
  Next command will be sent asynchronously to the server.
  When put in `init/2` or `init/3`, it's sent once the component is live in the browser.
  The action the command's reply puts is dropped when the page the command was sent from is left before the reply arrives, so it never runs against the page navigated to; the command itself still runs on the server.
  """
  @spec put_command(Component.t(), atom, keyword | map) :: Component.t()
  def put_command(%Component{} = component, name, params) do
    %{component | next_command: %Command{name: name, params: Map.new(params)}}
  end

  @doc """
  Puts the given key-value pair to the component's emitted_context field.
  Context emitted by a component is available to all of its child nodes.
  """
  @spec put_context(Component.t(), any, any) :: Component.t()
  def put_context(%{emitted_context: context} = component, key, value) do
    %{component | emitted_context: Map.put(context, key, value)}
  end

  @doc """
  Puts the given page module to the component's next_page field.
  The client will navigate to this page asynchronously after the current action finished executing.
  When put in `init/2`, the client navigates once the component is live in the browser.
  Raises `Hologram.MisuseError` when put in `init/3` of a page, layout or component. To open another page instead, use `put_redirect` in the page's `init/3` or in middleware. To show the page first, put an action that calls `put_page`.
  """
  @spec put_page(Component.t(), module) :: Component.t()
  def put_page(component, page_module)

  def put_page(%Server{}, _page_module), do: raise_put_page_on_server!()

  def put_page(component, page_module) do
    %{component | next_page: page_module}
  end

  @doc """
  Puts the given page module and params to the component's next_page field (as a tuple).
  The client will navigate to this page asynchronously after the current action finished executing.
  When put in `init/2`, the client navigates once the component is live in the browser.
  Raises `Hologram.MisuseError` when put in `init/3` of a page, layout or component. To open another page instead, use `put_redirect` in the page's `init/3` or in middleware. To show the page first, put an action that calls `put_page`.
  """
  @spec put_page(Component.t(), module, keyword) :: Component.t()
  def put_page(component, page_module, params)

  def put_page(%Server{}, _page_module, _params), do: raise_put_page_on_server!()

  def put_page(component, page_module, params) do
    %{component | next_page: {page_module, params}}
  end

  @doc """
  Puts the given key-value entries to the component state.
  """
  @spec put_state(Component.t(), keyword | map) :: Component.t()
  def put_state(component, entries)

  def put_state(component, entries) when is_list(entries) do
    # Not Enum.into/2, which would add its code and the Collectable code to the pages.
    put_state(component, :maps.from_list(entries))
  end

  def put_state(%{state: state} = component, entries) when is_map(entries) do
    %{component | state: Map.merge(state, entries)}
  end

  @doc """
  If the second arg is a list of keys representing a component state path
  it puts the value in the nested component state path,
  otherwise it puts the given key-value pair to the component state.
  """
  @spec put_state(Component.t(), atom | list(atom), any) :: Component.t()

  def put_state(component, keys, value) when is_list(keys) do
    %{component | state: MapUtils.put_nested(component.state, keys, value)}
  end

  def put_state(%{state: state} = component, key, value) do
    %{component | state: Map.put(state, key, value)}
  end

  @doc """
  Subscribes the current handler's component to `channel`.

  The subscription is scoped to the component whose handler is running - the
  page in a page handler, the layout in a layout handler, or the component in a
  component handler. Once subscribed, the component receives actions broadcast
  on the channel. Takes effect after the handler returns successfully. If the
  handler raises, it is discarded along with the rest of the changes. It is also
  discarded when middleware or a page's `init/3` ends a page request with a
  status, since the requested page never opens, also when an error page is shown
  in its place.

  Idempotent: subscribing to the same channel twice does not duplicate it.
  """
  # Appends the {channel, server.cid} key to server.subscriptions and records it
  # as :put in __meta__.subscription_ops; the framework drains subscription_ops
  # after a successful handler return to drive the SubscriptionRegistry. cid
  # comes from server.cid, set by the framework at handler entry ("page" /
  # "layout" / component cid).
  #
  # A removal the handler made itself with Hologram.Realtime before it subscribes
  # doesn't count against the subscription, so its own removals are recorded for
  # the key (see put_own_removals/2).
  @spec put_subscription(Server.t(), atom | tuple) :: Server.t()
  def put_subscription(server, channel) do
    Channel.validate!(channel)

    key = {channel, server.cid}

    new_subscriptions =
      if key in server.subscriptions do
        server.subscriptions
      else
        [key | server.subscriptions]
      end

    new_subscription_ops = Map.put(server.__meta__.subscription_ops, key, :put)

    new_meta = %{
      server.__meta__
      | own_subscription_removals: put_own_removals(server, key),
        subscription_ops: new_subscription_ops
    }

    %{server | subscriptions: new_subscriptions, __meta__: new_meta}
  end

  @doc """
  Returns the AST of code that registers __props__ module attribute.
  """
  @spec register_props_accumulator() :: AST.t()
  def register_props_accumulator do
    quote do
      Module.register_attribute(__MODULE__, :__props__, accumulate: true)
    end
  end

  @doc """
  Returns the AST of code that registers __state__ module attribute.
  """
  @spec register_state_accumulator() :: AST.t()
  def register_state_accumulator do
    quote do
      Module.register_attribute(__MODULE__, :__state__, accumulate: true)
    end
  end

  @doc """
  Accumulates the given state definition in __state__ module attribute.
  """
  @spec state(atom, atom, T.opts()) :: Macro.t()
  defmacro state(name, type, opts \\ []) do
    # Unlike a prop, a state entry is checked once evaluated, while the module body runs, so options
    # given as an expression (a module attribute) are checked too. Each part is bound once, so an
    # expression in it runs once.
    quote do
      state_name = unquote(name)
      state_opts = unquote(opts)

      Hologram.Component.validate_state!(state_name, state_opts, __MODULE__)

      Module.put_attribute(__MODULE__, :__state__, {state_name, unquote(type), state_opts})
    end
  end

  @doc """
  Raises Hologram.CompileError if a state entry declared in the given module has the given name,
  since it would shadow the holder of that name declared after it (described by holder, like
  "a prop").
  """
  @spec validate_free_of_state!(atom, String.t(), module) :: :ok
  def validate_free_of_state!(name, holder, module) do
    declared_as_state? =
      module
      |> Module.get_attribute(:__state__, [])
      |> List.keymember?(name, 0)

    if declared_as_state?, do: raise_state_name_taken!(name, holder, module)

    :ok
  end

  @doc """
  Raises Hologram.CompileError if the given state entry can't be declared in the given module,
  next to the state entries, props or params, and cid declared before it.
  """
  @spec validate_state!(any, any, module) :: :ok
  def validate_state!(name, opts, module) do
    validate_state_name!(name, module)
    validate_state_name_free!(name, module)
    validate_state_opts_shape!(opts, name, module)
    validate_state_opt_keys!(opts, name, module)
  end

  defp append_broadcast(server, channel, action_name, params, except \\ []) do
    Channel.validate!(channel)

    broadcast = %Broadcast{
      channel: channel,
      action_name: action_name,
      params: Map.new(params),
      except: normalize_except(except)
    }

    %{server | broadcasts: [broadcast | server.broadcasts]}
  end

  defp holder_names(definitions, holder) do
    Enum.map(definitions, fn {name, _type, _opts} -> {name, holder} end)
  end

  defp normalize_except({_kind, _id} = identity), do: [identity]

  defp normalize_except(list) when is_list(list), do: list

  # The recorded own removals, with the ones of the given key the handler made before this subscribe.
  # They are kept under every identity, since the handler can still change the user, and the check
  # looks up only the identities the request ends with.
  defp put_own_removals(server, key) do
    recorded_removals = server.__meta__.own_subscription_removals
    own_removals = RemovalNotes.get(key)

    if own_removals == %{} do
      recorded_removals
    else
      newest_removed_at =
        own_removals
        |> Map.values()
        |> Enum.max()

      # Without the wait, a removal made right after this subscribe could get the same
      # millisecond as the one before it, and wouldn't count.
      if System.system_time(:millisecond) <= newest_removed_at, do: Process.sleep(1)

      Map.put(recorded_removals, key, own_removals)
    end
  end

  # Without this, the missing next_page field is all the author would hear about. The server struct
  # is what a command, middleware and init/3 hold, so the message covers each of them.
  defp raise_put_page_on_server! do
    raise Hologram.MisuseError,
      message:
        "put_page takes the component struct, but it was given the server struct. To open another page from a command, put an action that calls put_page. In middleware or a page's init/3, use put_redirect."
  end

  defp raise_state_name_taken!(name, holder, module) do
    raise Hologram.CompileError,
      message:
        ~s/state "#{name}" in #{inspect(module)} has the same name as #{holder}, / <>
          "which it would shadow - give them different names"
  end

  # The names declared so far that a state entry can't take, each with how the message describes
  # what holds it. The cid is a prop every stateful component takes without declaring it, read back
  # from the merged props and state, and a page's state is merged over its layout's cid.
  defp taken_state_names(module) do
    if Module.defines?(module, {:__is_hologram_page__, 0}) do
      params = Module.get_attribute(module, :__params__)
      [{:cid, "the layout's cid prop"} | holder_names(params, "a param")]
    else
      props = Module.get_attribute(module, :__props__)
      [{:cid, "the cid prop"} | holder_names(props, "a prop")]
    end
  end

  defp validate_prop_opt_entry!({key, _value}, name, module) when is_atom(key) do
    if key not in @prop_opt_keys do
      raise Hologram.CompileError,
        message:
          ~s/invalid option #{inspect(key)} for prop "#{name}" in #{inspect(module)}, / <>
            "expected one of: " <> Enum.map_join(@prop_opt_keys, ", ", &inspect/1)
    end
  end

  # An entry that is a literal but not a {atom, value} pair can only be a mistake - a string key, a
  # bare atom in a list - so it is rejected rather than stored. One that isn't a literal is an
  # expression whose shape is unknown until it runs, and is deferred.
  defp validate_prop_opt_entry!(entry, name, module) do
    if Macro.quoted_literal?(entry) do
      raise Hologram.CompileError,
        message:
          ~s/invalid option #{Macro.to_string(entry)} for prop "#{name}" in #{inspect(module)}, / <>
            "options must be given as a keyword list"
    end

    :ok
  end

  # Options reach the macro as AST, so only literal keys and literal option values can be checked -
  # which is every declaration written as a literal keyword list, even when some values aren't
  # literals (default: some_var parses as [{:default, {:some_var, _, nil}}]). An option value that
  # isn't a literal can't be inspected here and is passed through unchecked.
  defp validate_prop_opts!(opts, name, module) when is_list(opts) and is_atom(name) do
    Enum.each(opts, &validate_prop_opt_entry!(&1, name, module))

    validate_prop_required_opt!(opts, name, module)
    validate_prop_values_opt!(opts, name, module)
    validate_prop_required_default_conflict!(opts, name, module)
    validate_prop_default_in_values!(opts, name, module)
  end

  # A literal that isn't a list can't become one at runtime, so it is rejected here. Anything else
  # is an expression - a module attribute, a variable - and only says what it is once it runs.
  defp validate_prop_opts!(opts, name, module) when is_atom(name) do
    if Macro.quoted_literal?(opts) do
      raise Hologram.CompileError,
        message:
          ~s/the options for prop "#{name}" in #{inspect(module)} must be a keyword list, got: / <>
            Macro.to_string(opts)
    end

    :ok
  end

  defp validate_prop_opts!(_opts, _name, _module), do: :ok

  # Both options sit in the same declaration, so a default outside its own :values list is decidable
  # right here rather than on every render. Any literal is compared, composites included; a value
  # built by an expression - self(), a function call, a variable - is not knowable here and is left
  # to the render-time check.
  #
  # The comparison is made on evaluated terms rather than on AST, because one term can have more
  # than one AST form: %{a: 1, b: 2} and %{b: 2, a: 1} are the same map written two ways, and
  # comparing their AST would reject a default that is in fact allowed. Evaluating is safe here -
  # Macro.quoted_literal?/1 has already established there is nothing to run.
  defp validate_prop_default_in_values!(opts, name, module) do
    with {:values, values_ast} when is_list(values_ast) <- List.keyfind(opts, :values, 0),
         {:default, default_ast} <- List.keyfind(opts, :default, 0),
         {:ok, values} <- literal_term(values_ast),
         {:ok, default} <- literal_term(default_ast),
         true <- default not in values do
      raise Hologram.CompileError,
        message:
          ~s/the :default value #{inspect(default)} for prop "#{name}" in #{inspect(module)} / <>
            "is not one of #{inspect(values)}"
    else
      _fallback -> :ok
    end
  end

  # Literal AST is converted to its term here rather than evaluated. Code.eval_quoted/1 would be
  # simpler but is a code-execution surface, and Macro.quoted_literal?/1 - the guard that would
  # justify it - is true for a struct literal, whose evaluation calls the struct's __struct__/1 on a
  # module that may not be compiled yet while this macro runs. Struct and binary-construction
  # literals therefore resolve to :unknown and are left to the render-time check.
  defp literal_term({:{}, _meta, items}) do
    with {:ok, terms} <- literal_terms(items), do: {:ok, List.to_tuple(terms)}
  end

  defp literal_term({:%{}, _meta, pairs}) do
    {key_asts, value_asts} = Enum.unzip(pairs)

    with {:ok, keys} <- literal_terms(key_asts),
         {:ok, values} <- literal_terms(value_asts) do
      map =
        keys
        |> Enum.zip(values)
        |> Map.new()

      {:ok, map}
    end
  end

  defp literal_term({left_ast, right_ast}) do
    with {:ok, [left, right]} <- literal_terms([left_ast, right_ast]), do: {:ok, {left, right}}
  end

  defp literal_term(ast) when is_list(ast), do: literal_terms(ast)

  defp literal_term(ast) when is_atom(ast) or is_binary(ast) or is_number(ast), do: {:ok, ast}

  defp literal_term(_ast), do: :unknown

  # One unresolvable part makes the whole composite unresolvable.
  defp literal_terms(asts) do
    result =
      Enum.reduce_while(asts, {:ok, []}, fn ast, {:ok, acc} ->
        case literal_term(ast) do
          {:ok, term} -> {:cont, {:ok, [term | acc]}}
          :unknown -> {:halt, :unknown}
        end
      end)

    case result do
      {:ok, reversed_terms} -> {:ok, Enum.reverse(reversed_terms)}
      :unknown -> :unknown
    end
  end

  # A default makes the prop impossible to miss, so required: true next to one could never fire -
  # the declaration would contradict itself. required with from_context stays allowed: a
  # context-sourced prop genuinely can be missing, and required then means the context must have
  # supplied it.
  defp validate_prop_required_default_conflict!(opts, name, module) do
    if List.keyfind(opts, :required, 0) == {:required, true} && List.keyfind(opts, :default, 0) do
      raise Hologram.CompileError,
        message:
          ~s/prop "#{name}" in #{inspect(module)} can't be both required and have a default value/
    end
  end

  defp validate_prop_required_opt!(opts, name, module) do
    case List.keyfind(opts, :required, 0) do
      {:required, value} when not is_boolean(value) ->
        if Macro.quoted_literal?(value) do
          raise Hologram.CompileError,
            message:
              ~s/the :required option for prop "#{name}" in #{inspect(module)} / <>
                "must be a boolean, got: #{Macro.to_string(value)}"
        end

      _other ->
        :ok
    end
  end

  defp validate_prop_values_opt!(opts, name, module) do
    case List.keyfind(opts, :values, 0) do
      {:values, value} when not is_list(value) ->
        if Macro.quoted_literal?(value) do
          raise Hologram.CompileError,
            message:
              ~s/the :values option for prop "#{name}" in #{inspect(module)} / <>
                "must be a list, got: #{Macro.to_string(value)}"
        end

      _other ->
        :ok
    end
  end

  # An entry is checked against the ones declared before it, which are already in the attribute.
  defp validate_state_name!(name, module) do
    unless is_atom(name) do
      raise Hologram.CompileError,
        message: "the name of state #{inspect(name)} in #{inspect(module)} must be an atom"
    end

    declared_before? =
      module
      |> Module.get_attribute(:__state__)
      |> List.keymember?(name, 0)

    if declared_before? do
      raise Hologram.CompileError,
        message: ~s/state "#{name}" is declared more than once in #{inspect(module)}/
    end

    :ok
  end

  # The renderers merge state over props (params on a page), so a state entry can't take a name one
  # of them holds. Each side is checked against what was declared before it - an entry here, props
  # and params in validate_free_of_state!/3 - so a clash is reported at whichever comes second.
  defp validate_state_name_free!(name, module) do
    taken_name =
      module
      |> taken_state_names()
      |> List.keyfind(name, 0)

    case taken_name do
      {^name, holder} -> raise_state_name_taken!(name, holder, module)
      nil -> :ok
    end
  end

  # A repeated key would be stored with the rest, and only its first value would ever be read.
  defp validate_state_opt_keys!(opts, name, module) do
    keys = Keyword.keys(opts)

    Enum.each(keys, fn key ->
      if key not in @state_opt_keys do
        raise Hologram.CompileError,
          message:
            ~s/invalid option #{inspect(key)} for state "#{name}" in #{inspect(module)}, / <>
              "expected one of: " <> Enum.map_join(@state_opt_keys, ", ", &inspect/1)
      end
    end)

    case keys -- Enum.uniq(keys) do
      [] ->
        :ok

      [key | _rest] ->
        raise Hologram.CompileError,
          message:
            ~s/option #{inspect(key)} is given more than once for state "#{name}" / <>
              "in #{inspect(module)}"
    end
  end

  defp validate_state_opts_shape!(opts, name, module) do
    unless Keyword.keyword?(opts) do
      raise Hologram.CompileError,
        message:
          ~s/the options for state "#{name}" in #{inspect(module)} must be a keyword list, / <>
            "got: #{inspect(opts)}"
    end

    :ok
  end
end
