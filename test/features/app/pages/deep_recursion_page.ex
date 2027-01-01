defmodule HologramFeatureTests.DeepRecursionPage do
  use Hologram.Page
  use Hologram.JS

  # Deep enough to overflow the JavaScript stack in code that takes a stack frame per call.
  @count 50_000

  # Deep enough for that too, and few enough for the browser to render quickly.
  @rendered_count 5_000

  route "/deep-recursion"

  layout HologramFeatureTests.Components.DefaultLayout

  state :items, :list
  state :result, :string

  def init(_params, component, _server) do
    put_state(component, items: [], result: "none")
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="render_list"> Render list </button>
      <button $click="run_awaiting_filter"> Run awaiting filter </button>
      <button $click="run_enum"> Run Enum </button>
      <button $click="run_list"> Run List </button>
      <button $click="run_map"> Run Map </button>
      <button $click="run_own_functions"> Run own functions </button>
      <button $click="run_string"> Run String </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    <ul id="items">
      {%for item <- @items}
        <li>Item {item}</li>
      {/for}
    </ul>
    """
  end

  def action(:render_list, _params, component) do
    put_state(component, :items, Enum.to_list(1..@rendered_count))
  end

  # The callback waits once for each item.
  def action(:run_awaiting_filter, _params, component) do
    result =
      filter_result(fn number ->
        :Promise
        |> JS.call(:resolve, [rem(number, 3) == 0])
        |> Task.await()
      end)

    put_state(component, :result, result)
  end

  def action(:run_enum, _params, component) do
    put_state(component, :result, enum_result())
  end

  def action(:run_list, _params, component) do
    put_state(component, :result, list_result())
  end

  def action(:run_map, _params, component) do
    put_state(component, :result, map_result())
  end

  def action(:run_own_functions, _params, component) do
    put_state(component, :result, own_functions_result())
  end

  def action(:run_string, _params, component) do
    put_state(component, :result, string_result())
  end

  def enum_result do
    list = for number <- 1..@count, do: number

    digests(
      all?: Enum.all?(list, &(&1 > 0)),
      any?: Enum.any?(list, &(&1 == @count)),
      at: Enum.at(list, @count - 1),
      concat: Enum.concat([list, [0], list]),
      count: Enum.count(list, &(rem(&1, 3) == 0)),
      drop: Enum.drop(list, @count - 1),
      drop_while: Enum.drop_while(list, &(&1 < @count)),
      filter: Enum.filter(list, &(rem(&1, 3) == 0)),
      find: Enum.find(list, &(&1 == @count)),
      find_index: Enum.find_index(list, &(&1 == @count)),
      find_value: Enum.find_value(list, &if(&1 == @count, do: {:found, &1})),
      flat_map: Enum.flat_map(list, &[&1, -&1]),
      intersperse: Enum.intersperse(list, 0),
      into: Enum.into(list, MapSet.new()),
      join: Enum.join(list),
      join_with_separator: Enum.join(list, ","),
      map: Enum.map(list, &(&1 * 2)),
      map_join: Enum.map_join(list, &(&1 * 2)),
      map_reduce: Enum.map_reduce(list, 0, &{&1 * 2, &1 + &2}),
      reduce: Enum.reduce(list, 0, &(&1 + &2)),
      reduce_while: Enum.reduce_while(list, 0, &{:cont, &1 + &2}),
      reject: Enum.reject(list, &(rem(&1, 3) == 0)),
      reverse: Enum.reverse(list),
      slice: Enum.slice(list, 1, @count - 2),
      sort: Enum.sort(list, :desc),
      sort_by: Enum.sort_by(list, &rem(&1, 100)),
      split_while: Enum.split_while(list, &(&1 < @count)),
      take: Enum.take(list, @count - 1),
      uniq: Enum.uniq(list),
      with_index: Enum.with_index(list),
      zip: Enum.zip(list, list)
    )
  end

  def filter_result(fun) do
    list = for number <- 1..@count, do: number
    filtered = Enum.filter(list, fun)

    "count: #{length(filtered)}, hash: #{:erlang.phash2(filtered)}"
  end

  def list_result do
    list = List.duplicate(1, @count)
    nested = Enum.reduce(1..@count, [], &[&1, &2, -&1])
    pairs = for number <- 1..@count, do: {number, -number}

    # 7919 is coprime with the count, so each key comes up once, in a mixed order.
    shuffled_pairs = for number <- 1..@count, do: {rem(number * 7919, @count), number}

    digests(
      duplicate: list,
      flatten: List.flatten(nested),
      flatten_with_tail: List.flatten(nested, [0]),
      keydelete: List.keydelete(pairs, @count, 0),
      keyreplace: List.keyreplace(pairs, @count, 0, {:new, 0}),
      keysort: List.keysort(shuffled_pairs, 0),
      keystore: List.keystore(pairs, :missing, 0, {:new, 0}),
      last: List.last(list),
      update_at: List.update_at(list, @count - 1, &(&1 + 1))
    )
  end

  def map_result do
    map = Map.new(1..@count, &{&1, &1 * 2})
    values = Map.values(map)

    digests(new: map, values: Enum.sort(values))
  end

  def own_functions_result do
    list = for number <- 1..@count, do: number

    digests(
      body_recursive: double_each(list),
      tail_recursive: sum(list, 0)
    )
  end

  def string_result do
    string = String.duplicate("aé", div(@count, 2))

    digests(
      codepoints: String.codepoints(string),
      graphemes: String.graphemes(string),
      length: String.length(string)
    )
  end

  # The results are too long to show, so the page shows a hash of each.
  defp digests(results) do
    Enum.map_join(results, ", ", fn {name, result} -> "#{name}: #{:erlang.phash2(result)}" end)
  end

  defp double_each([]), do: []

  defp double_each([number | rest]), do: [number * 2 | double_each(rest)]

  defp sum([], total), do: total

  defp sum([number | rest], total), do: sum(rest, total + number)
end
