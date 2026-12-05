defmodule Hologram.Entity.DerivedExpressionTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Entity.DerivedExpression

  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module53
  alias Hologram.Test.Fixtures.Entity.Derived.Module3

  @stages [count: 1, filter: 2, include: 2, one: 1, skip: 2, sort: 2, take: 2]

  @field "derived field :unread_count in MyApp.Channel"

  @vocabulary_reason "a derived field is query vocabulary, evaluated by the database - Elixir over a row is a plain def in the module, called where the row is used"

  # Returns the module the code defines. A test defines it anew for each of its cases, and the warning
  # of that is dropped.
  defp define_module(code) do
    {{{:module, module, _binary, _result}, _binding}, _diagnostics} =
      Code.with_diagnostics(fn -> Code.eval_string(code) end)

    module
  end

  # The code of the definition function the given lowered body ends up in, on one line.
  defp emitted(lowered_body) do
    lowered_body
    |> qualify_stages()
    |> Macro.to_string()
    |> String.replace(~r/\(\s+/, "(")
    |> String.replace(~r/\s+\)/, ")")
    |> String.replace(~r/\s+/, " ")
  end

  defp env do
    %{
      __ENV__
      | file: Path.join(File.cwd!(), "lib/my_app/channel.ex"),
        line: 7,
        module: MyApp.Channel
    }
  end

  # The given code as a refusal spells it.
  defp formatted(code) do
    code
    |> Code.string_to_quoted!()
    |> Macro.to_string()
  end

  # The module defines every function its body calls but query/1, which can't stand beside
  # query(...), those named like a query stage, which would win over it, and those it imports, which
  # it can't define too, unless told otherwise.
  defp lower(code, opts \\ []) do
    definition = Code.string_to_quoted!(code, line: 12)
    env = Keyword.get(opts, :env, env())
    end_env = Keyword.get(opts, :end_env, env)

    defines? =
      Keyword.get(opts, :defines?, fn function ->
        function not in [{:query, 1} | @stages] and
          Macro.Env.lookup_import(env, function) == [] and
          Macro.Env.lookup_import(end_env, function) == []
      end)

    attribute_values = Keyword.get(opts, :attribute_values, %{})

    function(:unread_count, definition, env, end_env, defines?, attribute_values)
  end

  describe "function/6" do
    test "returns the names the head binds" do
      {names, _body, _builder_call?} = lower("fn channel, last_read_at -> channel end")

      assert names == [:channel, :last_read_at]
    end

    test "reports a query builder called as the whole body" do
      {_names, _body, builder_call?} =
        lower("fn channel -> MyApp.Queries.unread_messages(channel) end")

      assert builder_call?
    end

    test "reports a query builder called as a pipe step" do
      {_names, _body, builder_call?} =
        lower("fn channel -> channel.messages |> MyApp.Queries.unread() |> take(5) end")

      assert builder_call?
    end

    test "reports a query builder called as a stage's source" do
      {_names, _body, builder_call?} =
        lower("fn channel -> count(MyApp.Queries.recent(channel.messages)) end")

      assert builder_call?
    end

    test "reports a local call that is no query stage as a query builder of the module's own" do
      {_names, _body, builder_call?} = lower("fn messages -> recent(messages) end")

      assert builder_call?
    end

    test "reports a zero-arity local call as a query builder of the module's own" do
      {_names, _body, builder_call?} = lower("fn -> featured() end")

      assert builder_call?
    end

    test "reports a local call the module imports from another module of the project as a query builder" do
      env = %{env() | functions: [{Module53, [member_messages: 1]}]}

      {_names, body, builder_call?} = lower("fn member -> member_messages(member) end", env: env)

      assert builder_call?

      assert Macro.to_string(body) ==
               normalize_newlines("""
               #{inspect(Module53)}.member_messages(
                 Derived.field(MyApp.Channel, [:member])
               )\
               """)
    end

    test "reports no query builder for a module attribute holding a map" do
      {_names, body, builder_call?} =
        lower("fn -> @limits end", attribute_values: %{limits: %{low: 1}})

      refute builder_call?
      assert Macro.to_string(body) == "%{low: 1}"
    end

    test "reports no query builder for a signed number" do
      {_names, _body, builder_call?} = lower("fn -> -1 end")

      refute builder_call?
    end

    test "reports a query builder called in a branch of if" do
      for code <- [
            "fn score, messages -> query(if score > 1, do: take(recent(messages), 1), else: messages) end",
            "fn score, messages -> query(if score > 1, do: messages, else: take(recent(messages), 1)) end"
          ] do
        {_names, _body, builder_call?} = lower(code)

        assert builder_call?
      end
    end

    test "reports a query builder called in an operand of <>" do
      {_names, _body, builder_call?} =
        lower("fn name, messages -> query(name <> count(MyApp.Queries.recent(messages))) end")

      assert builder_call?
    end

    test "reports no query builder for a body of stages" do
      {_names, _body, builder_call?} = lower("fn messages -> count(messages) end")

      refute builder_call?
    end

    test "takes a negative number pinned in a query" do
      {names, _body, _builder_call?} =
        lower("fn messages -> filter(messages, position > ^-1) end")

      assert names == [:messages]
    end

    test "reads a module attribute as the value given for it" do
      attribute_values = %{high: 5, kinds: [:a, :b], label: "top"}

      {_names, body, _builder_call?} =
        lower("fn score, kind -> query(if score > ^@high and kind in ^@kinds, do: ^@label) end",
          attribute_values: attribute_values
        )

      assert Macro.to_string(body) ==
               normalize_newlines("""
               Derived.if_value(
                 Derived.condition(MyApp.Channel, score: {:>, 5}, kind: {:in, [:a, :b]}),
                 "top",
                 nil
               )\
               """)
    end

    test "reads a module attribute pinned in a query as the value given for it" do
      {_names, body, _builder_call?} =
        lower("fn messages -> take(messages, ^@limit) end", attribute_values: %{limit: 3})

      assert Macro.to_string(body) ==
               "take(Derived.field(MyApp.Channel, [:messages]), ^3)"
    end

    test "names a backfill word a body calls" do
      code = """
      defmodule Hologram.Test.Fixtures.Entity.DerivedBackfillWord do
        use Hologram.Entity

        attribute :name, :string, optional: true

        derived :label, :string, fn name -> coalesce(name, "x") end
      end
      """

      expected_msg =
        "nofile:6: derived field :label in Hologram.Test.Fixtures.Entity.DerivedBackfillWord calls coalesce/2 - #{@vocabulary_reason} - if you meant the query word coalesce, it works only in a migration's backfill: for now"

      assert_error Hologram.CompileError, expected_msg, fn -> Code.eval_string(code) end
    end

    test "says inverse/2 is reserved when an entity using Hologram.DB calls its own" do
      code = """
      defmodule Hologram.Test.Fixtures.Entity.DerivedReservedInverse do
        use Hologram.Entity
        use Hologram.DB

        attribute :name, :string, optional: true

        derived :label, :string, fn name ->
          inverse(name, 1)
        end

        def inverse(set, _attribute), do: set
      end
      """

      assert_error Hologram.CompileError,
                   "nofile:8: inverse/2 is reserved for a query word Hologram doesn't have yet - if this is your own function, rename it",
                   fn -> Code.eval_string(code) end
    end

    test "says sum/2 and average/2 are reserved when an entity using Hologram.DB calls its own" do
      for name <- ["average", "sum"] do
        code = """
        defmodule Hologram.Test.Fixtures.Entity.DerivedReserved#{Macro.camelize(name)} do
          use Hologram.Entity
          use Hologram.DB

          attribute :name, :string, optional: true

          derived :label, :string, fn name -> #{name}(name, 1) end

          def #{name}(set, _attribute), do: set
        end
        """

        assert_error Hologram.CompileError,
                     "nofile:7: #{name}/2 is reserved for a query word Hologram doesn't have yet - if this is your own function, rename it",
                     fn -> Code.eval_string(code) end
      end
    end

    test "names the import when a reserved name is imported beside use Hologram.DB" do
      code = """
      defmodule Hologram.Test.Fixtures.Entity.ReservedSumSource do
        def sum(a, b), do: {a, b}
      end

      defmodule Hologram.Test.Fixtures.Entity.DerivedReservedImport do
        use Hologram.Entity
        use Hologram.DB

        import Hologram.Test.Fixtures.Entity.ReservedSumSource, only: [sum: 2]

        attribute :name, :string, optional: true

        derived :label, :string, fn name -> sum(name, 1) end
      end
      """

      assert_error Hologram.CompileError,
                   "nofile:13: derived field :label in Hologram.Test.Fixtures.Entity.DerivedReservedImport calls sum/2, imported from Hologram.Test.Fixtures.Entity.ReservedSumSource, which is reserved for a query word by use Hologram.DB - rename the function or leave it out of the import",
                   fn -> Code.eval_string(code) end
    end

    test "says most_common/2 is reserved once when an entity using Hologram.DB calls its own" do
      code = """
      defmodule Hologram.Test.Fixtures.Entity.DerivedReservedMostCommon do
        use Hologram.Entity
        use Hologram.DB

        attribute :name, :string, optional: true

        derived :label, :string, fn name -> most_common(name, 1) end

        def most_common(set, _attribute), do: set
      end
      """

      assert_error Hologram.CompileError,
                   ~r/most_common\/2 is reserved - if you meant the query word most_common, it works only in a migration's backfill: for now - if this is your own function, rename it$/,
                   fn -> Code.eval_string(code) end
    end

    test "names a backfill word whose argument no field binds" do
      assert_error Hologram.CompileError,
                   ~r/name is not an argument .* if you meant the query word most_common, it works only/,
                   fn -> lower("fn tags -> tags |> most_common(name) end") end
    end

    test "raises on a local binding" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} binds n - a derived field's body is one expression, with nothing bound along the way"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn messages -> (n = count(messages); n) end")
      end
    end

    test "raises on a call into Elixir's own modules" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} calls String.capitalize/1 - #{@vocabulary_reason}"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn name -> String.capitalize(name) end")
      end
    end

    test "raises on a call into an Erlang module" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} calls :math.pow/2 - #{@vocabulary_reason}"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn score -> :math.pow(score, 2) end")
      end
    end

    test "raises at its line on a call into Elixir's own modules in a multi-line body" do
      expected_msg =
        "lib/my_app/channel.ex:13: #{@field} calls String.capitalize/1 - #{@vocabulary_reason}"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("""
        fn name ->
          String.capitalize(name)
        end
        """)
      end
    end

    test "raises on a call into Elixir's own modules in a condition" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} calls String.length/1 - #{@vocabulary_reason}"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn score, nickname -> query(score > String.length(nickname)) end")
      end
    end

    test "raises on a call on what is no module" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} calls score.round/1 - #{@vocabulary_reason}"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn score -> score.round(1) end")
      end
    end

    test "raises on a query stage called through its module" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} calls Hologram.Query.count/1 - a derived field calls the query stages unqualified: count(...)"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn messages -> Hologram.Query.count(messages) end")
      end
    end

    test "raises on a local call into Kernel" do
      expected_msg = "lib/my_app/channel.ex:12: #{@field} calls length/1 - #{@vocabulary_reason}"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn messages -> length(messages) end")
      end
    end

    test "raises on a query function the module imports that is no stage a derived body calls" do
      env = %{env() | functions: [{Hologram.Query, [trust: 1]}]}

      expected_msg = "lib/my_app/channel.ex:12: #{@field} calls trust/1 - #{@vocabulary_reason}"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn messages -> trust(messages) end", env: env)
      end
    end

    test "raises on a query builder the module imports where a value goes" do
      env = %{env() | functions: [{Module53, [capitalized: 1]}]}

      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} calls #{inspect(Module53)}.capitalized/1 where a value goes - a call to another module builds a query, so it stands where a query goes"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn name -> query(name <> capitalized(name)) end", env: env)
      end
    end

    test "raises on a query builder the module imports compared with a field" do
      env = %{env() | functions: [{Module53, [constant: 0]}]}

      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} calls #{inspect(Module53)}.constant/0 where a value goes - a call to another module builds a query, so it stands where a query goes"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn score -> query(score == constant()) end", env: env)
      end
    end

    test "raises on a query builder where a value goes" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} calls MyApp.Queries.label/1 where a value goes - a call to another module builds a query, so it stands where a query goes"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn name, channel -> query(name <> MyApp.Queries.label(channel)) end")
      end
    end

    test "raises on a query of an entity type" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} reads MyApp.Message - a derived field's query starts from a relationship of the row, so write it through an argument"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn -> count(MyApp.Message) end")
      end
    end

    test "raises on what an argument of an undefined function holds before the call itself" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} calls String.upcase/1 - #{@vocabulary_reason}"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn name -> recent(String.upcase(name)) end", defines?: fn _function -> false end)
      end
    end

    test "raises on a sigil" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} uses the sigil ~w - #{@vocabulary_reason}"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn -> ~w(a b) end")
      end
    end

    test "raises on case" do
      expected_msg = "lib/my_app/channel.ex:12: #{@field} uses case - #{@vocabulary_reason}"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn score -> case score do 1 -> :one end end")
      end
    end

    test "raises on a comparison of what is no field" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} compares count(messages) - compare a derived field instead: declare count(messages) as one and read it here"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn messages -> query(count(messages) > 5) end")
      end
    end

    test "raises on a value on the left of a comparison" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} compares 0 on the left - a comparison reads a field on its left and what it is compared with on its right: score > 0"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn score -> query(0 < score) end")
      end
    end

    test "turns a comparison with a value on its left the other way round in the refusal" do
      for {comparison, turned} <- [
            {"@limit == score", ": score == ^@limit"},
            {"@limit != score", ": score != ^@limit"},
            {"@limit < score", ": score > ^@limit"},
            {"@limit <= score", ": score >= ^@limit"},
            {"@limit > channel.score", ": channel.score < ^@limit"},
            {"@limit >= score", ": score <= ^@limit"},
            {"@limit < 5", ""},
            {"@limit < other", ""},
            {"@limit in [1, 2]", ""}
          ] do
        [left | _rest] = String.split(comparison)

        expected_msg =
          "lib/my_app/channel.ex:12: #{@field} compares #{left} on the left - a comparison reads a field on its left and what it is compared with on its right#{turned}"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn score, channel -> query(#{comparison}) end", attribute_values: %{limit: 3})
        end
      end
    end

    test "raises on a comparison with what is no value or field" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} compares with count(messages) - the other side of a comparison is a value, a ^@attribute or a field"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn score, messages -> query(score > count(messages)) end")
      end
    end

    test "raises on a field compared with itself" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} compares score with itself, which is always false"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn score -> query(score > score) end")
      end
    end

    test "raises on a field compared with itself by an ordering operator taking equality" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} compares score with itself, which only says score isn't nil - write score != nil"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn score -> score >= score end")
      end
    end

    test "raises on a field compared with itself in the condition of if" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} compares score with itself, which is always true"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn score -> query(if score == score, do: 1, else: 2) end")
      end
    end

    test "raises on a path compared with itself" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} compares channel.score with itself, which is always true"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn channel -> query(channel.score == channel.score) end")
      end
    end

    test "raises at the membership's line on a list holding a field" do
      expected_msg =
        "lib/my_app/channel.ex:13: #{@field} looks a field up in [1, other] - the right side of in is a list of values or a ^@attribute"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("""
        fn score, other ->
          query(score in [1, other])
        end
        """)
      end
    end

    test "raises on a condition joining what is no comparison" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} joins starts_with(nickname, \"a\") into a condition - a condition compares fields with ==, !=, <, <=, >, >=, in and not in, joined by and and or"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower(~s[fn score -> score > 1 and starts_with(nickname, "a") end])
      end
    end

    test "raises on if branching on what is no condition" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} branches on score - the condition of if compares fields with ==, !=, <, <=, >, >=, in and not in, joined by and and or"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn score -> query(if score, do: 1, else: 2) end")
      end
    end

    test "raises on if with an option other than do and else" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} uses if with [do: 1, after: 2] - #{@vocabulary_reason}"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn score -> query(if score > 1, do: 1, after: 2) end")
      end
    end

    test "raises on a body of several expressions" do
      expected_msg =
        "lib/my_app/channel.ex:13: #{@field} has a body of 2 expressions - a derived field's body is one expression"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("""
        fn messages ->
          count(messages)
          one(messages)
        end
        """)
      end
    end

    test "raises on a condition where a value goes" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} holds the condition name == \"x\" where a value goes - a condition stands as all that query(...) wraps or as the condition of if"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower(~s[fn name -> name <> (name == "x") end])
      end
    end

    test "raises on a list outside in" do
      expected_msg =
        "lib/my_app/channel.ex:7: #{@field} holds the list [1, 2] - a list of values stands only on the right side of in"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn -> [1, 2] end")
      end
    end

    test "raises on a pinned value that is no field, attribute or literal" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} pins length(names) - a pinned value in a derived field's query is an argument, a chain on one, an @attribute or a literal"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn messages, names -> filter(messages, position > ^length(names)) end")
      end
    end

    test "raises on a pinned name no argument binds on the right side of a query's comparison, naming both readings" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} pins last_read_at, which is no argument of its function - add it to the head to read the row's field, or drop the pin to read the queried row's: last_read_at"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn messages -> filter(messages, created_at > ^last_read_at) end")
      end
    end

    test "raises on a pinned path no argument starts on as a query's search term" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} pins channel in ^channel.name, which is no argument of its function - add it to the head to read the row's field, or drop the pin to read the queried row's: channel.name"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn messages -> filter(messages, contains(body, ^channel.name)) end")
      end
    end

    test "raises on a pinned field of a row a quantifier binds" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} pins message in ^message.edited_at, the row a quantifier binds - its fields read without a pin: message.edited_at"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower(
          "fn threads -> filter(threads, any(message <- messages, message.created_at > ^message.edited_at)) end"
        )
      end
    end

    test "raises on a pinned row a quantifier binds" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} pins message, the row a quantifier binds - its fields read without a pin: message.<attribute>"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower(
          "fn threads -> filter(threads, any(message <- messages, message.id == ^message)) end"
        )
      end
    end

    test "raises on a pinned name no argument binds inside a quantifier, naming the bound row too" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} pins last_read_at, which is no argument of its function - add it to the head to read the row's field, or drop the pin to read the queried row's: last_read_at - or the row message binds, through its name: message.last_read_at"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower(
          "fn threads -> filter(threads, any(message <- messages, message.created_at > ^last_read_at)) end"
        )
      end
    end

    test "raises on a pinned name no argument binds as an exact search term" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} pins term, which is no argument of its function - add it to the head to read the row's field, or drop the pin to read the queried row's: term"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn messages -> filter(messages, contains(body, ^term, mode: :exact)) end")
      end
    end

    test "raises at the head on a pinned name no argument binds outside a comparison" do
      expected_msg =
        "lib/my_app/channel.ex:12: limit is not an argument of the function of #{@field} - add it to the head to read the field"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn messages -> take(messages, ^limit) end")
      end
    end

    test "takes a pinned argument on the right side of a query's comparison" do
      assert {[:messages, :last_read_at], _body, false} =
               lower(
                 "fn messages, last_read_at -> filter(messages, created_at > ^last_read_at) end"
               )
    end

    test "raises on user_id() in a query" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} names user_id() - a derived field's query can't name the acting user, only a policy condition can, since a derived value is the same whoever reads it"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn messages -> filter(messages, author_id == user_id()) end")
      end
    end

    test "raises at the head on a name no argument binds" do
      expected_msg =
        "lib/my_app/channel.ex:12: messages is not an argument of the function of #{@field} - add it to the head to read the field"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("""
        fn channel ->
          count(messages)
        end
        """)
      end
    end

    test "accepts a call to a function the module defines" do
      defmodule InlineEntityFixture165 do
        use Hologram.Entity

        alias Hologram.Test.Fixtures.Entity.Module32
        alias Hologram.Test.Fixtures.Entity.Module33

        relationship :channel, Module32, optional: true

        derived :recent, [Module33], fn channel -> recent(channel.messages) end

        @spec recent(Hologram.Query.t()) :: Hologram.Query.t()
        def recent(messages), do: Hologram.Query.take(messages, 2)
      end

      assert InlineEntityFixture165.__derived_builder_calls__() == [:recent]
    end

    test "accepts a call to a private function the module defines" do
      defmodule InlineEntityFixture166 do
        use Hologram.Entity

        alias Hologram.Test.Fixtures.Entity.Module32
        alias Hologram.Test.Fixtures.Entity.Module33

        relationship :channel, Module32, optional: true

        derived :recent, [Module33], fn channel -> recent(channel.messages) end

        defp recent(messages), do: Hologram.Query.take(messages, 2)
      end

      assert InlineEntityFixture166.__derived_builder_calls__() == [:recent]
    end

    test "raises on a call to a function the module doesn't define" do
      line = __ENV__.line + 14

      expected_msg =
        "#{Path.relative_to_cwd(__ENV__.file)}:#{line}: derived field :recent in Hologram.Entity.DerivedExpressionTest.InlineEntityFixture168 calls recent/1 - #{@vocabulary_reason}"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture168 do
          use Hologram.Entity

          alias Hologram.Test.Fixtures.Entity.Module32
          alias Hologram.Test.Fixtures.Entity.Module33

          relationship :channel, Module32, optional: true

          derived :recent, [Module33], fn channel -> recent(channel.messages) end
        end
      end
    end

    test "raises on a call to the module's own function where a value goes" do
      line = __ENV__.line + 12

      expected_msg =
        "#{Path.relative_to_cwd(__ENV__.file)}:#{line}: derived field :label in Hologram.Entity.DerivedExpressionTest.InlineEntityFixture169 calls suffix/1 where a value goes - a call to a query builder builds a query, so it stands where a query goes"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture169 do
          use Hologram.Entity

          attribute :title, :string

          derived :label, :string, fn title ->
            title <> suffix(title)
          end

          defp suffix(_title), do: "!"
        end
      end
    end

    test "raises on a call to the module's own function compared with a field" do
      line = __ENV__.line + 11

      expected_msg =
        "#{Path.relative_to_cwd(__ENV__.file)}:#{line}: derived field :defaulted in Hologram.Entity.DerivedExpressionTest.InlineEntityFixture172 calls default_score/0 where a value goes - a call to a query builder builds a query, so it stands where a query goes"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture172 do
          use Hologram.Entity

          attribute :score, :integer

          derived :defaulted, :boolean, fn score -> score == default_score() end

          defp default_score, do: 0
        end
      end
    end

    test "raises on a call compared with a field to a function the module doesn't define" do
      line = __ENV__.line + 11

      expected_msg =
        "#{Path.relative_to_cwd(__ENV__.file)}:#{line}: derived field :defaulted in Hologram.Entity.DerivedExpressionTest.InlineEntityFixture173 calls default_score/0 - #{@vocabulary_reason}"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture173 do
          use Hologram.Entity

          attribute :score, :integer

          derived :defaulted, :boolean, fn score -> score == default_score() end
        end
      end
    end

    test "reads what query(...) wraps as the body" do
      for {head, body} <- [
            {"messages", "count(filter(messages, position > 1))"},
            {"messages", "messages |> filter(position > 1) |> count()"},
            {"channel", "channel.name"},
            {"name", "name"},
            {"", ":high"},
            {"", "nil"},
            {"messages", "recent(messages, 1)"},
            {"messages", "messages |> MyApp.Queries.recent() |> take(1)"}
          ] do
        {names, expected_body, expected_builder_call?} = lower("fn #{head} -> #{body} end")

        for marked <- ["query(#{body})", "(#{body}) |> query()", "query((#{body}))"] do
          {marked_names, marked_body, builder_call?} = lower("fn #{head} -> #{marked} end")

          assert marked_names == names
          assert Macro.to_string(marked_body) == Macro.to_string(expected_body)
          assert builder_call? == expected_builder_call?
        end
      end
    end

    test "reads an operator or if that query(...) wraps as the body" do
      name = "Derived.field(MyApp.Channel, [:name])"
      nickname = "Derived.field(MyApp.Channel, [:nickname])"

      for {head, body, expected_body} <- [
            {"name, nickname", "name <> nickname", "Derived.concat([#{name}, #{nickname}])"},
            {"score", "score > 1 and score < 5",
             "Derived.condition(MyApp.Channel, score: {:>, 1}, score: {:<, 5})"},
            {"kind", "kind not in [:a]",
             "Derived.condition(MyApp.Channel, kind: {:not_in, [:a]})"},
            {"score", "if score > 1, do: :high, else: :low",
             "Derived.if_value(Derived.condition(MyApp.Channel, score: {:>, 1}), :high, :low)"}
          ],
          marked <- ["query(#{body})", "(#{body}) |> query()", "query((#{body}))"] do
        {_names, lowered_body, builder_call?} = lower("fn #{head} -> #{marked} end")

        assert emitted(lowered_body) == expected_body
        refute builder_call?
      end
    end

    test "raises on an operator or if as the outermost part without query(...)" do
      for {operator, body} <- [
            {"<>", "name <> title"},
            {"==", "score == 1"},
            {"!=", "score != 1"},
            {"<", "score < 1"},
            {">", "score > 1"},
            {"<=", "score <= 1"},
            {">=", "score >= 1"},
            {"and", "score > 1 and score < 5"},
            {"or", "score < 1 or score > 5"},
            {"in", "score in [1, 2]"},
            {"not in", "score not in [1, 2]"},
            {"if", "if score > 1, do: name, else: title"},
            {"if", "(score > 1) |> if(do: name, else: title)"},
            {"<>", "(name <> title)"}
          ] do
        expected_msg =
          "lib/my_app/channel.ex:12: #{@field} starts with #{operator}, which only a query computes - wrap the whole body in query(...)"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn name, title, score -> #{body} end")
        end
      end
    end

    test "says to pin the module attributes of an operator or if without query(...)" do
      for {operator, attribute, body} <- [
            {"<>", "@label", "name <> @label"},
            {"if", "@label", "if score > 1, do: @label"},
            {">", "@limit", "score > @limit"},
            {"in", "@scores", "score in @scores"},
            {"in", "@limit", "score in [1, @limit]"}
          ] do
        expected_msg =
          "lib/my_app/channel.ex:12: #{@field} starts with #{operator}, which only a query computes - wrap the whole body in query(...), and pin its module attributes there: ^#{attribute}"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn name, score -> #{body} end",
            attribute_values: %{label: "top", limit: 3, scores: [1, 2]}
          )
        end
      end
    end

    test "raises on what query(...) wouldn't help with in an operator or if without it" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} calls String.upcase/1 - #{@vocabulary_reason}"

      for body <- ["name <> String.upcase(name)", "if name == @label, do: String.upcase(name)"] do
        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn name -> #{body} end", attribute_values: %{label: "top"})
        end
      end
    end

    test "raises on a module attribute without a pin in a query" do
      attribute_values = %{label: "top", limit: 3, scores: [1, 2]}

      for {attribute, body} <- [
            {"@label", "query(name <> @label)"},
            {"@label", "query(if score > 1, do: @label, else: name)"},
            {"@label", "query(if score > 1, do: name, else: @label)"},
            {"@limit", "query(if score > @limit, do: name)"},
            {"@limit", "query(score > @limit)"},
            {"@scores", "query(score in @scores)"},
            {"@limit", "query(score not in [1, @limit])"},
            {"@limit", "query(recent(messages, @limit))"},
            {"@limit", "count(recent(messages, @limit))"},
            {"@limit", "messages |> MyApp.Queries.recent(@limit) |> count()"},
            {"@limit", "query(@limit)"}
          ] do
        expected_msg =
          "lib/my_app/channel.ex:12: #{@field} reads #{attribute} without a pin - a module attribute is pinned in a query: ^#{attribute}"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn name, score, messages -> #{body} end", attribute_values: attribute_values)
        end
      end
    end

    test "takes a pinned module attribute in a query builder's arguments below a query stage" do
      {_names, body, builder_call?} =
        lower("fn messages -> count(recent(messages, ^@limit)) end",
          attribute_values: %{limit: 3}
        )

      assert emitted(body) ==
               "Hologram.Query.count(recent(Derived.field(MyApp.Channel, [:messages]), 3))"

      assert builder_call?
    end

    test "reads a body of only a module attribute as a constant" do
      for body <- ["@limit", "(@limit)", "query(^@limit)"] do
        {_names, lowered_body, _builder_call?} =
          lower("fn -> #{body} end", attribute_values: %{limit: 3})

        assert lowered_body == 3
      end
    end

    test "reads a body in a block of its own inside query(...)" do
      definition =
        quote do
          fn score -> unquote({:__block__, [], [quote(do: query(score > 1))]}) end
        end

      {_names, body, _builder_call?} =
        function(:high, definition, env(), env(), fn _function -> false end, %{})

      assert Macro.to_string(body) == "Derived.condition(MyApp.Channel, score: {:>, 1})"
    end

    test "takes a pinned module attribute or literal wherever a value goes inside query(...)" do
      attribute_values = %{kinds: [:a, :b], label: "top", limit: 3}

      for {head, pinned, plain} <- [
            {"name", "name <> ^@label", ~s|name <> "top"|},
            {"name", ~s|name <> ^"!"|, ~s|name <> "!"|},
            {"score", "if score > ^@limit, do: ^@label, else: ^nil",
             ~s|if score > 3, do: "top", else: nil|},
            {"score", "score > ^-1", "score > -1"},
            {"kind", "kind in ^@kinds", "kind in [:a, :b]"},
            {"kind", "kind not in ^[:a, :b]", "kind not in [:a, :b]"},
            {"score", "score in ^[-1, +2, 3]", "score in [-1, +2, 3]"},
            {"kind", "kind in [^@label, ^:a, :b]", ~s|kind in ["top", :a, :b]|},
            {"messages", "recent(messages, ^@limit)", "recent(messages, 3)"},
            {"messages", "messages |> MyApp.Queries.recent(^5) |> take(1)",
             "messages |> MyApp.Queries.recent(5) |> take(1)"},
            {"", "^@limit", "3"},
            {"", "^5", "5"}
          ] do
        {_names, pinned_body, _builder_call?} =
          lower("fn #{head} -> query(#{pinned}) end", attribute_values: attribute_values)

        {_names, plain_body, _builder_call?} = lower("fn #{head} -> query(#{plain}) end")

        assert Macro.to_string(pinned_body) == Macro.to_string(plain_body)
      end
    end

    test "takes a list written out as an argument of a query builder" do
      for builder <- ["recent", "MyApp.Queries.recent"],
          body <- [
            "#{builder}(messages, [position: :desc])",
            "query(#{builder}(messages, [position: :desc]))",
            "query(#{builder}(messages, ^[position: :desc]))",
            "count(#{builder}(messages, ^[position: :desc]))"
          ] do
        {_names, lowered_body, _builder_call?} = lower("fn messages -> #{body} end")

        assert Macro.to_string(lowered_body) =~
                 "#{builder}(Derived.field(MyApp.Channel, [:messages]), position: :desc)"
      end
    end

    test "takes a list written out as the first argument of a query builder named like a query stage" do
      {_names, body, builder_call?} =
        lower("fn messages -> take([position: :desc], messages) end",
          defines?: &(&1 == {:take, 2})
        )

      assert builder_call?

      assert Macro.to_string(body) ==
               "take([position: :desc], Derived.field(MyApp.Channel, [:messages]))"
    end

    test "raises on a pinned list in the arguments of a query builder outside a query" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} pins [position: :desc] outside a query - a value is written plain there, so drop the pin: [position: :desc]"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn messages -> recent(messages, ^[position: :desc]) end")
      end
    end

    test "takes a pinned list with a signed number in a stage's arguments" do
      {_names, body, _builder_call?} =
        lower("fn messages -> count(filter(messages, position in ^[-1, 1])) end")

      assert Macro.to_string(body) =~ "position in ^[-1, 1]"
    end

    test "keeps the pins of a stage's arguments inside query(...)" do
      {_names, body, _builder_call?} =
        lower(
          "fn messages, position -> query(messages |> filter(position > ^position) |> take(^@limit)) end",
          attribute_values: %{limit: 3}
        )

      assert Macro.to_string(body) ==
               normalize_newlines("""
               take(
                 filter(
                   Derived.field(MyApp.Channel, [:messages]),
                   position > ^Derived.field(MyApp.Channel, [:position])
                 ),
                 ^3
               )\
               """)
    end

    test "raises on a pin as the outermost part without query(...)" do
      for spelled <- ["@limit", "5", "title"] do
        expected_msg =
          "lib/my_app/channel.ex:12: #{@field} pins #{spelled} outside a query - a value is written plain there, so drop the pin: #{spelled}"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn title -> ^#{spelled} end", attribute_values: %{limit: 3})
        end
      end
    end

    test "raises on what a pin as the outermost part holds when the plain body is refused too" do
      for {body, reason} <- [
            {~s|name <> "!"|,
             "starts with <>, which only a query computes - wrap the whole body in query(...)"},
            {"name <> @label",
             "starts with <>, which only a query computes - wrap the whole body in query(...), and pin its module attributes there: ^@label"},
            {"if(score > 1, do: 1, else: 2)",
             "starts with if, which only a query computes - wrap the whole body in query(...)"},
            {"recent(count(messages))",
             "mixes a function call with query words, got: recent(count(messages)) - wrap the whole body in query(...)"},
            {"count(recent(messages, @limit))",
             "reads @limit without a pin - a module attribute is pinned in a query: ^@limit"},
            {"String.upcase(name)", "calls String.upcase/1 - #{@vocabulary_reason}"}
          ] do
        expected_msg = "lib/my_app/channel.ex:12: #{@field} #{reason}"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn name, score, messages -> ^(#{body}) end",
            attribute_values: %{label: "top", limit: 3}
          )
        end
      end
    end

    test "takes a pinned struct literal outside a stage's arguments inside query(...)" do
      date = "%Date{year: 2026, month: 1, day: 2}"

      for {body, lowered} <- [
            {"due_on >= ^#{date}", "due_on: {:>=, #{date}}"},
            {"due_on in [^#{date}]", "due_on: {:in, [#{date}]}"},
            {"due_on not in ^[#{date}]", "due_on: {:not_in, [#{date}]}"},
            {"if score > 1, do: ^#{date}", "#{date}, nil"}
          ] do
        {_names, lowered_body, builder_call?} =
          lower("fn due_on, score -> query(#{body}) end")

        refute builder_call?
        assert emitted(lowered_body) =~ lowered
      end
    end

    test "reads the alias in a pinned struct literal as it is at the field" do
      env = %{env() | aliases: [{Elixir.Day, Date}]}

      for body <- [
            "due_on == ^%Day{year: 2026, month: 1, day: 2}",
            "count(filter(messages, due_on == ^%Day{year: 2026, month: 1, day: 2}))"
          ] do
        {_names, lowered_body, _builder_call?} =
          lower("fn due_on, messages -> query(#{body}) end", env: env, end_env: env())

        assert emitted(lowered_body) =~ "%Date{year: 2026, month: 1, day: 2}"
      end
    end

    test "raises on a struct literal without a pin inside query(...)" do
      for {body, reason} <- [
            {"due_on == %Date{year: 2026, month: 1, day: 2}",
             "compares with %Date{year: 2026, month: 1, day: 2} - the other side of a comparison is a value, a ^@attribute or a field"},
            {"due_on in [%Date{year: 2026, month: 1, day: 2}]",
             "looks a field up in [%Date{year: 2026, month: 1, day: 2}] - the right side of in is a list of values or a ^@attribute"}
          ] do
        expected_msg = "lib/my_app/channel.ex:12: #{@field} #{reason}"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn due_on -> query(#{body}) end")
        end
      end
    end

    test "raises on a pinned struct literal on the left of a comparison inside query(...)" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} compares ^%Date{year: 2026, month: 1, day: 2} on the left - a comparison reads a field on its left and what it is compared with on its right: due_on > ^%Date{year: 2026, month: 1, day: 2}"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn due_on -> query(^%Date{year: 2026, month: 1, day: 2} < due_on) end")
      end
    end

    test "raises on a pinned field outside a stage's arguments inside query(...)" do
      for {body, spelled} <- [
            {"name <> ^title", "title"},
            {"if score > 1, do: ^title", "title"},
            {"score > ^channel.limit", "channel.limit"},
            {"^score > 1", "score"},
            {"recent(channel.messages, ^score)", "score"},
            {"count(^channel.messages)", "channel.messages"},
            {"^title", "title"}
          ] do
        expected_msg =
          "lib/my_app/channel.ex:12: #{@field} pins #{spelled} where its plain name reads the field - drop the pin: #{spelled}"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn name, title, score, channel -> query(#{body}) end")
        end
      end
    end

    test "raises on a pinned field on the right side of in inside query(...)" do
      for list <- ["^title", "[^title]", "[1, ^channel.limit]"] do
        expected_msg =
          "lib/my_app/channel.ex:12: #{@field} looks a field up in #{list} - the right side of in is a list of values or a ^@attribute"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn score, title, channel -> query(score in #{list}) end")
        end
      end
    end

    test "raises on a pinned expression outside a stage's arguments inside query(...)" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} pins String.upcase(title) - a pin here takes an @attribute or a literal"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn name, title -> query(name <> ^String.upcase(title)) end")
      end
    end

    test "raises on a pinned module attribute on the left of a comparison inside query(...)" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} compares ^@limit on the left - a comparison reads a field on its left and what it is compared with on its right: score < ^@limit"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn score -> query(^@limit > score) end", attribute_values: %{limit: 3})
      end
    end

    test "reads a pipeline grouped on the right as Elixir does" do
      for {grouped, plain} <- [
            {"messages |> (count() |> query())", "messages |> count() |> query()"},
            {"messages |> (take(2) |> (recent() |> count()))",
             "messages |> take(2) |> recent() |> count()"},
            {"messages |> (newest() |> recent())", "messages |> newest() |> recent()"}
          ] do
        [{_names, grouped_body, grouped_builder?}, {_plain_names, plain_body, plain_builder?}] =
          Enum.map([grouped, plain], &lower("fn messages -> #{&1} end"))

        assert emitted(grouped_body) == emitted(plain_body)
        assert grouped_builder? == plain_builder?
      end
    end

    test "raises on query(...) around a part of the body" do
      for body <- [
            "count(query(messages))",
            "messages |> query() |> count()",
            "query(query(messages))",
            "query(count(query(messages)))",
            "recent(query(messages))",
            "name <> query(name)",
            "if query(score > 1) do\n  1\nend",
            "query(score) > 1",
            "score > query(score)",
            "filter(messages, query(position > 1))"
          ] do
        expected_msg =
          "lib/my_app/channel.ex:12: #{@field} holds query(...) in a part of its body - query(...) wraps the whole body of a derived field, got: #{body}"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn messages, name, score -> #{body} end")
        end
      end
    end

    test "raises on a pipe into query without parentheses" do
      for body <- [
            "messages |> count() |> query",
            "(score > 1) |> query",
            "messages |> query |> count()"
          ] do
        expected_msg =
          "lib/my_app/channel.ex:12: #{@field} pipes into query without parentheses - write it with them: |> query()"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn messages, score -> #{body} end")
        end
      end
    end

    test "calls query/1 the module defines or imports in a pipe without parentheses" do
      code = "fn messages -> messages |> query end"

      {_names, own_body, own_builder_call?} = lower(code, defines?: &(&1 == {:query, 1}))

      assert own_builder_call?
      assert Macro.to_string(own_body) == "query(Derived.field(MyApp.Channel, [:messages]))"

      {{:module, source, _binary, _result}, _binding} =
        Code.eval_string("""
        defmodule Hologram.Entity.DerivedExpressionTest.PipedQuerySource do
          def query(messages), do: messages
        end
        """)

      env = %{env() | functions: [{source, [query: 1]}]}

      {_names, imported_body, imported_builder_call?} = lower(code, env: env)

      assert imported_builder_call?

      assert Macro.to_string(imported_body) ==
               normalize_newlines("""
               #{inspect(source)}.query(
                 Derived.field(MyApp.Channel, [:messages])
               )\
               """)
    end

    test "raises at its line on query(...) around a part of the body" do
      assert_error Hologram.CompileError, ~r"^lib/my_app/channel\.ex:14: ", fn ->
        lower("""
        fn name, nickname ->
          name <>
            query(nickname)
        end
        """)
      end
    end

    test "raises on query(...) in a module defining query/1, wherever it is defined" do
      for {above, below} <- [
            {"def query(messages), do: messages", ""},
            {"", "def query(messages), do: messages"},
            {"defp query(messages), do: messages", ""},
            {"", "defp query(messages), do: messages"}
          ],
          body <- [
            "query(count(mentors))",
            "mentors |> count() |> query()",
            "count(query(mentors))"
          ] do
        code = """
        defmodule Hologram.Entity.DerivedExpressionTest.InlineEntityFixture213 do
          use Hologram.Entity
          relationship :mentors, [Hologram.Test.Fixtures.Entity.Module34]
          #{above}
          derived :mentor_count, :integer, fn mentors -> #{body} end
          #{below}
        end
        """

        expected_msg =
          "nofile:5: derived field :mentor_count in Hologram.Entity.DerivedExpressionTest.InlineEntityFixture213 uses query(...), which marks a derived field's body as a query, so this module can't define query/1 beside it - rename the function"

        assert_error Hologram.CompileError, expected_msg, fn -> Code.eval_string(code) end
      end
    end

    test "raises on query(...) in a module importing query/1, above the field or below it" do
      Code.eval_string("""
      defmodule Hologram.Entity.DerivedExpressionTest.QuerySource do
        def query(messages), do: messages
      end
      """)

      import_code = "import Hologram.Entity.DerivedExpressionTest.QuerySource"

      for {above, below} <- [{import_code, ""}, {"", import_code}] do
        code = """
        defmodule Hologram.Entity.DerivedExpressionTest.InlineEntityFixture214 do
          use Hologram.Entity
          relationship :mentors, [Hologram.Test.Fixtures.Entity.Module34]
          #{above}
          derived :mentor_count, :integer, fn mentors -> query(count(mentors)) end
          #{below}
        end
        """

        expected_msg =
          "nofile:5: derived field :mentor_count in Hologram.Entity.DerivedExpressionTest.InlineEntityFixture214 uses query(...), which marks a derived field's body as a query, so this module can't import query/1 from Hologram.Entity.DerivedExpressionTest.QuerySource beside it - rename the function or leave it out of the import"

        assert_error Hologram.CompileError, expected_msg, fn -> Code.eval_string(code) end
      end
    end

    test "accepts query/1 in a module whose derived fields never write query(...)" do
      defmodule InlineEntityFixture215 do
        use Hologram.Entity

        alias Hologram.Test.Fixtures.Entity.Module34

        relationship :mentors, [Module34]

        derived :mentor_count, :integer, fn mentors -> count(mentors) end

        @spec query(any) :: any
        def query(mentors), do: mentors
      end

      assert {:query, %{cardinality: :count}} =
               InlineEntityFixture215.__derived_definition__(:mentor_count)
    end

    test "takes query/1 of another module, called through it, as a query builder" do
      {_names, body, builder_call?} =
        lower("fn messages -> query(MyApp.Queries.query(messages)) end")

      assert builder_call?

      assert Macro.to_string(body) ==
               "MyApp.Queries.query(Derived.field(MyApp.Channel, [:messages]))"
    end

    test "takes if with another number of arguments as the module's own function" do
      for body <- ["if(messages)", "messages |> if()", "query(if(messages))"] do
        {_names, lowered_body, builder_call?} = lower("fn messages -> #{body} end")

        assert builder_call?
        assert {:if, _meta, [_messages]} = lowered_body
      end
    end

    test "takes the clauses of if in any order" do
      {_names, body, _builder_call?} =
        lower("fn score -> query(if(score > 1, else: 10, do: 20)) end")

      assert Macro.to_string(body) ==
               "Derived.if_value(Derived.condition(MyApp.Channel, score: {:>, 1}), 20, 10)"
    end

    test "takes if with two arguments and no do clause as the module's own function" do
      env = %{env() | macros: [{Kernel, [@: 1]}]}

      for {argument, lowered_argument} <- [
            {"2", 2},
            {"[1, 2]", [1, 2]},
            {"[position: :desc]", [position: :desc]}
          ],
          body <- [
            "if(messages, #{argument})",
            "messages |> if(#{argument})",
            "query(if(messages, #{argument}))"
          ] do
        {_names, lowered_body, builder_call?} = lower("fn messages -> #{body} end", env: env)

        assert builder_call?
        assert {:if, _meta, [_messages, ^lowered_argument]} = lowered_body
      end
    end

    test "takes query with another number of arguments as the module's own function" do
      for body <- ["query(messages, 1)", "messages |> query(1)", "query(messages |> query(1))"] do
        {_names, lowered_body, builder_call?} = lower("fn messages -> #{body} end")

        assert builder_call?

        assert Macro.to_string(lowered_body) ==
                 "query(Derived.field(MyApp.Channel, [:messages]), 1)"
      end
    end

    test "raises on query(...) written by a macro whose module imports query/1" do
      code = """
      defmodule Hologram.Entity.DerivedExpressionTest.QuotedQuerySource do
        def query(messages), do: messages
      end

      defmodule Hologram.Entity.DerivedExpressionTest.QuotedQueryMacro do
        import Hologram.Entity.DerivedExpressionTest.QuotedQuerySource

        defmacro mentors_field(body_kind) do
          case body_kind do
            :call -> quote do: derived(:all, :integer, fn mentors -> query(mentors) end)
            :pipe -> quote do: derived(:all, :integer, fn mentors -> mentors |> query() end)
          end
        end
      end
      """

      Code.eval_string(code)

      for body_kind <- [":call", ":pipe"] do
        assert_error Hologram.CompileError,
                     ~r/can't import query\/1 from Hologram\.Entity\.DerivedExpressionTest\.QuotedQuerySource beside it/,
                     fn ->
                       Code.eval_string("""
                       defmodule Hologram.Entity.DerivedExpressionTest.InlineEntityFixture216 do
                         use Hologram.Entity
                         import Hologram.Entity.DerivedExpressionTest.QuotedQueryMacro
                         relationship :mentors, [Hologram.Test.Fixtures.Entity.Module34]
                         mentors_field(#{body_kind})
                       end
                       """)
                     end
      end
    end

    test "reads a condition in parentheses as the whole body" do
      {_names, body, _builder_call?} = lower("fn kind -> (query((kind not in [:a]))) end")

      assert Macro.to_string(body) ==
               "Derived.condition(MyApp.Channel, kind: {:not_in, [:a]})"
    end

    test "calls the module's own function named like a query stage, at any depth" do
      messages = "Derived.field(MyApp.Channel, [:messages])"

      for {body, expected_body} <- [
            {"count(messages)", "count(#{messages})"},
            {"messages |> count()", "count(#{messages})"},
            {"messages |> count", "count(#{messages})"},
            {"messages |> count() |> take(3)", "take(count(#{messages}), 3)"},
            {"recent(count(messages))", "recent(count(#{messages}))"},
            {"MyApp.Queries.recent(count(messages))", "MyApp.Queries.recent(count(#{messages}))"}
          ] do
        {_names, lowered_body, builder_call?} =
          lower("fn messages -> #{body} end",
            defines?: &(&1 in [count: 1, recent: 1])
          )

        assert builder_call?

        # The module's own function is called as written, the stage through Hologram.Query.
        assert emitted(lowered_body) ==
                 String.replace(expected_body, "take(", "Hologram.Query.take(")
      end
    end

    test "reads a function of another arity than the query stage of its name as no clash" do
      {_names, _body, builder_call?} =
        lower("fn messages -> count(messages) end", defines?: &(&1 == {:count, 2}))

      refute builder_call?
    end

    test "reads a query stage inside query(...) whatever the module defines or imports" do
      env = %{env() | functions: [{Enum, [count: 1]}, {Module3, [take: 2]}]}

      for opts <- [[defines?: &(&1 in [count: 1, take: 2])], [env: env], [end_env: env]],
          body <- ["messages |> take(3) |> count()", "count(take(messages, 3))"] do
        {_names, lowered_body, builder_call?} =
          lower("fn messages -> query(#{body}) end", opts)

        refute builder_call?

        assert emitted(lowered_body) ==
                 "Hologram.Query.count(Hologram.Query.take(Derived.field(MyApp.Channel, [:messages]), 3))"
      end
    end

    test "calls a function named like a query stage the module imports from another module of the project" do
      query_import = {Hologram.Query, [count: 1, take: 2]}
      project_import = {Module3, [take: 2]}

      for env <- [
            %{env() | functions: [project_import]},
            %{env() | functions: [project_import], macros: [query_import]}
          ] do
        {_names, lowered_body, builder_call?} =
          lower("fn messages -> messages |> take(3) |> count() end", env: env)

        assert builder_call?

        assert emitted(lowered_body) ==
                 "Hologram.Query.count(#{inspect(Module3)}.take(Derived.field(MyApp.Channel, [:messages]), 3))"
      end
    end

    test "reads a query stage the module imports from Hologram.Query, above the field or below it" do
      importing_env = %{env() | macros: [{Hologram.Query, [count: 1]}]}

      for opts <- [[env: importing_env], [end_env: importing_env]] do
        {_names, _body, builder_call?} = lower("fn messages -> count(messages) end", opts)

        refute builder_call?
      end
    end

    test "builds a definition through the module's own function named like a query stage" do
      for use_code <- ["", "use Hologram.DB", "import Hologram.Query, only: [take: 2]"],
          {above, below} <- [
            {"def skip(messages, limit), do: Hologram.Query.take(messages, ^limit)", ""},
            {"", "def skip(messages, limit), do: Hologram.Query.take(messages, ^limit)"},
            {"def skip(messages, limit, _opts \\\\ []), do: Hologram.Query.take(messages, ^limit)",
             ""},
            {"defp skip(messages, limit), do: Hologram.Query.take(messages, ^limit)", ""},
            {"", "defp skip(messages, limit), do: Hologram.Query.take(messages, ^limit)"}
          ] do
        module =
          define_module("""
          defmodule Hologram.Entity.DerivedExpressionTest.InlineEntityFixture218 do
            use Hologram.Entity
            #{use_code}
            require Hologram.Query
            relationship :channel, Hologram.Test.Fixtures.Entity.Module32, optional: true
            #{above}
            derived :first, [Hologram.Test.Fixtures.Entity.Module33], fn channel -> skip(channel.messages, 2) end
            derived :rest, [Hologram.Test.Fixtures.Entity.Module33], fn channel -> query(skip(channel.messages, 2)) end
            #{below}
          end
          """)

        assert module.__derived_builder_calls__() == [:first]
        assert {:query, %{skip: nil, take: 2}} = module.__derived_definition__(:first)
        assert {:query, %{skip: 2, take: nil}} = module.__derived_definition__(:rest)
      end
    end

    test "builds a definition through an imported function named like a query stage" do
      for use_code <- ["", "use Hologram.DB"] do
        module =
          define_module("""
          defmodule Hologram.Entity.DerivedExpressionTest.InlineEntityFixture219 do
            use Hologram.Entity
            #{use_code}
            import Hologram.Test.Fixtures.Entity.Derived.Module3
            relationship :channel, Hologram.Test.Fixtures.Entity.Module32, optional: true
            derived :first, [Hologram.Test.Fixtures.Entity.Module33], fn channel -> take(channel.messages, 2) end
            derived :marked, [Hologram.Test.Fixtures.Entity.Module33], fn channel -> query(take(channel.messages, 2)) end
          end
          """)

        assert module.__derived_builder_calls__() == [:first]
        assert {:query, %{skip: 2, take: nil}} = module.__derived_definition__(:first)
        assert {:query, %{skip: nil, take: 2}} = module.__derived_definition__(:marked)
      end
    end

    test "reads a query stage written by a macro whose module imports it from Hologram.Query" do
      Code.eval_string("""
      defmodule Hologram.Entity.DerivedExpressionTest.QuotedStageMacro do
        import Hologram.Query, only: [count: 1]

        defmacro message_count_field do
          quote do: derived(:message_count, :integer, fn channel -> count(channel.messages) end)
        end
      end
      """)

      module =
        define_module("""
        defmodule Hologram.Entity.DerivedExpressionTest.InlineEntityFixture220 do
          use Hologram.Entity
          import Hologram.Entity.DerivedExpressionTest.QuotedStageMacro
          relationship :channel, Hologram.Test.Fixtures.Entity.Module32, optional: true
          message_count_field()
          def count(messages), do: messages
        end
        """)

      assert module.__derived_builder_calls__() == []

      assert {:query, %{cardinality: :count}} = module.__derived_definition__(:message_count)
    end

    test "calls a function named like a query stage written by a macro whose module imports it" do
      Code.eval_string("""
      defmodule Hologram.Entity.DerivedExpressionTest.QuotedBuilderMacro do
        import Hologram.Test.Fixtures.Entity.Derived.Module3, only: [take: 2]

        defmacro first_messages_field do
          quote do
            derived(:first, [Hologram.Test.Fixtures.Entity.Module33], fn channel ->
              take(channel.messages, 2)
            end)
          end
        end
      end
      """)

      module =
        define_module("""
        defmodule Hologram.Entity.DerivedExpressionTest.InlineEntityFixture222 do
          use Hologram.Entity
          import Hologram.Entity.DerivedExpressionTest.QuotedBuilderMacro
          relationship :channel, Hologram.Test.Fixtures.Entity.Module32, optional: true
          first_messages_field()
          def take(messages, _limit), do: messages
        end
        """)

      assert module.__derived_builder_calls__() == [:first]
      assert {:query, %{skip: 2, take: nil}} = module.__derived_definition__(:first)
    end

    test "calls a macro written by another macro whose module imports it" do
      Code.eval_string("""
      defmodule Hologram.Entity.DerivedExpressionTest.BuilderMacros do
        defmacro take(messages, limit) do
          quote do
            Hologram.Test.Fixtures.Entity.Derived.Module3.take(unquote(messages), unquote(limit))
          end
        end

        defmacro latest(messages, limit) do
          quote do
            Hologram.Test.Fixtures.Entity.Derived.Module3.take(unquote(messages), unquote(limit))
          end
        end
      end

      defmodule Hologram.Entity.DerivedExpressionTest.QuotedBuilderMacroCall do
        import Hologram.Entity.DerivedExpressionTest.BuilderMacros

        defmacro message_fields do
          quote do
            derived(:first, [Hologram.Test.Fixtures.Entity.Module33], fn channel ->
              take(channel.messages, 2)
            end)

            derived(:latest, [Hologram.Test.Fixtures.Entity.Module33], fn channel ->
              latest(channel.messages, 2)
            end)
          end
        end
      end
      """)

      module =
        define_module("""
        defmodule Hologram.Entity.DerivedExpressionTest.InlineEntityFixture224 do
          use Hologram.Entity
          import Hologram.Entity.DerivedExpressionTest.QuotedBuilderMacroCall
          relationship :channel, Hologram.Test.Fixtures.Entity.Module32, optional: true
          message_fields()
        end
        """)

      for name <- [:first, :latest] do
        assert {:query, %{skip: 2, take: nil}} = module.__derived_definition__(name)
      end
    end

    test "raises on an imported function of Elixir's own named like a query stage" do
      env = %{env() | functions: [{Enum, [count: 1]}]}

      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} calls count/1 - #{@vocabulary_reason} - count/1 is imported from Enum here, so wrap the whole body in query(...) for the query word count"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn messages -> count(messages) end", env: env)
      end
    end

    test "raises on a function named like a query stage two modules are imported for" do
      env = %{env() | functions: [{Enum, [take: 2]}, {Module3, [take: 2]}]}

      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} calls take/2, imported from Enum and #{inspect(Module3)} - call it through its module or leave it out of all but one import - take/2 is imported from Enum and #{inspect(Module3)} here, so wrap the whole body in query(...) for the query word take"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn messages -> take(messages, 2) end",
          env: env,
          defines?: fn _function -> false end
        )
      end
    end

    test "raises on a query condition given to the module's function named like a query stage" do
      condition_reason =
        "holds the condition position > 1 where a value goes - a condition stands as all that query(...) wraps or as the condition of if"

      for {opts, taken} <- [
            {[defines?: &(&1 == {:filter, 2})], "the module's own function"},
            {[env: %{env() | functions: [{Module3, [filter: 2]}]}],
             "imported from #{inspect(Module3)}"}
          ] do
        expected_msg =
          "lib/my_app/channel.ex:12: #{@field} #{condition_reason} - filter/2 is #{taken} here, so wrap the whole body in query(...) for the query word filter"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn messages -> messages |> filter(position > 1) |> count() end", opts)
        end
      end
    end

    test "says which functions are query words in query(...) when an operator or if calls them without it" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} starts with if, which only a query computes - wrap the whole body in query(...), where count/1 is the query word, not the module's own function (rename it to call it there)"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn score, messages -> if score > 1, do: count(messages), else: 0 end",
          defines?: &(&1 == {:count, 1})
        )
      end
    end

    test "raises on what the source of a function named like a query stage holds as it is" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} calls String.upcase/1 - #{@vocabulary_reason}"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn name -> name |> String.upcase() |> take(1) |> count() end",
          defines?: &(&1 in [count: 1, take: 2])
        )
      end
    end

    test "names the function a query stage's name stands for once in nested calls" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} holds the condition position > 1 where a value goes - a condition stands as all that query(...) wraps or as the condition of if - filter/2 is the module's own function here, so wrap the whole body in query(...) for the query word filter"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower(
          "fn messages -> messages |> filter(position > 1) |> take(2) |> count() |> one() end",
          defines?: &(&1 in [count: 1, filter: 2, take: 2])
        )
      end

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn messages -> one(take(messages, filter(messages, position > 1))) end",
          defines?: &(&1 in [filter: 2, take: 2])
        )
      end
    end

    test "offers no query word when an import below the field changes a call in the source" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} calls latest/2, which an import changes between the field and the end of the module - put the import at the top of the module"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn messages -> count(latest(messages, 2)) end",
          defines?: &(&1 == {:count, 1}),
          end_env: %{env() | functions: [{Module3, [latest: 2]}]}
        )
      end
    end

    test "names the function a query stage's name stands for beside another mistake in its arguments" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} pins user, which is no argument of its function - add it to the head to read the row's field, or drop the pin to read the queried row's: user - filter/2 is the module's own function here, so wrap the whole body in query(...) for the query word filter"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn messages -> filter(messages, author_id == ^user) end",
          defines?: &(&1 == {:filter, 2})
        )
      end
    end

    test "offers no query word when an import below the field changes a query stage in the source" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} calls count/1, which an import changes between the field and the end of the module - put the import at the top of the module"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn messages -> take(count(messages), 2) end",
          defines?: &(&1 == {:take, 2}),
          end_env: %{env() | functions: [{Module3, [count: 1]}]}
        )
      end
    end

    test "names the module's query/1 when offering the query word" do
      own_remedy = "rename the module's own query/1, which can't stand beside it"

      import_remedy =
        "rename query/1 imported from #{inspect(Module3)}, which can't stand beside it, or leave it out of the import"

      importing_env = %{env() | functions: [{Module3, [query: 1]}]}

      for {opts, remedy} <- [
            {[defines?: &(&1 in [filter: 2, query: 1])], own_remedy},
            {[defines?: &(&1 == {:filter, 2}), env: importing_env], import_remedy},
            {[defines?: &(&1 == {:filter, 2}), end_env: importing_env], import_remedy}
          ] do
        expected_msg =
          "lib/my_app/channel.ex:12: #{@field} holds the condition position > 1 where a value goes - a condition stands as all that query(...) wraps or as the condition of if - filter/2 is the module's own function here, so wrap the whole body in query(...) for the query word filter, and #{remedy}"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn messages -> one(filter(messages, position > 1)) end", opts)
        end

        expected_mixed_msg =
          "lib/my_app/channel.ex:12: #{@field} mixes a function call with query words, got: filter(messages, position > 1) - wrap the whole body in query(...), where filter/2 is the query word, not the module's own function (rename it to call it there), and #{remedy}"

        assert_error Hologram.CompileError, expected_mixed_msg, fn ->
          lower("fn messages -> filter(messages, position > 1) end", opts)
        end
      end
    end

    test "reads nested calls to functions named like a query stage in linear time" do
      calls = String.duplicate(" |> take(1)", 200)

      {_names, _body, builder_call?} =
        lower("fn messages -> messages#{calls} end", defines?: &(&1 == {:take, 2}))

      assert builder_call?
    end

    test "raises on a function the module imports from two modules" do
      env = %{env() | functions: [{Module3, [latest: 2]}, {Module53, [latest: 2]}]}

      for body <- [
            "latest(messages, 2)",
            "count(latest(messages, 2))",
            "query(latest(messages, 2))",
            "query(if score > 1, do: latest(messages, 2))"
          ] do
        expected_msg =
          "lib/my_app/channel.ex:12: #{@field} calls latest/2, imported from #{inspect(Module3)} and #{inspect(Module53)} - call it through its module or leave it out of all but one import"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn messages, score -> #{body} end", env: env)
        end
      end
    end

    test "raises on a function the module both defines and imports" do
      for {function, body} <- [
            {{:count, 1}, "count(messages)"},
            {{:take, 2}, "messages |> take(2) |> count()"},
            {{:recent, 1}, "recent(messages)"},
            {{:recent, 1}, "count(recent(messages))"},
            {{:recent, 1}, "query(recent(messages))"},
            {{:query, 1}, "messages |> query"}
          ],
          env_key <- [:env, :end_env] do
        {name, arity} = function
        importing_env = %{env() | functions: [{Module3, [function]}]}

        expected_msg =
          "lib/my_app/channel.ex:12: #{@field} calls #{name}/#{arity}, which the module both defines and imports from #{inspect(Module3)} - rename the function or leave it out of the import"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn messages -> #{body} end", [
            {env_key, importing_env},
            {:defines?, &(&1 == function)}
          ])
        end
      end
    end

    test "raises on a function a module defines beside an import of it" do
      for name <- ["take", "latest"],
          definition <- ["def", "defp"] do
        code = """
        defmodule Hologram.Entity.DerivedExpressionTest.InlineEntityFixture223 do
          use Hologram.Entity
          import Hologram.Test.Fixtures.Entity.Derived.Module3
          relationship :channel, Hologram.Test.Fixtures.Entity.Module32, optional: true
          derived :first, [Hologram.Test.Fixtures.Entity.Module33], fn channel -> #{name}(channel.messages, 2) end
          #{definition} #{name}(messages, _limit), do: messages
        end
        """

        expected_msg =
          "nofile:5: derived field :first in Hologram.Entity.DerivedExpressionTest.InlineEntityFixture223 calls #{name}/2, which the module both defines and imports from #{inspect(Module3)} - rename the function or leave it out of the import"

        assert_error Hologram.CompileError, expected_msg, fn -> Code.eval_string(code) end
      end
    end

    test "reads a function the module both defines and imports as the query stage inside query(...)" do
      {_names, _body, builder_call?} =
        lower("fn messages -> query(take(messages, 2)) end",
          defines?: &(&1 == {:take, 2}),
          env: %{env() | functions: [{Module3, [take: 2]}]}
        )

      refute builder_call?
    end

    test "raises on a local call an import below the field brings in" do
      for {function, body} <- [
            {{:count, 1}, "count(messages)"},
            {{:take, 2}, "messages |> take(2) |> count()"},
            {{:recent, 1}, "recent(messages)"},
            {{:recent, 1}, "query(recent(messages))"},
            {{:recent, 1}, "if score > recent(messages), do: 1"},
            {{:query, 1}, "messages |> query"}
          ] do
        {name, arity} = function
        end_env = %{env() | functions: [{Module3, [function]}]}

        expected_msg =
          "lib/my_app/channel.ex:12: #{@field} calls #{name}/#{arity}, which an import changes between the field and the end of the module - put the import at the top of the module"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn messages, score -> #{body} end", end_env: end_env)
        end
      end
    end

    test "raises on an import written below the field that brings in a call of its body" do
      for {name, only} <- [{"take", "take: 2"}, {"latest", "latest: 2"}] do
        code = """
        defmodule Hologram.Entity.DerivedExpressionTest.InlineEntityFixture221 do
          use Hologram.Entity
          relationship :channel, Hologram.Test.Fixtures.Entity.Module32, optional: true
          derived :first, [Hologram.Test.Fixtures.Entity.Module33], fn channel -> #{name}(channel.messages, 2) end
          import Hologram.Test.Fixtures.Entity.Derived.Module3, only: [#{only}]
        end
        """

        expected_msg =
          "nofile:4: derived field :first in Hologram.Entity.DerivedExpressionTest.InlineEntityFixture221 calls #{name}/2, which an import changes between the field and the end of the module - put the import at the top of the module"

        assert_error Hologram.CompileError, expected_msg, fn -> Code.eval_string(code) end
      end
    end

    test "accepts an import the module repeats below the field" do
      importing_env = %{env() | functions: [{Module3, [take: 2]}]}

      {_names, _body, builder_call?} =
        lower("fn messages -> take(messages, 2) end", env: importing_env, end_env: importing_env)

      assert builder_call?
    end

    test "reads a body that is a query builder call as Elixir" do
      field = "Derived.field(MyApp.Channel, "

      for {body, expected} <- [
            {"recent(messages, @limit)", "recent(#{field}[:messages]), 3)"},
            {"messages |> recent(@limit)", "recent(#{field}[:messages]), 3)"},
            {"(messages |> recent(@limit))", "recent(#{field}[:messages]), 3)"},
            {"recent(channel.messages, score)",
             "recent(#{field}[:channel, :messages]), #{field}[:score]))"},
            {"recent(messages, :new, \"a\", 1, -1, nil, true)",
             "recent(#{field}[:messages]), :new, \"a\", 1, -1, nil, true)"},
            {"messages |> latest(@limit) |> recent()", "recent(latest(#{field}[:messages]), 3))"},
            {"MyApp.Queries.recent(messages |> latest(), @limit)",
             "MyApp.Queries.recent(latest(#{field}[:messages])), 3)"},
            {"recent(MyApp.Queries.latest(messages, @limit))",
             "recent(MyApp.Queries.latest(#{field}[:messages]), 3))"}
          ] do
        {_names, lowered_body, builder_call?} =
          lower("fn messages, channel, score -> #{body} end", attribute_values: %{limit: 3})

        assert emitted(lowered_body) == expected
        assert builder_call?
      end
    end

    test "raises on a pin in the arguments of a query builder the body is a call to" do
      for {body, spelled} <- [
            {"recent(messages, ^@limit)", "@limit"},
            {"messages |> MyApp.Queries.recent(^@limit)", "@limit"},
            {"recent(latest(messages, ^channel.limit))", "channel.limit"},
            {"recent(messages, ^3)", "3"}
          ] do
        expected_msg =
          "lib/my_app/channel.ex:12: #{@field} pins #{spelled} outside a query - a value is written plain there, so drop the pin: #{spelled}"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn messages, channel -> #{body} end")
        end
      end
    end

    test "offers the query word for a pin given to the module's function named like a query stage" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} pins @limit outside a query - a value is written plain there, so drop the pin: @limit - take/2 is the module's own function here, so wrap the whole body in query(...) for the query word take"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn messages -> take(messages, ^@limit) end", defines?: &(&1 == {:take, 2}))
      end
    end

    test "offers the query word for a missing pin in the module's function named like a query stage" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} reads @limit without a pin - a module attribute is pinned in a query: ^@limit - take/2 is the module's own function here, so wrap the whole body in query(...) for the query word take"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn messages -> messages |> take(@limit) |> count() end",
          attribute_values: %{limit: 3},
          defines?: &(&1 == {:take, 2})
        )
      end
    end

    test "raises on a query word in the arguments of a query builder the body is a call to" do
      for body <- [
            "recent(sort(messages, created_at))",
            "recent(sort(messages, desc: created_at))",
            "recent(take(messages, ^@limit))",
            "recent(messages, ^@limit, sort(messages, created_at))",
            "messages |> filter(pinned == true) |> recent()",
            "recent(latest(count(messages)))",
            "MyApp.Queries.recent(count(messages))"
          ] do
        expected_msg =
          "lib/my_app/channel.ex:12: #{@field} mixes a function call with query words, got: #{formatted(body)} - wrap the whole body in query(...)"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn messages, name, score -> #{body} end")
        end

        {_names, _body, builder_call?} =
          lower("fn messages, name, score -> query(#{body}) end")

        assert builder_call?
      end
    end

    test "raises on a value computed from the row in the arguments of a query builder" do
      for value <- [
            ~s|name <> "!"|,
            "name <> @label",
            "if(score > 1, do: 1, else: 2)",
            "(score > 1) |> if(do: 1, else: 2)"
          ],
          body <- [
            "recent(messages, #{value})",
            "MyApp.Queries.recent(messages, #{value})",
            "query(recent(messages, #{value}))",
            "count(recent(messages, #{value}))"
          ] do
        spelled =
          value
          |> String.replace("(score > 1) |> if(", "if(score > 1, ")
          |> formatted()

        expected_msg =
          "lib/my_app/channel.ex:12: #{@field} passes #{spelled} to a query builder - a query builder takes fields, constants and queries, not a value computed from the row"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn messages, name, score -> #{body} end")
        end
      end
    end

    test "names the module attributes to pin when a query builder's arguments hold query words" do
      for {body, marked_body, pins} <- [
            {"recent(sort(messages, created_at), @limit)",
             "recent(sort(messages, created_at), ^@limit)", "^@limit"},
            {"messages |> take(^@count) |> recent(@limit, @label, @limit)",
             "messages |> take(^@count) |> recent(^@limit, ^@label, ^@limit)", "^@limit, ^@label"}
          ] do
        expected_msg =
          "lib/my_app/channel.ex:12: #{@field} mixes a function call with query words, got: #{formatted(body)} - wrap the whole body in query(...), and pin its module attributes there: #{pins}"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn messages, name, score -> #{body} end")
        end

        {_names, _body, builder_call?} =
          lower("fn messages, name, score -> query(#{marked_body}) end")

        assert builder_call?
      end
    end

    test "raises what a body mixing a query builder call with query words is refused for inside query(...) too" do
      for {body, reason} <- [
            {"recent(sort(messages, created_at), String.upcase(name))",
             "calls String.upcase/1 - #{@vocabulary_reason}"},
            {"recent(messages, score > 1)",
             "holds the condition score > 1 where a value goes - a condition stands as all that query(...) wraps or as the condition of if"},
            {"recent(messages, ^(name <> \"!\"))",
             "pins name <> \"!\" - a pin here takes an @attribute or a literal"},
            {"recent(messages, ^String.upcase(name))",
             "calls String.upcase/1 - #{@vocabulary_reason}"},
            {"recent(messages, not score)", "calls not/1 - #{@vocabulary_reason}"}
          ] do
        expected_msg = "lib/my_app/channel.ex:12: #{@field} #{reason}"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn messages, name, score -> #{body} end")
        end
      end
    end

    test "raises at its line on a query word in a multi-line query builder call" do
      expected_msg =
        ~r/^lib\/my_app\/channel\.ex:14: .+ mixes a function call with query words, got: /

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("""
        fn messages ->
          messages
          |> sort(created_at)
          |> recent()
        end
        """)
      end
    end

    test "says which functions named like a query stage query(...) would read as the word" do
      for {body, opts, note} <- [
            {"take(sort(messages, created_at), 2)", [defines?: &(&1 == {:take, 2})],
             "take/2 is the query word, not the module's own function (rename it to call it there)"},
            {"messages |> count |> recent(sort(messages, created_at))",
             [defines?: &(&1 in [count: 1, recent: 2])],
             "count/1 is the query word, not the module's own function (rename it to call it there)"},
            {"filter(messages, pinned == true)", [defines?: &(&1 == {:filter, 2})],
             "filter/2 is the query word, not the module's own function (rename it to call it there)"},
            {"take(sort(messages, created_at), 2)",
             [env: %{env() | functions: [{Module3, [take: 2]}]}],
             "take/2 is the query word, not the one imported from #{inspect(Module3)} (call that one through its module)"},
            {"messages |> take(2) |> take(3) |> recent(sort(messages, created_at)) |> count()",
             [defines?: &(&1 in [count: 1, recent: 2, take: 2])],
             "count/1 is the query word, not the module's own function (rename it to call it there), and take/2 is the query word, not the module's own function (rename it to call it there)"}
          ] do
        expected_msg =
          "lib/my_app/channel.ex:12: #{@field} mixes a function call with query words, got: #{body} - wrap the whole body in query(...), where #{note}"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn messages -> #{body} end", opts)
        end
      end
    end

    test "calls an imported function named like a query stage through its module inside query(...)" do
      {_names, body, builder_call?} =
        lower(
          "fn score, messages -> query(if score > 1, do: count(#{inspect(Module3)}.take(messages, 2)), else: 0) end",
          env: %{env() | functions: [{Module3, [take: 2]}]}
        )

      assert builder_call?
      assert emitted(body) =~ "#{inspect(Module3)}.take("
    end

    test "raises on a function that is no query builder called with query words" do
      for {body, opts, spelled} <- [
            {"latest(sort(messages, created_at))", [defines?: fn _function -> false end],
             "latest/1"},
            {"String.upcase(sort(messages, created_at))", [], "String.upcase/1"}
          ] do
        expected_msg =
          "lib/my_app/channel.ex:12: #{@field} calls #{spelled} - #{@vocabulary_reason}"

        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn messages -> #{body} end", opts)
        end
      end
    end

    test "raises on a function the module both defines and imports in a body mixed with query words" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} calls take/2, which the module both defines and imports from #{inspect(Module3)} - rename the function or leave it out of the import"

      for body <- [
            "recent(take(messages, 2), sort(messages, created_at))",
            "recent(sort(messages, created_at), take(messages, 2))"
          ] do
        assert_error Hologram.CompileError, expected_msg, fn ->
          lower("fn messages -> #{body} end",
            defines?: &(&1 in [recent: 2, take: 2]),
            env: %{env() | functions: [{Module3, [take: 2]}]}
          )
        end
      end
    end

    test "offers the query word for a mistake in the arguments of an imported function named like a query stage" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} pins user, which is no argument of its function - add it to the head to read the row's field, or drop the pin to read the queried row's: user - filter/2 is imported from #{inspect(Module3)} here, so wrap the whole body in query(...) for the query word filter"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn messages -> filter(messages, author_id == ^user) end",
          env: %{env() | functions: [{Module3, [filter: 2]}]}
        )
      end
    end

    test "offers no query word for what another call of a body mixed with query words is refused for" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} calls String.upcase/1 - #{@vocabulary_reason}"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower(
          "fn messages, name -> recent(filter(messages, pinned == true), String.upcase(name)) end",
          defines?: &(&1 in [filter: 2, recent: 2])
        )
      end
    end

    test "keeps reading a query builder call below a query stage as part of a query" do
      {_names, body, builder_call?} =
        lower("fn messages -> messages |> sort(created_at) |> recent() |> take(1) end")

      assert builder_call?

      assert emitted(body) ==
               "Hologram.Query.take(recent(Hologram.Query.sort(Derived.field(MyApp.Channel, [:messages]), created_at)), 1)"
    end
  end

  describe "module_attributes/1" do
    test "returns the first read of each module attribute, by name" do
      definition =
        Code.string_to_quoted!("""
        fn score, messages ->
          if score in [@low, @high] and score != @low,
            do: count(filter(messages, position > ^@limit))
        end
        """)

      assert %{high: _high, limit: _limit, low: low} = reads = module_attributes(definition)

      assert map_size(reads) == 3
      assert {:@, [line: 2], [{:low, [line: 2], nil}]} = low
    end

    test "returns nothing for a function reading no module attribute" do
      definition = Code.string_to_quoted!("fn score -> score end")

      assert module_attributes(definition) == %{}
    end
  end

  describe "qualify_stages/1" do
    test "calls the stages through Hologram.Query, nested ones included" do
      {_names, body, _builder_call?} =
        lower("fn messages -> messages |> filter(position > 1) |> count() end")

      qualified_body = qualify_stages(body)

      assert Macro.to_string(qualified_body) ==
               normalize_newlines("""
               Hologram.Query.count(
                 Hologram.Query.filter(Derived.field(MyApp.Channel, [:messages]), position > 1)
               )\
               """)
    end

    test "leaves the module's own query builder as called" do
      {_names, body, _builder_call?} = lower("fn messages -> count(recent(messages)) end")

      qualified_body = qualify_stages(body)

      assert Macro.to_string(qualified_body) ==
               "Hologram.Query.count(recent(Derived.field(MyApp.Channel, [:messages])))"
    end

    test "leaves a call no lowering read as a stage" do
      ast = quote do: count(messages)

      assert qualify_stages(ast) == ast
    end
  end

  describe "validate_no_unquote!/3" do
    test "returns :ok for a function without an unquote" do
      definition =
        Code.string_to_quoted!("fn messages -> count(filter(messages, score > ^@limit)) end")

      assert validate_no_unquote!(:points, definition, env()) == :ok
    end

    test "raises on an unquote, wherever it stands" do
      for {body, name} <- [
            {"unquote(score)", "unquote"},
            {"count(filter(messages, score > unquote(limit)))", "unquote"},
            {"count(filter(messages, channel.unquote(field) == 1))", "unquote"},
            {"count(filter(messages, score in [unquote_splicing(scores)]))", "unquote_splicing"}
          ] do
        definition = Code.string_to_quoted!("fn messages ->\n  #{body}\nend", line: 12)

        assert_error Hologram.CompileError,
                     ~r/:13: derived field :points in .+ uses #{name} - a derived field's function reads a value of the module body through a module attribute, pinned in a query: \^@name$/,
                     fn -> validate_no_unquote!(:points, definition, env()) end
      end
    end
  end
end
