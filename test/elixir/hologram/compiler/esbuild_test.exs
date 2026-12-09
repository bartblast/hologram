defmodule Hologram.Compiler.EsbuildTest do
  # Not async, because the tests share the HTTP client and change the environment.
  use Hologram.Test.BasicCase, async: false
  import Hologram.Compiler.Esbuild

  alias Hologram.Commons.CryptographicUtils
  alias Hologram.Compiler.Esbuild.Release
  alias Hologram.Reflection

  @esbuild_dir Path.join([Reflection.tmp_dir(), "tests", "compiler", "esbuild"])
  @proxy_env_vars ["HTTPS_PROXY", "NO_PROXY", "https_proxy", "no_proxy"]

  setup do
    clean_dir(@esbuild_dir)
  end

  # Accepts connections one by one, tells the test process about each request line and headers, and
  # answers with the next response. The last response is used for all the requests after it. After
  # the :no_response one the connection stays open without an answer.
  defp accept_loop(listen_socket, test_pid, [response | rest]) do
    case :gen_tcp.accept(listen_socket) do
      {:ok, socket} ->
        send(test_pid, {:request, read_request(socket, "")})
        if response == :no_response, do: Process.sleep(:infinity)
        :gen_tcp.send(socket, response)
        :gen_tcp.close(socket)

        next_responses = if rest == [], do: [response], else: rest
        accept_loop(listen_socket, test_pid, next_responses)

      {:error, :closed} ->
        :ok
    end
  end

  defp build_package(entry, content) do
    path = Path.join(@esbuild_dir, "package.tgz")

    entries = [
      {~c"package/README.md", "readme"},
      {String.to_charlist(entry), content}
    ]

    :ok = :erl_tar.create(path, entries, [:compressed])
    package = File.read!(path)
    File.rm!(path)

    package
  end

  defp build_response(status, body, headers \\ "") do
    "HTTP/1.1 #{status} Phrase\r\n#{headers}content-length: #{byte_size(body)}\r\nconnection: close\r\n\r\n#{body}"
  end

  defp checksum(package) do
    package
    |> CryptographicUtils.digest(:sha512, :binary)
    |> Base.encode64()
  end

  defp list_files do
    @esbuild_dir
    |> Path.join("**")
    |> Path.wildcard(match_dot: true)
    |> Enum.filter(&File.regular?/1)
  end

  defp opts(registry_url, package, target \\ "linux-x64") do
    [
      checksums: %{target => checksum(package)},
      registry_url: registry_url,
      retry_delay_ms: 0,
      target: target
    ]
  end

  defp put_proxy_env(env) do
    original_env = Map.new(@proxy_env_vars, &{&1, System.get_env(&1)})
    on_exit(fn -> System.put_env(original_env) end)

    Enum.each(@proxy_env_vars, &System.delete_env/1)
    System.put_env(env)
  end

  defp read_request(socket, acc) do
    if String.ends_with?(acc, "\r\n\r\n") do
      acc
    else
      {:ok, data} = :gen_tcp.recv(socket, 0)
      read_request(socket, acc <> data)
    end
  end

  defp start_server(responses) do
    {:ok, listen_socket} =
      :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}, reuseaddr: true])

    {:ok, port} = :inet.port(listen_socket)
    test_pid = self()

    start_supervised!({Task, fn -> accept_loop(listen_socket, test_pid, responses) end})

    "http://127.0.0.1:#{port}"
  end

  describe "bin_path/1" do
    test "has the version and this machine's target in the path" do
      system_architecture = to_string(:erlang.system_info(:system_architecture))
      target = target(:os.type(), system_architecture, :erlang.system_info(:wordsize))
      file_name = if match?({:win32, _name}, :os.type()), do: "esbuild.exe", else: "esbuild"

      assert bin_path("/my_dir") == "/my_dir/#{version()}/#{target}/#{file_name}"
    end
  end

  describe "install!/2" do
    test "installs the binary" do
      package = build_package("package/bin/esbuild", "my_binary")
      registry_url = start_server([build_response(200, package)])

      path = install!(@esbuild_dir, opts(registry_url, package))

      assert path == Path.join([@esbuild_dir, version(), "linux-x64", "esbuild"])
      assert File.read!(path) == "my_binary"
      assert list_files() == [path]

      request_line = "GET /@esbuild/linux-x64/-/linux-x64-#{version()}.tgz HTTP/1.1\r\n"
      assert_received {:request, ^request_line <> _headers}
      refute_received {:request, _request}
    end

    @tag :skip_on_windows
    test "makes the binary executable" do
      package = build_package("package/bin/esbuild", "my_binary")
      registry_url = start_server([build_response(200, package)])

      path = install!(@esbuild_dir, opts(registry_url, package))

      assert Bitwise.band(File.stat!(path).mode, 0o777) == 0o755
    end

    test "installs the binary of a Windows package" do
      package = build_package("package/esbuild.exe", "my_binary")
      registry_url = start_server([build_response(200, package)])

      path = install!(@esbuild_dir, opts(registry_url, package, "win32-x64"))

      assert path == Path.join([@esbuild_dir, version(), "win32-x64", "esbuild.exe"])
      assert File.read!(path) == "my_binary"
    end

    test "sends no request when the binary is there" do
      package = build_package("package/bin/esbuild", "my_binary")
      registry_url = start_server([build_response(200, package)])
      opts = opts(registry_url, package)

      path = install!(@esbuild_dir, opts)
      assert_received {:request, _request}

      File.write!(path, "kept_binary")

      assert install!(@esbuild_dir, opts) == path
      assert File.read!(path) == "kept_binary"
      refute_received {:request, _request}
    end

    test "overwrites the temporary file of an install that was cut short" do
      package = build_package("package/bin/esbuild", "my_binary")
      registry_url = start_server([build_response(200, package)])
      target_dir = Path.join([@esbuild_dir, version(), "linux-x64"])

      File.mkdir_p!(target_dir)

      target_dir
      |> Path.join("esbuild.tmp")
      |> File.write!("part of a longer binary")

      path = install!(@esbuild_dir, opts(registry_url, package))

      assert File.read!(path) == "my_binary"
      assert list_files() == [path]
    end

    test "raises on a checksum mismatch, without a retry" do
      package = build_package("package/bin/esbuild", "my_binary")
      other_package = build_package("package/bin/esbuild", "other_binary")
      registry_url = start_server([build_response(200, other_package)])

      expected_msg =
        "Hologram can't install esbuild from #{registry_url}/@esbuild/linux-x64/-/linux-x64-#{version()}.tgz: " <>
          "the SHA-512 checksum of the package is #{checksum(other_package)} instead of #{checksum(package)}"

      assert_error RuntimeError, expected_msg, fn ->
        install!(@esbuild_dir, opts(registry_url, package))
      end

      assert list_files() == []
      assert_received {:request, _request}
      refute_received {:request, _request}
    end

    test "raises when the binary isn't in the package" do
      package = build_package("package/other", "my_binary")
      registry_url = start_server([build_response(200, package)])

      expected_msg =
        "Hologram can't install esbuild from #{registry_url}/@esbuild/linux-x64/-/linux-x64-#{version()}.tgz: " <>
          "there is no package/bin/esbuild in the package"

      assert_error RuntimeError, expected_msg, fn ->
        install!(@esbuild_dir, opts(registry_url, package))
      end

      assert list_files() == []
    end

    test "raises on a 404, without a retry" do
      registry_url = start_server([build_response(404, "")])

      expected_msg =
        "Hologram can't install esbuild from #{registry_url}/@esbuild/linux-x64/-/linux-x64-#{version()}.tgz: " <>
          "the server answered with status 404"

      assert_error RuntimeError, expected_msg, fn ->
        install!(@esbuild_dir, opts(registry_url, "my_package"))
      end

      assert list_files() == []
      assert_received {:request, _request}
      refute_received {:request, _request}
    end

    test "retries after a 5xx" do
      package = build_package("package/bin/esbuild", "my_binary")

      registry_url =
        start_server([
          build_response(500, ""),
          build_response(503, ""),
          build_response(200, package)
        ])

      path = install!(@esbuild_dir, opts(registry_url, package))

      assert File.read!(path) == "my_binary"
    end

    test "leaves the retries to the installer on a 503 with a Retry-After header" do
      registry_url = start_server([build_response(503, "", "retry-after: 600\r\n")])

      expected_msg =
        "Hologram can't install esbuild from #{registry_url}/@esbuild/linux-x64/-/linux-x64-#{version()}.tgz: " <>
          "the server answered with status 503"

      assert_error RuntimeError, expected_msg, fn ->
        install!(@esbuild_dir, opts(registry_url, "my_package"))
      end

      for _attempt <- 1..3, do: assert_received({:request, _request})
      refute_received {:request, _request}
    end

    test "raises on a timeout, without a retry" do
      registry_url = start_server([:no_response])

      expected_msg =
        "Hologram can't install esbuild from #{registry_url}/@esbuild/linux-x64/-/linux-x64-#{version()}.tgz: :timeout"

      opts = [{:request_timeout_ms, 1_000} | opts(registry_url, "my_package")]

      assert_error RuntimeError, expected_msg, fn -> install!(@esbuild_dir, opts) end

      assert list_files() == []
      assert_received {:request, _request}
      refute_received _message
    end

    test "follows a redirect" do
      package = build_package("package/bin/esbuild", "my_binary")

      registry_url =
        start_server([
          build_response(302, "", "location: /my_location\r\n"),
          build_response(200, package)
        ])

      path = install!(@esbuild_dir, opts(registry_url, package))

      assert File.read!(path) == "my_binary"
      assert_received {:request, "GET /@esbuild/" <> _rest}
      assert_received {:request, "GET /my_location " <> _rest}
    end

    test "raises after two retries on a 5xx" do
      registry_url = start_server([build_response(502, "")])

      expected_msg =
        "Hologram can't install esbuild from #{registry_url}/@esbuild/linux-x64/-/linux-x64-#{version()}.tgz: " <>
          "the server answered with status 502"

      assert_error RuntimeError, expected_msg, fn ->
        install!(@esbuild_dir, opts(registry_url, "my_package"))
      end

      assert list_files() == []

      for _attempt <- 1..3, do: assert_received({:request, _request})
      refute_received {:request, _request}
    end

    test "retries after a connection error" do
      package = build_package("package/bin/esbuild", "my_binary")

      # An empty response closes the connection without an answer.
      registry_url = start_server(["", build_response(200, package)])

      path = install!(@esbuild_dir, opts(registry_url, package))

      assert File.read!(path) == "my_binary"
    end

    test "raises when it can't connect" do
      {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
      {:ok, port} = :inet.port(socket)
      :ok = :gen_tcp.close(socket)

      registry_url = "http://127.0.0.1:#{port}"

      expected_msg =
        ~r"Hologram can't install esbuild from #{registry_url}/@esbuild/linux-x64/.+econnrefused"s

      assert_raise RuntimeError, expected_msg, fn ->
        install!(@esbuild_dir, opts(registry_url, "my_package"))
      end

      assert list_files() == []
    end

    test "leaves no temporary file when the binary can't be put in place" do
      package = build_package("package/bin/esbuild", "my_binary")
      registry_url = start_server([build_response(200, package)])
      bin_path = Path.join([@esbuild_dir, version(), "linux-x64", "esbuild"])

      # A file can't be renamed over a dir that isn't empty.
      nested_path = Path.join(bin_path, "my_file")
      File.mkdir_p!(bin_path)
      File.write!(nested_path, "")

      assert_raise File.RenameError, fn ->
        install!(@esbuild_dir, opts(registry_url, package))
      end

      assert list_files() == [nested_path]
    end

    test "raises for a target without a checksum, naming the target" do
      expected_msg =
        "Hologram can't install esbuild on this machine: there is no esbuild binary for linux-sparc64"

      assert_error RuntimeError, expected_msg, fn ->
        install!(@esbuild_dir, target: "linux-sparc64")
      end
    end

    test "connects through the proxy with its credentials" do
      "http://" <> proxy_address = start_server([build_response(403, "")])
      put_proxy_env(%{"HTTPS_PROXY" => "http://my_user:my%40p%C4%85ss@#{proxy_address}"})

      assert_raise RuntimeError, ~r/could_not_establish_ssl_tunnel.+403/s, fn ->
        install!(@esbuild_dir, opts("https://registry.test", "my_package"))
      end

      assert_received {:request, "CONNECT registry.test:443 HTTP/1.1\r\n" <> headers}
      assert headers =~ "proxy-authorization: Basic #{Base.encode64("my_user:my@pąss")}\r\n"
    end

    test "gives the reason when TLS fails behind a proxy" do
      "http://" <> proxy_address = start_server(["HTTP/1.1 200 Connection established\r\n\r\n"])
      put_proxy_env(%{"HTTPS_PROXY" => "http://#{proxy_address}"})

      # The certificates in the TLS options would show up as binaries, in <<>>.
      assert_raise RuntimeError, ~r/registry\.test.+failed_connect.+tls: [^<]+\]\}$/, fn ->
        install!(@esbuild_dir, opts("https://registry.test", "my_package"))
      end
    end

    test "takes over from an install that was killed" do
      package = build_package("package/bin/esbuild", "my_binary")
      registry_url = start_server([build_response(200, package)])
      {:ok, _apps} = Application.ensure_all_started(:inets)
      {:ok, client_pid} = :inets.start(:httpc, profile: :hologram_esbuild)

      path = install!(@esbuild_dir, opts(registry_url, package))

      assert File.read!(path) == "my_binary"
      refute Process.alive?(client_pid)
      refute Process.whereis(:httpc_hologram_esbuild)
    end

    test "leaves the caller and the HTTP settings of the app alone" do
      package = build_package("package/bin/esbuild", "my_binary")
      registry_url = start_server([build_response(200, package)])
      {:ok, _apps} = Application.ensure_all_started(:inets)
      {:ok, opts_before} = :httpc.get_options(:all)
      {:links, links_before} = Process.info(self(), :links)

      install!(@esbuild_dir, opts(registry_url, package))

      assert :httpc.get_options(:all) == {:ok, opts_before}
      assert Process.info(self(), :links) == {:links, links_before}
    end

    test "installs the real binary for this machine" do
      path = install!(@esbuild_dir)

      assert path == bin_path(@esbuild_dir)
      assert System.cmd(path, ["--version"]) == {"#{version()}\n", 0}
    end

    test "installs the real binary on a machine without CA certificates" do
      original_path = Application.get_env(:public_key, :cacerts_path)

      on_exit(fn ->
        if original_path do
          Application.put_env(:public_key, :cacerts_path, original_path)
        else
          Application.delete_env(:public_key, :cacerts_path)
        end

        :public_key.cacerts_clear()
      end)

      Application.put_env(:public_key, :cacerts_path, Path.join(@esbuild_dir, "missing.pem"))
      :public_key.cacerts_clear()

      path = install!(@esbuild_dir)

      assert File.regular?(path)
    end
  end

  describe "proxy/2" do
    @host "registry.npmjs.org"

    test "no proxy" do
      assert proxy(@host, %{}) == nil
    end

    test "uppercase and lowercase variable" do
      expected = %{auth: nil, host: "proxy.local", port: 3128}

      assert proxy(@host, %{"HTTPS_PROXY" => "http://proxy.local:3128"}) == expected
      assert proxy(@host, %{"https_proxy" => "http://proxy.local:3128"}) == expected
    end

    test "an empty variable counts as not set" do
      assert proxy(@host, %{"HTTPS_PROXY" => ""}) == nil

      env = %{"HTTPS_PROXY" => "", "https_proxy" => "http://proxy.local:3128"}
      assert proxy(@host, env) == %{auth: nil, host: "proxy.local", port: 3128}
    end

    test "without a port" do
      env = %{"HTTPS_PROXY" => "http://proxy.local"}
      assert proxy(@host, env) == %{auth: nil, host: "proxy.local", port: 80}
    end

    test "without a scheme" do
      env = %{"HTTPS_PROXY" => "proxy.local:3128"}
      assert proxy(@host, env) == %{auth: nil, host: "proxy.local", port: 3128}
    end

    test "percent-encoded credentials" do
      env = %{"HTTPS_PROXY" => "http://my%3Auser:my%40pass%25@proxy.local:3128"}

      assert proxy(@host, env) == %{
               auth: {"my:user", "my@pass%"},
               host: "proxy.local",
               port: 3128
             }
    end

    test "user without a password" do
      env = %{"HTTPS_PROXY" => "http://my_user@proxy.local:3128"}
      assert proxy(@host, env) == %{auth: {"my_user", ""}, host: "proxy.local", port: 3128}
    end

    test "unsupported scheme" do
      expected_msg =
        "Hologram can't download esbuild: the HTTPS_PROXY environment variable gives a proxy " <>
          "with the socks5:// scheme, and only http:// proxies are supported"

      assert_error RuntimeError, expected_msg, fn ->
        proxy(@host, %{"HTTPS_PROXY" => "socks5://proxy.local:1080"})
      end
    end

    test "without a host" do
      expected_msg =
        "Hologram can't download esbuild: there is no host in the HTTPS_PROXY environment variable"

      assert_error RuntimeError, expected_msg, fn ->
        proxy(@host, %{"HTTPS_PROXY" => "http://"})
      end
    end

    test "host covered by the no proxy list" do
      for no_proxy <- [
            "*",
            "registry.npmjs.org",
            "npmjs.org",
            ".npmjs.org",
            "*.npmjs.org",
            "Registry.NPMJS.org",
            "localhost,npmjs.org",
            "localhost, npmjs.org",
            "localhost npmjs.org"
          ],
          name <- ["NO_PROXY", "no_proxy"] do
        env = %{"HTTPS_PROXY" => "http://proxy.local:3128", name => no_proxy}

        assert proxy(@host, env) == nil, "expected #{name}=#{no_proxy} to cover the host"
      end
    end

    test "host not covered by the no proxy list" do
      for no_proxy <- ["", ",", "localhost", "js.org", "other.npmjs.org", "npmjs.org.local"] do
        env = %{"HTTPS_PROXY" => "http://proxy.local:3128", "NO_PROXY" => no_proxy}

        assert %{host: "proxy.local"} = proxy(@host, env)
      end
    end

    test "an unsupported proxy isn't used for a host covered by the no proxy list" do
      env = %{"HTTPS_PROXY" => "socks5://proxy.local:1080", "NO_PROXY" => "npmjs.org"}
      assert proxy(@host, env) == nil
    end
  end

  describe "target/3" do
    test "Unix" do
      for {os_name, system_architecture, expected} <- [
            {:darwin, "aarch64-apple-darwin25.0.0", "darwin-arm64"},
            {:darwin, "arm64-apple-darwin25.0.0", "darwin-arm64"},
            {:darwin, "x86_64-apple-darwin25.0.0", "darwin-x64"},
            {:freebsd, "aarch64-portbld-freebsd14.0", "freebsd-arm64"},
            {:freebsd, "amd64-portbld-freebsd14.0", "freebsd-x64"},
            {:linux, "aarch64-unknown-linux-gnu", "linux-arm64"},
            {:linux, "arm-unknown-linux-gnueabihf", "linux-arm"},
            {:linux, "armv7l-unknown-linux-gnueabihf", "linux-arm"},
            {:linux, "loongarch64-unknown-linux-gnu", "linux-loong64"},
            {:linux, "mips64el-unknown-linux-gnuabi64", "linux-mips64el"},
            {:linux, "powerpc64le-unknown-linux-gnu", "linux-ppc64"},
            {:linux, "ppc64le-redhat-linux-gnu", "linux-ppc64"},
            {:linux, "riscv64-unknown-linux-gnu", "linux-riscv64"},
            {:linux, "s390x-ibm-linux-gnu", "linux-s390x"},
            {:linux, "x86_64-pc-linux-gnu", "linux-x64"},
            {:linux, "x86_64-pc-linux-musl", "linux-x64"},
            {:netbsd, "aarch64--netbsd", "netbsd-arm64"},
            {:netbsd, "x86_64--netbsd", "netbsd-x64"},
            {:openbsd, "aarch64-unknown-openbsd7.5", "openbsd-arm64"},
            {:openbsd, "amd64-unknown-openbsd7.5", "openbsd-x64"},
            {:sunos, "x86_64-pc-solaris2.11", "sunos-x64"}
          ] do
        assert target({:unix, os_name}, system_architecture, 8) == expected
        assert Map.has_key?(Release.checksums(), expected)
      end
    end

    test "Windows" do
      assert target({:win32, :nt}, "win32", 8) == "win32-x64"
      assert target({:win32, :nt}, "win32", 4) == "win32-ia32"

      assert Map.has_key?(Release.checksums(), "win32-x64")
      assert Map.has_key?(Release.checksums(), "win32-ia32")
    end

    test "Unix, 32-bit name of the architecture" do
      assert target({:unix, :linux}, "i686-pc-linux-gnu", 4) == "linux-ia32"
      assert target({:unix, :sunos}, "i386-pc-solaris2.11", 8) == "sunos-x64"

      assert Map.has_key?(Release.checksums(), "linux-ia32")
    end

    test "unsupported" do
      assert target({:unix, :linux}, "sparc64-unknown-linux-gnu", 8) == "linux-sparc64"
      refute Map.has_key?(Release.checksums(), "linux-sparc64")

      assert target({:unix, :linux}, "powerpc64-unknown-linux-gnu", 8) == "linux-powerpc64"
      refute Map.has_key?(Release.checksums(), "linux-powerpc64")
    end
  end

  test "version/0" do
    assert version() == Release.version()
  end
end
