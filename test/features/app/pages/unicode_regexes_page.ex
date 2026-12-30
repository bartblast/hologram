defmodule HologramFeatureTests.UnicodeRegexesPage do
  # This page has only fixed regexes. A page that compiles regexes from strings loads the Unicode data
  # of every property, so it can't show that the data of a property the fixed regexes need is missing.

  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/unicode-regexes"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any, default: nil

  def template do
    ~HOLO"""
    <p>
      <button $click="ascii_option"> ASCII option </button>
      <button $click="posix_classes"> POSIX classes </button>
      <button $click="shorthand"> Shorthand </button>
      <button $click="word_boundary"> Word boundary </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:ascii_option, _params, component) do
    regex = ~r/^(?a)\w+$/u

    put_state(component, :result, {Regex.run(regex, "cafe"), Regex.run(regex, "café")})
  end

  # Each class takes one character, and none of the characters is ASCII. The blank and xdigit classes
  # are left out, since they need no Unicode data, and the ascii one, which has only ASCII characters.
  def action(:posix_classes, _params, component) do
    regex =
      ~r/^[[:alnum:]][[:alpha:]][[:cntrl:]][[:digit:]][[:graph:]][[:lower:]][[:print:]][[:punct:]][[:space:]][[:upper:]][[:word:]]$/u

    subject = "²ł\u0085٣€é→¿\u2003Éж"

    put_state(component, :result, Regex.run(regex, subject, return: :index))
  end

  def action(:shorthand, _params, component) do
    put_state(component, :result, Regex.run(~r/^\w+$/u, "café"))
  end

  def action(:word_boundary, _params, component) do
    put_state(component, :result, Regex.run(~r/\bé/u, "aé é", return: :index))
  end
end
