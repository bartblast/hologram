defmodule HologramFeatureTests.OperatorsTest do
  use HologramFeatureTests.TestCase, async: true
  alias HologramFeatureTests.OperatorsPage

  @boolean_a true
  @boolean_b false

  @float_a 123.0

  @integer_a 123
  @integer_b 234
  @integer_c 345

  @list_a [1, 2, 3]
  @list_b [2, 3, 4]
  @list_float [1.0]
  @list_integer [1]

  @map_a %{a: @integer_a, b: @integer_b}
  @map_b %{a: @integer_a}

  @range_a @integer_a..@integer_c

  @string_a "aaa"
  @string_b "bbb"

  describe "overridable general operators" do
    feature "unary +", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='unary+']"))
      |> assert_text(css("#result"), inspect(+@integer_a))
    end

    feature "unary -", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='unary-']"))
      |> assert_text(css("#result"), inspect(-@integer_a))
    end

    feature "unary - (zero)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='unary-_zero']"))
      |> assert_text(css("#result"), ~r/^-0\.0$/)
    end

    feature "unary - (negative zero)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='unary-_negative_zero']"))
      |> assert_text(css("#result"), ~r/^0\.0$/)
    end

    feature "+", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='+']"))
      |> assert_text(css("#result"), inspect(@integer_a + @integer_b))
    end

    feature "-", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='-']"))
      |> assert_text(css("#result"), inspect(@integer_a - @integer_b))
    end

    feature "*", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='*']"))
      |> assert_text(css("#result"), inspect(@integer_a * @integer_b))
    end

    feature "/", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='/']"))
      |> assert_text(css("#result"), inspect(@integer_a / @integer_b))
    end

    feature "++", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='++']"))
      |> assert_text(css("#result"), inspect(@list_a ++ @list_b))
    end

    feature "++ (empty left list)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='++ (empty left list)']"))
      |> assert_text(css("#result"), inspect(3))
    end

    feature "--", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='--']"))
      |> assert_text(css("#result"), inspect(@list_a -- @list_b))
    end

    feature "and", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='and']"))
      |> assert_text(css("#result"), inspect(wrap_term(@boolean_a) and wrap_term(@boolean_b)))
    end

    feature "&&", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='&&']"))
      |> assert_text(css("#result"), inspect(wrap_term(@boolean_a) && wrap_term(@boolean_b)))
    end

    feature "or", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='or']"))
      |> assert_text(css("#result"), inspect(wrap_term(@boolean_a) or wrap_term(@boolean_b)))
    end

    feature "||", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='||']"))
      |> assert_text(css("#result"), inspect(wrap_term(@boolean_a) || wrap_term(@boolean_b)))
    end

    feature "not", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='not']"))
      |> assert_text(css("#result"), inspect(not @boolean_a))
    end

    feature "!", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='!']"))
      |> assert_text(css("#result"), inspect(!wrap_term(@boolean_a)))
    end

    feature "in (list)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='in (list)']"))
      |> assert_text(css("#result"), inspect(@integer_a in @list_a))
    end

    feature "in (map)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='in (map)']"))
      |> assert_text(css("#result"), inspect({:a, @integer_a} in @map_a))
    end

    feature "in (range)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='in (range)']"))
      |> assert_text(css("#result"), inspect(@integer_b in @range_a))
    end

    feature "not in (list)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='not in (list)']"))
      |> assert_text(css("#result"), inspect(@integer_a not in @list_a))
    end

    feature "not in (map)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='not in (map)']"))
      |> assert_text(css("#result"), inspect({:a, @integer_a} not in @map_a))
    end

    feature "not in (range)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='not in (range)']"))
      |> assert_text(css("#result"), inspect(@integer_b not in @range_a))
    end

    feature "@", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='@']"))
      |> assert_text(css("#result"), inspect(@integer_c))
    end

    feature "..", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='..']"))
      |> assert_text(css("#result"), inspect(@integer_a..@integer_b))
    end

    feature "..//", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='..//']"))
      |> assert_text(css("#result"), inspect(@integer_a..@integer_b//@integer_c))
    end

    feature "<>", %{session: session} do
      expected = inspect(@string_a <> @string_b)

      session
      |> visit(OperatorsPage)
      |> click(css("button[id='<>']"))
      |> assert_text(css("#result"), expected)
    end

    feature "|>", %{session: session} do
      expected =
        @integer_a
        |> OperatorsPage.fun_1()
        |> OperatorsPage.fun_2()

      session
      |> visit(OperatorsPage)
      |> click(css("button[id='|>']"))
      |> assert_text(css("#result"), inspect(expected))
    end
  end

  describe "special form operators" do
    feature "^", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='^']"))
      |> assert_text(css("#result"), inspect(@integer_b))
    end

    feature ". (remote call)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='. (remote call)']"))
      |> assert_text(css("#result"), inspect([@integer_a, @integer_b, @integer_c]))
    end

    feature ". (anonymous function call)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='. (anonymous function call)']"))
      |> assert_text(css("#result"), inspect(@integer_c * @integer_c))
    end

    feature ". (map access)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='. (map access)']"))
      |> assert_text(css("#result"), inspect(@integer_b))
    end

    feature "=", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='=']"))
      |> assert_text(css("#result"), inspect(@integer_a))
    end

    feature "& (remote function)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='& (remote function)']"))
      |> assert_text(css("#result"), inspect([@integer_a, @integer_b, @integer_c]))
    end

    feature "& (local function)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='& (local function)']"))
      |> assert_text(css("#result"), inspect(@integer_a * 4))
    end

    feature "& (anonymous function)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='& (anonymous function)']"))
      |> assert_text(css("#result"), inspect(@integer_a * 5))
    end

    feature "::", %{session: session} do
      expected = inspect(<<@float_a::float>>)

      session
      |> visit(OperatorsPage)
      |> click(css("button[id='::']"))
      |> assert_text(css("#result"), expected)
    end

    feature "| (improper list tail)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='| (improper list tail)']"))
      |> assert_text(css("#result"), inspect({true, true}))
    end
  end

  describe "comparison operators" do
    feature "==", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='==']"))
      |> assert_text(css("#result"), inspect(wrap_term(@integer_a) == wrap_term(@integer_a)))
    end

    feature "===", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='===']"))
      |> assert_text(css("#result"), inspect(wrap_term(@integer_a) === wrap_term(@float_a)))
    end

    feature "!=", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='!=']"))
      |> assert_text(css("#result"), inspect(@integer_a != @integer_b))
    end

    feature "!==", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='!==']"))
      |> assert_text(css("#result"), inspect(@integer_a !== @float_a))
    end

    feature "=== (map)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='=== (map)']"))
      |> assert_text(css("#result"), inspect(@map_b === @map_a))
    end

    feature "== (map)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='== (map)']"))
      |> assert_text(css("#result"), inspect(@map_b == @map_a))
    end

    feature "== (nested number)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='== (nested number)']"))
      |> assert_text(css("#result"), inspect(@list_integer == @list_float))
    end

    feature "== (non-text binaries)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='== (non-text binaries)']"))
      |> assert_text(css("#result"), inspect({false, false, true, true}))
    end

    feature "<", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='<']"))
      |> assert_text(css("#result"), inspect(@integer_a < @integer_b))
    end

    feature ">", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='>']"))
      |> assert_text(css("#result"), inspect(@integer_b > @integer_a))
    end

    feature "<=", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='<=']"))
      |> assert_text(css("#result"), inspect(@integer_a <= @integer_b))
    end

    feature ">=", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='>=']"))
      |> assert_text(css("#result"), inspect(@integer_b >= @integer_a))
    end

    feature "< (non-text binaries)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='< (non-text binaries)']"))
      |> assert_text(css("#result"), inspect({false, true, false, true}))
    end

    feature "< (atoms above U+FFFF)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='< (atoms above U+FFFF)']"))
      |> assert_text(css("#result"), inspect({true, false, true, false}))
    end
  end

  describe "custom and overriden operators" do
    feature "+++ (custom)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='+++ (custom)']"))
      |> assert_text(css("#result"), inspect(@integer_a * @integer_b - @integer_a))
    end

    feature "+ (overriden)", %{session: session} do
      session
      |> visit(OperatorsPage)
      |> click(css("button[id='+ (overriden)']"))
      |> assert_text(css("#result"), inspect(@integer_a * @integer_b))
    end
  end
end
