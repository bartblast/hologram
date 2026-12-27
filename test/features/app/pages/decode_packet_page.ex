defmodule HologramFeatureTests.DecodePacketPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Hologram.Commons.TestUtils, only: [wrap_term: 1]
  import Kernel, except: [inspect: 1]

  route "/decode-packet"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="read_http_request"> Read HTTP request </button>
      <button $click="split_length_prefixed_packets"> Split length-prefixed packets </button>
      <button $click="unknown_packet_type"> Unknown packet type </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:read_http_request, _params, component) do
    data =
      wrap_term("GET /users?page=2 HTTP/1.1\r\nhost: hologram.page\r\nX-My-Id: 42\r\n\r\nbody")

    {:ok, request, rest} = :erlang.decode_packet(:http_bin, data, [])

    put_state(component, :result, {request, read_headers(rest, [])})
  end

  def action(:split_length_prefixed_packets, _params, component) do
    data = wrap_term(<<5::16, "Hello", 8::16, "Hologram", 3::16, "ab">>)

    put_state(component, :result, split_packets(data, []))
  end

  def action(:unknown_packet_type, _params, component) do
    result =
      try do
        :dummy
        |> wrap_term()
        |> :erlang.decode_packet("abc", [])
      rescue
        error in ArgumentError -> Exception.message(error)
      end

    put_state(component, :result, result)
  end

  defp read_headers(data, headers) do
    case :erlang.decode_packet(:httph_bin, data, []) do
      {:ok, {:http_header, _bit, name, _original_name, value}, rest} ->
        read_headers(rest, [{name, value} | headers])

      {:ok, :http_eoh, body} ->
        {Enum.reverse(headers), body}
    end
  end

  defp split_packets(data, packets) do
    case :erlang.decode_packet(2, data, []) do
      {:ok, packet, rest} -> split_packets(rest, [packet | packets])
      {:more, size} -> {Enum.reverse(packets), {:more, size}}
    end
  end
end
