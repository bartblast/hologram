defmodule Hologram.Test.RequestTokenTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.RequestToken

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
end
