defmodule HologramPagesBenchmark.RawPage do
  use Hologram.Page

  # The nested branches are what one of the actions measures.
  # credo:disable-for-this-file Credo.Check.Refactor.CyclomaticComplexity
  # credo:disable-for-this-file Credo.Check.Refactor.Nesting

  alias HologramPagesBenchmark.RawCalls

  route "/raw"

  layout HologramPagesBenchmark.Components.Layout

  # Plain computation with hardly any rendering, so a change to the compiler's output shows up
  # undiluted. Each button runs one kind of code many times over and shows the result, so none of
  # the work can be dropped. Only scenarios/raw.exs measures this page, so it's not in the nav:
  # a link would change what every other page loads and renders.
  #
  # Every loop runs in chunks of @chunk steps, a chunk being one recursion. Code compiled from
  # Elixir source, rather than from bytecode, uses the browser's stack for every step, tail calls
  # included, and overflows it on a much longer recursion.
  #
  # The sizes make an action take at least about 1 ms with the faster of the two compilers, since
  # the browser's clock moves in steps of 0.1 ms.
  @chunk 250

  # As long as a chunk, since walking it takes one step per byte.
  @text String.duplicate("The 25 quick brown foxes.", div(@chunk, 25))

  # The terms the constant matches and the raising guards get. They're in the state so that the
  # Erlang compiler can't see them and work out a match or a guard in advance.
  state :guarded, :any, default: {[3, 4], %{a: 1}}
  state :nodes, :any, default: {{:num, 0}, {:num, 1}, {:num, 2}}

  state :result, :integer, default: 0
  state :seed, :integer, default: 0

  def template do
    ~HOLO"""
    <p>
      <button id="fib" $click="fib">Recursive calls</button>
      <button id="nested" $click="nested">Nested branches</button>
      <button id="loop" $click="loop">Plain loop</button>
      <button id="integer-match" $click="integer_match">Integer matches</button>
      <button id="arithmetic" $click="arithmetic">Arithmetic and comparisons</button>
      <button id="raising-guard" $click="raising_guard">Guards that raise</button>
      <button id="constant-match" $click="constant_match">Constant matches</button>
      <button id="remote-call" $click="remote_call">Calls between modules</button>
      <button id="fun-call" $click="fun_call">Fun calls</button>
      <button id="binary-match" $click="binary_match">Binary matching</button>
    </p>
    <p>{@seed}: {@result}</p>
    """
  end

  # Calls of a function to itself, not in tail position, with a small integer match, subtractions
  # and an addition around each. fib(20) makes 21,891 calls.
  def action(:fib, _params, component), do: put_state(component, :result, fib(20))

  # Branching: case, if, cond and with, up to six levels deep. 5,000 runs, each through several
  # branches. The seed shifts the numbers by one on every click.
  def action(:nested, _params, component) do
    seed = component.state.seed + 1
    put_state(component, seed: seed, result: nested_chunks(20, seed, 0))
  end

  # A tail call with a subtraction, an addition and a rem, so mostly what it takes to go round a
  # loop. 50,000 steps, since a step is so short.
  def action(:loop, _params, component) do
    put_state(component, :result, loop_chunks(200, 0))
  end

  # Picking a clause by a literal integer, in a function with ten of them and in a case with
  # four far apart, which one step in five matches none of. 25,000 steps of both matches.
  def action(:integer_match, _params, component) do
    put_state(component, :result, integer_match_chunks(100, 0))
  end

  # Arithmetic and comparisons of small integers, <, >, +, * and div, in a guard and in a body.
  # 50,000 steps, since a step is only a few operations.
  def action(:arithmetic, _params, component) do
    put_state(component, :result, arithmetic_chunks(200, 0))
  end

  # Guards that raise, which only means that the clause doesn't match: map_size/1 of a list and
  # hd/1 of a map. 500 steps of both guards, far fewer than the other loops take, since a raising
  # guard costs hundreds of times what one that holds does.
  def action(:raising_guard, _params, component) do
    put_state(component, :result, raising_guard_chunks(2, component.state.guarded, 0))
  end

  # Matching a tuple that is a constant as a whole, like {:num, 0}, which the Erlang compiler keeps
  # as one comparison with a ready term. 25,000 steps of one or two such matches.
  def action(:constant_match, _params, component) do
    put_state(component, :result, constant_match_chunks(100, component.state.nodes, 0))
  end

  # Calls to functions of another module that do next to nothing. 25,000 steps of two calls.
  def action(:remote_call, _params, component) do
    put_state(component, :result, remote_call_chunks(100, 0))
  end

  # Calls of funs: a captured function, and an anonymous one that holds a variable from outside.
  # 25,000 steps of one call, the two funs taking turns. If each had a place of its own in the
  # call, the Erlang compiler would see which function the captured one is and call it directly.
  def action(:fun_call, _params, component) do
    offset = component.state.seed + 1
    result = fun_call_chunks(100, &wrap/1, fn acc -> acc + offset end, 0)

    put_state(component, :result, result)
  end

  # Walking a binary byte by byte with <<char, rest::binary>>. 100 walks of a text of 250 bytes, so
  # 25,000 steps. It's many walks of a short text since one walk is one recursion.
  def action(:binary_match, _params, component) do
    put_state(component, :result, binary_match_chunks(100, 0))
  end

  defp fib(0), do: 0
  defp fib(1), do: 1
  defp fib(n), do: fib(n - 1) + fib(n - 2)

  defp loop_chunks(0, acc), do: acc
  defp loop_chunks(n, acc), do: loop_chunks(n - 1, loop(@chunk, acc + n))

  defp loop(0, acc), do: acc
  defp loop(n, acc), do: loop(n - 1, rem(acc + n, 1_000))

  defp integer_match_chunks(0, acc), do: acc

  defp integer_match_chunks(n, acc) do
    integer_match_chunks(n - 1, integer_match_loop(@chunk, acc))
  end

  defp integer_match_loop(0, acc), do: acc

  defp integer_match_loop(n, acc) do
    integer_match_loop(n - 1, rem(acc + digit(rem(n, 10)) + status(rem(n, 5) * 100 + 200), 1_000))
  end

  defp digit(0), do: 7
  defp digit(1), do: 3
  defp digit(2), do: 9
  defp digit(3), do: 1
  defp digit(4), do: 8
  defp digit(5), do: 2
  defp digit(6), do: 6
  defp digit(7), do: 4
  defp digit(8), do: 5
  defp digit(9), do: 11

  defp status(code) do
    case code do
      200 -> 1
      300 -> 2
      400 -> 3
      500 -> 4
      _other -> 5
    end
  end

  defp arithmetic_chunks(0, acc), do: acc
  defp arithmetic_chunks(n, acc), do: arithmetic_chunks(n - 1, arithmetic_loop(0, @chunk, acc))

  defp arithmetic_loop(n, last, acc) when n < last do
    next = if acc > 10_000, do: div(acc, 7), else: acc * 2 + n

    arithmetic_loop(n + 1, last, next)
  end

  defp arithmetic_loop(_n, _last, acc), do: acc

  defp raising_guard_chunks(0, _terms, acc), do: acc

  defp raising_guard_chunks(n, terms, acc) do
    raising_guard_chunks(n - 1, terms, raising_guard_loop(@chunk, terms, acc))
  end

  defp raising_guard_loop(0, _terms, acc), do: acc

  defp raising_guard_loop(n, {list, map} = terms, acc) do
    raising_guard_loop(n - 1, terms, acc + safe_size_kind(list) + safe_head_kind(map))
  end

  # Code compiled from Elixir source lets the error out of the guard, so it's rescued here to the
  # result of the clause that should have matched. There this action times the raise and
  # the rescue. Code compiled from bytecode never gets to the rescue.
  defp safe_size_kind(term) do
    size_kind(term)
  rescue
    _error -> 2
  end

  defp safe_head_kind(term) do
    head_kind(term)
  rescue
    _error -> 3
  end

  defp size_kind(term) when map_size(term) > 0, do: 1
  defp size_kind(_term), do: 2

  defp head_kind(term) when hd(term) > 0, do: 1
  defp head_kind(_term), do: 3

  defp constant_match_chunks(0, _nodes, acc), do: acc

  defp constant_match_chunks(n, nodes, acc) do
    constant_match_chunks(n - 1, nodes, constant_match_loop(@chunk, nodes, acc))
  end

  defp constant_match_loop(0, _nodes, acc), do: acc

  # The nodes take turns, so each clause of node_kind/2 gets its share.
  defp constant_match_loop(n, {left, right, other}, acc) do
    constant_match_loop(n - 1, {right, other, left}, acc + node_kind(left, right))
  end

  # A constant per argument: two constants for the same argument would be compiled to a check of
  # the tag and a match on the integer.
  defp node_kind({:num, 0}, _right), do: 1
  defp node_kind(_left, {:num, 2}), do: 2
  defp node_kind(_left, _right), do: 3

  defp remote_call_chunks(0, acc), do: acc
  defp remote_call_chunks(n, acc), do: remote_call_chunks(n - 1, remote_call_loop(@chunk, acc))

  defp remote_call_loop(0, acc), do: acc

  defp remote_call_loop(n, acc) do
    next =
      n
      |> RawCalls.add(acc)
      |> RawCalls.wrap()

    remote_call_loop(n - 1, next)
  end

  defp fun_call_chunks(0, _fun, _next_fun, acc), do: acc

  defp fun_call_chunks(n, fun, next_fun, acc) do
    fun_call_chunks(n - 1, fun, next_fun, fun_call_loop(@chunk, fun, next_fun, acc))
  end

  defp fun_call_loop(0, _fun, _next_fun, acc), do: acc

  defp fun_call_loop(n, fun, next_fun, acc) do
    fun_call_loop(n - 1, next_fun, fun, fun.(acc))
  end

  defp wrap(acc) when acc > 1_000, do: 0
  defp wrap(acc), do: acc

  defp binary_match_chunks(0, acc), do: acc
  defp binary_match_chunks(n, acc), do: binary_match_chunks(n - 1, walk(@text, acc + n))

  defp walk(<<char, rest::binary>>, acc), do: walk(rest, rem(acc + char, 10_007))
  defp walk(<<>>, acc), do: acc

  defp nested_chunks(0, _seed, acc), do: acc

  defp nested_chunks(n, seed, acc) do
    nested_chunks(n - 1, seed + n, nested_loop(@chunk, seed, acc))
  end

  defp nested_loop(0, _seed, acc), do: acc

  defp nested_loop(n, seed, acc) do
    nested_loop(n - 1, seed, rem(acc + nested(n + seed), 10_007))
  end

  defp nested(n) do
    case rem(n, 4) do
      0 ->
        if rem(n, 3) == 0, do: n, else: n + 1

      kind ->
        case {kind, rem(n, 5)} do
          {1, rest} when rest > 2 ->
            rest

          {_kind, rest} ->
            cond do
              rest == 0 ->
                1

              rem(n, 7) == 0 ->
                with {:ok, value} <- check(n), true <- value > 10 do
                  if rem(value, 2) == 0 do
                    case value do
                      value when value > 1_000 -> div(value, 2)
                      value -> value
                    end
                  else
                    value + 2
                  end
                else
                  false -> 3
                  :error -> 4
                end

              true ->
                rest + kind
            end
        end
    end
  end

  defp check(n) when rem(n, 11) == 0, do: :error
  defp check(n), do: {:ok, n}
end
