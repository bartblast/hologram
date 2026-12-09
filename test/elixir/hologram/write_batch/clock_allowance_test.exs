defmodule Hologram.WriteBatch.ClockAllowanceTest do
  # async: false - one test sets the application environment, which is one value for the whole node,
  # to show that the allowance isn't read from it.
  use Hologram.Test.FixtureDatabaseCase, async: false

  import Hologram.WriteBatch

  alias Hologram.DB
  alias Hologram.DB.EntityOperations
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Runtime.Serializer
  alias Hologram.Server
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.WriteBatch.Module2
  alias Hologram.WriteBatch.Record

  # Refuses the stamps of an answered batch, as a server whose clock is behind would. Half a minute
  # behind, so a slow test run doesn't catch up with the stamp.
  @behind [clock_allowance_ms: -30_000]

  # A batch that landed, and the answer it got.
  defp answered_batch(user_id) do
    batch = envelope(a_second_ahead())

    {:ok, %{"status" => "confirmed"} = answer} = run(batch, %Server{user_id: user_id})

    %{answer: answer, batch: batch}
  end

  defp a_second_ahead, do: (System.os_time(:millisecond) + 1_000) * 1000

  defp clock_rejection do
    {:ok,
     %{
       "rejection_reason" => Serializer.serialize!(:invalid_stamp),
       "rejection_write_index" => 0,
       "status" => "rejected"
     }}
  end

  defp create_user(email) do
    %{email: email}
    |> Module14.new()
    |> DB.create!()
  end

  defp envelope(stamp) do
    %{
      "batch_id" => Entity.generate_id(),
      "instance_id" => "i1",
      "replica_id" => UUID.uuid4(),
      "data_model_digest" => Model.digest(),
      "seq" => 1,
      "writes" => [
        %{
          "op" => "create",
          "entity_type" => inspect(Module2),
          "entity_id" => Entity.generate_id(),
          "new_data" => %{"public" => true},
          "stamp" => stamp
        }
      ]
    }
  end

  describe "run/3" do
    test "doesn't read the clock allowance from the application environment" do
      put_app_env(:write_batch, clock_allowance_ms: 0)

      assert {:ok, %{"status" => "confirmed"}} = run(envelope(a_second_ahead()), %Server{})
    end

    test "raises on an unknown option" do
      assert_raise ArgumentError, ~r/unknown keys \[:clock_allowance\]/, fn ->
        run(envelope(a_second_ahead()), %Server{}, clock_allowance: 0)
      end
    end

    test "answers a batch from its record when its stamps are now past the allowance" do
      user = create_user("clock-repeat@example.com")

      for user_id <- [nil, user.id] do
        %{answer: answer, batch: batch} = answered_batch(user_id)

        assert run(batch, %Server{user_id: user_id}, @behind) == {:ok, answer}
      end
    end

    test "answers a batch resent under another replica from its record when its stamps are now past the allowance" do
      user = create_user("clock-moved@example.com")

      for user_id <- [nil, user.id] do
        %{answer: answer, batch: batch} = answered_batch(user_id)
        resent = %{batch | "replica_id" => UUID.uuid4(), "seq" => 7}

        assert run(resent, %Server{user_id: user_id}, @behind) ==
                 {:ok, Map.put(answer, "other_replica", true)}
      end
    end

    test "refuses another user's batch as taken when its stamps are now past the allowance" do
      sender = create_user("clock-sender@example.com")
      other = create_user("clock-other@example.com")
      %{batch: batch} = answered_batch(sender.id)

      assert run(batch, %Server{user_id: other.id}, @behind) ==
               {:ok,
                %{
                  "rejection_reason" => Serializer.serialize!(:taken_by_another_actor),
                  "rejection_write_index" => nil,
                  "status" => "rejected"
                }}
    end

    test "refuses a batch never recorded for its clock and leaves no record" do
      user = create_user("clock-new@example.com")

      for user_id <- [nil, user.id] do
        batch = envelope(a_second_ahead())
        [write] = batch["writes"]

        assert run(batch, %Server{user_id: user_id}, clock_allowance_ms: 0) ==
                 clock_rejection()

        assert Record.find(batch["replica_id"], batch["seq"], batch["batch_id"]) == nil
        assert EntityOperations.get(Module2, write["entity_id"]) == nil
      end
    end
  end
end
