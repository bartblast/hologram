defmodule Hologram.DB.ConfigSystemCacertsTest do
  # Not async: the system's CAs are one cache for the whole VM, so failing their load here would
  # fail it for the tests running alongside.
  use Hologram.Test.BasicCase, async: false

  import Hologram.DB.Config

  setup do
    put_missing_system_cacerts()
  end

  describe "resolve!/2" do
    test "raises when a checking mode has no CA and the system's CAs fail to load" do
      expected_msg =
        "ssl in config :hologram, :database checks the server's certificate against the system's CAs, which failed to load (:enoent) - set ssl entry :ca_cert_path to the CA to trust"

      assert_error ArgumentError, expected_msg, fn ->
        resolve!([host: "db.example.com", ssl: true], :dev)
      end
    end

    test "raises when ssl is on by default and the system's CAs fail to load" do
      expected_msg =
        "the connection to the database in config :hologram, :database is encrypted by default for any host but localhost, 127.0.0.1 and ::1, and checks the server's certificate against the system's CAs, which failed to load (:enoent) - set ssl entry :ca_cert_path to the CA to trust, or if the network to the database is private, set ssl: false, or add ?sslmode=disable to its url"

      assert_error ArgumentError, expected_msg, fn ->
        resolve!([host: "db.example.com"], :dev)
      end
    end

    test "doesn't need the system's CAs when a CA is given" do
      config = [host: "db.example.com", ssl: [ca_cert_path: "/certs/ca.pem"]]

      assert resolve!(config, :dev)[:ssl] == [ca_cert_path: "/certs/ca.pem", mode: :verify_full]
    end

    test "doesn't need the system's CAs under the require mode" do
      config = [host: "db.example.com", ssl: [mode: :require]]

      assert resolve!(config, :dev)[:ssl] == [mode: :require]
    end

    test "doesn't need the system's CAs when ssl is off" do
      assert resolve!([host: "db.example.com", ssl: false], :dev)[:ssl] == false
    end
  end
end
