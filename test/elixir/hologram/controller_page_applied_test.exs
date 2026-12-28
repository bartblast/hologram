defmodule Hologram.ControllerPageAppliedTest do
  # async: false - the tests start the subscription registry and Hologram.PubSub under their
  # registered names and stub the asset registries, all shared by the whole node.
  use Hologram.Test.FixtureDatabaseCase, async: false

  import Hologram.Controller
  import Hologram.Test.Stubs
  import Mox

  alias Hologram.Assets.PathRegistry, as: AssetPathRegistry
  alias Hologram.Commons.ETS
  alias Hologram.DB.Connection
  alias Hologram.Entity
  alias Hologram.Realtime.InstanceToken
  alias Hologram.Realtime.SubscriptionRegistry
  alias Hologram.Test.Fixtures.Controller.Module33
  alias Hologram.WriteBatch.Record

  use_module_stub :asset_manifest_cache
  use_module_stub :asset_path_registry
  use_module_stub :chunk_registry
  use_module_stub :page_digest_registry
  use_module_stub :page_module_resolver

  @replica_id "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e0f"
  @uppercase_replica_id String.upcase(@replica_id)

  setup :set_mox_global

  setup do
    wait_for_process_cleanup(Hologram.PubSub)
    start_supervised!({Phoenix.PubSub, name: Hologram.PubSub})

    wait_for_process_cleanup(SubscriptionRegistry)
    start_supervised!(SubscriptionRegistry)

    setup_asset_path_registry(AssetPathRegistryStub)
    AssetPathRegistry.register("hologram/runtime.js", "/hologram/runtime-1234567890abcdef.js")

    setup_asset_manifest_cache(AssetManifestCacheStub)

    setup_chunk_registry(ChunkRegistryStub)
    ETS.put(ChunkRegistryStub.ets_table_name(), {:page, Module33}, [])

    setup_page_digest_registry(PageDigestRegistryStub)
    ETS.put(PageDigestRegistryStub.ets_table_name(), Module33, :dummy_module_33_digest)

    setup_page_module_resolver(PageModuleResolverStub)

    Connection.transaction(fn ->
      Record.claim!(@replica_id, 3, Entity.generate_id(), nil, "0123456789abcdef0123456789abcdef")

      Record.complete!(@replica_id, 3, %{
        "overridden_values" => %{},
        "replacement_values" => %{},
        "status" => "confirmed"
      })
    end)

    :ok
  end

  # What a first page asked for with the given cookies says of the applied batches.
  defp initial_page_applied(cookies) do
    initial_conn =
      :get
      |> Plug.Test.conn("/hologram-test-fixtures-controller-module33")
      |> Plug.Test.init_test_session(%{})

    conn =
      cookies
      |> Enum.reduce(initial_conn, fn {name, value}, acc ->
        Plug.Test.put_req_cookie(acc, name, value)
      end)
      |> handle_initial_page_request(Module33)

    [_full_match, boot_data_json] =
      Regex.run(~r'<script[^>]* id="hologram-boot-data"[^>]*>(.*?)</script>'s, conn.resp_body)

    boot_data_json
    |> Jason.decode!()
    |> Map.fetch!("syncApplied")
  end

  # What a navigation's page asked for with the given extra payload entries says of the applied batches.
  defp subsequent_page_applied(extra_entries) do
    payload = [
      2,
      %{
        "t" => "m",
        "d" =>
          [
            ["aclient_claimed_sub_keys", %{"t" => "l", "d" => []}],
            ["ainstance_id", serialized_binary("test-instance-id")],
            [
              serialized_binary("instance_token"),
              serialized_binary(InstanceToken.issue("test-instance-id"))
            ]
          ] ++ extra_entries
      }
    ]

    conn =
      :post
      |> Plug.Test.conn("/hologram/page/Hologram.Test.Fixtures.Controller.Module33", "")
      |> Plug.Test.init_test_session(%{})
      |> Map.put(:body_params, %{"_json" => payload})
      |> handle_subsequent_page_request(Module33)

    conn.resp_body
    |> Jason.decode!()
    |> Map.fetch!("syncApplied")
  end

  defp replica_id_entry(replica_id) do
    [serialized_binary("replica_id"), serialized_binary(replica_id)]
  end

  defp serialized_binary(binary) do
    "b0" <> Base.encode16(binary, case: :lower)
  end

  describe "handle_initial_page_request/2" do
    test "says which batches of the replica the cookie names the page includes" do
      assert initial_page_applied([{"hologram_replica", @replica_id}]) == %{
               "replicaId" => @replica_id,
               "seq" => 3
             }
    end

    test "says nothing of batches with no cookie" do
      assert initial_page_applied([]) == nil
    end

    test "takes a cookie that isn't a canonical UUID as none" do
      assert initial_page_applied([{"hologram_replica", "abc"}]) == nil
      assert initial_page_applied([{"hologram_replica", @uppercase_replica_id}]) == nil
    end
  end

  describe "handle_subsequent_page_request/2" do
    test "says which batches of the replica the payload names the page includes" do
      assert subsequent_page_applied([replica_id_entry(@replica_id)]) == %{
               "replicaId" => @replica_id,
               "seq" => 3
             }
    end

    test "says nothing of batches when the payload names no replica" do
      assert subsequent_page_applied([]) == nil
    end

    test "takes a replica id that isn't a canonical UUID as none" do
      assert subsequent_page_applied([replica_id_entry("abc")]) == nil
      assert subsequent_page_applied([replica_id_entry(@uppercase_replica_id)]) == nil

      assert subsequent_page_applied([[serialized_binary("replica_id"), "i7"]]) == nil
    end
  end
end
