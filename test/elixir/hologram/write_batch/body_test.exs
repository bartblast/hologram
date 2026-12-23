defmodule Hologram.WriteBatch.BodyTest do
  # async: false - some tests change the write batch limit, which is application env.
  use Hologram.Test.BasicCase, async: false

  import Hologram.WriteBatch.Body

  defmodule StalledAdapter do
    @spec read_req_body(nil, keyword) :: {:error, :timeout}
    def read_req_body(nil, _opts), do: {:error, :timeout}
  end

  # The room for the batch's writes and for the rest of the envelope.
  @max_body_size 8_064_000

  # A JSON object that takes exactly the given number of bytes.
  defp object_of_size(size), do: ~s({"a":") <> String.duplicate("b", size - 8) <> ~s("})

  defp post_conn(body), do: Plug.Test.conn(:post, "/hologram/write", body)

  # IMPORTANT!
  # The same size is pinned by "batchEnvelopeSize" in test/javascript/config_test.mjs.
  # Always update both together.
  test "envelope_size/0" do
    assert envelope_size() == 64_000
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
    test "decodes a JSON object" do
      assert {:ok, %{"a" => [1, "ż"]}, %Plug.Conn{}} = read(post_conn(~s({"a":[1,"ż"]})))
    end

    test "takes a batch of the biggest size with its envelope" do
      writes = [String.duplicate("b", Hologram.max_write_batch_size() - 4)]

      body =
        Jason.encode!(%{"replica_token" => String.duplicate("c", 10_000), "writes" => writes})

      assert {:ok, %{"writes" => ^writes}, _conn} = read(post_conn(body))
    end

    test "takes a body of exactly the limit" do
      assert {:ok, %{"a" => _value}, _conn} = read(post_conn(object_of_size(@max_body_size)))
    end

    test "refuses a body one byte over the limit" do
      assert {:error, :too_large, %Plug.Conn{}} =
               read(post_conn(object_of_size(@max_body_size + 1)))
    end

    test "takes a body over the default limit when the app raised it" do
      put_app_env(:sync, max_write_batch_size: 9_000_000)

      assert {:ok, %{"a" => _value}, _conn} = read(post_conn(object_of_size(9_064_000)))

      assert {:error, :too_large, _conn} = read(post_conn(object_of_size(9_064_001)))
    end

    test "refuses a body over the limit the app lowered it to" do
      put_app_env(:sync, max_write_batch_size: 1_000_000)

      assert {:ok, %{"a" => _value}, _conn} = read(post_conn(object_of_size(1_064_000)))

      assert {:error, :too_large, _conn} = read(post_conn(object_of_size(1_064_001)))
    end

    test "gives up on a body that stops arriving" do
      conn = %Plug.Conn{adapter: {StalledAdapter, nil}}

      assert read(conn) == {:error, :timeout, conn}
    end

    test "refuses a body that is no JSON" do
      assert {:error, :invalid, %Plug.Conn{}} = read(post_conn(~s({"a":)))
    end

    test "refuses a JSON value that is no object" do
      assert {:error, :invalid, _conn} = read(post_conn("[1]"))
      assert {:error, :invalid, _conn} = read(post_conn("null"))
    end

    test "refuses an empty body" do
      assert {:error, :invalid, _conn} = read(post_conn(""))
    end
  end
end
