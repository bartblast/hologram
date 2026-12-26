defmodule Hologram.Runtime.CookieTest do
  use Hologram.Test.BasicCase, async: true
  alias Hologram.Entity.Metadata
  alias Hologram.Runtime.Cookie
  alias Hologram.Test.Fixtures.Policy.Module1

  @function_msg "a cookie can't hold a function - store the data it works on instead"

  describe "decode/1" do
    test "decodes a Hologram-encoded string" do
      encoded = "%Hg20AAAALaGVsbG8gd29ybGQ"
      result = Cookie.decode(encoded)

      assert result == "hello world"
    end

    test "decodes a Hologram-encoded existing atom" do
      encoded = "%Hg3cFaGVsbG8"
      result = Cookie.decode(encoded)

      assert result == :hello
    end

    test "raises ArgumentError when decoding a Hologram-encoded nonexistent atom" do
      expected_error_msg =
        build_argument_error_msg(1, "invalid or unsafe external representation of a term")

      assert_raise ArgumentError, expected_error_msg, fn ->
        # :nonexistent123
        Cookie.decode("%Hg3cObm9uZXhpc3RlbnQxMjM")
      end
    end

    test "decodes a Hologram-encoded map" do
      encoded = "%Hg3QAAAABdwNrZXltAAAABXZhbHVl"
      result = Cookie.decode(encoded)

      assert result == %{key: "value"}
    end

    test "returns plain string unchanged when no %H prefix" do
      plain_value = "plain_cookie_value"
      result = Cookie.decode(plain_value)

      assert result == plain_value
    end

    test "returns empty string unchanged" do
      result = Cookie.decode("")

      assert result == ""
    end

    test "raises ArgumentError when Base64 decoding fails" do
      invalid_encoded = "%HinvalidBase64!!!"
      expected_error_msg = ~s'non-alphabet character found: "!" (byte 33)'

      assert_error ArgumentError, expected_error_msg, fn ->
        Cookie.decode(invalid_encoded)
      end
    end

    test "raises ArgumentError when Erlang term decoding fails" do
      # Valid base64 but invalid binary term format
      invalid_encoded = "%H" <> Base.encode64("not_a_valid_erlang_term", padding: false)

      expected_error_msg =
        build_argument_error_msg(1, "invalid or unsafe external representation of a term")

      assert_error ArgumentError, expected_error_msg, fn ->
        Cookie.decode(invalid_encoded)
      end
    end

    test "raises ArgumentError for a compressed term" do
      compressed =
        "a"
        |> String.duplicate(1_000)
        |> :erlang.term_to_binary(compressed: 9, minor_version: 2)

      assert <<131, 80, _rest::binary>> = compressed

      encoded = "%H" <> Base.encode64(compressed, padding: false)

      assert_error ArgumentError, "a cookie can't hold a compressed term", fn ->
        Cookie.decode(encoded)
      end
    end

    test "decodes a string that holds a compressed term" do
      compressed =
        "a"
        |> String.duplicate(1_000)
        |> :erlang.term_to_binary(compressed: 9, minor_version: 2)

      encoded = Cookie.encode(compressed)

      assert Cookie.decode(encoded) == compressed
    end
  end

  describe "decode/1 of a value a browser forged" do
    test "resets the claim and the stamp of an entity" do
      entity = Module1.new(priority: 5)

      forged = %{
        entity
        | __meta__: %Metadata{claim: :trust, stamp: 4_000_000_000_000_000}
      }

      encoded = Cookie.encode(%{"note" => forged})

      assert Cookie.decode(encoded) == %{"note" => %{entity | __meta__: %Metadata{}}}
    end

    test "refuses a Hologram.Query struct" do
      encoded = Cookie.encode([%Hologram.Query{entity: Module1, trust: true}])

      assert_error Hologram.MisuseError,
                   "a %Hologram.Query{} can't be sent to the server - send the values it is built from and build the query in the command",
                   fn -> Cookie.decode(encoded) end
    end

    test "refuses a Hologram.File struct" do
      encoded = Cookie.encode(%{file: %Hologram.File{path: "/etc/passwd"}})

      assert_error Hologram.MisuseError,
                   "a %Hologram.File{} can't be sent to the server - a dropped file lives only in the browser, so handle the drop in an action",
                   fn -> Cookie.decode(encoded) end
    end

    test "refuses a Hologram.Template.TrustedHTML struct" do
      encoded = Cookie.encode({%Hologram.Template.TrustedHTML{html: "<b>x</b>"}})

      assert_error Hologram.MisuseError,
                   "a %Hologram.Template.TrustedHTML{} can't be sent to the server - send the HTML as a string and mark it with trust_html/1 in the command, after sanitizing what users wrote",
                   fn -> Cookie.decode(encoded) end
    end

    test "refuses a File.Stream struct" do
      encoded =
        "a.txt"
        |> File.stream!()
        |> Cookie.encode()

      assert_error Hologram.MisuseError,
                   "a %File.Stream{} can't be sent to the server - it names something only the server can read, so send the data itself instead",
                   fn -> Cookie.decode(encoded) end
    end

    test "refuses a closure" do
      {closure, _binding} = Code.eval_string("fn x -> x end")
      encoded = Cookie.encode(closure)

      assert_error Hologram.MisuseError, @function_msg, fn -> Cookie.decode(encoded) end
    end

    test "refuses a nested closure" do
      {closure, _binding} = Code.eval_string("fn x -> x end")
      encoded = Cookie.encode(%{a: [{1, closure}]})

      assert_error Hologram.MisuseError, @function_msg, fn -> Cookie.decode(encoded) end
    end

    test "refuses a capture" do
      encoded = Cookie.encode([&String.upcase/1])

      assert_error Hologram.MisuseError, @function_msg, fn -> Cookie.decode(encoded) end
    end
  end

  describe "encode/1" do
    test "encodes a string" do
      result = Cookie.encode("hello world")

      assert result == "%Hg20AAAALaGVsbG8gd29ybGQ"
    end

    test "encodes a non-string" do
      result = Cookie.encode([1, 2, 3])

      assert result == "%Hg2sAAwECAw"
    end

    test "encoding is deterministic" do
      term = %{user_id: 123, role: :admin}

      assert Cookie.encode(term) == Cookie.encode(term)
    end

    test "encoded value contains no padding characters" do
      # If padding was applied the result would have a "=" character
      result = Cookie.encode("Hologram")

      refute String.contains?(result, "=")
    end
  end
end
