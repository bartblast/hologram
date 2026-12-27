defmodule Hologram.Runtime.ClientTermTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Runtime.ClientTerm

  alias Hologram.Entity.Metadata
  alias Hologram.Test.Fixtures.Policy.Module1

  test "refuse_capture!/0" do
    assert_error Hologram.MisuseError,
                 "a function can't be sent to the server - send an atom instead and choose the function for it in the command",
                 fn -> refuse_capture!() end
  end

  describe "sanitize/1" do
    test "resets the claim and the stamp of entity metadata" do
      metadata = %Metadata{claim: :trust, stamp: 4_000_000_000_000_000}

      assert sanitize(metadata) == %Metadata{}
    end

    test "resets a client claim of entity metadata" do
      assert sanitize(%Metadata{claim: :client}) == %Metadata{}
    end

    test "keeps the other fields of entity metadata" do
      metadata = %Metadata{
        attribute_ops: %{priority: {:put, 7}, count: {:increment, 2}},
        claim: :trust,
        relationship_ops: %{{:tags, "abc"} => :add},
        revisions: %{priority: 3},
        stamp: 4_000_000_000_000_000,
        waiting: %{count: 5}
      }

      assert sanitize(metadata) == %Metadata{
               attribute_ops: %{priority: {:put, 7}, count: {:increment, 2}},
               relationship_ops: %{{:tags, "abc"} => :add},
               revisions: %{priority: 3},
               waiting: %{count: 5}
             }
    end

    test "entity metadata struct missing keys" do
      metadata = %{__struct__: Metadata, claim: :trust}

      assert sanitize(metadata) == %{__struct__: Metadata, claim: nil, stamp: nil}
    end

    test "Hologram.File struct" do
      assert_error Hologram.MisuseError,
                   "a %Hologram.File{} can't be sent to the server - a dropped file lives only in the browser, so handle the drop in an action",
                   fn -> sanitize(%Hologram.File{path: "/etc/passwd"}) end
    end

    test "Hologram.Query struct" do
      assert_error Hologram.MisuseError,
                   "a %Hologram.Query{} can't be sent to the server - send the values it is built from and build the query in the command",
                   fn -> sanitize(%Hologram.Query{entity: Module1, trust: true}) end
    end

    test "Hologram.Query struct missing keys" do
      assert_error Hologram.MisuseError,
                   "a %Hologram.Query{} can't be sent to the server - send the values it is built from and build the query in the command",
                   fn -> sanitize(%{__struct__: Hologram.Query, trust: true}) end
    end

    test "Hologram.Template.TrustedHTML struct" do
      assert_error Hologram.MisuseError,
                   "a %Hologram.Template.TrustedHTML{} can't be sent to the server - send the HTML as a string and mark it with trust_html/1 in the command, after sanitizing what users wrote",
                   fn -> sanitize(%Hologram.Template.TrustedHTML{html: "<b>x</b>"}) end
    end

    test "Hologram.Template.TrustedHTML struct missing keys" do
      assert_error Hologram.MisuseError,
                   "a %Hologram.Template.TrustedHTML{} can't be sent to the server - send the HTML as a string and mark it with trust_html/1 in the command, after sanitizing what users wrote",
                   fn -> sanitize(%{__struct__: Hologram.Template.TrustedHTML}) end
    end

    test "structs that read something the server holds" do
      modules = [
        DBConnection.PrepareStream,
        DBConnection.Stream,
        Ecto.Adapters.SQL.Stream,
        File.Stream,
        GenEvent.Stream,
        IO.Stream,
        Postgrex.Stream
      ]

      Enum.each(modules, fn module ->
        assert_error Hologram.MisuseError,
                     "a %#{inspect(module)}{} can't be sent to the server - it names something only the server can read, so send the data itself instead",
                     fn -> sanitize(%{__struct__: module}) end
      end)
    end

    test "other enumerable structs" do
      date_range = Date.range(~D[2026-01-01], ~D[2026-01-03])

      assert sanitize(1..10) == 1..10
      assert sanitize(date_range) == date_range
      assert sanitize(MapSet.new([1, 2])) == MapSet.new([1, 2])
    end

    test "other map" do
      map = %{claim: :trust, stamp: 1}

      assert sanitize(map) == map
    end

    test "other struct" do
      struct = %Version{major: 1, minor: 2, patch: 3}

      assert sanitize(struct) == struct
    end
  end

  describe "sanitize_deep/1" do
    setup do
      [forged: %Metadata{claim: :trust, stamp: 4_000_000_000_000_000, revisions: %{priority: 3}}]
    end

    test "entity metadata", %{forged: forged} do
      assert sanitize_deep(forged) == %Metadata{revisions: %{priority: 3}}
    end

    test "entity metadata inside an entity", %{forged: forged} do
      entity = %{Module1.new(priority: 5) | __meta__: forged}

      assert sanitize_deep(entity) == %{entity | __meta__: %Metadata{revisions: %{priority: 3}}}
    end

    test "map value", %{forged: forged} do
      assert sanitize_deep(%{a: forged}) == %{a: %Metadata{revisions: %{priority: 3}}}
    end

    test "map key", %{forged: forged} do
      assert sanitize_deep(%{forged => 1}) == %{%Metadata{revisions: %{priority: 3}} => 1}
    end

    test "struct field", %{forged: forged} do
      struct = %Version{major: forged, minor: 2, patch: 3}

      assert sanitize_deep(struct) == %Version{
               major: %Metadata{revisions: %{priority: 3}},
               minor: 2,
               patch: 3
             }
    end

    test "struct missing keys", %{forged: forged} do
      struct = %{__struct__: Version, major: forged}

      assert sanitize_deep(struct) == %{
               __struct__: Version,
               major: %Metadata{revisions: %{priority: 3}}
             }
    end

    test "list", %{forged: forged} do
      assert sanitize_deep([1, forged]) == [1, %Metadata{revisions: %{priority: 3}}]
    end

    test "improper list", %{forged: forged} do
      assert sanitize_deep([1 | forged]) == [1 | %Metadata{revisions: %{priority: 3}}]
    end

    test "tuple", %{forged: forged} do
      assert sanitize_deep({1, forged}) == {1, %Metadata{revisions: %{priority: 3}}}
    end

    if String.to_integer(System.otp_release()) >= 29 do
      test "native record value", %{forged: forged} do
        record = :records.create(:nr, :point, [x: forged, y: 2], %{is_exported: true})

        expected =
          :records.create(:nr, :point, [x: %Metadata{revisions: %{priority: 3}}, y: 2], %{
            is_exported: true
          })

        assert sanitize_deep(record) === expected
      end

      test "function inside a native record" do
        record = :records.create(:nr, :point, [x: fn x -> x end], %{is_exported: true})

        assert_error Hologram.MisuseError,
                     "a cookie can't hold a function - store the data it works on instead",
                     fn -> sanitize_deep(record) end
      end
    end

    test "other term" do
      assert sanitize_deep("abc") == "abc"
    end

    test "nested Hologram.Query struct" do
      assert_error Hologram.MisuseError,
                   "a %Hologram.Query{} can't be sent to the server - send the values it is built from and build the query in the command",
                   fn ->
                     sanitize_deep(%{a: [{%Hologram.Query{entity: Module1, trust: true}}]})
                   end
    end

    test "nested Hologram.File struct" do
      assert_error Hologram.MisuseError,
                   "a %Hologram.File{} can't be sent to the server - a dropped file lives only in the browser, so handle the drop in an action",
                   fn -> sanitize_deep([%Hologram.File{path: "/etc/passwd"}]) end
    end

    test "nested Hologram.Template.TrustedHTML struct" do
      assert_error Hologram.MisuseError,
                   "a %Hologram.Template.TrustedHTML{} can't be sent to the server - send the HTML as a string and mark it with trust_html/1 in the command, after sanitizing what users wrote",
                   fn -> sanitize_deep({%Hologram.Template.TrustedHTML{html: "<b>x</b>"}}) end
    end

    test "closure" do
      assert_error Hologram.MisuseError,
                   "a cookie can't hold a function - store the data it works on instead",
                   fn -> sanitize_deep(fn x -> x end) end
    end

    test "capture" do
      assert_error Hologram.MisuseError,
                   "a cookie can't hold a function - store the data it works on instead",
                   fn -> sanitize_deep(&String.upcase/1) end
    end

    test "function as a map key" do
      assert_error Hologram.MisuseError,
                   "a cookie can't hold a function - store the data it works on instead",
                   fn -> sanitize_deep(%{&String.upcase/1 => 1}) end
    end

    test "nested struct that reads something the server holds" do
      assert_error Hologram.MisuseError,
                   "a %File.Stream{} can't be sent to the server - it names something only the server can read, so send the data itself instead",
                   fn -> sanitize_deep(%{a: [%{__struct__: File.Stream, path: "a.txt"}]}) end
    end

    test "nested function" do
      assert_error Hologram.MisuseError,
                   "a cookie can't hold a function - store the data it works on instead",
                   fn -> sanitize_deep(%{a: [1 | {:ok, fn x -> x end}]}) end
    end
  end
end
