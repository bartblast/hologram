defmodule HologramFeatureTests.CompiledErlangPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/compiled-erlang"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="run_app_module"> Run app module </button>
      <button $click="run_otp_module"> Run OTP module </button>
      <button $click="run_unicode"> Run Unicode </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:run_app_module, _params, component) do
    put_state(component, :result, :compiled_fixture.run([1, 2, 3]))
  end

  # :queue has no hand-written JavaScript port, so its functions are compiled.
  def action(:run_otp_module, _params, component) do
    queue = :queue.in(3, :queue.in(2, :queue.in(1, :queue.new())))

    put_state(component, :result, :queue.to_list(queue))
  end

  def action(:run_unicode, _params, component) do
    put_state(component, :result, unicode_result())
  end

  # String, :string and :unicode_util functions that reach the Unicode
  # lookups of :unicode_util, which compile from bytecode to table searches.
  def unicode_result do
    # ZWJ family emoji with skin tones
    family = "\u{1F468}\u{1F3FD}\u{200D}\u{1F469}\u{1F3FD}\u{200D}\u{1F467}\u{1F3FD}"

    # Devanagari conjunct (KA, VIRAMA, SSA) with a vowel sign
    conjunct = "\u{0915}\u{094D}\u{0937}\u{093F}"

    {
      String.length(family),
      String.graphemes(family),
      String.length(conjunct),
      String.graphemes(conjunct),
      :unicode_util.lookup(0xE9),
      :string.titlecase("\u{01C6}emo"),
      :unicode_util.nfc([?e, 0x301]),
      :unicode_util.nfc([0x1100, 0x1161, 0x11A8])
    }
  end
end
