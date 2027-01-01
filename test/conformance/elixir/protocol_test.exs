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
        {"look for the folder of a library to read the files in it, and the client has no " <>
           "files yet (#1532)",
         [
           :"doctest Protocol.extract_impls/2 (2)",
           :"doctest Protocol.extract_protocols/1 (1)"
         ]},
        {"needs a port, and the client has none", [:"test protocol implementations without any"]},
        {"compares the path of its source file with the one in a module's compile info, which the " <>
           "client leaves out on purpose",
         [:"test derived implementation keeps local file/line info"]},
        {"define a module, which the client can't do yet (#3287)",
         [
           :"test defimpl with multiple for",
           :"test derive protocol explicitly via API",
           :"test derives protocol explicitly with options",
           :"test errors cannot derive without any implementation",
           :"test protocols always keep debug_info"
         ]},
        {"defines modules (#3287), writes them to files (#3180) and reads their docs " <>
           "from there (#1532), which the client can't do yet",
         [:"test protocol documentation and deprecated"]},
        {"call ExUnit's capture server, which the page doesn't start, and past that define a " <>
           "module, which the client can't do yet (#3287)",
         [
           :"test warnings when @callbacks and friends are defined inside a protocol",
           :"test warnings when deriving after struct",
           :"test warnings when deriving with no struct",
           :"test warnings with no definitions"
         ]}
      ]
    )
  end
end
