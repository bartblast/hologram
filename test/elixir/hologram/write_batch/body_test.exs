defmodule Hologram.WriteBatch.BodyTest do
  # async: false - some tests change the write batch limit, which is application env.
  use Hologram.Test.BasicCase, async: false

  import Hologram.WriteBatch.Body

  alias Hologram.Entity
  alias Hologram.Runtime.CappedProcess

  defmodule StalledAdapter do
    @spec read_req_body(nil, keyword) :: {:error, :timeout}
    def read_req_body(nil, _opts), do: {:error, :timeout}
  end

  # The room for the batch's writes and for the rest of the envelope.
  @max_body_size 8_064_000

  # The JSON of a batch whose writes take at most the given number of bytes, each one a copy of the
  # given JSON.
  defp batch_of_size(write, size) do
    copies = div(size - 1, byte_size(write) + 1)

    ~s({"writes":[) <> String.duplicate(write <> ",", copies - 1) <> write <> "]}"
  end

  # A create as the browser spells it (see writeEntry in assets/js/elixir/hologram/db.mjs).
  defp create_json(new_data) do
    Jason.encode!(%{
      "entity_id" => Entity.generate_id(),
      "entity_type" => "MyApp.Task",
      "new_data" => new_data,
      "op" => "create",
      "stamp" => 1_766_000_000_000_000
    })
  end

  # A JSON object that takes exactly the given number of bytes.
  defp object_of_size(size), do: ~s({"a":") <> String.duplicate("b", size - 8) <> ~s("})

  defp post_conn(body), do: Plug.Test.conn(:post, "/hologram/write", body)

  describe "decode/1" do
    test "decodes a JSON object" do
      assert decode(~s({"a":[1,"ż"]})) == {:ok, %{"a" => [1, "ż"]}}
    end

    test "decodes a big body in a process with a memory cap, and a small one in place" do
      # Only the calls of a loaded module are counted.
      Code.ensure_loaded!(CappedProcess)

      mfa = {CappedProcess, :run, 2}

      assert count_calls(mfa, fn -> assert {:ok, _map} = decode(object_of_size(99_999)) end) == 0
      assert count_calls(mfa, fn -> assert {:ok, _map} = decode(object_of_size(100_000)) end) == 1
    end

    test "takes a big batch of ordinary creates" do
      write =
        create_json(%{
          "done" => false,
          "position" => 3,
          "project_id" => Entity.generate_id(),
          "title" => "Buy milk"
        })

      body = batch_of_size(write, 5_000_000)

      assert {:ok, %{"writes" => [_write | _rest]}} = decode(body)
    end

    # Such creates take about twice the memory of ordinary ones for their size.
    test "takes a big batch whose creates have many short fields" do
      new_data = for a <- ?a..?l, b <- ?a..?y, into: %{}, do: {<<a, b>>, 1}

      body =
        new_data
        |> create_json()
        |> batch_of_size(3_000_000)

      assert {:ok, %{"writes" => [_write | _rest]}} = decode(body)
    end

    test "refuses a body within the size limit that takes too much memory" do
      body = batch_of_size("{}", Hologram.max_write_batch_size())

      assert decode(body) == {:error, :memory_limit}
    end

    test "raises the memory cap with the batch limit" do
      body = batch_of_size("{}", 3_000_000)

      assert decode(body) == {:error, :memory_limit}

      put_app_env(:sync, max_write_batch_size: 16_000_000)
      assert {:ok, %{"writes" => [%{} | _rest]}} = decode(body)
    end

    test "refuses a body that is no JSON" do
      assert decode(~s({"a":)) == {:error, :invalid}
      assert decode(String.duplicate("a", 100_000)) == {:error, :invalid}
    end

    test "refuses a JSON value that is no object" do
      assert decode("[1]") == {:error, :invalid}
      assert decode("null") == {:error, :invalid}
    end

    test "refuses an empty body" do
      assert decode("") == {:error, :invalid}
    end
  end

  # IMPORTANT!
  # The same size is pinned by "batchEnvelopeSize" in test/javascript/config_test.mjs.
  # Always update both together.
  test "envelope_size/0" do
    assert envelope_size() == 64_000
  end

  describe "max_memory/0" do
    test "is the limit of every client request by default" do
      assert max_memory() == 128_000_000
      assert max_memory() == CappedProcess.max_decode_memory()
    end

    test "grows with a batch limit the app raised" do
      put_app_env(:sync, max_write_batch_size: 10_000_000)

      assert max_memory() == 160_000_000
    end

    test "stays the same with a batch limit the app lowered" do
      put_app_env(:sync, max_write_batch_size: 1_000_000)

      assert max_memory() == 128_000_000
    end
  end

  describe "validate_compiled_limit!/1" do
    setup do
      path =
        Path.join(
          System.tmp_dir!(),
          "max_write_batch_size_#{System.unique_integer([:positive])}.txt"
        )

      on_exit(fn -> File.rm(path) end)

      [path: path]
    end

    test "passes when the compiled limit is the server's", %{path: path} do
      put_app_env(:sync, max_write_batch_size: 1_000_000)
      File.write!(path, "1000000")

      assert validate_compiled_limit!(path) == :ok
    end

    test "raises when the compiled limit differs from the server's", %{path: path} do
      put_app_env(:sync, max_write_batch_size: 1_000_000)
      File.write!(path, "8000000")

      assert_raise RuntimeError,
                   "The browser's write batch limit was compiled as 8000000 bytes, but the server's is 1000000 bytes. Set max_write_batch_size under the :sync config in config/config.exs, not config/runtime.exs, so that both use the same value.",
                   fn -> validate_compiled_limit!(path) end
    end

    test "passes when no compile recorded a limit", %{path: path} do
      put_app_env(:sync, max_write_batch_size: 1_000_000)

      assert validate_compiled_limit!(path) == :ok
    end
  end

  describe "read/1" do
    test "returns the body as it arrived" do
      body = ~s({"a":[1,"ż"]})

      assert {:ok, ^body, %Plug.Conn{}} = read(post_conn(body))
    end

    test "takes a batch of the biggest size with its envelope" do
      writes = [String.duplicate("b", Hologram.max_write_batch_size() - 4)]

      body =
        Jason.encode!(%{"replica_token" => String.duplicate("c", 10_000), "writes" => writes})

      assert {:ok, ^body, _conn} = read(post_conn(body))
    end

    test "takes a body of exactly the limit" do
      assert {:ok, _body, _conn} = read(post_conn(object_of_size(@max_body_size)))
    end

    test "refuses a body one byte over the limit" do
      assert {:error, :too_large, %Plug.Conn{}} =
               read(post_conn(object_of_size(@max_body_size + 1)))
    end

    test "takes a body over the default limit when the app raised it" do
      put_app_env(:sync, max_write_batch_size: 9_000_000)

      assert {:ok, _body, _conn} = read(post_conn(object_of_size(9_064_000)))

      assert {:error, :too_large, _conn} = read(post_conn(object_of_size(9_064_001)))
    end

    test "refuses a body over the limit the app lowered it to" do
      put_app_env(:sync, max_write_batch_size: 1_000_000)

      assert {:ok, _body, _conn} = read(post_conn(object_of_size(1_064_000)))

      assert {:error, :too_large, _conn} = read(post_conn(object_of_size(1_064_001)))
    end

    test "gives up on a body that stops arriving" do
      conn = %Plug.Conn{adapter: {StalledAdapter, nil}}

      assert read(conn) == {:error, :timeout, conn}
    end
  end
end
