defmodule Hologram.Compiler.Esbuild do
  @moduledoc """
  Installs the esbuild binary that bundles the JavaScript. It comes from the npm registry, from the
  package esbuild publishes for each platform, so neither Node.js nor npm is needed.

  The version and the checksums of the packages are pinned in `Hologram.Compiler.Esbuild.Release`.
  To pin another version, run `elixir scripts/esbuild/update.exs [version]`.
  """

  alias Hologram.Commons.CryptographicUtils
  alias Hologram.Commons.IntegerUtils
  alias Hologram.Commons.Types, as: T
  alias Hologram.Compiler.Esbuild.Release

  # These modules belong to OTP applications that aren't in extra_applications, because a release
  # would include and start them, and only a compile that downloads esbuild needs them
  # (see start_http_apps/0).
  @compile {:no_warn_undefined, [:httpc, :inets, :public_key]}

  # An IPv6 route that leads nowhere is given up on after this time, and IPv4 is tried.
  @connect_timeout_ms 10_000

  @httpc_profile :hologram_esbuild

  # The retries and the timeout are the defaults of npm.
  @max_retries 2
  @request_timeout_ms 300_000

  @registry_url "https://registry.npmjs.org"

  @retry_delay_ms 1_000

  @type proxy :: %{
          auth: {String.t(), String.t()} | nil,
          host: String.t(),
          port: :inet.port_number()
        }

  @doc """
  Returns the path of the esbuild binary for this machine under the given esbuild dir. The version
  and the target are in the path, so the binary of another version or machine is never taken for it.
  """
  @spec bin_path(T.file_path()) :: T.file_path()
  def bin_path(esbuild_dir) do
    bin_path(esbuild_dir, current_target())
  end

  @doc """
  Downloads the esbuild binary for this machine to the given esbuild dir, unless it's already there,
  and returns its path. The dirs are created as needed. Raises when the binary can't be installed.

  Two installs must not run at once, neither to the same dir nor in the same VM, where they would
  share the HTTP client. The compile task runs this under the compiler lock.

  ## Options

    * `:checksums` - the Base64 SHA-512 checksums of the packages by target
      (default: the pinned ones)

    * `:registry_url` - the URL of the npm registry (default: `#{inspect(@registry_url)}`)

    * `:request_timeout_ms` - the time a download can take, it isn't tried again after that
      (default: `#{@request_timeout_ms}`)

    * `:retry_delay_ms` - the time to wait before a failed download is tried again
      (default: `#{@retry_delay_ms}`)

    * `:target` - the platform to install the binary for, like `"linux-x64"`
      (default: the one of this machine)

  """
  @spec install!(T.file_path(), keyword) :: T.file_path()
  def install!(esbuild_dir, opts \\ []) do
    target = Keyword.get_lazy(opts, :target, &current_target/0)
    bin_path = bin_path(esbuild_dir, target)

    if !File.regular?(bin_path) do
      checksum =
        opts
        |> Keyword.get_lazy(:checksums, &Release.checksums/0)
        |> fetch_checksum!(target)

      url = package_url(opts[:registry_url] || @registry_url, target)

      url
      |> download!(opts)
      |> verify_checksum!(checksum, url)
      |> extract_binary!(target, url)
      |> write_binary!(bin_path)
    end

    bin_path
  end

  @doc """
  Returns the HTTP proxy that the given environment variables set for HTTPS requests to the given
  host, or nil if there is none. `HTTPS_PROXY` gives the proxy and `NO_PROXY` the hosts that are
  reached without it, both also in lowercase. Raises when the proxy can't be used.

  ## Examples

      iex> proxy("registry.npmjs.org", %{"HTTPS_PROXY" => "http://user:pass@proxy.local:3128"})
      %{auth: {"user", "pass"}, host: "proxy.local", port: 3128}

      iex> proxy("registry.npmjs.org", %{})
      nil
  """
  @spec proxy(String.t(), %{String.t() => String.t()}) :: proxy | nil
  def proxy(host, env) do
    proxy_url = get_env(env, "HTTPS_PROXY")

    if proxy_url && !no_proxy?(host, get_env(env, "NO_PROXY")) do
      parse_proxy_url!(proxy_url)
    end
  end

  @doc """
  Returns the target of a machine, which is what esbuild calls its platform, from its OS type,
  system architecture and word size in bytes, as the VM reports them. An OS or an architecture that
  esbuild has no name for stays as it is.

  ## Examples

      iex> target({:unix, :darwin}, "aarch64-apple-darwin25.0.0", 8)
      "darwin-arm64"

      iex> target({:win32, :nt}, "win32", 8)
      "win32-x64"
  """
  @spec target({atom, atom}, String.t(), pos_integer) :: String.t()
  def target(os_type, system_architecture, word_size)

  # The architecture is "win32" on every Windows machine. The x64 binary runs on ARM too.
  def target({:win32, _os_name}, _system_architecture, 8), do: "win32-x64"

  def target({:win32, _os_name}, _system_architecture, _word_size), do: "win32-ia32"

  def target({:unix, os_name}, system_architecture, word_size) do
    cpu =
      system_architecture
      |> String.split("-")
      |> hd()

    "#{os_name}-#{normalize_cpu(cpu, word_size)}"
  end

  @doc """
  Returns the version of esbuild that is installed.
  """
  @spec version() :: String.t()
  def version, do: Release.version()

  # Keeps httpc from sending a request again by itself after a 503 with a Retry-After header, however
  # long the server tells it to wait. An older inets doesn't have the option and would log a notice.
  defp autoretry_opts do
    inets_version =
      :inets
      |> Application.spec(:vsn)
      |> to_string()
      |> String.split(".")
      |> Enum.map(&IntegerUtils.parse!/1)

    if inets_version >= [9, 6], do: [autoretry: 0], else: []
  end

  defp bin_file_name("win32-" <> _cpu), do: "esbuild.exe"

  defp bin_file_name(_target), do: "esbuild"

  defp bin_path(esbuild_dir, target) do
    Path.join([esbuild_dir, version(), target, bin_file_name(target)])
  end

  # The path of the binary in the package.
  defp binary_entry("win32-" <> _cpu), do: ~c"package/esbuild.exe"

  defp binary_entry(_target), do: ~c"package/bin/esbuild"

  defp client_opts(nil), do: [ipfamily: :inet6fb4]

  defp client_opts(proxy) do
    [https_proxy: {{String.to_charlist(proxy.host), proxy.port}, []}, ipfamily: :inet6fb4]
  end

  defp current_target do
    system_architecture = to_string(:erlang.system_info(:system_architecture))
    target(:os.type(), system_architecture, :erlang.system_info(:wordsize))
  end

  defp download!(url, opts) do
    request_timeout_ms = opts[:request_timeout_ms] || @request_timeout_ms
    retry_delay_ms = opts[:retry_delay_ms] || @retry_delay_ms

    %URI{host: host} = URI.parse(url)
    env = System.get_env()
    proxy = proxy(host, env)
    client_opts = client_opts(proxy)

    start_http_apps()
    http_opts = http_opts(proxy, request_timeout_ms)

    # A client of its own, so that the settings of the one the app uses aren't touched. It's not a
    # stand-alone one, because such a client never follows a redirect or sends a request again after
    # a 503 with a Retry-After header, and the answer never comes. An install that was killed can
    # have left the client running.
    :inets.stop(:httpc, @httpc_profile)
    {:ok, _pid} = :inets.start(:httpc, profile: @httpc_profile)

    try do
      :ok = :httpc.set_options(client_opts, @httpc_profile)
      request!(url, http_opts, retry_delay_ms, @max_retries)
    after
      :inets.stop(:httpc, @httpc_profile)
    end
  end

  # The checksum of the package is verified before, so it isn't an archive made to fill the memory.
  # sobelow_skip ["DOS.Tar"]
  defp extract_binary!(package, target, url) do
    entry = binary_entry(target)

    case :erl_tar.extract({:binary, package}, [:compressed, :memory, files: [entry]]) do
      {:ok, [{^entry, binary}]} ->
        binary

      {:ok, []} ->
        raise_install_error!(url, "there is no #{entry} in the package")

      {:error, reason} ->
        raise_install_error!(url, "the package can't be unpacked: #{inspect(reason)}")
    end
  end

  defp fetch_checksum!(checksums, target) do
    case checksums do
      %{^target => checksum} ->
        checksum

      _no_checksum ->
        raise "Hologram can't install esbuild on this machine: there is no esbuild binary for #{target}"
    end
  end

  # The socket and TLS options are left out: the TLS ones hold every CA certificate, so the reason
  # would be cut off behind them.
  defp format_request_error({:failed_connect, details}) do
    details
    |> Enum.map(fn
      {protocol, _opts, reason} -> {protocol, reason}
      detail -> detail
    end)
    |> then(&inspect({:failed_connect, &1}))
  end

  defp format_request_error(reason), do: inspect(reason)

  # An environment variable set to an empty string counts as not set.
  defp get_env(env, name) do
    Enum.find_value([name, String.downcase(name)], fn key ->
      value = String.trim(env[key] || "")
      if value != "", do: value
    end)
  end

  defp http_opts(proxy, request_timeout_ms) do
    opts = [connect_timeout: @connect_timeout_ms, ssl: ssl_opts(), timeout: request_timeout_ms]

    opts ++ autoretry_opts() ++ proxy_auth_opts(proxy)
  end

  defp no_proxy?(_host, nil), do: false

  defp no_proxy?(host, no_proxy) do
    no_proxy
    |> String.downcase()
    |> String.split([",", " "], trim: true)
    |> Enum.any?(fn
      "*" ->
        true

      entry ->
        domain =
          entry
          |> String.trim_leading("*")
          |> String.trim_leading(".")

        host == domain or String.ends_with?(host, "." <> domain)
    end)
  end

  # Based on the CPU names in the GNU target triplets.
  defp normalize_cpu("aarch64", _word_size), do: "arm64"

  defp normalize_cpu("amd64", _word_size), do: "x64"

  defp normalize_cpu("arm64", _word_size), do: "arm64"

  defp normalize_cpu("arm" <> _version, _word_size), do: "arm"

  # Solaris can name a 64-bit machine this way too.
  defp normalize_cpu(<<"i", _generation, "86">>, 8), do: "x64"

  defp normalize_cpu(<<"i", _generation, "86">>, _word_size), do: "ia32"

  defp normalize_cpu("loongarch64", _word_size), do: "loong64"

  defp normalize_cpu("powerpc64le", _word_size), do: "ppc64"

  defp normalize_cpu("ppc64le", _word_size), do: "ppc64"

  defp normalize_cpu("x86_64", _word_size), do: "x64"

  defp normalize_cpu(cpu, _word_size), do: cpu

  defp package_url(registry_url, target) do
    "#{registry_url}/@esbuild/#{target}/-/#{target}-#{version()}.tgz"
  end

  defp parse_proxy_auth(nil), do: nil

  defp parse_proxy_auth(userinfo) do
    case String.split(userinfo, ":", parts: 2) do
      [user, password] -> {URI.decode(user), URI.decode(password)}
      [user] -> {URI.decode(user), ""}
    end
  end

  # The URL can hold a password, so the errors don't show it.
  defp parse_proxy_url!(proxy_url) do
    # A proxy is often given without a scheme, as host:port.
    proxy_url_with_scheme =
      if String.contains?(proxy_url, "://"), do: proxy_url, else: "http://" <> proxy_url

    case URI.parse(proxy_url_with_scheme) do
      %URI{scheme: "http", host: host, port: port, userinfo: userinfo}
      when host not in [nil, ""] ->
        %{auth: parse_proxy_auth(userinfo), host: host, port: port}

      %URI{scheme: "http"} ->
        raise "Hologram can't download esbuild: there is no host in the HTTPS_PROXY environment variable"

      %URI{scheme: scheme} ->
        raise "Hologram can't download esbuild: the HTTPS_PROXY environment variable gives " <>
                "a proxy with the #{scheme}:// scheme, and only http:// proxies are supported"
    end
  end

  # Bytes and not code points, because httpc encodes them in Base64.
  defp proxy_auth_opts(%{auth: {user, password}}) do
    [proxy_auth: {:binary.bin_to_list(user), :binary.bin_to_list(password)}]
  end

  defp proxy_auth_opts(_no_auth), do: []

  @spec raise_install_error!(String.t(), String.t()) :: no_return
  defp raise_install_error!(url, reason) do
    raise "Hologram can't install esbuild from #{url}: #{reason}"
  end

  # httpc's own timeout ends the connection, but it doesn't count the time httpc waits before it
  # sends a request again after a 503 with a Retry-After header, so the whole request has a limit too.
  # It runs in a task, so that an answer that comes after the limit goes with the process.
  defp request(url, http_opts) do
    # The connection is used once, so it needn't outlive the client.
    request = {String.to_charlist(url), [{~c"connection", ~c"close"}]}

    task =
      Task.async(fn ->
        :httpc.request(:get, request, http_opts, [body_format: :binary], @httpc_profile)
      end)

    case Task.yield(task, http_opts[:timeout]) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      {:exit, reason} -> {:error, reason}
      nil -> {:error, :timeout}
    end
  end

  defp request!(url, http_opts, retry_delay_ms, retries_left) do
    case request(url, http_opts) do
      {:ok, {{_http_version, 200, _phrase}, _headers, body}} ->
        body

      {:ok, {{_http_version, status, _phrase}, _headers, _body}}
      when status < 500 or retries_left == 0 ->
        raise_install_error!(url, "the server answered with status #{status}")

      # A download that took too long once would most likely take too long again.
      {:error, reason} when reason == :timeout or retries_left == 0 ->
        raise_install_error!(url, format_request_error(reason))

      _connection_or_server_error ->
        Process.sleep(retry_delay_ms)
        request!(url, http_opts, retry_delay_ms, retries_left - 1)
    end
  end

  # A slim Docker image can have no CA certificates. The server isn't verified then, which is safe,
  # because the pinned checksum decides whether the package is used.
  defp ssl_opts do
    :httpc.ssl_verify_host_options(true)
  rescue
    _no_ca_certs_error -> [verify: :verify_none]
  end

  # Mix takes the OTP applications that a project doesn't list off the code path, so they have to be
  # put back on it first.
  defp start_http_apps do
    Enum.each([:inets, :ssl], &Mix.ensure_application!/1)
    {:ok, _apps} = Application.ensure_all_started([:inets, :ssl])
  end

  defp verify_checksum!(package, checksum, url) do
    actual_checksum =
      package
      |> CryptographicUtils.digest(:sha512, :binary)
      |> Base.encode64()

    if actual_checksum != checksum do
      raise_install_error!(
        url,
        "the SHA-512 checksum of the package is #{actual_checksum} instead of #{checksum}"
      )
    end

    package
  end

  # An install cut short must not leave part of a binary at the path, so the binary is renamed into
  # place when it's complete.
  defp write_binary!(binary, bin_path) do
    tmp_path = bin_path <> ".tmp"

    bin_path
    |> Path.dirname()
    |> File.mkdir_p!()

    try do
      File.write!(tmp_path, binary)
      File.chmod!(tmp_path, 0o755)
      File.rename!(tmp_path, bin_path)
    after
      File.rm(tmp_path)
    end
  end
end
