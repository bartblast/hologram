defmodule Hologram.DB.AuthorityTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.DB.Authority

  alias Hologram.Auth.Context

  # Long enough for a loaded CI runner: a passing test never waits it out.
  @receive_timeout 5_000

  # Runs the function in a spawned process and returns its result.
  defp in_spawned(fun) do
    caller = self()
    ref = make_ref()
    spawn(fn -> send(caller, {ref, fun.()}) end)

    assert_receive {^ref, result}, @receive_timeout

    result
  end

  describe "get/0" do
    test "answers the framework's own authority when none is set" do
      assert get() == :framework
    end
  end

  describe "resolve/1" do
    test "is the rules for a client claim in a user's session" do
      assert Context.with_actor("user_id_1", fn -> resolve(:client) end) == :rules
    end

    test "is the rules for a client claim in a visitor's session" do
      assert Context.with_actor(nil, fn -> resolve(:client) end) == :rules
    end

    test "is the rules for a client claim outside a session" do
      assert resolve(:client) == :rules
    end

    test "is the rules for a client claim in without_session/1 inside a session" do
      authority =
        Context.with_actor("user_id_1", fn ->
          Context.without_session(fn -> resolve(:client) end)
        end)

      assert authority == :rules
    end

    test "is the rules for a client claim in a process a session started that carries none" do
      authority =
        Context.with_actor("user_id_1", fn -> in_spawned(fn -> resolve(:client) end) end)

      assert authority == :rules
    end

    test "is trust for a trust claim in a user's session" do
      assert Context.with_actor("user_id_1", fn -> resolve(:trust) end) == :trust
    end

    test "is trust for a trust claim in a visitor's session" do
      assert Context.with_actor(nil, fn -> resolve(:trust) end) == :trust
    end

    test "is outside_session for a trust claim outside a session" do
      assert resolve(:trust) == :outside_session
    end

    test "is outside_session for a trust claim in without_session/1 inside a session" do
      authority =
        Context.with_actor("user_id_1", fn ->
          Context.without_session(fn -> resolve(:trust) end)
        end)

      assert authority == :outside_session
    end

    test "is outside_session for a trust claim in a process a session started that carries none" do
      authority =
        Context.with_actor("user_id_1", fn -> in_spawned(fn -> resolve(:trust) end) end)

      assert authority == :outside_session
    end

    test "is the rules for no claim in a user's session" do
      assert Context.with_actor("user_id_1", fn -> resolve(nil) end) == :rules
    end

    test "is the rules for no claim in a visitor's session" do
      assert Context.with_actor(nil, fn -> resolve(nil) end) == :rules
    end

    test "is outside_session for no claim outside a session" do
      assert resolve(nil) == :outside_session
    end

    test "is outside_session for no claim in without_session/1 inside a session" do
      authority =
        Context.with_actor("user_id_1", fn ->
          Context.without_session(fn -> resolve(nil) end)
        end)

      assert authority == :outside_session
    end

    test "raises Hologram.MisuseError for no claim in a process a session started that carries none" do
      error =
        Context.with_actor("user_id_1", fn ->
          in_spawned(fn ->
            try do
              resolve(nil)
            rescue
              error in Hologram.MisuseError -> error
            end
          end)
        end)

      assert %Hologram.MisuseError{message: message} = error
      assert message =~ "started for a request's work"
    end
  end

  describe "with_authority/2" do
    test "holds the authority for the function's extent" do
      assert with_authority(:rules, fn -> get() end) == :rules
    end

    test "returns the function's result" do
      assert with_authority(:rules, fn -> :done end) == :done
    end

    test "leaves no authority behind afterwards" do
      with_authority(:rules, fn -> :ok end)

      assert get() == :framework
    end

    test "holds the inner authority in a nested call" do
      held =
        with_authority(:trust, fn ->
          with_authority(:creator_grant, fn -> get() end)
        end)

      assert held == :creator_grant
    end

    test "restores the enclosing authority afterwards" do
      held =
        with_authority(:trust, fn ->
          with_authority(:creator_grant, fn -> :ok end)

          get()
        end)

      assert held == :trust
    end

    test "restores the enclosing authority when the function raises" do
      held =
        with_authority(:trust, fn ->
          assert_error RuntimeError, "boom", fn ->
            with_authority(:rules, fn -> raise "boom" end)
          end

          get()
        end)

      assert held == :trust
    end

    # A transaction's rollback throws.
    test "restores the enclosing authority when the function throws" do
      held =
        with_authority(:trust, fn ->
          assert catch_throw(with_authority(:rules, fn -> throw(:undo) end)) == :undo

          get()
        end)

      assert held == :trust
    end

    test "isn't inherited by a process the function spawns" do
      assert with_authority(:rules, fn -> in_spawned(&get/0) end) == :framework
    end
  end
end
