defmodule HologramFeatureTests.ExternalTermFormatPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Hologram.Commons.TestUtils, only: [pid: 1, port: 1]
  import Kernel, except: [inspect: 1]

  route "/external-term-format"

  layout HologramFeatureTests.Components.DefaultLayout

  state :brancher_fun_binary, :any
  state :capture_binary, :any
  state :compressed_binary, :any
  state :fun_binary, :any
  state :fun_new_uniq, :any
  state :identifiers, :any
  state :other_version_fun_binary, :any
  state :reference_binaries, :any
  state :result, :any
  state :unbundled_fun_binary, :any
  state :voucher_fun_binary, :any
  state :voucher_fun_new_uniq, :any

  # The binaries and identifiers are made on the server and reach the browser in the page's state.
  def init(_params, component, _server) do
    brancher_fun = :hologram_feature_tests_voucher_builder.brancher(:x, :y)
    fun = :hologram_feature_tests_funs.adder(10)
    fun_binary = :erlang.term_to_binary(fun)
    unbundled_fun = :hologram_feature_tests_unbundled_funs.multiplier(2)
    voucher_fun = :hologram_feature_tests_voucher_builder.builder()

    put_state(component,
      brancher_fun_binary: :erlang.term_to_binary(brancher_fun),
      capture_binary: :erlang.term_to_binary(&__MODULE__.double/1),
      compressed_binary: :erlang.term_to_binary(repetitive_term(), [:compressed]),
      fun_binary: fun_binary,
      fun_new_uniq: new_uniq(fun),
      identifiers: identifiers(),
      other_version_fun_binary: other_version(fun_binary),
      reference_binaries: {reference_binary([5]), reference_binary([5, 0])},
      result: nil,
      unbundled_fun_binary: :erlang.term_to_binary(unbundled_fun),
      voucher_fun_binary: :erlang.term_to_binary(voucher_fun),
      voucher_fun_new_uniq: new_uniq(voucher_fun)
    )
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="encode_mixed_term"> Encode mixed term </button>
      <button $click="encode_large_map"> Encode large map </button>
      <button $click="encode_compressed"> Encode compressed </button>
      <button $click="decode_compressed"> Decode compressed </button>
      <button $click="call_decoded_capture"> Call decoded capture </button>
      <button $click="send_decoded_capture"> Send decoded capture </button>
      <button $click="call_decoded_fun"> Call decoded fun </button>
      <button $click="send_encoded_fun"> Send encoded fun </button>
      <button $click="call_unbundled_fun"> Call unbundled fun </button>
      <button $click="call_other_version_fun"> Call other version fun </button>
      <button $click="check_voucher_fun_new_uniq"> Check voucher fun new_uniq </button>
      <button $click="call_voucher_fun"> Call voucher fun </button>
      <button $click="call_brancher_fun"> Call brancher fun </button>
      <button $click="compare_references"> Compare references </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:encode_mixed_term, _params, component) do
    binary = :erlang.term_to_binary({mixed_term(), component.state.identifiers})

    put_command(component, :check_mixed_term, binary: binary)
  end

  def action(:encode_large_map, _params, component) do
    binary = :erlang.term_to_binary(large_map(), [:deterministic])

    put_command(component, :check_large_map, binary: binary)
  end

  def action(:encode_compressed, _params, component) do
    binary = :erlang.term_to_binary(repetitive_term(), [:compressed])

    put_command(component, :check_compressed, binary: binary)
  end

  def action(:decode_compressed, _params, component) do
    binary = component.state.compressed_binary
    result = {compressed?(binary), :erlang.binary_to_term(binary) === repetitive_term()}

    put_state(component, :result, result)
  end

  # The direct call puts double/1 in the page's bundle, the decoded capture can't do that.
  def action(:call_decoded_capture, _params, component) do
    fun = :erlang.binary_to_term(component.state.capture_binary)

    put_state(component, :result, {double(1), fun.(21)})
  end

  def action(:send_decoded_capture, _params, component) do
    fun = :erlang.binary_to_term(component.state.capture_binary)

    put_command(component, :check_decoded_capture, fun: fun)
  end

  # The direct adder/1 call puts the module's lambda in the page's bundle.
  def action(:call_decoded_fun, _params, component) do
    fun = :erlang.binary_to_term(component.state.fun_binary)
    adder = :hologram_feature_tests_funs.adder(10)

    put_state(
      component,
      :result,
      {fun.(1), fun == adder, new_uniq(fun) == component.state.fun_new_uniq}
    )
  end

  def action(:send_encoded_fun, _params, component) do
    fun = :hologram_feature_tests_funs.adder(10)
    binary = :erlang.term_to_binary(fun)

    put_command(component, :check_encoded_fun, binary: binary)
  end

  def action(:call_unbundled_fun, _params, component) do
    fun = :erlang.binary_to_term(component.state.unbundled_fun_binary)

    put_state(component, :result, {inspect(fun), call_error(fun)})
  end

  def action(:call_other_version_fun, _params, component) do
    fun = :erlang.binary_to_term(component.state.other_version_fun_binary)

    put_state(component, :result, call_error(fun))
  end

  def action(:check_voucher_fun_new_uniq, _params, component) do
    fun = :hologram_feature_tests_voucher_builder.builder()

    put_state(component, :result, new_uniq(fun) == component.state.voucher_fun_new_uniq)
  end

  # The direct builder/0 call puts the module's lambda in the page's bundle.
  def action(:call_voucher_fun, _params, component) do
    fun = :erlang.binary_to_term(component.state.voucher_fun_binary)
    builder = :hologram_feature_tests_voucher_builder.builder()

    put_state(component, :result, {fun.("alpha").name, fun == builder})
  end

  # The direct brancher/2 call puts the browser's version of the lambda in the page's bundle.
  def action(:call_brancher_fun, _params, component) do
    fun = :erlang.binary_to_term(component.state.brancher_fun_binary)
    brancher = :hologram_feature_tests_voucher_builder.brancher(:x, :y)

    put_state(component, :result, {brancher.(1), call_error(fun)})
  end

  # The references differ only by a zero ID word at the end, and the BEAM counts a missing word as
  # zero. Each one still encodes with its own number of words, and a word takes 4 bytes.
  def action(:compare_references, _params, component) do
    {binary_1, binary_2} = component.state.reference_binaries
    x = :erlang.binary_to_term(binary_1)
    y = :erlang.binary_to_term(binary_2)

    size_difference =
      byte_size(:erlang.term_to_binary(y)) - byte_size(:erlang.term_to_binary(x))

    put_state(
      component,
      :result,
      {x == y, match?(^x, y), map_size(%{x => 1, y => 2}), size_difference == 4}
    )
  end

  def action(:put_result, params, component) do
    put_state(component, :result, params.result)
  end

  def command(:check_mixed_term, params, server) do
    result = :erlang.binary_to_term(params.binary) === {mixed_term(), identifiers()}

    put_action(server, :put_result, result: result)
  end

  def command(:check_large_map, params, server) do
    result = params.binary === :erlang.term_to_binary(large_map(), [:deterministic])

    put_action(server, :put_result, result: result)
  end

  def command(:check_compressed, params, server) do
    binary = params.binary
    result = {compressed?(binary), :erlang.binary_to_term(binary) === repetitive_term()}

    put_action(server, :put_result, result: result)
  end

  def command(:check_decoded_capture, params, server) do
    put_action(server, :put_result, result: params.fun === (&__MODULE__.double/1))
  end

  def command(:check_encoded_fun, params, server) do
    fun = :erlang.binary_to_term(params.binary)
    result = {fun.(1), new_uniq(fun) == :hologram_feature_tests_funs.module_info(:md5)}

    put_action(server, :put_result, result: result)
  end

  def double(number), do: number * 2

  defp call_error(fun) do
    {:no_error, fun.(1)}
  rescue
    error -> error.__struct__
  end

  # 80 is the tag of a compressed term.
  defp compressed?(binary), do: match?(<<131, 80, _rest::binary>>, binary)

  defp identifiers, do: [pid("0.11.222"), port("0.7")]

  # Over 32 keys, where the BEAM and the browser store the pairs in different orders.
  defp large_map do
    1..40
    |> Map.new(&{&1, Integer.to_string(&1)})
    |> Map.merge(%{:b => 1, :a => 2, 1.0 => 3, "key" => 4, {:nested, 1} => %{z: 1, y: 2}})
  end

  # The improper list is one of the terms the page encodes.
  @dialyzer {:no_improper_lists, mixed_term: 0}
  defp mixed_term do
    %{
      :atom => :zażółć,
      :bitstring => <<5::3>>,
      :capture => &:lists.reverse/1,
      :floats => [1.0, -2.5e-10],
      :integers => [0, 255, 256, -1, 2_147_483_648, -123_456_789_012_345_678_901_234_567_890],
      :lists => [[], ~c"abc", [1, :a], [1 | 2]],
      "binary" => "zażółć",
      {1, 2} => {nil, true, {}}
    }
  end

  defp new_uniq(fun) do
    {:new_uniq, new_uniq} = :erlang.fun_info(fun, :new_uniq)
    new_uniq
  end

  # The 16 new_uniq bytes follow the version byte, the fun tag, the size and the arity.
  defp other_version(<<prefix::binary-size(7), _new_uniq::binary-size(16), rest::binary>>) do
    <<prefix::binary, 0::128, rest::binary>>
  end

  # A reference of another node with the given ID words, the least significant one first.
  defp reference_binary(id_words) do
    id_words_binary = for word <- id_words, into: <<>>, do: <<word::32>>

    <<131, 90, length(id_words)::16, 119, 6, "a@host", 1::32, id_words_binary::binary>>
  end

  defp repetitive_term, do: List.duplicate({:item, "Hologram", 1.5}, 200)
end
