defmodule Hologram.Compiler.QueryChains do
  @moduledoc false

  # The queries browser code writes in one piece, read from the code the query macros compiled into
  # and checked when the app is built, so that a mistake in one fails the build at its line rather
  # than its page when it first renders.
  #
  # The macros turn query syntax into data at compile time: `Task |> filter(done == false) |>
  # include(project)` is `Stage.include(Stage.filter(Task, [done: {:==, false}]), [:project])` in the
  # IR. So a chain of stage calls whose innermost source is an entity module spelled out holds its
  # whole query as literals, but for the values pinned in it, which only exist at run time. A pinned
  # value stands in as a `Hologram.Query.Placeholder` wherever the stages take one - a compared value
  # or an operand, a membership list element, a filtered attribute's name, a sort key or direction,
  # an end of a range, a take, skip or page bound, pagination options as a whole - and the stages
  # check everything around it. Anything else that only exists at run time, like a whole predicate
  # list, ends the chain at that step: the steps before it are checked, the rest is left to the check
  # the query meets when it runs (see `Hologram.Component.Derived.QueryCheck`). So whatever a stage
  # refuses here is a real mistake, never a stand-in in a place it can't be, and is shown in the
  # stage's own words.
  #
  # An include is the exception. What it names changes nothing the other stages check, so a pinned
  # one is left out and the chain goes on after it, and a list keeps the entries that are known.
  #
  # A query a module attribute holds is built when its module compiles, so the code holds it as a
  # struct literal wherever the attribute is read. It is a chain's start as an entity module is, with
  # the attribute's own stages already in it, and a chain with no steps where no stage is called on it.
  #
  # A query assembled across variables, helpers or a reduce has no chain with a literal root, and is
  # left to the run-time check.
  #
  # An entity module handed to a database read as it is, with no stage, is a chain too: it reads every
  # row of the type, or the one with the given id.
  #
  # A chain also tells which indexes its query needs, whatever tier runs it. Its shape is the chain as
  # data alone, with nothing of where it is written, and is replayed into the terms the needs come
  # from. Nothing is refused there: a stage that raises gives no term.

  alias Hologram.Commons.PLT
  alias Hologram.Compiler.IR
  alias Hologram.Component.Derived.QueryCheck
  alias Hologram.Query
  alias Hologram.Query.Placeholder
  alias Hologram.Query.Stage
  alias Hologram.Reflection

  @quantifiers [:all, :any, :none]

  @operators [
    :!=,
    :<,
    :<=,
    :==,
    :>,
    :>=,
    :contains,
    :in,
    :not_in,
    :starts_with
  ]

  @search_operators [:contains, :starts_with]

  # The query-building stages by name, with the arities they're called with. Hologram.Query
  # delegates its function stages to Hologram.Query.Stage, which the macros call.
  @stages %{
    count: [1],
    filter: [2, 3],
    include: [2, 3],
    one: [1],
    paginate: [2],
    skip: [2],
    sort: [2, 3],
    take: [2],
    trust: [1]
  }

  @stage_modules [Query, Stage]

  # The field telling that a map literal is a query.
  @struct_field {%IR.AtomType{value: :__struct__}, %IR.AtomType{value: Query}}

  # What becomes of a value nothing is known to read. The line is that of the call it is handed to.
  @unread %{as_is?: false, db_read: nil, line: nil}

  @typedoc """
  One query written as a chain of stage calls: the function of the browser code it is written in,
  what it starts from - an entity module, or the query a module attribute holds - and the entity
  module it reads, each stage up to the first that holds something only known at run time other than
  a pinned value, with its arguments after the query and its line, whether its order is the one it is
  read in, the line of its first call, which a chain cut before any step is told at, and the database
  read it is handed to, if any, with that call's line. A pinned include is no stage of it. A chain
  with no stage call has the line of the call its start is handed to, or of its function clause's head
  when there is none. A bare one is an entity module handed to a database read with no stage.
  """
  @type t :: %{
          bare?: boolean,
          db_read: {:line, non_neg_integer | nil} | nil,
          final_sort?: boolean,
          line: non_neg_integer | nil,
          mfa: mfa,
          root: module,
          start: module | Query.t(),
          steps: [{atom, list, non_neg_integer | nil}]
        }

  @typedoc """
  What a chain reads, without where it is written: what it starts from, and each stage with what it
  was given, the names the query macros saw left out.
  """
  @type shape :: {module | Query.t(), [{atom, list}]}

  @doc """
  Returns the query chains the given function clauses write, outermost first. One nothing else gives
  a line, like a module attribute's query returned as it is, has the line of its clause's head.
  """
  @spec collect([IR.FunctionClause.t()], mfa) :: [t]
  def collect(clauses, mfa) do
    Enum.flat_map(clauses, fn clause ->
      clause
      |> walk_clause(mfa, [])
      |> Enum.reverse()
      |> Enum.map(&%{&1 | line: &1.line || clause.line})
    end)
  end

  @doc """
  Returns the shapes of the given chains, sorted, each once. A chain with no stage on an entity
  module has none, since it reads what its bare type does.
  """
  @spec shapes([t]) :: [shape]
  def shapes(chains) do
    chains
    |> Enum.reject(&(&1.steps == [] and is_atom(&1.start)))
    |> Enum.map(&shape/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Returns the normalized query terms the given shape builds: one after each of its stages, up to
  the first that raises, whatever it raises, led by the term of the query it starts from when a
  module attribute holds it. A shape whose root is no entity type builds none.
  """
  @spec terms(shape) :: [Query.t()]
  def terms({start, stages}) do
    root = root(start)

    cond do
      not Reflection.entity?(root) -> []
      is_atom(start) -> stage_terms(stages, start)
      true -> query_terms(start, stages)
    end
  end

  @doc """
  Raises Hologram.CompileError when the given chain is a query no browser may run: one a stage
  refuses, in the stage's own words, or one `Hologram.Component.Derived.QueryCheck` refuses - over a
  type no rule lets anyone read, filtering or sorting on a server-only attribute, or claiming trust.
  It is located at the call that refused, in the file of the module the chain is written in: a
  check's refusal at the first stage whose query it refuses the same way. A chain whose root is no
  entity type is a call of some other code, and passes.

  Its order is checked only where nothing can sort the query again, or count it, which drops the
  order: a derived field's own query, or one handed straight to `Hologram.DB.read/1`, with no stage
  after the cut that could. Anywhere else, like a query a variable or a helper hands on, a sort on
  a server-only attribute isn't refused here.

  A query handed to `Hologram.DB.read/1` or `Hologram.DB.read/2` is refused too, at that call, when it
  reads a lazy type (see `Hologram.Component.Derived.QueryCheck.lazy_refusal/1`). A bare entity module
  is checked for nothing else.
  """
  @spec validate!(t, PLT.t() | nil) :: :ok
  def validate!(%{root: root} = chain, module_info_plt) do
    if Reflection.entity?(root, module_info_plt) do
      prefixes = built_prefixes(chain)
      {term, last_line} = List.last(prefixes)

      # The whole query decides, since a later stage can drop what an earlier one asked for, like a
      # sort replaced by another. The stage it is told at is the first whose query is refused the
      # same way.
      refusal = if not chain.bare?, do: refusal(term, chain.final_sort?)

      if refusal do
        line = refusal_line(prefixes, refusal, chain.final_sort?, last_line)
        raise_compile_error!(chain.mfa, line, "#{subject(chain.mfa)} #{refusal}")
      end

      validate_db_read!(chain, term)
    end

    :ok
  end

  defp apply_stage!(function, args, mfa, line) do
    apply(Stage, function, args)
  rescue
    error in Hologram.MisuseError ->
      raise_compile_error!(
        mfa,
        line,
        "#{subject(mfa)} builds an invalid query - #{Exception.message(error)}"
      )
  end

  # The query each stage of the chain has built so far, normalized, with the line of that stage -
  # the start alone, at the chain's line, first. A stage's refusal raises here, at its line.
  defp built_prefixes(%{line: chain_line, mfa: mfa, start: start, steps: steps}) do
    start_term = apply_stage!(:normalize, [start], mfa, chain_line)

    {prefixes, _query} =
      Enum.map_reduce(steps, start, fn {function, args, line}, query ->
        built = apply_stage!(function, [query | args], mfa, line)
        {{apply_stage!(:normalize, [built], mfa, line), line}, built}
      end)

    [{start_term, chain_line} | prefixes]
  end

  defp refusal_line(prefixes, refusal, final_sort?, last_line) do
    Enum.find_value(prefixes, last_line, fn {prefix, line} ->
      if refusal(prefix, final_sort?) == refusal, do: line
    end)
  end

  defp refusal(term, true = _final_sort?), do: QueryCheck.refusal(term)

  defp refusal(term, false = _final_sort?), do: QueryCheck.refusal(%{term | sort: []})

  # The chain a query's start and the steps called on it make, for the given reader of its value.
  defp chain(start, steps, mfa, reader) do
    %{
      bare?: false,
      db_read: reader.db_read,
      final_sort?: reader.as_is?,
      line: reader.line,
      mfa: mfa,
      root: root(start),
      start: start,
      steps: steps
    }
  end

  # The steps of a chain, innermost first: each stage call's arguments after the query, as terms,
  # up to the first call holding something a stand-in can't take, without the pinned includes - and
  # the calls from that one on, which are left unread.
  defp chain_steps(calls, steps \\ [])

  defp chain_steps([], steps), do: {Enum.reverse(steps), []}

  defp chain_steps([call | rest] = calls, steps) do
    [_query | args] = call.args

    case step_args(call.function, args) do
      {:ok, terms} -> chain_steps(rest, [{call.function, terms, call.line} | steps])
      :left_out -> chain_steps(rest, steps)
      :cut -> {Enum.reverse(steps), calls}
    end
  end

  # Alternatives are told by their shape, as the stages tell them: a list of lists. Any other list
  # is a membership in an attribute of the same name.
  defp entry(%IR.TupleType{
         data: [%IR.AtomType{value: :or}, %IR.ListType{data: alternatives} = value]
       }) do
    if Enum.all?(alternatives, &is_struct(&1, IR.ListType)) do
      {:or, Enum.map(alternatives, &predicates!/1)}
    else
      comparison_entry(:or, value)
    end
  end

  # A quantifier is told by its shape, as the stages tell it (see quantifier_value?/1 in
  # Hologram.Query.Stage): a source - a list of relationships, or one read on a row above - and a
  # list of predicates. Any other value is a comparison of an attribute of the same name.
  defp entry(%IR.TupleType{
         data: [
           %IR.AtomType{value: quantifier},
           %IR.TupleType{data: [source, %IR.ListType{} = predicates]}
         ]
       })
       when quantifier in @quantifiers and
              (is_struct(source, IR.ListType) or
                 (is_struct(source, IR.TupleType) and length(source.data) == 3 and
                    is_struct(hd(source.data), IR.AtomType) and
                    hd(source.data).value == :outer)) do
    {quantifier, {literal!(source), predicates!(predicates)}}
  end

  # An alternative or a quantifier whose value only the run knows has a shape the build can't read -
  # a list of alternatives, a source with its condition - so a stand-in can't take its place. An
  # attribute of the same name compared with a literal or through an operator is read as any
  # attribute's comparison is.
  defp entry(%IR.TupleType{data: [%IR.AtomType{value: name}, value]})
       when name == :or or name in @quantifiers do
    comparison_entry(name, value)
  end

  defp entry(%IR.TupleType{data: [name, value]}) do
    name_term =
      case literal(name) do
        {:ok, term} -> term
        :error -> placeholder(name)
      end

    {name_term, membership_value(value)}
  end

  defp entry(_ir), do: throw(:cut)

  defp comparison_entry(name, value) do
    if literal(value) == :error and not operator_value_ir?(value) do
      throw(:cut)
    else
      {name, value(value)}
    end
  end

  # The entries of a pinned include spec that are known, if any.
  defp known_includes!(%IR.ListType{data: entries}) do
    known_terms =
      Enum.flat_map(entries, fn entry ->
        case literal(entry) do
          {:ok, term} -> [term]
          :error -> []
        end
      end)

    if known_terms == [], do: throw(:left_out), else: known_terms
  end

  defp known_includes!(_spec), do: throw(:left_out)

  # A literal IR node as the term it spells, or :error for one only known at run time.
  defp literal(%IR.AtomType{value: value}), do: {:ok, value}

  defp literal(%IR.FloatType{value: value}), do: {:ok, value}

  defp literal(%IR.IntegerType{value: value}), do: {:ok, value}

  defp literal(%IR.StringType{value: value}), do: {:ok, value}

  defp literal(%IR.ListType{data: data}), do: literals(data, &Function.identity/1)

  defp literal(%IR.TupleType{data: data}), do: literals(data, &List.to_tuple/1)

  defp literal(%IR.MapType{data: pairs}) do
    pairs
    |> Enum.flat_map(fn {key, value} -> [key, value] end)
    |> literals(fn terms ->
      terms
      |> Enum.chunk_every(2)
      |> Map.new(fn [key, value] -> {key, value} end)
    end)
  end

  # A struct literal a value is written as, like a range, compiles to a call of its module's
  # __struct__/1 with the fields.
  defp literal(%IR.RemoteFunctionCall{
         module: %IR.AtomType{value: module},
         function: :__struct__,
         args: [fields]
       }) do
    with {:ok, pairs} <- literal(fields),
         true <- Keyword.keyword?(pairs) do
      {:ok, struct!(module, pairs)}
    else
      _not_literal -> :error
    end
  rescue
    _error -> :error
  end

  # A pinned literal.
  defp literal(%IR.RemoteFunctionCall{
         module: %IR.AtomType{value: Stage},
         function: :pinned_value,
         args: [value]
       }) do
    literal(value)
  end

  defp literal(_ir), do: :error

  defp literal!(ir) do
    case literal(ir) do
      {:ok, term} -> term
      :error -> throw(:cut)
    end
  end

  defp literals(irs, build) do
    collected =
      Enum.reduce_while(irs, {:ok, []}, fn ir, {:ok, acc} ->
        case literal(ir) do
          {:ok, term} -> {:cont, {:ok, [term | acc]}}
          :error -> {:halt, :error}
        end
      end)

    case collected do
      {:ok, reversed_terms} ->
        terms = Enum.reverse(reversed_terms)
        {:ok, build.(terms)}

      :error ->
        :error
    end
  end

  # A stand-in for what only the run knows, named after the variable it reads when it is one.
  defp placeholder(%IR.RemoteFunctionCall{
         module: %IR.AtomType{value: Stage},
         function: :pinned_value,
         args: [value]
       }) do
    placeholder(value)
  end

  defp placeholder(%IR.Variable{name: name}), do: %Placeholder{name: name}

  defp placeholder(_ir), do: %Placeholder{name: :pinned}

  # What a membership is written in, bare or under its operator: a range with an end only the run
  # knows as one holding a stand-in there, and any other value as value/1 reads it.
  defp membership_value(ir) do
    case pinned_range(ir) do
      {:ok, range} -> range
      :error -> value(ir)
    end
  end

  defp module_ir?(%IR.AtomType{value: value}), do: value not in [nil, true, false]

  defp module_ir?(_ir), do: false

  # A range with an end only the run knows. Built as the struct, since Range.new/2 takes integers
  # alone. One with a step other than 1 or an end that is a literal of another type is no range the
  # stages could check, so it is an :error, and left to the run like any other pinned value.
  defp pinned_range(%IR.RemoteFunctionCall{
         module: %IR.AtomType{value: Range},
         function: :new,
         args: [first, last | step]
       })
       when step in [[], [%IR.IntegerType{value: 1}]] do
    ends = [value_or_placeholder(first), value_or_placeholder(last)]

    if Enum.any?(ends, &is_struct(&1, Placeholder)) and
         Enum.all?(ends, &(is_integer(&1) or is_struct(&1, Placeholder))) do
      [first_term, last_term] = ends
      {:ok, %Range{first: first_term, last: last_term, step: 1}}
    else
      :error
    end
  end

  defp pinned_range(%IR.RemoteFunctionCall{
         module: %IR.AtomType{value: Stage},
         function: :pinned_value,
         args: [value]
       }) do
    pinned_range(value)
  end

  defp pinned_range(_ir), do: :error

  defp predicates!(%IR.ListType{data: entries}), do: Enum.map(entries, &entry/1)

  defp predicates!(_ir), do: throw(:cut)

  # The query a module attribute expands to: a struct literal spelling every field. A struct written
  # in place is a call of its module's __struct__/1 instead (see literal/1), and is no such query.
  defp query_literal(%IR.MapType{data: fields} = ir) do
    with true <- @struct_field in fields,
         {:ok, %Query{entity: entity} = query} <- literal(ir),
         true <- is_atom(entity) and entity not in [nil, true, false],
         true <- Map.keys(query) == Map.keys(%Query{entity: entity}) do
      {:ok, query}
    else
      _no_query -> :error
    end
  end

  defp query_literal(_ir), do: :error

  # The normalized term of the given query, and those of the stages called on it.
  defp query_terms(query, stages) do
    term = Stage.normalize(query)

    [term | stage_terms(stages, query)]
  rescue
    _error -> []
  end

  defp raise_compile_error!({module, _function, _arity}, line, message) do
    raise Hologram.CompileError,
      message: message,
      file: Reflection.source_path(module),
      line: line
  end

  defp reorders?(calls), do: Enum.any?(calls, &(&1.function in [:count, :sort]))

  defp root(%Query{entity: entity}), do: entity

  defp root(module), do: module

  # The calls of a chain from its innermost outwards, and its root - what the innermost call's query
  # is.
  defp unwind(%IR.RemoteFunctionCall{args: [query | _args]} = call, calls) do
    if stage_call?(query), do: unwind(query, [call | calls]), else: {query, [call | calls]}
  end

  # The arguments after the first are what the query macros saw, which only a refusal names.
  defp shape(%{start: start, steps: steps}) do
    {start, Enum.map(steps, fn {function, args, _line} -> {function, Enum.take(args, 1)} end)}
  end

  defp sort_entry(%IR.AtomType{value: key}), do: key

  defp sort_entry(%IR.TupleType{data: [key, direction]}) do
    {value_or_placeholder(key), value_or_placeholder(direction)}
  end

  defp sort_entry(ir), do: value_or_placeholder(ir)

  defp stage_call?(%IR.RemoteFunctionCall{
         module: %IR.AtomType{value: module},
         function: function,
         args: args
       })
       when module in @stage_modules do
    length(args) in Map.get(@stages, function, [])
  end

  defp stage_call?(_ir), do: false

  # Code only the server runs isn't checked, so a stage in it may raise anything, and the build goes
  # on.
  defp stage_terms([], _query), do: []

  defp stage_terms([{function, args} | rest], query) do
    Stage
    |> apply(function, [query | args])
    |> query_terms(rest)
  rescue
    _error -> []
  end

  # What a chain with the given root starts from, or :error for one only known at run time.
  defp start(ir) do
    if module_ir?(ir), do: {:ok, ir.value}, else: query_literal(ir)
  end

  defp step_args(function, args) do
    {:ok, step_terms(function, args)}
  catch
    result when result in [:cut, :left_out] -> result
  end

  defp step_terms(:filter, [predicates | hints]), do: [predicates!(predicates) | literals!(hints)]

  # An include written empty stays, so that the stage refuses it.
  defp step_terms(:include, [spec | hints]) do
    spec_term =
      case literal(spec) do
        {:ok, term} -> term
        :error -> known_includes!(spec)
      end

    [spec_term | literals!(hints)]
  end

  defp step_terms(:sort, [%IR.AtomType{value: key} | hints]), do: [key | literals!(hints)]

  defp step_terms(:sort, [%IR.ListType{data: entries} | hints]) do
    [Enum.map(entries, &sort_entry/1) | literals!(hints)]
  end

  defp step_terms(:sort, [spec | hints]), do: [value_or_placeholder(spec) | literals!(hints)]

  defp step_terms(:paginate, [%IR.ListType{data: options}]) do
    [
      Enum.map(options, fn
        %IR.TupleType{data: [%IR.AtomType{value: name}, value]} ->
          {name, value_or_placeholder(value)}

        _option ->
          throw(:cut)
      end)
    ]
  end

  # Options only the run knows as a whole are a page and a size only it knows.
  defp step_terms(:paginate, [options]) do
    case literal(options) do
      {:ok, term} ->
        [term]

      :error ->
        placeholder = placeholder(options)
        [[page: placeholder, size: placeholder]]
    end
  end

  defp step_terms(function, [bound]) when function in [:skip, :take] do
    [value_or_placeholder(bound)]
  end

  defp step_terms(_function, args), do: literals!(args)

  defp literals!(irs), do: Enum.map(irs, &literal!/1)

  # A filter's value: a literal, an operator with its operand, a membership list of literals and
  # stand-ins, or a stand-in for one only the run knows.
  # Any pair starting with an atom is an operator tuple to the stages, which refuse an unknown one,
  # except an attribute reference.
  defp value(%IR.TupleType{data: [%IR.AtomType{value: :in}, operand]}) do
    {:in, membership_value(operand)}
  end

  defp value(%IR.TupleType{data: [%IR.AtomType{value: operator}, operand]})
       when operator != :attribute do
    {operator, value(operand)}
  end

  # A search with options only the run knows is checked as one without any, since the stages ask the
  # same of its attribute and its term in every mode.
  defp value(%IR.TupleType{data: [%IR.AtomType{value: operator}, operand, opts]})
       when operator in @search_operators do
    case literal(opts) do
      {:ok, opts_term} -> {operator, value(operand), opts_term}
      :error -> {operator, value(operand)}
    end
  end

  # A list mixing operators with stand-ins is one stand-in: a stand-in there may be an operator or a
  # plain value, and the stages take a list of only one kind.
  defp value(%IR.ListType{data: elements} = ir) do
    case literal(ir) do
      {:ok, term} -> term
      :error -> list_value(Enum.map(elements, &value/1), ir)
    end
  end

  # A list or a tuple written under a pin is judged by what it holds, as one written without it is.
  defp value(%IR.RemoteFunctionCall{
         module: %IR.AtomType{value: Stage},
         function: :pinned_value,
         args: [value]
       }) do
    value(value)
  end

  defp value(ir), do: value_or_placeholder(ir)

  defp list_value(values, ir) do
    if Enum.any?(values, &operator_value?/1) and Enum.any?(values, &is_struct(&1, Placeholder)) do
      placeholder(ir)
    else
      values
    end
  end

  defp operator_value_ir?(%IR.TupleType{data: [%IR.AtomType{value: operator}, _operand]}),
    do: operator in @operators

  defp operator_value_ir?(%IR.TupleType{data: [%IR.AtomType{value: operator}, _operand, _opts]}),
    do: operator in @search_operators

  defp operator_value_ir?(_ir), do: false

  defp operator_value?({operator, _operand}) when operator in @operators, do: true

  defp operator_value?({operator, _operand, _opts}) when operator in @search_operators, do: true

  defp operator_value?(_value), do: false

  defp value_or_placeholder(ir) do
    case literal(ir) do
      {:ok, term} -> term
      :error -> placeholder(ir)
    end
  end

  # A chain cut before a stage that can sort the query again or count it is judged without its sort.
  # No stage takes back its type, its filter or its includes: a count keeps them in its term, which
  # the read is refused by when it runs.
  defp validate_db_read!(%{db_read: {:line, line}, mfa: mfa} = chain, term) do
    read_term = if chain.final_sort?, do: term, else: %{term | sort: []}

    if refusal = QueryCheck.lazy_refusal(read_term) do
      raise_compile_error!(mfa, line, "#{subject(mfa)} #{refusal}")
    end
  end

  defp validate_db_read!(_chain, _term), do: :ok

  # A component's or a page's derived field is spelled by its name, the function its body is hoisted
  # into an implementation detail.
  defp subject({module, function, _arity} = mfa) do
    case Atom.to_string(function) do
      "__derived_" <> rest when rest != "_" ->
        name = String.trim_trailing(rest, "__")
        "derived field :#{name} in #{Reflection.module_name(module)}"

      _name ->
        "the query in #{Exception.format_mfa(module, elem(mfa, 1), elem(mfa, 2))}"
    end
  end

  defp walk(
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: Hologram.DB},
           function: :read,
           args: [query]
         } = call,
         mfa,
         acc
       ) do
    walk_value(query, mfa, acc, %{as_is?: true, db_read: {:line, call.line}, line: call.line})
  end

  defp walk(
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: Hologram.DB},
           function: :read,
           args: [entity_type, id]
         } = call,
         mfa,
         acc
       ) do
    id_acc = walk(id, mfa, acc)

    walk_value(entity_type, mfa, id_acc, %{
      @unread
      | db_read: {:line, call.line},
        line: call.line
    })
  end

  defp walk(%IR.RemoteFunctionCall{} = call, mfa, acc) do
    if stage_call?(call) do
      walk_query(call, mfa, acc, @unread)
    else
      walk_args(call, mfa, walk(call.module, mfa, acc))
    end
  end

  defp walk(%IR.LocalFunctionCall{} = call, mfa, acc), do: walk_args(call, mfa, acc)

  defp walk(%IR.AnonymousFunctionCall{} = call, mfa, acc) do
    walk_args(call, mfa, walk(call.function, mfa, acc))
  end

  # A pattern builds no query: a module attribute's query in one is only matched against.
  defp walk(%clause_type{} = clause, mfa, acc)
       when clause_type in [IR.Clause, IR.FunctionClause, IR.TryCatchClause] do
    walk([clause.guards, clause.body], mfa, acc)
  end

  defp walk(%IR.MatchOperator{right: right}, mfa, acc), do: walk(right, mfa, acc)

  defp walk(%IR.WithMatchClause{} = clause, mfa, acc) do
    walk([clause.guards, clause.expression], mfa, acc)
  end

  defp walk(%IR.MapType{} = ir, mfa, acc), do: walk_unstaged(ir, mfa, acc, @unread)

  defp walk(list, mfa, acc) when is_list(list), do: Enum.reduce(list, acc, &walk(&1, mfa, &2))

  defp walk(map, mfa, acc) when is_map(map) do
    map
    |> Map.values()
    |> walk(mfa, acc)
  end

  defp walk(tuple, mfa, acc) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> walk(mfa, acc)
  end

  defp walk(_ir, _mfa, acc), do: acc

  defp walk_args(call, mfa, acc) do
    Enum.reduce(call.args, acc, &walk_value(&1, mfa, &2, %{@unread | line: call.line}))
  end

  # A derived field's body is the query the field reads, so the chain it ends with is read as is.
  defp walk_clause(
         %IR.FunctionClause{body: %IR.Block{expressions: expressions}} = clause,
         mfa,
         acc
       )
       when expressions != [] do
    guards_acc = walk(clause.guards, mfa, acc)

    walk_tail(expressions, mfa, guards_acc, %{@unread | as_is?: derived_body?(mfa)})
  end

  defp walk_clause(clause, mfa, acc), do: walk(clause, mfa, acc)

  # A block's value is its last expression's: a derived field's body of several expressions is a
  # block inside the clause's own.
  defp walk_tail(expressions, mfa, acc, reader) do
    {init, [tail]} = Enum.split(expressions, -1)

    walk_value(tail, mfa, walk(init, mfa, acc), reader)
  end

  # A value, with what reads it (see walk_query/4). A block's, case's, cond's, with's or try's is the
  # value of the expression or clause body it ends with - an if, unless, && and || are cases here -
  # while what picks the clause is a value like any other. A try with else clauses hands its body's
  # value to them, and its after block's value is never the try's.
  defp walk_value(
         %IR.Block{expressions: [_expression | _expressions] = expressions},
         mfa,
         acc,
         reader
       ) do
    walk_tail(expressions, mfa, acc, reader)
  end

  defp walk_value(%IR.Case{condition: condition, clauses: clauses}, mfa, acc, reader) do
    walk_clauses(clauses, mfa, walk(condition, mfa, acc), reader)
  end

  defp walk_value(%IR.Cond{clauses: clauses}, mfa, acc, reader) do
    Enum.reduce(clauses, acc, fn clause, clause_acc ->
      walk_value(clause.body, mfa, walk(clause.condition, mfa, clause_acc), reader)
    end)
  end

  defp walk_value(%IR.With{} = with_ir, mfa, acc, reader) do
    body_acc = walk_value(with_ir.body, mfa, walk(with_ir.clauses, mfa, acc), reader)

    walk_clauses(with_ir.else_clauses, mfa, body_acc, reader)
  end

  defp walk_value(%IR.Try{} = try_ir, mfa, acc, reader) do
    after_acc = walk(try_ir.after_block, mfa, acc)

    body_acc =
      if try_ir.else_clauses == [] do
        walk_value(try_ir.body, mfa, after_acc, reader)
      else
        walk_clauses(try_ir.else_clauses, mfa, walk(try_ir.body, mfa, after_acc), reader)
      end

    catch_acc = walk_clauses(try_ir.catch_clauses, mfa, body_acc, reader)

    Enum.reduce(try_ir.rescue_clauses, catch_acc, &walk_value(&1.body, mfa, &2, reader))
  end

  # A match's value is its right-hand side's.
  defp walk_value(%IR.MatchOperator{right: right}, mfa, acc, reader) do
    walk_value(right, mfa, acc, reader)
  end

  defp walk_value(ir, mfa, acc, reader), do: walk_query(ir, mfa, acc, reader)

  # The clauses of a case, a with's or a try's else or a try's catch: the body of each is the value.
  defp walk_clauses(clauses, mfa, acc, reader) do
    Enum.reduce(clauses, acc, fn clause, clause_acc ->
      walk_value(clause.body, mfa, walk(clause.guards, mfa, clause_acc), reader)
    end)
  end

  defp derived_body?({_module, function, _arity}) do
    case Atom.to_string(function) do
      "__derived_" <> rest -> rest != "_"
      _name -> false
    end
  end

  # A query and what reads it: as it is, when nothing can sort it again once it is built, and the
  # database read it is handed to, whatever stages come between.
  defp walk_query(ir, mfa, acc, reader) do
    if stage_call?(ir) do
      {root, calls} = unwind(ir, [])
      root_reader = %{reader | line: hd(calls).line}

      acc =
        case start(root) do
          {:ok, start} ->
            {steps, unread_calls} = chain_steps(calls)
            as_is? = reader.as_is? and not reorders?(unread_calls)
            [chain(start, steps, mfa, %{root_reader | as_is?: as_is?}) | acc]

          :error ->
            # A chain built on a case's or a block's value reads that value as the chain does, unless
            # a stage of the chain can sort it again.
            as_is? = reader.as_is? and not reorders?(calls)
            walk_value(root, mfa, acc, %{root_reader | as_is?: as_is?})
        end

      Enum.reduce(calls, acc, fn %{args: [_query | args]}, inner_acc ->
        walk(args, mfa, inner_acc)
      end)
    else
      walk_unstaged(ir, mfa, acc, reader)
    end
  end

  # A module attribute's query is a chain wherever it stands, and an entity module only where the
  # database reads it.
  defp walk_unstaged(%IR.MapType{data: fields} = ir, mfa, acc, reader) do
    case query_literal(ir) do
      {:ok, query} -> [chain(query, [], mfa, reader) | acc]
      :error -> walk(fields, mfa, acc)
    end
  end

  defp walk_unstaged(ir, mfa, acc, reader) do
    if reader.db_read != nil and module_ir?(ir) do
      [%{chain(ir.value, [], mfa, reader) | bare?: true} | acc]
    else
      walk(ir, mfa, acc)
    end
  end
end
