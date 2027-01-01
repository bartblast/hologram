defmodule Hologram.ExJsConsistency.Erlang.CodeServerTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/code_server_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.BytecodeRunner, only: [compile_erlang: 1]

  @moduletag :consistency

  @file_path ~c"/my_dir/code_server_test_module.beam"
  @missing_dir ~c"/code_server_test_missing_dir"
  @missing_module :code_server_test_missing
  @module :code_server_test_module

  defp call(request), do: :code_server.call(request)

  defp compile_module do
    compile_erlang("""
    -module(#{@module}).
    -export([value/0]).
    value() -> 1.
    """)
  end

  defp load_module do
    {:module, @module} = :code.load_binary(@module, @file_path, compile_module())
  end

  # Leaves the module with old code, which code:load_binary/3 would purge.
  defp load_module_twice do
    load_module()
    :code.purge(@module)
    {:module, @module} = :erlang.load_module(@module, compile_module())
  end

  setup do
    on_exit(fn ->
      :code.unstick_mod(@module)
      :code.purge(@module)
      :code.delete(@module)
      :code.purge(@module)
    end)
  end

  describe "call/1" do
    test "add_path" do
      assert call({:add_path, :last, @missing_dir, :nocache}) == {:error, :bad_directory}
    end

    test "add_paths" do
      assert call({:add_paths, :last, [@missing_dir], :nocache}) == :ok
    end

    test "all_loaded" do
      load_module()

      items = call(:all_loaded)

      assert List.keyfind(items, @module, 0) == {@module, @file_path}
      assert List.keyfind(items, :erlang, 0) == {:erlang, :preloaded}
      refute List.keyfind(items, @missing_module, 0)
    end

    test "clear_cache" do
      assert call(:clear_cache) == :ok
    end

    test "del_path" do
      assert call({:del_path, @missing_dir}) == false
      assert call({:del_path, @missing_module}) == false
    end

    test "del_path with a deeply nested name" do
      dir = Enum.reduce(1..50_000, @missing_dir, fn _index, acc -> [acc] end)

      assert call({:del_path, dir}) == false
    end

    test "del_paths" do
      assert call({:del_paths, [@missing_dir]}) == :ok
    end

    test "get_object_code" do
      assert call({:get_object_code, @missing_module}) == :error
    end

    test "get_object_code_for_loading" do
      load_module()

      assert call({:get_object_code_for_loading, @module}) == {:module, @module}
      assert call({:get_object_code_for_loading, @missing_module}) == {:error, :nofile}
    end

    @tag server_only: "the client has no code path, so it gives an empty one"
    test "get_path with the dirs of the code path" do
      assert [_dir | _rest] = call(:get_path)
    end

    test "purge" do
      load_module()
      assert call({:purge, @module}) == false

      load_module_twice()
      assert call({:purge, @module}) == false
      refute :erlang.check_old_code(@module)

      assert call({:purge, @missing_module}) == false
    end

    test "replace_path" do
      bad_directory = {:error, :bad_directory}
      bad_name = {:error, :bad_name}

      cases = [
        {:foo, ~c"/x/foo-1.2/ebin", bad_directory},
        {~c"foo", ~c"/x/foo-1.2", bad_directory},
        {:foo, ~c"/x/bar", bad_name},
        {:foo, :foo, bad_directory},
        {~c"", ~c"", bad_directory},
        {~c"/", ~c"/ebin", bad_directory},
        {:ebin, ~c"ebin", bad_directory},
        {:foo, ~c"/x//foo//", bad_directory},
        {:foo, [~c"/x/", :foo], bad_directory},
        {:a, ~c"/a/b/ebin/", bad_name},
        {:foo, ~c"-foo", bad_name},
        {[], ~c"/x/-foo", bad_directory},
        {[:foo], [:foo], bad_name},
        {:foo, [-1], bad_name},
        {:foo, [1.5], {:error, {:badarg, [:foo, [1.5]]}}},
        {:foo, [?f | :oo], {:error, {:badarg, [:foo, [?f | :oo]]}}},
        {1, ~c"foo", {:error, {:badarg, [1, ~c"foo"]}}}
      ]

      for {name, dir, expected} <- cases do
        assert call({:replace_path, name, dir, :nocache}) == expected
      end
    end

    test "set_path" do
      assert call({:set_path, [@missing_dir], :nocache}) == {:error, :bad_directory}
    end

    test "soft_purge" do
      load_module_twice()

      assert call({:soft_purge, @module}) == true
      refute :erlang.check_old_code(@module)

      assert call({:soft_purge, @missing_module}) == true
    end

    test "stick_dir and unstick_dir" do
      assert call({:stick_dir, @missing_dir}) == :error
      assert call({:unstick_dir, @missing_dir}) == :error
    end

    test "stick_mod and unstick_mod" do
      load_module()

      assert call({:stick_mod, @module}) == true
      assert :code_server.is_sticky(@module) == true

      assert call({:unstick_mod, @module}) == true
      assert :code_server.is_sticky(@module) == false

      assert call({:stick_mod, 1}) == true
      assert call({:unstick_mod, 1}) == true
    end

    test "where_is_file" do
      assert call({:where_is_file, ~c"code_server_test_missing.beam"}) == :non_existing
    end
  end

  describe "call/1, delete" do
    test "module that was never loaded" do
      assert call({:delete, @missing_module}) == false
    end

    test "loaded module" do
      load_module()

      assert call({:delete, @module}) == true
      refute :erlang.module_loaded(@module)
      assert :code_server.is_loaded(@module) == false
    end

    @tag :capture_log
    test "module with old code" do
      load_module_twice()

      assert call({:delete, @module}) == false
      assert :erlang.module_loaded(@module)
    end
  end

  describe "call/1, loading" do
    # Returns prepared code of the module, whose value/0 gives 2, and whose on_load function, if there's
    # one, has the given body.
    defp prepare(name \\ @module, on_load \\ nil) do
      on_load_source = if on_load, do: "-on_load(init/0).\ninit() -> #{on_load}.\n", else: ""

      binary =
        compile_erlang("-module(#{name}).\n-export([value/0]).\n#{on_load_source}value() -> 2.\n")

      :erlang.prepare_loading(name, binary)
    end

    # Returns prepared code of the module, whose on_load function calls the given function.
    defp prepare_calling(fun) do
      key = {__MODULE__, :on_load}
      :persistent_term.put(key, fun)
      on_exit(fn -> :persistent_term.erase(key) end)

      prepare(@module, "(persistent_term:get({'#{__MODULE__}', on_load}))()")
    end

    defp load(code, purge?, ensure_loaded?),
      do: call({:load_module, code, @module, @file_path, purge?, ensure_loaded?})

    defp finish(codes, ensure_loaded? \\ false) do
      items = for {name, code} <- codes, do: {name, {code, @file_path}}
      call({:finish_loading, items, ensure_loaded?})
    end

    defp value(module \\ @module), do: module.value()

    setup do
      on_exit(fn ->
        :code.purge(:code_server_test_other)
        :code.delete(:code_server_test_other)
        :code.purge(:code_server_test_other)
      end)
    end

    test "load_module, module that isn't loaded" do
      assert load(prepare(), false, false) == {:module, @module}
      assert value() == 2
      assert :code_server.is_loaded(@module) == {:file, @file_path}
    end

    @tag :capture_log
    test "load_module, replaces the loaded version, and purges the one before it when asked to" do
      load_module_twice()

      assert load(prepare(), false, false) == {:error, :not_purged}
      assert value() == 1

      assert load(prepare(), true, false) == {:module, @module}
      assert value() == 2
      assert :erlang.check_old_code(@module)
    end

    test "load_module, leaves a loaded module when it only has to be loaded" do
      load_module()

      assert load(prepare(), false, true) == {:module, @module}
      assert value() == 1
    end

    @tag :capture_log
    test "load_module, sticky module" do
      load_module()
      :code.stick_mod(@module)

      assert load(prepare(), false, false) == {:error, :sticky_directory}
      assert value() == 1

      # It has to be loaded for that.
      :erlang.delete_module(@module)
      assert load(prepare(), false, false) == {:module, @module}
    end

    test "load_module, on_load function that returns ok" do
      assert load(prepare(@module, "ok"), false, false) == {:module, @module}
      assert value() == 2
    end

    @tag :capture_log
    test "load_module, on_load function that returns another term or raises" do
      load_module()

      for on_load <- ["my_error", "error(my_error)"] do
        assert load(prepare(@module, on_load), false, false) == {:error, :on_load_failure}
        assert value() == 1
      end
    end

    test "load_module, on_load function that sends the caller an exit signal" do
      load_module()

      assert load(prepare(@module, "exit(self(), kill)"), false, false) ==
               {:error, :on_load_failure}

      assert value() == 1
    end

    @tag :capture_log
    test "load_module, caller that runs the purged code" do
      running_binary =
        compile_erlang("""
        -module(#{@module}).
        -export([run/2]).
        run(Pid, Fun) -> Pid ! running, receive load -> Fun(), ok end.
        """)

      for on_load <- [nil, "ok"] do
        :code.load_binary(@module, @file_path, running_binary)
        :code.purge(@module)
        code = prepare(@module, on_load)

        {pid, ref} =
          spawn_monitor(@module, :run, [self(), fn -> load(code, true, false) end])

        assert_receive :running, 5_000

        :erlang.load_module(@module, compile_module())
        send(pid, :load)

        assert_receive {:DOWN, ^ref, :process, ^pid, :killed}, 5_000
        wait_until(fn -> value() == 2 end)
      end
    end

    test "load_module, on_load function that asks for its module's object code" do
      pid = self()

      code =
        prepare_calling(fn ->
          send(pid, {:result, call({:get_object_code_for_loading, @module})})
          :ok
        end)

      assert load(code, false, false) == {:module, @module}
      assert_received {:result, {:error, :deadlock}}
    end

    test "load_module, new version of a loaded module whose on_load function is running" do
      load_module()
      pid = self()
      new_code = prepare()

      # The server looks for the running function first, also when the module only has to be loaded.
      code =
        prepare_calling(fn ->
          send(pid, {:results, Enum.map([false, true], &load(new_code, false, &1))})
          :ok
        end)

      assert load(code, false, false) == {:module, @module}
      assert_received {:results, [{:error, :deadlock}, {:error, :deadlock}]}
    end

    test "load_module, module whose on_load function is running" do
      pid = self()
      new_code = prepare()

      code =
        prepare_calling(fn ->
          send(pid, {:finish_result, finish([{@module, new_code}])})
          send(pid, {:result, load(new_code, false, false)})
          :ok
        end)

      assert load(code, false, false) == {:module, @module}
      assert_received {:finish_result, {:error, [{@module, :pending_on_load}]}}
      assert_received {:result, {:error, :deadlock}}
    end

    test "finish_loading, loads several modules" do
      load_module()

      codes = [
        {@module, prepare()},
        {:code_server_test_other, prepare(:code_server_test_other)}
      ]

      assert finish(codes) == :ok
      assert value() == 2
      assert value(:code_server_test_other) == 2
      assert :code_server.is_loaded(:code_server_test_other) == {:file, @file_path}
    end

    test "finish_loading, leaves loaded modules when they only have to be loaded" do
      load_module()

      codes = [
        {@module, prepare()},
        {:code_server_test_other, prepare(:code_server_test_other)}
      ]

      assert finish(codes, true) == :ok
      assert value() == 1
      assert value(:code_server_test_other) == 2
    end

    test "finish_loading, module with old code" do
      load_module_twice()

      codes = [
        {:code_server_test_other, prepare(:code_server_test_other)},
        {@module, prepare()}
      ]

      assert finish(codes) == {:error, [{@module, :not_purged}]}
      refute :erlang.module_loaded(:code_server_test_other)
    end

    test "finish_loading, sticky module" do
      load_module()
      :code.stick_mod(@module)

      assert finish([{@module, prepare()}]) == {:error, [{@module, :sticky_directory}]}
      assert value() == 1
    end
  end

  describe "call/1, dir" do
    test "lib_dir and priv_dir of an unknown app" do
      assert call({:dir, {:lib_dir, @missing_module}}) == {:error, :bad_name}
      assert call({:dir, {:lib_dir, @missing_module, :ebin}}) == {:error, :bad_name}
      assert call({:dir, {:priv_dir, @missing_module}}) == {:error, :bad_name}
    end

    test "the folders of the server" do
      root_dir = call({:dir, :root_dir})

      assert is_list(root_dir)
      assert is_list(call({:dir, :compiler_dir}))
      assert call({:dir, :lib_dir}) == root_dir ++ ~c"/lib"
    end

    test "unknown folder" do
      assert call({:dir, :my_dir}) == :"bad request to code"
    end
  end

  test "get_mode/0" do
    assert :code_server.get_mode() == :interactive
  end

  describe "is_loaded/1" do
    test "module that was never loaded" do
      assert :code_server.is_loaded(@missing_module) == false
    end

    test "loaded module" do
      load_module()

      assert :code_server.is_loaded(@module) == {:file, @file_path}
    end

    test "preloaded module" do
      assert :code_server.is_loaded(:erlang) == {:file, :preloaded}
    end

    test "module that erlang:delete_module/1 deleted" do
      load_module()
      :erlang.delete_module(@module)

      assert :code_server.is_loaded(@module) == {:file, @file_path}
    end

    test "not an atom" do
      assert :code_server.is_loaded(1) == false
    end
  end

  describe "is_sticky/1" do
    test "module of the server's own apps" do
      assert :code_server.is_sticky(:lists) == true
    end

    test "preloaded module" do
      assert :code_server.is_sticky(:erlang) == true
    end

    test "other module" do
      assert :code_server.is_sticky(Enum) == false
    end

    test "module that isn't loaded" do
      call({:stick_mod, @missing_module})
      result = :code_server.is_sticky(@missing_module)
      call({:unstick_mod, @missing_module})

      assert result == false
    end

    test "raises ArgumentError if the argument is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:code_server, :is_sticky, [1]}
    end
  end
end
