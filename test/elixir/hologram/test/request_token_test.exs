defmodule Hologram.Test.RequestTokenTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.RequestToken

  alias Wallaby.Metadata

  defp conn(user_agent) do
    :get
    |> Plug.Test.conn("/")
    |> Plug.Conn.put_req_header("user-agent", user_agent)
  end

  describe "get/1" do
    test "returns the token in the user agent" do
      assert get(conn("Mozilla/5.0 Chrome/131.0.0.0 HologramTest (0a1b2c)")) == "0a1b2c"
    end

    test "returns the token when something follows it" do
      assert get(conn("Mozilla/5.0 HologramTest (0a1b2c) Other/1.0")) == "0a1b2c"
    end

    test "returns the token when Wallaby's metadata follows it" do
      user_agent = Metadata.append("Mozilla/5.0 HologramTest (0a1b2c)", %{owner: self()})

      assert get(conn(user_agent)) == "0a1b2c"
    end

    test "returns the last token when the user agent has more than one" do
      assert get(conn("Mozilla/5.0 HologramTest (0a1b2c) HologramTest (3d4e5f)")) == "3d4e5f"
    end

    test "returns nil when the user agent has no marker" do
      assert get(conn("Mozilla/5.0 (X11; Linux x86_64) Chrome/131.0.0.0")) == nil
    end

    test "returns nil when the marker has no token" do
      assert get(conn("Mozilla/5.0 HologramTest ()")) == nil
    end

    test "returns nil when there is no user agent" do
      assert get(Plug.Test.conn(:get, "/")) == nil
    end
  end

  describe "put/2" do
    test "adds the marker at the end of the user agent" do
      assert put("Mozilla/5.0 Chrome/131.0.0.0", "0a1b2c") ==
               "Mozilla/5.0 Chrome/131.0.0.0 HologramTest (0a1b2c)"
    end

    test "writes what get/1 reads" do
      user_agent = put("Mozilla/5.0 Chrome/131.0.0.0", "0a1b2c")

      assert get(conn(user_agent)) == "0a1b2c"
    end

    # Phoenix.Ecto.SQL.Sandbox reads it the same way.
    test "keeps Wallaby's metadata where it's read" do
      user_agent =
        "Mozilla/5.0 Safari/537.36"
        |> Metadata.append(%{owner: self()})
        |> put("0a1b2c")

      assert Metadata.extract(user_agent) == %{owner: self()}
      assert get(conn(user_agent)) == "0a1b2c"
    end

    test "writes what get/1 reads when the user agent has a marker already" do
      user_agent =
        "Mozilla/5.0"
        |> put("0a1b2c")
        |> put("3d4e5f")

      assert get(conn(user_agent)) == "3d4e5f"
    end
  end
end
