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
      <button $click="run_elixir_aliases"> Run elixir_aliases </button>
      <button $click="run_elixir_config"> Run elixir_config </button>
      <button $click="run_filename_join"> Run filename join </button>
      <button $click="run_filename_split"> Run filename split </button>
      <button $click="run_filelib"> Run filelib </button>
      <button $click="run_uri_string"> Run uri_string parts </button>
      <button $click="run_uri_string_ipv6"> Run uri_string IPv6 </button>
      <button $click="run_os_type"> Run os type </button>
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

  # Module.concat/1 and Module.safe_concat/1 call :elixir_aliases, which has no hand-written port.
  def action(:run_elixir_aliases, _params, component) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    result = {Module.concat([Foo, "Bar"]), Module.safe_concat([String, "Tokenizer"])}

    put_state(component, :result, result)
  end

  # Macro.classify_atom/1 calls :elixir_config.identifier_tokenizer/0, which has no hand-written port.
  def action(:run_elixir_config, _params, component) do
    put_state(component, :result, Macro.classify_atom(:foo))
  end

  def action(:run_filename_join, _params, component) do
    put_state(component, :result, filename_join_result())
  end

  def action(:run_filename_split, _params, component) do
    put_state(component, :result, filename_split_result())
  end

  def action(:run_filelib, _params, component) do
    put_state(component, :result, filelib_result())
  end

  def action(:run_uri_string, _params, component) do
    put_state(component, :result, uri_string_result())
  end

  def action(:run_uri_string_ipv6, _params, component) do
    put_state(component, :result, uri_string_ipv6_result())
  end

  def action(:run_os_type, _params, component) do
    put_state(component, :result, :os.type())
  end

  # The paths don't exist, so :file.read_link/1 gives the same error on the server as in the browser.
  def filelib_result do
    {
      :filelib.safe_relative_path("missing/../guides/intro.md", "/missing_dir"),
      :filelib.safe_relative_path("guides/../../intro.md", "/missing_dir")
    }
  end

  # A charlist joined with a binary is converted by :unicode.characters_to_binary/3.
  def filename_join_result do
    :filename.join(~c"/zażółć", "guides/intro.md")
  end

  def filename_split_result do
    :filename.split("/guides/zażółć//intro.md")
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

  def uri_string_ipv6_result do
    :uri_string.parse("http://[2001:db8::7]:8080/guides")
  end

  def uri_string_result do
    :uri_string.parse("https://user:pass@example.com:8443/guides/intro?page=2&sort=asc#top")
  end
end
