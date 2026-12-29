defmodule Hologram.Compiler.ServerOnlyFunctionsTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Compiler.ServerOnlyFunctions

  alias Hologram.Commons.PLT
  alias Hologram.Reflection
  alias Hologram.Test.EctoRepo

  @repo_attributes [behaviour: [Ecto.Repo]]

  defp build_module_info_plt(modules) do
    items =
      Enum.map(modules, fn module ->
        beam_path = :code.which(module)
        {module, Reflection.beam_info(beam_path)}
      end)

    PLT.start(items: items)
  end

  defp exports(module) do
    Code.ensure_loaded!(module)
    module.module_info(:exports)
  end

  defp list_repo_functions do
    list_module_functions(EctoRepo, exports(EctoRepo), @repo_attributes)
  end

  describe "ecto_repo?/2" do
    test "repo" do
      assert ecto_repo?([__adapter__: 0, all: 2], behaviour: [GenServer, Ecto.Repo])
    end

    test "module without the behaviour" do
      refute ecto_repo?([__adapter__: 0, all: 2], behaviour: [GenServer])
    end

    test "module without attributes" do
      refute ecto_repo?([__adapter__: 0, all: 2], [])
    end

    test "module without an adapter" do
      refute ecto_repo?([all: 2], @repo_attributes)
    end
  end

  describe "list/1" do
    test "Erlang module" do
      mfas = list(nil)

      assert {:gen_tcp, :connect, 3} in mfas
      assert {:ssl, :connect, 3} in mfas
    end

    test "exempt function" do
      refute {:ssl, :format_error, 1} in list(nil)
    end

    test "private function" do
      refute {:ssl, :do_format_error, 1} in list(nil)
    end

    test "Erlang module that isn't installed" do
      refute Code.ensure_loaded?(:cowboy)

      mfas = list(nil)
      refute Enum.any?(mfas, &match?({:cowboy, _function, _arity}, &1))
    end

    test "Elixir modules and Ecto repos in the PLT" do
      mfas =
        [EctoRepo, Enum, Postgrex, Postgrex.Error]
        |> build_module_info_plt()
        |> list()

      assert {EctoRepo, :all, 1} in mfas
      assert {Postgrex, :query, 3} in mfas
      refute {EctoRepo, :config, 0} in mfas

      elixir_modules =
        mfas
        |> Enum.map(&elem(&1, 0))
        |> Enum.uniq()
        |> Enum.filter(&Reflection.alias?/1)
        |> Enum.sort()

      assert elixir_modules == [EctoRepo, Postgrex]
    end

    test "no PLT" do
      mfas = list(nil)
      refute Enum.any?(mfas, fn {module, _function, _arity} -> Reflection.alias?(module) end)
    end

    test "PLT entries without the keys" do
      items =
        Enum.map([EctoRepo, Postgrex], fn module ->
          info =
            module
            |> :code.which()
            |> Reflection.beam_info()
            |> Map.drop([:ecto_repo?, :server_only_functions])

          {module, info}
        end)

      plt = PLT.start(items: items)

      assert list(plt) == list(nil)
    end
  end

  test "list_erlang_mfas/0" do
    mfas = list_erlang_mfas()

    modules =
      mfas
      |> Enum.map(fn {module, _function, _arity} -> module end)
      |> Enum.uniq()

    assert modules == [:gen_sctp, :gen_tcp, :gen_udp, :socket, :ssl]
    assert {:gen_tcp, :connect, 3} in mfas
    assert mfas == Enum.sort(mfas)
  end

  describe "list_module_functions/3" do
    test "Erlang module" do
      assert list_module_functions(:gen_sctp, [open: 0, error_string: 1, module_info: 0], []) ==
               [open: 0]
    end

    test "Elixir module" do
      exports = [
        "MACRO-__using__": 2,
        __info__: 1,
        __struct__: 0,
        __struct__: 1,
        behaviour_info: 1,
        child_spec: 2,
        execute: 4,
        module_info: 0,
        module_info: 1,
        close: 2
      ]

      assert list_module_functions(DBConnection, exports, []) == [
               child_spec: 2,
               close: 2,
               execute: 4
             ]
    end

    test "exempt helpers of DBConnection" do
      functions = list_module_functions(DBConnection, exports(DBConnection), [])

      assert {:start_link, 2} in functions
      refute {:available_connection_options, 0} in functions
      refute {:available_start_options, 0} in functions
    end

    test "exempt helpers of Postgrex.ReplicationConnection" do
      functions =
        list_module_functions(
          Postgrex.ReplicationConnection,
          exports(Postgrex.ReplicationConnection),
          []
        )

      assert {:start_link, 3} in functions
      refute {:decode_lsn, 1} in functions
      refute {:encode_lsn, 1} in functions
    end

    test "every exempt helper exists" do
      assert [error_string: 1] -- exports(:gen_sctp) == []

      ssl_helpers = [format_error: 1, str_to_suite: 1, suite_to_openssl_str: 1, suite_to_str: 1]
      assert ssl_helpers -- exports(:ssl) == []

      db_connection_helpers = [available_connection_options: 0, available_start_options: 0]
      assert db_connection_helpers -- exports(DBConnection) == []

      assert [decode_lsn: 1, encode_lsn: 1] -- exports(Postgrex.ReplicationConnection) == []
    end

    test "module that isn't listed" do
      assert list_module_functions(Enum, exports(Enum), []) == []
      assert list_module_functions(Postgrex.Error, exports(Postgrex.Error), []) == []
    end

    test "database functions of an Ecto repo" do
      functions = list_repo_functions()

      expected = [
        aggregate: 2,
        aggregate: 3,
        aggregate: 4,
        all: 1,
        all: 2,
        query: 1,
        start_link: 0,
        to_sql: 2
      ]

      assert expected -- functions == []
    end

    test "other functions of an Ecto repo" do
      assert Enum.sort(exports(EctoRepo) -- list_repo_functions()) == [
               __adapter__: 0,
               __info__: 1,
               child_spec: 1,
               config: 0,
               default_options: 1,
               get_dynamic_repo: 0,
               load: 2,
               module_info: 0,
               module_info: 1,
               prepare_query: 3,
               prepare_transaction: 2,
               put_dynamic_repo: 1,
               start_for_test!: 0,
               start_for_test!: 1
             ]
    end

    test "app's own rollback/0 in an Ecto repo" do
      exports = [__adapter__: 0, rollback: 0, rollback: 1]

      assert list_module_functions(MyRepo, exports, @repo_attributes) == [rollback: 1]
    end

    test "app's own function with the name of a write in a read-only Ecto repo" do
      exports = [__adapter__: 0, all: 1, all: 2, insert: 1]

      assert list_module_functions(MyRepo, exports, @repo_attributes) == [all: 1, all: 2]
    end

    test "Ecto repo named without the Elixir prefix" do
      assert list_module_functions(:my_repo, [__adapter__: 0, all: 2], @repo_attributes) == []
    end

    test "Ecto repo without a SQL adapter" do
      exports = [__adapter__: 0, all: 2, explain: 2, query: 1, to_sql: 2]

      assert list_module_functions(MyRepo, exports, @repo_attributes) == [all: 2]
    end
  end
end
