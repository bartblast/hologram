defmodule Hologram.Migrator.DevNoticeTest do
  # async: false - the tests set the env through HOLOGRAM_ENV and store the dev database's status in
  # a persistent term, both global.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Migrator.DevNotice

  alias Hologram.Migrator.Dev
  alias Hologram.Runtime.CSRFProtection
  alias Hologram.Runtime.Session

  setup do
    original_env = System.get_env("HOLOGRAM_ENV")
    original_status = :persistent_term.get({Dev, :status}, nil)
    :persistent_term.erase({Dev, :status})

    on_exit(fn ->
      restore_env("HOLOGRAM_ENV", original_env)
      restore_status(original_status)
    end)
  end

  defp restore_env(name, nil), do: System.delete_env(name)

  defp restore_env(name, value), do: System.put_env(name, value)

  defp restore_status(nil), do: :persistent_term.erase({Dev, :status})

  defp restore_status(status), do: :persistent_term.put({Dev, :status}, status)

  describe "paused?/0" do
    test "true in dev while the dev database isn't in step" do
      System.put_env("HOLOGRAM_ENV", "dev")

      for status <- [:mismatch, :out_of_step, :rebuild_needed] do
        :persistent_term.put({Dev, :status}, status)
        assert paused?()
      end
    end

    test "false in dev while the dev database is in step" do
      System.put_env("HOLOGRAM_ENV", "dev")
      :persistent_term.put({Dev, :status}, :in_step)

      refute paused?()
    end

    test "false in dev when no status is stored" do
      System.put_env("HOLOGRAM_ENV", "dev")

      refute paused?()
    end

    test "false outside dev, whatever status is stored" do
      System.put_env("HOLOGRAM_ENV", "test")
      :persistent_term.put({Dev, :status}, :mismatch)

      refute paused?()
    end
  end

  describe "content_security_policy/1" do
    test "runs scripts by the given nonce only, and lets only the app's own pages frame it" do
      assert content_security_policy("abc") ==
               "base-uri 'none'; frame-ancestors 'self'; object-src 'none'; script-src 'nonce-abc'"
    end
  end

  describe "document/3" do
    test "carries the CSRF token and the user seal on the notice's slot, escaped" do
      assert document(~s(a"b<c), ~s(d"e<f), "abc") =~
               ~s(<div id="hologram-database-notice" data-csrf-token="a&quot;b&lt;c" data-user-seal="d&quot;e&lt;f"></div>)
    end

    test "stamps the nonce on the script" do
      assert document("token", "seal", "abc") =~ ~s(<script type="module" nonce="abc">)
    end

    # The document's template has CRLF line breaks where the library is checked out with them.
    test "inlines the notice's module and mounts it with what the slot carries" do
      html = normalize_newlines(document("token", "seal", "abc"))

      assert html =~ "export default class DatabaseNotice"

      assert html =~
               ~s|DatabaseNotice.mount(\n  document,\n  DatabaseNotice.documentSession(document.getElementById("hologram-database-notice")),\n);|
    end
  end

  describe "send_document/1" do
    test "answers 503 with the notice document, never stored" do
      conn =
        :get
        |> Plug.Test.conn("/")
        |> Plug.Test.init_test_session(%{})
        |> send_document()

      assert conn.halted
      assert conn.status == 503
      assert Plug.Conn.get_resp_header(conn, "cache-control") == ["no-store"]
      assert [content_type] = Plug.Conn.get_resp_header(conn, "content-type")
      assert content_type =~ "text/html"
      assert conn.resp_body =~ ~s(id="hologram-database-notice")
    end

    test "carries a token that checks out against the session it sets up" do
      conn =
        :get
        |> Plug.Test.conn("/")
        |> Plug.Test.init_test_session(%{})
        |> send_document()

      [masked_token] =
        Regex.run(~r/data-csrf-token="([^"]+)"/, conn.resp_body, capture: :all_but_first)

      session_token = Plug.Conn.get_session(conn, CSRFProtection.session_key())

      assert CSRFProtection.validate_token(session_token, masked_token)
      assert Plug.Conn.get_session(conn, "hologram_session_id")
    end

    test "carries the seal of the user the session it sets up holds" do
      conn =
        :get
        |> Plug.Test.conn("/")
        |> Plug.Test.init_test_session(%{hologram_user_id: 7})
        |> send_document()

      [seal] = Regex.run(~r/data-user-seal="([^"]+)"/, conn.resp_body, capture: :all_but_first)

      assert Session.compare_user_seal(conn, seal) == :same_user

      other_user_conn =
        :get
        |> Plug.Test.conn("/")
        |> Plug.Test.init_test_session(%{hologram_user_id: 8})

      assert Session.compare_user_seal(other_user_conn, seal) == :other_user
    end

    # Two tabs loaded at once with no cookie each start a session of their own, of the same user.
    test "carries a seal that names the same user for a session another document set up" do
      [first_conn, second_conn] =
        for _tab <- 1..2 do
          :get
          |> Plug.Test.conn("/")
          |> Plug.Test.init_test_session(%{})
          |> send_document()
        end

      [seal] =
        Regex.run(~r/data-user-seal="([^"]+)"/, first_conn.resp_body, capture: :all_but_first)

      assert Session.get_session_id(first_conn) != Session.get_session_id(second_conn)
      assert Session.compare_user_seal(second_conn, seal) == :same_user
    end

    # A policy that runs the app's pages can still block an inline script, as this one does.
    test "sends its own policy, with the nonce it stamps on the script, in place of the app's" do
      put_hologram_config(:content_security_policy, script_src: [:self])

      conn =
        :get
        |> Plug.Test.conn("/")
        |> Plug.Test.init_test_session(%{})
        |> send_document()

      [nonce] =
        Regex.run(~r/<script type="module" nonce="([^"]+)">/, conn.resp_body,
          capture: :all_but_first
        )

      assert Plug.Conn.get_resp_header(conn, "content-security-policy") == [
               content_security_policy(nonce)
             ]
    end

    test "sends its own policy when the app's is off" do
      put_hologram_config(:content_security_policy, false)

      conn =
        :get
        |> Plug.Test.conn("/")
        |> Plug.Test.init_test_session(%{})
        |> send_document()

      assert [_policy] = Plug.Conn.get_resp_header(conn, "content-security-policy")
    end

    test "drops every policy set before" do
      conn =
        :get
        |> Plug.Test.conn("/")
        |> Plug.Test.init_test_session(%{})
        |> Plug.Conn.prepend_resp_headers([
          {"content-security-policy", "script-src 'self'"},
          {"content-security-policy", "default-src 'none'"}
        ])
        |> send_document()

      [nonce] =
        Regex.run(~r/<script type="module" nonce="([^"]+)">/, conn.resp_body,
          capture: :all_but_first
        )

      assert Plug.Conn.get_resp_header(conn, "content-security-policy") == [
               content_security_policy(nonce)
             ]
    end
  end

  describe "refuse/1" do
    test "answers 503 with a short JSON error, never stored" do
      conn =
        :post
        |> Plug.Test.conn("/hologram/command", "")
        |> refuse()

      assert conn.halted
      assert conn.status == 503
      assert Plug.Conn.get_resp_header(conn, "cache-control") == ["no-store"]

      assert Jason.decode!(conn.resp_body) == %{
               "error" => "The dev database isn't in step with the code"
             }
    end
  end
end
