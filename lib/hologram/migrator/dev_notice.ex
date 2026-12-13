defmodule Hologram.Migrator.DevNotice do
  @moduledoc false

  # While the dev database isn't in step with the code (see Hologram.Migrator.Dev.stored_status/0),
  # the dev server pauses what would query it: a page request gets the notice document, which offers
  # to bring it in step, rather than the page, and a command or a mutation request gets a short
  # refusal. Sync processes go on, and their errors stop once the database matches. Due jobs stay
  # queued until then (see Hologram.Job.Worker), since a failed run uses up an attempt.

  alias Hologram.Migrator.Dev
  alias Hologram.Runtime.ContentSecurityPolicy
  alias Hologram.Runtime.CSRFProtection
  alias Hologram.Runtime.PlugConnUtils
  alias Hologram.Runtime.Session

  # The id of the element carrying the CSRF token the notice's script sends, and the seal of the
  # user the document was answered for (see Hologram.Runtime.Session.seal_user/1).
  @slot_id "hologram-database-notice"

  @script_path Path.join([__DIR__, "..", "..", "..", "assets", "js", "database_notice.mjs"])

  @external_resource @script_path

  # The script that mounts the notice, inlined in the document: the notice's own module, which a
  # tab with the runtime shows over its page too, and the call that mounts it with what the slot
  # carries.
  @script File.read!(@script_path) <>
            """

            DatabaseNotice.mount(
              document,
              DatabaseNotice.documentSession(document.getElementById("#{@slot_id}")),
            );
            """

  # The HTML parser ends a script element at </script in any case, and treats <!-- in one
  # specially.
  @script_lowercase String.downcase(@script)

  if String.contains?(@script_lowercase, ["</script", "<!--"]) do
    raise "#{@script_path} can't be inlined in a script element, as it holds </script or <!--"
  end

  @doc """
  Returns whether the dev server pauses pages: in dev, while the status the dev server last stored
  for the dev database (see `Hologram.Migrator.Dev.stored_status/0`) isn't `:in_step`. Reads no
  database.
  """
  @spec paused?() :: boolean
  def paused? do
    Hologram.env() == :dev and Dev.stored_status() != :in_step
  end

  @doc """
  Answers the given page request with the notice document, status 503, in place of the page, so
  the page never queries a database that's behind. Sets the session and the CSRF token up as a page
  does, so the notice can ask for a generator run. Never stored, since the same request gets the
  page once the database is in step. Halts the conn.

  The document is Hologram's own and holds none of the app's content, so it goes with a policy of
  its own (see `content_security_policy/1`), the app's left out: a policy that runs the app's pages
  can still block an inline script, as one allowing scripts only from 'self' does.
  """
  @spec send_document(Plug.Conn.t()) :: Plug.Conn.t()
  # sobelow_skip ["XSS.SendResp"]
  def send_document(initial_conn) do
    {conn_with_csrf_token, {masked_csrf_token, _unmasked_csrf_token}} =
      initial_conn
      |> PlugConnUtils.init_conn()
      |> CSRFProtection.ensure_tokens()

    conn = Session.init(conn_with_csrf_token)

    # The run sends it back, so that a refusal by the CSRF check can tell whether the user changed.
    user_seal = Session.seal_user(conn)

    csp_nonce = ContentSecurityPolicy.generate_nonce()

    # Every policy a response carries is enforced, so none set before may stay beside this one.
    resp_headers =
      Enum.reject(conn.resp_headers, fn {name, _value} -> name == "content-security-policy" end)

    %{conn | resp_headers: resp_headers}
    |> Plug.Conn.put_resp_header("content-security-policy", content_security_policy(csp_nonce))
    |> Plug.Conn.put_resp_header("cache-control", "no-store")
    |> Plug.Conn.put_resp_content_type("text/html")
    |> Plug.Conn.send_resp(503, document(masked_csrf_token, user_seal, csp_nonce))
    |> Plug.Conn.halt()
  end

  @doc """
  Returns the policy the notice document goes with: its script runs by the given nonce, nothing
  else runs, and only the app's own pages may frame it, as the app's default policy has it.
  """
  @spec content_security_policy(String.t()) :: String.t()
  def content_security_policy(csp_nonce) do
    ContentSecurityPolicy.header_value(
      [base_uri: [:none], frame_ancestors: [:self], object_src: [:none], script_src: [:nonce]],
      csp_nonce
    )
  end

  @doc """
  Returns the notice document: the slot the notice mounts in, carrying the given masked CSRF token
  and user seal, and the script that mounts it, stamped with the given nonce. The seal lets a run
  the CSRF check refused, because another tab loading at the same time left the browser on another
  session, be answered with that session's token (see
  `Hologram.Controller.handle_dev_database_run_request/1`).
  """
  @spec document(String.t(), String.t(), String.t()) :: String.t()
  def document(csrf_token, user_seal, csp_nonce) do
    """
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Dev database out of step</title>
      </head>
      <body>
        <div id="#{@slot_id}" data-csrf-token="#{escape(csrf_token)}" data-user-seal="#{escape(user_seal)}"></div>
        <script type="module" nonce="#{escape(csp_nonce)}">#{@script}</script>
      </body>
    </html>
    """
  end

  @doc """
  Refuses the given command or mutation request with 503 and a short JSON error, as it would query
  the dev database, which isn't in step. Never stored. Halts the conn.
  """
  @spec refuse(Plug.Conn.t()) :: Plug.Conn.t()
  def refuse(conn) do
    body = Jason.encode!(%{error: "The dev database isn't in step with the code"})

    conn
    |> Plug.Conn.put_resp_header("cache-control", "no-store")
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(503, body)
    |> Plug.Conn.halt()
  end

  defp escape(text) do
    text
    |> Plug.HTML.html_escape_to_iodata()
    |> IO.iodata_to_binary()
  end
end
