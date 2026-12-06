defmodule Hologram.DBReadTest do
  use Hologram.Test.FixtureDatabaseCase, async: true

  import Hologram.Query
  import Hologram.Test, only: [as_user: 2]

  alias Hologram.Auth
  alias Hologram.Auth.Context
  alias Hologram.DatabaseError
  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.Entity
  alias Hologram.MisuseError
  alias Hologram.Query.Placeholder
  alias Hologram.Query.Stage
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module15
  alias Hologram.Test.Fixtures.Entity.Module16
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module25
  alias Hologram.Test.Fixtures.Entity.Module28
  alias Hologram.Test.Fixtures.Policy.Module1, as: PolicyModule1
  alias Hologram.Test.Fixtures.Policy.Module2, as: PolicyModule2
  alias Hologram.Test.Fixtures.Policy.Module3, as: PolicyModule3
  alias Hologram.Test.Fixtures.Policy.Module33, as: PolicyModule33
  alias Hologram.Test.Fixtures.Policy.Module6, as: PolicyModule6
  alias Hologram.Test.Fixtures.Policy.Module68, as: LoggedInNote
  alias Hologram.Test.Fixtures.Policy.Module69, as: LoggedInOrPublicNote

  defp create_module_2_entity(values) do
    values
    |> Module2.new()
    |> DB.create!()
  end

  defp create_policy_module_2_entity do
    DB.create!(PolicyModule2.new())
  end

  defp create_secret do
    %{label: "Report", token: "tok_R4mQ"}
    |> Module15.new()
    |> DB.create!()
  end

  defp create_user(email) do
    %{email: email}
    |> Module14.new()
    |> DB.create!()
  end

  @server_only_refusal "DB.read can't answer the query: it filters or sorts on server_only attributes (Hologram.Test.Fixtures.Entity.Module15 :token) - the client never holds those values, so it could not evaluate the reference locally. Drop the reference, or read the rows in init/3 or a command, through the trusted backend API."

  describe "read/1" do
    # A session's user id may be any string, integer or atom but true and false, and one that isn't
    # an id Hologram generates names no user entity, so it reads what a visitor reads.
    test "reads under a session user id Hologram doesn't generate as a visitor would" do
      user = create_user("db_read_foreign_id@example.com")

      %{author_id: user.id}
      |> PolicyModule6.new()
      |> DB.create!()

      shared_entity =
        %{shared: true}
        |> PolicyModule6.new()
        |> DB.create!()

      for session_user_id <- [Entity.id_to_uuid(user.id), "abc", 7] do
        ids =
          Context.with_actor(session_user_id, fn ->
            PolicyModule6
            |> DB.read()
            |> Enum.map(& &1.id)
          end)

        assert ids == [shared_entity.id]
      end
    end

    test "reads what the rules give a visitor in a signed-out session" do
      user = create_user("db_read_signed_out@example.com")

      %{author_id: user.id}
      |> PolicyModule6.new()
      |> DB.create!()

      shared_entity =
        %{shared: true}
        |> PolicyModule6.new()
        |> DB.create!()

      ids =
        as_user(nil, fn ->
          PolicyModule6
          |> DB.read()
          |> Enum.map(& &1.id)
        end)

      assert ids == [shared_entity.id]
    end

    test "counts only what the rules give a visitor in a signed-out session" do
      user = create_user("db_read_signed_out_count@example.com")

      %{author_id: user.id}
      |> PolicyModule6.new()
      |> DB.create!()

      %{shared: true}
      |> PolicyModule6.new()
      |> DB.create!()

      count =
        as_user(nil, fn ->
          PolicyModule6
          |> count()
          |> DB.read()
        end)

      assert count == 1
    end

    test "reads the rows of a logged_in() rule as a user and none as a visitor" do
      user = create_user("db_read_logged_in@example.com")
      entity = DB.create!(LoggedInNote.new())

      ids =
        as_user(user, fn ->
          LoggedInNote
          |> DB.read()
          |> Enum.map(& &1.id)
        end)

      assert ids == [entity.id]
      assert as_user(nil, fn -> DB.read(LoggedInNote) end) == []
    end

    test "reads the rows an alternative of logged_in() holds for as a visitor" do
      user = create_user("db_read_logged_in_or_public@example.com")

      private_entity =
        %{public: false}
        |> LoggedInOrPublicNote.new()
        |> DB.create!()

      public_entity =
        %{public: true}
        |> LoggedInOrPublicNote.new()
        |> DB.create!()

      user_ids =
        as_user(user, fn ->
          LoggedInOrPublicNote
          |> DB.read()
          |> Enum.map(& &1.id)
          |> Enum.sort()
        end)

      visitor_ids =
        as_user(nil, fn ->
          LoggedInOrPublicNote
          |> DB.read()
          |> Enum.map(& &1.id)
        end)

      assert user_ids == Enum.sort([private_entity.id, public_entity.id])
      assert visitor_ids == [public_entity.id]
    end

    test "reads past the rules with trust in a signed-out session" do
      entity = create_policy_module_2_entity()

      results =
        as_user(nil, fn ->
          PolicyModule2
          |> trust()
          |> DB.read()
        end)

      assert unnumbered(results) == [entity]
    end

    test "reads raw with no session" do
      entity = create_policy_module_2_entity()

      assert unnumbered(DB.read(PolicyModule2)) == [entity]
    end

    test "counts only the rows the acting user may read" do
      user = create_user("db_read_count@example.com")
      granted_entity = create_policy_module_2_entity()
      create_policy_module_2_entity()

      Auth.grant_role(user, :member, granted_entity)

      count =
        as_user(user, fn ->
          PolicyModule2
          |> count()
          |> DB.read()
        end)

      assert count == 1
    end

    test "filters an include's rows by the target type's read policies" do
      user = create_user("db_read_include@example.com")

      public_child =
        %{public: true}
        |> PolicyModule1.new()
        |> DB.create!()

      private_child =
        %{public: false}
        |> PolicyModule1.new()
        |> DB.create!()

      source = DB.create!(PolicyModule3.new())

      source
      |> add_relationship(:children, public_child.id)
      |> add_relationship(:children, private_child.id)
      |> DB.update!()

      results =
        as_user(user, fn ->
          PolicyModule3
          |> include(children)
          |> DB.read()
        end)

      assert [%PolicyModule3{children: [%PolicyModule1{id: child_id}]}] = results
      assert child_id == public_child.id
    end

    test "filters the rows by the acting user's read policies" do
      user = create_user("db_read_filter@example.com")
      granted_entity = create_policy_module_2_entity()
      create_policy_module_2_entity()

      Auth.grant_role(user, :member, granted_entity)

      results = as_user(user, fn -> DB.read(PolicyModule2) end)

      assert [%PolicyModule2{id: id}] = results
      assert id == granted_entity.id
    end

    test "reads a set query and returns entity structs" do
      create_module_2_entity(a: true, c: "bbb")
      create_module_2_entity(a: false, c: "aaa")

      results =
        Module2
        |> sort(c)
        |> DB.read()

      assert [%Module2{c: "aaa"}, %Module2{c: "bbb"}] = results
    end

    test "reads a bare entity type as the whole set" do
      create_module_2_entity(a: true, c: "some text")

      assert [%Module2{c: "some text"}] = DB.read(Module2)
    end

    test "reads a single-result query" do
      created_entity = create_module_2_entity(a: true, c: "some text")

      found_entity =
        Module2
        |> filter(id: ^created_entity.id)
        |> one()
        |> DB.read()

      assert found_entity.id == created_entity.id

      missing_entity =
        Module2
        |> filter(id: ^Entity.generate_id())
        |> one()
        |> DB.read()

      assert missing_entity == nil
    end

    test "reads a single-result query as nil for a row the acting user may not read" do
      user = create_user("db_read_single@example.com")
      entity = create_policy_module_2_entity()

      hidden_entity =
        as_user(user, fn ->
          PolicyModule2
          |> filter(id: ^entity.id)
          |> one()
          |> DB.read()
        end)

      assert hidden_entity == nil

      Auth.grant_role(user, :member, entity)

      readable_entity =
        as_user(user, fn ->
          PolicyModule2
          |> filter(id: ^entity.id)
          |> one()
          |> DB.read()
        end)

      assert readable_entity.id == entity.id
    end

    test "reads a counting query" do
      create_module_2_entity(a: true, c: "x")
      create_module_2_entity(a: true, c: "y")
      create_module_2_entity(a: false, c: "z")

      count =
        Module2
        |> filter(a: true)
        |> count()
        |> DB.read()

      assert count == 2
    end

    test "reads a trusted query raw under an acting user" do
      user = create_user("db_read_trusted@example.com")
      create_policy_module_2_entity()
      create_policy_module_2_entity()

      trusted_results =
        as_user(user, fn ->
          PolicyModule2
          |> trust()
          |> DB.read()
        end)

      untrusted_results = as_user(user, fn -> DB.read(PolicyModule2) end)

      assert length(trusted_results) == 2
      assert untrusted_results == []
    end

    # Pins that no actor is the trusted tier rather than an anonymous session: the anonymous
    # semantics drop actor-gated rules, so PolicyModule2's "allow :read, to: :member" would
    # grant nothing and this would read [].
    test "reads every row without an acting user" do
      create_policy_module_2_entity()
      create_policy_module_2_entity()

      assert length(DB.read(PolicyModule2)) == 2
    end

    test "raises on a query term containing placeholders" do
      expected_msg =
        "cannot run a query term holding the placeholder :min_b - a placeholder only stands in for a pinned value while the build checks a query, so a query that runs holds its values: build the term from the values themselves"

      assert_error MisuseError, expected_msg, fn ->
        Module2
        |> filter(b >= ^%Placeholder{name: :min_b})
        |> DB.read()
      end
    end

    test "raises on a query term ordered by a placeholder" do
      expected_msg =
        "cannot run a query term holding the placeholder :sort - a placeholder only stands in for a pinned value while the build checks a query, so a query that runs holds its values: build the term from the values themselves"

      assert_error MisuseError, expected_msg, fn ->
        Module2
        |> sort(^%Placeholder{name: :sort})
        |> DB.read()
      end
    end

    test "raises on a derived field's query" do
      expected_msg =
        "cannot read a derived field's query on its own - it reads channel.messages of a Hologram.Test.Fixtures.Entity.Module28 row, so it is read through the derived field"

      assert_error MisuseError, expected_msg, fn ->
        Module28
        |> Stage.sourced([:channel, :messages])
        |> DB.read()
      end
    end

    test "raises on a filter on a server-only attribute while rendering" do
      create_secret()

      query = filter(Module15, token == "tok_R4mQ")

      assert [%Module15{token: "tok_R4mQ"}] = DB.read(query)

      assert_error MisuseError, @server_only_refusal, fn ->
        Context.in_render(fn -> DB.read(query) end)
      end
    end

    test "raises on a trusted filter on a server-only attribute while rendering" do
      create_secret()

      query =
        Module15
        |> filter(token == "tok_R4mQ")
        |> trust()

      assert [%Module15{token: "tok_R4mQ"}] = DB.read(query)

      assert_error MisuseError, @server_only_refusal, fn ->
        Context.in_render(fn -> DB.read(query) end)
      end
    end

    test "raises on a count of rows filtered on a server-only attribute while rendering" do
      create_secret()

      query =
        Module15
        |> filter(token == "tok_R4mQ")
        |> count()

      assert DB.read(query) == 1

      assert_error MisuseError, @server_only_refusal, fn ->
        Context.in_render(fn -> DB.read(query) end)
      end
    end

    test "raises on a sort on a server-only attribute while rendering" do
      create_secret()

      query = sort(Module15, token)

      assert [%Module15{token: "tok_R4mQ"}] = DB.read(query)

      assert_error MisuseError, @server_only_refusal, fn ->
        Context.in_render(fn -> DB.read(query) end)
      end
    end

    test "raises on a server-only attribute a path leads to while rendering" do
      query = filter(Module25, g.token == "tok_R4mQ")

      assert DB.read(query) == []

      assert_error MisuseError, @server_only_refusal, fn ->
        Context.in_render(fn -> DB.read(query) end)
      end
    end

    # An include holds no filter of its own, so the term is put together by hand.
    test "raises on a server-only attribute an included term names while rendering" do
      query =
        Module16
        |> include(secrets)
        |> Stage.normalize()
        |> put_in([Access.key!(:include), :secrets, Access.key!(:sort)], [{:token, :asc}])

      assert DB.read(query) == []

      assert_error MisuseError, @server_only_refusal, fn ->
        Context.in_render(fn -> DB.read(query) end)
      end
    end

    test "reads a query naming no server-only attribute while rendering" do
      create_secret()

      [entity] = Context.in_render(fn -> DB.read(filter(Module15, label == "Report")) end)

      assert entity.label == "Report"
      assert Entity.server_only?(entity.token)
    end

    test "reads a type whose read rule names a server-only attribute while rendering" do
      vault =
        %{code: "s3cret", public: true}
        |> PolicyModule33.new()
        |> DB.create!()

      [entity] =
        as_user(nil, fn -> Context.in_render(fn -> DB.read(PolicyModule33) end) end)

      assert entity.id == vault.id
      assert Entity.server_only?(entity.code)
    end

    test "raises DatabaseError when the pool turns the checkout away" do
      error =
        assert_raise DatabaseError, fn -> run_on_refusing_pool(fn -> DB.read(Module2) end) end

      assert error.code == nil
      assert error.message =~ "connection not available"
    end

    test "raises DatabaseError when the pool turns the checkout away in a session" do
      error =
        assert_raise DatabaseError, fn ->
          run_on_refusing_pool(fn -> as_user(nil, fn -> DB.read(PolicyModule2) end) end)
        end

      assert error.code == nil
      assert error.message =~ "connection not available"
    end

    test "raises DatabaseError with the server's code and whole text" do
      error =
        assert_raise DatabaseError, fn ->
          DB.transaction(fn ->
            {:error, _error} = Connection.query("SELECT 1 / 0")
            {:ok, DB.read(Module2)}
          end)
        end

      assert error.code == :in_failed_sql_transaction

      assert error.message =~
               "ERROR 25P02 (in_failed_sql_transaction) current transaction is aborted, " <>
                 "commands ignored until end of transaction block\n\n    query: SELECT"
    end
  end

  describe "read/2" do
    test "reads a policied row without an acting user" do
      entity = create_policy_module_2_entity()

      assert unnumbered(DB.read(PolicyModule2, entity.id)) == entity
    end

    test "reads nil for a row the rules withhold from a signed-out session" do
      entity = create_policy_module_2_entity()

      assert as_user(nil, fn -> DB.read(PolicyModule2, entity.id) end) == nil
    end

    test "reads a row the rules give a visitor in a signed-out session" do
      entity =
        %{shared: true}
        |> PolicyModule6.new()
        |> DB.create!()

      assert unnumbered(as_user(nil, fn -> DB.read(PolicyModule6, entity.id) end)) == entity
    end

    test "reads nil for a row the acting user may not read" do
      user = create_user("db_read_by_id_hidden@example.com")
      entity = create_policy_module_2_entity()

      assert as_user(user, fn -> DB.read(PolicyModule2, entity.id) end) == nil
    end

    test "reads nil when no row has the id" do
      create_module_2_entity(a: true, c: "some text")

      assert DB.read(Module2, Entity.generate_id()) == nil
    end

    test "reads the row" do
      entity = create_module_2_entity(a: true, c: "some text")

      assert unnumbered(DB.read(Module2, entity.id)) == entity
    end

    test "reads the row the acting user may read" do
      user = create_user("db_read_by_id_readable@example.com")
      entity = create_policy_module_2_entity()

      Auth.grant_role(user, :member, entity)

      assert unnumbered(as_user(user, fn -> DB.read(PolicyModule2, entity.id) end)) == entity
    end

    test "raises on a non-canonical id" do
      user = create_user("db_read_by_id_invalid_id@example.com")

      expected_msg =
        ~s(invalid id "nope" - entity ids are strings of 22 base62 characters)

      assert_error MisuseError, expected_msg, fn -> DB.read(PolicyModule2, "nope") end

      assert_error MisuseError, expected_msg, fn ->
        as_user(user, fn -> DB.read(PolicyModule2, "nope") end)
      end
    end

    # A term reaches both branches the same way or it reaches neither: before this refusal the
    # no-actor branch raised KeyError and the acting-user branch answered nil, ignoring the mark
    # the term carries.
    test "raises on a query term" do
      user = create_user("db_read_by_id_term@example.com")
      entity = create_policy_module_2_entity()
      term = trust(PolicyModule2)

      expected_msg =
        "#{inspect(term)} is not an entity type module - a by-id read takes the entity type, a query term is read with read/1"

      assert_error MisuseError, expected_msg, fn -> DB.read(term, entity.id) end

      assert_error MisuseError, expected_msg, fn ->
        as_user(user, fn -> DB.read(term, entity.id) end)
      end
    end

    test "raises DatabaseError when the pool turns the checkout away" do
      error =
        assert_raise DatabaseError, fn ->
          run_on_refusing_pool(fn -> DB.read(Module2, Entity.generate_id()) end)
        end

      assert error.code == nil
      assert error.message =~ "connection not available"
    end
  end
end
