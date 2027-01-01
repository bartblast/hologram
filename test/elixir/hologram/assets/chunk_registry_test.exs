defmodule Hologram.Assets.ChunkRegistryTest do
  use Hologram.Test.BasicCase, async: false

  import Hologram.Assets.ChunkRegistry
  import Hologram.Test.Stubs
  import Mox

  alias Hologram.Assets.ChunkRegistry
  alias Hologram.Commons.ETS

  use_module_stub :chunk_registry

  @items %{
    :build_digest => "89abcdef0123456789abcdef01234567",
    :chunks_digest => "fedcba9876543210fedcba9876543210",
    :ported_functions => ["Kernel.inspect/2", "String.trim/1"],
    :ported_functions_digest => "0011223344556677",
    {:blame, KeyError} => ["DDDDDDDD", "EEEEEEEE"],
    {:exception, File.Error} => ["HHHHHHHH"],
    {:exception, KeyError} => ["EEEEEEEE", "FFFFFFFF"],
    {:page, :module_a} => ["AAAAAAAA", "CCCCCCCC"],
    {:page, :module_b} => [],
    {:type, Date} => ["BBBBBBBB", "CCCCCCCC"],
    {:type, KeyError} => ["GGGGGGGG"],
    {:type, Regex} => ["IIIIIIII"],
    {:type, Time} => ["AAAAAAAA", "CCCCCCCC"]
  }

  setup :set_mox_global

  setup do
    setup_chunk_registry(ChunkRegistryStub, false)
  end

  test "init/1" do
    assert init(nil) == {:ok, nil}

    ets_table_name = ChunkRegistryStub.ets_table_name()

    assert ets_table_exists?(ets_table_name)
    assert ETS.get_all(ets_table_name) == @items
  end

  describe "chunk?/1" do
    setup do
      init(nil)
      :ok
    end

    test "chunk a page preloads" do
      ETS.put(ChunkRegistryStub.ets_table_name(), {:page, :module_b}, ["DDDDDDDD"])

      assert chunk?("DDDDDDDD")
    end

    test "chunk a type needs" do
      assert chunk?("BBBBBBBB")
    end

    test "digest of no chunk" do
      refute chunk?("ZZZZZZZZ")
    end

    test "digest of the build's chunks" do
      refute chunk?("fedcba9876543210fedcba9876543210")
    end

    test "digest of the whole build" do
      refute chunk?("89abcdef0123456789abcdef01234567")
    end

    test "name of a ported function" do
      refute chunk?("String.trim/1")
    end
  end

  describe "lookup_build_digest/0" do
    setup do
      init(nil)
      :ok
    end

    test "returns the digest of the whole build" do
      assert lookup_build_digest() == "89abcdef0123456789abcdef01234567"
    end
  end

  describe "lookup_chunks_digest/0" do
    setup do
      init(nil)
      :ok
    end

    test "returns the digest of the build's chunks" do
      assert lookup_chunks_digest() == "fedcba9876543210fedcba9876543210"
    end
  end

  describe "lookup_page/1" do
    setup do
      init(nil)
      :ok
    end

    test "page entry exists" do
      assert lookup_page(:module_a) == [
               "AAAAAAAA",
               "CCCCCCCC"
             ]
    end

    test "page preloads no chunk" do
      assert lookup_page(:module_b) == []
    end

    test "page entry doesn't exist" do
      assert_raise KeyError, "key {:page, :module_c} not found in the PLT", fn ->
        lookup_page(:module_c)
      end
    end
  end

  describe "lookup_ported_functions/0" do
    setup do
      init(nil)
      :ok
    end

    test "returns the names of the ported functions the build's runtime defines" do
      assert lookup_ported_functions() == ["Kernel.inspect/2", "String.trim/1"]
    end
  end

  describe "lookup_ported_functions_digest/0" do
    setup do
      init(nil)
      :ok
    end

    test "returns the digest of the ported functions the build's runtime defines" do
      assert lookup_ported_functions_digest() == "0011223344556677"
    end
  end

  describe "lookup_term/1" do
    setup do
      init(nil)
      :ok
    end

    test "term holding an exported regex" do
      {:ok, exported} = :re.compile("a", [:export])

      assert lookup_term(%{a: [exported]}) == ["IIIIIIII"]
    end

    test "term holding a map with a module under :__struct__ among other keys" do
      assert lookup_term(%{a: %{:__struct__ => KeyError, "b" => 1}}) == [
               "DDDDDDDD",
               "EEEEEEEE",
               "GGGGGGGG"
             ]
    end

    test "term holding a module that is no struct type" do
      assert lookup_term(%{calendar: Calendar.ISO}) == []
    end

    # The module can come in the exception's own fields, like the term a KeyError is about.
    test "term holding an exception and, inside it, its module" do
      assert lookup_term(%KeyError{key: :a, term: KeyError}) == [
               "DDDDDDDD",
               "EEEEEEEE",
               "FFFFFFFF",
               "GGGGGGGG"
             ]
    end

    # The chunks of blame/2 leave out what the type's own chunks hold, so both come.
    test "term holding an exception, without the chunks of exception/1" do
      assert lookup_term(%KeyError{key: :a}) == ["DDDDDDDD", "EEEEEEEE", "GGGGGGGG"]
    end

    test "term holding an exception at a depth" do
      assert lookup_term({:error, [%{reason: %KeyError{key: :a}}]}) == [
               "DDDDDDDD",
               "EEEEEEEE",
               "GGGGGGGG"
             ]
    end

    test "term holding an exception of a type whose only chunk is of exception/1" do
      assert lookup_term(%File.Error{reason: :enoent}) == []
    end

    test "term holding a struct of a type that has no chunk" do
      assert lookup_term(1..3) == []
    end

    test "term holding no struct and no module" do
      assert lookup_term(%{a: [1, {:b, "c"}]}) == []
    end

    # Client code can build a struct of the type from the module alone.
    test "term holding the module of a type that has chunks" do
      assert lookup_term(%{type: Date}) == ["BBBBBBBB", "CCCCCCCC"]
    end

    # Client code can raise a new exception from the module, which calls exception/1.
    test "term holding the module of an exception" do
      assert lookup_term(%{error_module: KeyError}) == [
               "DDDDDDDD",
               "EEEEEEEE",
               "FFFFFFFF",
               "GGGGGGGG"
             ]
    end

    test "term holding the module of an exception as a map key" do
      assert lookup_term(%{File.Error => 1}) == ["HHHHHHHH"]
    end

    test "term holding the module of an exception next to an exception of the type" do
      digests = ["DDDDDDDD", "EEEEEEEE", "FFFFFFFF", "GGGGGGGG"]

      assert lookup_term([KeyError, %KeyError{key: :a}]) == digests
      assert lookup_term([%KeyError{key: :a}, KeyError]) == digests
    end

    test "term holding the module of an exception whose only chunk is of exception/1" do
      assert lookup_term(File.Error) == ["HHHHHHHH"]
    end

    # OTP 28 has no native records.
    if String.to_integer(System.otp_release()) >= 29 do
      test "term holding a native record that an exception's module defines" do
        record = :records.create(KeyError, :info, [module: File.Error], %{is_exported: true})

        assert lookup_term(record) == ["DDDDDDDD", "EEEEEEEE", "GGGGGGGG", "HHHHHHHH"]
      end
    end

    test "term holding the modules of two types that share a chunk" do
      assert lookup_term([Date, Time]) == ["AAAAAAAA", "BBBBBBBB", "CCCCCCCC"]
    end

    test "term holding structs of a type that has chunks" do
      assert lookup_term([~D[2026-10-05], ~D[2026-10-06]]) == [
               "BBBBBBBB",
               "CCCCCCCC"
             ]
    end

    test "term holding structs of two types that share a chunk" do
      assert lookup_term(%{date: ~D[2026-10-05], times: [~T[12:34:56]]}) == [
               "AAAAAAAA",
               "BBBBBBBB",
               "CCCCCCCC"
             ]
    end
  end

  describe "lookup_type/1" do
    setup do
      init(nil)
      :ok
    end

    test "type entry exists" do
      assert lookup_type(Date) == ["BBBBBBBB", "CCCCCCCC"]
    end

    test "type entry doesn't exist" do
      assert lookup_type(Range) == []
    end
  end

  # The structs are ranges, which hold no module but their own. A date holds its calendar's too.
  describe "named_modules/1" do
    test "atom that is no module's name" do
      assert named_modules(:ok) == MapSet.new()
    end

    test "exported regex" do
      {:ok, exported} = :re.compile("a", [:export])

      assert named_modules(exported) == MapSet.new([Regex])
    end

    test "improper list" do
      assert named_modules([1..2 | Date]) == MapSet.new([Date, Range])
    end

    test "list" do
      assert named_modules([1..2, 1, Date]) == MapSet.new([Date, Range])
    end

    test "map key" do
      assert named_modules(%{Date => 1, (1..2) => 2}) == MapSet.new([Date, Range])
    end

    test "map value" do
      assert named_modules(%{a: Date, b: 1..2}) == MapSet.new([Date, Range])
    end

    test "module" do
      assert named_modules(Date) == MapSet.new([Date])
    end

    test "module that is no struct type" do
      assert named_modules(Calendar.ISO) == MapSet.new([Calendar.ISO])
    end

    test "no struct and no module" do
      assert named_modules(%{a: [1, {:b, "c"}], d: 2.0, e: nil, f: true}) == MapSet.new()
    end

    test "struct" do
      assert named_modules(1..2) == MapSet.new([Range])
    end

    test "struct field" do
      assert named_modules(Date.range(~D[2026-10-05], ~D[2026-10-06])) ==
               MapSet.new([Calendar.ISO, Date, Date.Range])
    end

    test "struct in a list in a map in a struct" do
      term = MapSet.new([%{a: [1..2]}])

      assert named_modules(term) == MapSet.new([MapSet, Range])
    end

    # OTP 28 has no native records.
    if String.to_integer(System.otp_release()) >= 29 do
      test "native record" do
        record =
          :records.create(Date, :span, [from: 1..2, calendar: Calendar.ISO], %{
            is_exported: true
          })

        assert named_modules(record) == MapSet.new([Calendar.ISO, Date, Range])
      end
    end

    test "the same module more than once" do
      assert named_modules({1..2, [3..4], Range}) == MapSet.new([Range])
    end

    test "tuple" do
      assert named_modules({1..2, 1, Date}) == MapSet.new([Date, Range])
    end

    test "value an anonymous function captures" do
      range = 1..2

      assert named_modules(fn -> {range, Date} end) == MapSet.new()
    end
  end

  describe "reload/0" do
    setup do
      ChunkRegistry.start_link([])
      :ok
    end

    test "replaces a stale value" do
      ets_table_name = ChunkRegistryStub.ets_table_name()
      ETS.put(ets_table_name, {:page, :module_a}, [])

      reload()

      assert ETS.get_all(ets_table_name) == @items
    end

    test "removes a key the data no longer holds" do
      ets_table_name = ChunkRegistryStub.ets_table_name()
      ETS.put(ets_table_name, :dummy_key, :dummy_value)

      reload()

      assert ETS.get_all(ets_table_name) == @items
    end
  end

  test "start_link/1" do
    assert {:ok, pid} = ChunkRegistry.start_link([])
    assert is_pid(pid)
    assert ets_table_exists?(ChunkRegistryStub.ets_table_name())
  end
end
