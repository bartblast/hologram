"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedFalse,
  assertBoxedTrue,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
  loadVersion,
} from "../support/helpers.mjs";

import CodeLoader from "../../../assets/js/erts/code_loader.mjs";
import CodeTable from "../../../assets/js/erts/code_table.mjs";
import Erlang_Erts_Code_Purger from "../../../assets/js/erlang/erts_code_purger.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/erts_code_purger_test.exs
// Always update both together.

describe("Erlang_Erts_Code_Purger", () => {
  const NAME = "erts_code_purger_test_module";
  const module = Type.atom(NAME);

  const loadModule = () =>
    loadVersion(NAME, (interpreter) =>
      interpreter.definePausableFunction(NAME, "wait", 0, () =>
        Scheduler.pause((stack) => stack.pop()),
      ),
    );

  // Returns a process that waits in the current code of the module.
  const spawnWaiting = () => {
    const process = Scheduler.spawn(
      Interpreter.moduleProxy(NAME)["wait/0"].entry,
      [],
    );

    Scheduler.run();
    assert.equal(process.status, "waiting");

    return process;
  };

  beforeEach(() => {
    Scheduler.reset();
    ERTS.scheduler = Scheduler;
  });

  afterEach(() => {
    Scheduler.reset();
    ERTS.scheduler = null;
    CodeTable.reset();
  });

  describe("finish_after_on_load/2", () => {
    const finish_after_on_load =
      Erlang_Erts_Code_Purger["finish_after_on_load/2"];

    const compileModule = CodeLoader.compileModule;

    // Starts loading a version of the module that has an on_load function.
    const loadPending = () => {
      CodeLoader.compileModule = () => ({
        define: (interpreter) =>
          interpreter.definePausableFunction(NAME, "init", 0, (stack) =>
            stack.pop(),
          ),
        onLoad: "init",
      });

      const reference = CodeLoader.prepare(NAME, Type.bitstring(""));
      CodeLoader.finishLoading([CodeLoader.preparedCode(reference)]);
    };

    afterEach(() => {
      CodeLoader.compileModule = compileModule;
    });

    it("makes the module current when the function gave ok", () => {
      loadPending();

      assert.deepStrictEqual(
        finish_after_on_load(module, Type.boolean(true)),
        Type.atom("ok"),
      );

      assert.isTrue(CodeTable.isLoaded(NAME));
      assert.isFalse(CodeLoader.hasPendingCode(NAME));
    });

    it("drops the module's new version when the function failed", () => {
      loadPending();

      assert.deepStrictEqual(
        finish_after_on_load(module, Type.boolean(false)),
        Type.atom("ok"),
      );

      assert.isFalse(CodeTable.isLoaded(NAME));
      assert.isFalse(CodeLoader.hasPendingCode(NAME));
    });

    // Client-only: on the server the caller waits forever, or the purger's crash stops the VM.
    it("raises ArgumentError for a module that isn't being loaded, or an argument of another type", () => {
      const cases = [
        [module, Type.boolean(true)],
        [Type.integer(1), Type.boolean(true)],
        [module, Type.integer(1)],
      ];

      for (const args of cases) {
        assertBoxedError(
          () => finish_after_on_load(...args),
          "ArgumentError",
          "argument error",
        );
      }
    });
  });

  describe("purge/1", () => {
    const purge = Erlang_Erts_Code_Purger["purge/1"];

    const assertPurge = (hadOldCode, didKill) =>
      assert.deepStrictEqual(
        purge(module),
        Type.tuple([Type.boolean(hadOldCode), Type.boolean(didKill)]),
      );

    it("module that was never loaded", () => {
      assertPurge(false, false);
    });

    it("module without old code", () => {
      loadModule();

      assertPurge(false, false);
      assert.isTrue(CodeTable.isLoaded(NAME));
    });

    it("module with old code that no process runs", () => {
      loadModule();
      CodeTable.deleteModule(NAME);

      assertPurge(true, false);
      assertPurge(false, false);
    });

    it("kills a process that waits in the old code", () => {
      loadModule();
      const process = spawnWaiting();
      loadModule();

      assertPurge(true, true);

      assert.deepStrictEqual(process.exitReason, Type.atom("killed"));
      assert.isFalse(CodeTable.hasOldCode(NAME));
    });

    it("leaves a process that waits in the current code", () => {
      loadModule();
      loadModule();
      const process = spawnWaiting();

      assertPurge(true, false);

      assert.equal(process.status, "waiting");
    });

    it("raises FunctionClauseError if the argument is not an atom", () => {
      assertBoxedError(
        () => purge(Type.integer(1)),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":erts_code_purger.purge/1", [
          Type.integer(1),
        ]),
      );
    });
  });

  describe("soft_purge/1", () => {
    const softPurge = Erlang_Erts_Code_Purger["soft_purge/1"];

    it("module that was never loaded", () => {
      assertBoxedTrue(softPurge(module));
    });

    it("module with old code that no process runs", () => {
      loadModule();
      CodeTable.deleteModule(NAME);

      assertBoxedTrue(softPurge(module));
      assert.isFalse(CodeTable.hasOldCode(NAME));
    });

    it("keeps old code that a process waits in, and the process", () => {
      loadModule();
      const process = spawnWaiting();
      CodeTable.deleteModule(NAME);

      assertBoxedFalse(softPurge(module));

      assert.isTrue(CodeTable.hasOldCode(NAME));
      assert.equal(process.status, "waiting");
    });

    // Client-only: the call never returns on the BEAM
    it("raises ArgumentError if the argument is not an atom", () => {
      assertBoxedError(
        () => softPurge(Type.integer(1)),
        "ArgumentError",
        "argument error",
      );
    });
  });
});
