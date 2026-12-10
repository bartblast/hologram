defmodule Hologram.WriteBatch.BodyTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.WriteBatch.Body

  # Hands over the results it was given, one for each read, and repeats the last one. Its state
  # counts the reads.
  defmodule ScriptedAdapter do
    @spec read_req_body({list, non_neg_integer}, keyword) ::
            {:ok | :more, binary, {list, non_neg_integer}} | {:error, atom}
    def read_req_body({[result | rest], reads}, _opts) do
      new_results = if rest == [], do: [result], else: rest

      case result do
        {:error, reason} -> {:error, reason}
        {tag, piece} -> {tag, piece, {new_results, reads + 1}}
      end
    end
  end

  # The room for the batch's writes and for the rest of the envelope.
  @max_body_size 8_064_000

  # A JSON object that takes exactly the given number of bytes.
  defp object_of_size(size), do: ~s({"a":") <> String.duplicate("b", size - 8) <> ~s("})

  defp parse(conn, pass) do
    opts =
      Plug.Parsers.init(
        parsers: [:urlencoded, :multipart, :json],
        pass: pass,
        json_decoder: Jason,
        length: 10
      )

    Plug.Parsers.call(conn, opts)
  end

  defp post_conn(body), do: Plug.Test.conn(:post, "/hologram/write", body)

  defp scripted_conn(results), do: %Plug.Conn{adapter: {ScriptedAdapter, {results, 0}}}

  # IMPORTANT!
  # The same size is pinned by "batchEnvelopeSize" in test/javascript/config_test.mjs.
  # Always update both together.
  test "envelope_size/0" do
    assert envelope_size() == 64_000
  end

  # IMPORTANT!
  # The same limit is pinned by "maxBatchSize" in test/javascript/config_test.mjs.
  # Always update both together.
  test "max_batch_size/0" do
    assert max_batch_size() == 8_000_000
  end

  describe "read/1" do
    test "decodes a JSON object" do
      assert {:ok, %{"a" => [1, "ż"]}, %Plug.Conn{}} = read(post_conn(~s({"a":[1,"ż"]})))
    end

    test "joins a body that comes in several pieces" do
      body = object_of_size(50_000)

      assert {:ok, %{"a" => value}, _conn} = read(post_conn(body))
      assert value == String.duplicate("b", 49_992)
    end

    test "takes a piece bigger than asked for" do
      <<first::binary-size(30_000), second::binary>> = object_of_size(50_000)

      assert {:ok, %{"a" => value}, _conn} = read(scripted_conn([{:more, first}, {:ok, second}]))
      assert value == String.duplicate("b", 49_992)
    end

    test "takes a batch of the biggest size with its envelope" do
      writes = [String.duplicate("b", max_batch_size() - 4)]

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

    test "refuses a body whose last piece takes it over the limit" do
      results = [{:more, String.duplicate("a", @max_body_size)}, {:ok, "a"}]

      assert {:error, :too_large, _conn} = read(scripted_conn(results))
    end

    test "reads the rest of a body over the limit" do
      body = object_of_size(@max_body_size + 100_000)

      assert {:error, :too_large, conn} = read(post_conn(body))
      assert Plug.Conn.read_body(conn) == {:ok, "", conn}
    end

    test "stops reading a body far over the limit" do
      results = [{:more, String.duplicate("a", 16_000)}]

      assert {:error, :too_large, conn} = read(scripted_conn(results))

      # 8,064,000 bytes of the limit and 64,000,000 thrown away, then the one that goes over.
      assert %Plug.Conn{adapter: {ScriptedAdapter, {_results, 4_505}}} = conn
    end

    test "refuses a body over the limit that stops arriving" do
      over_limit = String.duplicate("a", @max_body_size + 1)

      assert {:error, :too_large, _conn} = read(scripted_conn([{:more, over_limit}, {:more, ""}]))

      assert {:error, :too_large, _conn} =
               read(scripted_conn([{:more, over_limit}, {:error, :timeout}]))
    end

    test "refuses a body that a short piece takes over the limit" do
      full_body = String.duplicate("a", @max_body_size)

      assert {:error, :too_large, _conn} =
               read(scripted_conn([{:more, full_body}, {:more, "a"}]))
    end

    test "gives up on a body that stops arriving" do
      full_piece = String.duplicate("a", 16_000)

      assert {:error, :timeout, %Plug.Conn{}} = read(scripted_conn([{:more, ""}]))

      assert {:error, :timeout, _conn} =
               read(scripted_conn([{:more, full_piece}, {:more, String.duplicate("a", 999)}]))
    end

    test "goes on after a short piece that shows the body is arriving" do
      <<first::binary-size(1_000), second::binary>> = object_of_size(1_500)

      assert {:ok, %{"a" => _value}, _conn} = read(scripted_conn([{:more, first}, {:ok, second}]))
    end

    test "answers a failed read as a timeout" do
      assert {:error, :timeout, %Plug.Conn{}} = read(scripted_conn([{:error, :timeout}]))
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

    test "reads a body that Plug.Parsers passed through, whatever it passes and its limit" do
      for pass <- [["*/*"], ["text/html"], []] do
        conn =
          ~s({"a":"0123456789"})
          |> post_conn()
          |> parse(pass)

        assert conn.body_params == %{}
        assert {:ok, %{"a" => "0123456789"}, _conn} = read(conn)
      end
    end
  end
end
