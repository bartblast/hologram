defmodule Hologram.Controller do
  @moduledoc false

  require Logger

  alias Hologram.Assets.ChunkRegistry
  alias Hologram.Assets.ManifestCache, as: AssetManifestCache
  alias Hologram.Assets.PageDigestRegistry
  alias Hologram.Assets.PathRegistry, as: AssetPathRegistry
  alias Hologram.Auth
  alias Hologram.Auth.Context
  alias Hologram.Component.Action
  alias Hologram.Entity.Model
  alias Hologram.LiveReload
  alias Hologram.Mutation
  alias Hologram.Mutation.Body, as: MutationBody
  alias Hologram.Page
  alias Hologram.Realtime
  alias Hologram.Realtime.Handshake
  alias Hologram.Realtime.Receipt
  alias Hologram.Realtime.SSE
  alias Hologram.Realtime.SubscriptionRegistry
  alias Hologram.Realtime.Tombstone
  alias Hologram.Router.PageModuleResolver
  alias Hologram.Runtime.ContentSecurityPolicy
  alias Hologram.Runtime.Cookie
  alias Hologram.Runtime.CSRFProtection
  alias Hologram.Runtime.Deserializer
  alias Hologram.Runtime.PlugConnUtils
  alias Hologram.Runtime.ReplicaIdentity
  alias Hologram.Runtime.Serializer
  alias Hologram.Runtime.Session
  alias Hologram.Server
  alias Hologram.Server.Middleware
  alias Hologram.Sync.Request, as: SyncRequest
  alias Hologram.Template.Renderer
  alias Phoenix.Controller

  @typedoc """
  A connection with parsed JSON body_params containing Hologram command data.
  The body_params should contain %{"_json" => [version, data]} directly.
  """
  @type command_conn :: %Plug.Conn{body_params: map}

  @typedoc """
  A connection with a parsed JSON body carrying what a client asks of its sync session.
  """
  @type sync_conn :: %Plug.Conn{body_params: map}

  @doc """
  Applies a map of cookie operations to the given Plug.Conn struct.

  Takes a map of cookie operations where each key is a cookie name (string) and each value
  is either a `Cookie` struct representing a put operation or a `:delete` atom
  representing a delete operation.

  For put operations, the cookie value is encoded and set with the provided options.
  For delete operations, the cookie is removed from the response.

  ## Parameters

    * `conn` - The Plug.Conn struct to modify
    * `cookie_ops` - A map of cookie operations to apply

  ## Returns

  The updated Plug.Conn struct with the cookie operations applied.

  ## Examples

      iex> ops = %{"user_id" => %Cookie{value: 123}}
      iex> updated_conn = apply_cookie_ops(conn, ops)
      iex> updated_conn.resp_cookies["user_id"]
      # Returns the cookie data
  """
  @spec apply_cookie_ops(Plug.Conn.t(), %{String.t() => Cookie.op()}) :: Plug.Conn.t()
  def apply_cookie_ops(conn, cookie_ops) do
    Enum.reduce(cookie_ops, conn, fn {cookie_name, operation}, acc_conn ->
      case operation do
        %Cookie{value: cookie_value} = cookie_struct ->
          opts = build_cookie_opts(cookie_struct)

          Plug.Conn.put_resp_cookie(
            acc_conn,
            cookie_name,
            Cookie.encode(cookie_value),
            opts
          )

        :delete ->
          Plug.Conn.delete_resp_cookie(acc_conn, cookie_name)
      end
    end)
  end

  @doc """
  Applies session operations to the given Plug.Conn struct.
  """
  @spec apply_session_ops(Plug.Conn.t(), %{String.t() => Session.op()}) :: Plug.Conn.t()
  def apply_session_ops(conn, session_ops) do
    Enum.reduce(session_ops, conn, fn {key, operation}, acc_conn ->
      case operation do
        {:put, value} ->
          Plug.Conn.put_session(acc_conn, key, value)

        :delete ->
          Plug.Conn.delete_session(acc_conn, key)
      end
    end)
  end

  @doc """
  Builds the boot data of a first page: what the client reads when it boots, from the block the
  page's markup carries (see `Hologram.Template.Renderer.boot_data_element/2`).

  The page's fields are the ones a navigation's payload carries, built the same way (see
  `build_page_data_payload/1`), so the two cannot drift apart: the chunks, the page digest, the
  mount data and the realtime bookkeeping, every term among them in Hologram's term format as a
  nested JSON value. Without the tree, which the markup itself is. The document-wide values a
  navigation already has join them: the asset manifest, the CSRF token, the identity tag (see
  `Hologram.Runtime.Session.identity_tag/1`), the instance id, and the data layer's replica id with
  the token proving it was minted for this session.
  """
  @spec build_boot_data(map) :: map
  def build_boot_data(
        %{
          csrf_token: csrf_token,
          identity_tag: identity_tag,
          instance_id: instance_id,
          replica_id: replica_id,
          replica_token: replica_token
        } = fields
      ) do
    asset_manifest_json = AssetManifestCache.get_manifest_json()

    fields
    |> page_fields()
    |> Map.merge(%{
      assetManifest: Jason.Fragment.new(asset_manifest_json),
      csrfToken: csrf_token,
      identityTag: identity_tag,
      instanceId: instance_id,
      replicaId: replica_id,
      replicaToken: replica_token
    })
  end

  @doc """
  Builds the payload describing a page for a client that renders it itself, rather than being sent
  the markup.

  Carries the render itself, as an evaluated tree, so the page can be shown before any of its own
  code has arrived, and everything a mount reads as fields of its own beside it: the component
  registry, the page module and params, and the realtime bookkeeping.

  A loaded document carries the same fields in the boot data block of its markup (see
  `build_boot_data/1`), but a navigated page has the payload, so it does not pay for the round trip
  of escaping them into the tree's own encoding and unescaping them again on arrival. It also means
  the state is readable before the render is patched in, rather than as a side effect of an
  element the patch inserts.

  The digest names the bundle to fetch when this client does not have the page's code yet, and the
  chunk digests name the chunks the page needs before it mounts (see
  `Hologram.Assets.ChunkRegistry`), which the client loads unless it has them.

  Every value but the tree travels in Hologram's term format, as a nested JSON value the client's
  reader walks once the response is parsed, so nothing in the payload is evaluated as code. The
  tree holds only elements, text, comments and the doctype, which is a closed vocabulary with no
  Elixir semantics in it, so it rides as plain JSON the client reads as it is.

  A redirect is a payload of its own, since a client-side navigation cannot be answered with a real
  one: a `fetch` following redirects consumes the 302 invisibly, and one set to leave it alone gets
  a response whose Location it is not allowed to read. Carrying the target as data is what lets the
  client go there without reloading the document, which is the whole point of navigating in the
  first place. The target's own page module and params ride along, resolved server-side, so the
  client can ask for that page's data without a round trip to find out what it is. A target no page
  owns carries no module, and the client hands it to the browser.
  """
  @spec build_page_data_payload(map | {:redirect, String.t(), module | nil, map | nil}) :: map
  def build_page_data_payload({:redirect, to, nil, _params}) do
    %{to: to, type: "redirect"}
  end

  def build_page_data_payload({:redirect, to, page_module, params}) do
    %{
      pageModule: serialize_to_fragment(page_module),
      pageParams: serialize_to_fragment(params),
      to: to,
      type: "redirect"
    }
  end

  # The wire format for the tree, and the 112 alternatives it was measured against.
  # See: docs/navigation_payload_wire_format.md
  def build_page_data_payload(%{tree: tree} = fields) do
    fields
    |> page_fields()
    |> Map.merge(%{tree: Renderer.encode_tree(tree), type: "page"})
  end

  @doc """
  Resolves a redirect target into the page it names, so a client that navigates by page module can
  ask for that page's data directly.

  Uses the same resolution the router uses for an incoming request, which is what keeps a redirect
  landing on the page a browser would have landed on. Params come from both places a page can carry
  them, the path and the query string, cast the way the page declares them. A query param the page
  does not declare is left out rather than refused, since a redirect URL can carry params meant for
  something other than the page.

  A target no page owns - an external URL, or a path the framework itself serves - resolves to no
  module, leaving the client to hand it to the browser.
  """
  @spec resolve_redirect_target(String.t()) :: {:redirect, String.t(), module | nil, map | nil}
  def resolve_redirect_target(to) do
    %URI{host: host, path: path, query: query, scheme: scheme} = URI.parse(to)

    # Only a target that names no host of its own can be one of this app's pages. The same path
    # can exist here and elsewhere, so resolving by path alone would answer a redirect to another
    # origin with a local page, keeping the client where it was told to leave.
    #
    # The resolver answers false, not nil, when no page owns the path.
    page_module =
      is_nil(host) && is_nil(scheme) && path && PageModuleResolver.resolve(path)

    if page_module do
      query_params = if query, do: URI.decode_query(query), else: %{}

      # Only the params the page declares are cast. A redirect target is a URL someone wrote, and
      # it can carry query params that belong to something else entirely - a tracking tag, a
      # campaign id - which the page never declared and Page.cast_params/2 refuses. Casting those
      # would turn a redirect into a 500. They stay in the URL either way, since that is what the
      # browser is given.
      declared_names =
        Enum.map(page_module.__params__(), fn {name, _type, _opts} -> Atom.to_string(name) end)

      params =
        path
        |> extract_params(page_module)
        |> Map.merge(query_params)
        |> Map.take(declared_names)
        |> Page.cast_params(page_module)

      {:redirect, to, page_module, params}
    else
      {:redirect, to, nil, nil}
    end
  end

  @doc """
  Extracts (uncast) params from the given URL path corresponding to the route of the given page module.
  """
  @spec extract_params(String.t(), module) :: %{String.t() => String.t()}
  def extract_params(url_path, page_module) do
    route_segments = String.split(page_module.__route__(), "/")
    url_path_segments = String.split(url_path, "/")

    route_segments
    |> Enum.zip(url_path_segments)
    |> Enum.reduce([], fn
      {":" <> key, value}, acc ->
        [{key, URI.decode(value)} | acc]

      _non_param_segment, acc ->
        acc
    end)
    |> Enum.into(%{})
  end

  @doc """
  Handles HTTP POST command requests by building JSON response.

  ## Parameters

    * `conn` - The Plug.Conn struct representing the HTTP request with parsed JSON body_params

  ## Returns

  The updated and halted Plug.Conn struct with the JSON response and the applied headers, session
  changes and cookies.
  """
  @spec handle_command_request(command_conn()) :: Plug.Conn.t()
  def handle_command_request(initial_conn) do
    conn =
      initial_conn
      |> PlugConnUtils.init_conn()
      |> Session.init()

    if validate_csrf_token(conn) do
      payload =
        conn.body_params
        |> Map.get("_json")
        |> Deserializer.deserialize()

      %{
        instance_id: instance_id,
        module: module,
        name: name,
        params: params,
        sub_receipts: sub_receipts,
        target: target
      } = payload

      # The identity the tab follows and the model its bundle is of, which a tab with no data layer
      # doesn't send.
      client_identity = %{
        identity_tag: Map.get(payload, :identity_tag),
        model_hash: Map.get(payload, :model_hash)
      }

      if caller_owns_instance_id?(conn, instance_id) do
        handle_validated_command_request(
          conn,
          instance_id,
          module,
          name,
          params,
          sub_receipts,
          target,
          client_identity
        )
      else
        Logger.warning("instance_id cross-check failed")

        # The tab's instance was established under another identity than the caller's, so this
        # reply can be where the client learns the user changed.
        conn
        |> put_identity_tag_header()
        |> Plug.Conn.put_status(403)
        |> Controller.text("Forbidden")
        |> Plug.Conn.halt()
      end
    else
      Logger.warning("CSRF token validation failed")

      # A session that was reset fails the check, since the token went with it, and Session.init/1
      # has minted a new session ID by now: the client learns of the new identity here.
      conn
      |> put_identity_tag_header()
      |> Plug.Conn.put_status(403)
      |> Controller.text("Forbidden")
      |> Plug.Conn.halt()
    end
  end

  # Returns true when the registry has no entry for the `instance_id` (the
  # instance hasn't attached yet, or its SSE process died and was GC'd) or
  # when the entry's recorded `{session_id, user_id}` matches the caller's
  # current session. Returns false when an entry exists but its identity
  # doesn't match - the caller is using an `instance_id` they didn't
  # establish (forgery, or post-logout stale state).
  defp caller_owns_instance_id?(conn, instance_id) do
    instance_ownership(conn, instance_id) == :owned
  end

  # The same session under another user is a login or logout the stream hasn't recorded yet, rather
  # than a caller claiming somebody else's tab.
  defp instance_ownership(conn, instance_id) do
    session_id = Session.get_session_id(conn)
    user_id = Session.get_user_id(conn)

    case SubscriptionRegistry.identity_of(instance_id) do
      nil -> :owned
      {^session_id, ^user_id} -> :owned
      {^session_id, _other_user_id} -> :user_changed
      _other_identity -> :foreign
    end
  end

  defp handle_validated_mutation_request(conn) do
    ownership = instance_ownership(conn, conn.body_params["instance_id"])

    cond do
      ownership == :foreign ->
        forbid(conn, "instance_id cross-check failed")

      ownership == :user_changed or not batch_of_session_user?(conn) ->
        conn
        |> Plug.Conn.put_status(409)
        |> Controller.text("Conflict")
        |> Plug.Conn.halt()

      not replica_identity_verified?(conn) ->
        forbid(conn, "replica identity check failed")

      true ->
        send_mutation_response(conn)
    end
  end

  # The tab's own signed receipts stand in for a registry read, which would come back
  # empty whenever the command lands on a node that does not hold the connection. A
  # verified receipt is also the stronger statement: it is bound to this instance and
  # checked against tombstones, where the local table only reports what it happens to
  # know.
  defp handle_validated_command_request(
         conn,
         instance_id,
         module,
         name,
         params,
         sub_receipts,
         target,
         client_identity
       ) do
    {validated_bindings, _refreshed_receipts} =
      verify_and_refresh_receipts(
        sub_receipts,
        instance_id,
        Session.get_session_id(conn),
        Session.get_user_id(conn)
      )

    bindings = Map.new(validated_bindings)

    target_subscriptions =
      for {{_channel, cid} = key, _user_id} <- bindings, cid == target, do: key

    server_struct = %{
      Server.from(conn)
      | cid: target,
        instance_id: instance_id,
        subscriptions: target_subscriptions
    }

    # Middleware acts on behalf of the session for the same reason the command below does, so it
    # runs under the same actor - the user the request ARRIVED with, since a step that changes
    # identity changes it for the work after it rather than for its own execution.
    middleware_server_struct =
      Context.with_actor(server_struct.user_id, fn ->
        Middleware.run(server_struct, module.__middleware__())
      end)

    if middleware_server_struct.status do
      # Middleware produced a terminal response - skip the command and send it,
      # still applying the decorations accumulated by the steps that ran.
      ensure_valid_user_id!(middleware_server_struct)

      conn
      |> announce_identity_change(server_struct, middleware_server_struct)
      |> decorate_conn(server_struct, middleware_server_struct)
      |> send_response(middleware_server_struct)
      |> Plug.Conn.halt()
    else
      # The handler reads the session user from its server struct - the actor context is set
      # for the framework's sake, so that writes made during the command carry the acting user
      # into machinery whose signatures cannot: creator role grants and grant gating.
      command_result =
        Context.with_actor(middleware_server_struct.user_id, fn ->
          module.command(name, params, middleware_server_struct)
        end)

      {processed_server_struct, next_action} =
        process_command_result(command_result, middleware_server_struct, target)

      ensure_no_content_security_policy!(processed_server_struct)
      ensure_no_content_type!(processed_server_struct)
      ensure_valid_user_id!(processed_server_struct)

      # Apply subscription deltas before flushing broadcasts so a registry
      # failure (GenServer.call timeout) leaves no half-done state.
      # flush_broadcasts is effectively infallible, so once apply succeeds both
      # side effects land.
      {sub_receipt_adds, sub_receipt_drops} = apply_subscription_deltas(processed_server_struct)

      announced_conn = announce_identity_change(conn, server_struct, processed_server_struct)

      # Snapshot self-echoes before flush_broadcasts/1 clears the queue. Self-echoes
      # reach every component on the originating instance subscribed to the
      # broadcast channel, so they are materialized against the instance-wide
      # subscription set rather than the cid-scoped server.subscriptions.
      self_echoes =
        Realtime.get_self_echoes(
          processed_server_struct,
          instance_subscriptions(bindings, processed_server_struct.__meta__.subscription_ops)
        )

      flushed_server_struct = Realtime.flush_broadcasts(processed_server_struct)

      # A next action the format cannot carry fails the command, and the reply says why in the
      # action's place.
      {action, command_status} =
        case Serializer.serialize(next_action) do
          {:ok, serialized_next_action} -> {Jason.Fragment.new(serialized_next_action), 1}
          {:error, message} -> {message, 0}
        end

      decorated_conn = decorate_conn(announced_conn, server_struct, flushed_server_struct)

      reply = %{
        action: action,
        # The chunks the struct types in the action and in the self echoes need, which the client
        # loads before it runs them.
        chunks: ChunkRegistry.lookup_term({next_action, self_echoes}),
        selfEchoes: serialize_to_fragment(self_echoes),
        status: command_status,
        subReceiptAdds: serialize_to_fragment(sub_receipt_adds),
        subReceiptDrops: serialize_to_fragment(sub_receipt_drops)
      }

      reply_with_identity =
        maybe_put_identity(
          reply,
          client_identity,
          Session.identity_tag(decorated_conn),
          flushed_server_struct.user_id
        )

      decorated_conn
      |> send_json(reply_with_identity)
      |> Plug.Conn.halt()
    end
  end

  @doc """
  Handles the identity tag HTTP GET request: answers with no body and the tag of the identity the
  request's session holds in the `hologram-identity-tag` header (see
  `Hologram.Runtime.Session.identity_tag/1`).

  The client asks for it when the browser brings a page back from its back/forward cache, as it
  was left, since the identity can have changed while the page was away. Reading the tag starts no
  session: a request with none gets the tag of no identity, which matches no page's. The answer
  is never stored, since it is only true at the moment it is sent.
  """
  @spec handle_identity_tag_request(Plug.Conn.t()) :: Plug.Conn.t()
  def handle_identity_tag_request(initial_conn) do
    initial_conn
    |> PlugConnUtils.init_conn()
    |> put_identity_tag_header()
    |> Plug.Conn.put_resp_header("cache-control", "no-store")
    |> Plug.Conn.send_resp(204, "")
    |> Plug.Conn.halt()
  end

  @doc """
  Handles the initial page HTTP GET request by building HTTP response.

  ## Parameters

    * `conn` - The Plug.Conn struct representing the HTTP request
    * `page_module` - The page module to render

  ## Returns

  The updated and halted Plug.Conn struct with the rendered HTML and the applied headers, session
  changes and cookies.
  """
  @spec handle_initial_page_request(Plug.Conn.t(), module) :: Plug.Conn.t()
  def handle_initial_page_request(initial_conn, page_module) do
    conn = PlugConnUtils.init_conn(initial_conn)

    params =
      conn.request_path
      |> extract_params(page_module)
      |> Page.cast_params(page_module)

    {conn_with_csrf_token, {masked_csrf_token, _unmasked_csrf_token}} =
      CSRFProtection.ensure_tokens(conn)

    conn_with_session = Session.init(conn_with_csrf_token)

    instance_id = UUID.uuid4()
    replica_id = UUID.uuid4()

    # Read once, so the nonce and the elements it is stamped on follow the same policy. A page sent
    # without a policy carries no nonce at all, since nothing would read it.
    csp_directives = ContentSecurityPolicy.directives()
    csp_nonce = if csp_directives, do: ContentSecurityPolicy.generate_nonce()

    renderer_opts = [
      csp_directives: csp_directives,
      csp_nonce: csp_nonce,
      csp_nonced_elements: ContentSecurityPolicy.nonced_elements(csp_directives),
      csrf_token: masked_csrf_token,
      initial_page?: true,
      instance_id: instance_id,
      replica_id: replica_id
    ]

    handle_page_request(conn_with_session, page_module, params, [], renderer_opts)
  end

  @doc """
  Handles an HTTP POST carrying a batch of client writes.

  Reads the body itself, since the client sends it with no content type and Plug.Parsers leaves it
  unread. Answers 413 when it's over the limit, 408 when it stopped arriving (unless the web server
  raises or closes the connection first), and 400 when it isn't a JSON object.

  Checks the CSRF token and the instance cross-check exactly as a command request does, checks that
  the batch was made for the session's user and that its replica id is one the session presenting
  it was given, applies the batch on behalf of the session, and answers with what became of it as
  JSON.

  ## Parameters

    * `initial_conn` - The Plug.Conn struct representing the HTTP request, its body not read yet

  ## Returns

  The updated and halted Plug.Conn struct with the JSON response.
  """
  @spec handle_mutation_request(Plug.Conn.t()) :: Plug.Conn.t()
  def handle_mutation_request(initial_conn) do
    # The body is read before anything is refused, since an answer to a half-sent upload can reach
    # the browser as a reset connection, and before the session is fetched, since the upload can
    # take minutes and a session kept on the server may change meanwhile. The wait for the data model
    # goes between them, since a save can come during the upload, and the wait can be long too.
    {outcome, value, conn_after_read} = MutationBody.read(initial_conn)

    maybe_await_model()

    # Every reply names the identity, since a tab that only saves learns of a change here (a save
    # never changes it). Named after Session.init/1, which mints a session for a browser that lost
    # its own.
    conn =
      conn_after_read
      |> PlugConnUtils.init_conn()
      |> Session.init()
      |> put_identity_tag_header()

    cond do
      not validate_csrf_token(conn) ->
        forbid(conn, "CSRF token validation failed")

      outcome == :ok ->
        handle_validated_mutation_request(%{conn | body_params: value})

      outcome == :error ->
        send_mutation_body_error(conn, value)
    end
  end

  # Public for tests so they can drive a page render with a known instance_id
  # without going through the auto-generating `handle_initial_page_request/2`.
  @doc false
  # sobelow_skip ["XSS.HTML"]
  @spec handle_page_request(Plug.Conn.t(), module, map, [{any, String.t()}], keyword) ::
          Plug.Conn.t()
  def handle_page_request(
        initial_conn,
        page_module,
        params,
        client_claimed_sub_keys,
        renderer_opts
      ) do
    case run_page_lifecycle(
           initial_conn,
           page_module,
           params,
           client_claimed_sub_keys,
           renderer_opts
         ) do
      {:terminal, conn, server_struct} ->
        conn
        |> send_response(server_struct)
        |> Plug.Conn.halt()

      {:rendered, conn, result} ->
        replica_id = renderer_opts[:replica_id]

        # Minted from the session the lifecycle leaves behind: middleware or an init/3 can have
        # changed who is signed in, and a token for the previous user would be refused for good.
        replica_token =
          ReplicaIdentity.issue(
            replica_id,
            Session.get_session_id(conn),
            Session.get_user_id(conn)
          )

        boot_data =
          build_boot_data(%{
            chunk_digests: result.chunk_digests,
            csrf_token: renderer_opts[:csrf_token],
            identity_tag: Session.identity_tag(conn),
            instance_id: renderer_opts[:instance_id],
            mount_data: result.mount_data,
            page_digest: PageDigestRegistry.lookup(page_module),
            replica_id: replica_id,
            replica_token: replica_token,
            self_echoes: result.self_echoes,
            sub_receipt_adds: result.sub_receipt_adds,
            sub_receipt_drops: result.sub_receipt_drops
          })

        csp_nonce = renderer_opts[:csp_nonce]
        script_csp_nonce = script_csp_nonce(renderer_opts)

        fills = %{
          "boot_data" => Renderer.boot_data_element(boot_data, csp_nonce),
          "chunk_script_tags" =>
            Renderer.chunk_script_tags(result.chunk_digests, script_csp_nonce),
          "data_model_script_tag" =>
            Renderer.data_model_script_tag(data_model_bundle_path(), script_csp_nonce)
        }

        # Printed here rather than by the renderer, since only now is every value the markers are
        # filled with known.
        final_html =
          Renderer.print_dom(result.tree,
            csp_nonce: csp_nonce,
            csp_nonced_elements: renderer_opts[:csp_nonced_elements],
            fills: fills
          )

        conn
        |> maybe_put_content_security_policy(renderer_opts[:csp_directives], csp_nonce)
        |> Controller.html(final_html)
        |> Plug.Conn.halt()
    end
  end

  @doc """
  Handles the ping HTTP GET request by building HTTP response.
  """
  @spec handle_ping_request(Plug.Conn.t()) :: Plug.Conn.t()
  def handle_ping_request(conn) do
    conn
    |> Controller.text("pong")
    |> Plug.Conn.halt()
  end

  @doc """
  Handles the SSE handshake HTTP POST request. Runs the auth gate, mints a
  fresh `handshake_id`, stashes the validated bindings bound to the client's
  identity tuple, and returns the `handshake_id` for the client to use when
  opening the EventSource.
  """
  @spec handle_sse_handshake_request(Plug.Conn.t()) :: Plug.Conn.t()
  def handle_sse_handshake_request(initial_conn) do
    conn = PlugConnUtils.init_conn(initial_conn)

    case Session.get_session_id(conn) do
      nil ->
        conn
        |> Plug.Conn.send_resp(401, "Unauthorized")
        |> Plug.Conn.halt()

      session_id ->
        current_user_id = Session.get_user_id(conn)

        payload =
          conn.body_params
          |> Map.get("_json")
          |> Deserializer.deserialize()

        %{instance_id: instance_id, receipts: receipts} = payload

        {validated_bindings, refreshed_receipts} =
          verify_and_refresh_receipts(receipts, instance_id, session_id, current_user_id)

        handshake_id = UUID.uuid4()
        expires_at = System.system_time(:millisecond) + Handshake.stash_ttl_ms()

        Handshake.insert(
          handshake_id,
          validated_bindings,
          {instance_id, session_id, current_user_id},
          expires_at
        )

        # Who the stream will serve, as the cookie says: the cookie can lag an identity change the
        # tab has already heard of, or tell the tab of one it never heard of. And a replica pair for
        # this session, as a page render mints one, for a tab whose pair a change of user dropped.
        # A tab that shows a pair asks for one minted for that pair's owner (see
        # maybe_mint_replica/4).
        session_replica_id = UUID.uuid4()

        response =
          maybe_mint_replica(
            %{
              actorEntityId: Auth.canonical_id(current_user_id),
              actorUserId: Auth.owner_key(current_user_id),
              handshakeId: handshake_id,
              heartbeatIntervalMs: SSE.heartbeat_interval_ms(conn),
              identityTag: Session.identity_tag(conn),
              refreshedReceipts: serialize_to_fragment(refreshed_receipts),
              sessionReplica: %{
                id: session_replica_id,
                token: ReplicaIdentity.issue(session_replica_id, session_id, current_user_id)
              }
            },
            payload,
            session_id,
            current_user_id
          )

        conn
        |> send_json(response)
        |> Plug.Conn.halt()
    end
  end

  @doc """
  Handles a request for a page the client navigated to, answering with the page described as data
  for a client that renders it itself.

  Runs the same lifecycle the initial request runs - session, middleware, render, subscription
  transition, broadcasts - and differs only in what it sends back, so a page behaves the same way
  however it is reached.
  """
  @spec handle_subsequent_page_request(Plug.Conn.t(), module) :: Plug.Conn.t()
  def handle_subsequent_page_request(initial_conn, page_module) do
    conn = PlugConnUtils.init_conn(initial_conn)

    {instance_id, client_claimed_sub_keys} = extract_page_request_payload(conn)

    params =
      conn
      |> Plug.Conn.fetch_query_params()
      |> Map.get(:query_params)
      |> Page.cast_params(page_module)

    renderer_opts = [initial_page?: false, instance_id: instance_id]

    case run_page_lifecycle(
           conn,
           page_module,
           params,
           client_claimed_sub_keys,
           renderer_opts
         ) do
      {:terminal, lifecycle_conn, server_struct} ->
        lifecycle_conn
        |> send_terminal_page_data(server_struct)
        |> Plug.Conn.halt()

      {:rendered, lifecycle_conn, result} ->
        # The values a first page carries in its boot data block travel as payload fields here.
        # Nothing is interpolated into the tree: this path renders no block to interpolate, and the
        # client reads the state from the payload before it patches.
        payload =
          build_page_data_payload(%{
            chunk_digests: result.chunk_digests,
            mount_data: result.mount_data,
            page_digest: PageDigestRegistry.lookup(page_module),
            self_echoes: result.self_echoes,
            sub_receipt_adds: result.sub_receipt_adds,
            sub_receipt_drops: result.sub_receipt_drops,
            tree: result.tree
          })

        lifecycle_conn
        |> send_page_data(payload)
        |> Plug.Conn.halt()
    end
  end

  @doc """
  Handles an HTTP POST carrying what a client asks of its sync session (see
  `Hologram.Sync.Request`).

  Checks the CSRF token and the instance cross-check exactly as a command request does, and passes
  the ops on to the stream of the client's instance, whichever node holds it, which hands them to
  its session. The token names the session they are for, as the client heard it. Answers with no
  body: what comes of the ops travels on the stream, in order with the changes it carries.
  """
  @spec handle_sync_request(sync_conn()) :: Plug.Conn.t()
  def handle_sync_request(initial_conn) do
    # Every reply names the identity, as a mutation's does.
    conn =
      initial_conn
      |> PlugConnUtils.init_conn()
      |> Session.init()
      |> put_identity_tag_header()

    cond do
      not validate_csrf_token(conn) ->
        forbid(conn, "CSRF token validation failed")

      SyncRequest.too_big?(conn.body_params) ->
        send_text(conn, 413, "Content Too Large")

      not caller_owns_instance_id?(conn, conn.body_params["instance_id"]) ->
        forbid(conn, "instance_id cross-check failed")

      true ->
        route_sync_request(conn)
    end
  end

  @doc """
  Sends the terminal response built from the server struct's `status` and `response_body` (an
  empty body when `response_body` is `nil`).

  Leaves the connection's headers as they are.
  """
  # Body comes from put_response_body/2 (developer-set) - content safety is the caller's.
  # sobelow_skip ["XSS.SendResp"]
  @spec send_response(Plug.Conn.t(), Server.t()) :: Plug.Conn.t()
  def send_response(conn, server) do
    Plug.Conn.send_resp(conn, server.status, server.response_body || "")
  end

  @doc false
  @spec verify_and_refresh_receipts([String.t()], String.t(), term | nil, term | nil) ::
          {[{{any, String.t()}, term | nil}], [{any, String.t(), String.t()}]}
  def verify_and_refresh_receipts(receipts, instance_id, session_id, current_user_id) do
    receipts
    |> Enum.flat_map(fn token ->
      case Receipt.verify(token) do
        {:ok, %Receipt{instance_id: ^instance_id, user_id: authorizing_user_id} = receipt}
        when is_nil(authorizing_user_id) or authorizing_user_id == current_user_id ->
          refresh_unless_tombstoned(receipt, instance_id, session_id, authorizing_user_id)

        _other ->
          []
      end
    end)
    |> Enum.unzip()
  end

  # A batch applies as the session's user, and a tab that hasn't heard of a login yet can still send
  # what the previous user wrote. A visitor's replica token keeps verifying after they sign in, so
  # the token can't catch this. This and a stream that hasn't recorded the login answer 409 rather
  # than 403, since a 403 makes the client replace its replica id and token, and neither of these
  # two is about them.
  defp batch_of_session_user?(conn) do
    session_owner =
      conn
      |> Session.get_user_id()
      |> Auth.owner_key()

    conn.body_params["actor_user_id"] == session_owner
  end

  # The statement proves that the session presenting this replica id is the one it was minted for -
  # a stranger who learned an id cannot spend its sequence numbers. It never decides the actor:
  # that is still the session's user.
  defp replica_identity_verified?(conn) do
    raw = conn.body_params
    token = raw["replica_token"]
    replica_id = raw["replica_id"]

    is_binary(token) and is_binary(replica_id) and
      ReplicaIdentity.verify(
        token,
        replica_id,
        Session.get_session_id(conn),
        Session.get_user_id(conn)
      ) == :ok
  end

  defp apply_subscription_deltas(%Server{__meta__: %{subscription_ops: ops}}) when ops == %{},
    do: {[], []}

  defp apply_subscription_deltas(%Server{__meta__: %{subscription_ops: ops}} = server) do
    adds = for {key, :put} <- ops, do: key
    drops = for {key, :delete} <- ops, do: key

    {actually_added, actually_dropped} =
      SubscriptionRegistry.apply_deltas(server.instance_id, adds, drops, server.user_id)

    now = System.system_time(:millisecond)

    Enum.each(actually_dropped, fn {channel, cid} ->
      key = Tombstone.key({{:instance, server.instance_id}, channel, cid})
      Tombstone.insert(key, now)
    end)

    {build_receipts(actually_added, server), actually_dropped}
  end

  defp build_cookie_opts(cookie_struct) do
    opts =
      [
        domain: cookie_struct.domain,
        http_only: cookie_struct.http_only,
        max_age: cookie_struct.max_age,
        path: cookie_struct.path,
        same_site: same_site_to_string(cookie_struct.same_site),
        secure: cookie_struct.secure
      ]

    Enum.filter(opts, fn {_key, value} -> value != nil end)
  end

  defp build_receipts(add_keys, server) do
    Enum.map(add_keys, fn {channel, cid} ->
      {channel, cid, Receipt.issue(channel, cid, server.instance_id, server.user_id)}
    end)
  end

  # The path the data model bundle is served from, or nil for a build that has none (see
  # Hologram.Compiler.build_data_model_js/1).
  defp data_model_bundle_path do
    case AssetPathRegistry.lookup("hologram/data-model.js") do
      {:ok, path} -> path
      :error -> nil
    end
  end

  # A page's policy belongs in the config. The policy Hologram sends names the page's nonce, which
  # only Hologram knows, and a policy one page set would hold only when that page is the one a visit
  # starts on, since the browser fixes it when the document loads and a navigation keeps the
  # document. On a command reply, which is JSON, a browser reads no policy at all, so setting one
  # there does nothing, and raising says so. A terminal response middleware writes is free to carry
  # one, since this runs only past middleware.
  defp ensure_no_content_security_policy!(%Server{
         response_headers: %{"content-security-policy" => value}
       }) do
    raise "Response header content-security-policy was set to #{inspect(value)}, but a page's policy is set under config :hologram, :content_security_policy, which Hologram sends with the page's nonce on every page a visit starts on. Set content-security-policy only on a response that middleware ends with put_status."
  end

  defp ensure_no_content_security_policy!(_server), do: :ok

  # A content type describes a body the run meant to send. When middleware did not end the
  # request, Hologram writes the body, and the label can fit nothing it writes, since the same run
  # serves a page as markup and as data. Raising is what tells the handler. Dropping the header
  # would hide the mistake, and keeping it would mislabel the response.
  defp ensure_no_content_type!(%Server{response_headers: %{"content-type" => value}}) do
    raise "Response header content-type was set to #{inspect(value)}, but Hologram writes this response's body, so it sets the content type itself. Set content-type only on a response that middleware ends with put_status."
  end

  defp ensure_no_content_type!(_server), do: :ok

  # A user id set on the struct directly skips put_user_id/2's check, so it is checked here, before
  # anything acts on it: the subscriptions it authorizes, the identity announced to the session's
  # other tabs and the session it is persisted to.
  defp ensure_valid_user_id!(server) do
    Server.validate_user_id!(server.user_id)

    :ok
  end

  # Reads the Hologram-serialized JSON body produced by `Client.fetchPage` and
  # pulls out the two fields the page-render path needs from the client:
  # the stable JS-context `instance_id` and the subscription keys the client claims to
  # currently hold in its subscription receipt registry.
  defp extract_page_request_payload(%Plug.Conn{body_params: %{"_json" => json}}) do
    %{instance_id: instance_id, client_claimed_sub_keys: client_claimed_sub_keys} =
      Deserializer.deserialize(json)

    {instance_id, client_claimed_sub_keys}
  end

  defp forbid(conn, log_message) do
    Logger.warning(log_message)

    conn
    |> Plug.Conn.put_status(403)
    |> Controller.text("Forbidden")
    |> Plug.Conn.halt()
  end

  defp get_csrf_token_from_header(conn) do
    case Plug.Conn.get_req_header(conn, "x-csrf-token") do
      [token] when is_binary(token) and token != "" -> {:ok, token}
      _fallback -> :error
    end
  end

  defp get_csrf_token_from_session(conn) do
    case Plug.Conn.get_session(conn, CSRFProtection.session_key()) do
      token when is_binary(token) -> {:ok, token}
      _fallback -> :error
    end
  end

  # Returns the originating instance's full post-handler subscription set: the
  # command-start `bindings` adjusted by this handler's subscription ops. Used to
  # materialize self-echoes, which reach every component on the instance
  # subscribed to the broadcast channel - not only the command's target cid (the
  # scope of `server.subscriptions`).
  defp instance_subscriptions(bindings, subscription_ops) do
    initial_acc =
      bindings
      |> Map.keys()
      |> MapSet.new()

    subscription_ops
    |> Enum.reduce(initial_acc, fn
      {key, :put}, acc -> MapSet.put(acc, key)
      {key, :delete}, acc -> MapSet.delete(acc, key)
    end)
    |> MapSet.to_list()
  end

  # The wait the router makes for the other requests (see Hologram.Router.maybe_await_model/0).
  defp maybe_await_model do
    if Hologram.env() == :dev, do: LiveReload.await_model()

    :ok
  end

  # In dev a live reload may still be building the page's bundle: the render names the bundle, so
  # it waits for it, and asking for the page has it built next. This is what serves a page the
  # live reload could not tell was about to be visited, a path computed at runtime or a redirect,
  # with its current bundle.
  defp maybe_await_page_bundle(page_module) do
    if Hologram.env() == :dev do
      LiveReload.await_page(page_module)
    end
  end

  # A response for a logged-in user must not outlive the login on the device. The browser can keep a
  # page it left frozen in its back/forward cache, out of reach of a logout, and bring it back for
  # whoever presses Back next. So it is told to store nothing of the response, unless the page,
  # its middleware or the command set the caching itself on the server struct. A value a plug
  # ahead of Hologram set is replaced, which only ever makes it stricter. Only full page loads can be kept that
  # way; on the other responses, which are never stored, the header changes nothing.
  defp maybe_forbid_storing(conn, %Server{user_id: nil}), do: conn

  defp maybe_forbid_storing(conn, %Server{response_headers: %{"cache-control" => _value}}) do
    conn
  end

  defp maybe_forbid_storing(conn, _server) do
    Plug.Conn.put_resp_header(conn, "cache-control", "no-store")
  end

  # A tab that counts its batches in memory asks for an identity no other tab can hold. The one in
  # its page can't be that, since a browser can serve one cached page to two tabs. Nothing is
  # recorded: the signed statement is the whole of what makes the id usable.
  #
  # The tab shows the identity it holds, and the new one belongs to the same owner, so it can do no
  # more than that one could. Bound to the session alone, the writes the tab has queued would be
  # applied as whoever has signed in on that session since. An identity that no longer verifies
  # earns no new one, and the tab's writes wait for a reload, as they do after a 403.
  defp maybe_mint_replica(
         response,
         %{replica_id: presented_id, replica_token: presented_token},
         session_id,
         user_id
       )
       when is_binary(presented_id) and is_binary(presented_token) do
    case ReplicaIdentity.verified_subject(presented_token, presented_id, session_id, user_id) do
      {:ok, subject} ->
        replica_id = UUID.uuid4()

        Map.put(response, :replica, %{
          id: replica_id,
          token: ReplicaIdentity.issue_for(replica_id, subject)
        })

      {:error, _reason} ->
        Map.put(response, :replicaRefused, true)
    end
  end

  defp maybe_mint_replica(response, _payload, _session_id, _user_id), do: response

  # In dev a live reload builds the pages open in tabs first, and the page a tab shows is the page
  # it rendered last. A first page also renders the tab's document, which loads the app's assets, so
  # live reload can tell the tab about an asset change it missed. The document is noted after the
  # page: live reload keeps a tab's document only while it keeps the tab's page.
  defp maybe_note_page_rendered(nil, _page_module, _initial_page?), do: :ok

  defp maybe_note_page_rendered(instance_id, page_module, initial_page?) do
    if Hologram.env() == :dev do
      LiveReload.page_rendered(instance_id, page_module)

      if initial_page?, do: LiveReload.document_rendered(instance_id)
    end
  end

  # Stamped ahead of the announcement, so that the streams hearing of a change and the response
  # making it name the same tag. The response persists the new identity only later, so the tag is
  # made from the identity the run ends with.
  defp announce_identity_change(conn, pre_server, post_server) do
    if {pre_server.session_id, pre_server.user_id} ==
         {post_server.session_id, post_server.user_id} do
      conn
    else
      stamped_conn = Session.stamp_identity(conn)

      identity_tag =
        Session.identity_tag(stamped_conn, post_server.session_id, post_server.user_id)

      Realtime.maybe_announce_identity_change(pre_server, post_server, identity_tag)

      stamped_conn
    end
  end

  # Names the identity the reply leaves behind to a tab that follows another one, so the tab takes it
  # before it runs what the reply pushes. The tags are compared rather than the users before and
  # after the command, so a tab that missed an earlier change hears of it too. The plain JSON
  # spelling is a page's (see page_fields/1).
  defp maybe_put_identity(reply, %{identity_tag: nil}, _identity_tag, _user_id), do: reply

  defp maybe_put_identity(reply, %{identity_tag: identity_tag}, identity_tag, _user_id), do: reply

  defp maybe_put_identity(reply, client_identity, identity_tag, user_id) do
    identity = %{
      actorEntityId: Auth.canonical_id(user_id),
      actorUserId: Auth.owner_key(user_id),
      identityTag: identity_tag
    }

    {user_rows, log_id} =
      Renderer.try_session_user_rows(user_id, fn ->
        client_identity.model_hash == Model.hash()
      end)

    identity_with_row =
      if user_rows do
        Map.merge(identity, %{logId: log_id, userRow: user_rows})
      else
        identity
      end

    Map.put(reply, :identity, identity_with_row)
  end

  # Persists a handler-driven `server.user_id` change into the Phoenix session
  # (the opaque `:hologram_user_id` key) so later requests resolve the new
  # identity. No-op when unchanged, leaving the session - and any Set-Cookie -
  # untouched on the common path. Applied after the handler's own ops so
  # `server.user_id` stays the source of truth for the key.
  defp maybe_persist_user_id(conn, %Server{user_id: user_id}, %Server{user_id: user_id}) do
    conn
  end

  defp maybe_persist_user_id(conn, _pre_server, %Server{user_id: user_id}) do
    Session.put_user_id(conn, user_id)
  end

  # The policy a rendered page is sent with, replacing every one a plug ahead of Hologram left on the
  # connection, so the page carries exactly the policy the config describes. A browser enforces
  # every policy a response carries, so one left beside it, without the nonce, would block the page.
  defp maybe_put_content_security_policy(conn, nil, _csp_nonce), do: conn

  defp maybe_put_content_security_policy(conn, csp_directives, csp_nonce) do
    header_value = ContentSecurityPolicy.header_value(csp_directives, csp_nonce)

    other_resp_headers =
      Enum.reject(conn.resp_headers, fn {name, _value} -> name == "content-security-policy" end)

    Plug.Conn.put_resp_header(
      %{conn | resp_headers: other_resp_headers},
      "content-security-policy",
      header_value
    )
  end

  # The chunks a rendered page needs before it mounts: the ones it preloads for the struct types
  # its client code names, the ones its state needs, and the ones its self echoes need.
  defp page_chunk_digests(page_module, state_chunk_digests, self_echoes) do
    [
      ChunkRegistry.lookup_page(page_module),
      state_chunk_digests,
      ChunkRegistry.lookup_term(self_echoes)
    ]
    |> Enum.concat()
    |> Enum.uniq()
    |> Enum.sort()
  end

  # The fields describing a page that the first page's boot data and a navigation's payload share.
  # The acting user, the rows the render read, the point it read them at, the id of the log the
  # point is from and the node's rebuild seq are plain JSON, which the data layer reads as it is, so
  # they are nested as they are rather than serialized as terms.
  #
  # The acting user goes twice. As exact text (see Auth.owner_key/1), it names whose rows and queued
  # writes the browser holds, and two users of the same browser must stay apart there whatever their
  # ids. As the data layer reads it - a user entity's id, or nil for a user id no user entity can
  # have, like an app's own serial id - it is what the browser's rules and grants ask about, so they
  # answer such a session as the server does, a visitor.
  defp page_fields(%{
         chunk_digests: chunk_digests,
         mount_data: mount_data,
         page_digest: page_digest,
         self_echoes: self_echoes,
         sub_receipt_adds: sub_receipt_adds,
         sub_receipt_drops: sub_receipt_drops
       }) do
    %{
      actorEntityId: Auth.canonical_id(mount_data.actor_user_id),
      actorUserId: Auth.owner_key(mount_data.actor_user_id),
      chunks: chunk_digests,
      componentRegistry: serialize_to_fragment(mount_data.component_registry),
      pageDigest: page_digest,
      pageModule: serialize_to_fragment(mount_data.page_module),
      pageParams: serialize_to_fragment(mount_data.page_params),
      selfEchoes: serialize_to_fragment(self_echoes),
      subReceiptAdds: serialize_to_fragment(sub_receipt_adds),
      subReceiptDrops: serialize_to_fragment(sub_receipt_drops),
      syncCountTypes: mount_data.sync_count_types,
      syncCounts: mount_data.sync_counts,
      syncLazyKeys: mount_data.sync_lazy_keys,
      syncLogId: mount_data.sync_log_id,
      syncPoint: mount_data.sync_point,
      syncRebuildSeq: mount_data.sync_rebuild_seq,
      syncRows: mount_data.sync_rows
    }
  end

  defp process_command_result(command_result, server_struct, default_target) do
    case command_result do
      %Server{next_action: %Action{target: nil} = action} = updated_server_struct ->
        {updated_server_struct, %{action | target: default_target}}

      %Server{next_action: action} = updated_server_struct ->
        {updated_server_struct, action}

      _fallback ->
        {server_struct, nil}
    end
  end

  # Tells the client which identity this response leaves behind (see Session.identity_tag/1), so it
  # can tell when the user changed and stop restoring the pages it saved for the previous one.
  # Read after the session ops and the user id are applied, so it names the identity the browser
  # holds once it has the response.
  defp put_identity_tag_header(conn) do
    Plug.Conn.put_resp_header(conn, "hologram-identity-tag", Session.identity_tag(conn))
  end

  defp route_sync_request(conn) do
    with %{
           "instance_id" => instance_id,
           "number" => number,
           "ops" => spellings,
           "replaces" => replaced,
           "token" => spelled_token
         }
         when is_binary(instance_id) <- conn.body_params,
         {:ok, token} <- SyncRequest.parse_token(spelled_token),
         {:ok, request} <- SyncRequest.encode(number, replaced, spellings) do
      topic = Realtime.instance_announce_topic(instance_id)

      Phoenix.PubSub.broadcast(Hologram.PubSub, topic, {:sync_request, token, request})

      conn
      |> Plug.Conn.send_resp(204, "")
      |> Plug.Conn.halt()
    else
      _malformed -> send_text(conn, 400, "Bad Request")
    end
  end

  # Everything a page response does before it is a response: session, middleware, render,
  # subscription transition, broadcasts. Returns the connection with every decoration the run
  # accumulated already applied - headers, session and cookie operations, the user id - so the
  # caller only chooses what to send.
  #
  # A page must behave the same whichever form it is asked for, markup or data, which it only does
  # while there is one of these to run.
  defp run_page_lifecycle(
         initial_conn,
         page_module,
         params,
         client_claimed_sub_keys,
         renderer_opts
       ) do
    maybe_await_page_bundle(page_module)

    conn = Session.init(initial_conn)

    server_struct = %{
      Server.from(conn)
      | cid: "page",
        instance_id: renderer_opts[:instance_id]
    }

    middleware_server_struct =
      Context.with_actor(server_struct.user_id, fn ->
        Middleware.run(server_struct, page_module.__middleware__())
      end)

    if middleware_server_struct.status do
      # Middleware answered before anything was rendered - skip the render, still applying the
      # decorations accumulated by the steps that ran.
      ensure_valid_user_id!(middleware_server_struct)

      announced_conn = announce_identity_change(conn, server_struct, middleware_server_struct)

      {:terminal, decorate_conn(announced_conn, server_struct, middleware_server_struct),
       middleware_server_struct}
    else
      %{
        chunk_digests: state_chunk_digests,
        component_registry: component_registry,
        mount_data: mount_data,
        server_struct: rendered_server_struct,
        tree: rendered_tree
      } = Renderer.render_page(page_module, params, middleware_server_struct, renderer_opts)

      ensure_no_content_security_policy!(rendered_server_struct)
      ensure_no_content_type!(rendered_server_struct)
      ensure_valid_user_id!(rendered_server_struct)

      maybe_note_page_rendered(
        renderer_opts[:instance_id],
        page_module,
        renderer_opts[:initial_page?]
      )

      # Transition subscriptions before flushing broadcasts so a registry failure
      # (GenServer.call timeout) leaves no half-done state. flush_broadcasts is
      # effectively infallible, so once transition succeeds both side effects land.
      {sub_receipt_adds, sub_receipt_drops} =
        transition_subscriptions(rendered_server_struct, client_claimed_sub_keys)

      announced_conn = announce_identity_change(conn, server_struct, rendered_server_struct)

      # Snapshot self-echoes before flush_broadcasts/1 clears the queue. The renderer stays out of
      # them on purpose, so this Realtime-domain computation lives in the controller, which is also
      # why it is returned rather than written into the boot data here.
      self_echoes =
        Realtime.get_self_echoes(rendered_server_struct, rendered_server_struct.subscriptions)

      flushed_server_struct = Realtime.flush_broadcasts(rendered_server_struct)

      result = %{
        chunk_digests: page_chunk_digests(page_module, state_chunk_digests, self_echoes),
        component_registry: component_registry,
        mount_data: mount_data,
        self_echoes: self_echoes,
        sub_receipt_adds: sub_receipt_adds,
        sub_receipt_drops: sub_receipt_drops,
        tree: rendered_tree
      }

      {:rendered, decorate_conn(announced_conn, server_struct, flushed_server_struct), result}
    end
  end

  # Every decoration the run accumulated, whichever response the caller goes on to send. Headers
  # merge by key, so one the run set replaces a default the connection came with, like the
  # cache-control Plug puts on every response. A content type or a content security policy never
  # reaches here from a render or a command, which raise on either. The page data marker is put
  # after this by the send that owns it, so it wins. The identity tag goes last, so it is of the
  # identity the decorations leave.
  defp decorate_conn(conn, server_struct, final_server_struct) do
    conn
    |> Plug.Conn.merge_resp_headers(Map.to_list(final_server_struct.response_headers))
    |> apply_session_ops(final_server_struct.__meta__.session_ops)
    |> apply_cookie_ops(final_server_struct.__meta__.cookie_ops)
    |> maybe_persist_user_id(server_struct, final_server_struct)
    |> maybe_forbid_storing(final_server_struct)
    |> put_identity_tag_header()
  end

  # The chunk tags and the data model bundle's tag are script elements, so they carry the nonce only
  # when scripts are stamped.
  defp script_csp_nonce(renderer_opts) do
    nonced_elements = renderer_opts[:csp_nonced_elements] || []

    if "script" in nonced_elements, do: renderer_opts[:csp_nonce]
  end

  defp send_mutation_body_error(conn, reason) do
    {status, message} =
      case reason do
        :too_large -> {413, "Content Too Large"}
        :timeout -> {408, "Request Timeout"}
        :invalid -> {400, "body must be a JSON object"}
      end

    conn
    |> Plug.Conn.put_status(status)
    |> Controller.text(message)
    |> Plug.Conn.halt()
  end

  # Transport only: what a batch becomes is Hologram.Mutation's, the spelling of its answer
  # included - so that a repeated batch is answered with what its first arrival produced, only the
  # grants it names read again.
  defp send_mutation_response(conn) do
    response =
      case Mutation.run(conn.body_params, Server.from(conn)) do
        {:ok, answer} ->
          Controller.json(conn, answer)

        {:invalid, message} ->
          conn
          |> Plug.Conn.put_status(400)
          |> Controller.text(message)
      end

    Plug.Conn.halt(response)
  end

  # Marks a response as carrying page data, so the client can tell one from a response a page's
  # middleware wrote itself. Status alone cannot: middleware is free to answer 200 with a body of
  # its own, which is a page's answer rather than a page.
  defp send_page_data(conn, payload) do
    conn
    |> Plug.Conn.put_resp_header("hologram-page-data", "true")
    |> send_json(payload)
  end

  # Sends the payload as JSON through Jason, whatever JSON library the app's Phoenix is configured
  # with: the serialized terms the payload nests are fragments only Jason can write.
  defp send_json(conn, payload) do
    body = Jason.encode_to_iodata!(payload)

    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(conn.status || 200, body)
  end

  # What a page's middleware answered, in the form the client can act on.
  #
  # A redirect is data, because a redirect cannot survive the trip: the fetch this answers either
  # follows it out of sight or is refused its Location. Everything else is sent as it stands, status
  # and all, since those are dead ends rather than navigations - the client hands the path to the
  # browser, which shows exactly what a typed-in URL would have shown. Keeping the real status is
  # also what keeps a denial legible to logs and proxies rather than reading as success.
  defp send_terminal_page_data(conn, %Server{status: status} = server)
       when status >= 300 and status < 400 do
    case server.response_headers["location"] do
      nil ->
        send_response(conn, server)

      to ->
        # The headers travel even though the redirect itself does not: they were applied with the
        # run's other decorations, and middleware that sets one alongside a redirect means it for
        # the response. Location is left behind, since the payload carries the target and a
        # location on the 200 this sends would name somewhere the client is not going. The content
        # type is left behind with it, since it labeled a body that does not travel and this sends
        # JSON.
        conn
        |> Plug.Conn.delete_resp_header("location")
        |> Plug.Conn.delete_resp_header("content-type")
        |> send_page_data(build_page_data_payload(resolve_redirect_target(to)))
    end
  end

  defp send_terminal_page_data(conn, %Server{} = server) do
    send_response(conn, server)
  end

  defp send_text(conn, status, text) do
    conn
    |> Plug.Conn.put_status(status)
    |> Controller.text(text)
    |> Plug.Conn.halt()
  end

  # A term travels as a nested JSON value rather than as a JSON string holding one: the client then
  # parses the response once, and no quote inside the term is escaped on the way.
  defp serialize_to_fragment(term) do
    serialized = Serializer.serialize!(term)
    Jason.Fragment.new(serialized)
  end

  defp refresh_unless_tombstoned(receipt, instance_id, session_id, authorizing_user_id) do
    if tombstoned?(receipt, instance_id, session_id, authorizing_user_id) do
      []
    else
      fresh_token =
        Receipt.issue(receipt.channel, receipt.cid, instance_id, authorizing_user_id)

      [
        {{{receipt.channel, receipt.cid}, authorizing_user_id},
         {receipt.channel, receipt.cid, fresh_token}}
      ]
    end
  end

  defp same_site_to_string(:lax), do: "Lax"

  defp same_site_to_string(:none), do: "None"

  defp same_site_to_string(:strict), do: "Strict"

  defp same_site_to_string(nil), do: nil

  defp tombstone_at_or_after?(key, threshold) do
    case :ets.lookup(Tombstone.ets_table_name(), key) do
      [{^key, tombstone_at}] -> tombstone_at >= threshold
      [] -> false
    end
  end

  defp tombstoned?(receipt, instance_id, session_id, authorizing_user_id) do
    identities = [
      {:instance, instance_id},
      {:session, session_id},
      {:user, authorizing_user_id}
    ]

    identities
    |> Enum.reject(fn {_kind, id} -> is_nil(id) end)
    |> Enum.any?(fn identity ->
      binding_key = Tombstone.key({identity, receipt.channel, receipt.cid})
      channel_key = Tombstone.key({identity, receipt.channel})

      tombstone_at_or_after?(binding_key, receipt.created_at) or
        tombstone_at_or_after?(channel_key, receipt.created_at)
    end)
  end

  # Called after a successful page render. Reconciles the registry's binding
  # set for this instance against the union of `put_subscription` calls
  # accumulated across the page-render tree (page + layout + component init/3).
  # `client_claimed_sub_keys` is `[]` for the initial render and the keys the
  # client claims to currently hold for subsequent navigations.
  # `authorizing_user_id` is `nil` until the auth gate is wired.
  #
  # Drops here are intentionally NOT tombstoned (unlike `apply_subscription_deltas/1`,
  # the explicit-removal path). This is the high-frequency cleanup path (every
  # navigation), and a drop means only "the new page didn't re-declare this
  # binding", not an authoritative revocation - tombstoning every navigation
  # would both explode tombstone volume and, via the `created_at` threshold,
  # reject the snapshot-restored receipt a prior page still relies on when the
  # user navigates back. Authoritative removal stays on the explicit-delete
  # path.
  defp transition_subscriptions(server, client_claimed_sub_keys)

  defp transition_subscriptions(%Server{instance_id: nil}, _client_claimed_sub_keys), do: {[], []}

  defp transition_subscriptions(
         %Server{instance_id: instance_id, subscriptions: subscriptions} = server,
         client_claimed_sub_keys
       ) do
    {add_keys, drop_keys} =
      SubscriptionRegistry.diff_sub_keys(subscriptions, client_claimed_sub_keys)

    # Addressed to the connection rather than applied here, since another node may hold
    # it. Nothing is awaited: the diff above needed no registry read, and a miss is
    # legitimate on an initial render, where no connection exists yet and the receipts
    # ride this response into the handshake.
    topic = Realtime.instance_announce_topic(instance_id)
    envelope = {:replace_subscriptions, subscriptions, server.user_id}

    Phoenix.PubSub.broadcast(Hologram.PubSub, topic, envelope)

    {build_receipts(add_keys, server), drop_keys}
  end

  defp validate_csrf_token(conn) do
    with {:ok, client_token} <- get_csrf_token_from_header(conn),
         {:ok, session_token} <- get_csrf_token_from_session(conn),
         true <- CSRFProtection.validate_token(session_token, client_token) do
      true
    else
      _fallback -> false
    end
  end
end
