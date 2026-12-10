defmodule Hologram.Runtime.SessionTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Runtime.Session

  @identity_stamp_key :hologram_identity_stamp
  @session_id_key :hologram_session_id
  @user_id_key :hologram_user_id

  defp conn_with_empty_session do
    :get
    |> Plug.Test.conn("/")
    |> Plug.Test.init_test_session(%{})
  end

  defp conn_with_session(session) do
    :get
    |> Plug.Test.conn("/")
    |> Plug.Test.init_test_session(session)
  end

  defp identity_tag_of(session) do
    session
    |> conn_with_session()
    |> identity_tag()
  end

  describe "get_session/1" do
    test "strips the identity stamp key while preserving app entries" do
      conn = conn_with_session(%{@identity_stamp_key => 123, "role" => "admin"})

      assert get_session(conn) == %{"role" => "admin"}
    end

    test "strips the session_id key while preserving app entries" do
      conn = conn_with_session(%{@session_id_key => "abc", "role" => "admin"})

      assert get_session(conn) == %{"role" => "admin"}
    end

    test "strips the user_id key while preserving app entries" do
      conn = conn_with_session(%{@user_id_key => 42, "role" => "admin"})

      assert get_session(conn) == %{"role" => "admin"}
    end

    test "strips the CSRF token key while preserving app entries" do
      conn = conn_with_session(%{"hologram_csrf_token" => "token", "role" => "admin"})

      assert get_session(conn) == %{"role" => "admin"}
    end
  end

  describe "get_session_id/1" do
    test "returns the session ID when present" do
      existing_id = "existing-session-id"
      conn = conn_with_session(%{@session_id_key => existing_id})

      assert get_session_id(conn) == existing_id
    end

    test "returns nil when no session ID is present" do
      assert get_session_id(conn_with_empty_session()) == nil
    end
  end

  describe "get_user_id/1" do
    test "returns the user ID when present" do
      existing_id = "existing-user-id"
      conn = conn_with_session(%{@user_id_key => existing_id})

      assert get_user_id(conn) == existing_id
    end

    test "returns nil when no user ID is present" do
      assert get_user_id(conn_with_empty_session()) == nil
    end

    test "returns nil for a value persisted before it was refused" do
      for user_id <- [false, true, :admin, <<255, 254>>] do
        conn = conn_with_session(%{@user_id_key => user_id})

        assert get_user_id(conn) == nil
      end
    end
  end

  describe "identity_tag/1" do
    test "is the same for the same session ID and user ID" do
      session = %{@session_id_key => "session-1", @user_id_key => 42}

      assert identity_tag_of(session) == identity_tag_of(session)
    end

    test "differs when the session ID differs" do
      refute identity_tag_of(%{@session_id_key => "session-1"}) ==
               identity_tag_of(%{@session_id_key => "session-2"})
    end

    test "differs when the user ID differs, given as a string" do
      refute identity_tag_of(%{@session_id_key => "session-1", @user_id_key => "alice"}) ==
               identity_tag_of(%{@session_id_key => "session-1", @user_id_key => "bob"})
    end

    test "differs when the user ID differs, given as an integer" do
      refute identity_tag_of(%{@session_id_key => "session-1", @user_id_key => 1}) ==
               identity_tag_of(%{@session_id_key => "session-1", @user_id_key => 2})
    end

    test "differs between a logged-in user and no user" do
      refute identity_tag_of(%{@session_id_key => "session-1", @user_id_key => 42}) ==
               identity_tag_of(%{@session_id_key => "session-1"})
    end

    test "tells an integer user ID from the same digits as a string" do
      refute identity_tag_of(%{@session_id_key => "session-1", @user_id_key => 42}) ==
               identity_tag_of(%{@session_id_key => "session-1", @user_id_key => "42"})
    end

    test "ignores the session's other entries" do
      identity = %{@session_id_key => "session-1", @user_id_key => 42}

      assert identity_tag_of(identity) ==
               identity_tag_of(Map.merge(identity, %{"cart" => ["book"], "locale" => "en"}))
    end

    test "is 43 URL-safe characters" do
      tag = identity_tag_of(%{@session_id_key => "session-1", @user_id_key => 42})

      assert tag =~ ~r/\A0\.[A-Za-z0-9_-]{43}\z/
    end

    test "starts with the session's identity stamp" do
      session = %{@identity_stamp_key => 123, @session_id_key => "session-1"}

      assert identity_tag_of(session) =~ ~r/\A123\./
    end

    test "starts with 0 for a session holding no stamp" do
      assert identity_tag_of(%{@session_id_key => "session-1"}) =~ ~r/\A0\./
    end

    test "starts with none for a request with no session" do
      assert identity_tag_of(%{}) =~ ~r/\Anone\./
    end
  end

  describe "identity_tag/3" do
    # What the response will name, once it persists the identity the run ended with.
    test "is the tag the conn's session would have with the given identity" do
      conn = conn_with_session(%{@identity_stamp_key => 123, @session_id_key => "session-1"})

      assert identity_tag(conn, "session-1", 42) ==
               identity_tag_of(%{
                 @identity_stamp_key => 123,
                 @session_id_key => "session-1",
                 @user_id_key => 42
               })
    end

    test "starts with none for no session ID, whatever stamp the conn's session holds" do
      conn = conn_with_session(%{@identity_stamp_key => 123})

      assert identity_tag(conn, nil, nil) =~ ~r/\Anone\./
    end
  end

  describe "stamp_identity/1" do
    test "stamps the session with the current time" do
      before_ms = System.system_time(:millisecond)

      stamp =
        %{@session_id_key => "session-1"}
        |> conn_with_session()
        |> stamp_identity()
        |> Plug.Conn.get_session(@identity_stamp_key)

      assert stamp >= before_ms
      assert stamp <= System.system_time(:millisecond)
    end

    # The server making the next change can have a clock behind the one that made this one.
    test "moves past a stamp that is ahead of this server's clock" do
      ahead = System.system_time(:millisecond) + 60_000

      conn =
        %{@identity_stamp_key => ahead, @session_id_key => "session-1"}
        |> conn_with_session()
        |> stamp_identity()

      assert Plug.Conn.get_session(conn, @identity_stamp_key) == ahead + 1
    end
  end

  describe "seal_user/1 and compare_user_seal/2" do
    @user_seal_secret "hologram user seal"

    defp compare_seal_of(seal_session, session) do
      seal = seal_user(conn_with_session(seal_session))

      session
      |> conn_with_session()
      |> compare_user_seal(seal)
    end

    # The digest a seal of the given session holds, for sealing it another way.
    defp user_digest_of(session) do
      seal = seal_user(conn_with_session(session))

      {:ok, digest} = Plug.Crypto.decrypt(Hologram.secret_key_base(), @user_seal_secret, seal)

      digest
    end

    test "compares as the same user for the conn it was made from" do
      session = %{@session_id_key => "session-1", @user_id_key => 42}

      assert compare_seal_of(session, session) == :same_user
    end

    test "compares as the same user for a conn with no user and the same app entries" do
      session = %{@session_id_key => "session-1", "cart" => ["book"]}

      assert compare_seal_of(session, session) == :same_user
    end

    # The tab moves onto the session the browser kept, so the session ID doesn't name the user.
    test "compares as the same user for the same user ID in another session" do
      assert compare_seal_of(
               %{@session_id_key => "session-1", @user_id_key => 42},
               %{@session_id_key => "session-2", @user_id_key => 42}
             ) == :same_user
    end

    test "compares as another user for another user ID" do
      assert compare_seal_of(
               %{@session_id_key => "session-1", @user_id_key => 42},
               %{@session_id_key => "session-1", @user_id_key => 43}
             ) == :other_user
    end

    test "compares as another user for a user ID against no user ID" do
      assert compare_seal_of(
               %{@session_id_key => "session-1"},
               %{@session_id_key => "session-1", @user_id_key => 42}
             ) == :other_user
    end

    # An app can keep its login in a session key of its own.
    test "compares as another user for different app entries with no user ID" do
      assert compare_seal_of(
               %{@session_id_key => "session-1", "current_user" => "alice"},
               %{@session_id_key => "session-1", "current_user" => "bob"}
             ) == :other_user
    end

    test "is not affected by the CSRF tokens or the identity stamp" do
      assert compare_seal_of(
               %{
                 @identity_stamp_key => 123,
                 @session_id_key => "session-1",
                 "_csrf_token" => "plug-token-1",
                 "hologram_csrf_token" => "hologram-token-1",
                 "cart" => ["book"]
               },
               %{
                 @identity_stamp_key => 456,
                 @session_id_key => "session-2",
                 "_csrf_token" => "plug-token-2",
                 "hologram_csrf_token" => "hologram-token-2",
                 "cart" => ["book"]
               }
             ) == :same_user
    end

    # A flash is set and read on its own, with no change of user.
    test "is not affected by Phoenix's flash" do
      assert compare_seal_of(
               %{@session_id_key => "session-1", "phoenix_flash" => %{"info" => "Saved"}},
               %{@session_id_key => "session-1"}
             ) == :same_user
    end

    # So page scripts can't link a user across sessions or devices.
    test "makes a different seal every time" do
      conn = conn_with_session(%{@session_id_key => "session-1", @user_id_key => 42})

      refute seal_user(conn) == seal_user(conn)
    end

    test "makes seals of one length whatever the user" do
      short_conn = conn_with_session(%{@user_id_key => 1})
      long_conn = conn_with_session(%{"profile" => String.duplicate("x", 1_000)})

      assert byte_size(seal_user(short_conn)) == byte_size(seal_user(long_conn))
    end

    test "compares nil as invalid" do
      assert compare_user_seal(conn_with_empty_session(), nil) == :invalid
    end

    test "compares a value that isn't a binary as invalid" do
      assert compare_user_seal(conn_with_empty_session(), 123) == :invalid
    end

    test "compares garbage as invalid" do
      assert compare_user_seal(conn_with_empty_session(), "garbage") == :invalid
    end

    test "compares a tampered seal as invalid" do
      conn = conn_with_session(%{@user_id_key => 42})
      seal = seal_user(conn)

      [prefix, encoded] = String.split(seal, ".")
      {:ok, bytes} = Base.url_decode64(encoded, padding: false)
      <<head::binary-size(40), byte, rest::binary>> = bytes
      tampered_bytes = <<head::binary, Bitwise.bxor(byte, 1), rest::binary>>
      tampered_seal = prefix <> "." <> Base.url_encode64(tampered_bytes, padding: false)

      assert compare_user_seal(conn, tampered_seal) == :invalid
    end

    test "compares a seal made with another key as invalid" do
      session = %{@user_id_key => 42}
      other_key = String.duplicate("k", 64)
      seal = Plug.Crypto.encrypt(other_key, @user_seal_secret, user_digest_of(session))

      assert compare_user_seal(conn_with_session(session), seal) == :invalid
    end

    # A tab open for days still has to be told whether its user is the same.
    test "compares a seal made long ago" do
      session = %{@user_id_key => 42}
      two_days_ago = System.os_time(:second) - 2 * 86_400

      seal =
        Plug.Crypto.encrypt(
          Hologram.secret_key_base(),
          @user_seal_secret,
          user_digest_of(session),
          signed_at: two_days_ago
        )

      assert compare_user_seal(conn_with_session(session), seal) == :same_user
    end
  end

  describe "init/1" do
    test "mints a UUIDv4 session ID when absent" do
      conn = init(conn_with_empty_session())

      assert {:ok, _info} =
               conn
               |> Plug.Conn.get_session(@session_id_key)
               |> UUID.info()
    end

    test "stamps the new session's identity" do
      conn = init(conn_with_empty_session())

      assert is_integer(Plug.Conn.get_session(conn, @identity_stamp_key))
    end

    test "leaves the stamp of a session already present" do
      session = %{@identity_stamp_key => 123, @session_id_key => "session-1"}

      conn =
        session
        |> conn_with_session()
        |> init()

      assert Plug.Conn.get_session(conn, @identity_stamp_key) == 123
    end

    test "is idempotent when a session ID is already present" do
      existing_id = "existing-session-id"

      conn =
        %{@session_id_key => existing_id}
        |> conn_with_session()
        |> init()

      assert Plug.Conn.get_session(conn, @session_id_key) == existing_id
    end

    test "generates unique session IDs on independent calls" do
      conn_1 = init(conn_with_empty_session())
      conn_2 = init(conn_with_empty_session())

      assert Plug.Conn.get_session(conn_1, @session_id_key) !=
               Plug.Conn.get_session(conn_2, @session_id_key)
    end
  end

  describe "put_user_id/2" do
    test "stores the user ID under the user_id key" do
      conn = put_user_id(conn_with_empty_session(), 42)

      assert Plug.Conn.get_session(conn, @user_id_key) == 42
    end

    test "stores a string user ID" do
      conn = put_user_id(conn_with_empty_session(), "user-1")

      assert Plug.Conn.get_session(conn, @user_id_key) == "user-1"
    end

    test "removes the user_id key when given nil" do
      conn =
        %{@user_id_key => 42}
        |> conn_with_session()
        |> put_user_id(nil)

      assert Plug.Conn.get_session(conn, @user_id_key) == nil
    end

    test "raises Hologram.MisuseError when given a boolean" do
      assert_error Hologram.MisuseError,
                   "User ID must be a UTF-8 string or an integer, but received false",
                   fn ->
                     put_user_id(conn_with_empty_session(), false)
                   end
    end
  end
end
