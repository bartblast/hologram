"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedFalse,
  assertBoxedTrue,
  buildArgumentErrorMsg,
  contextFixture,
  defineRuntimeGlobals,
  loadVersion,
} from "../support/helpers.mjs";

import CodeLoader from "../../../assets/js/erts/code_loader.mjs";
import CodeTable from "../../../assets/js/erts/code_table.mjs";
import Erlang from "../../../assets/js/erlang/erlang.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Erlang_Code_Server from "../../../assets/js/erlang/code_server.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/code_server_test.exs
// Always update both together.

describe("Erlang_Code_Server", () => {
  const NAME = "code_server_test_module";
  const MISSING_NAME = "code_server_test_missing";

  const module = Type.atom(NAME);
  const missingModule = Type.atom(MISSING_NAME);

  const file = Type.charlist("/my_dir/code_server_test_module.beam");

  const badName = Type.tuple([Type.atom("error"), Type.atom("bad_name")]);

  const badDirectory = Type.tuple([
    Type.atom("error"),
    Type.atom("bad_directory"),
  ]);

  // Loads the module the way the code server does.
  const loadModule = () => {
    loadVersion(NAME, () =>
      Interpreter.defineErlangFunction(NAME, "value", 0, () => Type.integer(1)),
    );

    CodeTable.files.set(NAME, file);
  };

  beforeEach(() => {
    CodeTable.preLoadedNames = ["erlang"];
    CodeTable.stickyNames = ["lists"];
  });

  afterEach(() => {
    CodeTable.reset();
    CodeTable.preLoadedNames = [];
    CodeTable.stickyNames = [];
  });

  describe("call/1", () => {
    const call = (...items) =>
      Erlang_Code_Server["call/1"](
        items.length === 1 ? items[0] : Type.tuple(items),
      );

    const assertCall = (items, expected) =>
      assert.deepStrictEqual(call(...items), expected);

    it("add_path", () => {
      const dir = Type.charlist("/code_server_test_missing_dir");

      assertCall(
        [Type.atom("add_path"), Type.atom("last"), dir, Type.atom("nocache")],
        badDirectory,
      );
    });

    it("add_paths", () => {
      const dirs = Type.list([Type.charlist("/code_server_test_missing_dir")]);

      assertCall(
        [Type.atom("add_paths"), Type.atom("last"), dirs, Type.atom("nocache")],
        Type.atom("ok"),
      );
    });

    it("all_loaded", () => {
      loadModule();

      const items = Type.listToArray(call(Type.atom("all_loaded")));

      const fileOf = (name) =>
        items
          .map((item) => Type.tupleToArray(item))
          .find(([itemName]) => Type.atomToString(itemName) === name)?.[1];

      assert.deepStrictEqual(fileOf(NAME), file);
      assert.deepStrictEqual(fileOf("erlang"), Type.atom("preloaded"));
      assert.isUndefined(fileOf(MISSING_NAME));
    });

    it("clear_cache", () => {
      assertCall([Type.atom("clear_cache")], Type.atom("ok"));
    });

    it("del_path", () => {
      const dir = Type.charlist("/code_server_test_missing_dir");

      assertBoxedFalse(call(Type.atom("del_path"), dir));
      assertBoxedFalse(call(Type.atom("del_path"), missingModule));
    });

    // Client-only: OTP's server crashes, which stops the node.
    it("del_path with a bad name", () => {
      assertCall([Type.atom("del_path"), Type.integer(1)], badName);
    });

    it("del_path with a deeply nested name", () => {
      let dir = Type.charlist("/code_server_test_missing_dir");

      for (let i = 0; i < 50_000; ++i) {
        dir = Type.list([dir]);
      }

      assertBoxedFalse(call(Type.atom("del_path"), dir));
    });

    it("del_paths", () => {
      const dirs = Type.list([Type.charlist("/code_server_test_missing_dir")]);

      assertCall([Type.atom("del_paths"), dirs], Type.atom("ok"));
    });

    describe("delete", () => {
      const deleteModule = (term) => call(Type.atom("delete"), term);

      it("module that was never loaded", () => {
        assertBoxedFalse(deleteModule(missingModule));
      });

      it("loaded module", () => {
        loadModule();

        assertBoxedTrue(deleteModule(module));
        assert.isFalse(CodeTable.isLoaded(NAME));
        assertBoxedFalse(Erlang_Code_Server["is_loaded/1"](module));
      });

      it("module with old code", () => {
        loadModule();
        loadModule();

        assertBoxedFalse(deleteModule(module));
        assert.isTrue(CodeTable.isLoaded(NAME));
      });
    });

    describe("dir", () => {
      const dir = (term) => call(Type.atom("dir"), term);

      it("lib_dir and priv_dir of an unknown app", () => {
        const subDir = Type.atom("ebin");

        assert.deepStrictEqual(
          dir(Type.tuple([Type.atom("lib_dir"), missingModule])),
          badName,
        );

        assert.deepStrictEqual(
          dir(Type.tuple([Type.atom("lib_dir"), missingModule, subDir])),
          badName,
        );

        assert.deepStrictEqual(
          dir(Type.tuple([Type.atom("priv_dir"), missingModule])),
          badName,
        );
      });

      it("the folders of the server", () => {
        const rootDir = dir(Type.atom("root_dir"));

        assert.isTrue(Type.isList(rootDir));
        assert.isTrue(Type.isList(dir(Type.atom("compiler_dir"))));

        assert.deepStrictEqual(
          dir(Type.atom("lib_dir")),
          Type.list([
            ...Type.listToArray(rootDir),
            ...Type.listToArray(Type.charlist("/lib")),
          ]),
        );
      });

      it("unknown folder", () => {
        assert.deepStrictEqual(
          dir(Type.atom("my_dir")),
          Type.atom("bad request to code"),
        );
      });
    });

    it("get_object_code", () => {
      assertCall(
        [Type.atom("get_object_code"), missingModule],
        Type.atom("error"),
      );
    });

    it("get_object_code_for_loading", () => {
      loadModule();

      assertCall(
        [Type.atom("get_object_code_for_loading"), module],
        Type.tuple([Type.atom("module"), module]),
      );

      assertCall(
        [Type.atom("get_object_code_for_loading"), missingModule],
        Type.tuple([Type.atom("error"), Type.atom("nofile")]),
      );
    });

    // Client-only: the server has a code path.
    it("get_path with no code path", () => {
      const path = call(Type.atom("get_path"));

      assert.deepStrictEqual(path, Type.list());
    });

    it("purge", () => {
      loadModule();
      assertBoxedFalse(call(Type.atom("purge"), module));

      loadModule();
      assertBoxedFalse(call(Type.atom("purge"), module));
      assert.isFalse(CodeTable.hasOldCode(NAME));

      assertBoxedFalse(call(Type.atom("purge"), missingModule));
    });

    it("replace_path", () => {
      const error = (name, dir) =>
        Type.tuple([
          Type.atom("error"),
          Type.tuple([Type.atom("badarg"), Type.list([name, dir])]),
        ]);

      const list = (...items) => Type.list(items);
      const foo = Type.atom("foo");

      const cases = [
        [foo, Type.charlist("/x/foo-1.2/ebin"), badDirectory],
        [Type.charlist("foo"), Type.charlist("/x/foo-1.2"), badDirectory],
        [foo, Type.charlist("/x/bar"), badName],
        [foo, foo, badDirectory],
        [Type.charlist(""), Type.charlist(""), badDirectory],
        [Type.charlist("/"), Type.charlist("/ebin"), badDirectory],
        [Type.atom("ebin"), Type.charlist("ebin"), badDirectory],
        [foo, Type.charlist("/x//foo//"), badDirectory],
        [foo, list(Type.charlist("/x/"), foo), badDirectory],
        [Type.atom("a"), Type.charlist("/a/b/ebin/"), badName],
        [foo, Type.charlist("-foo"), badName],
        [Type.list(), Type.charlist("/x/-foo"), badDirectory],
        [list(foo), list(foo), badName],
        [foo, list(Type.integer(-1)), badName],
        [foo, list(Type.float(1.5)), error(foo, Type.list([Type.float(1.5)]))],
        [
          foo,
          Type.improperList([Type.integer(102), Type.atom("oo")]),
          error(foo, Type.improperList([Type.integer(102), Type.atom("oo")])),
        ],
        [
          Type.integer(1),
          Type.charlist("foo"),
          error(Type.integer(1), Type.charlist("foo")),
        ],
      ];

      for (const [name, dir, expected] of cases) {
        assertCall(
          [Type.atom("replace_path"), name, dir, Type.atom("nocache")],
          expected,
        );
      }
    });

    it("set_path", () => {
      const dirs = Type.list([Type.charlist("/code_server_test_missing_dir")]);

      assertCall(
        [Type.atom("set_path"), dirs, Type.atom("nocache")],
        badDirectory,
      );
    });

    it("soft_purge", () => {
      loadModule();
      loadModule();

      assertBoxedTrue(call(Type.atom("soft_purge"), module));
      assert.isFalse(CodeTable.hasOldCode(NAME));

      assertBoxedTrue(call(Type.atom("soft_purge"), missingModule));
    });

    it("stick_dir and unstick_dir", () => {
      const dir = Type.charlist("/code_server_test_missing_dir");

      assertCall([Type.atom("stick_dir"), dir], Type.atom("error"));
      assertCall([Type.atom("unstick_dir"), dir], Type.atom("error"));
    });

    it("stick_mod and unstick_mod", () => {
      loadModule();

      assertBoxedTrue(call(Type.atom("stick_mod"), module));
      assertBoxedTrue(Erlang_Code_Server["is_sticky/1"](module));

      assertBoxedTrue(call(Type.atom("unstick_mod"), module));
      assertBoxedFalse(Erlang_Code_Server["is_sticky/1"](module));

      assertBoxedTrue(call(Type.atom("stick_mod"), Type.integer(1)));
      assertBoxedTrue(call(Type.atom("unstick_mod"), Type.integer(1)));
    });

    it("where_is_file", () => {
      assertCall(
        [
          Type.atom("where_is_file"),
          Type.charlist("code_server_test_missing.beam"),
        ],
        Type.atom("non_existing"),
      );
    });

    describe("loading", () => {
      const OTHER_NAME = "code_server_test_other";
      const compileModule = CodeLoader.compileModule;
      const no = Type.boolean(false);
      const yes = Type.boolean(true);

      const error = (reason) =>
        Type.tuple([
          Type.atom("error"),
          typeof reason === "string" ? Type.atom(reason) : reason,
        ]);

      const loaded = Type.tuple([Type.atom("module"), module]);

      // Returns a reference to prepared code of the given module, whose value/0 gives 2, and whose on_load
      // function, if there's one, returns what the given function does.
      const prepare = (name, onLoad = null) => {
        CodeLoader.compileModule = () => ({
          define: (interpreter) => {
            Interpreter.defineErlangFunction(name, "value", 0, () =>
              Type.integer(2),
            );

            if (onLoad !== null) {
              interpreter.definePausableFunction(name, "init", 0, (stack) => {
                Scheduler.state.x[0] = onLoad();
                return stack.pop();
              });
            }
          },
          onLoad: onLoad === null ? null : "init",
        });

        return CodeLoader.prepare(name, Type.bitstring(""));
      };

      const value = (name) =>
        Interpreter.inspect(
          Interpreter.moduleProxy(name)["value/0"](contextFixture()),
        );

      const load = (code, purges, isEnsuring) =>
        call(Type.atom("load_module"), code, module, file, purges, isEnsuring);

      const finish = (codes, isEnsuring = no) =>
        call(
          Type.atom("finish_loading"),
          Type.list(
            codes.map(([name, code]) =>
              Type.tuple([Type.atom(name), Type.tuple([code, file])]),
            ),
          ),
          isEnsuring,
        );

      beforeEach(() => {
        ERTS.scheduler = Scheduler;
      });

      afterEach(() => {
        ERTS.scheduler = null;
        CodeLoader.compileModule = compileModule;
      });

      describe("load_module", () => {
        it("module that isn't loaded", () => {
          assert.deepStrictEqual(load(prepare(NAME), no, no), loaded);

          assert.equal(value(NAME), "2");

          assert.deepStrictEqual(
            Erlang_Code_Server["is_loaded/1"](module),
            Type.tuple([Type.atom("file"), file]),
          );
        });

        it("replaces the loaded version, and purges the one before it when asked to", () => {
          loadModule();
          loadModule();

          assert.deepStrictEqual(
            load(prepare(NAME), no, no),
            error("not_purged"),
          );
          assert.equal(value(NAME), "1");

          assert.deepStrictEqual(load(prepare(NAME), yes, no), loaded);
          assert.equal(value(NAME), "2");
          assert.isTrue(CodeTable.hasOldCode(NAME));
        });

        it("leaves a loaded module when it only has to be loaded", () => {
          loadModule();

          assert.deepStrictEqual(load(prepare(NAME), no, yes), loaded);
          assert.equal(value(NAME), "1");
        });

        it("sticky module", () => {
          loadModule();
          CodeTable.stick(NAME, true);

          assert.deepStrictEqual(
            load(prepare(NAME), no, no),
            error("sticky_directory"),
          );
          assert.equal(value(NAME), "1");

          // It has to be loaded for that.
          CodeTable.deleteModule(NAME);
          assert.deepStrictEqual(load(prepare(NAME), no, no), loaded);
        });

        it("on_load function that returns ok", () => {
          const code = prepare(NAME, () => Type.atom("ok"));

          assert.deepStrictEqual(load(code, no, no), loaded);
          assert.equal(value(NAME), "2");
        });

        it("on_load function that returns another term or raises", () => {
          loadModule();

          const onLoads = [
            () => Type.atom("my_error"),
            () => Interpreter.raiseArgumentError("my message"),
          ];

          for (const onLoad of onLoads) {
            assert.deepStrictEqual(
              load(prepare(NAME, onLoad), no, no),
              error("on_load_failure"),
            );

            assert.equal(value(NAME), "1");
            assert.isFalse(CodeLoader.hasPendingCode(NAME));
          }
        });

        // Client-only: the server has no JavaScript errors.
        it("on_load function that raises a JavaScript error", () => {
          const code = prepare(NAME, () => {
            throw new Error("my error");
          });

          assert.throws(() => load(code, no, no), "my error");
          assert.isFalse(CodeLoader.hasPendingCode(NAME));
        });

        it("on_load function that sends the caller an exit signal", () => {
          loadModule();

          const code = prepare(NAME, () =>
            Erlang["exit/2"](Erlang["self/0"](), Type.atom("kill")),
          );

          assert.deepStrictEqual(load(code, no, no), error("on_load_failure"));
          assert.isFalse(CodeLoader.hasPendingCode(NAME));
          assert.equal(value(NAME), "1");
        });

        it("caller that runs the purged code", () => {
          for (const onLoad of [null, () => Type.atom("ok")]) {
            CodeTable.reset();

            loadVersion(NAME, (interpreter) =>
              interpreter.definePausableFunction(NAME, "run", 0, (stack) => {
                load(code, yes, no);
                return stack.pop();
              }),
            );

            const {entry} = Interpreter.moduleProxy(NAME)["run/0"];
            loadModule();
            const code = prepare(NAME, onLoad);

            const process = Scheduler.spawn(entry, []);
            Scheduler.run();

            assert.deepStrictEqual(process.exitReason, Type.atom("killed"));
            assert.equal(value(NAME), "2");
          }
        });

        it("on_load function that asks for its module's object code", () => {
          let result = null;

          const code = prepare(NAME, () => {
            result = call(Type.atom("get_object_code_for_loading"), module);
            return Type.atom("ok");
          });

          assert.deepStrictEqual(load(code, no, no), loaded);
          assert.deepStrictEqual(result, error("deadlock"));
        });

        it("new version of a loaded module whose on_load function is running", () => {
          loadModule();
          let results = null;

          // The server looks for the running function first, also when the module only has to be loaded.
          const code = prepare(NAME, () => {
            results = [no, yes].map((isEnsuring) => load(code, no, isEnsuring));
            return Type.atom("ok");
          });

          assert.deepStrictEqual(load(code, no, no), loaded);

          assert.deepStrictEqual(results, [
            error("deadlock"),
            error("deadlock"),
          ]);
        });

        it("module whose on_load function is running", () => {
          let result = null;
          let finishResult = null;

          const code = prepare(NAME, () => {
            finishResult = finish([[NAME, code]]);
            result = load(code, no, no);

            return Type.atom("ok");
          });

          assert.deepStrictEqual(load(code, no, no), loaded);
          assert.deepStrictEqual(result, error("deadlock"));

          assert.deepStrictEqual(
            finishResult,
            error(
              Type.list([Type.tuple([module, Type.atom("pending_on_load")])]),
            ),
          );
        });
      });

      // Client-only: the server ends when they don't follow a get_object_code request that it still
      // waits for.
      it("load_ok and load_error", () => {
        assert.deepStrictEqual(
          call(
            Type.atom("load_ok"),
            prepare(NAME),
            module,
            file,
            Type.atom("undefined"),
          ),
          loaded,
        );

        assert.equal(value(NAME), "2");

        assertCall(
          [Type.atom("load_error"), module, Type.atom("nofile")],
          Type.atom("ok"),
        );
      });

      describe("finish_loading", () => {
        const moduleError = (term, reason) =>
          error(Type.list([Type.tuple([term, Type.atom(reason)])]));

        it("loads several modules", () => {
          loadModule();

          const result = finish([
            [NAME, prepare(NAME)],
            [OTHER_NAME, prepare(OTHER_NAME)],
          ]);

          assert.deepStrictEqual(result, Type.atom("ok"));
          assert.equal(value(NAME), "2");
          assert.equal(value(OTHER_NAME), "2");
          assert.equal(CodeTable.files.get(OTHER_NAME), file);
        });

        it("leaves loaded modules when they only have to be loaded", () => {
          loadModule();

          const codes = [
            [NAME, prepare(NAME)],
            [OTHER_NAME, prepare(OTHER_NAME)],
          ];

          assert.deepStrictEqual(finish(codes, yes), Type.atom("ok"));
          assert.equal(value(NAME), "1");
          assert.equal(value(OTHER_NAME), "2");
        });

        it("module with old code", () => {
          loadModule();
          loadModule();

          const result = finish([
            [OTHER_NAME, prepare(OTHER_NAME)],
            [NAME, prepare(NAME)],
          ]);

          assert.deepStrictEqual(result, moduleError(module, "not_purged"));
          assert.isFalse(CodeTable.isLoaded(OTHER_NAME));
        });

        it("sticky module", () => {
          loadModule();
          CodeTable.stick(NAME, true);

          assert.deepStrictEqual(
            finish([[NAME, prepare(NAME)]]),
            moduleError(module, "sticky_directory"),
          );

          assert.equal(value(NAME), "1");
        });
      });
    });

    // Client-only: the server ignores such a request, and its caller waits forever.
    it("raises ArgumentError if the server doesn't know the request", () => {
      const requests = [
        Type.atom("my_request"),
        Type.integer(1),
        Type.tuple(),
        Type.tuple([Type.atom("add_path")]),
        Type.tuple([Type.atom("all_loaded")]),
        Type.tuple([Type.atom("clear_cache")]),
        Type.tuple([Type.atom("get_path")]),
        Type.tuple([Type.atom("delete"), Type.integer(1)]),
        Type.tuple([
          Type.atom("load_module"),
          Type.atom("my_code"),
          Type.integer(1),
          file,
          Type.boolean(false),
          Type.boolean(false),
        ]),
        Type.tuple([Type.integer(1), module]),
      ];

      for (const request of requests) {
        assertBoxedError(
          () => call(request),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid destination"),
        );
      }
    });
  });

  it("get_mode/0", () => {
    assert.deepStrictEqual(
      Erlang_Code_Server["get_mode/0"](),
      Type.atom("interactive"),
    );
  });

  describe("is_loaded/1", () => {
    const is_loaded = Erlang_Code_Server["is_loaded/1"];

    it("module that was never loaded", () => {
      assertBoxedFalse(is_loaded(missingModule));
    });

    it("loaded module", () => {
      loadModule();

      assert.deepStrictEqual(
        is_loaded(module),
        Type.tuple([Type.atom("file"), file]),
      );
    });

    it("preloaded module", () => {
      assert.deepStrictEqual(
        is_loaded(Type.atom("erlang")),
        Type.tuple([Type.atom("file"), Type.atom("preloaded")]),
      );
    });

    it("module that erlang:delete_module/1 deleted", () => {
      loadModule();
      Erlang["delete_module/1"](module);

      assert.deepStrictEqual(
        is_loaded(module),
        Type.tuple([Type.atom("file"), file]),
      );
    });

    it("not an atom", () => {
      assertBoxedFalse(is_loaded(Type.integer(1)));
    });

    // Client-only: the server always has a code table.
    describe("on a page without the code table", () => {
      let codeTable;

      beforeEach(() => {
        codeTable = ERTS.codeTable;
        ERTS.codeTable = null;
      });

      afterEach(() => {
        ERTS.codeTable = codeTable;
      });

      it("loaded module", () => {
        assert.deepStrictEqual(
          is_loaded(Type.atom("erlang")),
          Type.tuple([Type.atom("file"), Type.list()]),
        );
      });

      it("module that isn't loaded", () => {
        assertBoxedFalse(is_loaded(missingModule));
      });

      it("not an atom", () => {
        assertBoxedFalse(is_loaded(Type.integer(1)));
      });
    });
  });

  describe("is_sticky/1", () => {
    const is_sticky = Erlang_Code_Server["is_sticky/1"];

    it("module of the server's own apps", () => {
      assertBoxedTrue(is_sticky(Type.atom("lists")));
    });

    it("preloaded module", () => {
      assertBoxedTrue(is_sticky(Type.atom("erlang")));
    });

    it("other module", () => {
      assertBoxedFalse(is_sticky(Type.alias("Enum")));
    });

    it("module that isn't loaded", () => {
      Erlang_Code_Server["call/1"](
        Type.tuple([Type.atom("stick_mod"), missingModule]),
      );

      assertBoxedFalse(is_sticky(missingModule));
    });

    it("raises ArgumentError if the argument is not an atom", () => {
      assertBoxedError(
        () => is_sticky(Type.integer(1)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an atom"),
      );
    });
  });
});
