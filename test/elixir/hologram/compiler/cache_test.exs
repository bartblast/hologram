defmodule Hologram.Compiler.CacheTest do
  use Hologram.Test.BasicCase, async: false
  import Hologram.Compiler.Cache

  alias Hologram.Commons.PLT
  alias Hologram.Commons.SerializationUtils
  alias Hologram.Compiler.Cache
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.Tracer
  alias Hologram.Query.Placeholder
  alias Hologram.Reflection

  setup do
    stop_cache()
    on_exit(&stop_cache/0)
  end

  defp chunks_state_reading(js_inputs) do
    %{
      bundle_infos: %{MapSet.new([Date]) => %{digest: "c", js_inputs: js_inputs}},
      mfas_by_signature: %{MapSet.new([Date]) => []},
      modules: MapSet.new()
    }
  end

  defp data_layer_state do
    %{
      derived: %{definitions: %{}, read_modules: []},
      pages: %{
        Module2 => %{
          atoms: MapSet.new([:==, :a]),
          checks_permissions?: false,
          modules: MapSet.new([Module1, Module2]),
          query_chains: [
            %{
              final_sort?: true,
              line: 4,
              mfa: {Module2, :template, 0},
              root: Module1,
              start: Module1,
              steps: [{:filter, [[a: {:==, %Placeholder{name: :a}}]], 4}]
            }
          ],
          reads_session_user?: false
        }
      },
      sync_constants_js: "globalThis.Hologram.sync = null;"
    }
  end

  defp page_state_reading(js_inputs) do
    %{
      bundle_info: %{digest: "a", js_inputs: js_inputs},
      modules: MapSet.new(),
      shared_bundle_infos: %{}
    }
  end

  # Puts a value into every field the compile state dump holds.
  defp put_full_state do
    put_app_versions(hologram: "1.0.0")
    put_bundle_inputs(%{client_stacktraces?: true})

    put_chunks(%{
      bundle_infos: %{
        MapSet.new([Date]) => %{
          digest: "c",
          js_inputs: %{"/app/assets/js/chunk.mjs" => {:digest, 3}}
        }
      },
      mfas_by_signature: %{MapSet.new([Date]) => [{String.Chars.Date, :to_string, 1}]},
      modules: MapSet.new([String.Chars.Date])
    })

    put_data_layer(data_layer_state())
    put_encoding_inputs(%{async_mfas: MapSet.new(), client_stacktraces?: true})
    put_module_metadata(%{Module1 => %{app: :hologram}})

    put_page(
      Module1,
      %{
        bundle_info: %{digest: "a", js_inputs: %{"/app/assets/js/page.mjs" => {:digest, 1}}},
        modules: MapSet.new([Module1]),
        shared_bundle_infos: %{
          "key_1" => %{
            digest: "e",
            js_inputs: %{"/app/assets/js/shared.mjs" => {:digest, 5}}
          }
        }
      },
      [
        {Module1, :fun_1, 0}
      ]
    )

    put_pending_pages([Module2])

    put_runtime(%{
      app_versions: [hologram: "1.0.0"],
      bundle_info: %{digest: "b", js_inputs: %{"/app/assets/js/runtime.mjs" => {:digest, 2}}},
      error_bundle_info: %{
        digest: "d",
        js_inputs: %{"/app/assets/js/runtime_errors.mjs" => {:digest, 4}}
      },
      js_binding_modules: MapSet.new(),
      mfas: [{Module1, :fun_1, 0}],
      dynamic_calls: %{open: MapSet.new([{:__struct__, 0}])}
    })

    put_template_modules(%{Module1 => MapSet.new()})
    put_template_refs(%{Module1 => {:ref, :search, 0}})
  end

  # One put per field the compile state dump holds, each with a value the empty cache does not hold.
  defp put_new_values do
    [
      fn -> put_app_versions(hologram: "1.0.0") end,
      fn -> put_bundle_inputs(%{client_stacktraces?: true}) end,
      fn -> put_chunks(chunks_state_reading(%{})) end,
      fn -> put_data_layer(data_layer_state()) end,
      fn -> put_encoding_inputs(%{async_mfas: MapSet.new(), client_stacktraces?: true}) end,
      fn -> put_module_metadata(%{Module1 => %{app: :hologram}}) end,
      fn -> put_pending_pages([Module1]) end,
      fn ->
        put_runtime(%{
          app_versions: [],
          bundle_info: %{js_inputs: %{}},
          error_bundle_info: %{js_inputs: %{}},
          js_binding_modules: MapSet.new(),
          mfas: []
        })
      end,
      fn -> put_template_modules(%{Module1 => MapSet.new()}) end,
      fn -> put_template_refs(%{Module1 => {:ref, :search, 0}}) end
    ]
  end

  defp read_compile_state_dump(path) do
    path
    |> File.read!()
    |> SerializationUtils.deserialize(true)
  end

  defp runtime_state_reading(js_inputs, error_js_inputs \\ %{}) do
    %{
      app_versions: [],
      bundle_info: %{digest: "b", js_inputs: js_inputs},
      error_bundle_info: %{digest: "d", js_inputs: error_js_inputs},
      js_binding_modules: MapSet.new(),
      mfas: []
    }
  end

  defp stop_cache do
    if Process.whereis(Cache), do: GenServer.stop(Cache)
  end

  describe "clear_module_infos/0" do
    test "forgets the dump time and the editable modules, and keeps the module infos" do
      %{module_info_plt: module_info_plt} = get()
      PLT.put(module_info_plt, Module1, %{digest: "a"})
      put_module_infos({123, "t"}, MapSet.new([Module1]))

      assert clear_module_infos() == :ok

      assert %{
               dump_token: nil,
               dumped_at: nil,
               editable_modules: nil,
               module_info_plt: ^module_info_plt
             } = get()

      assert PLT.get(module_info_plt, Module1) == {:ok, %{digest: "a"}}
    end

    test "keeps the pending pages" do
      put_pending_pages([Module1])

      clear_module_infos()

      assert get().pending_pages == MapSet.new([Module1])
    end

    test "keeps the call graph and the IR PLT" do
      %{call_graph: call_graph, ir_plt: ir_plt} = get()
      CallGraph.add_vertex(call_graph, {Module1, :fun_1, 0})
      PLT.put(ir_plt, Module1, :ir_1)
      assert CallGraph.has_vertex?(call_graph, {Module1, :fun_1, 0})

      clear_module_infos()

      assert %{call_graph: ^call_graph, ir_plt: ^ir_plt} = get()
      assert CallGraph.has_vertex?(call_graph, {Module1, :fun_1, 0})
      assert PLT.get(ir_plt, Module1) == {:ok, :ir_1}
    end

    test "keeps the encoding inputs" do
      encoding_inputs = %{async_mfas: MapSet.new(), client_stacktraces?: true}
      put_encoding_inputs(encoding_inputs)

      clear_module_infos()

      assert %{encoding_inputs: ^encoding_inputs} = get()
    end

    test "keeps the module metadata" do
      module_metadata = %{Module1 => %{app: :hologram}}
      put_module_metadata(module_metadata)

      clear_module_infos()

      assert get().module_metadata == module_metadata
    end

    test "keeps the template modules" do
      template_modules = %{Module1 => MapSet.new([Module2])}
      put_template_modules(template_modules)

      clear_module_infos()

      assert get().template_modules == template_modules
    end

    test "keeps the template refs" do
      template_refs = %{Module1 => {:ref, :search, 0}}
      put_template_refs(template_refs)

      clear_module_infos()

      assert get().template_refs == template_refs
    end

    test "keeps the bundle inputs" do
      bundle_inputs = %{client_stacktraces?: true, esbuild_version: "1.2.3"}
      put_bundle_inputs(bundle_inputs)

      clear_module_infos()

      assert get().bundle_inputs == bundle_inputs
    end
  end

  describe "compile_started?" do
    test "is clear at first" do
      refute get().compile_started?
    end

    test "is set by mark_compile_started/0, which returns whether it was set" do
      refute mark_compile_started()
      assert get().compile_started?
      assert mark_compile_started()
    end

    test "is kept by clear_module_infos/0" do
      mark_compile_started()
      clear_module_infos()

      assert get().compile_started?
    end

    test "is cleared by reset/0" do
      mark_compile_started()
      reset()

      refute get().compile_started?
    end
  end

  describe "compile_state_changed?" do
    setup do
      dump_dir = Path.join([Reflection.tmp_dir(), "tests", "compiler", "cache", "changed"])
      clean_dir(dump_dir)

      [path: Path.join(dump_dir, "compile_state.bin")]
    end

    test "is clear at first" do
      refute get().compile_state_changed?
    end

    test "is set by a put of a value that differs from the kept one" do
      Enum.each(put_new_values(), fn put ->
        stop_cache()
        put.()

        assert get().compile_state_changed?
      end)
    end

    # 1 and 1.0 are different values in a derived field's definition.
    test "is set by a put of a value that differs only in a number's type, which replaces the kept one",
         %{path: path} do
      put_data_layer(%{derived: %{definitions: %{{Module1, :a} => {:value, 1}}}})
      dump_compile_state(path, false)

      put_data_layer(%{derived: %{definitions: %{{Module1, :a} => {:value, 1.0}}}})

      assert get().compile_state_changed?
      assert get().data_layer.derived.definitions[{Module1, :a}] === {:value, 1.0}
    end

    test "is left clear by a put of the value already kept", %{path: path} do
      Enum.each(put_new_values(), fn put -> put.() end)
      dump_compile_state(path, false)

      Enum.each(put_new_values(), fn put -> put.() end)

      refute get().compile_state_changed?
    end

    test "is set by put_page/3", %{path: path} do
      dump_compile_state(path, false)

      put_page(Module1, page_state_reading(%{}), [])

      assert get().compile_state_changed?
    end

    test "is set by delete_page/1", %{path: path} do
      dump_compile_state(path, false)

      delete_page(Module1)

      assert get().compile_state_changed?
    end

    test "is set by delete_pending_pages/1 of a pending page", %{path: path} do
      put_pending_pages([Module1])
      dump_compile_state(path, false)

      delete_pending_pages([Module1])

      assert get().compile_state_changed?
    end

    test "is left clear by delete_pending_pages/1 of a page that is not pending", %{path: path} do
      dump_compile_state(path, false)

      delete_pending_pages([Module1])

      refute get().compile_state_changed?
    end

    test "is set by forget_bundles/0", %{path: path} do
      dump_compile_state(path, false)

      forget_bundles()

      assert get().compile_state_changed?
    end

    test "is left clear by put_module_infos/2", %{path: path} do
      dump_compile_state(path, false)

      put_module_infos({123, "t"}, MapSet.new([Module1]))

      refute get().compile_state_changed?
    end

    test "is kept by clear_module_infos/0" do
      put_pending_pages([Module1])

      clear_module_infos()

      assert get().compile_state_changed?
    end
  end

  describe "delete_page/2" do
    test "forgets a kept page" do
      put_page(Module1, page_state_reading(%{}), [])

      assert delete_page(Module1) == :ok
      assert PLT.get(get().pages_plt, Module1) == :error
      assert PLT.get(get().page_mfas_plt, Module1) == :error
    end

    test "a page that was never kept" do
      assert delete_page(Module1) == :ok
    end
  end

  describe "delete_pending_pages/1" do
    test "forgets the given pages and keeps the rest" do
      put_pending_pages([Module1, Module2, Module3])

      assert delete_pending_pages([Module1, Module3]) == :ok
      assert get().pending_pages == MapSet.new([Module2])
    end

    test "a page that is not pending" do
      put_pending_pages([Module1])

      assert delete_pending_pages([Module2]) == :ok
      assert get().pending_pages == MapSet.new([Module1])
    end
  end

  describe "dump_compile_state/2" do
    setup do
      dump_dir =
        Path.join([Reflection.tmp_dir(), "tests", "compiler", "cache", "dump_compile_state_2"])

      clean_dir(dump_dir)

      [path: Path.join(dump_dir, "compile_state.bin")]
    end

    test "writes the kept state", %{path: path} do
      put_full_state()

      assert dump_compile_state(path, false) == :written

      assert read_compile_state_dump(path) ==
               {16,
                %{
                  app_versions: [hologram: "1.0.0"],
                  bundle_inputs: %{client_stacktraces?: true},
                  chunks: %{
                    bundle_infos: %{
                      MapSet.new([Date]) => %{
                        digest: "c",
                        js_inputs: %{"/app/assets/js/chunk.mjs" => {:digest, 3}}
                      }
                    },
                    mfas_by_signature: %{
                      MapSet.new([Date]) => [{String.Chars.Date, :to_string, 1}]
                    },
                    modules: MapSet.new([String.Chars.Date])
                  },
                  data_layer: data_layer_state(),
                  encoding_inputs: %{async_mfas: MapSet.new(), client_stacktraces?: true},
                  js_input_paths:
                    MapSet.new([
                      "/app/assets/js/chunk.mjs",
                      "/app/assets/js/page.mjs",
                      "/app/assets/js/runtime.mjs",
                      "/app/assets/js/runtime_errors.mjs",
                      "/app/assets/js/shared.mjs"
                    ]),
                  module_metadata: %{Module1 => %{app: :hologram}},
                  pages: %{
                    Module1 => %{
                      bundle_info: %{
                        digest: "a",
                        js_inputs: %{"/app/assets/js/page.mjs" => {:digest, 1}}
                      },
                      modules: MapSet.new([Module1]),
                      shared_bundle_infos: %{
                        "key_1" => %{
                          digest: "e",
                          js_inputs: %{"/app/assets/js/shared.mjs" => {:digest, 5}}
                        }
                      }
                    }
                  },
                  pending_pages: MapSet.new([Module2]),
                  runtime: %{
                    app_versions: [hologram: "1.0.0"],
                    bundle_info: %{
                      digest: "b",
                      js_inputs: %{"/app/assets/js/runtime.mjs" => {:digest, 2}}
                    },
                    error_bundle_info: %{
                      digest: "d",
                      js_inputs: %{"/app/assets/js/runtime_errors.mjs" => {:digest, 4}}
                    },
                    js_binding_modules: MapSet.new(),
                    mfas: [{Module1, :fun_1, 0}],
                    dynamic_calls: %{open: MapSet.new([{:__struct__, 0}])}
                  },
                  template_modules: %{Module1 => MapSet.new()},
                  template_refs: %{Module1 => {:ref, :search, 0}}
                }}
    end

    test "leaves out the page MFA lists", %{path: path} do
      put_full_state()

      dump_compile_state(path, false)

      {16, compile_state} = read_compile_state_dump(path)
      refute Map.has_key?(compile_state, :page_mfas)
    end

    test "marks the compile state as unchanged", %{path: path} do
      put_full_state()

      dump_compile_state(path, false)

      refute get().compile_state_changed?
    end

    test "writes nothing when the state is the one last written", %{path: path} do
      put_full_state()
      dump_compile_state(path, false)
      File.write!(path, "untouched")

      assert dump_compile_state(path, false) == :unchanged
      assert File.read!(path) == "untouched"
    end

    test "writes again when the state changed", %{path: path} do
      put_full_state()
      dump_compile_state(path, false)
      put_pending_pages([Module3])

      assert dump_compile_state(path, false) == :written

      {16, compile_state} = read_compile_state_dump(path)
      assert compile_state.pending_pages == MapSet.new([Module3])
    end

    test "writes when forced", %{path: path} do
      put_full_state()
      dump_compile_state(path, false)
      File.write!(path, "stale")

      assert dump_compile_state(path, true) == :written
      assert {16, _compile_state} = read_compile_state_dump(path)
    end

    test "creates the path's directory", %{path: path} do
      nested_path = Path.join([Path.dirname(path), "dir_1", "dir_2", "compile_state.bin"])

      assert dump_compile_state(nested_path, true) == :written
      assert File.exists?(nested_path)
    end

    test "replaces an earlier dump and leaves no temporary file", %{path: path} do
      File.write!(path, "earlier dump")
      put_full_state()

      assert dump_compile_state(path, true) == :written

      assert path
             |> Path.dirname()
             |> File.ls!() == ["compile_state.bin"]

      assert {16, _compile_state} = read_compile_state_dump(path)
    end
  end

  describe "forget_bundles/0" do
    test "empties the page states and the MFA lists, and keeps their processes" do
      %{page_mfas_plt: page_mfas_plt, pages_plt: pages_plt} = get()
      put_page(Module1, page_state_reading(%{}), [])

      assert forget_bundles() == :ok

      assert %{page_mfas_plt: ^page_mfas_plt, pages_plt: ^pages_plt} = get()

      assert Process.alive?(page_mfas_plt.pid)
      assert Process.alive?(pages_plt.pid)
      assert PLT.keys(page_mfas_plt) == []
      assert PLT.keys(pages_plt) == []
    end

    test "forgets the pending pages, the runtime, the chunks, the data layer, the template modules and refs and the encoding inputs" do
      put_chunks(chunks_state_reading(%{}))
      put_data_layer(data_layer_state())
      put_encoding_inputs(%{async_mfas: MapSet.new(), client_stacktraces?: true})
      put_pending_pages([Module1])
      put_template_modules(%{Module1 => MapSet.new()})
      put_template_refs(%{Module1 => {:ref, :search, 0}})

      put_runtime(%{
        app_versions: [],
        bundle_info: %{js_inputs: %{}},
        error_bundle_info: %{js_inputs: %{}},
        js_binding_modules: MapSet.new(),
        mfas: []
      })

      forget_bundles()

      assert %{
               chunks: nil,
               data_layer: nil,
               encoding_inputs: nil,
               runtime: nil,
               template_modules: nil,
               template_refs: nil
             } = get()

      assert get().pending_pages == MapSet.new()
    end

    test "keeps the call graph, the Erlang info PLT, the IR PLT, the module infos, the module metadata, the app versions and the bundle inputs" do
      %{
        call_graph: call_graph,
        erlang_info_plt: erlang_info_plt,
        ir_plt: ir_plt,
        module_info_plt: module_info_plt
      } = get()

      PLT.put(erlang_info_plt, :my_module, :info_1)
      CallGraph.add_vertex(call_graph, {Module1, :fun_1, 0})
      PLT.put(ir_plt, Module1, :ir_1)
      PLT.put(module_info_plt, Module1, %{digest: "a"})
      put_module_infos({123, "t"}, MapSet.new([Module1]))
      put_app_versions(hologram: "1.0.0")
      bundle_inputs = %{client_stacktraces?: true}
      put_bundle_inputs(bundle_inputs)
      module_metadata = %{Module1 => %{app: :hologram}}
      put_module_metadata(module_metadata)

      forget_bundles()

      assert %{
               app_versions: [hologram: "1.0.0"],
               bundle_inputs: ^bundle_inputs,
               call_graph: ^call_graph,
               dumped_at: 123,
               erlang_info_plt: ^erlang_info_plt,
               ir_plt: ^ir_plt,
               module_info_plt: ^module_info_plt,
               module_metadata: ^module_metadata
             } = get()

      assert CallGraph.has_vertex?(call_graph, {Module1, :fun_1, 0})
      assert PLT.get(ir_plt, Module1) == {:ok, :ir_1}
      assert PLT.get(module_info_plt, Module1) == {:ok, %{digest: "a"}}
      assert PLT.get(erlang_info_plt, :my_module) == {:ok, :info_1}
      assert get().editable_modules == MapSet.new([Module1])
    end
  end

  describe "get/0" do
    test "starts the cache on first use" do
      refute Process.whereis(Cache)

      get()

      assert is_pid(Process.whereis(Cache))
    end

    test "registers the tracer, with its table owned by the cache" do
      tracers = Code.get_compiler_option(:tracers)
      on_exit(fn -> Code.put_compiler_option(:tracers, tracers) end)
      Code.put_compiler_option(:tracers, tracers -- [Tracer])

      get()

      assert Tracer in Code.get_compiler_option(:tracers)
      assert :ets.info(Tracer, :owner) == Process.whereis(Cache)
    end

    test "returns empty kept state at first" do
      assert %{
               bundle_inputs: nil,
               call_graph: %CallGraph{} = call_graph,
               chunks: nil,
               compile_state_changed?: false,
               data_layer: nil,
               dumped_at: nil,
               editable_modules: nil,
               encoding_inputs: nil,
               erlang_info_plt: %PLT{} = erlang_info_plt,
               ir_plt: %PLT{} = ir_plt,
               module_info_plt: %PLT{} = module_info_plt,
               module_metadata: nil,
               page_mfas_plt: %PLT{} = page_mfas_plt,
               pages_plt: %PLT{} = pages_plt,
               pending_pages: pending_pages,
               runtime: nil,
               template_modules: nil,
               template_refs: nil
             } = get()

      assert pending_pages == MapSet.new()

      assert CallGraph.vertices(call_graph) == []
      assert call_graph.erlang_info_plt == erlang_info_plt
      assert PLT.keys(erlang_info_plt) == []
      assert PLT.keys(ir_plt) == []
      assert PLT.keys(module_info_plt) == []
      assert PLT.keys(page_mfas_plt) == []
      assert PLT.keys(pages_plt) == []
    end

    test "returns the same call graph and PLTs on every call" do
      %{
        call_graph: call_graph,
        erlang_info_plt: erlang_info_plt,
        ir_plt: ir_plt,
        module_info_plt: module_info_plt,
        page_mfas_plt: page_mfas_plt,
        pages_plt: pages_plt
      } = get()

      assert %{
               call_graph: ^call_graph,
               erlang_info_plt: ^erlang_info_plt,
               ir_plt: ^ir_plt,
               module_info_plt: ^module_info_plt,
               page_mfas_plt: ^page_mfas_plt,
               pages_plt: ^pages_plt
             } = get()
    end

    test "doesn't link the cache to the caller" do
      task = Task.async(&get/0)
      Task.await(task)

      cache_pid = Process.whereis(Cache)
      assert {:links, links} = Process.info(cache_pid, :links)
      refute task.pid in links

      Process.exit(task.pid, :kill)

      assert Process.alive?(cache_pid)
    end
  end

  describe "js_input_paths" do
    test "is empty at first" do
      assert get().js_input_paths == MapSet.new()
    end

    test "gets the paths of the files a kept page's bundle read" do
      put_page(Module1, page_state_reading(%{"/app/a.mjs" => {:digest, 1}}), [])
      put_page(Module2, page_state_reading(%{"/app/b.mjs" => {:digest, 2}}), [])

      assert get().js_input_paths == MapSet.new(["/app/a.mjs", "/app/b.mjs"])
    end

    test "gets the paths of the files a kept page's shared files read" do
      page_state = %{
        page_state_reading(%{"/app/a.mjs" => {:digest, 1}})
        | shared_bundle_infos: %{
            "key_1" => %{digest: "b", js_inputs: %{"/app/b.mjs" => {:digest, 2}}},
            "key_2" => %{digest: "c", js_inputs: %{"/app/c.mjs" => {:digest, 3}}}
          }
      }

      put_page(Module1, page_state, [])

      assert get().js_input_paths == MapSet.new(["/app/a.mjs", "/app/b.mjs", "/app/c.mjs"])
    end

    test "gets the paths of the files the kept chunks' bundles read" do
      put_chunks(%{
        bundle_infos: %{
          MapSet.new([Date]) => %{digest: "c", js_inputs: %{"/app/a.mjs" => {:digest, 1}}},
          MapSet.new([Time]) => %{digest: "d", js_inputs: %{"/app/b.mjs" => {:digest, 2}}}
        },
        mfas_by_signature: %{MapSet.new([Date]) => [], MapSet.new([Time]) => []},
        modules: MapSet.new()
      })

      assert get().js_input_paths == MapSet.new(["/app/a.mjs", "/app/b.mjs"])
    end

    test "gets the paths of the files the kept runtime's bundle read" do
      put_runtime(runtime_state_reading(%{"/app/runtime.mjs" => {:digest, 3}}))

      assert get().js_input_paths == MapSet.new(["/app/runtime.mjs"])
    end

    test "gets the paths of the files the kept error bundle read" do
      put_runtime(runtime_state_reading(%{}, %{"/app/errors.mjs" => {:digest, 3}}))

      assert get().js_input_paths == MapSet.new(["/app/errors.mjs"])
    end

    test "holds a path two bundles read once" do
      put_page(Module1, page_state_reading(%{"/app/a.mjs" => {:digest, 1}}), [])
      put_page(Module2, page_state_reading(%{"/app/a.mjs" => {:digest, 2}}), [])

      assert get().js_input_paths == MapSet.new(["/app/a.mjs"])
    end

    test "keeps the paths when the runtime is forgotten" do
      put_runtime(runtime_state_reading(%{"/app/runtime.mjs" => {:digest, 3}}))
      put_runtime(nil)

      assert get().js_input_paths == MapSet.new(["/app/runtime.mjs"])
    end

    test "marks the compile state as changed when a path joins" do
      dump_path = Path.join([Reflection.tmp_dir(), "tests", "compiler", "cache", "js_inputs.bin"])
      put_runtime(runtime_state_reading(%{}))
      dump_compile_state(dump_path, false)

      put_runtime(runtime_state_reading(%{"/app/runtime.mjs" => {:digest, 3}}))

      assert get().compile_state_changed?
    end

    test "is emptied by forget_bundles/0" do
      put_page(Module1, page_state_reading(%{"/app/a.mjs" => {:digest, 1}}), [])

      forget_bundles()

      assert get().js_input_paths == MapSet.new()
    end

    test "is kept by clear_module_infos/0" do
      put_page(Module1, page_state_reading(%{"/app/a.mjs" => {:digest, 1}}), [])

      clear_module_infos()

      assert get().js_input_paths == MapSet.new(["/app/a.mjs"])
    end

    test "is emptied by reset/0" do
      put_page(Module1, page_state_reading(%{"/app/a.mjs" => {:digest, 1}}), [])

      reset()

      assert get().js_input_paths == MapSet.new()
    end
  end

  describe "load_compile_state/1" do
    setup do
      dump_dir =
        Path.join([Reflection.tmp_dir(), "tests", "compiler", "cache", "load_compile_state_1"])

      clean_dir(dump_dir)

      [path: Path.join(dump_dir, "compile_state.bin")]
    end

    test "loads what dump_compile_state/2 wrote", %{path: path} do
      put_full_state()
      dump_compile_state(path, false)
      stop_cache()

      assert load_compile_state(path) == :ok

      assert %{
               app_versions: [hologram: "1.0.0"],
               bundle_inputs: %{client_stacktraces?: true},
               chunks: chunks,
               data_layer: data_layer,
               encoding_inputs: %{async_mfas: async_mfas, client_stacktraces?: true},
               js_input_paths: js_input_paths,
               module_metadata: %{Module1 => %{app: :hologram}},
               pages_plt: pages_plt,
               pending_pages: pending_pages,
               runtime: %{
                 app_versions: [hologram: "1.0.0"],
                 bundle_info: %{
                   digest: "b",
                   js_inputs: %{"/app/assets/js/runtime.mjs" => {:digest, 2}}
                 },
                 js_binding_modules: js_binding_modules,
                 mfas: [{Module1, :fun_1, 0}],
                 dynamic_calls: %{open: dynamic_calls_open}
               },
               template_modules: template_modules,
               template_refs: template_refs
             } = get()

      assert async_mfas == MapSet.new()

      assert chunks == %{
               bundle_infos: %{
                 MapSet.new([Date]) => %{
                   digest: "c",
                   js_inputs: %{"/app/assets/js/chunk.mjs" => {:digest, 3}}
                 }
               },
               mfas_by_signature: %{MapSet.new([Date]) => [{String.Chars.Date, :to_string, 1}]},
               modules: MapSet.new([String.Chars.Date])
             }

      assert data_layer == data_layer_state()
      assert dynamic_calls_open == MapSet.new([{:__struct__, 0}])

      assert js_input_paths ==
               MapSet.new([
                 "/app/assets/js/chunk.mjs",
                 "/app/assets/js/page.mjs",
                 "/app/assets/js/runtime.mjs",
                 "/app/assets/js/runtime_errors.mjs",
                 "/app/assets/js/shared.mjs"
               ])

      assert js_binding_modules == MapSet.new()
      assert pending_pages == MapSet.new([Module2])
      assert template_modules == %{Module1 => MapSet.new()}
      assert template_refs == %{Module1 => {:ref, :search, 0}}

      assert PLT.get_all(pages_plt) == %{
               Module1 => %{
                 bundle_info: %{
                   digest: "a",
                   js_inputs: %{"/app/assets/js/page.mjs" => {:digest, 1}}
                 },
                 modules: MapSet.new([Module1]),
                 shared_bundle_infos: %{
                   "key_1" => %{
                     digest: "e",
                     js_inputs: %{"/app/assets/js/shared.mjs" => {:digest, 5}}
                   }
                 }
               }
             }
    end

    test "loads no page MFA lists", %{path: path} do
      put_full_state()
      dump_compile_state(path, false)
      stop_cache()

      load_compile_state(path)

      assert PLT.keys(get().page_mfas_plt) == []
    end

    test "marks the loaded state as unchanged", %{path: path} do
      put_full_state()
      dump_compile_state(path, false)
      stop_cache()

      load_compile_state(path)

      refute get().compile_state_changed?
    end

    test "the next dump of an unchanged state writes nothing", %{path: path} do
      put_full_state()
      dump_compile_state(path, false)
      stop_cache()
      load_compile_state(path)

      assert dump_compile_state(path, false) == :unchanged
    end

    test "a dump written before the chunk state existed loads with no chunk state", %{
      path: path
    } do
      put_full_state()
      dump_compile_state(path, false)

      {16, compile_state} = read_compile_state_dump(path)

      File.write!(
        path,
        SerializationUtils.serialize({16, Map.delete(compile_state, :chunks)})
      )

      stop_cache()

      assert load_compile_state(path) == :ok
      assert %{chunks: nil, pending_pages: pending_pages} = get()
      assert pending_pages == MapSet.new([Module2])
    end

    test "a dump written before the data layer state existed loads with no data layer state", %{
      path: path
    } do
      put_full_state()
      dump_compile_state(path, false)

      {16, compile_state} = read_compile_state_dump(path)

      File.write!(
        path,
        SerializationUtils.serialize({16, Map.delete(compile_state, :data_layer)})
      )

      stop_cache()

      assert load_compile_state(path) == :ok
      assert %{data_layer: nil, pending_pages: pending_pages} = get()
      assert pending_pages == MapSet.new([Module2])
    end

    test "a dump written before the template refs were kept loads with no template refs", %{
      path: path
    } do
      put_full_state()
      dump_compile_state(path, false)

      {16, compile_state} = read_compile_state_dump(path)

      File.write!(
        path,
        SerializationUtils.serialize({16, Map.delete(compile_state, :template_refs)})
      )

      stop_cache()

      assert load_compile_state(path) == :ok
      assert %{template_modules: template_modules, template_refs: nil} = get()
      assert template_modules == %{Module1 => MapSet.new()}
    end

    # The page states of a version 1 dump don't tell about atoms, and its runtime state has no body
    # atoms.
    test "a dump of another version is not loaded", %{path: path} do
      put_full_state()
      dump_compile_state(path, false)

      {_version, compile_state} = read_compile_state_dump(path)

      old_pages =
        Map.new(compile_state.pages, fn {page, page_state} ->
          {page, Map.drop(page_state, [:lists_atoms?, :looks_up_atoms?])}
        end)

      old_compile_state = %{
        compile_state
        | pages: old_pages,
          runtime: Map.delete(compile_state.runtime, :body_atoms)
      }

      File.write!(path, SerializationUtils.serialize({1, old_compile_state}))
      stop_cache()

      put_pending_pages([Module1])

      assert load_compile_state(path) == :error

      assert %{compile_state_changed?: true, pending_pages: pending_pages} = get()
      assert pending_pages == MapSet.new([Module1])
    end
  end

  test "put_bundle_inputs/1" do
    bundle_inputs = %{
      client_stacktraces?: true,
      esbuild_version: "1.2.3",
      hologram_modules: [{Module1, 123}],
      js_sources: [{"hologram.mjs", 456, 789}],
      pcre2: "10.48 2026-08-31",
      pre_loaded_modules: [:erlang],
      sticky_modules: [:lists],
      unicode_util: "abc"
    }

    assert put_bundle_inputs(bundle_inputs) == :ok
    assert %{bundle_inputs: ^bundle_inputs} = get()
  end

  describe "put_chunks/1" do
    test "keeps the chunk state" do
      chunks_state = %{
        bundle_infos: %{MapSet.new([Date]) => %{digest: "c", js_inputs: %{}}},
        mfas_by_signature: %{MapSet.new([Date]) => [{String.Chars.Date, :to_string, 1}]},
        modules: MapSet.new([String.Chars.Date])
      }

      assert put_chunks(chunks_state) == :ok
      assert %{chunks: ^chunks_state} = get()
    end

    test "nil forgets the kept chunk state" do
      put_chunks(chunks_state_reading(%{}))

      assert put_chunks(nil) == :ok
      assert %{chunks: nil} = get()
    end
  end

  describe "put_data_layer/1" do
    test "keeps the data layer state" do
      assert put_data_layer(data_layer_state()) == :ok
      assert get().data_layer == data_layer_state()
    end

    test "nil forgets the kept data layer state" do
      put_data_layer(data_layer_state())

      assert put_data_layer(nil) == :ok
      assert get().data_layer == nil
    end
  end

  test "put_encoding_inputs/1" do
    encoding_inputs = %{
      async_mfas: MapSet.new([{Module1, :fun_1, 0}]),
      client_stacktraces?: false
    }

    assert put_encoding_inputs(encoding_inputs) == :ok
    assert %{encoding_inputs: ^encoding_inputs} = get()
  end

  test "put_module_infos/2" do
    editable_modules = MapSet.new([Module1])

    assert put_module_infos({123, "t"}, editable_modules) == :ok

    assert %{dump_token: "t", dumped_at: 123, editable_modules: ^editable_modules} = get()
  end

  test "put_module_infos/2 with no dump" do
    put_module_infos(nil, MapSet.new())

    assert %{dump_token: nil, dumped_at: nil, seen_dump_stamp: nil} = get()
  end

  test "put_module_metadata/1" do
    module_metadata = %{Module1 => %{app: :hologram}}

    assert put_module_metadata(module_metadata) == :ok
    assert %{module_metadata: ^module_metadata} = get()

    put_module_metadata(nil)

    assert get().module_metadata == nil
  end

  test "put_page/3" do
    page_state = %{page_state_reading(%{}) | modules: MapSet.new([Module1])}
    mfas = [{Module1, :fun_1, 0}]

    assert put_page(Module1, page_state, mfas) == :ok
    assert PLT.get(get().pages_plt, Module1) == {:ok, page_state}
    assert PLT.get(get().page_mfas_plt, Module1) == {:ok, mfas}
  end

  test "put_pending_pages/1" do
    put_pending_pages([Module1, Module2])

    assert put_pending_pages([Module3]) == :ok
    assert get().pending_pages == MapSet.new([Module3])
  end

  test "put_runtime/1" do
    runtime_state = %{
      app_versions: [hologram: "1.0.0"],
      bundle_info: %{digest: "a", js_inputs: %{}},
      error_bundle_info: %{digest: "b", js_inputs: %{}},
      js_binding_modules: MapSet.new([Module1]),
      mfas: [{Module1, :fun_1, 0}]
    }

    assert put_runtime(runtime_state) == :ok
    assert %{runtime: ^runtime_state} = get()
  end

  test "put_template_modules/1" do
    template_modules = %{Module1 => MapSet.new([Module2]), Module2 => MapSet.new()}

    assert put_template_modules(template_modules) == :ok
    assert %{template_modules: ^template_modules} = get()
  end

  test "put_template_refs/1" do
    template_refs = %{Module1 => {:ref, :search, 0}, Module2 => {:seq, []}}

    assert put_template_refs(template_refs) == :ok
    assert %{template_refs: ^template_refs} = get()
  end

  describe "reset/0" do
    test "stops the kept call graph and starts an empty one" do
      old_call_graph = get().call_graph
      CallGraph.add_vertex(old_call_graph, {Module1, :fun_1, 0})

      assert reset() == :ok

      new_call_graph = get().call_graph

      refute Process.alive?(old_call_graph.pid)
      assert new_call_graph.pid != old_call_graph.pid
      assert CallGraph.vertices(new_call_graph) == []
    end

    test "forgets the encoding inputs" do
      put_encoding_inputs(%{async_mfas: MapSet.new(), client_stacktraces?: true})

      assert reset() == :ok
      assert get().encoding_inputs == nil
    end

    test "stops the kept Erlang info PLT and starts an empty one, which the new call graph holds" do
      old_erlang_info_plt = get().erlang_info_plt
      PLT.put(old_erlang_info_plt, :my_module, :info_1)

      assert reset() == :ok

      %{call_graph: new_call_graph, erlang_info_plt: new_erlang_info_plt} = get()

      refute Process.alive?(old_erlang_info_plt.pid)
      assert new_erlang_info_plt.table_ref != old_erlang_info_plt.table_ref
      assert PLT.keys(new_erlang_info_plt) == []
      assert new_call_graph.erlang_info_plt == new_erlang_info_plt
    end

    test "stops the kept IR PLT and starts an empty one" do
      old_ir_plt = get().ir_plt
      PLT.put(old_ir_plt, Module1, :ir_1)

      assert reset() == :ok

      new_ir_plt = get().ir_plt

      refute Process.alive?(old_ir_plt.pid)
      assert new_ir_plt.table_ref != old_ir_plt.table_ref
      assert PLT.keys(new_ir_plt) == []
    end

    test "stops the kept module info PLT and starts an empty one, and forgets the dump time and the editable modules" do
      old_module_info_plt = get().module_info_plt
      PLT.put(old_module_info_plt, Module1, %{digest: "a"})
      put_module_infos({123, "t"}, MapSet.new([Module1]))

      reset()

      %{
        dump_token: dump_token,
        dumped_at: dumped_at,
        editable_modules: editable_modules,
        module_info_plt: new_plt
      } = get()

      refute Process.alive?(old_module_info_plt.pid)
      assert new_plt.table_ref != old_module_info_plt.table_ref
      assert PLT.keys(new_plt) == []
      assert dump_token == nil
      assert dumped_at == nil
      assert editable_modules == nil
    end

    test "forgets the pending pages" do
      put_pending_pages([Module1])

      reset()

      assert get().pending_pages == MapSet.new()
    end

    test "stops the kept page states and MFA lists and forgets the app versions, the module metadata, the runtime, the data layer, the template modules and refs and the bundle inputs, and marks the compile state as unchanged" do
      %{page_mfas_plt: old_page_mfas_plt, pages_plt: old_pages_plt} = get()
      put_app_versions(hologram: "1.0.0")
      put_bundle_inputs(%{client_stacktraces?: true})
      put_data_layer(data_layer_state())
      put_module_metadata(%{Module1 => %{app: :hologram}})
      put_template_modules(%{Module1 => MapSet.new()})
      put_template_refs(%{Module1 => {:ref, :search, 0}})
      put_page(Module1, page_state_reading(%{}), [])

      put_runtime(%{
        app_versions: [],
        bundle_info: %{js_inputs: %{}},
        error_bundle_info: %{js_inputs: %{}},
        js_binding_modules: MapSet.new(),
        mfas: []
      })

      reset()

      %{
        app_versions: app_versions,
        bundle_inputs: bundle_inputs,
        compile_state_changed?: compile_state_changed?,
        data_layer: data_layer,
        module_metadata: module_metadata,
        page_mfas_plt: new_page_mfas_plt,
        pages_plt: new_pages_plt,
        runtime: runtime,
        template_modules: template_modules,
        template_refs: template_refs
      } = get()

      refute Process.alive?(old_pages_plt.pid)
      refute Process.alive?(old_page_mfas_plt.pid)
      assert new_pages_plt.table_ref != old_pages_plt.table_ref
      assert new_page_mfas_plt.table_ref != old_page_mfas_plt.table_ref
      assert PLT.keys(new_pages_plt) == []
      assert PLT.keys(new_page_mfas_plt) == []
      assert app_versions == nil
      assert bundle_inputs == nil
      refute compile_state_changed?
      assert data_layer == nil
      assert module_metadata == nil
      assert runtime == nil
      assert template_modules == nil
      assert template_refs == nil
    end
  end

  test "terminate/2" do
    %{
      call_graph: call_graph,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      page_mfas_plt: page_mfas_plt,
      pages_plt: pages_plt
    } = get()

    GenServer.stop(Cache)

    refute Process.alive?(call_graph.pid)
    refute Process.alive?(ir_plt.pid)
    refute Process.alive?(module_info_plt.pid)
    refute Process.alive?(page_mfas_plt.pid)
    refute Process.alive?(pages_plt.pid)
    assert :ets.whereis(Tracer) == :undefined
  end

  describe "reset_kept_state/0" do
    test "forgets the kept state as reset/0 does" do
      put_pending_pages([Module1])

      assert reset_kept_state() == :ok
      assert get().pending_pages == MapSet.new()
    end

    test "keeps the mark that a compile started and the module info dump the VM last saw" do
      mark_compile_started()
      put_seen_dump_stamp({123, "t"})

      reset_kept_state()

      assert %{compile_started?: true, seen_dump_stamp: {123, "t"}} = get()
    end
  end

  describe "seen_dump_stamp" do
    test "is nil at first" do
      assert get().seen_dump_stamp == nil
    end

    test "is set by put_seen_dump_stamp/1" do
      assert put_seen_dump_stamp({123, "t"}) == :ok
      assert get().seen_dump_stamp == {123, "t"}
    end

    test "is set by put_module_infos/2" do
      put_module_infos({123, "t"}, MapSet.new())

      assert get().seen_dump_stamp == {123, "t"}
    end

    test "is kept by clear_module_infos/0" do
      put_module_infos({123, "t"}, MapSet.new())
      clear_module_infos()

      assert %{dumped_at: nil, seen_dump_stamp: {123, "t"}} = get()
    end

    test "is forgotten by reset/0" do
      put_seen_dump_stamp({123, "t"})
      reset()

      assert get().seen_dump_stamp == nil
    end
  end
end
