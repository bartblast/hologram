defmodule Hologram.ExJsConsistency.Erlang.ErtsInternalTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/erts_internal_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  import ExUnit.CaptureLog
  import Hologram.Test.BytecodeRunner, only: [compile_erlang: 1]

  @moduletag :consistency

  # The chunks of a small BEAM file.
  @beam_tables [
    {"AtU8", <<2::32, 1, "m", 1, "f">>},
    {"Code", <<16::32, 0::32, 0::32, 2::32, 1::32, 3>>},
    {"ImpT", <<1::32, 1::32, 2::32, 0::32>>},
    {"ExpT", <<1::32, 2::32, 0::32, 1::32>>},
    {"FunT", <<1::32, 2::32, 0::32, 1::32, 0::32, 0::32, 7::32>>},
    {"LitT", <<0::32, 1::32, 2::32, 131, 106>>},
    {"Line", <<0::32, 0::32, 0::32, 1::32, 1::32, 18, 81, 0, 1, "x">>},
    {"Type", <<3::32, 1::32, 15, 255>>}
  ]

  # The module whose old code the process code checks look for.
  @loaded_module :erts_internal_test_module

  @missing_program {:spawn_executable, "/nosuch_hologram"}

  defp assert_bad(tables) do
    beam = beam_file_with(tables)

    assert :erts_internal.beamfile_module_md5(beam) == :undefined
  end

  # Fails unless the function raises badarg, with its own name and args in the top frame.
  defp assert_counters_badarg(function, args) do
    {error, top_frame} =
      try do
        apply(:erts_internal, function, args)
        flunk("nothing raised")
      catch
        :error, error ->
          [top_frame | _rest] = __STACKTRACE__
          {error, top_frame}
      end

    assert error == :badarg

    assert top_frame ==
             {:erts_internal, function, args, [error_info: %{module: :erl_erts_errors}]}
  end

  defp assert_wrong_counters_indexes(function, ref, other_args) do
    for index <- [0, -1, 4, 2 ** 64, 1.0, :abc] do
      assert_counters_badarg(function, [ref, index | other_args])
    end
  end

  defp assert_wrong_counters_refs(function, other_args) do
    atomics_ref = :erts_internal.atomics_new(3, 1)

    for ref <- [:abc, make_ref(), atomics_ref, :ets.new(:my_table, [])] do
      assert_counters_badarg(function, [ref | other_args])
    end
  end

  defp assert_wrong_counters_values(function, ref, values) do
    :erts_internal.counters_put(ref, 1, 5)

    for value <- values do
      assert_counters_badarg(function, [ref, 1, value])
    end

    assert :erts_internal.counters_get(ref, 1) == 5
  end

  # A small BEAM file made of the given chunks.
  defp beam_file(chunks) do
    body =
      for {name, bytes} <- chunks, into: "BEAM" do
        padding = rem(4 - rem(byte_size(bytes), 4), 4)
        <<name::binary, byte_size(bytes)::32, bytes::binary, 0::size(padding)-unit(8)>>
      end

    <<"FOR1", byte_size(body)::32, body::binary>>
  end

  # The small BEAM file with some of its chunks replaced, or left out when nil is given.
  defp beam_file_with(tables) do
    @beam_tables
    |> Map.new()
    |> Map.merge(tables)
    |> Enum.reject(fn {_name, bytes} -> is_nil(bytes) end)
    |> beam_file()
  end

  # Returns what the given function gives when old code of the loaded module calls it.
  defp call_from_old_code(fun) do
    load_module()
    test_pid = self()

    spawn_link(@loaded_module, :call, [
      fn ->
        :erlang.delete_module(@loaded_module)
        send(test_pid, {:result, fun.()})
      end
    ])

    assert_receive {:result, result}

    result
  end

  defp closed_port, do: port("0.99999")

  defp counters_array(_context) do
    [ref: :erts_internal.counters_new(3)]
  end

  defp dead_pid do
    {pid, monitor} = spawn_monitor(fn -> :ok end)
    assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}

    pid
  end

  defp ints(values), do: for(value <- values, into: "", do: <<value::32>>)

  # The module's wait/0 waits, and its call/1 calls the given fun, but not as a tail call.
  defp load_module do
    binary =
      compile_erlang("""
      -module(#{@loaded_module}).
      -export([call/1, wait/0]).
      call(Fun) -> Fun(), done.
      wait() -> receive stop -> ok end.
      """)

    on_exit(fn ->
      :code.purge(@loaded_module)
      :code.delete(@loaded_module)
      :code.purge(@loaded_module)
    end)

    {:module, @loaded_module} = :erlang.load_module(@loaded_module, binary)
  end

  defp md5_hex(tables) do
    tables
    |> beam_file_with()
    |> :erts_internal.beamfile_module_md5()
    |> Base.encode16(case: :lower)
  end

  # A PID of another node
  defp remote_pid(node \\ :a@host, creation \\ 7) do
    name = Atom.to_string(node)

    :erlang.binary_to_term(
      <<131, 88, 119, byte_size(name), name::binary, 5::32, 0::32, creation::32>>
    )
  end

  # A port of another node
  defp remote_port(node \\ :a@host) do
    name = Atom.to_string(node)

    :erlang.binary_to_term(<<131, 120, 119, byte_size(name), name::binary, 5::64, 7::32>>)
  end

  # A reference of another node
  defp remote_ref(node \\ :a@host) do
    name = Atom.to_string(node)

    :erlang.binary_to_term(
      <<131, 90, 3::16, 119, byte_size(name), name::binary, 7::32, 3::32, 2::32, 1::32>>
    )
  end

  # Returns the PID of a process that waits in the old code of the loaded module.
  defp spawn_in_old_code do
    load_module()
    pid = spawn(@loaded_module, :wait, [])
    wait_until(fn -> Process.info(pid, :status) == {:status, :waiting} end)
    :erlang.delete_module(@loaded_module)

    pid
  end

  # For a process other than the caller, the BEAM returns a reference and sends the answer. The client
  # always returns the answer.
  defp process_flag_answer(pid, flag, value) do
    ref = :erts_internal.process_flag(pid, flag, value)
    assert is_reference(ref)
    assert_receive {^ref, answer}

    answer
  end

  describe "atomics_new/2" do
    # The client-only test has no counterpart here, as the BEAM aborts when it can't allocate the array:
    # "raises SystemLimitError if the browser can't allocate the array"

    test "returns a new reference on each call" do
      ref_1 = :erts_internal.atomics_new(1, 1)
      ref_2 = :erts_internal.atomics_new(1, 1)

      assert is_reference(ref_1)
      assert is_reference(ref_2)
      refute ref_1 == ref_2
    end

    test "makes a signed array if the lowest bit of the options is set" do
      for opts <- [1, 7] do
        ref = :erts_internal.atomics_new(1, opts)
        assert :atomics.info(ref).max == 2 ** 63 - 1
      end
    end

    test "makes an unsigned array if the lowest bit of the options isn't set" do
      for opts <- [0, 2, 2 ** 64 - 2] do
        ref = :erts_internal.atomics_new(1, opts)
        assert :atomics.info(ref).max == 2 ** 64 - 1
      end
    end

    test "raises ArgumentError if an argument is not valid" do
      for args <- [
            [0, 1],
            [-1, 1],
            [-(2 ** 70), 1],
            [1.0, 1],
            [:abc, 2 ** 64],
            [1, -1],
            [1, :abc],
            [2 ** 61, :abc]
          ] do
        assert_error ArgumentError, "argument error", {:erts_internal, :atomics_new, args}
      end
    end

    test "raises SystemLimitError if an argument is too big" do
      for args <- [[2 ** 61, 1], [2 ** 64, 1], [2 ** 64, :abc], [1, 2 ** 64]] do
        assert_error SystemLimitError,
                     "a system limit has been reached",
                     {:erts_internal, :atomics_new, args}
      end
    end

    test "error frame carries args and error_info" do
      size = wrap_term(0)

      top_frame =
        try do
          :erts_internal.atomics_new(size, 1)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erts_internal, :atomics_new, [0, 1], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "beamfile_chunk/2" do
    setup do
      [beam: beam_file([{"Abcd", <<1, 2, 3, 4, 5>>}, {"Efgh", ""}, {"Ijkl", <<6>>}])]
    end

    test "chunk of the file", %{beam: beam} do
      assert :erts_internal.beamfile_chunk(beam, ~c"Abcd") == <<1, 2, 3, 4, 5>>
    end

    test "last chunk of the file", %{beam: beam} do
      assert :erts_internal.beamfile_chunk(beam, ~c"Ijkl") == <<6>>
    end

    test "the last one of the chunks with the same name" do
      twice = beam_file([{"Abcd", <<1>>}, {"Abcd", <<2>>}])

      assert :erts_internal.beamfile_chunk(twice, ~c"Abcd") == <<2>>
    end

    test "missing chunk", %{beam: beam} do
      assert :erts_internal.beamfile_chunk(beam, ~c"Nope") == :undefined
    end

    test "empty chunk", %{beam: beam} do
      assert :erts_internal.beamfile_chunk(beam, ~c"Efgh") == :undefined
    end

    test "ignores bytes after the end of the file", %{beam: beam} do
      assert :erts_internal.beamfile_chunk(beam <> <<1, 2, 3>>, ~c"Ijkl") == <<6>>
    end

    test "file whose bytes aren't aligned", %{beam: beam} do
      <<_bit::1, unaligned::binary>> = <<1::1, beam::binary>>

      assert :erts_internal.beamfile_chunk(unaligned, ~c"Abcd") == <<1, 2, 3, 4, 5>>
    end

    test "file cut at any point", %{beam: beam} do
      for size <- 0..(byte_size(beam) - 1) do
        cut = binary_part(beam, 0, size)

        assert :erts_internal.beamfile_chunk(cut, ~c"Abcd") == :undefined
      end
    end

    test "chunk without its padding", %{beam: beam} do
      <<"FOR1", size::32, body::binary-size(size - 3), _padding::binary>> = beam
      unpadded = <<"FOR1", size - 3::32, body::binary>>

      assert :erts_internal.beamfile_chunk(unpadded, ~c"Abcd") == :undefined
    end

    test "chunk header cut by the end of the file", %{beam: beam} do
      <<"FOR1", size::32, body::binary>> = beam
      longer = <<"FOR1", size + 4::32, body::binary, 0::32>>

      assert :erts_internal.beamfile_chunk(longer, ~c"Abcd") == :undefined
    end

    test "chunk with a negative size", %{beam: beam} do
      <<start::binary-size(16), _byte, rest::binary>> = beam

      assert :erts_internal.beamfile_chunk(<<start::binary, 255, rest::binary>>, ~c"Abcd") ==
               :undefined
    end

    test "file of another kind", %{beam: beam} do
      for index <- [0, 8] do
        <<start::binary-size(^index), _byte, rest::binary>> = beam

        assert :erts_internal.beamfile_chunk(<<start::binary, 88, rest::binary>>, ~c"Abcd") ==
                 :undefined
      end
    end

    test "raises ArgumentError if the first argument is not a binary", %{beam: beam} do
      for term <- [:abc, <<1::1, 0::1, 1::1>>, [beam]] do
        assert_error ArgumentError,
                     "argument error",
                     {:erts_internal, :beamfile_chunk, [term, ~c"Abcd"]}
      end
    end

    test "raises ArgumentError if the chunk name is not a list of four bytes", %{beam: beam} do
      for name <- [
            :Abcd,
            "Abcd",
            ~c"Abc",
            ~c"Abcde",
            [65, 98, 99, 256],
            [65, 98, 99, -1],
            [65, 98, 99 | 100]
          ] do
        assert_error ArgumentError,
                     "argument error",
                     {:erts_internal, :beamfile_chunk, [beam, name]}
      end
    end
  end

  describe "beamfile_module_md5/1" do
    test "file with all the tables" do
      assert md5_hex(%{}) == "a1da64bb3d53c743e8bd3521b3d30698"
    end

    test "file with only the required tables" do
      assert md5_hex(%{"FunT" => nil, "LitT" => nil, "Line" => nil, "Type" => nil}) ==
               "f28c2538c69269e3b7b5bf70789ff96f"
    end

    test "file with the optional tables that count" do
      assert md5_hex(%{"StrT" => <<1, 2, 3>>, "Meta" => <<131, 106>>}) ==
               "aff6f4d18006030627b625b58d58a509"
    end

    test "the order of the tables doesn't matter" do
      beam = beam_file_with(%{})

      reversed =
        @beam_tables
        |> Enum.reverse()
        |> beam_file()

      assert :erts_internal.beamfile_module_md5(reversed) ==
               :erts_internal.beamfile_module_md5(beam)
    end

    test "ignores the hashes of the funs" do
      assert md5_hex(%{"FunT" => ints([1, 2, 0, 1, 0, 0, 8])}) == md5_hex(%{})
    end

    test "ignores the lines, the types and other chunks" do
      tables = %{
        "Line" => nil,
        "Type" => nil,
        "Attr" => <<1>>,
        "CInf" => <<2>>,
        "Docs" => <<3>>
      }

      assert md5_hex(tables) == md5_hex(%{})
    end

    # The client-only test "doesn't change the given binary" has no counterpart here.

    test "atom lengths in the compact format" do
      atoms = ints([-2]) <> <<41, 44>> <> String.duplicate("x", 300) <> <<16, 109>>

      assert md5_hex(%{"AtU8" => atoms}) == "454b4c59d57764ecddbae7ad659e4d95"

      # The same length in its own two bytes
      two_byte_atoms = ints([-2]) <> <<25, 1, 44>> <> String.duplicate("x", 300) <> <<16, 109>>

      assert md5_hex(%{"AtU8" => two_byte_atoms}) == "a72e56a030320f499e9a9a563a842ea9"
    end

    test "indexes, arities and labels at their limits" do
      tables = %{
        "Code" => ints([16, 0, 0, -1, 1]) <> <<3>>,
        "ImpT" => ints([2, 0, 0, 255, 2, 2, 0]),
        "ExpT" => ints([1, 0, 255, 0]),
        "FunT" => ints([1, 0, 0, 0x7FFFFFFF, 0, 0, 7])
      }

      assert md5_hex(tables) == "ce3d2d30f05e626a7acf9095bccb19f5"
    end

    test "compressed literals" do
      literals =
        ints([10]) <>
          <<120, 156, 99, 96, 96, 96, 100, 96, 96, 96, 106, 206, 2, 0, 1, 135, 0, 241>>

      assert md5_hex(%{"LitT" => literals}) == "cedf0a51180580015e6b18e147f0a05f"
    end

    test "line with a file index that's one too high" do
      lines = ints([0, 0, 0, 1, 1]) <> <<34, 81, 0, 1, 120>>

      assert md5_hex(%{"Line" => lines}) == md5_hex(%{})
    end

    test "the highest line of two bytes" do
      lines = ints([0, 0, 0, 1, 0]) <> <<25, 127, 255>>

      assert md5_hex(%{"Line" => lines}) == md5_hex(%{})
    end

    test "the highest line" do
      lines = ints([0, 0, 0, 1, 0]) <> <<217, 7, 255, 255, 255, 255, 255, 255, 255>>

      assert md5_hex(%{"Line" => lines}) == md5_hex(%{})
    end

    test "first type with a bound that leaves no integers" do
      with_min = ints([3, 1]) <> <<0x1F, 255>> <> ints([0xF8000000, 0])
      with_max = ints([3, 1]) <> <<0x2F, 255>> <> ints([0x07FFFFFF, -1])

      assert md5_hex(%{"Type" => with_min}) == md5_hex(%{})
      assert md5_hex(%{"Type" => with_max}) == md5_hex(%{})
    end

    test "types of version 4" do
      assert md5_hex(%{"Type" => ints([4, 1]) <> <<0x1F, 255>>}) == md5_hex(%{})
    end

    test "lines and types of a version the BEAM doesn't read" do
      assert md5_hex(%{"Line" => ints([1]), "Type" => ints([2])}) == md5_hex(%{})
    end

    test "types with bounds and units" do
      types =
        ints([3, 4, 0x0FFF1020]) <> <<0::64, 0x30, 0x28, 0::128, 0x40, 0x02, 7, 0, 1>>

      assert md5_hex(%{"Type" => types}) == md5_hex(%{})
    end

    test "file without a required table" do
      for name <- ["AtU8", "Code", "ImpT", "ExpT"] do
        assert_bad(%{name => nil})
        assert_bad(%{name => ""})
      end
    end

    test "table cut before its end" do
      for name <- ["AtU8", "ImpT", "ExpT", "FunT", "LitT", "Line", "Type"] do
        {^name, table} = List.keyfind(@beam_tables, name, 0)

        for size <- 1..(byte_size(table) - 1) do
          assert_bad(%{name => binary_part(table, 0, size)})
        end
      end
    end

    for {description, name, table} <- [
          {"code header that ends before its numbers", "Code", quote(do: ints([12, 0, 0, 2, 1]))},
          {"code header longer than the table", "Code", quote(do: ints([100, 0, 0, 2, 1]))},
          {"code header with a negative size", "Code", quote(do: ints([-1, 0, 0, 2, 1]))},
          {"code of another version", "Code", quote(do: ints([16, 1, 0, 2, 1]))},
          {"no atoms", "AtU8", quote(do: ints([0]))},
          {"atom that isn't valid UTF-8", "AtU8", quote(do: ints([2]) <> <<1, 255, 1, 102>>)},
          {"negative count of imports", "ImpT", quote(do: ints([-1]))},
          {"import with a module index that's too high", "ImpT", quote(do: ints([1, 3, 2, 0]))},
          {"import with a negative module index", "ImpT", quote(do: ints([1, -1, 2, 0]))},
          {"import with a function index that's too high", "ImpT", quote(do: ints([1, 1, 3, 0]))},
          {"import with an arity that's too high", "ImpT", quote(do: ints([1, 1, 2, 256]))},
          {"import with a negative arity", "ImpT", quote(do: ints([1, 1, 2, -1]))},
          {"negative count of exports", "ExpT", quote(do: ints([-1]))},
          {"export with a function index that's too high", "ExpT", quote(do: ints([1, 3, 0, 1]))},
          {"export with an arity that's too high", "ExpT", quote(do: ints([1, 2, 256, 1]))},
          {"export with a negative label", "ExpT", quote(do: ints([1, 2, 0, -1]))},
          {"negative count of funs", "FunT", quote(do: ints([-1]))},
          {"fun with a function index that's too high", "FunT",
           quote(do: ints([1, 3, 0, 1, 0, 0, 7]))},
          {"fun without a label", "FunT", quote(do: ints([1, 2, 0, 0, 0, 0, 7]))},
          {"fun with a label that's too high", "FunT", quote(do: ints([1, 2, 0, 2, 0, 0, 7]))},
          {"bytes after the funs", "FunT", quote(do: ints([1, 2, 0, 1, 0, 0, 7, 0]))},
          {"negative count of literals", "LitT", quote(do: ints([0, -1]))},
          {"literal with a negative size", "LitT", quote(do: ints([0, 1, -1]) <> <<131, 106>>)},
          {"empty literal", "LitT", quote(do: ints([0, 1, 0]))},
          {"literal of another version of the format", "LitT",
           quote(do: ints([0, 1, 2]) <> <<130, 106>>)},
          {"negative count of lines", "Line", quote(do: ints([0, 0, 0, -1, 0]))},
          {"negative count of files", "Line", quote(do: ints([0, 0, 0, 0, -1]))},
          {"line with a wrong tag", "Line", quote(do: ints([0, 0, 0, 1, 0]) <> <<16>>)},
          {"negative line", "Line", quote(do: ints([0, 0, 0, 1, 0]) <> <<25, 128, 0>>)},
          {"line that's too high", "Line",
           quote(do: ints([0, 0, 0, 1, 0]) <> <<217, 8, 0, 0, 0, 0, 0, 0, 0>>)},
          {"line of more than 8 bytes", "Line",
           quote(do: ints([0, 0, 0, 1, 0]) <> <<249, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5>>)},
          {"line with a file index that's too high", "Line",
           quote(do: ints([0, 0, 0, 1, 1]) <> <<50, 81, 0, 1, 120>>)},
          {"file name that isn't valid UTF-8", "Line",
           quote(do: ints([0, 0, 0, 0, 1]) <> <<0, 1, 255>>)},
          {"no types", "Type", quote(do: ints([3, 0]))},
          {"empty type", "Type", quote(do: ints([3, 1]) <> <<0, 0>>)},
          {"first type that isn't any term", "Type", quote(do: ints([3, 1]) <> <<0, 1>>)},
          {"first type with a lower bound that's too low", "Type",
           quote(do: ints([3, 1]) <> <<0x1F, 255>> <> ints([0xF7FFFFFF, -1]))},
          {"first type with an upper bound that's too high", "Type",
           quote(do: ints([3, 1]) <> <<0x2F, 255>> <> ints([0x08000000, 0]))},
          {"first type with both bounds", "Type",
           quote(do: ints([3, 1]) <> <<0x3F, 255>> <> ints([0, 0, 0, 0]))},
          {"lower bound of a type without numbers", "Type",
           quote(do: ints([3, 2]) <> <<15, 255, 16, 1, 0, 0, 0, 0, 0, 0, 0, 0>>)},
          {"upper bound of a type without numbers", "Type",
           quote(do: ints([3, 2]) <> <<15, 255, 32, 1, 0, 0, 0, 0, 0, 0, 0, 0>>)},
          {"unit of a type without bitstrings", "Type",
           quote(do: ints([3, 2]) <> <<15, 255, 64, 1, 0>>)}
        ] do
      test "bad table: #{description}" do
        assert_bad(%{unquote(name) => unquote(table)})
      end
    end

    # OTP 28 has no record table, doesn't count the debug table and ignores types of version 4.
    if String.to_integer(System.otp_release()) >= 29 do
      test "record and debug tables" do
        tables = %{"Recs" => ints([0, 0, 0]), "DbgB" => ints([1, 0, 0])}

        assert md5_hex(tables) == "9c2a36596838fee604478f761fbcbcca"
      end

      test "record table of another version" do
        assert_bad(%{"Recs" => ints([1, 0, 0])})
      end

      test "first type of version 4 that isn't any term" do
        assert_bad(%{"Type" => ints([4, 1]) <> <<0x0F, 255>>})
      end
    end

    test "raises ArgumentError if the argument is not a binary" do
      for term <- [:abc, <<1::1, 0::1, 1::1>>, [beam_file_with(%{})]] do
        assert_error ArgumentError,
                     "argument error",
                     {:erts_internal, :beamfile_module_md5, [term]}
      end
    end
  end

  describe "binary_to_integer/2" do
    test "base 10" do
      assert :erts_internal.binary_to_integer("123", 10) == 123
    end

    test "base 2" do
      assert :erts_internal.binary_to_integer("101", 2) == 5
    end

    test "base 8" do
      assert :erts_internal.binary_to_integer("17", 8) == 15
    end

    test "base 16 lower case" do
      assert :erts_internal.binary_to_integer("ff", 16) == 255
    end

    test "base 16 upper case" do
      assert :erts_internal.binary_to_integer("FF", 16) == 255
    end

    test "base 36 mixed case" do
      assert :erts_internal.binary_to_integer("zZ", 36) == 1295
    end

    test "odd base" do
      assert :erts_internal.binary_to_integer("212", 3) == 23
    end

    test "leading plus sign" do
      assert :erts_internal.binary_to_integer("+12", 10) == 12
    end

    test "leading minus sign" do
      assert :erts_internal.binary_to_integer("-12", 10) == -12
    end

    test "negative zero" do
      assert :erts_internal.binary_to_integer("-0", 10) == 0
    end

    test "leading zeros" do
      assert :erts_internal.binary_to_integer("007", 10) == 7
    end

    test "invalid digit for the base" do
      assert :erts_internal.binary_to_integer("12a", 10) == :badarg
    end

    test "empty binary" do
      assert :erts_internal.binary_to_integer("", 10) == :badarg
    end

    test "sign without digits" do
      assert :erts_internal.binary_to_integer("+", 10) == :badarg
    end

    test "space" do
      assert :erts_internal.binary_to_integer(" 1", 10) == :badarg
    end

    test "underscore" do
      assert :erts_internal.binary_to_integer("1_0", 10) == :badarg
    end

    test "0x prefix in base 16" do
      assert :erts_internal.binary_to_integer("0x1", 16) == :badarg
    end

    test "non-ASCII character" do
      assert :erts_internal.binary_to_integer("é", 10) == :badarg
    end

    test "invalid UTF-8 byte" do
      assert :erts_internal.binary_to_integer(<<255>>, 36) == :badarg
    end

    test "not a binary" do
      assert :erts_internal.binary_to_integer(:a, 10) == :badarg
    end

    test "non-byte bitstring" do
      assert :erts_internal.binary_to_integer(<<1::4>>, 10) == :badarg
    end

    test "base 1" do
      assert :erts_internal.binary_to_integer("1", 1) == :badarg
    end

    test "base 37" do
      assert :erts_internal.binary_to_integer("1", 37) == :badarg
    end

    test "float base" do
      assert :erts_internal.binary_to_integer("1", 2.0) == :badarg
    end

    test "value past the integer size limit" do
      text = "1" <> String.duplicate("0", 1_048_560)

      assert :erts_internal.binary_to_integer(text, 16) == :big
    end

    test "negative value past the integer size limit" do
      text = "-1" <> String.duplicate("0", 1_048_560)

      assert :erts_internal.binary_to_integer(text, 16) == :big
    end

    test "too many characters in base 10, with an invalid one" do
      text = "-00x" <> String.duplicate("1", 1_262_611)

      assert :erts_internal.binary_to_integer(text, 10) == :big
    end

    test "too many characters in base 2, with an invalid one" do
      text = "x" <> String.duplicate("1", 4_194_304)

      assert :erts_internal.binary_to_integer(text, 2) == :big
    end

    test "the most characters in base 10 that fit in a machine word, with an invalid one" do
      text = "-00" <> String.duplicate("1", 16) <> "x"

      assert :erts_internal.binary_to_integer(text, 10) == :badarg
    end

    test "one character more than fits in a machine word in base 10, with an invalid one" do
      text = "-00" <> String.duplicate("1", 17) <> "x"

      assert :erts_internal.binary_to_integer(text, 10) == :big
    end

    test "the most characters in base 36 that fit in a machine word, with an invalid one" do
      text = String.duplicate("z", 10) <> "!"

      assert :erts_internal.binary_to_integer(text, 36) == :badarg
    end

    test "one character more than fits in a machine word in base 36, with an invalid one" do
      text = String.duplicate("z", 11) <> "!"

      assert :erts_internal.binary_to_integer(text, 36) == :big
    end

    test "many characters in base 37" do
      text = String.duplicate("1", 100)

      assert :erts_internal.binary_to_integer(text, 37) == :badarg
    end
  end

  describe "check_process_code/1" do
    test "tells whether the caller runs old code of the module" do
      assert call_from_old_code(fn -> :erts_internal.check_process_code(@loaded_module) end) ==
               true

      assert :erts_internal.check_process_code(@loaded_module) == false
    end

    test "module that was never loaded" do
      assert :erts_internal.check_process_code(:nosuch_hologram) == false
    end

    test "raises ArgumentError if the argument is not an atom" do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :check_process_code, [1]}
    end
  end

  describe "check_process_code/3" do
    test "process that waits in old code" do
      assert :erts_internal.check_process_code(spawn_in_old_code(), @loaded_module, []) == true
    end

    test "process that doesn't run old code of the module" do
      pid = spawn_in_old_code()

      assert :erts_internal.check_process_code(pid, :nosuch_hologram, []) == false
    end

    test "caller" do
      check_self = fn -> :erts_internal.check_process_code(self(), @loaded_module, []) end

      assert call_from_old_code(check_self) == true
      assert check_self.() == false
    end

    test "process that has ended" do
      pid = spawn_in_old_code()
      ref = Process.monitor(pid)
      send(pid, :stop)
      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}

      assert :erts_internal.check_process_code(pid, @loaded_module, []) == false
    end

    test "process of the client's node from another creation" do
      pid = remote_pid(node(), 99)

      assert :erts_internal.check_process_code(pid, @loaded_module, []) == false

      assert :erts_internal.check_process_code(pid, @loaded_module, async: :my_ref) == :async
      assert_receive {:check_process_code, :my_ref, false}
    end

    test "allow_gc option" do
      pid = spawn_in_old_code()

      for value <- [true, false] do
        assert :erts_internal.check_process_code(pid, @loaded_module, allow_gc: value) == true
      end
    end

    test "async option sends the result" do
      pid = spawn_in_old_code()

      for {checked, result} <- [{pid, true}, {self(), false}] do
        assert :erts_internal.check_process_code(checked, @loaded_module, async: :my_ref) ==
                 :async

        assert_receive {:check_process_code, :my_ref, ^result}
      end
    end

    test "the last of several async options counts" do
      :erts_internal.check_process_code(spawn_in_old_code(), @loaded_module,
        async: 1,
        async: :my_ref
      )

      assert_receive {:check_process_code, :my_ref, true}
      refute_received {:check_process_code, _id, _result}
    end

    test "raises bad_option for invalid options, also when the other arguments are invalid" do
      for options <- [:abc, [:async], [allow_gc: 1], [abc: 1], [{:async, :my_ref} | 1]],
          pid <- [self(), 1] do
        assert catch_error(
                 :erts_internal.check_process_code(pid, @loaded_module, wrap_term(options))
               ) == :bad_option
      end

      refute_received {:check_process_code, _id, _result}
    end

    test "raises ArgumentError for a PID that isn't one of a local process, and a module that is not an atom" do
      for args <- [
            [1, @loaded_module, []],
            [remote_pid(), @loaded_module, []],
            [remote_pid(), @loaded_module, [async: :my_ref]],
            [self(), 1, []],
            [self(), 1, [async: :my_ref]],
            [spawn_in_old_code(), 1, []]
          ] do
        assert_error ArgumentError,
                     "argument error",
                     {:erts_internal, :check_process_code, args}
      end

      refute_received {:check_process_code, _id, _result}
    end

    test "error frame carries the request to the process" do
      pid = wrap_term(1)

      top_frame =
        try do
          :erts_internal.check_process_code(pid, @loaded_module, async: :my_ref)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erts_internal, :request_system_task,
                [1, :inherit, {:check_process_code, :my_ref, @loaded_module}],
                [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "cmp_term/2" do
    test "equal terms" do
      assert :erts_internal.cmp_term({1, [:a]}, {1, [:a]}) == 0
    end

    test "integer before a float, even a smaller one" do
      assert :erts_internal.cmp_term(2, 1.0) == -1
    end

    test "float after an integer, even a bigger one" do
      assert :erts_internal.cmp_term(1.0, 2) == 1
    end

    test "floats by value" do
      assert :erts_internal.cmp_term(1.5, 2.5) == -1
    end

    test "-0.0 before 0.0" do
      assert :erts_internal.cmp_term(-0.0, 0.0) == -1
    end

    test "list items exactly" do
      assert :erts_internal.cmp_term([1], [1.0]) == -1
    end

    test "tuple items exactly" do
      assert :erts_internal.cmp_term({1.0}, {1}) == 1
    end

    test "map values exactly" do
      assert :erts_internal.cmp_term(%{a: 1}, %{a: 1.0}) == -1
    end

    test "map keys exactly" do
      assert :erts_internal.cmp_term(%{1 => :a}, %{1.0 => :a}) == -1
    end

    test "number before atom" do
      assert :erts_internal.cmp_term(:a, 1) == 1
    end

    test "atom before tuple" do
      assert :erts_internal.cmp_term(:a, {:a}) == -1
    end

    test "tuple before map" do
      assert :erts_internal.cmp_term(%{}, {:a}) == 1
    end

    test "map before list" do
      assert :erts_internal.cmp_term(%{}, [:a]) == -1
    end

    test "list before bitstring" do
      assert :erts_internal.cmp_term(~c"a", "a") == -1
    end
  end

  describe "counters_add/3" do
    setup :counters_array

    test "adds to the counter at the index only", %{ref: ref} do
      assert :erts_internal.counters_add(ref, 2, 5) == :ok
      assert :erts_internal.counters_add(ref, 2, -7) == :ok

      assert :erts_internal.counters_get(ref, 1) == 0
      assert :erts_internal.counters_get(ref, 2) == -2
      assert :erts_internal.counters_get(ref, 3) == 0
    end

    test "wraps around at both ends", %{ref: ref} do
      :erts_internal.counters_put(ref, 1, 2 ** 63 - 1)
      :erts_internal.counters_add(ref, 1, 1)
      assert :erts_internal.counters_get(ref, 1) == -(2 ** 63)

      :erts_internal.counters_add(ref, 1, -1)
      assert :erts_internal.counters_get(ref, 1) == 2 ** 63 - 1
    end

    test "takes any signed or unsigned 64-bit increment", %{ref: ref} do
      :erts_internal.counters_add(ref, 1, 2 ** 64 - 1)
      assert :erts_internal.counters_get(ref, 1) == -1

      :erts_internal.counters_add(ref, 2, -(2 ** 63))
      assert :erts_internal.counters_get(ref, 2) == -(2 ** 63)
    end

    test "raises ArgumentError if the first argument is not a reference of a counters array" do
      assert_wrong_counters_refs(:counters_add, [1, 1])
    end

    test "raises ArgumentError if the index is not valid", %{ref: ref} do
      assert_wrong_counters_indexes(:counters_add, ref, [1])
    end

    test "raises ArgumentError and keeps the counter if the value is not valid", %{ref: ref} do
      assert_wrong_counters_values(:counters_add, ref, [-(2 ** 63) - 1, 2 ** 64, 1.0, :abc])
    end
  end

  describe "counters_get/2" do
    setup :counters_array

    test "returns 0 for each counter of a new array", %{ref: ref} do
      for index <- 1..3 do
        assert :erts_internal.counters_get(ref, index) == 0
      end
    end

    test "raises ArgumentError if the first argument is not a reference of a counters array" do
      assert_wrong_counters_refs(:counters_get, [1])
    end

    test "raises ArgumentError if the index is not valid", %{ref: ref} do
      assert_wrong_counters_indexes(:counters_get, ref, [])
    end
  end

  describe "counters_info/1" do
    # The BEAM's memory depends on the number of schedulers, while the client has one.
    test "returns the size and the memory of the array" do
      for {size, cache_lines} <- [{1, 1}, {8, 1}, {9, 2}] do
        ref = :erts_internal.counters_new(size)
        memory = 32 + 64 * (System.schedulers() + 1) * cache_lines

        assert :erts_internal.counters_info(ref) == %{memory: memory, size: size}
      end
    end

    test "raises ArgumentError if the argument is not a reference of a counters array" do
      atomics_ref = :erts_internal.atomics_new(3, 1)

      for ref <- [:abc, make_ref(), atomics_ref, :ets.new(:my_table, [])] do
        assert_error ArgumentError, "argument error", {:erts_internal, :counters_info, [ref]}
      end
    end

    test "error frame carries args and error_info" do
      ref = wrap_term(:abc)

      top_frame =
        try do
          :erts_internal.counters_info(ref)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erts_internal, :counters_info, [:abc], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "counters_new/1" do
    # The client-only test has no counterpart here, as the BEAM aborts when it can't allocate the array:
    # "raises SystemLimitError if the browser can't allocate the array"

    test "returns a new reference on each call" do
      ref_1 = :erts_internal.counters_new(1)
      ref_2 = :erts_internal.counters_new(1)

      assert is_reference(ref_1)
      assert is_reference(ref_2)
      refute ref_1 == ref_2
    end

    test "raises ArgumentError if the size is not a positive integer" do
      for size <- [0, -1, -(2 ** 70), 1.0, :abc] do
        assert_error ArgumentError, "argument error", {:erts_internal, :counters_new, [size]}
      end
    end

    test "raises SystemLimitError if the size is too big" do
      for size <- [2 ** 59, 2 ** 64] do
        assert_error SystemLimitError,
                     "a system limit has been reached",
                     {:erts_internal, :counters_new, [size]}
      end
    end

    test "error frame carries args and error_info" do
      size = wrap_term(0)

      top_frame =
        try do
          :erts_internal.counters_new(size)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erts_internal, :counters_new, [0], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "counters_put/3" do
    setup :counters_array

    test "puts the lowest and the highest value", %{ref: ref} do
      for value <- [-(2 ** 63), 2 ** 63 - 1] do
        assert :erts_internal.counters_put(ref, 1, value) == :ok
        assert :erts_internal.counters_get(ref, 1) == value
      end
    end

    test "puts the value at the index only", %{ref: ref} do
      :erts_internal.counters_put(ref, 3, 5)

      assert :erts_internal.counters_get(ref, 1) == 0
      assert :erts_internal.counters_get(ref, 2) == 0
      assert :erts_internal.counters_get(ref, 3) == 5
    end

    test "raises ArgumentError if the first argument is not a reference of a counters array" do
      assert_wrong_counters_refs(:counters_put, [1, 1])
    end

    test "raises ArgumentError if the index is not valid", %{ref: ref} do
      assert_wrong_counters_indexes(:counters_put, ref, [1])
    end

    test "raises ArgumentError and keeps the counter if the value is not valid", %{ref: ref} do
      assert_wrong_counters_values(:counters_put, ref, [-(2 ** 63) - 1, 2 ** 63, 1.0, :abc])
    end
  end

  describe "create_dist_channel/3" do
    test "plausible args" do
      assert :erts_internal.create_dist_channel(:a@host, self(), {0, 1}) == :badarg
    end

    test "args of wrong types" do
      assert :erts_internal.create_dist_channel(1, 2, 3) == :badarg
    end
  end

  describe "crasher/6" do
    defp assert_crash(args, options, expected_text) do
      reason = {:my_reason, 1}

      log =
        capture_log(fn ->
          assert catch_exit(
                   :erts_internal.crasher(:my_node, Aaa.Bbb, :my_fun, args, options, reason)
                 ) ==
                   reason
        end)

      assert log =~ expected_text
    end

    test "without options" do
      assert_crash([1, "abc"], [], ~s'** Can not start Aaa.Bbb::my_fun,[1, "abc"] on :my_node **')
    end

    test "with options" do
      assert_crash(
        [1],
        [:link, {:priority, :low}],
        "** Can not start Aaa.Bbb::my_fun,[1] ([:link, {:priority, :low}]) on :my_node **"
      )
    end
  end

  describe "dist_spawn_request/4" do
    # The client-only tests have no counterpart here:
    # "nonode@nohost is another node"
    # "throws when the build doesn't ship the scheduler, also for invalid arguments"

    @mfa {:erlang, :is_atom, [:a]}

    defp dist_request(options, type) do
      :erts_internal.dist_spawn_request(:a@b, @mfa, options, type)
    end

    # The BEAM answers a later request of the same process after the earlier ones.
    defp refute_more_dist_messages do
      ref = dist_request([reply_tag: :last], :spawn_request)

      assert_receive message
      assert message == {:last, ref, :error, :noconnection}
    end

    defp assert_request_answer(options, tag, reason) do
      ref = dist_request(options, :spawn_request)

      assert is_reference(ref)
      assert_receive message
      assert message == {tag, ref, :error, reason}
    end

    defp assert_spawn_opt_answer(type, options, monitor?) do
      assert {ref, ^monitor?} = dist_request(options, type)
      assert is_reference(ref)
      assert_receive message
      assert message == {:spawn_reply, ref, :error, :noconnection}
    end

    test "sends noconnection, and says whether there's a monitor option for spawn_opt" do
      for {options, monitor?} <- [
            {[], false},
            {[:link], false},
            {[link: []], false},
            {[link: [:priority]], false},
            {[:monitor], true},
            {[:monitor, :link], true},
            {[monitor: []], true},
            {[monitor: [tag: :my_tag]], true}
          ] do
        assert_spawn_opt_answer(:spawn_opt, options, monitor?)
        assert_request_answer(options, :spawn_reply, :noconnection)
      end

      refute_more_dist_messages()
    end

    test "makes no link, monitor or alias" do
      options = [:link, {:monitor, [alias: :explicit_unalias]}]
      {spawn_opt_ref, true} = dist_request(options, :spawn_opt)

      for ref <- [spawn_opt_ref, dist_request(options, :spawn_request)] do
        assert_receive {:spawn_reply, ^ref, :error, :noconnection}
        refute :erlang.unalias(ref)
      end

      assert Process.info(self(), :links) == {:links, []}
      assert Process.info(self(), :monitors) == {:monitors, []}
    end

    test "doesn't notice unknown options and bad flag values" do
      for option <- [
            :unknown,
            1,
            {1, 2},
            {:unknown, 1},
            {:priority, :unknown},
            {:max_heap_size, 1},
            :reply,
            {:reply, :no, 1},
            {:link, :unknown, 1},
            {:monitor, :unknown, 1}
          ] do
        assert_spawn_opt_answer(:spawn_opt, [option], false)
        assert_spawn_opt_answer(:spawn_opt, [option, :monitor], true)
        assert_request_answer([option], :spawn_reply, :noconnection)
      end
    end

    test "gives badarg for spawn_opt and sends badopt for spawn_request for a bad list inside link or monitor" do
      for bad_option <- [
            {:link, [:unknown]},
            {:link, :unknown},
            {:link, [:priority | :unknown]},
            {:monitor, [:unknown]},
            {:monitor, :unknown},
            {:monitor, [:priority | :unknown]},
            {:monitor, [alias: :unknown]}
          ],
          options <- [[bad_option], [:monitor, bad_option], [bad_option, :monitor]] do
        assert dist_request(options, :spawn_opt) == :badarg
        assert_request_answer(options, :spawn_reply, :badopt)
      end

      refute_more_dist_messages()
    end

    test "the reply option says whether spawn_request sends the error" do
      for {value, sent?} <- [yes: true, no: false, error_only: true, success_only: false],
          {options, reason} <- [
            {[reply: value], :noconnection},
            {[reply: value, link: [:unknown]], :badopt}
          ] do
        if sent? do
          assert_request_answer(options, :spawn_reply, reason)
        else
          assert is_reference(dist_request(options, :spawn_request))
        end

        refute_more_dist_messages()
      end
    end

    test "the reply_tag option replaces the first element of the spawn_request reply" do
      for tag <- [:my_tag, {1, [:a]}] do
        assert_request_answer([reply_tag: tag], tag, :noconnection)
        assert_request_answer([reply_tag: tag, link: [:unknown]], tag, :badopt)
      end
    end

    test "the last reply and reply_tag options win for spawn_request" do
      assert is_reference(dist_request([reply: :yes, reply: :no], :spawn_request))
      refute_more_dist_messages()

      assert_request_answer([reply: :no, reply: :yes], :spawn_reply, :noconnection)
      assert_request_answer([reply_tag: :a, reply_tag: :my_tag], :my_tag, :noconnection)
    end

    test "a bad reply value is a bad option for spawn_request" do
      for value <- [:a, 1] do
        assert_request_answer([reply: value], :spawn_reply, :badopt)

        assert is_reference(dist_request([reply: :no, reply: value], :spawn_request))
        refute_more_dist_messages()
      end
    end

    test "spawn_request doesn't read the options behind a bad one" do
      for bad_option <- [{:link, [:unknown]}, {:reply, :a}] do
        options = [bad_option, {:reply, :no}, {:reply_tag, :my_tag}]

        assert_request_answer(options, :spawn_reply, :badopt)
        assert_request_answer([bad_option | :monitor], :spawn_reply, :badopt)
      end
    end

    test "gives badarg for any reply and reply_tag option of spawn_opt" do
      for option <- [reply: :yes, reply: :no, reply: :a, reply_tag: :my_tag] do
        assert dist_request([option], :spawn_opt) == :badarg
      end

      refute_more_dist_messages()
    end

    test "returns badarg for options that are not a proper list" do
      for type <- [:spawn_opt, :spawn_request],
          options <- [
            :link,
            [:link | :monitor],
            [:link | {:link, [:unknown]}],
            [:unknown | :monitor]
          ] do
        assert dist_request(options, type) == :badarg
      end

      assert dist_request([{:reply, :no} | :monitor], :spawn_request) == :badarg
      assert dist_request([{:link, [:unknown]} | :monitor], :spawn_opt) == :badarg

      refute_more_dist_messages()
    end

    test "returns badarg for a bad node, module, function or args, also with a bad option" do
      for {node, mfa} <- [
            {1, @mfa},
            {node(), @mfa},
            {:a@b, :erlang},
            {:a@b, {:erlang, :is_atom}},
            {:a@b, {:erlang, :is_atom, [:a], [:a]}},
            {:a@b, {1, :is_atom, [:a]}},
            {:a@b, {:erlang, 1, [:a]}},
            {:a@b, {:erlang, :is_atom, 1}},
            {:a@b, {:erlang, :is_atom, [1 | 2]}}
          ],
          type <- [:spawn_opt, :spawn_request],
          options <- [[], [link: [:unknown]]] do
        assert :erts_internal.dist_spawn_request(node, mfa, options, type) == :badarg
      end

      refute_more_dist_messages()
    end

    test "any other type counts as spawn_opt" do
      for type <- [:unknown, 1] do
        assert_spawn_opt_answer(type, [], false)
        assert_spawn_opt_answer(type, [:monitor], true)
        assert dist_request([link: [:unknown]], type) == :badarg
        assert dist_request([reply: :yes], type) == :badarg
      end

      refute_more_dist_messages()
    end
  end

  describe "garbage_collect/1" do
    test "major" do
      assert :erts_internal.garbage_collect(:major) == true
    end

    test "minor" do
      assert :erts_internal.garbage_collect(:minor) == true
    end

    test "raises ArgumentError if the mode is not valid" do
      for mode <- [:abc, 1] do
        assert_error ArgumentError, "argument error", {:erts_internal, :garbage_collect, [mode]}
      end
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erts_internal.garbage_collect(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erts_internal, :garbage_collect, [:abc],
                [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "get_creation/0" do
    test "returns undefined" do
      assert :erts_internal.get_creation() == :undefined
    end
  end

  describe "group_leader/2" do
    # The client-only test has no counterpart here:
    # "returns true for a standard output device"

    # Each test process has a group leader of its own, so no other test sees the change.
    setup do
      [group_leader: Process.group_leader(), other_creation: :erlang.system_info(:creation) + 1]
    end

    test "sets the group leader of the caller" do
      leader = remote_pid()

      assert :erts_internal.group_leader(leader, self()) == true
      assert Process.group_leader() == leader
    end

    test "sets a group leader that has ended or is of another creation of the local node", %{
      other_creation: other_creation
    } do
      for leader <- [dead_pid(), remote_pid(node(), other_creation)] do
        assert :erts_internal.group_leader(leader, self()) == true
        assert Process.group_leader() == leader
      end
    end

    test "does nothing for a process of another node", %{group_leader: group_leader} do
      assert :erts_internal.group_leader(remote_pid(), remote_pid()) == true
      assert Process.group_leader() == group_leader
    end

    test "returns badarg for a process that has ended", %{group_leader: group_leader} do
      assert :erts_internal.group_leader(group_leader, dead_pid()) == :badarg
    end

    test "returns badarg if the group leader is not a PID", %{
      group_leader: group_leader,
      other_creation: other_creation
    } do
      for pid <- [self(), dead_pid(), remote_pid(node(), other_creation), remote_pid()] do
        assert :erts_internal.group_leader(1, pid) == :badarg
      end

      assert Process.group_leader() == group_leader
    end

    test "returns badarg if the second argument is not a PID", %{group_leader: group_leader} do
      for term <- [1, closed_port(), :nosuch_hologram] do
        assert :erts_internal.group_leader(group_leader, term) == :badarg
      end
    end

    test "raises ArgumentError for a PID of the local node from another creation", %{
      group_leader: group_leader,
      other_creation: other_creation
    } do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :group_leader,
                    [group_leader, remote_pid(node(), other_creation)]}
    end

    # The BEAM can give false here, when the other process has to set it itself.
    test "sets the group leader of another process" do
      pid = spawn_link(fn -> Process.sleep(:infinity) end)
      leader = remote_pid()

      assert :erts_internal.group_leader(leader, pid) in [true, false]
    end
  end

  describe "group_leader/3" do
    # Each test process has a group leader of its own, so no other test sees the change.
    setup do
      [ref: make_ref()]
    end

    test "sets the group leader of the caller and sends it true", %{ref: ref} do
      leader = remote_pid()

      assert :erts_internal.group_leader(leader, self(), ref) == :ok
      assert_receive {^ref, true}
      assert Process.group_leader() == leader
    end

    test "sets the group leader of another process and sends the caller true", %{ref: ref} do
      pid = spawn_link(fn -> Process.sleep(:infinity) end)
      leader = remote_pid()

      assert :erts_internal.group_leader(leader, pid, ref) == :ok
      assert_receive {^ref, true}
      assert Process.info(pid, :group_leader) == {:group_leader, leader}
    end

    test "sends the caller badarg for a process that has ended", %{ref: ref} do
      assert :erts_internal.group_leader(remote_pid(), dead_pid(), ref) == :ok
      assert_receive {^ref, :badarg}
    end

    test "raises ArgumentError if the group leader is not a PID", %{ref: ref} do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :group_leader, [:abc, self(), ref]}
    end

    test "raises ArgumentError if the second argument is not a PID", %{ref: ref} do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :group_leader, [remote_pid(), :abc, ref]}
    end

    test "raises ArgumentError if the third argument is not a reference" do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :group_leader, [remote_pid(), self(), :abc]}
    end

    test "raises ArgumentError if the process is of another node", %{ref: ref} do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :group_leader, [remote_pid(), remote_pid(), ref]}
    end

    test "raises ArgumentError if the PID is of the local node from another creation", %{
      ref: ref
    } do
      pid = remote_pid(node(), :erlang.system_info(:creation) + 1)

      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :group_leader, [remote_pid(), pid, ref]}
    end

    test "raises ArgumentError if the reference is of another node" do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :group_leader, [remote_pid(), self(), remote_ref()]}
    end
  end

  describe "list_to_integer/2" do
    test "whole string" do
      assert :erts_internal.list_to_integer(~c"123", 10) == {123, []}
    end

    test "rest after the digits" do
      assert :erts_internal.list_to_integer(~c"12a", 10) == {12, ~c"a"}
    end

    test "leading plus sign and rest" do
      assert :erts_internal.list_to_integer(~c"+12 x", 10) == {12, ~c" x"}
    end

    test "base 16 mixed case" do
      assert :erts_internal.list_to_integer(~c"aF", 16) == {175, []}
    end

    test "base 36 mixed case" do
      assert :erts_internal.list_to_integer(~c"Zz", 36) == {1295, []}
    end

    test "negative zero" do
      assert :erts_internal.list_to_integer(~c"-0", 10) == {0, []}
    end

    test "improper tail after the last digit" do
      assert :erts_internal.list_to_integer([?1 | ?2], 10) == {1, ?2}
    end

    test "improper tail after every head" do
      assert :erts_internal.list_to_integer([?1, ?2 | :t], 10) == {12, :t}
    end

    test "non-integer element" do
      assert :erts_internal.list_to_integer([?1, :x], 10) == {1, [:x]}
    end

    test "empty list" do
      assert :erts_internal.list_to_integer([], 10) == :no_integer
    end

    test "sign without digits" do
      assert :erts_internal.list_to_integer(~c"-", 10) == :no_integer
    end

    test "space" do
      assert :erts_internal.list_to_integer(~c" 1", 10) == :no_integer
    end

    test "sign before an improper tail" do
      assert :erts_internal.list_to_integer([?- | ?2], 10) == :no_integer
    end

    test "not a list" do
      assert :erts_internal.list_to_integer(:a, 10) == :not_a_list
    end

    test "base 1" do
      assert :erts_internal.list_to_integer([:a], 1) == :badarg
    end

    test "base 1 with an empty list" do
      assert :erts_internal.list_to_integer([], 1) == :no_integer
    end

    test "base 1 with a non-list" do
      assert :erts_internal.list_to_integer(:a, 1) == :not_a_list
    end

    test "base 37" do
      assert :erts_internal.list_to_integer(~c"1", 37) == :badarg
    end

    test "float base" do
      assert :erts_internal.list_to_integer(~c"1", 2.0) == :badarg
    end

    test "value past the integer size limit" do
      charlist = String.to_charlist("1" <> String.duplicate("0", 1_048_560))

      assert :erts_internal.list_to_integer(charlist, 16) == :big
    end

    test "negative value past the integer size limit" do
      charlist = String.to_charlist("-1" <> String.duplicate("0", 1_048_560))

      assert :erts_internal.list_to_integer(charlist, 16) == :big
    end

    test "too many characters in base 10, with an invalid one after 18 digits" do
      charlist =
        String.to_charlist("-00" <> String.duplicate("1", 18) <> String.duplicate("x", 1_262_594))

      assert :erts_internal.list_to_integer(charlist, 10) == :big
    end

    test "too many characters in base 2, with an invalid one after 60 digits" do
      charlist = String.to_charlist(String.duplicate("1", 60) <> String.duplicate("x", 4_194_245))

      assert :erts_internal.list_to_integer(charlist, 2) == :big
    end

    test "too many characters, with an invalid one after 17 digits" do
      charlist = String.to_charlist(String.duplicate("1", 17) <> String.duplicate("x", 1_262_595))
      {integer, rest} = :erts_internal.list_to_integer(charlist, 10)

      assert integer == 11_111_111_111_111_111
      assert length(rest) == 1_262_595
    end

    test "invalid character after the most digits that fit in a machine word" do
      charlist = String.to_charlist("-00" <> String.duplicate("1", 17) <> "x")

      assert :erts_internal.list_to_integer(charlist, 10) == {-11_111_111_111_111_111, ~c"x"}
    end

    test "invalid character after one digit more than fits in a machine word" do
      charlist = String.to_charlist("-00" <> String.duplicate("1", 18) <> "x")

      assert :erts_internal.list_to_integer(charlist, 10) == :big
    end

    test "improper tail after more digits than fit in a machine word" do
      charlist = List.duplicate(?1, 18) ++ ?1

      assert :erts_internal.list_to_integer(charlist, 10) == :big
    end
  end

  describe "map_next/3" do
    setup do
      [map: %{1 => :a, 2 => :b, 3 => :c}]
    end

    test "error frame carries args and error_info" do
      map = wrap_term(:a)

      top_frame =
        try do
          :erts_internal.map_next(0, map, :iterator)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erts_internal, :map_next, [0, :a, :iterator],
                [error_info: %{module: :erl_erts_errors}]}
    end

    test "path 0 in iterator mode returns every entry", %{map: map} do
      assert :erts_internal.map_next(0, map, :iterator) == {1, :a, {2, :b, {3, :c, :none}}}
    end

    test "a path in the middle returns every entry", %{map: map} do
      assert :erts_internal.map_next(2, map, :iterator) == {1, :a, {2, :b, {3, :c, :none}}}
    end

    test "a path equal to the map size returns every entry", %{map: map} do
      assert :erts_internal.map_next(3, map, :iterator) == {1, :a, {2, :b, {3, :c, :none}}}
    end

    test "path 0 in list mode with an empty acc", %{map: map} do
      assert :erts_internal.map_next(0, map, []) == [{1, :a}, {2, :b}, {3, :c}]
    end

    test "list mode with an improper acc", %{map: map} do
      assert :erts_internal.map_next(0, map, [:x | :y]) == [{1, :a}, {2, :b}, {3, :c}, :x | :y]
    end

    test "list mode with a nonempty acc", %{map: map} do
      assert :erts_internal.map_next(0, map, [:z]) == [{1, :a}, {2, :b}, {3, :c}, :z]
    end

    test "empty map, path 0 in iterator mode" do
      assert :erts_internal.map_next(0, %{}, :iterator) == :none
    end

    test "empty map, path 0 in list mode returns the acc" do
      assert :erts_internal.map_next(0, %{}, [:z]) == [:z]
    end

    test "key path in order, with a duplicate", %{map: map} do
      assert :erts_internal.map_next([3, 1, 3], map, :iterator) ==
               {3, :c, {1, :a, {3, :c, :none}}}
    end

    test "empty key path", %{map: map} do
      assert :erts_internal.map_next([], map, :iterator) == :none
    end

    test "key path over a map of more than 32 keys" do
      keys = Enum.to_list(1..40)
      map = Map.new(keys, &{&1, &1})
      expected = List.foldr(keys, :none, &{&1, &1, &2})

      assert :erts_internal.map_next(keys, map, :iterator) == expected
    end

    test "raises ArgumentError if the map is not a map" do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :map_next, [0, :foo, :iterator]}
    end

    test "raises ArgumentError if the acc is neither iterator nor a list", %{map: map} do
      assert_error ArgumentError, "argument error", {:erts_internal, :map_next, [0, map, %{}]}
    end

    test "raises ArgumentError if the acc is an atom other than iterator", %{map: map} do
      assert_error ArgumentError, "argument error", {:erts_internal, :map_next, [0, map, :foo]}
    end

    test "raises ArgumentError if the path is negative", %{map: map} do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :map_next, [-1, map, :iterator]}
    end

    test "raises ArgumentError if the path is greater than the map size", %{map: map} do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :map_next, [4, map, :iterator]}
    end

    test "raises ArgumentError if the path is 1 for an empty map" do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :map_next, [1, %{}, :iterator]}
    end

    test "raises ArgumentError if the path is a float", %{map: map} do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :map_next, [1.0, map, :iterator]}
    end

    test "raises ArgumentError if the path is an atom", %{map: map} do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :map_next, [:a, map, :iterator]}
    end

    test "raises ArgumentError if the key path is an improper list", %{map: map} do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :map_next, [[1 | 2], map, :iterator]}
    end

    test "raises ArgumentError if a key in the path is not in the map", %{map: map} do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :map_next, [[1, 4], map, :iterator]}
    end

    test "raises ArgumentError if a key path is given in list mode", %{map: map} do
      assert_error ArgumentError, "argument error", {:erts_internal, :map_next, [[1], map, []]}
    end
  end

  describe "no_aux_work_threads/0" do
    # Note: JS test is named "returns two threads"
    # The BEAM's number depends on the machine, while the client has the one of a BEAM with one scheduler.
    test "returns the number of threads" do
      result = :erts_internal.no_aux_work_threads()

      assert is_integer(result)
      assert result >= 2
    end
  end

  describe "open_port/2" do
    # A valid {:spawn, _} or {:fd, _, _} opens a port on the BEAM, so only the JavaScript tests have those.

    test "no options" do
      opts = []

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "options not a list" do
      opts = :binary

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "improper list of options" do
      opts = [:binary | :eof]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "all the options without a value that fit together" do
      opts = [
        :stream,
        :binary,
        :eof,
        :exit_status,
        :hide,
        :in,
        :out,
        :overlapped_io,
        :use_stdio,
        :stderr_to_stdout,
        :line
      ]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "unknown option" do
      opts = [:binary, :x]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "option that is neither an atom nor a tuple" do
      opts = [1]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "unknown option with a value" do
      opts = [x: 1]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "option with a value that takes none" do
      opts = [exit_status: true]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "option tuple with one element" do
      opts = [{:packet}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "option tuple with three elements" do
      opts = [{:packet, 1, 2}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "empty option tuple" do
      opts = [{}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "option with a name that is not an atom" do
      opts = [{"packet", 1}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "packet option, 1" do
      opts = [packet: 1]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "packet option, 2" do
      opts = [packet: 2]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "packet option, 4" do
      opts = [packet: 4]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "packet option, size that is not supported" do
      opts = [packet: 3]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "packet option, only the low 32 bits count" do
      opts = [packet: 4_294_967_297]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "packet option, low 32 bits of a negative size" do
      opts = [packet: -4_294_967_295]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "packet option, integer too large to be read" do
      opts = [packet: 576_460_752_303_423_489]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "packet option, float" do
      opts = [packet: 1.0]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "line option, smallest length" do
      opts = [line: 1]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "line option, zero" do
      opts = [line: 0]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "line option, largest length" do
      opts = [line: 576_460_752_303_423_487]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "line option, too large length" do
      opts = [line: 576_460_752_303_423_488]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "line option, not an integer" do
      opts = [line: :x]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "line and packet options" do
      opts = [:line, packet: 1]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "line with a length and packet options" do
      opts = [packet: 1, line: 1]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "stream option after the line and packet ones" do
      opts = [:line, {:packet, 1}, :stream]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "stream option before the line and packet ones" do
      opts = [:stream, :line, packet: 1]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "nouse_stdio option" do
      opts = [:nouse_stdio]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "stderr_to_stdout and nouse_stdio options" do
      opts = [:stderr_to_stdout, :nouse_stdio]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "stderr_to_stdout option with use_stdio after nouse_stdio" do
      opts = [:stderr_to_stdout, :nouse_stdio, :use_stdio]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "env option, no variables" do
      opts = [env: []]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "env option, variables to set and unset" do
      opts = [env: [{~c"A", ~c"b=c"}, {~c"B", false}, {~c"C", []}]]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "env option, nested name and value" do
      opts = [env: [{[~c"A", ~c"B"], [~c"b"]}]]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "env option, name with an equals sign" do
      opts = [env: [{~c"A=B", ~c"b"}]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "env option, invalid name of a variable to unset" do
      opts = [env: [{~c"A=B", false}]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "env option, binary name" do
      opts = [env: [{"A", ~c"b"}]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "env option, binary value" do
      opts = [env: [{~c"A", "b"}]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "env option, value with a null character" do
      opts = [env: [{~c"A", [0]}]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "env option, true as a value" do
      opts = [env: [{~c"A", true}]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "env option, variable with three elements" do
      opts = [env: [{~c"A", ~c"b", 1}]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "env option, variable that is not a tuple" do
      opts = [env: [~c"A"]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "env option, improper list" do
      opts = [env: [{~c"A", ~c"b"} | :x]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "env option, not a list" do
      opts = [env: :x]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, no arguments" do
      opts = [args: []]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "args option, binary, atom and list arguments" do
      opts = [args: ["a", "", :b, ~c"c", [], [~c"d", [[101]]]]]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "args option, largest code point of two bytes in UTF-16" do
      opts = [args: [[65_535]]]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "args option, binary that is not UTF-8" do
      opts = [args: [<<255>>]]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "args option, bitstring argument" do
      opts = [args: [<<1::3>>]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    # OTP 28 accepts a null character in a binary.
    if String.to_integer(System.otp_release()) >= 29 do
      test "args option, binary with a null character" do
        opts = [args: ["a\0"]]

        assert :erts_internal.open_port(@missing_program, opts) == :badopt
      end
    end

    test "args option, atom with a null character" do
      opts = [args: [:"a\0"]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, list with a null character" do
      opts = [args: [[97, 0]]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    # A Windows BEAM accepts surrogates.
    @tag :skip_on_windows
    test "args option, surrogate" do
      opts = [args: [[55_296]]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, too large code point" do
      opts = [args: [[1_114_112]]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, negative code point" do
      opts = [args: [[-1]]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, integer outside the safe range" do
      opts = [args: [[1_180_591_620_717_411_303_424]]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, float in a list" do
      opts = [args: [[1.0]]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, atom in a list" do
      opts = [args: [[:a]]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, binary in a list" do
      opts = [args: [["a"]]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, improper list argument" do
      opts = [args: [[97 | 98]]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, integer argument" do
      opts = [args: [1]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, improper list" do
      opts = [args: ["a" | "b"]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, not a list" do
      opts = [args: "a"]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "arg0 option" do
      opts = [arg0: "a"]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "arg0 option, empty list" do
      opts = [arg0: []]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "arg0 option, invalid name" do
      opts = [arg0: 1]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "cd option" do
      opts = [cd: "/nosuch_hologram"]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "cd option, empty list" do
      opts = [cd: []]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "cd option, invalid name" do
      opts = [cd: 1]

      assert :erts_internal.open_port(@missing_program, opts) == :badarg
    end

    test "cd option, only the last one counts" do
      opts = [cd: 1, cd: "a"]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "cd option, last one invalid" do
      opts = [cd: "a", cd: 1]

      assert :erts_internal.open_port(@missing_program, opts) == :badarg
    end

    test "cd option, invalid name before an unknown option" do
      opts = [cd: 1, x: 1]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "parallelism option, true" do
      opts = [parallelism: true]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "parallelism option, false" do
      opts = [parallelism: false]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "parallelism option, not a boolean" do
      opts = [parallelism: 1]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "busy_limits_port option, disabled" do
      opts = [busy_limits_port: :disabled]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "busy_limits_port option, low and high limit" do
      opts = [busy_limits_port: {1, 18_446_744_073_709_551_614}]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "busy_limits_port option, low limit above the high one" do
      opts = [busy_limits_port: {2, 1}]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "busy_limits_port option, zero" do
      opts = [busy_limits_port: {0, 1}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "busy_limits_port option, too large limit" do
      opts = [busy_limits_port: {1, 18_446_744_073_709_551_615}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "busy_limits_port option, float" do
      opts = [busy_limits_port: {1.0, 2}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "busy_limits_port option, three limits" do
      opts = [busy_limits_port: {1, 2, 3}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "busy_limits_port option, unknown atom" do
      opts = [busy_limits_port: :x]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "busy_limits_msgq option, disabled" do
      opts = [busy_limits_msgq: :disabled]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "busy_limits_msgq option, low and high limit" do
      opts = [busy_limits_msgq: {1, 18_446_744_073_709_551_614}]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "busy_limits_msgq option, low limit above the high one" do
      opts = [busy_limits_msgq: {2, 1}]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "busy_limits_msgq option, zero" do
      opts = [busy_limits_msgq: {0, 1}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "busy_limits_msgq option, too large limit" do
      opts = [busy_limits_msgq: {1, 18_446_744_073_709_551_615}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "busy_limits_msgq option, float" do
      opts = [busy_limits_msgq: {1.0, 2}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "busy_limits_msgq option, three limits" do
      opts = [busy_limits_msgq: {1, 2, 3}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "busy_limits_msgq option, unknown atom" do
      opts = [busy_limits_msgq: :x]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "options checked before the name" do
      assert :erts_internal.open_port(:x, [:x]) == :badopt
    end

    test "name not a tuple" do
      assert :erts_internal.open_port(:x, []) == :badarg
    end

    test "empty tuple name" do
      assert :erts_internal.open_port({}, []) == :badarg
    end

    test "unknown kind of name" do
      assert :erts_internal.open_port({:x, "a"}, []) == :badarg
    end

    test "kind of name that is not an atom" do
      assert :erts_internal.open_port({"spawn", "a"}, []) == :badarg
    end

    test "spawn_executable, atom name" do
      assert :erts_internal.open_port({:spawn_executable, :nosuch_hologram}, []) == :enoent
    end

    test "spawn_executable, nested list name" do
      assert :erts_internal.open_port({:spawn_executable, [~c"/nosuch", [95, ~c"hologram"]]}, []) ==
               :enoent
    end

    # Windows looks an empty name up as a path, with a result that is not reliable.
    @tag :skip_on_windows
    test "spawn_executable, empty binary name" do
      assert :erts_internal.open_port({:spawn_executable, ""}, []) == :enoent
    end

    @tag :skip_on_windows
    test "spawn_executable, empty atom name" do
      assert :erts_internal.open_port({:spawn_executable, :""}, []) == :enoent
    end

    @tag :skip_on_windows
    test "spawn_executable, empty list in a list name" do
      assert :erts_internal.open_port({:spawn_executable, [[]]}, []) == :enoent
    end

    test "spawn_executable, empty list name" do
      assert :erts_internal.open_port({:spawn_executable, []}, []) == :badarg
    end

    # OTP 28 accepts a null character in a binary.
    if String.to_integer(System.otp_release()) >= 29 do
      test "spawn_executable, name with a null character" do
        assert :erts_internal.open_port({:spawn_executable, "a\0"}, []) == :badarg
      end
    end

    test "spawn_executable, integer name" do
      assert :erts_internal.open_port({:spawn_executable, 1}, []) == :badarg
    end

    test "spawn_executable, no name" do
      assert :erts_internal.open_port({:spawn_executable}, []) == :badarg
    end

    test "spawn_executable, three elements" do
      assert :erts_internal.open_port({:spawn_executable, "a", 1}, []) == :badarg
    end

    test "spawn_driver, unknown driver" do
      assert :erts_internal.open_port({:spawn_driver, "nosuch_hologram"}, []) == :badarg
    end

    test "spawn, empty list name" do
      assert :erts_internal.open_port({:spawn, []}, []) == :badarg
    end

    test "spawn, integer name" do
      assert :erts_internal.open_port({:spawn, 1}, []) == :badarg
    end

    test "spawn, args option" do
      assert :erts_internal.open_port({:spawn, "nosuch_hologram"}, args: []) == :badarg
    end

    test "spawn, arg0 option" do
      assert :erts_internal.open_port({:spawn, "nosuch_hologram"}, arg0: "a") == :badarg
    end

    test "spawn, invalid directory" do
      assert :erts_internal.open_port({:spawn, "nosuch_hologram"}, cd: 1) == :badarg
    end

    test "fd, one descriptor" do
      assert :erts_internal.open_port({:fd, 0}, []) == :badarg
    end

    test "fd, three descriptors" do
      assert :erts_internal.open_port({:fd, 0, 1, 2}, []) == :badarg
    end

    test "fd, descriptor that is not an integer" do
      assert :erts_internal.open_port({:fd, 0, :x}, []) == :badarg
    end

    test "fd, too large descriptor" do
      assert :erts_internal.open_port({:fd, 576_460_752_303_423_488, 1}, []) == :badarg
    end

    test "fd, too small descriptor" do
      assert :erts_internal.open_port({:fd, 0, -576_460_752_303_423_489}, []) == :badarg
    end

    test "fd, exit_status option" do
      assert :erts_internal.open_port({:fd, 0, 1}, [:exit_status]) == :badarg
    end

    test "fd, args option" do
      assert :erts_internal.open_port({:fd, 0, 1}, args: []) == :badarg
    end

    test "fd, invalid directory" do
      assert :erts_internal.open_port({:fd, 0, 1}, cd: 1) == :badarg
    end

    test "list name nested deeper than the JS stack allows" do
      deep_name = Enum.reduce(1..100_000, ~c"a", fn _i, acc -> [acc] end)

      assert :erts_internal.open_port({:spawn_executable, deep_name}, []) == :enoent
    end
  end

  describe "perf_counter_unit/0" do
    test "returns nanoseconds" do
      assert :erts_internal.perf_counter_unit() == 1_000_000_000
    end
  end

  describe "port_call/3" do
    test "closed local port" do
      assert :erts_internal.port_call(closed_port(), 0, "x") == :badarg
    end

    test "remote port" do
      assert :erts_internal.port_call(remote_port(), 0, "x") == :badarg
    end

    test "atom that names no port" do
      assert :erts_internal.port_call(:nosuch_hologram, 0, "x") == :badarg
    end

    test "not a port" do
      assert :erts_internal.port_call(1, 0, "x") == :badarg
    end
  end

  describe "port_close/1" do
    test "closed local port" do
      assert :erts_internal.port_close(closed_port()) == :badarg
    end

    test "remote port" do
      assert :erts_internal.port_close(remote_port()) == :badarg
    end

    test "atom that names no port" do
      assert :erts_internal.port_close(:nosuch_hologram) == :badarg
    end

    test "not a port" do
      assert :erts_internal.port_close(1) == :badarg
    end
  end

  describe "port_command/3" do
    test "closed local port" do
      assert :erts_internal.port_command(closed_port(), "x", []) == :badarg
    end

    test "remote port" do
      assert :erts_internal.port_command(remote_port(), "x", []) == :badarg
    end

    test "atom that names no port" do
      assert :erts_internal.port_command(:nosuch_hologram, "x", []) == :badarg
    end

    test "not a port" do
      assert :erts_internal.port_command(1, "x", []) == :badarg
    end

    test "both options" do
      assert :erts_internal.port_command(closed_port(), "x", [:force, :nosuspend]) == :badarg
    end

    test "unknown option" do
      assert :erts_internal.port_command(closed_port(), "x", [:force, :x]) == :badopt
    end

    test "non-atom option" do
      assert :erts_internal.port_command(closed_port(), "x", ["force"]) == :badopt
    end

    test "improper list of options" do
      assert :erts_internal.port_command(closed_port(), "x", [:force | :nosuspend]) == :badopt
    end

    test "options not a list" do
      assert :erts_internal.port_command(closed_port(), "x", :force) == :badopt
    end

    test "unknown option and not a port" do
      assert :erts_internal.port_command(1, "x", [:x]) == :badopt
    end
  end

  describe "port_connect/2" do
    test "closed local port" do
      assert :erts_internal.port_connect(closed_port(), self()) == :badarg
    end

    test "remote port" do
      assert :erts_internal.port_connect(remote_port(), self()) == :badarg
    end

    test "atom that names no port" do
      assert :erts_internal.port_connect(:nosuch_hologram, self()) == :badarg
    end

    test "not a port" do
      assert :erts_internal.port_connect(1, self()) == :badarg
    end
  end

  describe "port_control/3" do
    test "closed local port" do
      assert :erts_internal.port_control(closed_port(), 0, "x") == :badarg
    end

    test "remote port" do
      assert :erts_internal.port_control(remote_port(), 0, "x") == :badarg
    end

    test "atom that names no port" do
      assert :erts_internal.port_control(:nosuch_hologram, 0, "x") == :badarg
    end

    test "not a port" do
      assert :erts_internal.port_control(1, 0, "x") == :badarg
    end
  end

  describe "port_info/1" do
    test "closed local port" do
      assert :erts_internal.port_info(closed_port()) == :undefined
    end

    test "remote port" do
      assert :erts_internal.port_info(remote_port()) == :badarg
    end

    test "atom that names no port" do
      assert :erts_internal.port_info(:nosuch_hologram) == :undefined
    end

    test "not a port" do
      assert :erts_internal.port_info(1) == :badarg
    end
  end

  describe "port_info/2" do
    test "closed local port" do
      assert :erts_internal.port_info(closed_port(), :id) == :undefined
    end

    test "remote port" do
      assert :erts_internal.port_info(remote_port(), :id) == :badtype
    end

    test "atom that names no port" do
      assert :erts_internal.port_info(:nosuch_hologram, :id) == :undefined
    end

    test "not a port" do
      assert :erts_internal.port_info(1, :id) == :badtype
    end

    test "unknown item, closed local port" do
      assert :erts_internal.port_info(closed_port(), :x) == :undefined
    end

    test "unknown item, not a port" do
      assert :erts_internal.port_info(1, :x) == :badtype
    end
  end

  describe "process_flag/3" do
    test "sets save_calls of the caller and gives its old value" do
      assert :erts_internal.process_flag(self(), :save_calls, 5) == 0
      assert :erts_internal.process_flag(self(), :save_calls, 10_000) == 5
      assert :erts_internal.process_flag(self(), :save_calls, 0) == 10_000
      assert :erts_internal.process_flag(self(), :save_calls, 0) == 0
    end

    test "sets save_calls of another process" do
      pid = spawn_link(fn -> Process.sleep(:infinity) end)

      assert process_flag_answer(pid, :save_calls, 5) == 0
      assert process_flag_answer(pid, :save_calls, 6) == 5
      assert process_flag_answer(pid, :save_calls, 0) == 6
      assert :erts_internal.process_flag(self(), :save_calls, 0) == 0
    end

    test "another flag" do
      assert :erts_internal.process_flag(self(), :priority, :high) == :badarg
    end

    test "flag that is not an atom" do
      assert :erts_internal.process_flag(self(), 1, 1) == :badarg
    end

    test "bad value" do
      assert :erts_internal.process_flag(self(), :save_calls, -1) == :badarg
      assert :erts_internal.process_flag(self(), :save_calls, 10_001) == :badarg
      assert :erts_internal.process_flag(self(), :save_calls, 1.0) == :badarg
    end

    test "process that has ended" do
      assert :erts_internal.process_flag(dead_pid(), :save_calls, 1) == :badtype
    end

    test "process of another node" do
      assert :erts_internal.process_flag(remote_pid(), :save_calls, 1) == :badtype
    end

    test "process of the client's node from another creation" do
      pid = remote_pid(node(), :erlang.system_info(:creation) + 1)

      assert :erts_internal.process_flag(pid, :save_calls, 1) == :badtype
    end

    test "not a PID" do
      assert :erts_internal.process_flag(:a, :save_calls, 1) == :badtype
    end

    test "process that has ended, with a bad flag and value" do
      assert :erts_internal.process_flag(dead_pid(), :priority, -1) == :badtype
    end
  end

  describe "prepare_loading/2" do
    setup do
      [
        beam:
          compile_erlang("""
          -module(erts_internal_test_prepared).
          -export([value/0]).
          value() -> 1.
          """)
      ]
    end

    test "returns a reference to the prepared code", %{beam: beam} do
      result = :erts_internal.prepare_loading(:erts_internal_test_prepared, beam)

      assert is_reference(result)
      refute :erlang.module_loaded(:erts_internal_test_prepared)
    end

    test "reads the name in each format that the atom table can have" do
      # A name over 255 bytes long ends the VM in OTP 29.
      long_name = :nnnnnnnnnnnnnnnnnnnn

      long_unicode_name =
        :éééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééé

      for name <- [:m, long_name, :éó, long_unicode_name] do
        beam = compile_erlang("-module('#{name}').\n-export([value/0]).\nvalue() -> 1.\n")

        assert is_reference(:erts_internal.prepare_loading(name, beam))
      end
    end

    test "returns badfile for a file of another module", %{beam: beam} do
      assert :erts_internal.prepare_loading(:erts_internal_test_other, beam) ==
               {:error, :badfile}
    end

    @tag :capture_log
    test "returns badfile for a binary that isn't a valid BEAM file" do
      binaries = [
        "",
        "abc",
        beam_file_with(%{"Code" => nil}),
        beam_file_with(%{"ExpT" => ints([1, 9, 0, 1])})
      ]

      for binary <- binaries do
        assert :erts_internal.prepare_loading(:m, binary) == {:error, :badfile}
      end
    end

    test "raises ArgumentError if the first argument is not an atom", %{beam: beam} do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :prepare_loading, ["m", beam]}
    end

    test "raises ArgumentError if the second argument is not a binary" do
      for term <- [:abc, <<1::1, 0::1, 1::1>>] do
        assert_error ArgumentError,
                     "argument error",
                     {:erts_internal, :prepare_loading, [:m, term]}
      end
    end
  end

  describe "purge_module/2" do
    test "raises ErlangError, since the caller isn't the code purger" do
      assert_error ErlangError,
                   "Erlang error: :notsup",
                   {:erts_internal, :purge_module, [:lists, :prepare]}
    end
  end

  describe "request_system_task/3" do
    # The client-only tests have no counterpart here:
    # "throws for a request that is not ported"
    # "throws when the build doesn't ship the scheduler, after checking the arguments"
    # "sends the caller false on a page without the code table"

    @gc_request {:garbage_collect, 1, :major}

    defp assert_system_task_badarg(pid, priority, request) do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :request_system_task, [pid, priority, request]}

      refute_received _message
    end

    defp idle_pid, do: spawn_link(fn -> Process.sleep(:infinity) end)

    test "sends the caller true for another process" do
      assert :erts_internal.request_system_task(idle_pid(), :inherit, @gc_request) == :ok
      assert_receive {:garbage_collect, 1, true}
    end

    test "sends the caller true for the caller itself" do
      assert :erts_internal.request_system_task(self(), :inherit, @gc_request) == :ok
      assert_receive {:garbage_collect, 1, true}
    end

    test "sends the caller false for a process that has ended" do
      assert :erts_internal.request_system_task(dead_pid(), :inherit, @gc_request) == :ok
      assert_receive {:garbage_collect, 1, false}
    end

    test "sends the caller false for a process of the client's node from another creation" do
      pid = remote_pid(node(), :erlang.system_info(:creation) + 1)

      assert :erts_internal.request_system_task(pid, :inherit, @gc_request) == :ok
      assert_receive {:garbage_collect, 1, false}
    end

    test "takes every priority" do
      pid = idle_pid()

      for priority <- [:inherit, :low, :normal, :high, :max] do
        assert :erts_internal.request_system_task(pid, priority, @gc_request) == :ok
        assert_receive {:garbage_collect, 1, true}
      end
    end

    test "takes a minor collection, any term as the ID and a fourth element" do
      pid = idle_pid()
      id = [:a, 1.5]

      for request <- [{:garbage_collect, id, :minor}, {:garbage_collect, id, :major, :x}] do
        assert :erts_internal.request_system_task(pid, :inherit, request) == :ok
        assert_receive {:garbage_collect, ^id, true}
      end
    end

    test "with a check_process_code request sends the caller whether the process runs old code of the module" do
      pid = spawn_in_old_code()

      for {checked, module, result} <- [
            {pid, @loaded_module, true},
            {pid, :nosuch_hologram, false},
            {self(), @loaded_module, false}
          ] do
        request = {:check_process_code, :my_ref, module}

        assert :erts_internal.request_system_task(checked, :inherit, request) == :ok
        assert_receive {:check_process_code, :my_ref, ^result}
      end
    end

    test "with a check_process_code request sends the caller false for a process that has ended" do
      request = {:check_process_code, :my_ref, :lists}

      assert :erts_internal.request_system_task(dead_pid(), :inherit, request) == :ok
      assert_receive {:check_process_code, :my_ref, false}
    end

    test "with a check_process_code request takes a fourth element" do
      request = {:check_process_code, :my_ref, @loaded_module, 1}

      assert :erts_internal.request_system_task(spawn_in_old_code(), :inherit, request) == :ok
      assert_receive {:check_process_code, :my_ref, true}
    end

    test "with a check_process_code request raises ArgumentError if the request is not valid" do
      for request <- [
            {:check_process_code, :my_ref},
            {:check_process_code, :my_ref, 1},
            {:check_process_code, :my_ref, :lists, 1, 1}
          ] do
        assert_system_task_badarg(self(), :inherit, request)
      end
    end

    test "raises ArgumentError if the target is not a local PID" do
      for target <- [remote_pid(), :a, 1] do
        assert_system_task_badarg(target, :inherit, @gc_request)
      end
    end

    test "raises ArgumentError if the priority is not valid" do
      for priority <- [:abc, 1, "low"], pid <- [idle_pid(), dead_pid()] do
        assert_system_task_badarg(pid, priority, @gc_request)
      end
    end

    test "raises ArgumentError if the request is not valid" do
      bad_requests = [
        :garbage_collect,
        [:garbage_collect, 1, :major],
        {},
        {:garbage_collect},
        {:garbage_collect, 1},
        {:garbage_collect, 1, :major, 1, 1},
        {:garbage_collect, 1, :major, 1, 1, 1},
        {:garbage_collect, 1, :abc},
        {:garbage_collect, 1, 1},
        {:abc, 1, :major},
        {1, 1, :major}
      ]

      for request <- bad_requests, pid <- [idle_pid(), dead_pid()] do
        assert_system_task_badarg(pid, :inherit, request)
      end
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erts_internal.request_system_task(arg, :inherit, @gc_request)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erts_internal, :request_system_task, [1, :inherit, @gc_request],
                [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "spawn_request/4" do
    # The client-only tests have no counterpart here:
    # "throws when the build doesn't ship the scheduler, also for invalid arguments"

    defp request(options) do
      :erts_internal.spawn_request(:erlang, :is_atom, [:a], options)
    end

    # The messages come in a fixed order, but the BEAM can deliver them after the function returns.
    defp receive_messages(count) do
      Enum.map(1..count//1, fn _index ->
        assert_receive message
        message
      end)
    end

    # The caller gets nothing more once the BEAM has answered a later request.
    defp refute_more_messages do
      ref = request([])

      assert [{:spawn_reply, ^ref, :ok, _pid}] = receive_messages(1)
      refute_received _message
    end

    test "returns a reference, and sends the caller the PID of the new process" do
      test_pid = self()
      ref = :erts_internal.spawn_request(:erlang, :send, [test_pid, :ran], [])

      assert is_reference(ref)
      assert_receive {:spawn_reply, ^ref, :ok, pid}
      assert is_pid(pid)
      assert_receive :ran
      assert Process.info(self(), :links) == {:links, []}
      assert Process.info(self(), :monitors) == {:monitors, []}
      refute_more_messages()
    end

    @tag timeout: 120_000
    test "sends an error when the system flags leave max_heap_size below min_heap_size" do
      result =
        eval_on_peer(
          quote do
            :erlang.system_flag(:max_heap_size, 5_000_000)
            :erlang.system_flag(:min_heap_size, 5_000_000)

            for options <- [[], [max_heap_size: 0]] do
              ref = :erts_internal.spawn_request(:erlang, :is_atom, [:a], options)

              receive do
                {:spawn_reply, ^ref, :ok, pid} -> is_pid(pid)
                {:spawn_reply, ^ref, :error, reason} -> reason
              end
            end
          end
        )

      assert result == [:badopt, true]
    end

    test "the reply option says which replies are sent" do
      for {value, sent_on_success?, sent_on_error?} <- [
            {:yes, true, true},
            {:no, false, false},
            {:error_only, false, true},
            {:success_only, true, false}
          ] do
        ref = request([{:reply, value}, :monitor])

        # The DOWN shows that the process was started also without a reply.
        if sent_on_success? do
          assert [{:spawn_reply, ^ref, :ok, pid}, {:DOWN, ^ref, :process, pid, :normal}] =
                   receive_messages(2)
        else
          assert [{:DOWN, ^ref, :process, _pid, :normal}] = receive_messages(1)
        end

        # It counts on either side of the bad option.
        for options <- [[{:reply, value}, :unknown], [:unknown, {:reply, value}]] do
          error_ref = request(options)

          assert is_reference(error_ref)

          if sent_on_error? do
            assert receive_messages(1) == [{:spawn_reply, error_ref, :error, :badopt}]
          end

          refute_more_messages()
        end
      end
    end

    test "the reply_tag option replaces the first element of the reply" do
      for tag <- [:my_tag, {1, [:a]}] do
        ref = request(reply_tag: tag)

        assert [{^tag, ^ref, :ok, pid}] = receive_messages(1)
        assert is_pid(pid)

        for options <- [[{:reply_tag, tag}, :unknown], [:unknown, {:reply_tag, tag}]] do
          error_ref = request(options)

          assert receive_messages(1) == [{tag, error_ref, :error, :badopt}]
        end
      end
    end

    test "the last reply and reply_tag options win" do
      assert is_reference(request(reply: :yes, reply: :no))
      refute_more_messages()

      ref_1 = request(reply: :no, reply: :yes)
      assert [{:spawn_reply, ^ref_1, :ok, _pid}] = receive_messages(1)

      ref_2 = request(reply_tag: :a, reply_tag: :my_tag)
      assert [{:my_tag, ^ref_2, :ok, _pid}] = receive_messages(1)
    end

    test "a bad reply value is a bad option, and leaves the reply setting as it was" do
      for bad_reply <- [{:reply, :a}, {:reply, 1}],
          {options, sent?} <- [
            {[bad_reply], true},
            {[bad_reply, {:reply, :no}], false},
            {[{:reply, :no}, bad_reply], false},
            {[bad_reply, {:reply, :error_only}], true},
            {[{:reply, :error_only}, bad_reply], true},
            {[bad_reply, {:reply, :success_only}], false},
            {[{:reply, :success_only}, bad_reply], false}
          ] do
        ref = request(options)

        assert is_reference(ref)

        if sent? do
          assert receive_messages(1) == [{:spawn_reply, ref, :error, :badopt}]
        end

        refute_more_messages()
      end
    end

    test "sends badopt for a bad option, and starts nothing" do
      for options <- [
            [:unknown],
            [:unknown, :link, :monitor],
            [:link, :monitor, :unknown],
            [link: [:unknown]],
            [monitor: [:unknown]],
            [priority: :unknown],
            [min_heap_size: 1000, max_heap_size: 500]
          ] do
        ref = :erts_internal.spawn_request(:erlang, :send, [self(), :ran], options)

        assert receive_messages(1) == [{:spawn_reply, ref, :error, :badopt}]
        refute_more_messages()
        assert Process.info(self(), :links) == {:links, []}
        assert Process.info(self(), :monitors) == {:monitors, []}
      end
    end

    test "links the new process before it runs, and its EXIT comes after the reply" do
      Process.flag(:trap_exit, true)

      ref = :erts_internal.spawn_request(:erlang, :exit, [:boom], [:link])

      assert [{:spawn_reply, ^ref, :ok, pid}, {:EXIT, pid, :boom}] = receive_messages(2)
    end

    test "monitors the new process with the request's reference, and its DOWN comes after the reply" do
      for {option, tag} <- [{:monitor, :DOWN}, {{:monitor, [tag: :my_tag]}, :my_tag}] do
        ref = request([option])

        assert [{:spawn_reply, ^ref, :ok, pid}, {^tag, ^ref, :process, pid, :normal}] =
                 receive_messages(2)

        refute :erlang.unalias(ref)
      end
    end

    test "with link and monitor gives the reply, the EXIT and the DOWN in this order" do
      Process.flag(:trap_exit, true)

      for options <- [[:link, :monitor], [:monitor, :link]] do
        ref = request(options)

        assert [
                 {:spawn_reply, ^ref, :ok, pid},
                 {:EXIT, pid, :normal},
                 {:DOWN, ^ref, :process, pid, :normal}
               ] = receive_messages(3)
      end
    end

    test "makes an alias of the caller with the request's reference, which the reply doesn't take away" do
      for {mode, kept?} <- [explicit_unalias: true, demonitor: false, reply_demonitor: false] do
        options = [monitor: [alias: mode]]

        # It sleeps, so the monitor is still there when the alias is used.
        sleeping_ref = :erts_internal.spawn_request(:timer, :sleep, [:infinity], options)

        assert [{:spawn_reply, ^sleeping_ref, :ok, pid}] = receive_messages(1)
        on_exit(fn -> Process.exit(pid, :kill) end)

        send(sleeping_ref, :via_alias)
        assert receive_messages(1) == [:via_alias]
        :erlang.demonitor(sleeping_ref, [:flush])

        ref = request(options)

        assert [{:spawn_reply, ^ref, :ok, _pid}, {:DOWN, ^ref, :process, _down_pid, :normal}] =
                 receive_messages(2)

        assert :erlang.unalias(ref) == kept?
      end
    end

    test "priority puts the EXIT and the DOWN ahead of the messages, and not the reply" do
      Process.flag(:trap_exit, true)

      for {name, build_signal} <- [
            link: fn _ref, pid -> {:EXIT, pid, :normal} end,
            monitor: fn ref, pid -> {:DOWN, ref, :process, pid, :normal} end
          ] do
        send(self(), :ordinary)
        ref = request([{name, [:priority]}])

        wait_for_message_count(3)
        [signal, ordinary, reply] = receive_messages(3)

        assert {:spawn_reply, ^ref, :ok, pid} = reply
        assert ordinary == :ordinary
        assert signal == build_signal.(ref, pid)
      end
    end

    test "the other options become flags of the new process" do
      test_pid = self()
      read = fn -> send(test_pid, {:priority, Process.info(self(), :priority)}) end

      :erts_internal.spawn_request(:erlang, :apply, [read, []], priority: :high, reply: :no)

      assert_receive {:priority, {:priority, :high}}
    end

    test "returns badarg for a bad module, function or args, whatever the options are" do
      for {module, fun, args} <- [
            {1, :is_atom, [:a]},
            {:erlang, 1, [:a]},
            {:erlang, :is_atom, 1},
            {:erlang, :is_atom, [1 | 2]}
          ],
          options <- [[], [:link, :monitor], [:unknown], 1, [1 | 2]] do
        assert :erts_internal.spawn_request(module, fun, args, options) == :badarg
      end

      refute_more_messages()
    end

    test "returns badopt for options that are not a proper list, also behind a bad option" do
      for options <- [
            :link,
            [:link | :monitor],
            [:unknown | :monitor],
            [{:link, :unknown} | :monitor]
          ] do
        assert :erts_internal.spawn_request(:erlang, :send, [self(), :ran], options) == :badopt
      end

      refute_more_messages()
    end
  end

  describe "suspend_process/2" do
    # The client-only test has no counterpart here:
    # "throws when the build doesn't ship the scheduler, after checking the arguments"

    @suspend_tag [:t, 1.5]

    @bad_suspend_options [
      :abc,
      {:asynchronous, @suspend_tag},
      [:abc],
      [1],
      [{}],
      [{:asynchronous}],
      [{:asynchronous, @suspend_tag, @suspend_tag}],
      [unless_suspending: @suspend_tag],
      [abc: @suspend_tag],
      [{:asynchronous, @suspend_tag}, :abc],
      [:asynchronous | :unless_suspending]
    ]

    @good_suspend_options [
      [],
      [:asynchronous],
      [asynchronous: @suspend_tag],
      [:unless_suspending],
      [:unless_suspending, {:asynchronous, @suspend_tag}]
    ]

    defp assert_always_badarg(pid) do
      for options <- @good_suspend_options ++ @bad_suspend_options do
        assert suspend(pid, options) == :badarg
      end

      refute_received _message
    end

    # Takes the caller's suspends of the process away, and gives how many there were.
    defp suspend_count(pid, count \\ 0) do
      :erlang.resume_process(pid)
      suspend_count(pid, count + 1)
    rescue
      ArgumentError -> count
    end

    # On the BEAM the answer can come in a message, which the client never needs.
    defp suspend(pid, options) do
      case :erts_internal.suspend_process(pid, options) do
        ref when is_reference(ref) ->
          assert_receive {^ref, answer}
          answer

        answer ->
          answer
      end
    end

    test "suspends the process once more on each call" do
      pid = idle_pid()

      assert suspend(pid, []) == true
      assert suspend(pid, []) == true
      refute_received _message

      assert suspend_count(pid) == 2
    end

    test "asynchronous option" do
      pid = idle_pid()

      assert suspend(pid, [:asynchronous]) == true
      refute_received _message

      assert suspend_count(pid) == 1
    end

    test "asynchronous option with a tag sends the caller a reply" do
      pid = idle_pid()
      tagged = {:asynchronous, @suspend_tag}

      for options <- [[tagged], [:asynchronous, tagged], [tagged, :asynchronous]] do
        assert suspend(pid, options) == true
        assert_receive {@suspend_tag, :suspended}
      end

      refute_received _message
      assert suspend_count(pid) == 3
    end

    test "the last tag wins" do
      assert suspend(idle_pid(), asynchronous: :a, asynchronous: :b) == true
      assert_receive {:b, :suspended}
      refute_received _message
    end

    test "unless_suspending option, process that the caller doesn't suspend" do
      test_pid = self()
      pid = idle_pid()

      spawn_link(fn ->
        :erlang.suspend_process(pid)
        send(test_pid, :ready)
        Process.sleep(:infinity)
      end)

      assert_receive :ready

      assert suspend(pid, [:unless_suspending]) == true
      assert suspend_count(pid) == 1
    end

    test "unless_suspending option, process that the caller suspends" do
      pid = idle_pid()
      suspend(pid, [])

      assert suspend(pid, [:unless_suspending]) == false
      refute_received _message

      assert suspend(pid, [:unless_suspending, {:asynchronous, @suspend_tag}]) == false
      assert_receive {@suspend_tag, :suspended}

      assert suspend_count(pid) == 1
    end

    test "process that has ended" do
      pid = dead_pid()

      assert suspend(pid, []) == :badarg
      assert suspend(pid, [:unless_suspending]) == :badarg
      assert suspend(pid, [:asynchronous]) == true
      refute_received _message

      for options <- [
            [asynchronous: @suspend_tag],
            [:unless_suspending, {:asynchronous, @suspend_tag}]
          ] do
        assert suspend(pid, options) == true
        assert_receive {@suspend_tag, :badarg}
      end
    end

    test "bad options" do
      pid = idle_pid()

      for options <- @bad_suspend_options do
        assert suspend(pid, options) == :badopt
        assert suspend(dead_pid(), options) == :badopt
      end

      refute_received _message
      assert suspend_count(pid) == 0
    end

    test "PID of the caller" do
      assert_always_badarg(self())

      fn -> assert_always_badarg(self()) end
      |> Task.async()
      |> Task.await()
    end

    test "process of the client's node from another creation" do
      assert_always_badarg(remote_pid(node(), :erlang.system_info(:creation) + 1))
    end

    test "process of another node" do
      assert_always_badarg(remote_pid())
    end

    test "not a PID" do
      assert_always_badarg(:a)
    end
  end

  describe "term_type/1" do
    defp assert_term_type(term, expected) do
      type =
        term
        |> wrap_term()
        |> :erts_internal.term_type()

      assert type == expected
    end

    test "atom" do
      assert_term_type(:abc, :atom)
    end

    test "small integer" do
      assert_term_type(42, :fixnum)
    end

    test "highest small integer" do
      assert_term_type(2 ** 59 - 1, :fixnum)
    end

    test "lowest small integer" do
      assert_term_type(-(2 ** 59), :fixnum)
    end

    test "lowest positive big integer" do
      assert_term_type(2 ** 59, :bignum)
    end

    test "highest negative big integer" do
      assert_term_type(-(2 ** 59) - 1, :bignum)
    end

    test "float" do
      assert_term_type(1.5, :hfloat)
    end

    test "empty list" do
      assert_term_type([], nil)
    end

    test "list" do
      assert_term_type([1], :list)
    end

    test "improper list" do
      assert_term_type([1 | 2], :list)
    end

    test "empty tuple" do
      assert_term_type({}, :tuple)
    end

    test "tuple" do
      assert_term_type({1}, :tuple)
    end

    test "empty map" do
      assert_term_type(%{}, :flatmap)
    end

    test "map of 32 keys" do
      assert_term_type(Map.new(1..32, &{&1, &1}), :flatmap)
    end

    test "map of 33 keys" do
      assert_term_type(Map.new(1..33, &{&1, &1}), :hashmap)
    end

    test "fun" do
      assert_term_type(fn -> :ok end, :fun)
    end

    test "external fun" do
      assert_term_type(&:lists.map/2, :export)
    end

    test "empty binary" do
      assert_term_type("", :heap_binary)
    end

    test "bitstring that isn't a binary" do
      assert_term_type(<<5::3>>, :heap_binary)
    end

    test "bitstring of 512 bits" do
      assert_term_type(:binary.copy("a", 64), :heap_binary)
    end

    test "bitstring of 513 bits" do
      assert_term_type(<<0::513>>, :sub_binary)
    end

    test "local pid" do
      assert_term_type(self(), :pid)
    end

    test "pid of another node" do
      assert_term_type(remote_pid(), :external_pid)
    end

    test "pid of the client's node name and another creation" do
      assert_term_type(remote_pid(node()), :external_pid)
    end

    test "local port" do
      assert_term_type(closed_port(), :port)
    end

    test "port of another node" do
      assert_term_type(remote_port(), :external_port)
    end

    test "port of the client's node name and another creation" do
      assert_term_type(remote_port(node()), :external_port)
    end

    test "local reference" do
      assert_term_type(make_ref(), :reference)
    end

    test "reference of another node" do
      assert_term_type(remote_ref(), :external_reference)
    end

    test "reference of the client's node name and another creation" do
      assert_term_type(remote_ref(node()), :external_reference)
    end

    # The client-only test of a native record has no counterpart here, since the BEAM crashes for one.
  end

  describe "time_unit/0" do
    test "returns nanoseconds" do
      assert :erts_internal.time_unit() == 1_000_000_000
    end
  end
end
