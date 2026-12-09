defmodule Hologram.Migration.CommentWrapperTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Migration.CommentWrapper

  alias Hologram.Migration

  # The rename question as the generator writes it, its long row on one line.
  @rename_question """
  update_entity_type MyApp.Task do
    # RESOLVE: :title disappeared from the attributes - :name appeared.
    # Write the ops that express what happened, then delete the resolve! line. API:
    #   rename_attribute :old, :new                - the column is renamed, its data kept
    #   delete_attribute :name                     - the column and its data are dropped
    #   delete_attribute :name, old_clients_get: <value or expression>  - the same, but tabs opened before the deploy keep working and get this, a constant or an expression over the row's other fields, with the rows it has no value for hidden from them if it was required
    #   add_attribute :name, :type, opts           - a new column, empty for existing rows
    # After a delete without old_clients_get, those tabs ask the user to reload.
    # Looks likely: rename_attribute :title, :name
    resolve! :attributes, deleted: [:title], added: [:name]
  end
  """

  # The text with LF line breaks, also where the test file is checked out with CRLF ones.
  defp text(string), do: normalize_newlines(string)

  test "a prose comment over the line length continues where its text starts, counted with the indentation" do
    source =
      text("""
      def f do
        # one two three four five
        # one two three four six
        :ok
      end
      """)

    assert wrap(source, 26) ==
             text("""
             def f do
               # one two three four
               # five
               # one two three four six
               :ok
             end
             """)
  end

  test "a short comment, code lines and a long string holding # stay as they are" do
    source =
      text("""
      # short
      x = "a string with # in it that runs well past the line length of this test"
      y = 1
      """)

    assert wrap(source, 30) == source
  end

  test "text that doesn't parse stays as it is" do
    source = text("# a comment well over the line length of this test\ndef f do\n")

    assert wrap(source, 20) == source
  end

  test "the rename question continues its rows at the padded description column" do
    assert wrap(text(@rename_question), 98) ==
             text("""
             update_entity_type MyApp.Task do
               # RESOLVE: :title disappeared from the attributes - :name appeared.
               # Write the ops that express what happened, then delete the resolve! line. API:
               #   rename_attribute :old, :new                - the column is renamed, its data kept
               #   delete_attribute :name                     - the column and its data are dropped
               #   delete_attribute :name, old_clients_get: <value or expression>  - the same, but tabs opened
               #                                                before the deploy keep working and get this, a
               #                                                constant or an expression over the row's other
               #                                                fields, with the rows it has no value for
               #                                                hidden from them if it was required
               #   add_attribute :name, :type, opts           - a new column, empty for existing rows
               # After a delete without old_clients_get, those tabs ask the user to reload.
               # Looks likely: rename_attribute :title, :name
               resolve! :attributes, deleted: [:title], added: [:name]
             end
             """)
  end

  test "the rename question indented by 4 wraps one word earlier" do
    source = text("defmodule M do\n" <> indent(@rename_question) <> "end\n")

    assert wrap(source, 98) ==
             text("""
             defmodule M do
               update_entity_type MyApp.Task do
                 # RESOLVE: :title disappeared from the attributes - :name appeared.
                 # Write the ops that express what happened, then delete the resolve! line. API:
                 #   rename_attribute :old, :new                - the column is renamed, its data kept
                 #   delete_attribute :name                     - the column and its data are dropped
                 #   delete_attribute :name, old_clients_get: <value or expression>  - the same, but tabs
                 #                                                opened before the deploy keep working and get
                 #                                                this, a constant or an expression over the
                 #                                                row's other fields, with the rows it has no
                 #                                                value for hidden from them if it was required
                 #   add_attribute :name, :type, opts           - a new column, empty for existing rows
                 # After a delete without old_clients_get, those tabs ask the user to reload.
                 # Looks likely: rename_attribute :title, :name
                 resolve! :attributes, deleted: [:title], added: [:name]
               end
             end
             """)
  end

  test "an unpadded list continues at its smallest description column" do
    source =
      text("""
      # Answer with one of:
      #   short_op  - a description that is long enough to wrap
      #   a_much_longer_op :arg  - another description that wraps too
      """)

    assert wrap(source, 50) ==
             text("""
             # Answer with one of:
             #   short_op  - a description that is long enough
             #               to wrap
             #   a_much_longer_op :arg  - another description
             #               that wraps too
             """)
  end

  test "a list whose description column leaves under 20 columns continues at the row indent + 4" do
    source =
      text("""
      #   a_long_operation_name :with, :arguments  - its description that wraps
      #   another_long_operation :with, :args      - fits
      """)

    assert wrap(source, 60) ==
             text("""
             #   a_long_operation_name :with, :arguments  - its
             #       description that wraps
             #   another_long_operation :with, :args      - fits
             """)
  end

  test "a list with no markers continues at the row indent + 4" do
    source =
      text("""
      #   delete_attribute :first_name_of_the_person, :last_name_of_the_person
      #   delete_attribute :age
      """)

    assert wrap(source, 50) ==
             text("""
             #   delete_attribute :first_name_of_the_person,
             #       :last_name_of_the_person
             #   delete_attribute :age
             """)
  end

  test "no break around a row's marker" do
    source =
      text("""
      #   op :one, :two  - desc
      #   x  - y
      """)

    assert wrap(source, 18) ==
             text("""
             #   op :one,
             #       :two  - desc
             #   x  - y
             """)
  end

  test "a padded row whose padding keeps it from fitting has its padding cut to two spaces" do
    source =
      text("""
      #   delete_role_grants()                       - every grant in the store is deleted
      #   op                                         - short
      """)

    assert wrap(source, 50) ==
             text("""
             #   delete_role_grants()  - every grant in the
             #       store is deleted
             #   op  - short
             """)
  end

  test "a padded row that fits with its padding keeps it" do
    source =
      text("""
      #   delete_role_grants()       - every grant in the store is deleted
      #   op                         - short
      """)

    assert wrap(source, 50) ==
             text("""
             #   delete_role_grants()       - every grant in
             #       the store is deleted
             #   op                         - short
             """)
  end

  test "no break before a word that is exactly a dash, in prose and in a row's description" do
    prose = text("# every row already holds a value - the apply refuses otherwise\n")

    assert wrap(prose, 34) ==
             text("""
             # every row already holds a
             # value - the apply refuses
             # otherwise
             """)

    row = text("#   op  - every row already holds a value - the apply refuses\n")

    assert wrap(row, 42) ==
             text("""
             #   op  - every row already holds a
             #         value - the apply refuses
             """)
  end

  test "a word longer than the room left overflows on its own line" do
    source = text("# a Very.Long.Module.Name.That.Cannot.Be.Split b\n")

    assert wrap(source, 20) ==
             text("""
             # a
             # Very.Long.Module.Name.That.Cannot.Be.Split
             # b
             """)
  end

  test "a first word longer than the line overflows on the first line" do
    source = text("  # Very.Long.Module.Name.That.Cannot.Be.Split and more\n")

    assert wrap(source, 20) ==
             text("""
               # Very.Long.Module.Name.That.Cannot.Be.Split
               # and more
             """)
  end

  test "the result is formatted at its line length and wraps to itself" do
    opts = [line_length: 98, locals_without_parens: Migration.locals_without_parens()]
    wrapped = wrap(text(@rename_question), 98)

    assert IO.iodata_to_binary([Code.format_string!(wrapped, opts), "\n"]) == wrapped
    assert wrap(wrapped, 98) == wrapped
  end

  defp indent(string) do
    string
    |> String.split("\n")
    |> Enum.map_join("\n", fn
      "" -> ""
      line -> "  " <> line
    end)
  end
end
