defmodule Hologram.Runtime.ClientTermTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Runtime.ClientTerm

  alias Hologram.Entity.Metadata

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

    test "other map" do
      map = %{claim: :trust, stamp: 1}

      assert sanitize(map) == map
    end

    test "other struct" do
      struct = %Version{major: 1, minor: 2, patch: 3}

      assert sanitize(struct) == struct
    end
  end
end
