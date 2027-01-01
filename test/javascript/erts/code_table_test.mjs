"use strict";

import {
  assert,
  assertBoxedError,
  buildBadFunctionErrorMsg,
  contextFixture,
  defineFunctionFixture,
  defineRuntimeGlobals,
  loadVersion,
  sinon,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import CodeLoader from "../../../assets/js/erts/code_loader.mjs";
import CodeTable from "../../../assets/js/erts/code_table.mjs";
import Erlang from "../../../assets/js/erlang/erlang.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import ProcessExit from "../../../assets/js/errors/process_exit.mjs";
import ProcessNumber from "../../../assets/js/erts/process_number.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import ScriptRegistry from "../../../assets/js/script_registry.mjs";
import Threads from "../../../assets/js/erts/threads.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// The functions of the scheduler that install() replaces.
const SCHEDULER_HOOKS = [
  "applyFunLast",
  "applyLast",
  "callFunLast",
  "dropFrame",
  "reset",
];

const NAME = "code_table_test_module";
const OTHER_NAME = "code_table_test_other_module";

const buildFun = (value) => () => Type.atom(value);

const define = (name, value, functionName = "version") =>
  Interpreter.defineErlangFunction(name, functionName, 0, buildFun(value));

const call = (name, functionName = "version") =>
  Type.atomToString(
    Interpreter.moduleProxy(name)[`${functionName}/0`](contextFixture()),
  );

const load = (name, value) => loadVersion(name, () => define(name, value));

// Defines a function that waits, and then returns.
const defineWaiting = (name, interpreter = Interpreter) =>
  interpreter.definePausableFunction(name, "wait", 0, () =>
    Scheduler.pause((stack) => stack.pop()),
  );

const loadWaiting = (name) =>
  loadVersion(name, (interpreter) => defineWaiting(name, interpreter));

const entryOf = (name, functionName = "wait") =>
  Interpreter.moduleProxy(name)[`${functionName}/0`].entry;

// Returns a new process that runs the given block, once it waits or has ended.
const spawnRunning = (entry) => {
  const process = Scheduler.spawn(entry, []);
  Scheduler.run();

  return process;
};

// Runs the given function as a script of the page.
const definePageScript = (fun) => {
  globalThis.Hologram.pendingScripts = [{define: fun, digest: "AAAAAAAA"}];

  try {
    ScriptRegistry.defineLoaded({});
  } finally {
    delete globalThis.Hologram.pendingScripts;
    ScriptRegistry.statuses.clear();
  }
};

// Has the page run the script that defines its functions with the given function, and then, after its
// code moved to another build and back, run it again, before one that runs the other function.
const definePageScriptTwice = (fun, laterFun) => {
  const script = {digest: "AAAAAAAA", path: "/hologram/chunk-AAAAAAAA.js"};

  try {
    globalThis.Hologram.pendingScripts = [{define: fun, digest: "AAAAAAAA"}];
    ScriptRegistry.defineLoaded({});

    ScriptRegistry.outdateScripts();
    ScriptRegistry.renew([script]);

    globalThis.Hologram.pendingScripts.push({
      define: laterFun,
      digest: "BBBBBBBB",
    });

    ScriptRegistry.defineLoaded({});
  } finally {
    delete globalThis.Hologram.pendingScripts;
    ScriptRegistry.defineFunctions.clear();
    ScriptRegistry.neededDigests.clear();
    ScriptRegistry.outdatedDigests.clear();
    ScriptRegistry.paths.clear();
    ScriptRegistry.reportedLoads.clear();
    ScriptRegistry.statuses.clear();
  }
};

describe("CodeTable", () => {
  beforeEach(() => {
    Scheduler.reset();
    ERTS.scheduler = Scheduler;
  });

  afterEach(() => {
    sinon.restore();
    Scheduler.reset();
    ERTS.scheduler = null;
    CodeTable.reset();
    CodeTable.takeModule(NAME);
    CodeTable.takeModule(OTHER_NAME);
  });

  describe("deleteModule()", () => {
    it("returns false for a module that isn't loaded", () => {
      assert.isFalse(CodeTable.deleteModule(NAME));
      assert.isFalse(CodeTable.hasOldCode(NAME));
    });

    it("leaves a module that came with the page", () => {
      define(NAME, "page");

      assert.isTrue(CodeTable.deleteModule(NAME));

      assert.equal(call(NAME), "page");
      assert.isFalse(CodeTable.hasOldCode(NAME));
    });

    it("turns a module loaded at run time into old code", () => {
      load(NAME, "v1");

      assert.isTrue(CodeTable.deleteModule(NAME));

      assert.isFalse(CodeTable.isLoaded(NAME));
      assert.isTrue(CodeTable.hasOldCode(NAME));
    });

    it("puts back the page's module when the version that replaced it is deleted", () => {
      define(NAME, "page");
      load(NAME, "v1");

      assert.isTrue(CodeTable.deleteModule(NAME));

      assert.equal(call(NAME), "page");
      assert.isTrue(CodeTable.hasOldCode(NAME));
    });

    it("returns true for a module whose code was deleted and purged", () => {
      load(NAME, "v1");
      CodeTable.deleteModule(NAME);
      CodeTable.purge(NAME);

      assert.isTrue(CodeTable.deleteModule(NAME));

      assert.isFalse(CodeTable.isLoaded(NAME));
      assert.isFalse(CodeTable.hasOldCode(NAME));
    });

    it("lets code that already runs in the deleted module go on", () => {
      load(NAME, "v1");
      const proxy = Interpreter.moduleProxy(NAME);

      CodeTable.deleteModule(NAME);

      assert.deepStrictEqual(
        proxy["version/0"](contextFixture()),
        Type.atom("v1"),
      );
    });
  });

  describe("hasOldCode()", () => {
    it("is false for a module loaded once", () => {
      load(NAME, "v1");

      assert.isFalse(CodeTable.hasOldCode(NAME));
    });

    it("is true for a module loaded at run time twice", () => {
      load(NAME, "v1");
      load(NAME, "v2");

      assert.isTrue(CodeTable.hasOldCode(NAME));
    });

    it("is false for a page's module that was replaced", () => {
      define(NAME, "page");
      load(NAME, "v1");

      assert.isFalse(CodeTable.hasOldCode(NAME));
    });
  });

  describe("install()", () => {
    // The query makes a new copy of the table, so that the one the other tests use stays installed.
    const installCopy = async (scheduler) => {
      const {default: Copy} =
        await import("../../../assets/js/erts/code_table.mjs?install");

      const deps = {
        ERTS: {argErrors: new Map(), scheduler},
        Interpreter: {definingScriptDigest: null, moduleMaps: []},
        Type,
      };

      Copy.install(deps);

      return {Copy, deps};
    };

    it("gives the table to ERTS", async () => {
      const {Copy, deps} = await installCopy(null);

      assert.equal(deps.ERTS.codeTable, Copy);
      assert.equal(ERTS.codeTable, CodeTable);
    });

    it("keeps the digest of the script being defined readable", async () => {
      const {deps} = await installCopy(null);
      assert.isNull(deps.Interpreter.definingScriptDigest);

      deps.Interpreter.definingScriptDigest = "AAAAAAAA";
      assert.equal(deps.Interpreter.definingScriptDigest, "AAAAAAAA");

      deps.Interpreter.definingScriptDigest = null;
      assert.isNull(deps.Interpreter.definingScriptDigest);
    });

    it("leaves the first table in place when the page runs a second copy of the script", async () => {
      const {default: Copy} =
        await import("../../../assets/js/erts/code_table.mjs?second");

      define(NAME, "page");
      load(NAME, "v1");
      load(NAME, "v2");

      definePageScript(() => {
        Copy.install({ERTS, Interpreter, Type});
        define(NAME, "page", "defined_later");
      });

      assert.equal(ERTS.codeTable, CodeTable);
      assert.equal(call(NAME), "v2");
      assert.isTrue(CodeTable.hasOldCode(NAME));
    });

    it("keeps the first install when the script runs again, and the scripts after it define the page's modules", () => {
      const {compiledLambda} = Interpreter;
      const install = sinon.spy(() => {
        CodeTable.install({ERTS, Interpreter, Type});
      });

      define(NAME, "page");
      load(NAME, "v1");

      definePageScriptTwice(install, () =>
        define(NAME, "page", "defined_later"),
      );

      sinon.assert.calledTwice(install);
      assert.equal(ERTS.codeTable, CodeTable);
      assert.equal(Interpreter.compiledLambda, compiledLambda);

      assert.equal(call(NAME), "v1");
      CodeTable.deleteModule(NAME);

      assert.equal(call(NAME), "page");
      assert.equal(call(NAME, "defined_later"), "page");
    });

    it("puts back the page's modules when the client's scheduler is reset", async () => {
      const {default: Copy} =
        await import("../../../assets/js/erts/code_table.mjs?scheduler");

      const originals = Object.fromEntries(
        SCHEDULER_HOOKS.map((name) => [name, Scheduler[name]]),
      );

      Copy.install({
        ERTS: {argErrors: new Map(), scheduler: Scheduler, structFields: {}},
        Interpreter: Object.create(Interpreter),
        Type,
      });

      ERTS.codeTable = Copy;

      try {
        define(NAME, "page");
        load(NAME, "v1");
        assert.equal(call(NAME), "v1");

        Scheduler.reset();

        assert.equal(call(NAME), "page");
      } finally {
        ERTS.codeTable = CodeTable;
        Object.assign(Scheduler, originals);
        Scheduler.reset();
      }
    });

    it("resets the table with the scheduler", async () => {
      const calls = [];

      const scheduler = {
        reset() {
          calls.push(["scheduler", this]);
        },
      };

      const {Copy} = await installCopy(scheduler);
      const originalReset = Copy.reset;
      Copy.reset = () => calls.push(["table"]);

      try {
        scheduler.reset();
      } finally {
        Copy.reset = originalReset;
      }

      assert.deepStrictEqual(calls, [["table"], ["scheduler", scheduler]]);
    });
  });

  describe("a decoded fun", () => {
    const MD5S = {
      page: Bitstring.fromBytes(new Uint8Array(16).fill(1)),
      v1: Bitstring.fromBytes(new Uint8Array(16).fill(2)),
      v2: Bitstring.fromBytes(new Uint8Array(16).fill(3)),
    };

    // Defines a version of the module that has a local fun, which returns the version's name.
    const defineWithFun = (value) => {
      define(NAME, value);

      return Interpreter.defineCompiledLambda(
        NAME,
        "-version/0-fun-0-",
        0,
        0,
        1,
        buildFun(value),
        MD5S[value],
      );
    };

    const loadWithFun = (value) =>
      loadVersion(NAME, () => defineWithFun(value));

    const encodeFun = (value) =>
      Erlang["term_to_binary/1"](
        Type.compiledFunctionOf(defineWithFun(value), []),
      );

    const callDecoded = (binary) =>
      Type.atomToString(
        Interpreter.callAnonymousFunction(
          Erlang["binary_to_term/1"](binary),
          [],
        ),
      );

    // The fun of each version, encoded without leaving anything of the versions.
    let funs;

    beforeEach(() => {
      funs = {page: encodeFun("page"), v1: encodeFun("v1")};
      CodeTable.takeModule(NAME);
    });

    it("runs the current version", () => {
      loadWithFun("v1");

      assert.equal(callDecoded(funs.v1), "v1");
    });

    it("runs the old code", () => {
      loadWithFun("v1");
      loadWithFun("v2");

      assert.equal(callDecoded(funs.v1), "v1");
      assert.equal(call(NAME), "v2");
    });

    it("runs the old code of a deleted module", () => {
      loadWithFun("v1");
      CodeTable.deleteModule(NAME);

      assert.equal(callDecoded(funs.v1), "v1");
      assert.isFalse(CodeTable.isLoaded(NAME));
      assert.isFalse(Interpreter.moduleMaps[0].has(NAME));
    });

    it("runs the page's version of a replaced module", () => {
      defineWithFun("page");
      loadWithFun("v1");

      assert.equal(callDecoded(funs.page), "page");
      assert.equal(callDecoded(funs.v1), "v1");
    });

    it("runs a version whose on_load function hasn't been accepted yet", () => {
      CodeLoader.finishLoading([
        {name: NAME, define: () => defineWithFun("v1"), onLoad: "version"},
      ]);

      assert.isTrue(CodeLoader.hasPendingCode(NAME));
      assert.equal(callDecoded(funs.v1), "v1");
    });

    it("doesn't run purged code of a module that has a current version", () => {
      loadWithFun("v1");
      loadWithFun("v2");
      CodeTable.purge(NAME);

      const fun = Erlang["binary_to_term/1"](funs.v1);

      assertBoxedError(
        () => Interpreter.callAnonymousFunction(fun, []),
        "BadFunctionError",
        buildBadFunctionErrorMsg(fun),
      );
    });

    it("doesn't run purged code of a module whose current version has no funs", () => {
      loadWithFun("v1");
      load(NAME, "v2");
      CodeTable.purge(NAME);

      const fun = Erlang["binary_to_term/1"](funs.v1);

      assertBoxedError(
        () => Interpreter.callAnonymousFunction(fun, []),
        "BadFunctionError",
        buildBadFunctionErrorMsg(fun),
      );
    });

    it("doesn't run purged code of a deleted module", () => {
      loadWithFun("v1");
      CodeTable.deleteModule(NAME);
      CodeTable.purge(NAME);

      const fun = Erlang["binary_to_term/1"](funs.v1);

      assertBoxedError(
        () => Interpreter.callAnonymousFunction(fun, []),
        "UndefinedFunctionError",
        "undefined function",
      );
    });
  });

  describe("isInOldCode()", () => {
    it("finds a process that waits in the old code", () => {
      loadWaiting(NAME);
      const process = spawnRunning(entryOf(NAME));

      assert.isFalse(CodeTable.isInOldCode(process, NAME));

      loadWaiting(NAME);

      assert.isTrue(CodeTable.isInOldCode(process, NAME));
      assert.isFalse(CodeTable.isInOldCode(process, OTHER_NAME));
    });

    it("finds a process that waits in the code of a deleted module", () => {
      loadWaiting(NAME);
      const process = spawnRunning(entryOf(NAME));
      CodeTable.deleteModule(NAME);

      assert.isTrue(CodeTable.isInOldCode(process, NAME));
    });

    it("doesn't find a process that waits in the current code", () => {
      loadWaiting(NAME);
      loadWaiting(NAME);
      const process = spawnRunning(entryOf(NAME));

      assert.isFalse(CodeTable.isInOldCode(process, NAME));
    });

    it("finds a process whose old code waits for a function of another module", () => {
      defineWaiting(OTHER_NAME);

      loadVersion(NAME, (interpreter) =>
        interpreter.definePausableFunction(NAME, "wait", 0, (stack) => {
          stack.push((nextStack) => nextStack.pop());
          return entryOf(OTHER_NAME);
        }),
      );

      const process = spawnRunning(entryOf(NAME));
      CodeTable.deleteModule(NAME);

      assert.isTrue(CodeTable.isInOldCode(process, NAME));
    });

    it("doesn't find a process once the old code has returned to its caller", () => {
      loadVersion(NAME, (interpreter) =>
        interpreter.definePausableFunction(NAME, "wait", 0, (stack) =>
          stack.pop(),
        ),
      );

      const process = spawnRunning((stack) => {
        stack.push(() => Scheduler.pause((nextStack) => nextStack.pop()));
        return entryOf(NAME);
      });

      CodeTable.deleteModule(NAME);

      assert.equal(process.status, "waiting");
      assert.isFalse(CodeTable.isInOldCode(process, NAME));
    });

    // One that starts with a fun is found (see the tests of the loader).
    it("doesn't find a process that hasn't started or has ended", () => {
      loadWaiting(NAME);
      const ended = spawnRunning(entryOf(NAME));
      Scheduler.resume(ended, []);
      Scheduler.run();
      const notStarted = Scheduler.spawn(entryOf(NAME), []);
      CodeTable.deleteModule(NAME);

      assert.equal(ended.status, "done");
      assert.isFalse(CodeTable.isInOldCode(ended, NAME));
      assert.isFalse(CodeTable.isInOldCode(notStarted, NAME));
    });

    it("is false for no process", () => {
      loadWaiting(NAME);
      CodeTable.deleteModule(NAME);

      assert.isFalse(CodeTable.isInOldCode(null, NAME));
      assert.isFalse(CodeTable.isInOldCode(undefined, NAME));
    });

    it("doesn't find a process that runs the page's code of a replaced module", () => {
      defineWaiting(NAME);
      const process = spawnRunning(entryOf(NAME));
      loadWaiting(NAME);
      loadWaiting(NAME);

      assert.isTrue(CodeTable.hasOldCode(NAME));
      assert.isFalse(CodeTable.isInOldCode(process, NAME));
    });
  });

  describe("isLoaded()", () => {
    it("tells whether the module has a current version", () => {
      assert.isFalse(CodeTable.isLoaded(NAME));

      define(NAME, "page");
      assert.isTrue(CodeTable.isLoaded(NAME));
    });
  });

  describe("isSticky()", () => {
    it("is true for the modules that the server makes sticky", () => {
      CodeTable.preLoadedNames = ["erlang"];
      CodeTable.stickyNames = ["lists"];

      try {
        assert.isTrue(CodeTable.isSticky("erlang"));
        assert.isTrue(CodeTable.isSticky("lists"));
        assert.isFalse(CodeTable.isSticky(NAME));
      } finally {
        CodeTable.preLoadedNames = [];
        CodeTable.stickyNames = [];
      }
    });
  });

  describe("loadedNames()", () => {
    it("lists the page's modules and the ones loaded at run time", () => {
      define(NAME, "page");
      load(OTHER_NAME, "v1");

      const result = CodeTable.loadedNames();

      assert.includeMembers(result, [NAME, OTHER_NAME, "erlang", "lists"]);
    });

    it("lists an Elixir module, and one whose name needs escaping", () => {
      const names = ["Elixir.CodeTableTest.Module", "code table test"];

      try {
        names.forEach((name) => load(name, "v1"));

        assert.includeMembers(CodeTable.loadedNames(), names);
      } finally {
        CodeTable.reset();
      }
    });

    it("lists a module that has only old code", () => {
      load(NAME, "v1");
      CodeTable.deleteModule(NAME);

      assert.include(CodeTable.loadedNames(), NAME);
    });

    it("lists a module with current and old code once", () => {
      load(NAME, "v1");
      load(NAME, "v2");

      const result = CodeTable.loadedNames().filter((name) => name === NAME);

      assert.deepStrictEqual(result, [NAME]);
    });

    it("doesn't list a module that was never loaded", () => {
      assert.notInclude(CodeTable.loadedNames(), NAME);
    });
  });

  describe("purge()", () => {
    it("returns false for a module without old code, and leaves its current code", () => {
      load(NAME, "v1");

      assert.isFalse(CodeTable.purge(NAME));
      assert.equal(call(NAME), "v1");
    });

    it("drops old code that no process runs", () => {
      loadWaiting(NAME);
      loadWaiting(NAME);
      const process = spawnRunning(entryOf(NAME));

      assert.isFalse(CodeTable.purge(NAME));

      assert.isFalse(CodeTable.hasOldCode(NAME));
      assert.isTrue(CodeTable.isLoaded(NAME));
      assert.equal(process.status, "waiting");
    });

    it("kills the processes that run the old code, and no others", () => {
      loadWaiting(NAME);
      loadWaiting(OTHER_NAME);
      const process1 = spawnRunning(entryOf(NAME));
      const process2 = spawnRunning(entryOf(NAME));
      const otherProcess = spawnRunning(entryOf(OTHER_NAME));
      CodeTable.deleteModule(NAME);

      assert.isTrue(CodeTable.purge(NAME));

      assert.deepStrictEqual(process1.exitReason, Type.atom("killed"));
      assert.deepStrictEqual(process2.exitReason, Type.atom("killed"));
      assert.isNull(otherProcess.exitReason);
      assert.isFalse(CodeTable.hasOldCode(NAME));
    });

    it("works from a spawned process of a web worker", () => {
      // Before the first spawn, which makes the root process with the worker's slot.
      ERTS.threads = Threads;
      Threads.ownSlot = 2;

      try {
        loadWaiting(NAME);
        const process = spawnRunning(entryOf(NAME));
        CodeTable.deleteModule(NAME);

        let isKilled;

        const caller = spawnRunning(() => {
          isKilled = CodeTable.purge(NAME);
          return Scheduler.state.stack.pop();
        });

        assert.equal(ProcessNumber.homeSlot(caller.id), 2);
        assert.isTrue(isKilled);
        assert.deepStrictEqual(process.exitReason, Type.atom("killed"));
      } finally {
        ERTS.threads = null;
        Threads.reset();
      }
    });

    it("goes on when an earlier process ended another one through a link", () => {
      loadWaiting(NAME);
      const process1 = spawnRunning(entryOf(NAME));
      const process2 = spawnRunning(entryOf(NAME));
      Scheduler.link(process1, process2);
      CodeTable.deleteModule(NAME);

      assert.isTrue(CodeTable.purge(NAME));

      assert.deepStrictEqual(process1.exitReason, Type.atom("killed"));
      assert.deepStrictEqual(process2.exitReason, Type.atom("killed"));
    });

    it("kills the running process too when it runs the old code, after the others", () => {
      let isAfterPurge = false;

      loadVersion(NAME, (interpreter) => {
        defineWaiting(NAME, interpreter);

        interpreter.definePausableFunction(NAME, "purge", 0, () =>
          Scheduler.pause((stack) => {
            CodeTable.purge(NAME);
            isAfterPurge = true;

            return stack.pop();
          }),
        );
      });

      const caller = spawnRunning(entryOf(NAME, "purge"));
      const process = spawnRunning(entryOf(NAME));
      CodeTable.deleteModule(NAME);

      Scheduler.resume(caller, []);
      Scheduler.run();

      assert.isFalse(isAfterPurge);
      assert.deepStrictEqual(caller.exitReason, Type.atom("killed"));
      assert.deepStrictEqual(process.exitReason, Type.atom("killed"));
      assert.isFalse(CodeTable.hasOldCode(NAME));
    });

    it("gives the first reason when several of the processes it kills end the running one", () => {
      loadWaiting(NAME);
      spawnRunning(entryOf(NAME));
      spawnRunning(entryOf(NAME));
      CodeTable.deleteModule(NAME);

      const first = new ProcessExit(Type.atom("first"));
      const exitSignal = sinon.stub(Scheduler, "exitSignal");
      exitSignal.onFirstCall().throws(first);
      exitSignal.onSecondCall().throws(new ProcessExit(Type.atom("second")));

      let error = null;

      try {
        CodeTable.purge(NAME);
      } catch (caught) {
        error = caught;
      }

      sinon.assert.calledTwice(exitSignal);
      assert.strictEqual(error, first);
    });

    it("leaves a fun of the old code working", () => {
      load(NAME, "v1");
      const fun = Interpreter.buildFunctionCapture(
        Type.atom(NAME),
        Type.atom("version"),
        0,
      );
      const proxy = Interpreter.moduleProxy(NAME);
      const compiledFun = Type.compiledFunction(
        Type.atom(NAME),
        "-my_fun/0-fun-0-",
        0,
        0,
        12345,
        [],
        proxy["version/0"],
      );

      CodeTable.deleteModule(NAME);
      CodeTable.purge(NAME);

      assert.deepStrictEqual(
        Interpreter.callAnonymousFunction(compiledFun, []),
        Type.atom("v1"),
      );

      assert.throws(() => Interpreter.callAnonymousFunction(fun, []));
    });
  });

  describe("reset()", () => {
    it("drops what was loaded at run time and puts back the page's modules", () => {
      define(NAME, "page");
      load(NAME, "v1");
      load(NAME, "v2");
      load(OTHER_NAME, "v1");
      CodeTable.files.set(OTHER_NAME, Type.charlist("my_file"));
      CodeTable.stick(OTHER_NAME, true);

      CodeLoader.finishLoading([
        {
          name: OTHER_NAME,
          define: () => define(OTHER_NAME, "v2"),
          onLoad: "init",
        },
      ]);

      CodeTable.reset();

      assert.equal(CodeTable.files.size, 0);
      assert.isFalse(CodeTable.isSticky(OTHER_NAME));
      assert.equal(call(NAME), "page");
      assert.isFalse(CodeTable.hasOldCode(NAME));
      assert.isFalse(CodeTable.isLoaded(OTHER_NAME));
      assert.isFalse(CodeLoader.hasPendingCode(OTHER_NAME));
    });
  });

  describe("serverFile()", () => {
    it("gives the file of a module loaded through the server, until the server deletes it", () => {
      const file = Type.charlist("my_file");
      load(NAME, "v1");
      CodeTable.files.set(NAME, file);
      CodeTable.deleteModule(NAME);

      assert.equal(CodeTable.serverFile(NAME), file);
    });

    it("gives an empty name for a module that came with the page", () => {
      define(NAME, "page");

      assert.deepStrictEqual(CodeTable.serverFile(NAME), Type.list());
    });

    it("still gives it when the page's module was deleted or replaced", () => {
      define(NAME, "page");
      CodeTable.deleteModule(NAME);
      assert.deepStrictEqual(CodeTable.serverFile(NAME), Type.list());

      load(NAME, "v1");
      assert.deepStrictEqual(CodeTable.serverFile(NAME), Type.list());
    });

    it("gives an empty name again when the version that replaced the page's module was deleted", () => {
      define(NAME, "page");
      load(NAME, "v1");
      CodeTable.files.set(NAME, Type.charlist("my_file"));
      CodeTable.deleteModule(NAME);

      assert.deepStrictEqual(CodeTable.serverFile(NAME), Type.list());
    });

    it("gives an empty name for a version that came with the page after the server's was deleted", () => {
      load(NAME, "v1");
      CodeTable.files.set(NAME, Type.charlist("my_file"));
      CodeTable.deleteModule(NAME);
      define(NAME, "page");

      assert.deepStrictEqual(CodeTable.serverFile(NAME), Type.list());
    });

    it("gives :preloaded for a preloaded module", () => {
      CodeTable.preLoadedNames = ["erlang"];

      try {
        assert.deepStrictEqual(
          CodeTable.serverFile("erlang"),
          Type.atom("preloaded"),
        );
      } finally {
        CodeTable.preLoadedNames = [];
      }
    });

    it("gives null for a module that the server doesn't know", () => {
      assert.isNull(CodeTable.serverFile(NAME));

      // Loaded with erlang:load_module/2, which the server isn't told about.
      load(NAME, "v1");
      assert.isNull(CodeTable.serverFile(NAME));
    });
  });

  describe("serverFiles()", () => {
    it("lists each module that the server knows, once", () => {
      const file = Type.charlist("my_file");
      define(NAME, "page");
      load(NAME, "v1");
      load(OTHER_NAME, "v1");

      const itemsOf = (name) =>
        CodeTable.serverFiles().filter(([itemName]) => itemName === name);

      assert.deepStrictEqual(itemsOf(NAME), [[NAME, Type.list()]]);
      assert.deepStrictEqual(itemsOf(OTHER_NAME), []);

      CodeTable.files.set(OTHER_NAME, file);
      assert.deepStrictEqual(itemsOf(OTHER_NAME), [[OTHER_NAME, file]]);

      CodeTable.deleteModule(OTHER_NAME);
      assert.deepStrictEqual(itemsOf(OTHER_NAME), [[OTHER_NAME, file]]);
    });
  });

  describe("softPurge()", () => {
    it("returns true for a module without old code, and leaves its current code", () => {
      load(NAME, "v1");

      assert.isTrue(CodeTable.softPurge(NAME));
      assert.equal(call(NAME), "v1");
    });

    it("drops old code that no process runs", () => {
      load(NAME, "v1");
      load(NAME, "v2");

      assert.isTrue(CodeTable.softPurge(NAME));

      assert.isFalse(CodeTable.hasOldCode(NAME));
      assert.equal(call(NAME), "v2");
    });

    it("keeps old code that a process runs, until the process is done with it", () => {
      loadWaiting(NAME);
      const process = spawnRunning(entryOf(NAME));
      CodeTable.deleteModule(NAME);

      assert.isFalse(CodeTable.softPurge(NAME));

      assert.isTrue(CodeTable.hasOldCode(NAME));
      assert.isNull(process.exitReason);

      Scheduler.resume(process, []);
      Scheduler.run();

      assert.isTrue(CodeTable.softPurge(NAME));
      assert.isFalse(CodeTable.hasOldCode(NAME));
    });
  });

  describe("stick()", () => {
    it("makes a module sticky or not, whatever the server makes it", () => {
      CodeTable.stickyNames = ["lists"];

      try {
        CodeTable.stick(NAME, true);
        CodeTable.stick("lists", false);

        assert.isTrue(CodeTable.isSticky(NAME));
        assert.isFalse(CodeTable.isSticky("lists"));

        CodeTable.stick(NAME, false);
        assert.isFalse(CodeTable.isSticky(NAME));
      } finally {
        CodeTable.stickyNames = [];
      }
    });
  });

  describe("tail calls out of a version loaded at run time", () => {
    const other = Type.atom(OTHER_NAME);
    const wait = Type.atom("wait");

    // A copy of the table hooked into the scheduler, since the test one was installed without it.
    let Copy;
    let InterpreterCopy;
    let originals;

    before(async () => {
      ({default: Copy} =
        await import("../../../assets/js/erts/code_table.mjs?tail_calls"));
    });

    beforeEach(() => {
      InterpreterCopy = Object.create(Interpreter);

      originals = Object.fromEntries(
        SCHEDULER_HOOKS.map((name) => [name, Scheduler[name]]),
      );

      Copy.install({
        ERTS: {
          argErrors: new Map(),
          INIT_PID: ERTS.INIT_PID,
          scheduler: Scheduler,
          structFields: {},
        },
        Interpreter: InterpreterCopy,
        Type,
      });

      // The loader works with the table that it finds here.
      ERTS.codeTable = Copy;
    });

    // The copy keeps the deps of its first install, which only sets the table on its own ERTS.
    afterEach(() => {
      Copy.reset();
      ERTS.codeTable = CodeTable;
      Object.assign(Scheduler, originals);
      globalThis.Hologram.config.stacktraces = false;
    });

    // Runs a version's function with the given code, then turns the version into old code, and
    // tells whether the waiting process still runs it.
    const isFoundAfter = (code) => {
      defineWaiting(OTHER_NAME);

      loadVersion(NAME, (interpreter) =>
        interpreter.definePausableFunction(NAME, "run", 0, code),
      );

      const process = spawnRunning(entryOf(NAME, "run"));
      assert.equal(process.status, "waiting");
      Copy.deleteModule(NAME);

      return Copy.isInOldCode(process, NAME);
    };

    const waitFun = () => Interpreter.buildFunctionCapture(other, wait, 0);

    for (const stacktraces of [false, true]) {
      describe(`with client stacktraces ${stacktraces ? "on" : "off"}`, () => {
        beforeEach(() => {
          globalThis.Hologram.config.stacktraces = stacktraces;
        });

        it("a tail call to a function known when compiling", () => {
          const isFound = isFoundAfter(() => {
            Scheduler.dropFrame();
            return entryOf(OTHER_NAME);
          });

          assert.isFalse(isFound);
        });

        it("applyLast()", () => {
          const isFound = isFoundAfter(() => {
            Interpreter.markTailCall();
            return Scheduler.applyLast(other, wait, Type.list());
          });

          assert.isFalse(isFound);
        });

        it("applyFunLast()", () => {
          const isFound = isFoundAfter(() => {
            Interpreter.markTailCall();
            return Scheduler.applyFunLast(waitFun(), Type.list());
          });

          assert.isFalse(isFound);
        });

        it("callFunLast()", () => {
          const isFound = isFoundAfter(() => {
            Interpreter.markTailCall();
            return Scheduler.callFunLast(waitFun(), []);
          });

          assert.isFalse(isFound);
        });

        it("a call that isn't a tail call keeps the function's marker", () => {
          const isFound = isFoundAfter((stack) => {
            stack.push((nextStack) => nextStack.pop());
            return entryOf(OTHER_NAME);
          });

          assert.isTrue(isFound);
        });

        it("a tail call of code that runs as a call inside its function keeps the function's marker", () => {
          const isFound = isFoundAfter((stack) => {
            stack.push((nextStack) => nextStack.pop());
            Scheduler.dropFrame();
            return entryOf(OTHER_NAME);
          });

          assert.isTrue(isFound);
        });

        it("yield() in a tail call keeps the function's marker until the process goes on", () => {
          loadVersion(NAME, (interpreter) =>
            interpreter.definePausableFunction(
              NAME,
              "run",
              0,
              () => Scheduler.yield,
            ),
          );

          // Ready before the process yields, so it runs between the yield and what comes after it.
          let isFound = null;
          const process = Scheduler.spawn((stack) => {
            stack.push(() => Scheduler.pause((nextStack) => nextStack.pop()));
            return entryOf(NAME, "run");
          }, []);

          Scheduler.spawn((stack) => {
            Copy.deleteModule(NAME);
            isFound = Copy.isInOldCode(process, NAME);

            return stack.pop();
          }, []);

          Scheduler.run();

          assert.isTrue(isFound);
          assert.equal(process.status, "waiting");
          assert.isFalse(Copy.isInOldCode(process, NAME));
        });

        it("the process returns to the caller of the version's function", () => {
          defineWaiting(OTHER_NAME);
          let hasReturned = false;

          loadVersion(NAME, (interpreter) =>
            interpreter.definePausableFunction(NAME, "run", 0, () => {
              Scheduler.dropFrame();
              return entryOf(OTHER_NAME);
            }),
          );

          const process = spawnRunning((stack) => {
            stack.push((nextStack) => {
              hasReturned = true;
              return nextStack.pop();
            });

            return entryOf(NAME, "run");
          });

          Scheduler.resume(process, []);
          Scheduler.run();

          assert.isTrue(hasReturned);
          assert.equal(process.status, "done");
        });
      });
    }
  });

  describe("takeModule() and putModule()", () => {
    const lambda = () => null;
    const uniq = "0".repeat(32);

    const defineEverything = () => {
      define(NAME, "v1");
      Interpreter.defineCompiledLambda(NAME, "f", 0, 0, 1, lambda, uniq);
      Interpreter.defineNativeRecord(NAME, "my_record", true, ["a"], []);

      Interpreter.defineModuleInfo(NAME, ["version", 0, 1], [], () => [
        Type.list(),
        Type.list(),
        Type.bitstring("my_md5"),
      ]);
    };

    it("take out and put back everything the runtime keeps of the module", () => {
      defineEverything();

      const proxy = Interpreter.moduleProxy(NAME);
      const info = Interpreter.moduleInfo(NAME);
      const lambdaEntry = Interpreter.compiledLambda(NAME, 0, 1, uniq);
      const record = Interpreter.nativeRecordEntry(NAME, "my_record");

      assert.isNotNull(lambdaEntry);

      const instance = CodeTable.takeModule(NAME);

      assert.isUndefined(Interpreter.moduleProxy(NAME));
      assert.isUndefined(Interpreter.moduleInfo(NAME));
      assert.isNull(Interpreter.compiledLambda(NAME, 0, 1, uniq));
      assert.isUndefined(Interpreter.nativeRecordEntry(NAME, "my_record"));

      CodeTable.putModule(NAME, instance);

      assert.equal(Interpreter.moduleProxy(NAME), proxy);
      assert.equal(Interpreter.moduleInfo(NAME), info);
      assert.equal(Interpreter.compiledLambda(NAME, 0, 1, uniq), lambdaEntry);

      assert.equal(Interpreter.nativeRecordEntry(NAME, "my_record"), record);
    });

    it("take an empty instance of a module that isn't loaded, and put it back", () => {
      const instance = CodeTable.takeModule(NAME);

      assert.deepStrictEqual(instance, {
        proxy: undefined,
        lambdas: undefined,
        info: undefined,
        records: undefined,
        clauseHeads: undefined,
        structFields: undefined,
        marker: undefined,
      });

      CodeTable.putModule(NAME, instance);

      assert.isFalse(CodeTable.isLoaded(NAME));
      assert.isUndefined(Interpreter.moduleInfo(NAME));
    });

    it("take the clause heads of the module, not the ones of a module nested in it", () => {
      const parent = "CodeTableTest.Parent";
      const child = "CodeTableTest.Parent.Child";
      const heads = [{params: [], guards: []}];

      for (const module of [parent, child]) {
        defineFunctionFixture(module, "my_fun", 0, "public", []);
        Interpreter.defineFunctionClauseHeads(
          module,
          "my_fun",
          0,
          "def",
          heads,
        );
      }

      const readHeads = (module) =>
        Interpreter.functionClauseHeads(module, "my_fun", 0);

      const parentHeads = readHeads(parent);
      const childHeads = readHeads(child);

      try {
        const instance = CodeTable.takeModule(`Elixir.${parent}`);

        assert.isNull(readHeads(parent));
        assert.equal(readHeads(child), childHeads);

        CodeTable.putModule(`Elixir.${parent}`, instance);

        assert.equal(readHeads(parent), parentHeads);
      } finally {
        CodeTable.takeModule(`Elixir.${parent}`);
        CodeTable.takeModule(`Elixir.${child}`);
      }
    });

    it("take and put back the clause heads of a function that isn't exported", () => {
      const name = "Elixir.CodeTableTest.Private";
      const heads = [{params: [], guards: []}];

      Interpreter.defineFunctionClauseHeads(
        "CodeTableTest.Private",
        "my_private_fun",
        0,
        "defp",
        heads,
      );

      const readHeads = () =>
        Interpreter.functionClauseHeads(
          "CodeTableTest.Private",
          "my_private_fun",
          0,
        );

      try {
        const instance = CodeTable.takeModule(name);
        assert.isNull(readHeads());

        CodeTable.putModule(name, instance);
        assert.equal(readHeads().clauses, heads);
      } finally {
        CodeTable.takeModule(name);
      }
    });

    it("take and put back the field names of the module's struct", () => {
      const alias = Type.alias("CodeTableTest.Struct");
      const fields = ["b", "a"];

      ERTS.registerStructFields({"CodeTableTest.Struct": fields});

      try {
        const instance = CodeTable.takeModule("Elixir.CodeTableTest.Struct");
        assert.isNull(ERTS.structFieldNames(alias));

        CodeTable.putModule("Elixir.CodeTableTest.Struct", instance);
        assert.equal(ERTS.structFieldNames(alias), fields);
      } finally {
        CodeTable.takeModule("Elixir.CodeTableTest.Struct");
      }
    });

    it("leave the clause heads of the Elixir module named like an Erlang one", () => {
      const heads = [{params: [], guards: []}];

      Interpreter.defineFunctionClauseHeads(
        "CodeTableTest",
        "my_fun",
        0,
        "def",
        heads,
      );

      try {
        assert.isUndefined(CodeTable.takeModule("CodeTableTest").clauseHeads);

        assert.equal(
          Interpreter.functionClauseHeads("CodeTableTest", "my_fun", 0).clauses,
          heads,
        );
      } finally {
        CodeTable.takeModule("Elixir.CodeTableTest");
      }
    });

    it("take nothing for a module named like a property every object has", () => {
      const name = "Elixir.constructor";
      const instance = CodeTable.takeModule(name);

      assert.isUndefined(instance.clauseHeads);
      assert.isUndefined(instance.structFields);

      CodeTable.putModule(name, instance);

      assert.isNull(ERTS.structFieldNames(Type.atom(name)));
    });

    it("take the clause heads of a module named like a property every object has", () => {
      const heads = [{params: [], guards: []}];
      const readHeads = () =>
        Interpreter.functionClauseHeads("constructor", "my_fun", 0);

      Interpreter.defineFunctionClauseHeads(
        "constructor",
        "my_fun",
        0,
        "def",
        heads,
      );

      const instance = CodeTable.takeModule("Elixir.constructor");

      assert.equal(instance.clauseHeads["my_fun/0"].clauses, heads);
      assert.isNull(readHeads());
    });

    it("leave the clause heads of Elixir.null when they take an Erlang module", () => {
      Interpreter.defineFunctionClauseHeads("null", "my_fun", 0, "def", []);

      try {
        assert.isUndefined(CodeTable.takeModule(NAME).clauseHeads);
        assert.isNotNull(Interpreter.functionClauseHeads("null", "my_fun", 0));
      } finally {
        CodeTable.takeModule("Elixir.null");
      }
    });
  });
});
