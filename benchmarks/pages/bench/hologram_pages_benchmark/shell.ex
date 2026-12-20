defmodule HologramPagesBenchmark.Shell do
  @moduledoc false

  # Runs the commands that export, build and serve the two sides, each in a folder of its own.
  #
  # Each command runs under a small Perl keeper, which starts it as the leader of a new process
  # group, with no input and its output appended to a log, and waits on its own stdin, the port's
  # pipe. When the port closes, or the driver's VM goes down, even killed, the pipe ends and the
  # keeper stops the whole group: TERM, then KILL after 10 seconds. So no build or server outlives
  # the run, nor a child in its group. A child that makes a group of its own, like a port of the
  # server's VM, gets no signal, but loses the pipe to its parent when that one exits. When the
  # command exits by itself, the keeper exits with its status, or 128 plus the signal that ended it.
  #
  # Each side's app builds with the Elixir and OTP its own .tool-versions names (the website pins
  # its own), so its commands must reach the version manager's shims. asdf, which runs the driver,
  # puts the driver's own Erlang and Elixir install folders ahead of the shims on PATH and pins
  # their versions in the environment, so those are taken out of what the commands get. So are the
  # versions set by hand for the driver's shell, which asdf takes over .tool-versions. Without asdf
  # nothing is taken out, since the driver's own install may be the only one on PATH.

  @asdf_pins [
    "ASDF_ELIXIR_VERSION",
    "ASDF_ERLANG_VERSION",
    "ASDF_INSTALL_PATH",
    "ASDF_INSTALL_TYPE",
    "ASDF_INSTALL_VERSION",
    "ASDF_NODEJS_VERSION",
    "MIX_ARCHIVES",
    "MIX_HOME"
  ]

  # Set in the driver's shell, these would have every command read and write the same folders or
  # project file, so side b would build over side a's output.
  @mix_paths ["MIX_BUILD_PATH", "MIX_BUILD_ROOT", "MIX_DEPS_PATH", "MIX_EXS"]

  # SIGCHLD is blocked until the handler is set, so a command that exits at once isn't missed, and
  # unblocked in the child before its exec, which keeps the mask. await_keepers!/0 finds keepers by
  # the first line.
  @keeper """
  # hologram_pages_keeper
  use POSIX qw(:sys_wait_h :signal_h);
  my ($log, @command) = @ARGV;
  my $chld = POSIX::SigSet->new(SIGCHLD);
  sigprocmask(SIG_BLOCK, $chld);
  my $pid = fork() // die "fork: $!";
  if ($pid == 0) {
    sigprocmask(SIG_UNBLOCK, $chld);
    setpgrp(0, 0);
    open(STDIN, "<", "/dev/null");
    open(STDOUT, ">>", $log) or die "$log: $!";
    open(STDERR, ">&", \\*STDOUT);
    exec(@command) or exit(127);
  }
  setpgrp($pid, $pid);
  $SIG{CHLD} = sub {
    if (waitpid($pid, WNOHANG) == $pid) {
      my $status = $?;
      kill("KILL", -$pid);
      exit(WIFEXITED($status) ? WEXITSTATUS($status) : 128 + WTERMSIG($status));
    }
  };
  sigprocmask(SIG_UNBLOCK, $chld);
  while (1) {
    my $read = sysread(STDIN, my $buffer, 4096);
    last if defined($read) && $read == 0;
    last if !defined($read) && !$!{EINTR};
  }
  $SIG{CHLD} = "DEFAULT";
  kill("TERM", -$pid);
  for (1 .. 100) {
    waitpid($pid, WNOHANG);
    last unless kill(0, -$pid);
    select(undef, undef, undef, 0.1);
  }
  kill("KILL", -$pid);
  waitpid($pid, 0);
  """

  # How long await_keepers!/0 waits, past the keeper's own 10 seconds for its command.
  @keepers_timeout_ms 15_000

  @doc """
  Waits until no keeper runs on this machine and returns :ok. Called by a run that holds the lock
  and has started nothing yet, so any keeper belongs to a run that was killed and is still stopping
  what that run started. Raises when one is still there after 15 seconds.
  """
  @spec await_keepers! :: :ok
  def await_keepers! do
    await_keepers!(System.monotonic_time(:millisecond) + @keepers_timeout_ms)
  end

  @doc """
  Returns the environment changes every command gets, followed by the given ones: HOLOGRAM_ENV
  and Mix's own path variables unset and, when asdf runs the driver, PATH without the driver's own
  Erlang and Elixir install folders and asdf's version pins unset.
  """
  @spec env([{String.t(), String.t()}]) :: [{String.t(), String.t() | nil}]
  def env(extra \\ []) do
    pins = if asdf?(), do: @asdf_pins, else: []
    unset = Enum.map(["HOLOGRAM_ENV" | @mix_paths] ++ pins, &{&1, nil})

    # Hologram takes HOLOGRAM_ENV over MIX_ENV, so one set in the driver's shell would have the
    # sides built and served in another environment than prod.
    [{"PATH", path()} | unset] ++ extra
  end

  @doc """
  Returns the full path of the given command, found on the PATH the commands get, so the version
  manager's shim rather than the driver's own install. Raises when there's none.
  """
  @spec executable!(String.t()) :: String.t()
  def executable!(name) do
    charlist_path = String.to_charlist(path())
    charlist_name = String.to_charlist(name)

    case :os.find_executable(charlist_name, charlist_path) do
      false -> raise "#{name} isn't on PATH"
      found -> List.to_string(found)
    end
  end

  @doc """
  Starts the command in the given folder under the keeper, with the environment from env/1 and the
  given additions, appending its output to the log. Returns the port, which sends its owner the
  command's exit status when it exits. Closing the port stops the command and what it started.
  """
  @spec open!(String.t(), [String.t()], String.t(), String.t(), [{String.t(), String.t()}]) ::
          port
  def open!(command, args, dir, log, extra_env \\ []) do
    log_dir = Path.dirname(log)
    File.mkdir_p!(log_dir)
    File.write!(log, "\n$ #{Enum.join([command | args], " ")}\n", [:append])

    port_env =
      extra_env
      |> env()
      |> Enum.map(fn
        {key, nil} -> {String.to_charlist(key), false}
        {key, value} -> {String.to_charlist(key), String.to_charlist(value)}
      end)

    # Named without its folder, whose spaces would hide the keeper from await_keepers!/0.
    Port.open({:spawn_executable, executable!("perl")}, [
      :binary,
      :exit_status,
      arg0: "perl",
      args: ["-e", @keeper, log, executable!(command) | args],
      cd: dir,
      env: port_env
    ])
  end

  @doc """
  Runs the command as open!/5 does and returns :ok once it has exited. Raises with the log's end
  when it fails.
  """
  @spec run!(String.t(), [String.t()], String.t(), String.t(), [{String.t(), String.t()}]) :: :ok
  def run!(command, args, dir, log, extra_env \\ []) do
    port = open!(command, args, dir, log, extra_env)

    receive do
      {^port, {:exit_status, 0}} ->
        :ok

      {^port, {:exit_status, status}} ->
        raise "#{command} #{Enum.join(args, " ")} failed in #{dir} with status #{status}, " <>
                "the end of #{log}:\n\n#{tail(log)}"
    end
  end

  @doc """
  Returns the last lines of the given file, or a note when it's missing.
  """
  @spec tail(String.t(), pos_integer) :: String.t()
  def tail(path, count \\ 40) do
    if File.exists?(path) do
      path
      |> File.read!()
      |> String.split("\n")
      |> Enum.take(-count)
      |> Enum.join("\n")
    else
      "(no #{path})"
    end
  end

  # Matched from the start of the command line, so a process that only mentions the keeper, like an
  # editor or a search, doesn't count.
  defp await_keepers!(deadline) do
    case System.cmd("pgrep", ["-f", "^[^ ]*perl -e # hologram_pages_keeper"]) do
      {_output, 1} ->
        :ok

      {output, 0} ->
        if System.monotonic_time(:millisecond) > deadline do
          pids =
            output
            |> String.trim()
            |> String.replace("\n", ", ")

          raise "an earlier run's processes are still running, stop them by hand: #{pids}"
        end

        Process.sleep(100)
        await_keepers!(deadline)

      {_output, status} ->
        raise "looking for an earlier run's processes failed: pgrep exited with #{status}"
    end
  end

  defp path do
    own = if asdf?(), do: [List.to_string(:code.root_dir()) | asdf_install_dirs()], else: []

    "PATH"
    |> System.get_env("")
    |> String.split(":")
    |> Enum.reject(fn entry -> Enum.any?(own, &in_folder?(entry, &1)) end)
    |> Enum.join(":")
  end

  defp in_folder?(path, folder), do: path == folder or String.starts_with?(path, folder <> "/")

  # asdf sets the install path for what it runs. The data folder is set too when it isn't ~/.asdf.
  defp asdf? do
    Enum.any?(["ASDF_DATA_DIR", "ASDF_INSTALL_PATH"], &System.get_env/1)
  end

  defp asdf_install_dirs do
    data_dir = System.get_env("ASDF_DATA_DIR") || Path.expand("~/.asdf")

    [Path.join(data_dir, "installs"), Path.join(data_dir, "plugins")]
  end
end
