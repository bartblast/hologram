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
  alias Hologram.Entity.Validator
  alias Hologram.LiveReload
  alias Hologram.LiveReload.Diagnostic
  alias Hologram.Migration.History
  alias Hologram.Migrator.Dev
  alias Hologram.Migrator.DevNotice
  alias Hologram.Page
  alias Hologram.Realtime
  alias Hologram.Realtime.Handshake
  alias Hologram.Realtime.InstanceToken
  alias Hologram.Realtime.Receipt
  alias Hologram.Realtime.RemovalNotes
  alias Hologram.Realtime.SSE
  alias Hologram.Realtime.SubscriptionRegistry
  alias Hologram.Realtime.Tombstone
  alias Hologram.Reflection
  alias Hologram.Router.PageModuleResolver
  alias Hologram.Router.PathSegment
  alias Hologram.Runtime.CappedProcess
  alias Hologram.Runtime.ContentSecurityPolicy
  alias Hologram.Runtime.Cookie
  alias Hologram.Runtime.CSRFProtection
  alias Hologram.Runtime.Deserializer
  alias Hologram.Runtime.PlugConnUtils
  alias Hologram.Runtime.RegexLimitError
  alias Hologram.Runtime.ReplicaIdentity
  alias Hologram.Runtime.RequestBody
  alias Hologram.Runtime.Serializer
  alias Hologram.Runtime.Session
  alias Hologram.Server
  alias Hologram.Server.Middleware
  alias Hologram.Sync.Frame
  alias Hologram.Sync.Request, as: SyncRequest
  alias Hologram.Template.Renderer
  alias Hologram.WriteBatch
  alias Hologram.WriteBatch.Body, as: WriteBatchBody
  alias Phoenix.Controller
  alias Plug.Conn.WrapperError

  # The response headers that belong to the body middleware or a page's init/3 meant to send: the ones
  # that describe it, and the policy of that response. They are dropped when another body is sent in
  # its place, an error page or a command's reply.
  @body_headers [
    "content-digest",
    "content-disposition",
    "content-encoding",
    "content-length",
    "content-location",
    "content-md5",
    "content-range",
    "content-security-policy",
    "content-type",
    "etag",
    "last-modified",
    "repr-digest"
  ]

  # A body of a command or a sync request smaller than this is decoded in the request's process, since
  # even the densest JSON of its size takes only a few MB.
  @max_inline_body_size 100_000

  # How many bytes the body of a command may take.
  @max_command_size 8_000_000

  @typedoc """
  A connection carrying a Hologram command. Its body is unread, or, when it came with a JSON content
  type, already parsed by `Plug.Parsers` into body_params of `%{"_json" => [version, data]}`.
  """
  @type command_conn :: %Plug.Conn{body_params: map | Plug.Conn.Unfetched.t()}

  @typedoc """
  A connection carrying what a client asks of its sync session. Its body is unread, or, when it came
  with a JSON content type, already parsed by `Plug.Parsers` into body_params.
  """
  @type sync_conn :: %Plug.Conn{body_params: map | Plug.Conn.Unfetched.t()}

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
  digests of the build and of its chunks, the mount data and the realtime bookkeeping, every term
  among them in Hologram's term format as a nested JSON value. Without the tree, which the markup
  itself is. The document-wide values a navigation already has join them: the asset manifest, the
  CSRF token, the identity tag (see `Hologram.Runtime.Session.identity_tag/1`), the instance id
  with its token (see `Hologram.Realtime.InstanceToken`), the data layer's replica id with the
  token proving it was minted for this session, and the sealed statement of the user (see
  `Hologram.Runtime.Session.seal_user/1`).
  """
  @spec build_boot_data(map) :: map
  def build_boot_data(
        %{
          csrf_token: csrf_token,
          identity_tag: identity_tag,
          instance_id: instance_id,
          instance_token: instance_token,
          replica_id: replica_id,
          replica_token: replica_token,
          user_seal: user_seal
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
      instanceToken: instance_token,
      replicaId: replica_id,
      replicaToken: replica_token,
      userSeal: user_seal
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

  The digest of the whole build and the one of its chunks (see
  `Hologram.Assets.ChunkRegistry.lookup_build_digest/0` and
  `Hologram.Assets.ChunkRegistry.lookup_chunks_digest/0`) name the build that served the page, which
  can be newer than the one the client's document came from. When the build's runtime defines other
  manually ported Elixir functions than the client's, the payload also carries the names of the build's
  (see `Hologram.Assets.ChunkRegistry.lookup_ported_functions/0`). The client loads the page as a new
  document when its runtime lacks one of them, since the page's code can call it.

  An error page's payload also carries the page that was asked for, its module and params, which tell
  the client that an error page is shown in that page's place. One shown for an exception carries the
  exception's text too, in dev and test, when the client shows errors in the page (see
  `Hologram.client_error_overlay?/0`): the lines `Hologram.LiveReload.Diagnostic` reads it into.

  Every value but the tree and the exception's text travels in Hologram's term format, as a nested
  JSON value the client's reader walks once the response is parsed, so nothing in the payload is
  evaluated as code. The tree holds only elements, text, comments and the doctype, which is a closed
  vocabulary with no Elixir semantics in it, so it rides as plain JSON the client reads as it is. So
  does the exception's text, which is only strings.

  A redirect is a payload of its own, since a client-side navigation cannot be answered with a real
  one: a `fetch` following redirects consumes the 302 invisibly, and one set to leave it alone gets
  a response whose Location it is not allowed to read. Carrying the target as data is what lets the
  client go there without reloading the document, which is the whole point of navigating in the
  first place. The target's own page module rides along, resolved server-side, which tells the client
  that the target is one of the app's pages, whose data it can ask for at the target's address. A
  target no page owns carries no module, and the client hands it to the browser. The params are there
  for the client of an earlier release, which reads them along with the module.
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
  def build_page_data_payload(%{ported_functions: ported_functions, tree: tree} = fields) do
    fields
    |> page_fields()
    |> Map.merge(%{tree: Renderer.encode_tree(tree), type: "page"})
    |> put_ported_functions(ported_functions)
  end

  @doc """
  Resolves a redirect target into the page it names, so the client can tell a target that is one of
  the app's pages, whose data it can ask for, from one to hand to the browser.

  Uses the same resolution the router uses for an incoming request, which is what keeps a redirect
  landing on the page a browser would have landed on. Params come from both places a page can carry
  them, the path and the query string, resolved the way an incoming request's are: a path param wins
  over a query param of the same name, a missing param takes its default, and the values are cast
  the way the page declares them. A query param the page does not declare is left out rather than
  refused, since a redirect URL can carry params meant for something other than the page.

  A target no page owns - an external URL, or a path the framework itself serves - resolves to no
  module, leaving the client to hand it to the browser.

  A relative target is resolved against the given path and query string, the way a browser resolves
  a Location header against the address that answered with it, and the resolved one is returned. The
  client can't do that itself, since the address it is at is the one of the page being left. Any
  other target is returned as given.
  """
  @spec resolve_redirect_target(String.t(), String.t(), String.t()) ::
          {:redirect, String.t(), module | nil, map | nil}
  def resolve_redirect_target(target, base_path, base_query_string) do
    to = resolve_relative_url(target, base_path, base_query_string)

    %URI{host: host, path: path, query: query, scheme: scheme} = URI.parse(to)

    # Only a target that names no host of its own can be one of this app's pages. The same path
    # can exist here and elsewhere, so resolving by path alone would answer a redirect to another
    # origin with a local page, keeping the client where it was told to leave.
    #
    # The resolver answers false, not nil, when no page owns the path.
    page_module =
      is_nil(host) && is_nil(scheme) && path && PageModuleResolver.resolve(path)

    if page_module do
      # Undeclared query params are left out of the params, but stay in the URL, since that is
      # what the browser is given.
      params = resolve_page_params(path, query || "", page_module)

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
    route_segments = String.split(page_module.__route__(), "/", trim: true)
    url_path_segments = String.split(url_path, "/", trim: true)

    route_segments
    |> Enum.zip(url_path_segments)
    |> Enum.reduce([], fn
      {":" <> key, value}, acc ->
        [{key, PathSegment.decode(value)} | acc]

      _non_param_segment, acc ->
        acc
    end)
    |> Enum.into(%{})
  end

  @doc """
  Handles HTTP POST command requests by building JSON response.

  Reads the body itself, since the client sends it with no content type and Plug.Parsers leaves it
  unread, and decodes it only once the CSRF token checks out. A tab opened before a deploy that
  brought this sends a content type, so its body comes parsed and isn't read again. Answers 413 when
  the body is over the limit, takes too much memory to decode or holds too many regexes or too many
  bytes of them, with a header that tells it from a proxy's 413 and a text that names the limit, 408
  when the body stopped arriving (unless the web server raises or closes the connection first), and
  400 when it isn't JSON or doesn't spell a command the client can send. In dev, answers 503 while the dev database isn't in step with the code (see
  `Hologram.Migrator.DevNotice.paused?/0`), which takes precedence over the CSRF check and those body
  errors.

  ## Parameters

    * `initial_conn` - The Plug.Conn struct representing the HTTP request

  ## Returns

  The updated and halted Plug.Conn struct with the JSON response and the applied headers, session
  changes and cookies.

  A command that middleware ended with a redirect or a 2xx status gets a command's JSON reply too,
  sent with the status 200. It has no action, and the redirect's target is described in its
  `redirect` field, since the client's `fetch` would follow a real redirect out of sight. Any other
  response of middleware is sent as it stands, unless middleware changed subscriptions: then the
  JSON reply, which carries their receipts, takes the place of its body, with the status kept and a
  `hologram-command-reply` header that marks it. A 1xx, or a 304 without a `location` header, can't
  carry a body, so it is always sent as it stands, and its subscription changes are dropped.
  """
  @spec handle_command_request(command_conn()) :: Plug.Conn.t()
  def handle_command_request(initial_conn) do
    # The body is read, and the data model waited for, before anything else, for the reasons
    # handle_write_request/1 gives.
    {outcome, body_or_reason, conn_after_read} = read_command_body(initial_conn)

    maybe_await_model()

    # Read before the session, so that a command whose tab moved to another page after this point is
    # refused its subscription changes (see apply_subscription_deltas/2). It rides the conn to where
    # the server struct is built, and the struct's metadata from there.
    started_at = System.system_time(:millisecond)
    RemovalNotes.start()

    initialized_conn =
      conn_after_read
      |> PlugConnUtils.init_conn()
      |> Plug.Conn.put_private(:hologram_command_started_at, started_at)

    conn = Session.init(initialized_conn)

    cond do
      # Checked once the wait is over, since a live reload pass changes the status.
      DevNotice.paused?() ->
        DevNotice.refuse(conn)

      # A session that was reset fails the check, since the token went with it, and Session.init/1
      # has minted a new session ID by now: the client learns of the new identity here.
      not validate_csrf_token(conn) ->
        refuse_csrf(conn, Session.get_session_id(initialized_conn) != nil)

      outcome == :error ->
        send_command_body_error(conn, body_or_reason)

      # Decoded last, so that a request with no valid token costs only its bytes.
      true ->
        case read_command_payload(body_or_reason) do
          {:ok, payload} -> handle_command_payload(conn, payload)
          {:error, reason} -> send_command_body_error(conn, reason)
        end
    end
  end

  # Whether the payload names a command the way the client does: by a page or component module, an
  # atom name, a params map and the target's cid.
  defp command_payload?(%{module: module, name: name, params: params, target: target})
       when is_atom(name) and is_map(params) and not is_struct(params) and is_binary(target) do
    Reflection.component?(module) || Reflection.page?(module)
  end

  defp command_payload?(_payload), do: false

  defp handle_command_payload(conn, payload) do
    %{
      instance_id: instance_id,
      module: module,
      name: name,
      params: params,
      sub_receipts: sub_receipts,
      target: target
    } = payload

    # The identity the tab follows and the model and sync protocol its bundle is of, which a tab
    # with no data layer doesn't send.
    client_identity = %{
      data_model_digest: Map.get(payload, :data_model_digest),
      identity_tag: Map.get(payload, :identity_tag),
      protocol_version: Map.get(payload, :protocol_version)
    }

    if caller_owns_instance_id?(conn, instance_id, Map.get(payload, "instance_token")) do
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
      # The tab's instance may have been established under another identity than the caller's, so
      # this reply can be where the client learns the user changed.
      conn
      |> put_identity_tag_header()
      |> forbid("instance_id cross-check failed")
    end
  end

  defp read_command_body(%{body_params: %{"_json" => parsed_json}} = conn) do
    {:ok, {:parsed, parsed_json}, conn}
  end

  defp read_command_body(conn) do
    case RequestBody.read(conn, @max_command_size) do
      {:ok, body, new_conn} -> {:ok, {:raw, body}, new_conn}
      {:error, reason, new_conn} -> {:error, reason, new_conn}
    end
  end

  # A body that spells no term, or holds a value the client can't send, is malformed, and so is a
  # payload that doesn't have a command's shape.
  defp read_command_payload(source) do
    with {:ok, payload} <- decode_command(source),
         true <- client_payload?(payload, :sub_receipts, &is_binary/1),
         true <- command_payload?(payload) do
      {:ok, payload}
    else
      {:error, reason} -> {:error, reason}
      false -> {:error, :malformed}
    end
  rescue
    error in RegexLimitError ->
      {:error, error.reason}

    exception ->
      log_undecodable_body(exception, __STACKTRACE__)
      {:error, :malformed}
  end

  defp decode_command({:raw, body} = source) when byte_size(body) < @max_inline_body_size do
    deserialize_command(source)
  end

  # How big a body Plug.Parsers parsed was isn't known, so it always gets the memory cap.
  defp decode_command(source) do
    max_memory = CappedProcess.max_decode_memory()

    case CappedProcess.run(fn -> deserialize_command(source) end, max_memory) do
      {:ok, result} -> result
      {:error, :memory_limit} -> {:error, :memory_limit}
    end
  end

  defp deserialize_command({:raw, body}) do
    case Jason.decode(body) do
      {:ok, parsed_json} -> deserialize_command({:parsed, parsed_json})
      {:error, _reason} -> {:error, :invalid}
    end
  end

  defp deserialize_command({:parsed, parsed_json}) do
    {:ok, Deserializer.deserialize(parsed_json)}
  end

  # Returns true when the request carries the token of the `instance_id`, and
  # either the registry has no entry for it (the instance hasn't attached yet,
  # its SSE process died and was GC'd, or another node holds it) or the entry's
  # recorded `{session_id, user_id}` matches the caller's current session.
  # Returns false when the token isn't the instance's, or when an entry exists
  # but its identity doesn't match (post-logout stale state).
  defp caller_owns_instance_id?(conn, instance_id, instance_token) do
    instance_ownership(conn, instance_id, instance_token) == :owned
  end

  # The same session under another user is a login or logout the stream hasn't recorded yet, rather
  # than a caller claiming somebody else's tab.
  defp instance_ownership(conn, instance_id, instance_token) do
    if InstanceToken.valid?(instance_token, instance_id) do
      registered_instance_ownership(conn, instance_id)
    else
      :foreign
    end
  end

  # The registry only knows the instances whose streams this node holds.
  defp registered_instance_ownership(conn, instance_id) do
    session_id = Session.get_session_id(conn)
    user_id = Session.get_user_id(conn)

    case SubscriptionRegistry.identity_of(instance_id) do
      nil -> :owned
      {^session_id, ^user_id} -> :owned
      {^session_id, _other_user_id} -> :user_changed
      _other_identity -> :foreign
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

    initial_server_struct = Server.from(conn)

    server_struct = %{
      initial_server_struct
      | cid: target,
        instance_id: instance_id,
        params: params,
        subscriptions: target_subscriptions,
        __meta__: %{
          initial_server_struct.__meta__
          | command_started_at: conn.private.hologram_command_started_at
        }
    }

    # Middleware acts on behalf of the session for the same reason the command below does, so it
    # runs under the same actor - the user the request ARRIVED with, since a step that changes
    # identity changes it for the work after it rather than for its own execution.
    middleware_server_struct =
      Context.with_actor(server_struct.user_id, fn ->
        Middleware.run(server_struct, module.__middleware__())
      end)

    if middleware_server_struct.status do
      # Middleware produced a terminal response - skip the command and answer it,
      # still applying the subscription changes and the decorations, and sending
      # the broadcasts, accumulated by the steps that ran.
      answer_ended_command(
        conn,
        server_struct,
        middleware_server_struct,
        bindings,
        client_identity
      )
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

      # Goes first, since the messages of the other checks are for a response without a status.
      ensure_no_status!(processed_server_struct, module)
      ensure_no_content_security_policy!(processed_server_struct)
      ensure_no_content_type!(processed_server_struct)
      ensure_valid_user_id!(processed_server_struct)

      # Apply subscription deltas before flushing broadcasts so a registry
      # failure (GenServer.call timeout) leaves no half-done state.
      # flush_broadcasts is effectively infallible, so once apply succeeds both
      # side effects land.
      {sub_receipt_adds, sub_receipt_drops, sub_receipt_drops_refused, applied_subscription_ops} =
        apply_subscription_deltas(processed_server_struct, bindings)

      announced_conn = announce_identity_change(conn, server_struct, processed_server_struct)

      # Goes before flush_broadcasts/1, which clears the queue.
      {self_echo_channels, self_echoes} =
        command_self_echoes(processed_server_struct, bindings, applied_subscription_ops)

      flushed_server_struct = Realtime.flush_broadcasts(processed_server_struct)

      decorated_conn = decorate_conn(announced_conn, server_struct, flushed_server_struct)

      send_command_reply(decorated_conn, flushed_server_struct, client_identity, %{
        next_action: next_action,
        redirect: nil,
        self_echo_channels: self_echo_channels,
        self_echoes: self_echoes,
        sub_receipt_adds: sub_receipt_adds,
        sub_receipt_drops: sub_receipt_drops,
        sub_receipt_drops_refused: sub_receipt_drops_refused
      })
    end
  end

  defp handle_validated_write_request(conn) do
    instance_id = conn.body_params["instance_id"]
    instance_token = conn.body_params["instance_token"]
    ownership = registered_instance_ownership(conn, instance_id)

    cond do
      not InstanceToken.valid?(instance_token, instance_id) ->
        Logger.warning("write request instance token check failed")
        answer_write_conflict(conn)

      ownership == :foreign ->
        forbid(conn, "instance_id cross-check failed")

      ownership == :user_changed or not batch_of_session_user?(conn) ->
        answer_write_conflict(conn)

      not replica_identity_verified?(conn) ->
        forbid(conn, "replica identity check failed")

      true ->
        send_write_response(conn)
    end
  end

  @doc """
  Handles the dev database notice's HTTP POST asking for a generator run: brings the dev database,
  the migration draft and the data model in step, as mix holo.db.migrate does (see
  `Hologram.Migrator.Dev.run/0`), and answers with what happened as JSON (see
  `dev_database_run_reply/2`). Dev only: the router answers 404 elsewhere.

  Answers 403 when the CSRF token doesn't check out, before running anything, as a refused command
  is answered: a tab whose browser moved to another session of the same user gets that session's
  token, and one whose browser moved to another user is told the user changed. Waits for the data
  model a live reload holds first (see `Hologram.LiveReload.await_model/0`), runs in the request
  process, then has the tabs told what the dev database's status now says (see
  `Hologram.LiveReload.database_status_changed/0`), a failed run's too, which can store a
  mismatch, as when its index repair raises. Never stored.
  """
  @spec handle_dev_database_run_request(Plug.Conn.t()) :: Plug.Conn.t()
  def handle_dev_database_run_request(initial_conn) do
    conn = PlugConnUtils.init_conn(initial_conn)

    if validate_csrf_token(conn) do
      LiveReload.await_model()

      result = Dev.run()

      # Tells the stored status, which a run that failed before storing one leaves as it was.
      LiveReload.database_status_changed()

      conn
      |> Plug.Conn.put_resp_header("cache-control", "no-store")
      |> send_json(dev_database_run_reply(result, Dev.stored_status()))
      |> Plug.Conn.halt()
    else
      # The run starts no session, so the request's own session is the one it leaves.
      refuse_csrf(conn, Session.get_session_id(conn) != nil)
    end
  end

  @doc """
  Handles the dev database notice's HTTP GET asking whether the dev database is in step: answers
  `{"in_step": true}` or `{"in_step": false}` as JSON, from the status the dev server last stored
  (see `Hologram.Migrator.Dev.stored_status/0`), so it reads no database. Dev only: the router
  answers 404 elsewhere. Never stored, since it is only true at the moment it is sent.
  """
  @spec handle_dev_database_status_request(Plug.Conn.t()) :: Plug.Conn.t()
  def handle_dev_database_status_request(conn) do
    conn
    |> Plug.Conn.put_resp_header("cache-control", "no-store")
    |> send_json(%{in_step: Dev.stored_status() == :in_step})
    |> Plug.Conn.halt()
  end

  @doc """
  Returns the JSON reply to the dev database notice's run request for the given result of a
  generator run (see `Hologram.Migrator.Dev.run/5`) and the dev database status stored once it
  returned (see `Hologram.Migrator.Dev.stored_status/0`). Nothing to do answers done, as the notice
  shows both alike. A question carries its path, relative to the working directory, and line, and a
  failure the first line of its reason.

  A run that was done or had nothing to do answers done only when the stored status is in step,
  since the notice reloads the page on done. A status stored meanwhile for a newer data model, as by
  a live reload pass beside the run, can say otherwise: a mismatch answers changed, which a run
  for the newer model brings in step, and out of step or rebuild needed answer as those results do.
  """
  @spec dev_database_run_reply(Dev.run_result(), Dev.status()) ::
          %{atom => String.t() | pos_integer}
  def dev_database_run_reply(result, stored_status)

  def dev_database_run_reply(result, stored_status) when result in [:done, :nothing_to_do] do
    case stored_status do
      :in_step -> %{result: "done"}
      :mismatch -> %{result: "changed"}
      status -> dev_database_run_reply(status, stored_status)
    end
  end

  def dev_database_run_reply({:question, path, line}, _stored_status) do
    %{result: "question", path: Path.relative_to_cwd(path), line: line}
  end

  def dev_database_run_reply({:failed, reason}, _stored_status) do
    [first_line | _lines] = String.split(reason, "\n", parts: 2)
    %{result: "failed", reason: first_line}
  end

  def dev_database_run_reply(:out_of_step, _stored_status), do: %{result: "out_of_step"}

  def dev_database_run_reply(:rebuild_needed, _stored_status), do: %{result: "rebuild_needed"}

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

    params = resolve_page_params(conn.request_path, conn.query_string, page_module)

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
      client_replica_id: client_replica_id(conn.req_cookies["hologram_replica"]),
      csp_directives: csp_directives,
      csp_nonce: csp_nonce,
      csp_nonced_elements: ContentSecurityPolicy.nonced_elements(csp_directives),
      csrf_token: masked_csrf_token,
      initial_page?: true,
      instance_id: instance_id,
      instance_token: InstanceToken.issue(instance_id),
      replica_id: replica_id
    ]

    handle_page_request(conn_with_session, page_module, params, [], renderer_opts)
  end

  # Public for tests so they can drive a page render with a known instance_id
  # without going through the auto-generating `handle_initial_page_request/2`.
  @doc false
  @spec handle_page_request(Plug.Conn.t(), module, map, [{any, String.t()}], keyword) ::
          Plug.Conn.t()
  def handle_page_request(
        initial_conn,
        page_module,
        params,
        client_claimed_sub_keys,
        renderer_opts
      ) do
    answer_page_request(
      initial_conn,
      page_module,
      params,
      client_claimed_sub_keys,
      renderer_opts,
      &build_initial_page_response(&1, renderer_opts)
    )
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

  Answers 403 when the request doesn't carry the token of its instance (see
  `Hologram.Realtime.InstanceToken`).

  A request with no session is answered 401, except one that comes with an empty session and the
  user seal of a visitor with no session entries (see `Hologram.Runtime.Session.seal_user/1`). That
  one starts a session, so that a visitor's tab whose browser lost its session gets its stream and
  can send its writes. A sign-in answered while such a handshake is on its way is replaced by it.
  """
  @spec handle_sse_handshake_request(Plug.Conn.t()) :: Plug.Conn.t()
  def handle_sse_handshake_request(initial_conn) do
    conn = PlugConnUtils.init_conn(initial_conn)

    # The seal is checked before the payload is read, so that a request with neither a session nor a
    # seal that lets it start one costs next to nothing.
    if Session.get_session_id(conn) || may_start_visitor_session?(conn) do
      case read_payload(conn, :receipts, &is_binary/1) do
        {:ok, payload} -> handle_sse_handshake_payload(conn, payload)
        :error -> send_text(conn, 400, "Bad Request")
      end
    else
      conn
      |> Plug.Conn.send_resp(401, "Unauthorized")
      |> Plug.Conn.halt()
    end
  end

  # Not compared with the identity the registry holds, since a tab reconnects with a handshake after
  # its session changed too.
  defp handle_sse_handshake_payload(conn, payload) do
    instance_token = Map.get(payload, "instance_token")

    if InstanceToken.valid?(instance_token, payload.instance_id) do
      session_started? = Session.get_session_id(conn) == nil
      conn_with_session = if session_started?, do: start_handshake_session(conn), else: conn

      answer_sse_handshake(conn_with_session, payload, session_started?)
    else
      forbid(conn, "SSE handshake instance token check failed")
    end
  end

  # The CSRF token goes in with the session: the tab's next write, sent with the token of the session
  # it lost, is then refused with this one's and writes no session of its own.
  defp start_handshake_session(conn) do
    {conn_with_csrf_token, _tokens} = CSRFProtection.ensure_tokens(conn)

    Session.init(conn_with_csrf_token)
  end

  # Whether the page that sent the request acts for a visitor with no session entries, whom a new
  # session stands for as well as the lost one did. It can't stand for a signed-in user, or for a
  # visitor the app kept something about.
  defp may_start_visitor_session?(conn) do
    Plug.Conn.get_session(conn) == %{} and
      Session.compare_user_seal(conn, get_user_seal(conn)) == :same_user
  end

  defp answer_sse_handshake(conn, payload, session_started?) do
    session_id = Session.get_session_id(conn)
    current_user_id = Session.get_user_id(conn)

    %{instance_id: instance_id, receipts: receipts} = payload

    # Read before the receipts are checked, since the stream works out from it which removals the
    # check could have missed (see Handshake.redeem/2).
    checked_at = System.system_time(:millisecond)

    {validated_bindings, refreshed_receipts} =
      verify_and_refresh_receipts(receipts, instance_id, session_id, current_user_id)

    handshake_id = UUID.uuid4()
    expires_at = checked_at + Handshake.stash_ttl_ms()

    Handshake.insert(
      handshake_id,
      validated_bindings,
      {instance_id, session_id, current_user_id},
      expires_at
    )

    # Who the stream will serve, as the cookie says: the cookie can lag an identity change the
    # tab has already heard of, or tell the tab of one it never heard of. And a replica pair for
    # this session, as a page render mints one, for a tab that needs a pair of its own, or one to
    # switch to. A tab on an older bundle can show the pair it holds, and is answered about it too
    # (see maybe_mint_replica/4).
    session_replica_id = UUID.uuid4()

    response =
      maybe_mint_replica(
        %{
          actorEntityId: Auth.canonical_id(current_user_id),
          actorKey: Auth.actor_key(current_user_id),
          handshakeId: handshake_id,
          heartbeatIntervalMs: SSE.heartbeat_interval_ms(conn),
          identityTag: Session.identity_tag(conn),
          refreshedReceipts: serialize_to_fragment(refreshed_receipts),
          sessionReplica: %{
            id: session_replica_id,
            token: ReplicaIdentity.issue(session_replica_id, session_id, current_user_id)
          },
          # The client asks for a session again only once it knows that the browser kept this one.
          sessionStarted: session_started?
        },
        payload,
        session_id,
        current_user_id
      )

    conn
    |> send_json(response)
    |> Plug.Conn.halt()
  end

  @doc """
  Handles a request for a page the client navigated to, answering with the page described as data
  for a client that renders it itself.

  Runs the same lifecycle the initial request runs - session, middleware, render, subscription
  transition, broadcasts - and differs only in what it sends back, so a page behaves the same way
  however it is reached. The request is a POST to the page's own address, and the server struct has
  `:get` as its method, as on a full page load.

  A tab of another build - another data model or sync protocol - is answered 409 with no page
  before anything runs, since the rows a page carries would be filed under the tab's model. The
  client loads the page as a new document then, which comes with this build's bundle.

  A request without the token of its instance (see `Hologram.Realtime.InstanceToken`) is answered 403,
  and the client loads the page as a new document too.
  """
  @spec handle_subsequent_page_request(Plug.Conn.t(), module) :: Plug.Conn.t()
  def handle_subsequent_page_request(initial_conn, page_module) do
    conn = PlugConnUtils.init_conn(initial_conn)

    case read_payload(conn, :client_claimed_sub_keys, &sub_key?/1) do
      {:ok, payload} -> handle_page_request_payload(conn, page_module, payload)
      :error -> send_text(conn, 400, "Bad Request")
    end
  end

  defp handle_page_request_payload(conn, page_module, payload) do
    {instance_id, client_claimed_sub_keys, client_build, prefetch?, client_replica_id,
     switch_number, last_grant, ported_functions_digest} =
      extract_page_request_payload(payload)

    instance_token = Map.get(payload, "instance_token")

    renderer_opts = [
      client_replica_id: client_replica_id,
      initial_page?: false,
      instance_id: instance_id,
      last_grant: last_grant,
      ported_functions_digest: ported_functions_digest,
      prefetch?: prefetch?,
      switch_number: switch_number
    ]

    cond do
      other_build?(client_build) ->
        refuse_other_build_page_request(conn)

      # The client loads the page as a new document then, which comes with an instance of its own.
      not InstanceToken.valid?(instance_token, instance_id) ->
        forbid(conn, "page request instance token check failed")

      true ->
        params = resolve_page_params(conn.request_path, conn.query_string, page_module)

        answer_page_request(
          conn,
          page_module,
          params,
          client_claimed_sub_keys,
          renderer_opts,
          &build_subsequent_page_response(&1, renderer_opts)
        )
    end
  end

  @doc """
  Handles the HTTP POST request that binds the tab's connection to the subscriptions of the page it
  shows, sent when a prefetched page mounts, since a prefetch leaves the bindings alone.

  The payload carries the instance id and the subscription receipts the tab holds, which are verified
  the way the SSE handshake verifies them. The verified set replaces the bindings as a whole, so an
  empty one clears them. Answers with 204.

  A receipt refused because its subscription was removed is of no use to the tab anymore, so the
  connection tells the tab to drop it, when the request carries the number described below.

  The connection is asked for the replacement, as a page request asks it, and isn't awaited, so the
  answer doesn't mean the bindings are replaced already.

  The payload can also carry the number the client gave to the request, which rises with each request
  that switches the tab's subscriptions. The connection refuses the replacement when it already knows
  a higher number, from another replacement or from its own start. A client on an earlier release
  sends none, and its replacement always applies.

  Next to the number it can carry the last subscription granted from outside a handler that the client
  had heard of. The connection keeps the ones granted later, which the client couldn't name.

  There is no CSRF check, as the SSE handshake and the page request have none: like them, the request
  has to carry the token of the instance (see `Hologram.Realtime.InstanceToken`), which only the tab
  holds, and is answered 403 without it.
  """
  @spec handle_subscriptions_request(Plug.Conn.t()) :: Plug.Conn.t()
  def handle_subscriptions_request(initial_conn) do
    conn = PlugConnUtils.init_conn(initial_conn)

    case Session.get_session_id(conn) do
      nil ->
        conn
        |> Plug.Conn.send_resp(401, "Unauthorized")
        |> Plug.Conn.halt()

      session_id ->
        case read_payload(conn, :receipts, &is_binary/1) do
          {:ok, payload} -> answer_subscriptions_request(conn, session_id, payload)
          :error -> send_text(conn, 400, "Bad Request")
        end
    end
  end

  defp answer_subscriptions_request(conn, session_id, payload) do
    %{instance_id: instance_id, receipts: receipts} = payload

    # A login or logout the stream hasn't recorded yet is let through, since the receipts are
    # checked against the user the cookie names.
    if instance_ownership(conn, instance_id, Map.get(payload, "instance_token")) == :foreign do
      forbid(conn, "Subscriptions request instance_id mismatch")
    else
      replace_subscriptions(
        instance_id,
        receipts,
        session_id,
        Session.get_user_id(conn),
        extract_switch_number(payload),
        extract_last_grant(payload)
      )

      conn
      |> Plug.Conn.send_resp(204, "")
      |> Plug.Conn.halt()
    end
  end

  @doc """
  Handles an HTTP POST carrying what a client asks of its sync session (see
  `Hologram.Sync.Request`).

  Reads the body itself, since the client sends it with no content type and Plug.Parsers leaves it
  unread, and decodes it only once the CSRF token checks out. A tab opened before a deploy that
  brought this sends a content type, so its body comes parsed and isn't read again. Answers 413 when
  the body is over the limit or takes too much memory to decode, 408 when it stopped arriving (unless
  the web server raises or closes the connection first), and 400 when it isn't a sync request.

  Checks the CSRF token and the instance cross-check exactly as a command request does, and passes
  the ops on to the stream of the client's instance, whichever node holds it, which hands them to
  its session. The token names the session they are for, as the client heard it. Answers with no
  body: what comes of the ops travels on the stream, in order with the changes it carries.
  """
  @spec handle_sync_request(sync_conn()) :: Plug.Conn.t()
  def handle_sync_request(initial_conn) do
    # The body is read before anything else, for the reasons handle_write_request/1 gives.
    {outcome, body_or_reason, conn_after_read} = read_sync_body(initial_conn)

    initialized_conn = PlugConnUtils.init_conn(conn_after_read)

    # Every reply names the identity, as a write request's does.
    conn =
      initialized_conn
      |> Session.init()
      |> put_identity_tag_header()

    cond do
      not validate_csrf_token(conn) ->
        refuse_csrf(conn, Session.get_session_id(initialized_conn) != nil)

      outcome == :error ->
        send_sync_body_error(conn, body_or_reason)

      # Decoded last, so that a request with no valid token costs only its bytes.
      true ->
        case decode_sync_body(body_or_reason) do
          {:ok, payload} -> handle_decoded_sync_request(%{conn | body_params: payload})
          {:error, reason} -> send_sync_body_error(conn, reason)
        end
    end
  end

  defp decode_sync_body({:parsed, payload}), do: validate_sync_size(payload)

  defp decode_sync_body({:raw, body}) when byte_size(body) < @max_inline_body_size do
    decode_sync_json(body)
  end

  # A request within the limit that Hologram.Sync.Request.too_big?/1 checks can reach the memory cap
  # when most of its characters are escaped in JSON, and is refused as too big.
  defp decode_sync_body({:raw, body}) do
    max_memory = CappedProcess.max_decode_memory()

    case CappedProcess.run(fn -> decode_sync_json(body) end, max_memory) do
      {:ok, result} -> result
      {:error, :memory_limit} -> {:error, :too_large}
    end
  end

  # The size is checked here, in the capped process for a big body, so that a payload that is too big
  # isn't copied to the request's process.
  defp decode_sync_json(body) do
    case Jason.decode(body) do
      {:ok, payload} when is_map(payload) -> validate_sync_size(payload)
      _fallback -> {:error, :invalid}
    end
  end

  defp handle_decoded_sync_request(conn) do
    case conn.body_params do
      %{"instance_id" => instance_id} = body_params when is_binary(instance_id) ->
        if caller_owns_instance_id?(conn, instance_id, body_params["instance_token"]) do
          route_sync_request(conn)
        else
          forbid(conn, "instance_id cross-check failed")
        end

      _malformed ->
        send_sync_body_error(conn, :invalid)
    end
  end

  # An empty map is what Plug.Parsers leaves for a body it didn't parse.
  defp read_sync_body(%{body_params: body_params} = conn)
       when not is_struct(body_params) and body_params != %{} do
    {:ok, {:parsed, body_params}, conn}
  end

  defp read_sync_body(conn) do
    case RequestBody.read(conn, SyncRequest.max_body_size()) do
      {:ok, body, new_conn} -> {:ok, {:raw, body}, new_conn}
      {:error, reason, new_conn} -> {:error, reason, new_conn}
    end
  end

  defp validate_sync_size(payload) do
    if SyncRequest.too_big?(payload), do: {:error, :too_large}, else: {:ok, payload}
  end

  @doc """
  Handles an HTTP POST carrying a batch of client writes.

  Reads the body itself, since the client sends it with no content type and Plug.Parsers leaves it
  unread, and decodes it only once the CSRF token checks out. Answers 413 when it's over the limit or
  takes too much memory to decode, 408 when it stopped arriving (unless the web server raises or
  closes the connection first), and 400 when it isn't a JSON object. In dev, answers 503 while the dev
  database isn't in step with the code (see `Hologram.Migrator.DevNotice.paused?/0`), and the client
  sends the batch again later. The 503 comes once the body is read and the wait for the data model is
  over, so a slow upload delays it, and it takes precedence over the CSRF check and those body errors.

  Checks the CSRF token and the instance as a command request does, except that a batch without the
  token of its instance is answered 409, checks that the batch was made for the session's user and
  that its replica id is one the session presenting it was given, applies the batch on behalf of
  the session, and answers with what became of it as JSON.

  A batch the CSRF check refuses is answered as a refused command is: a tab whose browser moved to
  another session of the same user gets that session's token, and one whose browser moved to another
  user is told the user changed. No other refusal carries either.

  ## Parameters

    * `initial_conn` - The Plug.Conn struct representing the HTTP request, its body not read yet

  ## Returns

  The updated and halted Plug.Conn struct with the JSON response.
  """
  @spec handle_write_request(Plug.Conn.t()) :: Plug.Conn.t()
  def handle_write_request(initial_conn) do
    # The body is read before anything is refused, since an answer to a half-sent upload can reach
    # the browser as a reset connection, and before the session is fetched, since the upload can
    # take minutes and a session kept on the server may change meanwhile. The wait for the data model
    # goes between them, since a save can come during the upload, and the wait can be long too.
    {outcome, body_or_reason, conn_after_read} = WriteBatchBody.read(initial_conn)

    maybe_await_model()

    initialized_conn = PlugConnUtils.init_conn(conn_after_read)

    # Every reply names the identity, since a tab that only saves learns of a change here (a save
    # never changes it). Named after Session.init/1, which mints a session for a browser that lost
    # its own.
    conn =
      initialized_conn
      |> Session.init()
      |> put_identity_tag_header()

    cond do
      # Checked once the wait is over, since a live reload pass changes the status.
      DevNotice.paused?() ->
        DevNotice.refuse(conn)

      not validate_csrf_token(conn) ->
        refuse_csrf(conn, Session.get_session_id(initialized_conn) != nil)

      outcome == :error ->
        send_write_body_error(conn, body_or_reason)

      # Decoded last, so that a request with no valid token costs only its bytes.
      true ->
        case WriteBatchBody.decode(body_or_reason) do
          {:ok, payload} -> handle_validated_write_request(%{conn | body_params: payload})
          {:error, reason} -> send_write_body_error(conn, reason)
        end
    end
  end

  @doc """
  Sends the terminal response built from the server struct's `status` and `response_body` (an
  empty body when `response_body` is `nil`).

  Leaves the connection's headers as they are.
  """
  @spec send_response(Plug.Conn.t(), Server.t()) :: Plug.Conn.t()
  def send_response(conn, server) do
    conn
    |> put_response(server)
    |> Plug.Conn.send_resp()
  end

  @doc false
  @spec verify_and_refresh_receipts([String.t()], String.t(), term | nil, term | nil) ::
          {[{{any, String.t()}, term | nil}], [{any, String.t(), String.t()}]}
  def verify_and_refresh_receipts(receipts, instance_id, session_id, current_user_id) do
    receipts
    |> Enum.flat_map(fn token ->
      case check_receipt(token, instance_id, session_id, current_user_id) do
        {:valid, %Receipt{channel: channel, cid: cid, user_id: authorizing_user_id}} ->
          fresh_token = Receipt.issue(channel, cid, instance_id, authorizing_user_id)

          [{{{channel, cid}, authorizing_user_id}, {channel, cid, fresh_token}}]

        _refused ->
          []
      end
    end)
    |> Enum.unzip()
  end

  # Tells a receipt refused for a tombstone from one that isn't the caller's, is forged or expired.
  defp check_receipt(token, instance_id, session_id, current_user_id) do
    case Receipt.verify(token) do
      {:ok, %Receipt{instance_id: ^instance_id, user_id: authorizing_user_id} = receipt}
      when is_nil(authorizing_user_id) or authorizing_user_id == current_user_id ->
        if tombstoned?(receipt, instance_id, session_id, authorizing_user_id),
          do: {:tombstoned, receipt},
          else: {:valid, receipt}

      _other ->
        :invalid
    end
  end

  # Answers a command that middleware ended. The client's fetch follows a real redirect out of sight,
  # and reads the body of a 2xx response as a command's reply, so both are answered with such a reply.
  # Any other response is sent as it stands, unless it has subscription changes to tell the client of:
  # their receipts take the place of its body.
  defp answer_ended_command(conn, server_struct, ended_server_struct, bindings, client_identity) do
    ensure_valid_user_id!(ended_server_struct)

    if reply_status = ended_command_reply_status(ended_server_struct) do
      # Goes before anything is applied or published, since it raises for a target page whose param
      # can't be cast, and for a target that isn't valid UTF-8.
      to = redirect_target(ended_server_struct)
      redirect = to && encode_redirect(to)

      # Goes before the broadcasts, as for a command that ran.
      {sub_receipt_adds, sub_receipt_drops, sub_receipt_drops_refused, applied_subscription_ops} =
        apply_subscription_deltas(ended_server_struct, bindings)

      # A redirect leaves the page, so its reply carries no self-echoes. The tab's live connection may
      # join a channel subscribed in this run only after the broadcasts went out, so any other reply
      # carries the tab's own copies, as for a command that ran.
      {{self_echo_channels, self_echoes}, flush} =
        if redirect do
          {{[], []}, &Realtime.flush_terminal_broadcasts/1}
        else
          {command_self_echoes(ended_server_struct, bindings, applied_subscription_ops),
           &Realtime.flush_broadcasts/1}
        end

      reply_server_struct = %{
        ended_server_struct
        | response_headers:
            Map.drop(ended_server_struct.response_headers, ["location" | @body_headers])
      }

      {decorated_conn, flushed_server_struct} =
        publish_and_decorate_ended_command(conn, server_struct, reply_server_struct, flush)

      decorated_conn
      |> put_command_reply_status(reply_status)
      |> send_command_reply(flushed_server_struct, client_identity, %{
        next_action: nil,
        redirect: redirect,
        self_echo_channels: self_echo_channels,
        self_echoes: self_echoes,
        sub_receipt_adds: sub_receipt_adds,
        sub_receipt_drops: sub_receipt_drops,
        sub_receipt_drops_refused: sub_receipt_drops_refused
      })
    else
      {decorated_conn, flushed_server_struct} =
        publish_and_decorate_ended_command(
          conn,
          server_struct,
          ended_server_struct,
          &Realtime.flush_terminal_broadcasts/1
        )

      decorated_conn
      |> send_response(flushed_server_struct)
      |> Plug.Conn.halt()
    end
  end

  # Answers a page request whose run raised, threw or exited: sends the app's error page for the status
  # 500, whatever status the exception declares, and raises the exception again, so whatever logs or
  # tracks exceptions gets it. With the response sent already, nothing up the stack renders its own.
  # Without such an error page, or when it raises too or can't be sent, the exception is raised as it
  # is, which leaves the response to whatever is up the stack.
  #
  # The error page's run starts from the server struct the failed run started from, so nothing the
  # failed run put on its own reaches the error page or the response.
  @spec answer_exception(
          Plug.Conn.t(),
          Server.t(),
          :error | :exit | :throw,
          term,
          Exception.stacktrace(),
          (module, Server.t(), [[Diagnostic.segment()]] | nil -> Plug.Conn.t())
        ) :: no_return
  defp answer_exception(
         initial_conn,
         server_struct,
         kind,
         reason,
         stacktrace,
         build_error_page_response
       ) do
    terminal_server_struct = %{server_struct | status: 500}

    build_response = fn error_page ->
      server_error = server_error_lines(kind, reason, stacktrace)
      build_error_page_response.(error_page, terminal_server_struct, server_error)
    end

    with response when response != nil <-
           build_exception_response(initial_conn, terminal_server_struct, build_response),
         %Plug.Conn{} = sent_conn <- send_exception_response(response) do
      maybe_log_exception(kind, reason, stacktrace)

      WrapperError.reraise(sent_conn, kind, reason, stacktrace)
    else
      nil -> :erlang.raise(kind, reason, stacktrace)
    end
  end

  # Answers a page request, whichever form the page is asked for in, markup or data: build_response
  # turns what the run ended with, a rendered page or a terminal response, into the response of that
  # form. The response is built first and sent last, so an exception in the run can still be answered
  # with an error page. One in the run of an error page is not, since that would hide a broken error
  # page, or loop: it is raised when the error page is shown for a response, and logged when the error
  # page is shown for an exception, which is the one raised then.
  defp answer_page_request(
         initial_conn,
         page_module,
         params,
         client_claimed_sub_keys,
         renderer_opts,
         build_response
       ) do
    # Read before middleware runs, so that a subscription removed after the run checked whether the
    # user may have it stays out of the answer (see diff_subscriptions/4).
    started_at = System.system_time(:millisecond)
    RemovalNotes.start()

    maybe_await_page_bundle(page_module)

    # Read before the render: a render that read the registries before a live reload batch and ended
    # after it names the old bundles, and must not count as current.
    asset_versions = maybe_read_asset_versions()

    # A save during the wait can leave the dev database out of step after the router checked it, so
    # the page waits behind the notice then too (see Hologram.Migrator.DevNotice).
    if DevNotice.paused?() do
      DevNotice.send_document(initial_conn)
    else
      run_page_request(
        initial_conn,
        page_module,
        params,
        client_claimed_sub_keys,
        Keyword.merge(renderer_opts, asset_versions: asset_versions, started_at: started_at),
        build_response
      )
    end
  end

  defp run_page_request(
         initial_conn,
         page_module,
         params,
         client_claimed_sub_keys,
         renderer_opts,
         build_response
       ) do
    conn = Session.init(initial_conn)

    request_server_struct = Server.from(conn)

    # The client asks for a page with a POST, which the page's code sees as the visit it stands for.
    method =
      if renderer_opts[:initial_page?], do: request_server_struct.method, else: :get

    server_struct = %{
      request_server_struct
      | cid: "page",
        instance_id: renderer_opts[:instance_id],
        method: method,
        params: params
    }

    outcome =
      try do
        run_page_lifecycle(
          conn,
          page_module,
          server_struct,
          client_claimed_sub_keys,
          renderer_opts,
          build_response
        )
      catch
        kind, reason -> {:exception, kind, reason, __STACKTRACE__}
      end

    build_error_page_response = fn error_page, terminal_server_struct, server_error ->
      {:rendered, rendered_conn, result} =
        run_error_page_lifecycle(
          conn,
          error_page,
          page_module,
          server_struct,
          terminal_server_struct,
          client_claimed_sub_keys,
          renderer_opts
        )

      # Put on the result once the error page has run, so its run never gets the exception.
      build_and_publish(
        {:rendered, rendered_conn, %{result | server_error: server_error}},
        server_struct,
        renderer_opts,
        build_response
      )
    end

    case outcome do
      {:built, built_conn} ->
        send_built_response(built_conn)

      # A save during the wait for the error page's bundle can leave the dev database out of step
      # too, and the error page waits behind the notice then the way the page does.
      {:error_page, error_page, terminal_server_struct} ->
        if DevNotice.paused?() do
          DevNotice.send_document(initial_conn)
        else
          error_page
          |> build_error_page_response.(terminal_server_struct, nil)
          |> send_built_response()
        end

      {:exception, kind, reason, stacktrace} ->
        answer_exception(
          initial_conn,
          server_struct,
          kind,
          reason,
          stacktrace,
          build_error_page_response
        )
    end
  end

  # The page's mount data says which of the browser's batches its rows include, or nil.
  defp applied_fields(nil), do: nil

  defp applied_fields(%{replica_id: replica_id, seq: seq}) do
    %{replicaId: replica_id, seq: seq}
  end

  # For a refusal that isn't about the client's replica id and token, since a 403 makes the client
  # replace the two. The batch stays pending in the client.
  defp answer_write_conflict(conn) do
    conn
    |> Plug.Conn.put_status(409)
    |> Controller.text("Conflict")
    |> Plug.Conn.halt()
  end

  # A batch applies as the session's user, and a tab that hasn't heard of a login yet can still send
  # what the previous user wrote. A visitor's replica token keeps verifying after they sign in, so
  # the token can't catch this.
  defp batch_of_session_user?(conn) do
    session_actor_key =
      conn
      |> Session.get_user_id()
      |> Auth.actor_key()

    conn.body_params["actor_key"] == session_actor_key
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

  defp apply_subscription_deltas(%Server{__meta__: %{subscription_ops: ops}}, _bindings)
       when ops == %{},
       do: {[], [], false, ops}

  # `bindings` are the ones the command's receipts name: the subscriptions of the page it was sent
  # from.
  #
  # A subscription removed since the command started is let go, as for a page (see
  # `diff_subscriptions/4`). The check goes after the changes are applied, so that a removal it's too
  # early for finds the binding and drops it.
  defp apply_subscription_deltas(
         %Server{__meta__: %{subscription_ops: ops} = meta} = server,
         bindings
       ) do
    adds = for {key, :put} <- ops, do: key
    drops = for {key, :delete} <- ops, do: key
    add_times = Tombstone.binding_times(adds, Server.identities(server))

    result =
      SubscriptionRegistry.apply_deltas(
        server.instance_id,
        adds,
        drops,
        server.user_id,
        meta.command_started_at,
        add_times
      )

    applied_at = System.system_time(:millisecond)

    case result do
      # The tab's page moved on after the command started, so the registry kept its changes off
      # the next page's bindings. Nothing is tombstoned, since a drop tombstoned now would refuse
      # the next page's own receipt for the key. The reply still carries receipts for the adds and
      # lists the drops, as when no connection attached in time: a page that is still current
      # keeps a consistent receipt registry, and a page that was left skips the merge. An add the
      # page already held gets no receipt: it keeps the one it has, signed for the identity its
      # binding was made with. The drops are marked refused: they revoke no token, so a page on its
      # way that claimed one of their receipts keeps it.
      :stale ->
        new_adds = Enum.reject(adds, &Map.has_key?(bindings, &1))

        {receipts, _kept_adds} = build_command_receipts(new_adds, server, applied_at)

        {receipts, drops, true, Map.filter(ops, fn {_key, op} -> op == :put end)}

      {actually_added, actually_dropped} ->
        Enum.each(actually_dropped, fn {channel, cid} ->
          key = Tombstone.key({{:instance, server.instance_id}, channel, cid})
          Tombstone.insert(key, applied_at)
        end)

        # Only the bindings this command made or took over are let go. Any other add may have been bound
        # after the removal, and when it wasn't, the removal's own drop takes it. The connection is told
        # over its topic, since another node may hold it.
        {added_receipts, kept_adds} =
          build_command_receipts(actually_added, server, applied_at)

        removed_adds = actually_added -- Enum.map(kept_adds, fn {key, _valid_from} -> key end)

        # The tab has no valid receipt for an add that was bound already when the command's receipts
        # don't name it, as when the connection missed the removal the add undoes. Without a new one
        # the subscription would be lost at the next handshake that finds no bindings to keep. An add
        # the receipts do name keeps the one it has, signed for the identity its binding was made with.
        unheld_adds =
          (adds -- actually_added)
          |> Enum.reject(&Map.has_key?(bindings, &1))
          |> reject_other_owners_keys(server)

        {unheld_receipts, _kept_unheld_adds} =
          build_command_receipts(unheld_adds, server, applied_at)

        if removed_adds != [],
          do: broadcast_to_instance(server.instance_id, {:drop_sub_receipts, removed_adds})

        # The connection sends a new receipt for the ones it told the client to drop before, since that
        # drop can reach the client after this command's reply and take the receipt in it. Sent only
        # after the check, as the binding of an add removed meanwhile would give a receipt that outlives
        # the removal.
        if kept_adds != [],
          do:
            broadcast_to_instance(
              server.instance_id,
              {:subscriptions_added, kept_adds, server.user_id}
            )

        # Turned into deletes rather than left out, since the page may have held the subscription when
        # it sent the command, and the self echoes go to those too. An add that was bound already keeps
        # its echo, which is the tab's only copy, since the broadcast skips this instance.
        applied_ops = Map.merge(ops, Map.new(removed_adds, &{&1, :delete}))

        {added_receipts ++ unheld_receipts, actually_dropped, false, applied_ops}
    end
  end

  # The error page shown for the given response (see error_page/1), with its bundle built. In dev the
  # live reload pass the request waited for may have moved the status to another error page, or
  # removed the error page, so it is looked up again after each wait, until it is the one whose bundle
  # was waited for. Nil when no error page is left, or when there was none.
  defp await_error_page(terminal_server_struct, awaited_error_page \\ nil) do
    case error_page(terminal_server_struct) do
      error_page when error_page in [nil, awaited_error_page] ->
        error_page

      error_page ->
        maybe_await_page_bundle(error_page)
        await_error_page(terminal_server_struct, error_page)
    end
  end

  # Addressed to the connection rather than applied here, since another node may hold it. The requests
  # behind the replacements can be handled in any order, so each carries the number the client gave to
  # its request, and the connection refuses one lower than the number it already knows. A request of a
  # client on an earlier release has no number, and its replacement always applies. Nothing is awaited.
  #
  # The last grant goes along for the connection to tell which subscriptions the client hadn't heard of
  # (see `extract_last_grant/1`).
  #
  # The subscriptions are `{sub_key, valid_from}` pairs. The connection leaves out a key removed since its
  # time, as the removal can be made, or heard of from another node, after the check made here. A nil
  # time marks a key refused here already, sent only for the connection to tell the client about. A
  # replacement with no number goes without the times and that second check, and without the refused keys.
  defp broadcast_subscription_replacement(instance_id, subscriptions, user_id, nil, _last_grant) do
    broadcast_to_instance(
      instance_id,
      {:replace_subscriptions, unrefused_sub_keys(subscriptions), user_id}
    )
  end

  # The last two messages are copies for a rolling deploy, each for the connections on an earlier release
  # that know its shape: the numbered one for v0.13.4, the other one for the releases before it. A
  # connection ignores the shapes it doesn't know. One on this release ignores both copies, and one on
  # v0.13.4 the second, which they tell from another replacement by the keys being a MapSet.
  defp broadcast_subscription_replacement(
         instance_id,
         subscriptions,
         user_id,
         switch_number,
         last_grant
       ) do
    copied_sub_keys =
      subscriptions
      |> unrefused_sub_keys()
      |> MapSet.new()

    broadcast_to_instance(
      instance_id,
      {:replace_subscriptions, subscriptions, user_id, switch_number, last_grant}
    )

    broadcast_to_instance(
      instance_id,
      {:replace_subscriptions, copied_sub_keys, user_id, switch_number}
    )

    broadcast_to_instance(instance_id, {:replace_subscriptions, copied_sub_keys, user_id})
  end

  defp broadcast_to_instance(instance_id, message) do
    topic = Realtime.instance_announce_topic(instance_id)

    Phoenix.PubSub.broadcast(Hologram.PubSub, topic, message)
  end

  # Builds the response to what a run ended with, a rendered page or a terminal response, then
  # publishes what the run queued for other connections: the page's subscriptions, the identity announce
  # and the broadcasts. They go out last, so an exception in the build drops them with the rest of what
  # the run did. The subscriptions of a page that never reaches the tab would replace those of the page
  # the tab still shows, and an announce of a login that was never saved would switch the user's open
  # tabs to an identity their session doesn't have.
  #
  # A prefetched page's subscriptions aren't published, since the tab still shows another page, and may
  # never show this one. The client asks for them when the page mounts (see
  # handle_subscriptions_request/1).
  defp build_and_publish(run_result, server_struct, renderer_opts, build_response) do
    built_conn = build_response.(run_result)

    case run_result do
      {:rendered, conn, %{server_struct: rendered_server_struct, subscriptions: subscriptions}} ->
        if !renderer_opts[:prefetch?],
          do:
            publish_subscriptions(
              rendered_server_struct,
              subscriptions,
              renderer_opts[:switch_number],
              renderer_opts[:last_grant]
            )

        publish_identity_change(conn, server_struct, rendered_server_struct)
        Realtime.flush_broadcasts(rendered_server_struct)

      {:terminal, conn, terminal_server_struct} ->
        publish_identity_change(conn, server_struct, terminal_server_struct)
        Realtime.flush_terminal_broadcasts(terminal_server_struct)
    end

    built_conn
  end

  # The receipts for the given keys a command subscribed, and those keys, each with the time it's valid
  # from. The ones removed since the command started are in neither.
  #
  # No receipt is signed later than `applied_at`, read once the command's changes were applied. A
  # tombstone made after it can be of another command that deleted the subscription this one just made,
  # and it has to refuse the receipt.
  defp build_command_receipts(keys, server, applied_at) do
    checked_subscriptions = check_subscriptions(server, keys, server.__meta__.command_started_at)

    receipts =
      Enum.map(checked_subscriptions, fn {key, valid_from, newest_tombstone_at} ->
        outlived_tombstone_at = newest_tombstone_at && min(newest_tombstone_at, applied_at - 1)
        build_receipt({key, valid_from, outlived_tombstone_at}, server)
      end)

    kept_subscriptions =
      Enum.map(checked_subscriptions, fn {key, valid_from, _newest_at} -> {key, valid_from} end)

    {receipts, kept_subscriptions}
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

  # The response with the error page shown for an exception, nil when there is no such error page or
  # when it can't be built. What goes wrong here is logged rather than raised, so it doesn't take the
  # place of the exception the error page is shown for. A save during the wait for the error page's
  # bundle can leave the dev database out of step, and the error page waits behind the notice then,
  # as one shown for a response does: {:notice, initial_conn} stands for the notice document.
  defp build_exception_response(initial_conn, terminal_server_struct, build_response) do
    error_page = await_error_page(terminal_server_struct)

    cond do
      error_page == nil -> nil
      DevNotice.paused?() -> {:notice, initial_conn}
      true -> build_error_page_for_exception(error_page, build_response)
    end
  catch
    kind, reason ->
      log_error_page_exception(
        "Looking up the error page for an exception raised",
        kind,
        reason,
        __STACKTRACE__
      )

      nil
  end

  defp build_error_page_for_exception(error_page, build_response) do
    build_response.(error_page)
  catch
    kind, reason ->
      log_error_page_exception(
        "#{inspect(error_page)} raised while rendering the error page for an exception",
        kind,
        reason,
        __STACKTRACE__
      )

      nil
  end

  # The response to a first page load: the page's markup, or the terminal response as it stands.
  defp build_initial_page_response({:rendered, conn, result}, renderer_opts) do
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
        instance_token: renderer_opts[:instance_token],
        mount_data: result.mount_data,
        page_digest: PageDigestRegistry.lookup(result.page_module),
        replica_id: replica_id,
        replica_token: replica_token,
        requested_page: result.requested_page,
        self_echoes: result.self_echoes,
        server_error: result.server_error,
        sub_receipt_adds: result.sub_receipt_adds,
        sub_receipt_drops: result.sub_receipt_drops,
        user_seal: Session.seal_user(conn)
      })

    csp_nonce = renderer_opts[:csp_nonce]
    script_csp_nonce = script_csp_nonce(renderer_opts)

    fills = %{
      "boot_data" => Renderer.boot_data_element(boot_data, csp_nonce),
      "chunk_script_tags" => Renderer.chunk_script_tags(result.chunk_digests, script_csp_nonce),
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
    |> put_html(final_html)
  end

  defp build_initial_page_response({:terminal, conn, server_struct}, _renderer_opts) do
    put_response(conn, server_struct)
  end

  # The receipt for a subscription that `check_subscriptions/3` let through. It's signed past the
  # tombstones that don't count, or it would be refused from the start. It isn't signed as of now, which
  # could outlive a removal made after the check.
  defp build_receipt({{channel, cid}, valid_from, newest_tombstone_at}, server) do
    created_at =
      if newest_tombstone_at,
        do: max(valid_from, newest_tombstone_at + 1),
        else: valid_from

    {channel, cid, Receipt.issue(channel, cid, server.instance_id, server.user_id, created_at)}
  end

  # The response to a navigation: the page described as data, or what the terminal response comes to
  # for the client.
  defp build_subsequent_page_response({:rendered, conn, result}, renderer_opts) do
    # The values a first page carries in its boot data block travel as payload fields here.
    # Nothing is interpolated into the tree: this path renders no block to interpolate, and the
    # client reads the state from the payload before it patches.
    payload =
      build_page_data_payload(%{
        chunk_digests: result.chunk_digests,
        mount_data: result.mount_data,
        page_digest: PageDigestRegistry.lookup(result.page_module),
        ported_functions: list_other_ported_functions(renderer_opts[:ported_functions_digest]),
        requested_page: result.requested_page,
        self_echoes: result.self_echoes,
        server_error: result.server_error,
        sub_receipt_adds: result.sub_receipt_adds,
        sub_receipt_drops: result.sub_receipt_drops,
        tree: result.tree
      })

    put_page_data(conn, payload)
  end

  defp build_subsequent_page_response({:terminal, conn, server_struct}, _renderer_opts) do
    put_terminal_page_data(conn, server_struct)
  end

  # The code past the payload's reading enumerates the list under the given key and names topics by
  # the instance ID, so a payload where either is anything else, or where an item of the list isn't
  # valid, doesn't have the shape the client sends. Neither does a struct, whatever fields it has.
  defp client_payload?(payload, list_key, valid_item?) do
    case payload do
      %{__struct__: _name} ->
        Logger.warning("request payload is a struct")
        false

      %{^list_key => list, instance_id: instance_id}
      when is_list(list) and is_binary(instance_id) ->
        not List.improper?(list) and Enum.all?(list, valid_item?)

      _malformed ->
        false
    end
  end

  # The replica the request names, or nil when it names none or by anything but the spelling the server
  # gives its replica ids. Nobody verified that the id is the browser's own: all it's used for is to
  # read the highest number among the replica's confirmed batches.
  defp client_replica_id(value) do
    if Validator.attribute_value_valid?(value, :uuid), do: value
  end

  # The given subscriptions the run made, without the ones removed since it started. Each comes with the
  # time it's valid from and the time of its newest tombstone, nil when it has none.
  defp check_subscriptions(server, keys, started_at) do
    identities = Server.identities(server)

    Enum.flat_map(keys, fn key ->
      own_removals =
        server.__meta__.own_subscription_removals
        |> Map.get(key, %{})
        |> Map.filter(fn {removal_key, _removed_at} -> elem(removal_key, 0) in identities end)

      # One time for the whole subscription, past the run's own removals. An earlier removal made
      # elsewhere is older than it, so the check goes by the start and the own removals instead.
      valid_from =
        own_removals
        |> Map.values()
        |> Enum.reduce(started_at, fn removed_at, acc -> max(acc, removed_at + 1) end)

      # Goes before the check, so that every tombstone it finds was judged by the check. The receipt is
      # signed past it, which would undo a removal made between the two the other way round.
      newest_tombstone_at = Tombstone.newest(key, identities)

      # Without the wait, a removal made right after the check could get the same millisecond as that
      # tombstone, and the receipt would outlive it. That can still happen when the removal is stored,
      # or heard of from another node, only after the check, or when the tombstone comes from a node
      # whose clock runs ahead.
      if newest_tombstone_at && System.system_time(:millisecond) <= newest_tombstone_at,
        do: Process.sleep(1)

      if Tombstone.revoked?(key, identities, started_at, own_removals),
        do: [],
        else: [{key, valid_from, newest_tombstone_at}]
    end)
  end

  # The self-echoes of a command's reply, as a list of channels and a list of actions. Self-echoes
  # reach every component on the originating instance subscribed to the
  # broadcast channel, so they are materialized against the instance-wide
  # subscription set rather than the cid-scoped server.subscriptions. The channels go along,
  # aligned by index, so that the client delivers an echo only where the tab holds the
  # subscription when the reply lands (it may have moved to another page meanwhile). A drop the
  # registry refused stays out of the applied ops: it leaves the binding on the tab's page, and the
  # echo is its only copy, since the broadcast skips this instance. A refused add stays in, since the
  # page the tab moved to can hold the same subscription, and the client delivers the echo only
  # where it does.
  defp command_self_echoes(server_struct, bindings, applied_subscription_ops) do
    server_struct
    |> Realtime.get_self_echoes_with_channels(
      instance_subscriptions(bindings, applied_subscription_ops)
    )
    |> Enum.unzip()
  end

  # What follows a page's render: the header checks, the live reload note, the subscription
  # transition and the self echoes, with the decorations applied to the connection. The identity
  # announce and the broadcasts wait until the response is built (see build_and_publish/4).
  defp complete_page_lifecycle(
         conn,
         page_module,
         server_struct,
         %{
           chunk_digests: state_chunk_digests,
           component_registry: component_registry,
           mount_data: mount_data,
           server_struct: rendered_server_struct,
           tree: rendered_tree
         },
         client_claimed_sub_keys,
         renderer_opts
       ) do
    ensure_no_content_security_policy!(rendered_server_struct)
    ensure_no_content_type!(rendered_server_struct)
    ensure_valid_user_id!(rendered_server_struct)

    maybe_note_page_rendered(renderer_opts[:instance_id], page_module, renderer_opts)

    {subscriptions, sub_receipt_adds, sub_receipt_drops} =
      diff_subscriptions(
        server_struct,
        rendered_server_struct,
        client_claimed_sub_keys,
        renderer_opts[:started_at]
      )

    kept_sub_keys = sub_keys(subscriptions)
    final_server_struct = %{rendered_server_struct | subscriptions: kept_sub_keys}

    # Taken while the broadcasts are still queued. The renderer stays out of the self echoes on
    # purpose, so this Realtime-domain computation lives in the controller, which is also why they are
    # returned rather than written into the boot data here.
    self_echoes = Realtime.get_self_echoes(final_server_struct, kept_sub_keys)

    result = %{
      chunk_digests:
        page_chunk_digests(page_module, mount_data.page_params, state_chunk_digests, self_echoes),
      component_registry: component_registry,
      mount_data: mount_data,
      page_module: page_module,
      requested_page: nil,
      self_echoes: self_echoes,
      server_error: nil,
      server_struct: final_server_struct,
      sub_receipt_adds: sub_receipt_adds,
      sub_receipt_drops: sub_receipt_drops,
      subscriptions: subscriptions,
      tree: rendered_tree
    }

    decorated_conn =
      conn
      |> stamp_identity_change(server_struct, final_server_struct)
      |> decorate_conn(server_struct, final_server_struct)

    {:rendered, decorated_conn, result}
  end

  # The path the data model bundle is served from, or nil for a build that has none (see
  # Hologram.Compiler.build_data_model_js/1).
  defp data_model_bundle_path do
    case AssetPathRegistry.lookup("hologram/data-model.js") do
      {:ok, path} -> path
      :error -> nil
    end
  end

  # A page request answered by its middleware or by the page's init/3 before anything was rendered.
  # An error response without a body gets the error page for its status, when the app has one, which
  # is left to the caller to run. Any other response is built as it stands: the broadcasts queued up
  # to then are still sent and the decorations accumulated up to then are still applied, while the
  # subscriptions queued by then are dropped, since the page never mounts.
  defp end_page_lifecycle(
         conn,
         server_struct,
         terminal_server_struct,
         renderer_opts,
         build_response
       ) do
    ensure_valid_user_id!(terminal_server_struct)

    if error_page = await_error_page(terminal_server_struct) do
      {:error_page, error_page, terminal_server_struct}
    else
      decorated_conn =
        conn
        |> stamp_identity_change(server_struct, terminal_server_struct)
        |> decorate_conn(server_struct, terminal_server_struct)

      built_conn =
        build_and_publish(
          {:terminal, decorated_conn, terminal_server_struct},
          server_struct,
          renderer_opts,
          build_response
        )

      {:built, built_conn}
    end
  end

  # The page's subscriptions that stay, as `{sub_key, valid_from}` pairs (see
  # `broadcast_subscription_replacement/5`), and the receipt changes its response carries: receipts for
  # the ones the page-render tree (page + layout + component init/3) declares and the client doesn't
  # hold yet, and the keys of those it holds and the page doesn't declare. `client_claimed_sub_keys` is
  # `[]` for the initial render and the keys the client claims to currently hold for subsequent
  # navigations. It needs no registry read.
  #
  # A run that changed the user gives receipts for the claimed keys too: the ones the client holds can be
  # signed for the previous user, and no longer verify when a prefetched page binds with them at its mount.
  # So does a claimed key with a tombstone, since the browser's receipt may be dead, or gone already.
  #
  # A subscription removed since the request started is left out, as the run may have checked whether the
  # user may have it before the removal. Hologram can't know when it did, so the start stands in for it.
  # The removals the run made itself before it subscribed don't count (see `Hologram.Server.Metadata`),
  # nor does a command's `delete_subscription` (see `Tombstone.revoked?/4`). A key left out is a drop when
  # the client claims it.
  #
  # Drops here are intentionally NOT tombstoned (unlike `apply_subscription_deltas/2`,
  # the explicit-removal path). This is the high-frequency cleanup path (every
  # navigation), and a drop means only "the new page didn't re-declare this
  # binding", not an authoritative revocation - tombstoning every navigation
  # would both explode tombstone volume and, via the `created_at` threshold,
  # reject the snapshot-restored receipt a prior page still relies on when the
  # user navigates back. Authoritative removal stays on the explicit-delete
  # path.
  defp diff_subscriptions(
         _pre_server,
         %Server{instance_id: nil} = server,
         _client_claimed_sub_keys,
         started_at
       ),
       do: {Enum.map(server.subscriptions, &{&1, started_at}), [], []}

  defp diff_subscriptions(pre_server, server, client_claimed_sub_keys, started_at) do
    checked_subscriptions = check_subscriptions(server, server.subscriptions, started_at)

    subscriptions =
      Enum.map(checked_subscriptions, fn {key, valid_from, _newest_tombstone_at} ->
        {key, valid_from}
      end)

    {add_keys, drop_keys} =
      subscriptions
      |> sub_keys()
      |> SubscriptionRegistry.diff_sub_keys(client_claimed_sub_keys)

    add_keys_set = MapSet.new(add_keys)
    user_changed? = server.user_id != pre_server.user_id

    receipts =
      for {key, _valid_from, newest_tombstone_at} = checked_subscription <- checked_subscriptions,
          user_changed? or newest_tombstone_at != nil or key in add_keys_set do
        build_receipt(checked_subscription, server)
      end

    {subscriptions, receipts, drop_keys}
  end

  # A page's policy belongs in the config. The policy Hologram sends names the page's nonce, which
  # only Hologram knows, and a policy one page set would hold only when that page is the one a visit
  # starts on, since the browser fixes it when the document loads and a navigation keeps the
  # document. On a command reply, which is JSON, a browser reads no policy at all, so setting one
  # there does nothing, and raising says so. A terminal response that middleware or a page's init/3
  # writes is free to carry one, since this runs only when Hologram writes the response. When that is
  # an error page in place of a terminal response, the policy of that response is gone by then.
  defp ensure_no_content_security_policy!(%Server{
         response_headers: %{"content-security-policy" => value}
       }) do
    raise "Response header content-security-policy was set to #{inspect(value)}, but a page's policy is set under config :hologram, :content_security_policy, which Hologram sends with the page's nonce on every page a visit starts on. Set content-security-policy only on a response that middleware or a page's init/3 ends with put_status, which an error page's can't."
  end

  defp ensure_no_content_security_policy!(_server), do: :ok

  # A content type describes a body the run meant to send. Here Hologram writes the body, and the
  # label can fit nothing it writes, since the same run serves a page as markup and as data. Raising
  # is what tells the handler. Dropping the header would hide the mistake, and keeping it would
  # mislabel the response.
  defp ensure_no_content_type!(%Server{response_headers: %{"content-type" => value}}) do
    raise "Response header content-type was set to #{inspect(value)}, but Hologram writes this response's body, so it sets the content type itself. Set content-type only on a response that middleware or a page's init/3 ends with put_status, which an error page's can't."
  end

  defp ensure_no_content_type!(_server), do: :ok

  # A status marks a response as terminal, and a command has none of its own: its reply is data the
  # client reads. Raising is what tells the author, since ignoring the status would hide that the
  # redirect or the denial never happened.
  defp ensure_no_status!(%Server{status: nil}, _module), do: :ok

  defp ensure_no_status!(%Server{status: status} = server, module) do
    if redirect_target(server) do
      raise "#{Reflection.module_name(module)} redirected in command/3, but a command can't redirect. To open another page, put an action that calls put_page. To open a URL, put an action that sends the browser there. For a check that covers all of the module's commands, redirect in middleware."
    else
      raise "#{Reflection.module_name(module)} set the response status to #{status} in command/3, but a command's reply is Hologram's own. Put an action that shows the denial or navigates, or set the status in middleware for a check that covers all of the module's commands."
    end
  end

  # The error page shown for the given response, nil when it is sent as it stands: it isn't an error,
  # it has a body (an empty one included), or the app has no error page for its status.
  defp error_page(%Server{response_body: nil, status: status}) when status in 400..599 do
    PageModuleResolver.resolve_error_page(status)
  end

  defp error_page(_server), do: nil

  # A 416's content-range names the size of the resource the request asked a range of, not the size
  # of the body, so it stays true for the error page shown in its place.
  defp error_page_dropped_headers(416),
    do: List.delete(@body_headers, "content-range")

  defp error_page_dropped_headers(_status), do: @body_headers

  # The status of the command's reply that answers a command middleware ended with the given server
  # struct, nil when the response is sent as it stands. A 1xx, or a 304 that isn't a redirect, can't
  # carry a reply, so the subscription changes queued with one are dropped.
  defp ended_command_reply_status(%Server{status: status} = server) do
    cond do
      status in 200..299 or redirect_target(server) != nil -> 200
      status < 200 or status == 304 or server.__meta__.subscription_ops == %{} -> nil
      true -> status
    end
  end

  # The server struct an error page's run starts from: the one the requested page's run ended with, or
  # the one it started from when it raised, without what belonged to the requested page and the headers
  # that don't fit the error page.
  defp error_page_server_struct(terminal_server_struct, params) do
    response_headers =
      Map.drop(
        terminal_server_struct.response_headers,
        error_page_dropped_headers(terminal_server_struct.status)
      )

    %{
      terminal_server_struct
      | cid: "page",
        next_action: nil,
        params: params,
        response_headers: response_headers,
        status: nil,
        subscriptions: [],
        __meta__: %{
          terminal_server_struct.__meta__
          | own_subscription_removals: %{},
            subscription_ops: %{}
        }
    }
  end

  # The redirect to the given target as the JSON value a command's reply carries. A relative target
  # is resolved against the root, since the command's own address is internal.
  defp encode_redirect(to) do
    to
    |> resolve_redirect_target("/", "")
    |> build_page_data_payload()
    |> Jason.encode!()
    |> Jason.Fragment.new()
  end

  # A user id set on the struct directly skips put_user_id/2's check, so it is checked here, before
  # anything acts on it: the subscriptions it authorizes, the identity announced to the session's
  # other tabs and the session it is persisted to.
  defp ensure_valid_user_id!(server) do
    Server.validate_user_id!(server.user_id)

    :ok
  end

  # Takes the payload of the body produced by `Client.fetchPage` and pulls out what the
  # page-render path needs from the client: the stable JS-context `instance_id`, the subscription
  # keys the client claims to currently hold in its subscription receipt registry, the build the
  # tab runs, which a tab with no data layer doesn't send, whether the page is only prefetched,
  # which a client sends just for a prefetch, the replica whose batches the page says it includes,
  # which a client sends just while it has some queued, the number of the subscription switch (see
  # `extract_switch_number/1`), the last grant the client had heard of (see `extract_last_grant/1`),
  # and the digest of the ported functions the tab's runtime defines, nil for a client on an earlier
  # release (see `list_other_ported_functions/1`). All but the first three come under string keys (see
  # `Client.buildPageRequestPayload`).
  defp extract_page_request_payload(payload) do
    %{instance_id: instance_id, client_claimed_sub_keys: client_claimed_sub_keys} = payload

    client_build = %{
      data_model_digest: Map.get(payload, :data_model_digest),
      protocol_version: Map.get(payload, :protocol_version)
    }

    prefetch? = Map.get(payload, "prefetch?", false)
    client_replica_id = client_replica_id(Map.get(payload, "replica_id"))
    switch_number = extract_switch_number(payload)
    last_grant = extract_last_grant(payload)
    ported_functions_digest = Map.get(payload, "ported_functions_digest")

    {instance_id, client_claimed_sub_keys, client_build, prefetch?, client_replica_id,
     switch_number, last_grant, ported_functions_digest}
  end

  # The last subscription granted from outside a handler that the client had heard of when it sent a
  # request that switches its subscriptions, as `{handshake_id, last_grant_id}`. The ids are comparable
  # only within one stream, so the handshake id names the stream it heard them on, and is empty when no
  # stream has opened yet. Nil when either is missing or malformed, as from a client on an earlier
  # release. Under string keys, for the reason `extract_switch_number/1` gives.
  defp extract_last_grant(payload) do
    case payload do
      %{"last_grant_id" => last_grant_id, "stream_handshake_id" => handshake_id}
      when is_integer(last_grant_id) and is_binary(handshake_id) ->
        {handshake_id, last_grant_id}

      _no_last_grant ->
        nil
    end
  end

  # The number the client gave to a request that switches its subscriptions, nil when it gave none, as
  # a prefetch and a client on an earlier release do. Under a string key, since a server on an earlier
  # release raises on an atom it doesn't know. Anything but an integer counts as none, since the
  # registry compares the number with others and doesn't check it.
  defp extract_switch_number(payload) do
    case Map.get(payload, "switch_number") do
      switch_number when is_integer(switch_number) -> switch_number
      _no_number -> nil
    end
  end

  defp forbid(conn, log_message) do
    Logger.warning(log_message)

    conn
    |> Plug.Conn.put_status(403)
    |> Controller.text("Forbidden")
    |> Plug.Conn.halt()
  end

  # The text an exception is logged with. Reading it runs the app's code, the exception's message/1 and
  # the Inspect implementations of the values in it, and what that throws must not take the place of the
  # exception. The stacktrace is then printed without the arguments its frames can hold, since printing
  # one can be what failed.
  defp format_exception(kind, reason, stacktrace) do
    Exception.format(kind, reason, stacktrace)
  catch
    _kind, _reason ->
      stacktrace_without_args =
        Enum.map(stacktrace, fn
          {module, fun, args, location} when is_list(args) ->
            {module, fun, length(args), location}

          {fun, args, location} when is_list(args) ->
            {fun, length(args), location}

          frame ->
            frame
        end)

      "** (#{kind}) the message can't be read\n" <>
        Exception.format_stacktrace(stacktrace_without_args)
  end

  # Answers a request the CSRF check refused, tagged with the identity it leaves. Two tabs loaded
  # at once start a session each and the browser keeps one cookie, so a tab can send a token for a
  # session the browser no longer holds. The seal the tab sends tells which: for the user the
  # browser holds now, the response carries a token for the session the browser holds, which the
  # tab takes before sending the request again; for another user, it tells the tab the user
  # changed, so it reloads rather than act for a user other than the one its page shows. A
  # request that came with no session gets neither, since a browser that keeps no cookie would
  # otherwise recover or reload forever. The token is for the request's own session, the one any
  # page load would hand out, and a cross-site page can neither send the seal header without a
  # preflight nor read a response header.
  defp refuse_csrf(conn, came_with_session?) do
    Logger.warning("CSRF token validation failed")

    comparison =
      if came_with_session?,
        do: Session.compare_user_seal(conn, get_user_seal(conn)),
        else: :invalid

    conn =
      case comparison do
        :same_user ->
          {conn_with_csrf_token, {masked_csrf_token, _unmasked_csrf_token}} =
            CSRFProtection.ensure_tokens(conn)

          Plug.Conn.put_resp_header(
            conn_with_csrf_token,
            "hologram-csrf-token",
            masked_csrf_token
          )

        :other_user ->
          Plug.Conn.put_resp_header(conn, "hologram-user-changed", "true")

        :invalid ->
          conn
      end

    conn
    |> put_identity_tag_header()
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

  # The seal of the user the page that sent the request acts for (see Session.seal_user/1).
  defp get_user_seal(conn) do
    case Plug.Conn.get_req_header(conn, "x-hologram-user-seal") do
      [seal | _rest] -> seal
      [] -> nil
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

  # The names of the manually ported functions the build's runtime defines, given the digest of the ones
  # the tab's runtime defines. Nil when the two are the same, so that an ordinary navigation carries no
  # list, and for a client on an earlier release, which sends no digest.
  defp list_other_ported_functions(nil), do: nil

  defp list_other_ported_functions(client_digest) do
    if client_digest != ChunkRegistry.lookup_ported_functions_digest() do
      ChunkRegistry.lookup_ported_functions()
    end
  end

  defp log_error_page_exception(message, kind, reason, stacktrace) do
    normalized_reason = Exception.normalize(kind, reason, stacktrace)

    crash_reason =
      if kind == :throw do
        {{:nocatch, normalized_reason}, stacktrace}
      else
        {normalized_reason, stacktrace}
      end

    Logger.error(
      "#{message}:\n\n" <> format_exception(kind, normalized_reason, stacktrace),
      crash_reason: crash_reason
    )
  end

  # The exception is logged, since its message tells the developer what to send instead and the
  # response doesn't carry it.
  defp log_undecodable_body(exception, stacktrace) do
    Logger.error(
      "request body can't be decoded: " <> Exception.format(:error, exception, stacktrace)
    )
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

  # By default web servers log an exception only when the status it declares is a 5xx, since they take
  # any other one for an answer the client was given. Here the client was given a 500, so an exception
  # they skip is logged here.
  defp maybe_log_exception(:error, %WrapperError{reason: reason, stack: stacktrace}, _stacktrace) do
    maybe_log_exception(:error, reason, stacktrace)
  end

  defp maybe_log_exception(:error, reason, stacktrace) do
    exception = Exception.normalize(:error, reason, stacktrace)

    if !server_error_exception?(exception) do
      :error
      |> format_exception(exception, stacktrace)
      |> Logger.error(crash_reason: {exception, stacktrace})
    end
  end

  defp maybe_log_exception(_kind, _reason, _stacktrace), do: :ok

  # Only for tabs on the bundles of v0.13.0 to v0.13.5. A later one shows no pair here: it takes the
  # sessionReplica every handshake brings.
  #
  # A tab on one of those that counts its batches in memory asks for an identity no other tab can
  # hold, and opens no stream until it's answered. The identity in its page can't be that, since a
  # browser can serve one cached page to two tabs. Nothing is recorded: the signed statement is the
  # whole of what makes the id usable.
  #
  # The tab shows the identity it holds, and the new one belongs to the same owner, so it can do no
  # more than that one could. Bound to the session alone, the writes the tab has queued would be
  # applied as whoever has signed in on that session since. An identity that no longer verifies
  # earns no new one: the tab switches to the sessionReplica of the same answer, and asks again
  # showing that one.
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

  # In dev a live reload builds first the page each tab rendered last, which is most often the page it
  # shows. The page is noted with the versions read before its render (see maybe_read_asset_versions/0),
  # so live reload can tell the tab about a rebuild of the page it missed, and an error page with the
  # page it is shown in place of, whose rebuild can bring that page back.
  #
  # A first page also renders the tab's document, which loads the app's assets and Hologram's bundles,
  # so it is noted for a change to them the tab missed. A later page leaves the tab's document as it is.
  # The document is noted after the page: live reload keeps a tab's document only while it keeps the
  # tab's page.
  defp maybe_note_page_rendered(nil, _page_module, _renderer_opts), do: :ok

  defp maybe_note_page_rendered(instance_id, page_module, renderer_opts) do
    if Hologram.env() == :dev do
      asset_versions = renderer_opts[:asset_versions]

      LiveReload.page_rendered(
        instance_id,
        page_module,
        asset_versions,
        renderer_opts[:requested_page_module]
      )

      if renderer_opts[:initial_page?],
        do: LiveReload.document_rendered(instance_id, asset_versions)
    end
  end

  # The versions of the app's assets, Hologram's bundles and the pages that the tab's page is noted
  # with (see maybe_note_page_rendered/3), nil outside dev.
  defp maybe_read_asset_versions do
    if Hologram.env() == :dev, do: LiveReload.asset_versions()
  end

  # Stamped ahead of the announcement, so that the streams hearing of a change and the response
  # making it name the same tag.
  defp announce_identity_change(conn, pre_server, post_server) do
    stamped_conn = stamp_identity_change(conn, pre_server, post_server)

    publish_identity_change(stamped_conn, pre_server, post_server)

    stamped_conn
  end

  # The target of the redirect that middleware ended the command with, for the client to follow.
  defp maybe_put_redirect(reply, nil), do: reply

  defp maybe_put_redirect(reply, redirect), do: Map.put(reply, :redirect, redirect)

  # Names the identity the reply leaves behind to a tab that follows another one, so the tab takes it
  # before it runs what the reply pushes. The tags are compared rather than the users before and
  # after the command, so a tab that missed an earlier change hears of it too. The plain JSON
  # spelling is a page's (see page_fields/1).
  defp maybe_put_identity(reply, %{identity_tag: nil}, _identity_tag, _user_id), do: reply

  defp maybe_put_identity(reply, %{identity_tag: identity_tag}, identity_tag, _user_id), do: reply

  defp maybe_put_identity(reply, client_identity, identity_tag, user_id) do
    identity = %{
      actorEntityId: Auth.canonical_id(user_id),
      actorKey: Auth.actor_key(user_id),
      identityTag: identity_tag
    }

    # The row is filed under the tab's model, by its bundle's sync code.
    {user_rows, sync_tokens_digest, inverses} =
      Renderer.try_session_user_rows(user_id, fn ->
        client_identity.data_model_digest == History.client_digest() and
          client_identity.protocol_version == Frame.protocol_version()
      end)

    identity_with_row =
      if user_rows do
        Map.merge(identity, %{
          inverses: inverses,
          syncTokensDigest: sync_tokens_digest,
          userRow: user_rows
        })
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
  # its client code names, the ones its params need, the ones its state needs, and the ones its self
  # echoes need. An error page's params are its own: no client code can read the requested page's.
  defp page_chunk_digests(page_module, page_params, state_chunk_digests, self_echoes) do
    [
      ChunkRegistry.lookup_page(page_module),
      ChunkRegistry.lookup_term(page_params),
      state_chunk_digests,
      ChunkRegistry.lookup_term(self_echoes)
    ]
    |> Enum.concat()
    |> Enum.uniq()
    |> Enum.sort()
  end

  # The fields describing a page that the first page's boot data and a navigation's payload share.
  # The acting user, the browser's batches the rows include, the rows the render read, what the
  # inverse sets in them reverse, the ids of the ones each query was answered with, the point it read
  # them at, the digest of the sync tokens the point was worked out under, how far the log went when
  # they were read, the digest of the rules they were judged by and the node's rebuild seq are plain
  # JSON, which the data layer reads as it is, so they are nested as they are rather than serialized
  # as terms.
  #
  # The acting user goes twice. As exact text (see Auth.actor_key/1), it names whose rows and queued
  # writes the browser holds, and two users of the same browser must stay apart there whatever their
  # ids. As the data layer reads it - a user entity's id, or nil for a user id no user entity can
  # have, like an app's own serial id - it is what the browser's rules and grants ask about, so they
  # answer such a session as the server does, a visitor.
  #
  # Only an error page's carry the requested page, and only those of one shown for an exception carry
  # the server error.
  defp page_fields(%{
         chunk_digests: chunk_digests,
         mount_data: mount_data,
         page_digest: page_digest,
         requested_page: requested_page,
         self_echoes: self_echoes,
         server_error: server_error,
         sub_receipt_adds: sub_receipt_adds,
         sub_receipt_drops: sub_receipt_drops
       }) do
    fields = %{
      actorEntityId: Auth.canonical_id(mount_data.actor_user_id),
      actorKey: Auth.actor_key(mount_data.actor_user_id),
      buildDigest: ChunkRegistry.lookup_build_digest(),
      chunks: chunk_digests,
      chunksDigest: ChunkRegistry.lookup_chunks_digest(),
      componentRegistry: serialize_to_fragment(mount_data.component_registry),
      pageDigest: page_digest,
      pageModule: serialize_to_fragment(mount_data.page_module),
      pageParams: serialize_to_fragment(mount_data.page_params),
      selfEchoes: serialize_to_fragment(self_echoes),
      subReceiptAdds: serialize_to_fragment(sub_receipt_adds),
      subReceiptDrops: serialize_to_fragment(sub_receipt_drops),
      syncAnswers: mount_data.sync_answers,
      syncApplied: applied_fields(mount_data.sync_applied),
      syncCountTypes: mount_data.sync_count_types,
      syncCounts: mount_data.sync_counts,
      syncInverses: mount_data.sync_inverses,
      syncLazyKeys: mount_data.sync_lazy_keys,
      syncLogSeq: mount_data.sync_log_seq,
      syncPoint: mount_data.sync_point,
      syncPolicyDigest: mount_data.sync_policy_digest,
      syncRebuildSeq: mount_data.sync_rebuild_seq,
      syncRows: mount_data.sync_rows,
      syncTokensDigest: mount_data.sync_tokens_digest
    }

    fields
    |> put_requested_page(requested_page)
    |> put_server_error(server_error)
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

  # The client takes in the body of a 2xx response as a command's reply. With any other status it needs
  # the header to tell a reply from a body that middleware wrote.
  defp put_command_reply_status(conn, 200), do: Plug.Conn.put_status(conn, 200)

  defp put_command_reply_status(conn, status) do
    conn
    |> Plug.Conn.put_status(status)
    |> Plug.Conn.put_resp_header("hologram-command-reply", "true")
  end

  # Keeps a content type a plug ahead of Hologram left on the connection.
  defp put_html(conn, html) do
    typed_conn =
      case Plug.Conn.get_resp_header(conn, "content-type") do
        [] -> Plug.Conn.put_resp_content_type(conn, "text/html")
        _content_type -> conn
      end

    Plug.Conn.resp(typed_conn, conn.status || 200, html)
  end

  # Announces the identity change a run made, if any, under the tag the given connection's stamp
  # gives it. The tag is made from the identity the run ends with, since a connection that isn't
  # decorated yet still holds the previous one.
  defp publish_identity_change(stamped_conn, pre_server, post_server) do
    identity_tag = Session.identity_tag(stamped_conn, post_server.session_id, post_server.user_id)

    Realtime.maybe_announce_identity_change(pre_server, post_server, identity_tag)
  end

  # Publishes the identity announce and the broadcasts of a command that middleware ended, and applies
  # its decorations to the connection. Takes the function that publishes the broadcasts.
  defp publish_and_decorate_ended_command(conn, server_struct, ended_server_struct, flush) do
    announced_conn = announce_identity_change(conn, server_struct, ended_server_struct)
    flushed_server_struct = flush.(ended_server_struct)
    decorated_conn = decorate_conn(announced_conn, server_struct, flushed_server_struct)

    {decorated_conn, flushed_server_struct}
  end

  # Replaces the instance's whole set of subscriptions with the ones its new page declares, given as
  # `{sub_key, valid_from}` pairs. Not called for a prefetched page, which isn't the tab's page yet. A
  # miss is legitimate on an initial render, where no connection exists yet and the receipts ride the
  # response into the handshake.
  defp publish_subscriptions(
         %Server{instance_id: nil},
         _subscriptions,
         _switch_number,
         _last_grant
       ),
       do: :ok

  defp publish_subscriptions(server, subscriptions, switch_number, last_grant) do
    broadcast_subscription_replacement(
      server.instance_id,
      subscriptions,
      server.user_id,
      switch_number,
      last_grant
    )
  end

  # Tells the client which identity this response leaves behind (see Session.identity_tag/1), so it
  # can tell when the user changed and stop restoring the pages it saved for the previous one, and
  # gives it the sealed user (see Session.seal_user/1), which it sends back for the server to tell
  # whether a refused request was sent for the user the browser holds now. Read after the session
  # ops and the user id are applied, so both name the identity the browser holds once it has the
  # response.
  defp put_identity_tag_header(conn) do
    conn
    |> Plug.Conn.put_resp_header("hologram-identity-tag", Session.identity_tag(conn))
    |> Plug.Conn.put_resp_header("hologram-user-seal", Session.seal_user(conn))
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
      _malformed -> send_sync_body_error(conn, :invalid)
    end
  end

  # Sets the payload as the JSON body through Jason, whatever JSON library the app's Phoenix is
  # configured with: the serialized terms the payload nests are fragments only Jason can write.
  defp put_json(conn, payload) do
    body = Jason.encode_to_iodata!(payload)

    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.resp(conn.status || 200, body)
  end

  # Marks a response as carrying page data, so the client can tell one from a response a page's
  # middleware or init/3 wrote itself. Status alone cannot: either is free to answer 200 with a body
  # of its own, which is a page's answer rather than a page.
  defp put_page_data(conn, payload) do
    conn
    |> Plug.Conn.put_resp_header("hologram-page-data", "true")
    |> put_json(payload)
  end

  # The page that was asked for when an error page was rendered in its place.
  defp put_requested_page(fields, nil), do: fields

  defp put_requested_page(fields, %{module: module, params: params}) do
    Map.put(fields, :requestedPage, %{
      pageModule: serialize_to_fragment(module),
      pageParams: serialize_to_fragment(params)
    })
  end

  # The body comes from put_response_body/2 (developer-set) - content safety is the caller's.
  defp put_response(conn, server) do
    Plug.Conn.resp(conn, server.status, server.response_body || "")
  end

  # The names of the functions the build's runtime defines, only for a tab whose runtime defines others.
  defp put_ported_functions(payload, nil), do: payload

  defp put_ported_functions(payload, names), do: Map.put(payload, :portedFunctions, names)

  # The text of the exception an error page was rendered for.
  defp put_server_error(fields, nil), do: fields

  defp put_server_error(fields, lines), do: Map.put(fields, :serverError, lines)

  # What a page's middleware or init/3 answered, in the form the client can act on.
  #
  # A redirect is data, because a redirect cannot survive the trip: the fetch this answers either
  # follows it out of sight or is refused its Location. Everything else is sent as it stands, status
  # and all, since those are dead ends rather than navigations - the client hands the path to the
  # browser, which shows exactly what a typed-in URL would have shown. Keeping the real status is
  # also what keeps a denial legible to logs and proxies rather than reading as success.
  defp put_terminal_page_data(conn, server) do
    case redirect_target(server) do
      nil ->
        put_response(conn, server)

      to ->
        redirect = resolve_redirect_target(to, conn.request_path, conn.query_string)

        # The headers travel even though the redirect itself does not: they were applied with the
        # run's other decorations, and whatever sets one alongside a redirect means it for the
        # response. Location is left behind, since the payload carries the target and a
        # location on the 200 this sends would name somewhere the client is not going. The content
        # type is left behind with it, since it labeled a body that does not travel and this sends
        # JSON.
        conn
        |> Plug.Conn.delete_resp_header("location")
        |> Plug.Conn.delete_resp_header("content-type")
        |> put_page_data(build_page_data_payload(redirect))
    end
  end

  # An error page is rendered for a response whose status is set already. Raising is what tells the
  # author, since neither the new status nor a redirect would reach the browser.
  defp raise_error_page_status!(error_page, status, response_status) do
    raise Hologram.MisuseError,
      message:
        "error page #{Reflection.module_name(error_page)} set the response status to #{status}, but it's shown for a response that already has the status #{response_status}. Render what the error page should show, or have the requested page's middleware or init/3 end the request with put_redirect or with a body (put_response_body), which is sent without an error page."
  end

  # Reads the Hologram-serialized JSON body of a client's request that Plug.Parsers parsed. A payload
  # of the wrong shape is an error (see client_payload?/3), and so is a body that can't be decoded or
  # holds a value the client can't send.
  defp read_payload(conn, list_key, valid_item?) do
    with {:ok, payload} <- deserialize_body(conn),
         true <- client_payload?(payload, list_key, valid_item?) do
      {:ok, payload}
    else
      _malformed -> :error
    end
  end

  defp deserialize_body(conn) do
    payload =
      conn.body_params
      |> Map.get("_json")
      |> Deserializer.deserialize()

    {:ok, payload}
  rescue
    exception ->
      log_undecodable_body(exception, __STACKTRACE__)
      :error
  end

  # Where the given response redirects to, nil when it isn't a redirect.
  defp redirect_target(%Server{status: status} = server) when status in 300..399 do
    server.response_headers["location"]
  end

  defp redirect_target(_server), do: nil

  # Leaves out the keys bound for another owner than the command's user, whose receipt would be signed
  # for that user: the server would refuse it after a logout or a login, and it could take the place of
  # a good one the tab got meanwhile. No receipt is better, and the next refresh sends one signed for the
  # owner. This is known only when the connection is on this node. The answer of another node doesn't
  # name the owners, since nodes on an earlier release fix its shape, so all the keys stay then.
  defp reject_other_owners_keys(keys, server) do
    owners = SubscriptionRegistry.bindings_of(server.instance_id) || %{}

    Enum.reject(keys, fn key ->
      case owners do
        %{^key => owner_id} -> owner_id != server.user_id
        _unknown_owner -> false
      end
    end)
  end

  # A subscription is valid from the time its receipt was signed. One whose receipt is refused because
  # it was removed goes along with no time, so that the connection tells the client to drop it, unless
  # it's bound again by then.
  #
  # Every binding is tagged with the current user, the ones of anonymous receipts included, as a page
  # request tags them. So the connection counts the removals of the current user for all of them, while
  # the check of an anonymous receipt here counts no user's.
  defp replace_subscriptions(
         instance_id,
         receipts,
         session_id,
         user_id,
         switch_number,
         last_grant
       ) do
    subscriptions =
      Enum.flat_map(receipts, fn token ->
        case check_receipt(token, instance_id, session_id, user_id) do
          {:valid, receipt} -> [{{receipt.channel, receipt.cid}, receipt.created_at}]
          {:tombstoned, receipt} -> [{{receipt.channel, receipt.cid}, nil}]
          :invalid -> []
        end
      end)

    broadcast_subscription_replacement(
      instance_id,
      subscriptions,
      user_id,
      switch_number,
      last_grant
    )
  end

  # A path param wins over a query param of the same name: the route names it, so the path is
  # where it belongs.
  defp resolve_page_params(path, query_string, page_module) do
    query_string
    |> URI.decode_query()
    |> Map.merge(extract_params(path, page_module))
    |> Page.resolve_params(page_module)
  end

  # The given URL as given when it names a scheme, a host or a path from the root, which a browser
  # takes a leading backslash for too. Any other URL is resolved against the given path and query
  # string, with each backslash in its path read as a slash, as a browser does.
  defp resolve_relative_url(url, base_path, base_query_string) do
    uri = URI.parse(url)

    if uri.scheme || uri.host || String.starts_with?(uri.path || "", ["/", "\\"]) do
      url
    else
      base_query = if base_query_string != "", do: base_query_string

      # The scheme and the host only make the base a URL that can be merged onto.
      base_uri = %URI{scheme: "http", host: "localhost", path: base_path, query: base_query}

      slashed_uri = %{uri | path: uri.path && String.replace(uri.path, "\\", "/")}

      %URI{fragment: fragment, path: path, query: query} = URI.merge(base_uri, slashed_uri)

      # What follows two slashes at the start, or a slash and a backslash, would read as a host.
      rooted_path = if String.starts_with?(path, ["//", "/\\"]), do: "/." <> path, else: path

      URI.to_string(%URI{fragment: fragment, path: rooted_path, query: query})
    end
  end

  # Renders an error page in place of the response the requested page's run ended with, or of the one it
  # never got to when it raised, with the status of the given terminal server struct. The identity
  # announce and the decorations compare against the server struct the requested page's run started
  # from, so what the terminal server struct and the error page's run changed is applied once. The
  # result names the requested page with its params, so the client knows which page it stands in for.
  defp run_error_page_lifecycle(
         conn,
         error_page,
         page_module,
         server_struct,
         terminal_server_struct,
         client_claimed_sub_keys,
         renderer_opts
       ) do
    status = terminal_server_struct.status
    params = %{status: status}

    error_page_server_struct = error_page_server_struct(terminal_server_struct, params)

    middleware_server_struct =
      Context.with_actor(error_page_server_struct.user_id, fn ->
        Middleware.run(error_page_server_struct, error_page.__middleware__())
      end)

    if middleware_server_struct.status do
      raise_error_page_status!(error_page, middleware_server_struct.status, status)
    end

    case Renderer.render_page(error_page, params, middleware_server_struct, renderer_opts) do
      {:terminal, init_server_struct} ->
        raise_error_page_status!(error_page, init_server_struct.status, status)

      rendered_page ->
        {:rendered, rendered_conn, result} =
          conn
          |> Plug.Conn.put_status(status)
          |> complete_page_lifecycle(
            error_page,
            server_struct,
            rendered_page,
            client_claimed_sub_keys,
            Keyword.put(renderer_opts, :requested_page_module, page_module)
          )

        requested_page = %{module: page_module, params: server_struct.params}

        {:rendered, rendered_conn, %{result | requested_page: requested_page}}
    end
  end

  # Everything a page response does before it is sent: middleware, render, subscription transition, the
  # build of the response and the broadcasts. The build gets the connection with every decoration the
  # run accumulated already applied - headers, session and cookie operations, the user id. Returns the
  # connection with the response set, or the error page to show in its place, which is yet to run.
  #
  # A page must behave the same whichever form it is asked for, markup or data, which it only does
  # while there is one of these to run.
  defp run_page_lifecycle(
         conn,
         page_module,
         server_struct,
         client_claimed_sub_keys,
         renderer_opts,
         build_response
       ) do
    middleware_server_struct =
      Context.with_actor(server_struct.user_id, fn ->
        Middleware.run(server_struct, page_module.__middleware__())
      end)

    if middleware_server_struct.status do
      end_page_lifecycle(
        conn,
        server_struct,
        middleware_server_struct,
        renderer_opts,
        build_response
      )
    else
      case Renderer.render_page(
             page_module,
             server_struct.params,
             middleware_server_struct,
             renderer_opts
           ) do
        {:terminal, init_server_struct} ->
          end_page_lifecycle(
            conn,
            server_struct,
            init_server_struct,
            renderer_opts,
            build_response
          )

        rendered_page ->
          rendered =
            complete_page_lifecycle(
              conn,
              page_module,
              server_struct,
              rendered_page,
              client_claimed_sub_keys,
              renderer_opts
            )

          {:built, build_and_publish(rendered, server_struct, renderer_opts, build_response)}
      end
    end
  end

  # Every decoration the run accumulated, whichever response the caller goes on to send. Headers
  # merge by key, so one the run set replaces a default the connection came with, like the
  # cache-control Plug puts on every response. A content type or a content security policy never
  # reaches here from a render or a command, which raise on either. The page data marker is put
  # after this by the build that owns it, so it wins. The identity tag goes last, so it is of the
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

  defp send_built_response(conn) do
    conn
    |> Plug.Conn.send_resp()
    |> Plug.Conn.halt()
  end

  # Sends the reply that the client takes in after a command, with the identity it leaves when the tab
  # follows another one. The connection has the decorations applied already.
  defp send_command_reply(conn, server_struct, client_identity, result) do
    %{next_action: next_action, self_echoes: self_echoes} = result

    # A next action the format cannot carry fails the command, and the reply says why in the
    # action's place.
    {action, command_status} =
      case Serializer.serialize(next_action) do
        {:ok, serialized_next_action} -> {Jason.Fragment.new(serialized_next_action), 1}
        {:error, message} -> {message, 0}
      end

    reply = %{
      action: action,
      # The chunks the struct types in the action and in the self echoes need, which the client
      # loads before it runs them.
      chunks: ChunkRegistry.lookup_term({next_action, self_echoes}),
      selfEchoChannels: serialize_to_fragment(result.self_echo_channels),
      selfEchoes: serialize_to_fragment(self_echoes),
      status: command_status,
      subReceiptAdds: serialize_to_fragment(result.sub_receipt_adds),
      subReceiptDrops: serialize_to_fragment(result.sub_receipt_drops),
      subReceiptDropsRefused: result.sub_receipt_drops_refused
    }

    complete_reply =
      reply
      |> maybe_put_redirect(result.redirect)
      |> maybe_put_identity(client_identity, Session.identity_tag(conn), server_struct.user_id)

    conn
    |> send_json(complete_reply)
    |> Plug.Conn.halt()
  end

  # Sends the response with the error page shown for an exception, or the notice document that takes
  # its place (see build_exception_response/3), and returns nil when that fails, as when the client
  # is gone or a before_send callback raises. What goes wrong here is logged rather than raised, so it
  # doesn't take the place of the exception the error page is shown for.
  defp send_exception_response({:notice, initial_conn}) do
    DevNotice.send_document(initial_conn)
  catch
    kind, reason ->
      log_error_page_exception(
        "Sending the notice document for an exception failed",
        kind,
        reason,
        __STACKTRACE__
      )

      nil
  end

  defp send_exception_response(built_conn) do
    send_built_response(built_conn)
  catch
    kind, reason ->
      log_error_page_exception(
        "Sending the error page for an exception failed",
        kind,
        reason,
        __STACKTRACE__
      )

      nil
  end

  defp send_json(conn, payload) do
    conn
    |> put_json(payload)
    |> Plug.Conn.send_resp()
  end

  defp send_command_body_error(conn, :invalid), do: send_text(conn, 400, "body must be JSON")

  defp send_command_body_error(conn, :malformed), do: send_text(conn, 400, "Bad Request")

  defp send_command_body_error(conn, :timeout), do: send_text(conn, 408, "Request Timeout")

  # The header tells the client that the 413 is Hologram's and not a proxy's, so that it can show the
  # text.
  defp send_command_body_error(conn, reason) do
    message =
      case reason do
        :memory_limit ->
          "decoding the command takes more than the limit of " <>
            "#{div(CappedProcess.max_decode_memory(), 1_000_000)} MB of memory"

        :too_large ->
          "the command takes more than the limit of #{@max_command_size} bytes"

        :too_many_regex_bytes ->
          "the command holds more than the limit of " <>
            "#{Deserializer.max_client_regex_bytes()} bytes of regexes"

        :too_many_regexes ->
          "the command holds more than the limit of #{Deserializer.max_client_regexes()} regexes"
      end

    Logger.warning("Command refused: #{message}")

    conn
    |> Plug.Conn.put_resp_header("hologram-command-too-large", "true")
    |> send_text(413, message)
  end

  defp send_sync_body_error(conn, :invalid), do: send_text(conn, 400, "Bad Request")

  defp send_sync_body_error(conn, :timeout), do: send_text(conn, 408, "Request Timeout")

  defp send_sync_body_error(conn, :too_large), do: send_text(conn, 413, "Content Too Large")

  defp send_write_body_error(conn, reason) do
    {status, message} =
      case reason do
        :memory_limit -> {413, "Content Too Large"}
        :too_large -> {413, "Content Too Large"}
        :timeout -> {408, "Request Timeout"}
        :invalid -> {400, "body must be a JSON object"}
      end

    conn
    |> put_write_batch_limit_header(reason)
    |> Plug.Conn.put_status(status)
    |> Controller.text(message)
    |> Plug.Conn.halt()
  end

  # Names the limit the batch went over on the server's own 413, so a browser can tell it from a
  # proxy's - which carries none - and say what to change.
  defp put_write_batch_limit_header(conn, :memory_limit) do
    Plug.Conn.put_resp_header(
      conn,
      "hologram-write-batch-memory-limit",
      Integer.to_string(WriteBatchBody.max_memory())
    )
  end

  # A tab opened before a deploy lowered the limit still checks its batches against the old one.
  defp put_write_batch_limit_header(conn, :too_large) do
    Plug.Conn.put_resp_header(
      conn,
      "hologram-write-batch-limit",
      Integer.to_string(Hologram.max_write_batch_size())
    )
  end

  defp put_write_batch_limit_header(conn, _reason), do: conn

  # Transport only: what a batch becomes is Hologram.WriteBatch's, the spelling of its answer
  # included - so that a repeated batch is answered with what its first arrival produced, only the
  # grants it names read again.
  defp send_write_response(conn) do
    response =
      case WriteBatch.run(conn.body_params, Server.from(conn)) do
        {:ok, answer} ->
          Controller.json(conn, answer)

        {:invalid, message} ->
          conn
          |> Plug.Conn.put_status(400)
          |> Controller.text(message)
      end

    Plug.Conn.halt(response)
  end

  # Whether the status the exception declares is a 5xx, which it is when it declares none. A status
  # given by name, which a Plug.Exception implementation may return, doesn't count as one, since not
  # every web server logs an exception with it. Reading the status raises when it isn't a valid one,
  # like a nil plug_status, and an implementation can throw or exit. None of that must take the place of
  # the exception itself.
  defp server_error_exception?(exception) do
    Plug.Exception.status(exception) in 500..599
  catch
    _kind, _reason -> false
  end

  # The exception's text, as the lines the client shows over the error page. Nil when the client shows
  # no errors in the page, and always in production, whatever the settings say: an app can have the
  # client's own errors shown there, and its visitors must not get the server's along with them. Nil
  # also when the text can't be read, as when the exception's message/1 throws, since the error page is
  # worth sending without it.
  defp server_error_lines(
         :error,
         %WrapperError{kind: kind, reason: reason, stack: stacktrace},
         _stacktrace
       ) do
    server_error_lines(kind, reason, stacktrace)
  end

  defp server_error_lines(kind, reason, stacktrace) do
    if Hologram.env() in [:dev, :test] and Hologram.client_error_overlay?() do
      Diagnostic.exception_to_lines(kind, reason, stacktrace)
    end
  catch
    _kind, _reason -> nil
  end

  # Whether the tab runs a build other than the server's. A tab that sends no digest has no data
  # layer, so no rows to file, and isn't checked.
  defp other_build?(%{data_model_digest: nil}), do: false

  defp other_build?(%{data_model_digest: data_model_digest, protocol_version: protocol_version}) do
    data_model_digest != History.client_digest() or protocol_version != Frame.protocol_version()
  end

  # No page for the client to file, and no page-data header, so the client loads the page as a new
  # document. Never cached, since the same request from a tab of this build gets the page.
  defp refuse_other_build_page_request(conn) do
    conn
    |> Plug.Conn.put_resp_header("cache-control", "no-store")
    |> Plug.Conn.send_resp(409, "")
    |> Plug.Conn.halt()
  end

  defp send_text(conn, status, text) do
    conn
    |> Plug.Conn.put_status(status)
    |> Controller.text(text)
    |> Plug.Conn.halt()
  end

  defp sub_key?({_channel, _cid}), do: true

  defp sub_key?(_term), do: false

  defp sub_keys(subscriptions) do
    Enum.map(subscriptions, fn {sub_key, _valid_from} -> sub_key end)
  end

  # A term travels as a nested JSON value rather than as a JSON string holding one: the client then
  # parses the response once, and no quote inside the term is escaped on the way.
  defp serialize_to_fragment(term) do
    serialized = Serializer.serialize!(term)
    Jason.Fragment.new(serialized)
  end

  defp same_site_to_string(:lax), do: "Lax"

  defp same_site_to_string(:none), do: "None"

  defp same_site_to_string(:strict), do: "Strict"

  defp same_site_to_string(nil), do: nil

  # Stamps an identity change on the session, which the response saves and the tag announced to the
  # session's streams names (see publish_identity_change/3).
  defp stamp_identity_change(conn, pre_server, post_server) do
    if {pre_server.session_id, pre_server.user_id} ==
         {post_server.session_id, post_server.user_id} do
      conn
    else
      Session.stamp_identity(conn)
    end
  end

  defp tombstoned?(receipt, instance_id, session_id, authorizing_user_id) do
    identities =
      Enum.reject(
        [instance: instance_id, session: session_id, user: authorizing_user_id],
        fn {_kind, id} -> is_nil(id) end
      )

    removed_at = Tombstone.newest({receipt.channel, receipt.cid}, identities)

    removed_at != nil and removed_at >= receipt.created_at
  end

  # The keys of the given `{sub_key, valid_from}` pairs, without the ones refused already, whose time
  # is nil.
  defp unrefused_sub_keys(subscriptions) do
    for {sub_key, valid_from} <- subscriptions, valid_from != nil, do: sub_key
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
