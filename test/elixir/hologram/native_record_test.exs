defmodule Hologram.NativeRecordTest do
  use Hologram.Test.BasicCase, async: true

  # OTP 28 has no native records.
  if String.to_integer(System.otp_release()) >= 29 do
    import Hologram.NativeRecord

    # Field order not alphabetical on purpose.
    @pairs [y: "b", x: 1]

    describe "supported?/0" do
      test "native records are supported on OTP 29 and later" do
        require Hologram.NativeRecord

        assert supported?()
      end
    end

    describe "to_parts/1" do
      test "exported record, fields in declaration order" do
        record = :records.create(:nr, :point, @pairs, %{is_exported: true})

        assert to_parts(record) == {:nr, :point, true, @pairs}
      end

      test "unexported record" do
        record = :records.create(:nr, :point, @pairs, %{is_exported: false})

        assert to_parts(record) == {:nr, :point, false, @pairs}
      end

      test "empty record" do
        record = :records.create(:nr, :empty, [], %{is_exported: true})

        assert to_parts(record) == {:nr, :empty, true, []}
      end
    end

    describe "from_parts/4" do
      test "builds the record :records.create/4 builds" do
        assert from_parts(:nr, :point, false, @pairs) ===
                 :records.create(:nr, :point, @pairs, %{is_exported: false})
      end

      test "round trips with to_parts/1" do
        record = :records.create(:nr, :point, @pairs, %{is_exported: true})
        {module, name, exported?, pairs} = to_parts(record)

        assert from_parts(module, name, exported?, pairs) === record
      end

      test "empty record" do
        assert from_parts(:nr, :empty, true, []) ===
                 :records.create(:nr, :empty, [], %{is_exported: true})
      end
    end

    describe "map_values/2" do
      test "maps every value and keeps the definition" do
        record = :records.create(:nr, :point, [y: 2, x: 1], %{is_exported: false})

        assert map_values(record, &(&1 * 10)) ===
                 :records.create(:nr, :point, [y: 20, x: 10], %{is_exported: false})
      end

      test "empty record" do
        record = :records.create(:nr, :empty, [], %{is_exported: true})

        assert map_values(record, &(&1 * 10)) === record
      end
    end
  end
end
