defmodule Hologram.Entity.DerivedExpressionTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Entity.DerivedExpression

  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module53

  @field "derived field :unread_count in MyApp.Channel"

  @vocabulary_reason "a derived field is query vocabulary, evaluated by the database - Elixir over a row is a plain def in the module, called where the row is used"

  defp env do
    %{
      __ENV__
      | file: Path.join(File.cwd!(), "lib/my_app/channel.ex"),
        line: 7,
        module: MyApp.Channel
    }
  end

  # The module defines every function its body calls, unless told otherwise.
  defp lower(code, opts \\ []) do
    definition = Code.string_to_quoted!(code, line: 12)
    env = Keyword.get(opts, :env, env())
    defines? = Keyword.get(opts, :defines?, fn _function -> true end)
    attribute_values = Keyword.get(opts, :attribute_values, %{})

    function(:unread_count, definition, env, defines?, attribute_values)
  end

  describe "function/5" do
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
            "fn score, messages -> if score > 1, do: take(recent(messages), 1), else: messages end",
            "fn score, messages -> if score > 1, do: messages, else: take(recent(messages), 1) end"
          ] do
        {_names, _body, builder_call?} = lower(code)

        assert builder_call?
      end
    end

    test "reports a query builder called in an operand of <>" do
      {_names, _body, builder_call?} =
        lower("fn name, messages -> name <> count(MyApp.Queries.recent(messages)) end")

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
        lower("fn score, kind -> if score > @high and kind in @kinds, do: @label end",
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
        lower("fn score, nickname -> score > String.length(nickname) end")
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
        lower("fn name -> name <> capitalized(name) end", env: env)
      end
    end

    test "raises on a query builder the module imports compared with a field" do
      env = %{env() | functions: [{Module53, [constant: 0]}]}

      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} calls #{inspect(Module53)}.constant/0 where a value goes - a call to another module builds a query, so it stands where a query goes"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn score -> score == constant() end", env: env)
      end
    end

    test "raises on a query builder where a value goes" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} calls MyApp.Queries.label/1 where a value goes - a call to another module builds a query, so it stands where a query goes"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn name, channel -> name <> MyApp.Queries.label(channel) end")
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
        lower("fn messages -> count(messages) > 5 end")
      end
    end

    test "raises on a value on the left of a comparison" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} compares 0 on the left - a comparison reads a field on its left and what it is compared with on its right"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn score -> 0 < score end")
      end
    end

    test "raises on a comparison with what is no value or field" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} compares with count(messages) - the other side of a comparison is a value, an @attribute or a field"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn score, messages -> score > count(messages) end")
      end
    end

    test "raises on a field compared with itself" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} compares score with itself, which is always false"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn score -> score > score end")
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
        lower("fn score -> if score == score, do: 1, else: 2 end")
      end
    end

    test "raises on a path compared with itself" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} compares channel.score with itself, which is always true"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn channel -> channel.score == channel.score end")
      end
    end

    test "raises at the membership's line on a list holding a field" do
      expected_msg =
        "lib/my_app/channel.ex:13: #{@field} looks a field up in [1, other] - the right side of in is a list of values or an @attribute"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("""
        fn score, other ->
          score in [1, other]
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
        lower("fn score -> if score, do: 1, else: 2 end")
      end
    end

    test "raises on if with an option other than do and else" do
      expected_msg =
        "lib/my_app/channel.ex:12: #{@field} uses if with [do: 1, after: 2] - #{@vocabulary_reason}"

      assert_error Hologram.CompileError, expected_msg, fn ->
        lower("fn score -> if score > 1, do: 1, after: 2 end")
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
        "lib/my_app/channel.ex:12: #{@field} holds the condition name == \"x\" where a value goes - a condition stands as the whole body or as the condition of if"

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
