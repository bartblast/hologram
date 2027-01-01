defmodule HologramFeatureTests.CompiledElixirPage do
  use Hologram.Page
  use Hologram.JS

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Hologram.Commons.TestUtils, only: [wrap_term: 1]
  import Kernel, except: [inspect: 1]

  alias HologramFeatureTests.CompiledElixirFixture

  # Deep enough to overflow the JavaScript stack in code that takes a stack frame per call.
  @long_list_count 50_000

  js_import from: "./javascript_interop/helpers.mjs", as: :helpers

  route "/compiled-elixir"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="run_upcase_modes"> Run upcase modes </button>
      <button $click="run_downcase_modes"> Run downcase modes </button>
      <button $click="run_downcase"> Run downcase/1 </button>
      <button $click="run_trim"> Run trim/1 </button>
      <button $click="run_uri_encode"> Run URI encode </button>
      <button $click="run_uri_parse"> Run URI parse </button>
      <button $click="run_binary_comprehensions"> Run binary comprehensions </button>
      <button $click="read_field"> Read field </button>
      <button $click="read_missing_field"> Read missing field </button>
      <button $click="read_awaiting_function"> Read awaiting function </button>
      <button $click="run_list_functions_after_waiting"> Run list functions after waiting </button>
      <button $click="run_functions_named_alike"> Run functions named alike </button>
      <button $click="run_awaiting_escape"> Run awaiting escape </button>
      <button $click="run_awaiting_formatter"> Run awaiting formatter </button>
      <button $click="run_waiting_evaluated_code"> Run waiting evaluated code </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:run_upcase_modes, _params, component) do
    put_state(component, :result, upcase_modes_result())
  end

  def action(:run_downcase_modes, _params, component) do
    put_state(component, :result, downcase_modes_result())
  end

  def action(:run_downcase, _params, component) do
    put_state(component, :result, downcase_result())
  end

  def action(:run_trim, _params, component) do
    put_state(component, :result, trim_result())
  end

  # URI.encode/1 runs a binary comprehension of the standard library.
  def action(:run_uri_encode, _params, component) do
    put_state(component, :result, URI.encode("a é/ż"))
  end

  def action(:run_uri_parse, _params, component) do
    put_state(component, :result, uri_parse_result())
  end

  def action(:run_binary_comprehensions, _params, component) do
    put_state(component, :result, binary_comprehensions_result())
  end

  def action(:read_field, _params, component) do
    result = CompiledElixirFixture.read_awaited_sum(%{awaited_sum: 7})

    put_state(component, :result, result)
  end

  # RuntimeError.message/1 reads the message field of what it's given.
  def action(:read_missing_field, _params, component) do
    result =
      %{a: 1}
      |> wrap_term()
      |> RuntimeError.message()

    put_state(component, :result, result)
  end

  def action(:read_awaiting_function, _params, component) do
    # Explicit call to have Hologram include awaited_sum/0 in the bundle and make the action wait.
    # TODO: replace with MFA whitelisting once it's supported in Hologram.
    awaited_sum()

    result =
      __MODULE__
      |> wrap_term()
      |> CompiledElixirFixture.read_awaited_sum()

    put_state(component, :result, result)
  end

  def action(:run_list_functions_after_waiting, _params, component) do
    awaited_sum()

    put_state(component, :result, long_lists_result())
  end

  def action(:run_functions_named_alike, _params, component) do
    put_state(component, :result, functions_named_alike_result())
  end

  def action(:run_awaiting_escape, _params, component) do
    escape = fn name, _char -> await_value("escaped #{name}") end

    put_state(component, :result, Macro.inspect_atom(:literal, :"a b", escape: escape))
  end

  def action(:run_awaiting_formatter, _params, component) do
    # Explicit call to have Hologram include format_error/2 in the bundle, since only the error's data
    # names it.
    # TODO: replace with MFA whitelisting once it's supported in Hologram.
    format_error(:badarg, [])

    result =
      try do
        :erlang.error(:badarg, [:abc], error_info: %{module: __MODULE__})
      rescue
        error in ArgumentError -> Exception.message(error)
      end

    put_state(component, :result, result)
  end

  # The message comes after the task's 100 ms, so the evaluated code is waiting for it by then.
  def action(:run_waiting_evaluated_code, _params, component) do
    owner = self()
    spawn(fn -> send(owner, {:sum, awaited_sum()}) end)

    put_state(component, :result, Code.eval_string("receive do {:sum, sum} -> sum + n end", n: 1))
  end

  def awaited_sum do
    :helpers
    |> JS.call(:promiseSum, [20, 22])
    |> Task.await()
  end

  def binary_comprehensions_result do
    {CompiledElixirFixture.repeat_bytes("aé"), CompiledElixirFixture.join_bits([3, 5, 8]),
     CompiledElixirFixture.join_bits([1, 2])}
  end

  def downcase_modes_result do
    for mode <- [:default, :ascii, :greek, :turkic] do
      {mode, String.downcase("ΑΣ ΌΣΟΣ ΣΑΣ Σ Iİ É", mode)}
    end
  end

  def downcase_result do
    String.downcase("ΑΣ ΌΣΟΣ")
  end

  # The names of the two functions differ only in the @async ending (#2497).
  def echo(value), do: {:echo, value}

  def unquote(:echo@async)(value), do: {:echo_async, value}

  # The function that the error_info of an error names by default.
  def format_error(_reason, _stacktrace) do
    %{general: await_value("not a number")}
  end

  def functions_named_alike_result do
    {echo(1), unquote(:echo@async)(2), __MODULE__.echo(3), __MODULE__."echo@async"(4)}
  end

  # The results are too long to show, so these are their hashes.
  def long_lists_result do
    nested = nested_list(@long_list_count, [])

    # The key of the last pair is 0.
    pairs = shuffled_pairs(@long_list_count, [])

    flatten = List.flatten(nested)
    flatten_with_tail = List.flatten(nested, [0])
    keydelete = List.keydelete(pairs, 0, 0)
    keyreplace = List.keyreplace(pairs, 0, 0, {:new, 0})
    keysort = List.keysort(pairs, 0)
    keystore = List.keystore(pairs, :missing, 0, {:new, 0})
    sort_by = Enum.sort_by(pairs, fn {key, _number} -> -key end)

    [
      flatten: :erlang.phash2(flatten),
      flatten_with_tail: :erlang.phash2(flatten_with_tail),
      keydelete: :erlang.phash2(keydelete),
      keyreplace: :erlang.phash2(keyreplace),
      keysort: :erlang.phash2(keysort),
      keystore: :erlang.phash2(keystore),
      sort_by: :erlang.phash2(sort_by)
    ]
  end

  # The results are lists of bytes, since U+FEFF and U+0085 can't be seen in text.
  def trim_result do
    for string <- ["\uFEFFabc\uFEFF", "\u0085abc\u0085"] do
      string
      |> String.trim()
      |> :binary.bin_to_list()
    end
  end

  def upcase_modes_result do
    for mode <- [:default, :ascii, :greek, :turkic] do
      {mode, String.upcase("ας όσος iı é ß", mode)}
    end
  end

  # The ports of the first two URLs are the default ones of their schemes.
  def uri_parse_result do
    for url <- [
          "https://example.com/a?b=1#c",
          "ftp://example.com",
          "http://example.com:8080"
        ] do
      uri = URI.parse(url)
      {uri.scheme, uri.host, uri.path, uri.port}
    end
  end

  defp await_value(value) do
    :Promise
    |> JS.call(:resolve, [value])
    |> Task.await()
  end

  defp nested_list(0, acc), do: acc

  defp nested_list(number, acc), do: nested_list(number - 1, [number, acc, -number])

  # 7919 is coprime with the count, so each key comes up once, in a mixed order.
  defp shuffled_pairs(0, acc), do: acc

  defp shuffled_pairs(number, acc) do
    shuffled_pairs(number - 1, [{rem(number * 7919, @long_list_count), number} | acc])
  end
end
