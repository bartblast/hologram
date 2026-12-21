defmodule Hologram.Compiler.Context do
  @moduledoc false

  alias Hologram.Compiler.IR

  # arity and function name the definition being encoded, which anonymous
  # functions defined inside it are named after, the way the BEAM names them.
  # guard? marks the guard being encoded - a guard that fails is a guard that
  # didn't hold, never a raise, so its calls record no line.
  # async_copy_mfas are the functions that get a waiting copy (see
  # CallGraph.list_async_copy_mfas/2), and copy? marks waiting code being encoded - a waiting
  # copy or a waiting function, or the waiting body of a closure built there - whose closures get
  # a waiting body.
  # clause is the outermost function clause being encoded, nil outside of one.
  # capture? marks the body of a function capture, whose call is made by the code that calls the
  # capture, not by the function that holds it.
  # fun_arity is the arity the BEAM gives the innermost function it makes of a part of the
  # definition being encoded, like an anonymous function, a comprehension's generator or the else
  # clauses of a with, nil outside of one: its own args plus the outer variables it uses.
  # literal_sets? says the code being encoded has a place where the sets of
  # literals it looks values up in get declared.
  @type t :: %__MODULE__{
          arity: non_neg_integer | nil,
          async?: bool,
          async_copy_mfas: MapSet.t(mfa),
          async_mfas: MapSet.t(mfa),
          capture?: bool,
          clause: IR.FunctionClause.t() | nil,
          copy?: bool,
          fun_arity: non_neg_integer | nil,
          function: atom | nil,
          guard?: bool,
          literal_sets?: bool,
          match_operator?: bool,
          module: module,
          pattern?: bool
        }

  defstruct arity: nil,
            async?: false,
            async_copy_mfas: MapSet.new(),
            async_mfas: MapSet.new(),
            capture?: false,
            clause: nil,
            copy?: false,
            fun_arity: nil,
            function: nil,
            guard?: false,
            literal_sets?: false,
            match_operator?: false,
            module: nil,
            pattern?: false
end
