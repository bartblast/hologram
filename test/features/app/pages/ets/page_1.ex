defmodule HologramFeatureTests.Ets.Page1 do
  use Hologram.Page

  alias Hologram.UI.Link
  alias HologramFeatureTests.Ets.Page2

  # Calls ETS functions with args that their specs don't allow, to test the errors.
  @dialyzer {:nowarn_function, test_batch_errors: 0}
  @dialyzer {:nowarn_function, test_match_errors: 0}

  # OTP's spec of :ets.setopts/2 leaves out the :protection option.
  @dialyzer {:no_return, use_table_settings: 1}

  route "/ets/1"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="use_tables"> Use tables </button>
      <button $click="look_up_in_missing_table"> Look up in missing table </button>
      <button $click="create_named_table"> Create named table </button>
      <button $click="test_match_specs"> Test match specs </button>
      <button $click="test_match_spec_errors"> Test match spec errors </button>
      <button $click="walk_tables"> Walk tables </button>
      <button $click="use_single_objects"> Use single objects </button>
      <button $click="use_table_names"> Use table names </button>
      <button $click="update_missing_counter"> Update missing counter </button>
      <button $click="use_table_settings"> Use table settings </button>
      <button $click="test_give_away_errors"> Test give away errors </button>
      <button $click="select_objects"> Select objects </button>
      <button $click="test_select_errors"> Test select errors </button>
      <button $click="match_objects"> Match objects </button>
      <button $click="test_match_errors"> Test match errors </button>
      <button $click="select_in_batches"> Select in batches </button>
      <button $click="test_batch_errors"> Test batch errors </button>
      <button $click="delete_and_replace_objects"> Delete and replace objects </button>
      <button $click="test_delete_and_replace_errors"> Test delete and replace errors </button>
      <Link to={Page2}>Page 2 link</Link>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result, limit: :infinity, custom_options: [sort_maps: true])}</code></strong>
    </p>
    """
  end

  # A process of its own owns the table, since the tables an action makes go when it ends.
  def action(:create_named_table, _params, component) do
    creator = self()
    spawn(fn -> own_named_table(creator) end)

    receive do
      {:table_created, table} -> put_state(component, :result, table)
    end
  end

  def action(:delete_and_replace_objects, _params, component) do
    put_state(component, :result, delete_and_replace_objects())
  end

  def action(:look_up_in_missing_table, _params, component) do
    put_state(component, :result, missing_table_message())
  end

  def action(:match_objects, _params, component) do
    put_state(component, :result, match_objects())
  end

  def action(:select_in_batches, _params, component) do
    put_state(component, :result, select_in_batches())
  end

  def action(:select_objects, _params, component) do
    put_state(component, :result, select_objects())
  end

  def action(:test_batch_errors, _params, component) do
    put_state(component, :result, test_batch_errors())
  end

  def action(:test_delete_and_replace_errors, _params, component) do
    put_state(component, :result, test_delete_and_replace_errors())
  end

  def action(:test_give_away_errors, _params, component) do
    put_state(component, :result, test_give_away_errors())
  end

  def action(:test_match_errors, _params, component) do
    put_state(component, :result, test_match_errors())
  end

  def action(:test_match_spec_errors, _params, component) do
    put_state(component, :result, test_match_spec_errors())
  end

  def action(:test_match_specs, _params, component) do
    put_state(component, :result, test_match_specs())
  end

  def action(:test_select_errors, _params, component) do
    put_state(component, :result, test_select_errors())
  end

  def action(:update_missing_counter, _params, component) do
    put_state(component, :result, missing_counter_message())
  end

  def action(:use_single_objects, _params, component) do
    put_state(component, :result, use_single_objects())
  end

  def action(:use_table_names, _params, component) do
    put_state(component, :result, use_table_names())
  end

  def action(:use_table_settings, _params, component) do
    put_state(component, :result, use_table_settings())
  end

  def action(:use_tables, _params, component) do
    put_state(component, :result, use_tables())
  end

  def action(:walk_tables, _params, component) do
    put_state(component, :result, walk_tables())
  end

  # Public, so that the tests can run it on the server, too.
  def delete_and_replace_objects do
    Enum.map([:set, :ordered_set, :bag, :duplicate_bag], &delete_and_replace_objects/1)
  end

  # Public, so that the tests can run it on the server, too.
  def match_objects do
    Enum.map([:set, :ordered_set, :bag, :duplicate_bag], &match_objects/1)
  end

  # Public, so that the tests can run it on the server, too.
  def missing_counter_message do
    table = :ets.new(:my_table, [:set])

    try do
      :ets.update_counter(table, :my_key, 1)
    rescue
      error -> Exception.message(error)
    after
      :ets.delete(table)
    end
  end

  # Public, so that the tests can run it on the server, too.
  def missing_table_message do
    :ets.lookup(:missing_table, :my_key)
  rescue
    error -> Exception.message(error)
  end

  # Public, so that the tests can run it on the server, too.
  def select_in_batches do
    [
      ordered_set: select_ordered_batches(),
      set: select_set_batches(),
      bag: select_key_batches(:bag),
      duplicate_bag: select_key_batches(:duplicate_bag),
      repaired: select_repaired_batches()
    ]
  end

  # Public, so that the tests can run it on the server, too.
  def select_objects do
    Enum.map([:set, :ordered_set, :bag, :duplicate_bag], &select_objects/1)
  end

  # Public, so that the tests can run it on the server, too.
  def test_batch_errors do
    table = :ets.new(:my_table, [:ordered_set])
    :ets.insert(table, [{1, :a}, {2, :b}, {3, :c}])

    match_spec = [{{:"$1", :_}, [], [:"$1"]}]
    bad_spec = [{{:"$1", :_}, [], [{:my_fun, :"$1"}]}]

    # A variable can't be a map key.
    bad_pattern = {:_, %{:"$1" => 1}}

    # Captures, so that the compiler can see which functions the page needs.
    funs = [
      {&:ets.select/3, &:ets.select/1, match_spec, bad_spec},
      {&:ets.select_reverse/3, &:ets.select_reverse/1, match_spec, bad_spec},
      {&:ets.match/3, &:ets.match/1, {:"$1", :_}, bad_pattern},
      {&:ets.match_object/3, &:ets.match_object/1, {:"$1", :_}, bad_pattern}
    ]

    {_batch, continuation} = :ets.select(table, match_spec, 1)

    messages =
      Enum.map(funs, fn {start, continue, spec, bad_spec} ->
        [
          error_message(fn -> start.(:missing_table, spec, 1) end),
          error_message(fn -> start.(table, spec, 0) end),
          error_message(fn -> start.(table, spec, 1.5) end),
          error_message(fn -> start.(table, bad_spec, 1) end),
          # Two bad args at once
          error_message(fn -> start.(table, bad_spec, 0) end),
          error_message(fn -> start.(:missing_table, spec, :a) end),
          error_message(fn -> continue.(:a) end),
          error_message(fn -> continue.({}) end)
        ]
      end)

    :ets.delete(table)

    # The table is gone between two calls.
    deleted_table_messages =
      Enum.map(funs, fn {_start, continue, _spec, _bad_spec} ->
        error_message(fn -> continue.(continuation) end)
      end)

    {messages, deleted_table_messages}
  end

  # Public, so that the tests can run it on the server, too.
  def test_delete_and_replace_errors do
    set = :ets.new(:my_table, [:set])
    bag = :ets.new(:my_table, [:bag])

    bad_spec = [{{:a, :"$1"}, [], [{:my_fun, :"$1"}]}]
    same_key_spec = [{{:"$1", :"$2"}, [], [{{:"$1", :b}}]}]
    changed_key_spec = [{{:"$1", :"$2"}, [], [{{:"$2", :"$1"}}]}]

    result = [
      error_message(fn -> :ets.delete_all_objects(:missing_table) end),
      error_message(fn -> :ets.match_delete(:missing_table, {:a, :_}) end),
      error_message(fn -> :ets.select_delete(:missing_table, [{{:a, :_}, [], [true]}]) end),
      error_message(fn -> :ets.select_replace(:missing_table, same_key_spec) end),
      error_message(fn -> :ets.select_delete(set, bad_spec) end),
      error_message(fn -> :ets.select_replace(set, bad_spec) end),
      error_message(fn -> :ets.select_replace(set, changed_key_spec) end),
      error_message(fn -> :ets.select_replace(bag, same_key_spec) end)
    ]

    :ets.delete(set)
    :ets.delete(bag)

    result
  end

  # Public, so that the tests can run it on the server, too.
  def test_give_away_errors do
    table = :ets.new(:my_table, [:set])
    result = Enum.map([self(), :not_a_pid], &give_away_message(table, &1))
    :ets.delete(table)

    result
  end

  # Public, so that the tests can run it on the server, too.
  def test_match_errors do
    table = :ets.new(:my_table, [:set])
    match_spec = [{{:a, :"$1"}, [], [:"$1"]}]
    compiled_spec = :ets.match_spec_compile(match_spec)

    # A variable can't be a map key.
    bad_pattern = {:_, %{:"$1" => 1}}

    result = [
      error_message(fn -> :ets.match(:missing_table, {:a, :_}) end),
      error_message(fn -> :ets.match_object(:missing_table, {:a, :_}) end),
      error_message(fn -> :ets.tab2list(:missing_table) end),
      error_message(fn -> :ets.match(table, bad_pattern) end),
      error_message(fn -> :ets.match_object(table, bad_pattern) end),
      error_message(fn -> :ets.match_spec_compile([]) end),
      error_message(fn -> :ets.match_spec_compile([{{:a, :"$1"}, [], [{:my_fun, :"$1"}]}]) end),
      error_message(fn -> :ets.select(table, compiled_spec) end),
      # Not a compiled spec
      error_message(fn -> :ets.match_spec_run([{:a, 1}], match_spec) end),
      error_message(fn -> :ets.match_spec_run([], make_ref()) end),
      # Not a proper list
      error_message(fn -> :ets.match_spec_run(:a, compiled_spec) end),
      error_message(fn -> :ets.match_spec_run([{:a, 1} | :b], compiled_spec) end)
    ]

    :ets.delete(table)

    result
  end

  # Public, so that the tests can run it on the server, too.
  def test_match_spec_errors do
    # Well past the nesting limit of any server. The levels are a list, because reducing a range
    # this long overflows the stack in the browser.
    levels = :lists.seq(1, 100_000)
    deep_body = Enum.reduce(levels, :a, fn _level, acc -> {{acc}} end)

    [
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [], [{1, {~c"abc", %{b: 2}}}]}]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [], [{:const, :b, :c}]}]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [], [[{1}, {:const}]]}]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [], [{1, {1.5, "abc", &Enum.map/2}}]}]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [], [deep_body]}]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [], [{:my_fun, :"$1"}]}]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [{:get_tcw}], [:"$1"]}]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [{:and}], [:"$1"]}]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [{:andthen}], [:"$1"]}]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [], [{:self, 1}]}]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [], [{:message}]}])
    ]
  end

  # Public, so that the tests can run it on the server, too.
  def test_match_specs do
    [
      :ets.test_ms({:a, 1, [:x]}, [{{:a, :"$1", :"$2"}, [], [:"$$"]}]),
      :ets.test_ms({:b, 1}, [{{:a, :"$1"}, [], [:"$1"]}]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [], [:"$2"]}]),
      :ets.test_ms({:a, 1, 2}, [{{:a, :"$1", :"$2"}, [], [{{:"$2", {{:b, :"$1"}}}}]}]),
      :ets.test_ms({:a, 1, 2}, [{{:a, :"$1", :"$2"}, [], [[:"$2", :b, :"$1"]]}]),
      :ets.test_ms({:a, 1, 2}, [{{:a, :"$1", :"$2"}, [], [%{:b => :"$2", :"$1" => 3}]}]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [], [{:const, {:"$1", {:b}}}]}]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [{:>, :"$1", 0}], [{:+, :"$1", 1}]}]),
      :ets.test_ms({:a, 1}, [
        {{:a, :"$1"}, [{:>, {:hd, :"$1"}, 0}], [:first]},
        {{:a, :"$1"}, [{:is_integer, :"$1"}], [:second]}
      ]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [], [{{:"$1", {:hd, :"$1"}}}]}]),
      :ets.test_ms({:a, 1}, [
        {{:a, :"$1"}, [{:andalso, {:is_integer, :"$1"}, {:>, :"$1", 0}}], [:"$1"]}
      ]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [{:orelse, true, {:hd, :"$1"}}], [:"$1"]}]),
      :ets.test_ms({:a, 1}, [
        {{:a, :"$1"}, [{:or, true, {:hd, :"$1"}}], [:first]},
        {{:a, :"$1"}, [], [:second]}
      ]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [], [{:and, {:>, :"$1", 0}, {:<, :"$1", 1}}]}]),
      :ets.test_ms({:a, 1}, [{{:a, :"$1"}, [{:is_pid, {:self}}], [:"$1"]}])
    ]
  end

  # Public, so that the tests can run it on the server, too.
  def test_select_errors do
    # Well past the nesting limit of any server. The levels are a list, because reducing a range
    # this long overflows the stack in the browser.
    levels = :lists.seq(1, 100_000)
    deep_body = Enum.reduce(levels, :a, fn _level, acc -> {{acc}} end)

    table = :ets.new(:my_table, [:set])

    # Captures, so that the compiler can see which functions the page needs.
    funs = [&:ets.select/2, &:ets.select_reverse/2, &:ets.select_count/2]

    result =
      Enum.map(funs, fn fun ->
        [
          select_message(fun, table, [{{:a, :"$1"}, [], [{:my_fun, :"$1"}]}]),
          select_message(fun, table, [{{:a, :"$1"}, [], [deep_body]}]),
          select_message(fun, :missing_table, [{{:a, :"$1"}, [], [:"$1"]}])
        ]
      end)

    :ets.delete(table)

    result
  end

  # Public, so that the tests can run it on the server, too.
  def use_single_objects do
    Enum.map([:set, :ordered_set, :bag, :duplicate_bag], &use_single_objects/1)
  end

  # Public, so that the tests can run it on the server, too.
  def use_table_names do
    table = :ets.new(:feature_test_old_name, [:named_table])
    reference = :ets.whereis(table)
    :ets.insert(reference, {:my_key, "my value"})

    renamed = :ets.rename(table, :feature_test_new_name)

    result = [
      is_reference(reference),
      renamed,
      :ets.whereis(:feature_test_old_name),
      :ets.whereis(renamed) == reference,
      :ets.lookup(renamed, :my_key),
      renamed in :ets.all()
    ]

    :ets.delete(reference)

    result ++ [:ets.whereis(renamed), renamed in :ets.all()]
  end

  # Public, so that the tests can run it on the server, too.
  def use_table_settings do
    Enum.map([:set, :ordered_set, :bag, :duplicate_bag], &use_table_settings/1)
  end

  # Public, so that the tests can run it on the server, too.
  def use_tables do
    Enum.map([:set, :ordered_set, :bag, :duplicate_bag], &use_table/1)
  end

  # Public, so that the tests can run it on the server, too.
  def walk_tables do
    Enum.map([:set, :ordered_set, :bag, :duplicate_bag], &walk_table/1)
  end

  # Gives the result of the function and the objects it leaves in a new table.
  defp change_table(type, fun) do
    table = :ets.new(:my_table, [type])

    :ets.insert(table, [
      {{:user, 2}, "Bob", 25},
      {{:user, 1}, "Alice", 30},
      {{:user, 1}, "Alicia", 31},
      {{:user, 1}, "Alice", 30},
      {{:user, 3}, "Carol", 41},
      {{:post, 1}, "Hello", nil}
    ])

    result = fun.(table)
    objects = :ets.select(table, [{:_, [], [:"$_"]}])
    size = :ets.info(table, :size)

    # The order of a key's objects is the same on the client and the server.
    user_objects = :ets.lookup(table, {:user, 1})

    :ets.delete(table)

    {result, maybe_sort(objects, type), size, user_objects}
  end

  defp collect_batches(:"$end_of_table", _continue), do: []

  defp collect_batches({batch, continuation}, continue) do
    [batch | collect_batches(continue.(continuation), continue)]
  end

  defp delete_and_replace_objects(type) do
    deleted = [
      # A guard
      change_table(type, &:ets.select_delete(&1, [{{:_, :_, :"$1"}, [{:>, :"$1", 30}], [true]}])),
      # A body that gives true for some objects and false for others
      change_table(type, &:ets.select_delete(&1, [{{:_, :_, :"$1"}, [], [{:<, :"$1", 31}]}])),
      # A pattern
      change_table(type, &:ets.match_delete(&1, {{:user, :_}, "Alice", :_})),
      # All objects
      change_table(type, &:ets.match_delete(&1, :_)),
      change_table(type, &:ets.delete_all_objects/1),
      # A walk
      change_table(type, &walk_and_delete(&1, type))
    ]

    {type, deleted, replace_objects(type)}
  end

  defp error_message(fun) do
    fun.()
  rescue
    error -> Exception.message(error)
  end

  defp give_away_message(table, pid) do
    :ets.give_away(table, pid, :my_gift)
  rescue
    error -> Exception.message(error)
  end

  defp match_objects(type) do
    table = :ets.new(:my_table, [type])

    :ets.insert(table, [
      {{:user, 2}, "Bob", 25},
      {{:user, 1}, "Alice", 30},
      {{:user, 1}, "Alicia", 31},
      {{:user, 3}, "Carol", 3},
      {{:post, 1}, "Hello", nil}
    ])

    patterns = [
      # All objects
      :_,
      # Variables out of order
      {{:user, :"$2"}, :"$1", :_},
      # A repeated variable
      {{:user, :"$1"}, :_, :"$1"},
      # A whole key
      {{:user, 1}, :"$1", :"$2"},
      # No match
      {{:comment, :_}, :"$1", :_}
    ]

    matches =
      Enum.map(patterns, fn pattern ->
        {
          maybe_sort(:ets.match(table, pattern), type),
          maybe_sort(:ets.match_object(table, pattern), type)
        }
      end)

    objects = maybe_sort(:ets.tab2list(table), type)
    :ets.delete(table)

    # A guard and a built result
    compiled_spec =
      :ets.match_spec_compile([
        {{{:user, :"$1"}, :"$2", :"$3"}, [{:>, :"$3", 20}], [{{:"$1", :"$2"}}]}
      ])

    copied_spec =
      compiled_spec
      |> :erlang.term_to_binary()
      |> :erlang.binary_to_term()

    runs =
      Enum.map([compiled_spec, copied_spec], fn spec ->
        [:ets.is_compiled_ms(spec), :ets.match_spec_run(objects, spec)]
      end)

    {type, matches, objects, runs}
  end

  # The keys of the other types come in an order of their own, which differs between the client and the server.
  defp maybe_sort(items, :ordered_set), do: items

  defp maybe_sort(items, _type), do: Enum.sort(items)

  defp own_named_table(creator) do
    table = :ets.new(:feature_test_table, [:named_table])
    :ets.insert(table, {:my_key, "my value"})
    send(creator, {:table_created, table})

    Process.sleep(:infinity)
  end

  defp read_slots(table, index) do
    case :ets.slot(table, index) do
      :"$end_of_table" -> []
      objects -> [objects | read_slots(table, index + 1)]
    end
  end

  # Bags don't take select_replace.
  defp replace_objects(:bag), do: []

  defp replace_objects(type) do
    match_specs = [
      # A guard and a built object, whose sum fails for one of the objects
      [{{:"$1", :"$2", :"$3"}, [{:>, :"$3", 30}], [{{:"$1", :"$2", {:+, :"$3", 1}}}]}],
      # A built key and an object of another size
      [{{{:user, :"$1"}, "Alice", :_}, [], [{{{{:user, :"$1"}}, :replaced}}]}],
      # The same objects
      [{:_, [], [:"$_"]}],
      # No match
      [{{{:comment, :"$1"}, :_, :_}, [], [:"$_"]}]
    ]

    Enum.map(match_specs, fn match_spec ->
      change_table(type, &:ets.select_replace(&1, match_spec))
    end)
  end

  # The objects under one key come in the same order on the client and the server.
  defp select_key_batches(type) do
    table = :ets.new(:my_table, [type])
    :ets.insert(table, for(value <- 1..7, do: {:k, value}))

    result =
      for key <- [:k, :_], limit <- [1, 2, 3, 7] do
        table
        |> :ets.select([{{key, :"$1"}, [], [:"$1"]}], limit)
        |> collect_batches(&:ets.select/1)
      end

    :ets.delete(table)

    result
  end

  defp select_message(fun, table, match_spec) do
    fun.(table, match_spec)
  rescue
    error -> Exception.message(error)
  end

  defp select_objects(type) do
    table = :ets.new(:my_table, [type])

    :ets.insert(table, [
      {{:user, 2}, "Bob", 25},
      {{:user, 1}, "Alice", 30},
      {{:user, 1}, "Alicia", 31},
      {{:user, 3}, "Carol", 41},
      {{:post, 1}, "Hello", nil}
    ])

    match_specs = [
      # All objects
      [{:_, [], [:"$_"]}],
      # A guard and a built result
      [{{{:user, :"$1"}, :"$2", :"$3"}, [{:>, :"$3", 28}], [{{:"$1", :"$2"}}]}],
      # Whole keys, out of order
      [
        {{{:user, 3}, :"$1", :_}, [], [:"$1"]},
        {{{:user, 1}, :"$1", :_}, [], [:"$1"]}
      ],
      # The first clause that matches gives the result
      [
        {{{:user, 1}, :_, :_}, [], [:first]},
        {{{:user, :_}, :_, :_}, [], [:second]}
      ],
      # A body that fails for one of the objects
      [{{:_, :_, :"$1"}, [], [{:+, :"$1", 1}]}],
      # No match
      [{{{:comment, :_}, :_, :_}, [], [:"$_"]}],
      # A body that gives true for some objects and false for others
      [{{:_, :_, :"$1"}, [], [{:>, :"$1", 30}]}],
      # Whole keys and a true body
      [
        {{{:user, 3}, :_, :_}, [], [true]},
        {{{:user, 1}, :_, :_}, [], [true]}
      ]
    ]

    results =
      Enum.map(match_specs, fn match_spec ->
        {
          maybe_sort(:ets.select(table, match_spec), type),
          maybe_sort(:ets.select_reverse(table, match_spec), type),
          :ets.select_count(table, match_spec)
        }
      end)

    :ets.delete(table)

    {type, results}
  end

  defp select_ordered_batches do
    table = :ets.new(:my_table, [:ordered_set])
    :ets.insert(table, for(type <- [:post, :user], id <- 1..5, do: {{type, id}, id * 10}))

    match_specs = [
      # All objects
      [{:_, [], [:"$_"]}],
      # A partly bound key and a guard
      [{{{:user, :"$1"}, :"$2"}, [{:"/=", :"$1", 3}], [{{:"$1", :"$2"}}]}],
      # A whole key
      [{{{:user, 1}, :"$1"}, [], [:"$1"]}],
      # No match
      [{{{:comment, :_}, :_}, [], [:"$_"]}]
    ]

    selects =
      for match_spec <- match_specs, limit <- 1..3 do
        {
          collect_batches(:ets.select(table, match_spec, limit), &:ets.select/1),
          collect_batches(:ets.select_reverse(table, match_spec, limit), &:ets.select_reverse/1)
        }
      end

    pattern = {{:user, :"$2"}, :"$1"}

    result = [
      selects,
      collect_batches(:ets.match(table, pattern, 2), &:ets.match/1),
      collect_batches(:ets.match_object(table, pattern, 2), &:ets.match_object/1)
    ]

    :ets.delete(table)

    result
  end

  # A continuation whose compiled match spec is gone, as after a trip to another node.
  defp select_repaired_batches do
    ordered_set = :ets.new(:my_table, [:ordered_set])
    set = :ets.new(:my_table, [:set])
    objects = for key <- 1..5, do: {key, key * 10}
    :ets.insert(ordered_set, objects)
    :ets.insert(set, objects)

    match_spec = [{{:"$1", :_}, [], [:"$1"]}]
    other_spec = [{{:_, :"$1"}, [], [:"$1"]}]

    {ordered_batch, ordered_continuation} = :ets.select(ordered_set, match_spec, 2)

    ordered_rest =
      ordered_continuation
      |> with_dead_spec(4)
      |> :ets.repair_continuation(other_spec)
      |> :ets.select()
      |> collect_batches(&:ets.select/1)

    {set_batch, set_continuation} = :ets.select(set, match_spec, 2)

    set_rest =
      set_continuation
      |> with_dead_spec(3)
      |> :ets.repair_continuation(match_spec)
      |> :ets.select()
      |> collect_batches(&:ets.select/1)

    :ets.delete(ordered_set)
    :ets.delete(set)

    set_keys =
      [set_batch | set_rest]
      |> Enum.concat()
      |> Enum.sort()

    {[ordered_batch | ordered_rest], set_keys}
  end

  # Which keys share a batch differs between the client and the server, but not how many.
  defp select_set_batches do
    table = :ets.new(:my_table, [:set])
    :ets.insert(table, for(key <- 1..20, do: {key, key * key}))

    result =
      for limit <- [1, 3, 20, 30] do
        batch_lists = [
          collect_batches(:ets.select(table, [{:_, [], [:"$_"]}], limit), &:ets.select/1),
          collect_batches(:ets.match(table, {:"$1", :_}, limit), &:ets.match/1),
          collect_batches(:ets.match_object(table, :_, limit), &:ets.match_object/1)
        ]

        Enum.map(batch_lists, fn batches ->
          {Enum.map(batches, &length/1), Enum.sort(Enum.concat(batches))}
        end)
      end

    :ets.delete(table)

    result
  end

  defp take_keys(_table, :"$end_of_table"), do: []

  defp take_keys(table, key) do
    :ets.delete(table, key)
    [key | take_keys(table, :ets.next(table, key))]
  end

  defp update_objects(table, type) when type in [:set, :ordered_set] do
    [
      :ets.update_counter(table, :a, 5),
      :ets.update_counter(table, :a, [{2, 10}, {2, 1, 12, 0}]),
      :ets.update_counter(table, :d, {2, 3}, {:d, 1}),
      :ets.update_element(table, :a, {2, 7}),
      :ets.update_element(table, :missing, {2, 7}),
      :ets.lookup(table, :a),
      :ets.lookup(table, :d)
    ]
  end

  # Bags don't take update_counter and update_element.
  defp update_objects(_table, _type), do: []

  defp use_single_objects(type) do
    table = :ets.new(:my_table, [type])
    :ets.insert(table, [{:a, 1}, {:b, 1}, {:b, 2}, {:c, 3}])

    result = [
      :ets.member(table, :a),
      :ets.member(table, :missing),
      :ets.insert_new(table, {:a, 9}),
      :ets.insert_new(table, {:e, 5}),
      :ets.lookup_element(table, :b, 2),
      :ets.lookup_element(table, :missing, 2, :default),
      :ets.delete_object(table, {:b, 2}),
      :ets.lookup(table, :b),
      :ets.take(table, :c),
      :ets.member(table, :c),
      update_objects(table, type)
    ]

    :ets.delete(table)

    {type, result}
  end

  defp use_table(type) do
    table = :ets.new(:my_table, [type])

    :ets.insert(table, {1, :a})
    :ets.insert(table, [{1, :b}, {1.0, :c}, {1, :b}, {2, :d}])
    :ets.delete(table, 2)

    result =
      {type, :ets.lookup(table, 1), :ets.lookup(table, 1.0), :ets.lookup(table, 2)}

    :ets.delete(table)

    result
  end

  defp use_table_settings(type) do
    table = :ets.new(:my_table, [type, :compressed, {:keypos, 2}, {:read_concurrency, true}])
    :ets.insert(table, [{1, :a}, {2, :b}])

    all_info = :ets.info(table)

    # The other items, like the memory, differ between the client and the server.
    same_items = [
      :compressed,
      :decentralized_counters,
      :heir,
      :keypos,
      :name,
      :named_table,
      :protection,
      :read_concurrency,
      :size,
      :type,
      :write_concurrency
    ]

    result = [
      Keyword.keys(all_info),
      Keyword.take(all_info, same_items),
      :ets.info(table, :owner) == self(),
      :ets.info(table, :fixed),
      :ets.setopts(table, [{:heir, self(), :my_data}, {:protection, :private}]),
      :ets.info(table, :heir) == self(),
      :ets.info(table, :protection),
      :ets.setopts(table, {:heir, :none}),
      :ets.info(table, :heir)
    ]

    :ets.delete(table)

    {type, result, :ets.info(table), :ets.info(table, :size)}
  end

  defp walk_and_delete(table, type) do
    :ets.safe_fixtable(table, true)
    keys = walk_and_delete_keys(table, :ets.first(table))
    :ets.safe_fixtable(table, false)

    maybe_sort(keys, type)
  end

  defp walk_and_delete_keys(_table, :"$end_of_table"), do: []

  # Deletes each key's objects before the walk moves on from it, except for the one with nil.
  defp walk_and_delete_keys(table, key) do
    count = :ets.select_delete(table, [{{key, :_, :"$1"}, [{:is_integer, :"$1"}], [true]}])
    [{key, count} | walk_and_delete_keys(table, :ets.next(table, key))]
  end

  defp walk_table(type) do
    table = :ets.new(:my_table, [type])
    :ets.insert(table, for(key <- 1..20, do: {key, key * key}))
    :ets.insert(table, {3, :x})

    collect = fn object, acc -> [object | acc] end
    folded_left = :ets.foldl(collect, [], table)
    folded_right = :ets.foldr(collect, [], table)

    # The slots of the other types depend on how the keys are hashed.
    slots = if type == :ordered_set, do: read_slots(table, 0), else: []

    :ets.safe_fixtable(table, true)
    keys = take_keys(table, :ets.first(table))
    :ets.safe_fixtable(table, false)

    result =
      {type, maybe_sort(folded_left, type), maybe_sort(folded_right, type), slots,
       maybe_sort(keys, type), :ets.first(table)}

    :ets.delete(table)

    result
  end

  # Goes through a binary, because Dialyzer doesn't let a continuation be taken apart.
  defp with_dead_spec(continuation, spec_index) do
    continuation
    |> :erlang.term_to_binary()
    |> :erlang.binary_to_term()
    |> put_elem(spec_index, make_ref())
  end
end
