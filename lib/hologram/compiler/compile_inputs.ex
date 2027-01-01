defmodule Hologram.Compiler.CompileInputs do
  @moduledoc """
  What a compile with nothing changed is decided by, recorded in the build dir when a compile
  finishes with every page built, so that the first compile in the next VM can tell that it has
  nothing to do (see `Mix.Tasks.Compile.Hologram`). It loads no module for that, except the entity
  types named by an Elixir-compiled module whose JS is built from its BEAM file: their server-only
  attributes are part of that module's digest. The struct types such a module names are recorded next
  to its digest, so that the digest is worked out again without searching the module's debug info for
  them. So are the MD5 of its BEAM file's content and the file's stamp, so that the file is read only
  when it may have changed.

  For the modules: the Elixir compile manifest of every loaded application that has one, digested.
  The Elixir compiler changes what an application's manifest holds whenever it compiles a module of
  it. When it compiles none, it can still write the manifest again, which the digest allows for (see
  `list_manifest_digests/1`). For the Erlang modules the call graph reaches, which no manifest
  tells about: the digest of each (see `Hologram.Compiler.CompiledErlang.digest/4`), as the compile
  built the graph from it. For the JavaScript a bundle inlines: every file and fingerprint pair
  the served bundles recorded for the files esbuild read (see `Hologram.Compiler.bundle/4`), so that
  a file two bundles read at different contents is recorded with both. For the applications whose
  versions the runtime bundle carries: the version of each, as the bundle has it, since a version can
  change with no module compiled. None while client stack traces are off. For the rest of
  what a bundle is built from: the bundle inputs that need no module (see
  `Hologram.Compiler.build_bundle_inputs/1`), the client config, the files in the static dir and the
  project's own applications, which tell whose exceptions and structs decide the reflection functions
  the Ecto schemas' chunks ship (see `Hologram.Reflection.list_own_apps/0`).
  """

  alias Hologram.Commons.FileUtils
  alias Hologram.Commons.SerializationUtils
  alias Hologram.Compiler
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Reflection

  # Bumped when the record's shape changes, the shape of its Erlang entries included: a dump of another
  # version is not loaded. The :hologram application's manifest, which the record holds, doesn't cover
  # an upgrade of Hologram: a VM still running the old code can compile after the new code was built,
  # and then records the new manifest with entries of the old shape.
  #
  # Also bumped when a dump that the app's boot reads gets a new key the server requires, like the
  # chunk registry's :build_digest. That same VM writes the dump without the key, and the next one
  # would skip the compile that adds it.
  @dump_version 6

  # The version of the manifests Elixir 1.20 writes (see manifest_content/1).
  @elixir_1_20_manifest_version 35

  @type t :: %{
          app_versions: keyword(term),
          bundle_inputs: map,
          client_config: String.t(),
          erlang_digests: %{module => CompiledErlang.entry()},
          js_inputs: [{String.t(), Compiler.js_input_fingerprint()}],
          manifests: [{atom, non_neg_integer}],
          own_apps: [atom],
          static_files: [String.t()]
        }

  @doc """
  Builds the record of the world now, without the JavaScript inputs, which the caller takes from the
  bundles it served, the application versions, which it takes from what the runtime bundle was built
  from, and the Erlang digests, which it takes from the call graph's Erlang info PLT (see
  `Hologram.Compiler.list_erlang_digests/1`). Takes the compile task's options: `:js_dir` for
  the bundle inputs, `:build_lib_dir` for the manifests, `:own_apps` for the project's own applications,
  when given, and `:static_dir` for the files.
  """
  @spec build(keyword) :: %{
          bundle_inputs: map,
          client_config: String.t(),
          manifests: [{atom, non_neg_integer}],
          own_apps: [atom],
          static_files: [String.t()]
        }
  def build(opts) do
    %{
      bundle_inputs: Compiler.build_bundle_inputs(opts),
      client_config: Compiler.client_config(),
      manifests: list_manifest_digests(opts[:build_lib_dir]),
      own_apps: Enum.sort(opts[:own_apps] || Reflection.list_own_apps()),
      static_files: list_static_files(opts[:static_dir])
    }
  end

  @doc """
  Writes the record to the given path, atomically. The parent directory must exist.
  """
  @spec dump(t, String.t()) :: :ok
  def dump(record, path) do
    data = SerializationUtils.serialize({@dump_version, record})
    FileUtils.write_atomically!(path, data)
  end

  @doc """
  Digests the Elixir compile manifest of every loaded application that has one in the given build
  lib dir, in application name order. Content rather than mtime: the compile task touches the
  umbrella apps' manifests after every run (see `Mix.Tasks.Compile.Hologram`).

  The digest is taken of the decoded manifest, because Elixir writes it in an order that depends on
  when the VM created the atoms, so when it writes a manifest again, only the bytes can change. The
  protocols and implementations that Elixir 1.20 lists at the end of a manifest don't count, they can
  change when no module is compiled. A file that can't be decoded is digested by its bytes.
  """
  @spec list_manifest_digests(String.t()) :: [{atom, non_neg_integer}]
  def list_manifest_digests(build_lib_dir) do
    for app <- Enum.sort(Reflection.list_loaded_otp_apps()),
        path = Path.join([build_lib_dir, Atom.to_string(app), ".mix", "compile.elixir"]),
        {:ok, content} <- [File.read(path)] do
      {app, digest_manifest(content)}
    end
  end

  @doc """
  Reads the record at the given path, or returns nil when there is none or it is of another version.
  """
  @spec load(String.t()) :: t | nil
  def load(path) do
    with {:ok, data} <- File.read(path),
         {@dump_version, record} <- SerializationUtils.deserialize(data, true) do
      record
    else
      _no_record -> nil
    end
  end

  @doc """
  Whether the world is as the given record says: the manifests, the bundle inputs, the client config,
  the project's own applications and the static files built again equal the recorded ones, every
  recorded JavaScript file and fingerprint pair still holds (see
  `Hologram.Compiler.js_inputs_changed?/2`), every recorded application has the same version, compared
  strictly, since 1 and 1.0 are different versions, and every recorded Erlang module has the same
  digest. A file recorded with two fingerprints, or as `:fresh`, always counts as changed.

  The new stamps of the Erlang modules' BEAM files (see `Hologram.Compiler.CompiledErlang.list_changed/2`)
  aren't saved in the record: this runs outside the compiler lock, so it could put back a record that
  another process's compile just removed. The files are read again until a compile finishes.
  """
  @spec unchanged?(t, keyword) :: boolean
  def unchanged?(record, opts) do
    %{app_versions: app_versions, erlang_digests: erlang_digests, js_inputs: js_inputs} = record
    rest = Map.drop(record, [:app_versions, :erlang_digests, :js_inputs])

    js_fingerprints =
      js_inputs
      |> Enum.map(fn {path, _fingerprint} -> path end)
      |> Enum.uniq()
      |> Compiler.fingerprint_js_inputs(nil)

    current_app_versions =
      app_versions
      |> Keyword.keys()
      |> Compiler.read_app_versions()

    rest == build(opts) and current_app_versions === app_versions and
      not Compiler.js_inputs_changed?(js_inputs, js_fingerprints) and
      match?(
        {[], _new_stamps},
        CompiledErlang.list_changed(erlang_digests, Path.join(opts[:js_dir], "erlang"))
      )
  end

  defp digest_manifest(binary) do
    binary
    |> SerializationUtils.deserialize(true)
    |> manifest_content()
    |> :erlang.phash2()
  rescue
    ArgumentError -> :erlang.phash2(binary)
  end

  defp list_static_files(static_dir) do
    case File.ls(static_dir) do
      {:ok, file_names} -> Enum.sort(file_names)
      {:error, _reason} -> []
    end
  end

  # What counts of a decoded manifest. The last field of an Elixir 1.20 one lists the protocols and
  # implementations of the application and of the path deps compiled since its last manifest, so it
  # changes on a run that compiles nothing. It's built from the module lists of the same manifests,
  # which are digested (see protocols_and_impls_from_modules/2 and stale_local_deps/5 in
  # Mix.Compilers.Elixir). A manifest of any other version counts whole, its last field can be another
  # one.
  defp manifest_content(manifest)
       when tuple_size(manifest) == 11 and elem(manifest, 0) == @elixir_1_20_manifest_version do
    Tuple.delete_at(manifest, 10)
  end

  defp manifest_content(manifest), do: manifest
end
