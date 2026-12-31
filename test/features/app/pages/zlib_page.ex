defmodule HologramFeatureTests.ZlibPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/zlib"

  layout HologramFeatureTests.Components.DefaultLayout

  state :compressed, :any
  state :gzipped, :any
  state :result, :any
  state :zipped, :any

  # The browser can't compress yet, so the server packs the data and sends it in the page's state.
  def init(_params, component, _server) do
    put_state(component,
      compressed: :zlib.compress(data()),
      gzipped: :zlib.gzip(data()),
      result: nil,
      zipped: :zlib.zip(data())
    )
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="unpack_intact"> Unpack intact </button>
      <button $click="unpack_damaged"> Unpack damaged </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:unpack_intact, _params, component) do
    %{compressed: compressed, gzipped: gzipped, zipped: zipped} = component.state

    unpacked = [:zlib.uncompress(compressed), :zlib.unzip(zipped), :zlib.gunzip(gzipped)]

    put_state(component, :result, Enum.map(unpacked, &(&1 === data())))
  end

  def action(:unpack_damaged, _params, component) do
    %{compressed: compressed, gzipped: gzipped, zipped: zipped} = component.state

    result = [
      error_reason(&:zlib.uncompress/1, cut(compressed)),
      error_reason(&:zlib.unzip/1, cut(zipped)),
      error_reason(&:zlib.gunzip/1, cut(gzipped))
    ]

    put_state(component, :result, result)
  end

  defp cut(binary), do: binary_part(binary, 0, byte_size(binary) - 1)

  defp data, do: Enum.map_join(1..500, " ", &"zażółć #{&1}")

  defp error_reason(fun, data) do
    fun.(data)
  rescue
    error in ErlangError -> error.original
  end
end
