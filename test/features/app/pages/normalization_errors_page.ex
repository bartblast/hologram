defmodule HologramFeatureTests.NormalizationErrorsPage do
  use Hologram.Page

  route "/normalization-errors"

  layout HologramFeatureTests.Components.DefaultLayout

  state :bad_last, :any
  state :bad_middle, :any
  state :result, :string

  # The chardata lives in the state, so the compiler can't fold the calls.
  def init(_params, component, _server) do
    put_state(component,
      bad_last: ["a", <<98, 255>>],
      bad_middle: ["a", <<255>>, "b"],
      result: nil
    )
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="nfc_list_bad_middle"> NFC list, bad middle </button>
      <button $click="nfc_list_bad_last"> NFC list, bad last </button>
      <button $click="nfc_binary"> NFC binary </button>
      <button $click="nfd_binary"> NFD binary </button>
      <button $click="nfkc_binary"> NFKC binary </button>
      <button $click="nfkd_binary"> NFKD binary </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  def action(:nfc_binary, _params, component) do
    put_result(component, :unicode.characters_to_nfc_binary(component.state.bad_middle))
  end

  def action(:nfc_list_bad_last, _params, component) do
    put_result(component, :unicode.characters_to_nfc_list(component.state.bad_last))
  end

  def action(:nfc_list_bad_middle, _params, component) do
    put_result(component, :unicode.characters_to_nfc_list(component.state.bad_middle))
  end

  def action(:nfd_binary, _params, component) do
    put_result(component, :unicode.characters_to_nfd_binary(component.state.bad_middle))
  end

  def action(:nfkc_binary, _params, component) do
    put_result(component, :unicode.characters_to_nfkc_binary(component.state.bad_middle))
  end

  def action(:nfkd_binary, _params, component) do
    put_result(component, :unicode.characters_to_nfkd_binary(component.state.bad_middle))
  end

  defp put_result(component, result) do
    put_state(component, :result, inspect(result))
  end
end
