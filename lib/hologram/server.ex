defmodule Hologram.Server do
  alias Hologram.Component.Action
  alias Hologram.MisuseError
  alias Hologram.Router.Helpers, as: RouterHelpers
  alias Hologram.Runtime.ClientTerm
  alias Hologram.Runtime.Cookie
  alias Hologram.Runtime.PlugConnUtils
  alias Hologram.Runtime.Session
  alias Hologram.Server.Broadcast
  alias Hologram.Server.Metadata
  alias Hologram.Server.Status

  defstruct broadcasts: [],
            cid: nil,
            cookies: %{},
            host: nil,
            instance_id: nil,
            ip: nil,
            method: nil,
            next_action: nil,
            params: %{},
            path: nil,
            port: nil,
            query: %{},
            raw_query: nil,
            request_headers: %{},
            response_body: nil,
            response_headers: %{},
            scheme: nil,
            session: %{},
            session_id: nil,
            stash: %{},
            status: nil,
            subscriptions: [],
            user_id: nil,
            __meta__: %Metadata{}

  @type identity_id :: String.t() | integer

  @reserved_session_keys Session.reserved_keys()

  @type t :: %__MODULE__{
          broadcasts: [Broadcast.t()],
          cid: String.t() | nil,
          cookies: %{String.t() => any()},
          host: String.t() | nil,
          instance_id: String.t() | nil,
          ip: String.t() | nil,
          method: atom() | nil,
          next_action: Action.t() | nil,
          params: %{atom => any},
          path: String.t() | nil,
          port: :inet.port_number() | nil,
          query: %{String.t() => String.t()},
          raw_query: String.t() | nil,
          request_headers: %{String.t() => String.t()},
          response_body: iodata() | nil,
          response_headers: %{String.t() => String.t()},
          scheme: :http | :https | nil,
          session: %{String.t() => any()},
          session_id: identity_id | nil,
          stash: %{atom() => any()},
          status: pos_integer() | nil,
          subscriptions: [tuple],
          user_id: identity_id | nil,
          __meta__: Metadata.t()
        }

  # Standard HTTP methods mapped to their atom form. Any other method (WebDAV
  # verbs, scanner noise) degrades to :unknown rather than raising.
  @request_methods %{
    "connect" => :connect,
    "delete" => :delete,
    "get" => :get,
    "head" => :head,
    "options" => :options,
    "patch" => :patch,
    "post" => :post,
    "put" => :put,
    "trace" => :trace
  }

  @doc false
  @spec __helper_imports__() :: keyword
  def __helper_imports__ do
    [
      append_response_header: 3,
      delete_cookie: 2,
      delete_response_header: 2,
      delete_session: 2,
      delete_stash: 2,
      delete_user_id: 1,
      get_cookie: 2,
      get_cookie: 3,
      get_request_header: 2,
      get_request_header: 3,
      get_response_header: 2,
      get_response_header: 3,
      get_session: 2,
      get_session: 3,
      get_stash: 2,
      get_stash: 3,
      put_cookie: 3,
      put_cookie: 4,
      put_redirect: 2,
      put_redirect: 3,
      put_response_body: 2,
      put_response_header: 3,
      put_session: 3,
      put_stash: 3,
      put_status: 2,
      put_user_id: 2,
      referrer_url: 1,
      request_url: 1
    ]
  end

  @doc """
  Appends a value to a response header, keeping any existing value.

  The header name is downcased. If the header already has a value, the new value is
  appended after a comma. Use `put_response_header/3` to replace instead of append.

  The same two headers as for `put_response_header/3` are Hologram's own on a response it
  writes.

  ## Parameters

    * `server` - The server struct
    * `name` - The header name (string)
    * `value` - The header value to append (string)
  """
  @spec append_response_header(t(), String.t(), String.t()) :: t()
  def append_response_header(server, name, value)

  def append_response_header(server, name, value) when is_binary(name) and is_binary(value) do
    key = String.downcase(name)
    ensure_not_cookie_header!(key)

    new_value =
      case Map.fetch(server.response_headers, key) do
        {:ok, existing} -> existing <> ", " <> value
        :error -> value
      end

    %{server | response_headers: Map.put(server.response_headers, key, new_value)}
  end

  # TODO: reconsider if this argument validation is needed once Elixir has static typing
  def append_response_header(_server, name, value) do
    raise ArgumentError,
          "Response header name and value must be strings, but received #{inspect(name)} and #{inspect(value)}"
  end

  @doc """
  Removes a cookie from the server struct and marks it for deletion in the client's browser.

  If the cookie exists, it is removed from the server struct's cookies data and a delete 
  operation is recorded in the metadata. If the cookie does not exist, this function 
  is a no-op and returns the server struct unchanged.

  A cookie the browser sent that was left out of the server struct, since it can't be decoded or
  holds a refused value, is marked for deletion too.

  ## Parameters

    * `server` - The server struct
    * `key` - The cookie name to delete (must be a string)

  ## Examples

      iex> server = %Hologram.Server{cookies: %{"user_id" => "123", "theme" => "dark"}}
      iex> delete_cookie(server, "user_id")
      %Hologram.Server{cookies: %{"theme" => "dark"}}

      iex> # Deleting a nonexistent cookie is a no-op
      iex> server = %Hologram.Server{cookies: %{"theme" => "dark"}}
      iex> delete_cookie(server, "nonexistent")
      %Hologram.Server{cookies: %{"theme" => "dark"}}

      iex> server = %Hologram.Server{}
      iex> delete_cookie(server, "any_key")
      %Hologram.Server{cookies: %{}}
  """
  @spec delete_cookie(t, String.t()) :: t
  def delete_cookie(server, key) do
    if is_map_key(server.cookies, key) or key in server.__meta__.unreadable_cookies do
      new_cookies = Map.delete(server.cookies, key)

      new_cookie_ops = Map.put(server.__meta__.cookie_ops, key, :delete)
      new_meta = %{server.__meta__ | cookie_ops: new_cookie_ops}

      %{server | cookies: new_cookies, __meta__: new_meta}
    else
      server
    end
  end

  @doc """
  Removes a response header from the server struct so it will not be sent.

  The header name is downcased to match how headers are stored. Removing a header
  that is not present is a no-op.

  ## Parameters

    * `server` - The server struct
    * `name` - The header name (string)
  """
  @spec delete_response_header(t(), String.t()) :: t()
  def delete_response_header(server, name)

  def delete_response_header(server, name) when is_binary(name) do
    key = String.downcase(name)
    ensure_not_cookie_header!(key)

    new_response_headers = Map.delete(server.response_headers, key)
    %{server | response_headers: new_response_headers}
  end

  # TODO: reconsider if this argument validation is needed once Elixir has static typing
  def delete_response_header(_server, name) do
    raise ArgumentError, "Response header name must be a string, but received #{inspect(name)}"
  end

  @doc """
  Removes a session entry from the server struct and marks it for deletion in the client's browser.

  If the session entry exists, it is removed from the server struct's session data and a delete 
  operation is recorded in the metadata. If the session entry does not exist, this function 
  is a no-op and returns the server struct unchanged.

  Atom keys are automatically converted to string.

  Raises `Hologram.MisuseError` for a key Hologram keeps its own session state under -
  `:hologram_csrf_token`, `:hologram_session_id` and `:hologram_user_id`. The user id is cleared
  with `delete_user_id/1`.

  ## Parameters

    * `server` - The server struct
    * `key` - The session entry name to delete (atom or string)
  """
  @spec delete_session(t, atom | String.t()) :: t
  def delete_session(server, key)

  def delete_session(server, key) when is_atom(key) do
    delete_session(server, Atom.to_string(key))
  end

  def delete_session(_server, key) when key in @reserved_session_keys do
    raise_reserved_session_key!(key)
  end

  def delete_session(server, key) when is_map_key(server.session, key) do
    new_session = Map.delete(server.session, key)

    new_session_ops = Map.put(server.__meta__.session_ops, key, :delete)
    new_meta = %{server.__meta__ | session_ops: new_session_ops}

    %{server | session: new_session, __meta__: new_meta}
  end

  def delete_session(server, _key), do: server

  @doc """
  Removes a key from the request-scoped stash.

  Removing a key that is not present is a no-op.

  ## Parameters

    * `server` - The server struct
    * `key` - The stash key (atom)
  """
  @spec delete_stash(t(), atom()) :: t()
  def delete_stash(server, key)

  def delete_stash(server, key) when is_atom(key) do
    %{server | stash: Map.delete(server.stash, key)}
  end

  # TODO: reconsider if this argument validation is needed once Elixir has static typing
  def delete_stash(_server, key) do
    raise ArgumentError, "Stash key must be an atom, but received #{inspect(key)}"
  end

  @doc """
  Clears the authenticated user identity on the server struct.

  Sets `user_id` to `nil`. The change is persisted to the session (removing the
  identity) when the server struct is applied.

  ## Parameters

    * `server` - The server struct
  """
  @spec delete_user_id(t()) :: t()
  def delete_user_id(server) do
    %{server | user_id: nil}
  end

  @doc """
  Creates a new Hologram.Server struct from a Plug.Conn struct.

  Populates the request fields (`method`, `scheme`, `host`, `port`, `path`, `query`,
  `raw_query`, `ip`, `request_headers`) and the identity fields. The `cookie` request
  header is dropped from `request_headers` since cookies are exposed via the cookie
  functions, and a request header sent multiple times is comma-joined.

  Excludes the "hologram_replica" and "hologram_session" cookies, and leaves out a cookie that can't
  be decoded or holds a refused value, with a warning logged. The name of such a cookie is kept in
  the metadata, so that delete_cookie/2 can delete it. Populates `session_id` and `user_id`
  from the Phoenix session (each `nil` when the underlying entry is absent),
  and strips those Hologram-managed keys from the `session` map so it
  contains only application-level entries.
  """
  @spec from(Plug.Conn.t()) :: t
  def from(%Plug.Conn{} = conn) do
    cookies = PlugConnUtils.extract_cookies(conn)

    %__MODULE__{
      cookies: cookies,
      host: conn.host,
      ip: build_request_ip(conn.remote_ip),
      method: build_request_method(conn.method),
      path: conn.request_path,
      port: conn.port,
      query: URI.decode_query(conn.query_string),
      raw_query: conn.query_string,
      request_headers: build_request_headers(conn.req_headers),
      scheme: conn.scheme,
      session: Session.get_session(conn),
      session_id: Session.get_session_id(conn),
      user_id: Session.get_user_id(conn),
      __meta__: %Metadata{unreadable_cookies: unreadable_cookies(conn, cookies)}
    }
  end

  @doc """
  Retrieves a cookie value by key from the server struct.

  Returns the value associated with the given key or the default value if the key
  does not exist in the cookies.

  ## Parameters

    * `server` - The server struct
    * `key` - The cookie name (string)
    * `default` - The value to return if the key is not found (default: `nil`)

  ## Examples

      iex> server = %Hologram.Server{cookies: %{"user_id" => "abc123"}}
      iex> get_cookie(server, "user_id")
      "abc123"

      iex> server = %Hologram.Server{cookies: %{"user_id" => "abc123"}}
      iex> get_cookie(server, "nonexistent")
      nil

      iex> server = %Hologram.Server{cookies: %{"user_id" => "abc123"}}
      iex> get_cookie(server, "nonexistent", "default_value")
      "default_value"
  """
  @spec get_cookie(t(), String.t(), any()) :: any()
  def get_cookie(server, key, default \\ nil) do
    Map.get(server.cookies, key, default)
  end

  @doc """
  Retrieves the cookie operations recorded in the server struct's metadata.
  """
  @spec get_cookie_ops(t()) :: %{String.t() => Cookie.op()}
  def get_cookie_ops(server) do
    server.__meta__.cookie_ops
  end

  @doc """
  Retrieves a request header value by name from the server struct.

  The header name is downcased to match how request headers are stored. Returns the
  value associated with the name, or the default if the header is not present.

  ## Parameters

    * `server` - The server struct
    * `name` - The header name (string)
    * `default` - The value to return if the header is not present (default: `nil`)
  """
  @spec get_request_header(t(), String.t(), any()) :: any()
  def get_request_header(server, name, default \\ nil)

  def get_request_header(server, name, default) when is_binary(name) do
    key = String.downcase(name)
    ensure_not_cookie_header!(key)

    Map.get(server.request_headers, key, default)
  end

  # TODO: reconsider if this argument validation is needed once Elixir has static typing
  def get_request_header(_server, name, _default) do
    raise ArgumentError, "Request header name must be a string, but received #{inspect(name)}"
  end

  @doc """
  Retrieves a response header value by name from the server struct.

  The header name is downcased to match how response headers are stored. Returns the
  value associated with the name, or the default if the header is not present.

  ## Parameters

    * `server` - The server struct
    * `name` - The header name (string)
    * `default` - The value to return if the header is not present (default: `nil`)
  """
  @spec get_response_header(t(), String.t(), any()) :: any()
  def get_response_header(server, name, default \\ nil)

  def get_response_header(server, name, default) when is_binary(name) do
    key = String.downcase(name)
    ensure_not_cookie_header!(key)

    Map.get(server.response_headers, key, default)
  end

  # TODO: reconsider if this argument validation is needed once Elixir has static typing
  def get_response_header(_server, name, _default) do
    raise ArgumentError, "Response header name must be a string, but received #{inspect(name)}"
  end

  @doc """
  Retrieves the session operations recorded in the server struct's metadata.
  """
  @spec get_session_ops(t()) :: %{String.t() => Session.op()}
  def get_session_ops(server) do
    server.__meta__.session_ops
  end

  @doc """
  Retrieves a session value by key from the server struct.

  Returns the value associated with the given key or the default value if the key
  does not exist in the cookies.

  Atom keys are automatically converted to string.

  ## Parameters

    * `server` - The server struct
    * `key` - The session entry name (atom or string)
    * `default` - The value to return if the key is not found (default: `nil`)
  """
  @spec get_session(t(), atom | String.t(), any()) :: any()
  def get_session(server, key, default \\ nil)

  def get_session(server, key, default) when is_atom(key) do
    get_session(server, Atom.to_string(key), default)
  end

  def get_session(server, key, default) do
    Map.get(server.session, key, default)
  end

  @doc """
  Retrieves a value from the request-scoped stash by key.

  Returns the value associated with the key, or the default if the key is not present.

  ## Parameters

    * `server` - The server struct
    * `key` - The stash key (atom)
    * `default` - The value to return if the key is not present (default: `nil`)
  """
  @spec get_stash(t(), atom(), any()) :: any()
  def get_stash(server, key, default \\ nil)

  def get_stash(server, key, default) when is_atom(key) do
    Map.get(server.stash, key, default)
  end

  # TODO: reconsider if this argument validation is needed once Elixir has static typing
  def get_stash(_server, key, _default) do
    raise ArgumentError, "Stash key must be an atom, but received #{inspect(key)}"
  end

  @doc """
  Checks if the server struct has any recorded cookie operations.

  Returns `true` if there are any cookie operations (put or delete) in the
  server structs's metadata, `false` otherwise.

  ## Parameters

    * `server` - The server struct

  ## Examples

      iex> server = %Hologram.Server{}
      iex> has_cookie_ops?(server)
      false

      iex> server = %Hologram.Server{cookies: %{"user_id" => "123"}}
      iex> server = put_cookie(server, "theme", "dark")
      iex> has_cookie_ops?(server)
      true
  """
  @spec has_cookie_ops?(t) :: boolean
  def has_cookie_ops?(server) do
    not Enum.empty?(server.__meta__.cookie_ops)
  end

  # The identities the request acts under, as Hologram.Realtime addresses them. The ones the server
  # struct doesn't hold are left out.
  @doc false
  @spec identities(t) :: [{:instance | :session | :user, term}]
  def identities(server) do
    Enum.reject(
      [user: server.user_id, session: server.session_id, instance: server.instance_id],
      fn {_kind, id} -> is_nil(id) end
    )
  end

  @doc """
  Adds a cookie to be set in the client's browser.

  ## Parameters

    * `server` - The server struct
    * `key` - The cookie name (must be a string)
    * `value` - The cookie value
    * `opts` - Optional cookie attributes (keyword list)

  ## Options

    * `:domain` - The domain for the cookie (default: `nil`)
    * `:http_only` - Whether the cookie should be accessible only through HTTP(S) requests (default: `true`)
    * `:max_age` - Maximum age in seconds (default: `nil`)
    * `:path` - The path for the cookie (default: `nil`)
    * `:same_site` - SameSite attribute (default: `:lax`)
    * `:secure` - Whether the cookie should only be sent over HTTPS (default: `true`)

  The browser can change a cookie before sending it back, so a value holding a function, a
  `%Hologram.Query{}`, a `%Hologram.File{}`, a `%Hologram.Template.TrustedHTML{}` or a stream over
  something the server holds, like a `%File.Stream{}`, at any depth, raises `Hologram.MisuseError`.

  ## Examples

      iex> server = %Hologram.Server{}
      iex> put_cookie(server, "user_id", 123)
      %Hologram.Server{cookies: %{"user_id" => 123}}

      iex> server = %Hologram.Server{}
      iex> put_cookie(server, "theme", "dark", secure: false, path: "/admin")
      %Hologram.Server{cookies: %{"theme" => "dark"}}
  """
  @spec put_cookie(t(), String.t(), any(), keyword()) :: t()
  def put_cookie(server, key, value, opts \\ [])

  def put_cookie(server, key, value, opts) when is_binary(key) do
    # The browser sends the value back on later requests, where decoding it refuses what a cookie
    # can't hold. Refusing it here too raises where the app sets the cookie. The value is stored as
    # given.
    ClientTerm.sanitize_deep(value)

    new_cookies = Map.put(server.cookies, key, value)

    cookie_struct = struct!(Cookie, Keyword.put(opts, :value, value))
    new_cookie_ops = Map.put(server.__meta__.cookie_ops, key, cookie_struct)
    new_meta = %{server.__meta__ | cookie_ops: new_cookie_ops}

    %{server | cookies: new_cookies, __meta__: new_meta}
  end

  # TODO: reconsider if this argument validation is needed once Elixir has static typing
  def put_cookie(_server, key, _value, _opts) do
    raise ArgumentError, """
    Cookie key must be a string, but received #{inspect(key)}.

    Cookie keys must be strings according to web standards.
    Try converting your key to a string: "#{key}".\
    """
  end

  @doc """
  Sets a temporary (302) redirect to the given target, marking the response as terminal.
  Both middleware and a page's `init/3` can end the request this way. A component's or layout's
  `init/3` and a command can't: a redirect set there raises.

  The target is either a URL string, used as-is, or a page module, resolved to its path.
  For a page with params, use `put_redirect/3`. For a different status code, follow with
  `put_status/2`.

  When middleware ends a command with a redirect, the client opens the target: a page of the app
  without reloading the document, any other URL through the browser.

  Don't pass a URL from request params unchecked. The client refuses to open a `javascript:` URL,
  but other schemes and other sites go through.

  ## Parameters

    * `server` - The server struct
    * `target` - A URL string or a page module
  """
  @spec put_redirect(t(), String.t() | module()) :: t()
  def put_redirect(server, url) when is_binary(url) do
    server
    |> put_status(302)
    |> put_response_header("location", url)
  end

  def put_redirect(server, page_module) when is_atom(page_module) do
    put_redirect(server, RouterHelpers.page_path(page_module))
  end

  # TODO: reconsider if this argument validation is needed once Elixir has static typing
  def put_redirect(_server, target) do
    raise ArgumentError,
          "Redirect target must be a URL string or a page module, but received #{inspect(target)}"
  end

  @doc """
  Sets a temporary (302) redirect to the given page module with params, marking the
  response as terminal. Both middleware and a page's `init/3` can end the request this way.
  A component's or layout's `init/3` and a command can't: a redirect set there raises.

  For a different status code, follow with `put_status/2`.

  When middleware ends a command with a redirect, the client opens the page without reloading the
  document.

  ## Parameters

    * `server` - The server struct
    * `page_module` - The target page module
    * `params` - Page params (keyword list or map)
  """
  @spec put_redirect(t(), module(), keyword() | map()) :: t()
  def put_redirect(server, page_module, params) when is_atom(page_module) do
    put_redirect(server, RouterHelpers.page_path(page_module, params))
  end

  # TODO: reconsider if this argument validation is needed once Elixir has static typing
  def put_redirect(_server, page_module, _params) do
    raise ArgumentError,
          "Redirect params are only supported with a page module, but received #{inspect(page_module)}"
  end

  @doc """
  Sets a custom response body to be sent to the client.

  The body is iodata (a binary or an iolist). Combine with `put_status/2` to build a
  custom response (the status is what marks the response as terminal). Both middleware
  and a page's `init/3` can end the request this way. With an error status, the body, an
  empty one included, is sent instead of the app's error page.

  When middleware ends a command, the body isn't sent with a redirect or a 2xx status, nor when
  middleware also changed subscriptions: Hologram's own reply takes its place.

  ## Parameters

    * `server` - The server struct
    * `body` - The response body (iodata)
  """
  @spec put_response_body(t(), iodata()) :: t()
  def put_response_body(server, body) do
    if iodata?(body) do
      %{server | response_body: body}
    else
      raise ArgumentError,
            "Response body must be iodata (a binary or an iolist), but received #{inspect(body)}"
    end
  end

  @doc """
  Sets a response header to be sent to the client, replacing any existing value for the name.

  The header name is downcased, so names are case-insensitive and a later put
  overwrites an earlier one regardless of case.

  Two headers are Hologram's own on a response it writes: `content-type`, since the
  body is Hologram's, and `content-security-policy`, since a page's policy is set under
  the `:content_security_policy` config. Setting either raises when Hologram writes the
  response, a page, a navigation's page data or a command reply, and both are free on a
  response that middleware or a page's `init/3` ends with `put_status/2`. When an error page
  is shown in place of that response, both are dropped, with the other headers the Error Pages
  docs list as describing the body it meant to send. The rest, like `content-language`, go out.

  When middleware ends a command with a redirect or a 2xx status, or after changing subscriptions,
  Hologram writes the body itself, and drops those two headers and the ones that describe the body.

  ## Parameters

    * `server` - The server struct
    * `name` - The header name (string)
    * `value` - The header value (string)
  """
  @spec put_response_header(t(), String.t(), String.t()) :: t()
  def put_response_header(server, name, value)

  def put_response_header(server, name, value) when is_binary(name) and is_binary(value) do
    key = String.downcase(name)
    ensure_not_cookie_header!(key)

    new_response_headers = Map.put(server.response_headers, key, value)
    %{server | response_headers: new_response_headers}
  end

  # TODO: reconsider if this argument validation is needed once Elixir has static typing
  def put_response_header(_server, name, value) do
    raise ArgumentError,
          "Response header name and value must be strings, but received #{inspect(name)} and #{inspect(value)}"
  end

  @doc """
  Adds a session entry.

  Session keys are stored as strings (atom keys are converted to strings). In embedded mode
  the session is backed by the Phoenix session store, which uses string keys, and recovering
  atom keys would require an unsafe string-to-atom conversion.

  Raises `Hologram.MisuseError` for a key Hologram keeps its own session state under -
  `:hologram_csrf_token`, `:hologram_session_id` and `:hologram_user_id`. The user id is set with
  `put_user_id/2`.

  ## Parameters

    * `server` - The server struct
    * `key` - The session entry name (atom or string)
    * `value` - The session entry value
  """
  @spec put_session(t(), atom | String.t(), any()) :: t()
  def put_session(server, key, value)

  def put_session(server, key, value) when is_atom(key) do
    put_session(server, Atom.to_string(key), value)
  end

  def put_session(_server, key, _value) when key in @reserved_session_keys do
    raise_reserved_session_key!(key)
  end

  def put_session(server, key, value) when is_binary(key) do
    new_session = Map.put(server.session, key, value)

    new_session_ops = Map.put(server.__meta__.session_ops, key, {:put, value})
    new_meta = %{server.__meta__ | session_ops: new_session_ops}

    %{server | session: new_session, __meta__: new_meta}
  end

  # TODO: reconsider if this argument validation is needed once Elixir has static typing
  def put_session(_server, key, _value) do
    raise ArgumentError, "Session key must be an atom or a string, but received #{inspect(key)}"
  end

  @doc """
  Stores a value in the request-scoped stash under an atom key.

  The stash is ephemeral, in-memory request state for passing data between middleware
  steps and into the handler. It is never persisted or sent to the client.

  ## Parameters

    * `server` - The server struct
    * `key` - The stash key (atom)
    * `value` - The value to store
  """
  @spec put_stash(t(), atom(), any()) :: t()
  def put_stash(server, key, value)

  def put_stash(server, key, value) when is_atom(key) do
    %{server | stash: Map.put(server.stash, key, value)}
  end

  # TODO: reconsider if this argument validation is needed once Elixir has static typing
  def put_stash(_server, key, _value) do
    raise ArgumentError, "Stash key must be an atom, but received #{inspect(key)}"
  end

  @doc """
  Sets the response status, marking the response as terminal.

  Both middleware and a page's `init/3` can end the request this way. A status set by
  middleware skips the rest of the middleware and the handler. A status set by a page's
  `init/3` skips the render: neither the page's template nor its layout runs.

  When a page request ends with an error status (`400..599`) and no response body, the app's
  error page for that status is shown, if there is one (see `Hologram.ErrorPage`). The response
  keeps the status.

  When middleware ends a command with a 2xx status, the page stays as it is, and the response goes
  out as a 200 with Hologram's own reply. With an error status the page stays too, and the client
  reports an uncaught error like `command failed: 403`.

  A component's or layout's `init/3` and a command can't end the request: a status set there
  raises.

  Accepts an integer status code in the `100..599` range (e.g. `403`) or an atom
  alias (e.g. `:forbidden`), which is resolved to its numeric code. Raises for an
  unknown alias or an out-of-range code.

  ## Parameters

    * `server` - The server struct
    * `status` - The response status (integer code or atom alias)

  ## Examples

      iex> server = %Hologram.Server{}
      iex> put_status(server, 404)
      %Hologram.Server{status: 404}

      iex> server = %Hologram.Server{}
      iex> put_status(server, :not_found)
      %Hologram.Server{status: 404}
  """
  @spec put_status(t(), pos_integer() | atom()) :: t()
  def put_status(server, status)

  def put_status(server, status) when is_integer(status) and status in 100..599 do
    %{server | status: status}
  end

  def put_status(server, status) when is_atom(status) do
    %{server | status: Status.code(status)}
  end

  # TODO: reconsider if this argument validation is needed once Elixir has static typing
  def put_status(_server, status) do
    raise ArgumentError,
          "Response status must be an HTTP status code (100..599) or a status atom alias, but received #{inspect(status)}"
  end

  @doc """
  Sets the authenticated user identity on the server struct.

  The change is persisted to the session when the server struct is applied. Use
  `delete_user_id/1` to clear the identity.

  Call it in middleware or in a command, not in a layout's or component's `init/3`. There it logs
  a warning, and Hologram may render the page a second time for the new user.

  Raises `Hologram.MisuseError` for a user id that is not a UTF-8 string or an integer.

  ## Parameters

    * `server` - The server struct
    * `user_id` - The user identity (a UTF-8 string or an integer)
  """
  @spec put_user_id(t(), identity_id()) :: t()
  def put_user_id(server, user_id) do
    %{server | user_id: validate_user_id!(user_id)}
  end

  @doc false
  # The one check of a user id, wherever one comes in: put_user_id/2, the session it is persisted
  # to - which a user id set on the struct directly reaches too - and the actor the framework runs
  # work as. nil is no user.
  @spec validate_user_id!(any) :: identity_id | nil
  def validate_user_id!(nil), do: nil

  def validate_user_id!(user_id) when is_binary(user_id) or is_integer(user_id) do
    if valid_user_id?(user_id), do: user_id, else: raise_invalid_user_id!(user_id)
  end

  def validate_user_id!(user_id), do: raise_invalid_user_id!(user_id)

  @doc false
  # A user id is sent to the browser and kept there, so it has to be a value JSON can carry exactly
  # once it is written as text (see Hologram.Auth.actor_key/1).
  @spec valid_user_id?(any) :: boolean
  def valid_user_id?(user_id) when is_integer(user_id), do: true

  def valid_user_id?(user_id) when is_binary(user_id), do: String.valid?(user_id)

  def valid_user_id?(_user_id), do: false

  @doc """
  Returns the request's referrer URL, or `nil` when absent.

  Reads the `Referer` request header. The HTTP spec famously misspelled "referrer" as
  "Referer", and the header has carried the typo ever since - so this helper takes the
  correct spelling and reads the misspelled header under the hood.
  """
  @spec referrer_url(t()) :: String.t() | nil
  def referrer_url(server) do
    get_request_header(server, "referer")
  end

  @doc """
  Returns the full request URL, assembled from the request fields.

  The scheme's default port (80 for `:http`, 443 for `:https`) is omitted, and the
  query string is appended only when present.
  """
  @spec request_url(t()) :: String.t()
  def request_url(server) do
    port = url_port(server.scheme, server.port)
    query = url_query(server.raw_query)

    "#{server.scheme}://#{server.host}#{port}#{server.path}#{query}"
  end

  defp build_request_headers(req_headers) do
    req_headers
    |> Enum.reject(fn {name, _value} -> name == "cookie" end)
    |> Enum.reduce(%{}, fn {name, value}, acc ->
      Map.update(acc, name, value, &(&1 <> ", " <> value))
    end)
  end

  defp build_request_ip(ip) do
    ip
    |> :inet.ntoa()
    |> List.to_string()
  end

  defp build_request_method(method) do
    Map.get(@request_methods, String.downcase(method), :unknown)
  end

  defp ensure_not_cookie_header!(name) when name in ["cookie", "set-cookie"] do
    raise ArgumentError,
          "#{name} is managed by the cookie functions (put_cookie, get_cookie, delete_cookie), not the header helpers"
  end

  defp ensure_not_cookie_header!(_name), do: :ok

  defp raise_invalid_user_id!(user_id) do
    raise MisuseError,
          "User ID must be a UTF-8 string or an integer, but received #{inspect(user_id)}"
  end

  defp raise_reserved_session_key!("hologram_user_id") do
    raise MisuseError,
          ~s(Session key "hologram_user_id" is reserved by Hologram - set the user id with put_user_id/2 and clear it with delete_user_id/1)
  end

  defp raise_reserved_session_key!(key) do
    raise MisuseError, "Session key #{inspect(key)} is reserved by Hologram"
  end

  # is_list/1 accepts invalid iolists like [999], so validate the contents (not just
  # the shape) here. iolist_size/1 raises on any non-iodata value (and is O(1) for a
  # bare binary), failing fast at the API boundary instead of later in send_response/2.
  defp iodata?(body) do
    _size = :erlang.iolist_size(body)
    true
  rescue
    ArgumentError -> false
  end

  # The names of the cookies that extracting left out, other than Hologram's own cookies.
  defp unreadable_cookies(conn, extracted_cookies) do
    conn.cookies
    |> Map.drop(["hologram_replica", "hologram_session" | Map.keys(extracted_cookies)])
    |> Map.keys()
  end

  defp url_port(:http, 80), do: ""

  defp url_port(:https, 443), do: ""

  defp url_port(_scheme, port), do: ":#{port}"

  defp url_query(query) when query in [nil, ""], do: ""

  defp url_query(query), do: "?#{query}"
end
