defmodule Hologram.Conformance.Elixir.RecordTest do
  use Hologram.Test.StdlibCase, async: false

  test "record_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "record_test"}, tmp_dir,
      # "records visibility" looks up a macro of the test module that nothing calls at run time.
      called: [RecordTest],
      failing: [
        {"ask the code server, which the client doesn't have (#2318), for the folder of a " <>
           "library, and past that read a file in it, which the browser doesn't have",
         [
           :"doctest Record.extract/2 (2)",
           :"test extract/2 extracts information from an Erlang file",
           :"test extract/2 handles nested records too",
           :"test extract_all/1 extracts all records information from an Erlang file"
         ]},
        {"defines a module, which waits for a message, and a case can't do that until it " <>
           "runs in its own process (#2996), and past that asks the code server for the " <>
           "folder of a library (#2318), which the client doesn't have, reads a file in it, " <>
           "which the browser doesn't have, and loads the module's code, which the client " <>
           "can't do yet either (#2318)", [:"test extract/2 with defstruct"]},
        {"reads how long assert_receive waits from ExUnit's application env, which the page " <>
           "doesn't have", [:"test nested records preserve side-effects order"]},
        {"define a module, which waits for a message, and a case can't do that until it runs " <>
           "in its own process (#2996), and past that load the module's code, which the " <>
           "client can't do yet either (#2318)",
         [
           :"test macro and record with the same name defined",
           :"test records defined multiple times"
         ]},
        {"defines a module, which waits for a message, and a case can't do that until it " <>
           "runs in its own process (#2996), and past that loads the module's code (#2318), " <>
           "writes it to a file (#3180) and asks the code server for its docs (#2318), " <>
           "which the client can't do yet either", [:"test docs metadata"]},
        {"calls ExUnit's capture server, which the page doesn't start, and past that defines " <>
           "a module, which the client can't do yet (#2318)",
         [:"test warnings warns on bad record update input"]},
        {"calls ExUnit's capture server, which the page doesn't start, and past that " <>
           "evaluates code (#2330) that defines a module (#2318), which the client can't do " <>
           "yet", [:"test warnings defrecord warns with duplicate keys"]}
      ]
    )
  end
end
