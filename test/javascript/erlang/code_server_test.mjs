"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedFalse,
  assertBoxedTrue,
  buildArgumentErrorMsg,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import CodeTable from "../../../assets/js/erts/code_table.mjs";
import Erlang from "../../../assets/js/erlang/erlang.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Erlang_Code_Server from "../../../assets/js/erlang/code_server.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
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
    CodeTable.loadModule(NAME, () =>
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

    // Client-only test: OTP's server crashes, which stops the node.
    it("del_path with a bad name", () => {
      assertCall([Type.atom("del_path"), Type.integer(1)], badName);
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

    // The client gives an empty path.
    it("get_path", () => {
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

    // Client-only test: the server ignores such a request, and its caller waits forever.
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
