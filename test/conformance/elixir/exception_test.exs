defmodule Hologram.Conformance.Elixir.ExceptionTest do
  use Hologram.Test.StdlibCase, async: false

  test "exception_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "exception_test"}, tmp_dir,
      # - Enum, :erlang: "annotates undefined function error with suggestions" looks up functions with
      #   a similar name among all functions of these modules.
      # - ExceptionTest: "normalize/2" names functions of the test module that nothing calls.
      # - Integer: "annotates undefined function clause error with macro hints" looks up a macro.
      # - Kernel: "format_stacktrace/1 from file" evaluates code, which calls a macro by a name known
      #   only at run time.
      # - KeyError, UndefinedFunctionError: the "blaming" tests that expect hints call the blame/2 of
      #   these exceptions, which a page leaves out on purpose.
      # - :counters: "system_limit on counters" calls it on a module held in a variable, and a page
      #   doesn't bundle those on its own yet (#1305).
      called: [
        Enum,
        ExceptionTest,
        Integer,
        Kernel,
        KeyError,
        UndefinedFunctionError,
        :counters,
        :erlang
      ],
      failing: [
        {"read, copy, rename and link files, and the client has no files yet (#1532)",
         [
           :"doctest module File.CopyError (1)",
           :"doctest module File.Error (1)",
           :"doctest module File.LinkError (1)",
           :"doctest module File.RenameError (1)"
         ]},
        {"start processes and wait for their answers, which a case can't do until it runs in " <>
           "its own process (#2996)",
         [
           :"test format_exit/1 format_exit/1 with nested calls and exception",
           :"test format_exit/1 with nested calls",
           :"test format_exit/1 with supervisor errors"
         ]},
        {"define a module, which waits for a message, and a case can't do that until it runs " <>
           "in its own process (#2996), and past that load the module's code, which the " <>
           "client can't do yet either (#2318)",
         [
           :"test blaming does not annotate undefined function clause error with callback hints when callback is optional",
           :"test message/1"
         ]},
        {"define a module, which waits for a message, and a case can't do that until it runs " <>
           "in its own process (#2996), and past that load the module's code (#2318), write " <>
           "it to a file (#1532) and look it up through the code server (#2318), which the " <>
           "client can't do yet either",
         [
           :"test blaming annotates function clause errors",
           :"test blaming annotates undefined function error with module suggestions",
           :"test blaming handles operators precedence",
           :"test blaming unit tests annotates args and clauses from mfa",
           :"test blaming unit tests annotates clauses errors"
         ]},
        {"defines a module, which waits for a message, and a case can't do that until it " <>
           "runs in its own process (#2996), and past that loads the module's code (#2318), " <>
           "writes it to a file (#1532), looks it up through the code server (#2318) and " <>
           "prints structs through their own Inspect implementation (#2972), which the " <>
           "client can't do yet either",
         [:"test blaming reverts is_struct macro on guards for blaming"]},
        {"evaluates code, which the client can't do yet (#2330), and the code defines a " <>
           "module, which waits for a message, and a case can't do that until it runs in " <>
           "its own process (#2996), and loads the module's code, which the client can't do " <>
           "yet either (#2318)", [:"test format_stacktrace/1 from module"]},
        {"calls ExUnit's capture server, which the page doesn't start, and past that " <>
           "evaluates code (#2330) that defines a module (#2318), which the client can't do " <>
           "yet",
         [:"test blaming annotates undefined function clause error with callback hints"]},
        {"the client doesn't print structs through their own Inspect implementation yet (#2972)",
         [
           :"test binary constructor error info on binary concatenation",
           :"test blaming annotates key error with suggestions for structs"
         ]},
        {"expects the BEAM's order of a small map's atom keys, which Elixir doesn't promise, and " <>
           "the client orders them differently on purpose",
         [:"test blaming annotates key error with suggestions if keys are atoms"]}
      ]
    )
  end
end
