defmodule HologramFeatureTests.CodeLoading.Page1 do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  alias Hologram.UI.Link
  alias HologramFeatureTests.CodeLoading.Page2
  alias HologramFeatureTests.CodeLoadingFixture

  route "/code-loading/1"

  layout HologramFeatureTests.Components.DefaultLayout

  state :beam, :any
  state :gzipped_beam, :any
  state :result, :any

  def init(_params, component, _server) do
    beam = compile_replacement()

    put_state(component, beam: beam, gzipped_beam: :zlib.gzip(beam), result: nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="read_loaded_modules"> Read loaded modules </button>
      <button $click="delete_page_module"> Delete page module </button>
      <button $click="load_beam_file"> Load BEAM file </button>
      <button $click="load_damaged_file"> Load damaged file </button>
      <button $click="load_gzipped_file"> Load gzipped file </button>
      <button $click="delete_replacement"> Delete replacement </button>
    </p>
    <p>
      <Link to={Page2}>Page 2 link</Link>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:delete_page_module, _params, component) do
    result =
      {:code.delete(CodeLoadingFixture), :erlang.delete_module(CodeLoadingFixture),
       :erlang.check_old_code(CodeLoadingFixture), :erlang.module_loaded(CodeLoadingFixture),
       CodeLoadingFixture.version()}

    put_state(component, :result, result)
  end

  def action(:delete_replacement, _params, component) do
    result =
      {:code.delete(CodeLoadingFixture), CodeLoadingFixture.version(),
       :code.is_loaded(CodeLoadingFixture), :erlang.check_old_code(CodeLoadingFixture),
       :code.purge(CodeLoadingFixture), :erlang.check_old_code(CodeLoadingFixture)}

    put_state(component, :result, result)
  end

  def action(:load_beam_file, _params, component) do
    put_state(component, :result, load(component.state.beam))
  end

  def action(:load_damaged_file, _params, component) do
    put_state(component, :result, load("damaged"))
  end

  def action(:load_gzipped_file, _params, component) do
    put_state(component, :result, load(component.state.gzipped_beam))
  end

  def action(:read_loaded_modules, _params, component) do
    modules = [CodeLoadingFixture, :erlang, :missing_module]
    result = Enum.map(modules, &{:erlang.module_loaded(&1), :code.is_loaded(&1)})

    put_state(component, :result, result)
  end

  # Returns the BEAM file of another version of the fixture, without loading it.
  def compile_replacement do
    forms =
      Enum.map(
        [
          ~c"-module('#{CodeLoadingFixture}').",
          ~c"-export([version/0]).",
          ~c"version() -> 2."
        ],
        &parse_form/1
      )

    {:ok, CodeLoadingFixture, beam} = :compile.forms(forms)

    beam
  end

  defp load(beam) do
    {:code.load_binary(CodeLoadingFixture, ~c"replacement.beam", beam),
     CodeLoadingFixture.version(), :code.is_loaded(CodeLoadingFixture),
     :erlang.check_old_code(CodeLoadingFixture)}
  end

  defp parse_form(source) do
    {:ok, tokens, _end_location} = :erl_scan.string(source)
    {:ok, form} = :erl_parse.parse_form(tokens)

    form
  end
end
