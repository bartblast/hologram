defmodule Hologram.Runtime.RequestBodyTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Runtime.RequestBody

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

  @max_size 100_000

  defp parse(conn, pass) do
    opts =
      Plug.Parsers.init(
        parsers: [:urlencoded, {:multipart, file_length: 10}, :json],
        pass: pass,
        json_decoder: Jason,
        length: 10
      )

    Plug.Parsers.call(conn, opts)
  end

  defp post_conn(body), do: Plug.Test.conn(:post, "/hologram/write", body)

  defp scripted_conn(results), do: %Plug.Conn{adapter: {ScriptedAdapter, {results, 0}}}

  describe "read/2" do
    test "returns the body as it came" do
      assert {:ok, ~s({"a":[1,"ż"]}), %Plug.Conn{}} =
               read(post_conn(~s({"a":[1,"ż"]})), @max_size)
    end

    test "returns an empty body" do
      assert {:ok, "", %Plug.Conn{}} = read(post_conn(""), @max_size)
    end

    test "joins a body that comes in several pieces" do
      first = String.duplicate("a", 16_000)
      second = String.duplicate("b", 16_000)
      body = first <> second <> "c"

      assert {:ok, ^body, _conn} = read(post_conn(body), @max_size)

      assert {:ok, ^body, _conn} =
               read(scripted_conn([{:more, first}, {:more, second}, {:ok, "c"}]), @max_size)
    end

    test "takes a piece bigger than asked for" do
      first = String.duplicate("a", 30_000)
      second = String.duplicate("b", 20_000)
      body = first <> second

      assert {:ok, ^body, _conn} =
               read(scripted_conn([{:more, first}, {:ok, second}]), @max_size)
    end

    test "takes a body of exactly the limit" do
      body = String.duplicate("a", @max_size)

      assert {:ok, ^body, _conn} = read(post_conn(body), @max_size)
    end

    test "refuses a body one byte over the limit" do
      body = String.duplicate("a", @max_size + 1)

      assert {:error, :too_large, %Plug.Conn{}} = read(post_conn(body), @max_size)
    end

    test "refuses a body whose last piece takes it over the limit" do
      results = [{:more, String.duplicate("a", @max_size)}, {:ok, "a"}]

      assert {:error, :too_large, _conn} = read(scripted_conn(results), @max_size)
    end

    test "reads the rest of a body over the limit" do
      body = String.duplicate("a", @max_size + 100_000)

      assert {:error, :too_large, conn} = read(post_conn(body), @max_size)
      assert Plug.Conn.read_body(conn) == {:ok, "", conn}
    end

    test "stops reading a body far over the limit" do
      results = [{:more, String.duplicate("a", 16_000)}]

      assert {:error, :too_large, conn} = read(scripted_conn(results), @max_size)

      # 100,000 bytes of the limit and 64,000,000 thrown away, then the one that goes over.
      assert %Plug.Conn{adapter: {ScriptedAdapter, {_results, 4_007}}} = conn
    end

    test "refuses a body over the limit that stops arriving" do
      over_limit = String.duplicate("a", @max_size + 1)

      assert {:error, :too_large, _conn} =
               read(scripted_conn([{:more, over_limit}, {:more, ""}]), @max_size)

      assert {:error, :too_large, _conn} =
               read(scripted_conn([{:more, over_limit}, {:error, :timeout}]), @max_size)
    end

    test "refuses a body that a short piece takes over the limit" do
      full_body = String.duplicate("a", @max_size)

      assert {:error, :too_large, _conn} =
               read(scripted_conn([{:more, full_body}, {:more, "a"}]), @max_size)
    end

    test "gives up on a body that stops arriving" do
      full_piece = String.duplicate("a", 16_000)
      short_piece = String.duplicate("a", 999)

      assert {:error, :timeout, %Plug.Conn{}} = read(scripted_conn([{:more, ""}]), @max_size)

      assert {:error, :timeout, _conn} =
               read(scripted_conn([{:more, full_piece}, {:more, short_piece}]), @max_size)
    end

    test "goes on after a short piece that shows the body is arriving" do
      first = String.duplicate("a", 1_000)
      body = first <> "b"

      assert {:ok, ^body, _conn} = read(scripted_conn([{:more, first}, {:ok, "b"}]), @max_size)
    end

    test "answers a failed read as a timeout" do
      assert {:error, :timeout, %Plug.Conn{}} =
               read(scripted_conn([{:error, :timeout}]), @max_size)
    end

    test "reads a body that Plug.Parsers passed through, whatever it passes and its limit" do
      body = ~s({"a":"0123456789"})

      for pass <- [["*/*"], ["text/html"], []] do
        conn =
          body
          |> post_conn()
          |> parse(pass)

        assert conn.body_params == %{}
        assert {:ok, ^body, _conn} = read(conn, @max_size)
      end
    end
  end
end
