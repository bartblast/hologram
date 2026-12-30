defmodule Hologram.Conformance.Elixir.ProtocolTest do
  use Hologram.Test.StdlibCase, async: false

  test "protocol_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "protocol_test"}, tmp_dir,
      # The "defimpl" tests call the functions of these implementations on a module held in a
      # variable, and a page doesn't bundle those on its own yet (#1305).
      called: [
        ProtocolTest.Derivable.ProtocolTest.ImplStruct,
        ProtocolTest.Sample.ProtocolTest.ImplStruct,
        ProtocolTest.WithAny.ProtocolTest.ImplStruct
      ],
      failing: [
        {"ask the code server, which the client doesn't have (#2318), for the folder of a " <>
           "library, and past that read the files in it, which the client can't do yet (#1532)",
         [
           :"doctest Protocol.extract_impls/2 (2)",
           :"doctest Protocol.extract_protocols/1 (1)"
         ]},
        {"needs a port, and the client has none", [:"test protocol implementations without any"]},
        {"compares the path of its source file with the one in a module's compile info, which the " <>
           "client leaves out on purpose",
         [:"test derived implementation keeps local file/line info"]},
        {"define a module, which waits for a message, and a case can't do that until it runs " <>
           "in its own process (#2996), and past that load the module's code, which the " <>
           "client can't do yet either (#2318)",
         [
           :"test defimpl with multiple for",
           :"test derive protocol explicitly via API",
           :"test derives protocol explicitly with options",
           :"test errors cannot derive without any implementation"
         ]},
        {"defines modules, which waits for a message, and a case can't do that until it runs " <>
           "in its own process (#2996), and past that loads the modules' code (#2318), " <>
           "writes it to files (#1532) and asks the code server for the modules' docs " <>
           "(#2318), which the client can't do yet either",
         [:"test protocol documentation and deprecated"]},
        {"evaluates code, which the client can't do yet (#2330)",
         [:"test defimpl without :for option when outside a module"]},
        {"call ExUnit's capture server, which the page doesn't start, and past that define a " <>
           "module, which the client can't do yet (#2318)",
         [
           :"test warnings when @callbacks and friends are defined inside a protocol",
           :"test warnings when deriving after struct",
           :"test warnings when deriving with no struct",
           :"test warnings with no definitions"
         ]},
        {"sets a compiler option, which calls a process and waits for its answer, and a case " <>
           "can't do that until it runs in its own process (#2996), and past that defines a " <>
           "module, whose code the client can't load yet (#2318)",
         [:"test protocols always keep debug_info"]}
      ]
    )
  end
end
