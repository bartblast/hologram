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
      <button $click="pack"> Pack </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:pack, _params, component) do
    packed = %{
      compressed: :zlib.compress(data()),
      gzipped: :zlib.gzip(data()),
      zipped: :zlib.zip(data())
    }

    component
    |> put_state(:result, %{browser: unpack_and_compare(packed)})
    |> put_command(:unpack_on_server, packed)
  end

  def action(:show_server_result, params, component) do
    put_state(component, [:result, :server], params.result)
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

  def action(:unpack_intact, _params, component) do
    put_state(component, :result, unpack_and_compare(component.state))
  end

  def command(:unpack_on_server, params, server) do
    put_action(server, :show_server_result, result: unpack_and_compare(params))
  end

  defp cut(binary), do: binary_part(binary, 0, byte_size(binary) - 1)

  defp data, do: Enum.map_join(1..500, " ", &"zażółć #{&1}")

  defp error_reason(fun, data) do
    fun.(data)
  rescue
    error in ErlangError -> error.original
  end

  defp unpack_and_compare(%{compressed: compressed, gzipped: gzipped, zipped: zipped}) do
    unpacked = [:zlib.uncompress(compressed), :zlib.unzip(zipped), :zlib.gunzip(gzipped)]

    Enum.map(unpacked, &(&1 === data()))
  end
end
