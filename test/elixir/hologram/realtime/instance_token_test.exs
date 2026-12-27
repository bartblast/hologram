defmodule Hologram.Realtime.InstanceTokenTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Realtime.InstanceToken

  alias Hologram.Realtime.Receipt
  alias Hologram.Runtime.ReplicaIdentity

  @instance_id "test-instance-id"

  describe "issue/1" do
    test "signs the instance id" do
      token = issue(@instance_id)

      assert "SECRET_KEY_BASE"
             |> System.fetch_env!()
             |> Phoenix.Token.verify("hologram instance", token) == {:ok, @instance_id}
    end
  end

  describe "valid?/2" do
    test "accepts the token of the instance" do
      token = issue(@instance_id)

      assert valid?(token, @instance_id)
    end

    test "accepts a token issued long ago" do
      signed_at = System.system_time(:second) - 365 * 24 * 60 * 60

      token =
        "SECRET_KEY_BASE"
        |> System.fetch_env!()
        |> Phoenix.Token.sign("hologram instance", @instance_id, signed_at: signed_at)

      assert valid?(token, @instance_id)
    end

    test "refuses the token of another instance" do
      token = issue("another-instance-id")

      refute valid?(token, @instance_id)
    end

    test "refuses a changed token" do
      token = issue(@instance_id)

      refute valid?(token <> "x", @instance_id)
    end

    test "refuses the instance id itself" do
      refute valid?(@instance_id, @instance_id)
    end

    test "refuses Hologram's other signed statements" do
      receipt = Receipt.issue(:room_a, "page", @instance_id, nil)
      replica_token = ReplicaIdentity.issue(@instance_id, "test-session-id", nil)

      refute valid?(receipt, @instance_id)
      refute valid?(replica_token, @instance_id)
    end

    test "refuses terms that aren't strings" do
      refute valid?(nil, @instance_id)
      refute valid?(123, @instance_id)
      refute valid?(%{}, @instance_id)
      refute valid?(issue(@instance_id), nil)
    end
  end
end
