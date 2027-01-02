"use strict";

import {
  assert,
  assertBoxedError,
  contextFixture,
  defineRuntimeGlobals,
  loadVersion,
  sinon,
} from "../support/helpers.mjs";

import CodeLoader from "../../../assets/js/erts/code_loader.mjs";
import CodeTable from "../../../assets/js/erts/code_table.mjs";
import Erlang from "../../../assets/js/erlang/erlang.mjs";
import Erlang_Erts_Code_Purger from "../../../assets/js/erlang/erts_code_purger.mjs";
import Erlang_Ets from "../../../assets/js/erlang/ets.mjs";
import Erlang_Global from "../../../assets/js/erlang/global.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import ProcessExit from "../../../assets/js/errors/process_exit.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import ScriptRegistry from "../../../assets/js/script_registry.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const NAME = "code_loader_test_module";
const OTHER_NAME = "code_loader_test_other_module";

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

// Returns a new process that runs the given block, once it waits or has ended.
const spawnRunning = (entry) => {
  const process = Scheduler.spawn(entry, []);
  Scheduler.run();

  return process;
};

// Makes the loader compile every BEAM file to the given {define, onLoad} object.
const compileTo = (compiled) => {
  CodeLoader.compileModule = () => compiled;
};

// Returns the prepared code of the given module, whose version/0 gives the given value.
const prepare = (name, value, onLoad = null) => {
  compileTo({
    define: (interpreter) => {
      define(name, value);

      if (onLoad !== null) {
        interpreter.definePausableFunction(name, "init", 0, onLoad);
      }
    },
    onLoad: onLoad === null ? null : "init",
  });

  return CodeLoader.preparedCode(CodeLoader.prepare(name, Type.bitstring("")));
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

describe("CodeLoader", () => {
  const compileModule = CodeLoader.compileModule;

  beforeEach(() => {
    Scheduler.reset();
    ERTS.scheduler = Scheduler;

    // The loader was installed without the scheduler (see defineRuntimeGlobals()).
    Scheduler.startMarker = CodeLoader.startMarker;
  });

  afterEach(() => {
    sinon.restore();
    Scheduler.reset();
    Scheduler.startMarker = null;
    ERTS.scheduler = null;
    CodeTable.reset();
    CodeTable.takeModule(NAME);
    CodeTable.takeModule(OTHER_NAME);
    CodeLoader.compileModule = compileModule;
  });

  describe("callOnLoad()", () => {
    it("returns what the function gives, and tells that it runs only while it does", () => {
      const isRunningIn = [];

      const code = prepare(NAME, "v1", (stack) => {
        isRunningIn.push(
          CodeLoader.isOnLoadRunning(NAME),
          CodeLoader.isOnLoadRunning(OTHER_NAME),
        );
        Scheduler.state.x[0] = Type.atom("ok");

        return stack.pop();
      });

      CodeLoader.finishLoading([code]);
      assert.isFalse(CodeLoader.isOnLoadRunning(NAME));

      assert.deepStrictEqual(CodeLoader.callOnLoad(NAME), Type.atom("ok"));

      assert.deepStrictEqual(isRunningIn, [true, false]);
      assert.isFalse(CodeLoader.isOnLoadRunning(NAME));
    });

    it("runs the function in a process that is in no call it was spawned with", () => {
      let restingCall = null;

      const code = prepare(NAME, "v1", (stack) => {
        restingCall = Scheduler.current().restingCall;
        Scheduler.state.x[0] = Type.atom("ok");

        return stack.pop();
      });

      CodeLoader.finishLoading([code]);
      restingCall = "not run";
      CodeLoader.callOnLoad(NAME);

      assert.isNull(restingCall);
    });

    it("still runs after a nested call of the function returns", () => {
      const isRunningIn = [];
      let isNested = false;

      const code = prepare(NAME, "v1", (stack) => {
        if (!isNested) {
          isNested = true;
          CodeLoader.callOnLoad(NAME);
          isRunningIn.push(CodeLoader.isOnLoadRunning(NAME));
        }

        Scheduler.state.x[0] = Type.atom("ok");

        return stack.pop();
      });

      CodeLoader.finishLoading([code]);
      CodeLoader.callOnLoad(NAME);

      assert.deepStrictEqual(isRunningIn, [true]);
      assert.isFalse(CodeLoader.isOnLoadRunning(NAME));
    });

    it("doesn't run any more when the function raises", () => {
      const code = prepare(NAME, "v1", () => {
        throw new Error("my error");
      });

      CodeLoader.finishLoading([code]);

      assert.throws(() => CodeLoader.callOnLoad(NAME), "my error");
      assert.isFalse(CodeLoader.isOnLoadRunning(NAME));
      assert.isTrue(CodeLoader.hasPendingCode(NAME));
    });
  });

  describe("compileModule()", () => {
    it("raises an error that names the issue it waits for", () => {
      assert.throws(
        () => CodeLoader.compileModule(Type.bitstring("")),
        HologramInterpreterError,
        /:erts_internal\.prepare_loading\/2 is not yet ported for BEAM files \(see https:\/\/github\.com\/bartblast\/hologram\/issues\/3297\)/,
      );
    });
  });

  describe("finishLoading()", () => {
    it("makes the prepared code of several modules current", () => {
      load(OTHER_NAME, "v1");
      const codes = [prepare(NAME, "a"), prepare(OTHER_NAME, "b")];

      // Preparing doesn't load anything.
      assert.isFalse(CodeTable.isLoaded(NAME));

      assert.isNull(CodeLoader.finishLoading(codes));

      assert.equal(call(NAME), "a");
      assert.equal(call(OTHER_NAME), "b");
      assert.isFalse(CodeTable.hasOldCode(NAME));
      assert.isTrue(CodeTable.hasOldCode(OTHER_NAME));
    });

    it("loads nothing for an empty list", () => {
      assert.isNull(CodeLoader.finishLoading([]));
    });

    it("loads nothing when a module is there twice", () => {
      const codes = [
        prepare(NAME, "a"),
        prepare(OTHER_NAME, "b"),
        prepare(NAME, "c"),
      ];

      assert.deepStrictEqual(CodeLoader.finishLoading(codes), [
        "duplicated",
        [NAME],
      ]);

      assert.isFalse(CodeTable.isLoaded(NAME));
      assert.isFalse(CodeTable.isLoaded(OTHER_NAME));
    });

    it("loads nothing when a module has old code that isn't purged", () => {
      load(NAME, "v1");
      load(NAME, "v2");
      const codes = [prepare(OTHER_NAME, "a"), prepare(NAME, "v3")];

      assert.deepStrictEqual(CodeLoader.finishLoading(codes), [
        "not_purged",
        [NAME],
      ]);

      assert.equal(call(NAME), "v2");
      assert.isFalse(CodeTable.isLoaded(OTHER_NAME));

      // The code can still be loaded.
      CodeTable.purge(NAME);
      assert.isNull(CodeLoader.finishLoading(codes));
      assert.equal(call(NAME), "v3");
    });

    it("loads a module that has old code but no current code", () => {
      load(NAME, "v1");
      CodeTable.deleteModule(NAME);

      assert.isNull(CodeLoader.finishLoading([prepare(NAME, "v2")]));

      assert.equal(call(NAME), "v2");
      assert.isTrue(CodeTable.hasOldCode(NAME));
    });

    it("keeps the code of a module with an on_load function as pending", () => {
      load(NAME, "v1");

      const result = CodeLoader.finishLoading([
        prepare(NAME, "v2", (stack) => stack.pop()),
      ]);

      assert.deepStrictEqual(result, ["on_load", [NAME]]);
      assert.isTrue(CodeLoader.hasPendingCode(NAME));
      assert.equal(call(NAME), "v1");
      assert.isFalse(CodeTable.hasOldCode(NAME));
    });
  });

  describe("finishOnLoad()", () => {
    // The module's on_load function starts a process that waits in the pending code.
    const loadPending = () => {
      let process = null;

      const code = prepare(NAME, "v2", (stack) => stack.pop());
      const {define: defineVersion} = code;

      code.define = (interpreter) => {
        defineVersion(interpreter);
        process = defineWaiting(NAME, interpreter).entry;
      };

      CodeLoader.finishLoading([code]);

      return spawnRunning(process);
    };

    it("makes the pending version current when it's kept", () => {
      load(NAME, "v1");
      const process = loadPending();

      CodeLoader.finishOnLoad(NAME, true);

      assert.equal(call(NAME), "v2");
      assert.isTrue(CodeTable.hasOldCode(NAME));
      assert.isFalse(CodeLoader.hasPendingCode(NAME));
      assert.isNull(process.exitReason);
    });

    it("drops the pending version and kills its processes when it isn't kept", () => {
      load(NAME, "v1");
      const process = loadPending();

      CodeLoader.finishOnLoad(NAME, false);

      assert.equal(call(NAME), "v1");
      assert.isFalse(CodeTable.hasOldCode(NAME));
      assert.isFalse(CodeLoader.hasPendingCode(NAME));
      assert.deepStrictEqual(process.exitReason, Type.atom("killed"));
    });

    describe("process that the on_load function started", () => {
      // Returns the process, which starts at the pending version's wait/0, or at what the given function
      // returns for it.
      const loadStarting = (entryFor = (entry) => entry) => {
        let entry = null;
        let process = null;

        const code = prepare(NAME, "v2", (stack) => {
          process = Scheduler.spawn(entryFor(entry), []);

          return stack.pop();
        });

        const {define: defineVersion} = code;

        code.define = (interpreter) => {
          defineVersion(interpreter);
          entry = defineWaiting(NAME, interpreter).entry;
        };

        CodeLoader.finishLoading([code]);
        CodeLoader.callOnLoad(NAME);

        return process;
      };

      it("goes on when the version is kept", () => {
        const process = loadStarting();
        CodeLoader.finishOnLoad(NAME, true);
        Scheduler.run();

        assert.equal(process.status, "waiting");
      });

      it("raises undef when it gets to a dropped version", () => {
        const process = loadStarting();
        CodeLoader.finishOnLoad(NAME, false);
        Scheduler.run();

        const [reason] = Type.tupleToArray(process.exitReason);
        assert.deepStrictEqual(reason, Type.atom("undef"));
      });

      it("goes on in other code when the version is dropped", () => {
        const process = loadStarting(
          () => () => Scheduler.pause((stack) => stack.pop()),
        );

        CodeLoader.finishOnLoad(NAME, false);
        Scheduler.run();

        assert.equal(process.status, "waiting");
      });
    });
  });

  describe("finishLoading() of a single version", () => {
    it("makes the new version the current one, with none of the former one's functions", () => {
      load(NAME, "v1");
      define(NAME, "v1", "only_in_v1");
      load(NAME, "v2");

      assert.equal(call(NAME), "v2");

      assert.isFalse(
        Object.hasOwn(Interpreter.moduleProxy(NAME), "only_in_v1/0"),
      );
    });

    it("gives a later script of the page's functions to the page's module", () => {
      define(NAME, "page");
      load(NAME, "v1");

      definePageScript(() => define(NAME, "page", "defined_later"));

      assert.equal(call(NAME), "v1");

      assert.isFalse(
        Object.hasOwn(Interpreter.moduleProxy(NAME), "defined_later/0"),
      );

      CodeTable.deleteModule(NAME);

      assert.equal(call(NAME), "page");
      assert.equal(call(NAME, "defined_later"), "page");
    });

    it("keeps a module that only a later script of the page has", () => {
      load(NAME, "v1");

      definePageScript(() => define(NAME, "page"));

      assert.equal(call(NAME), "v1");

      CodeTable.deleteModule(NAME);

      assert.equal(call(NAME), "page");
    });

    it("keeps the current version when the new version's code raises", () => {
      load(NAME, "v1");

      assert.throws(
        () =>
          loadVersion(NAME, () => {
            define(NAME, "v2");
            throw new Error("my error");
          }),
        "my error",
      );

      assert.equal(call(NAME), "v1");
      assert.isFalse(CodeTable.hasOldCode(NAME));
    });

    it("puts the loaded version back when a script of the page raises", () => {
      define(NAME, "page");
      load(NAME, "v1");

      assert.throws(() => {
        Interpreter.definingScriptDigest = "AAAAAAAA";

        try {
          assert.equal(call(NAME), "page");
          throw new Error("my error");
        } finally {
          Interpreter.definingScriptDigest = null;
        }
      }, "my error");

      assert.equal(call(NAME), "v1");
    });

    it("keeps the page's modules in place between two scripts defined in one go", () => {
      define(NAME, "page");
      load(NAME, "v1");

      try {
        Interpreter.definingScriptDigest = "AAAAAAAA";
        Interpreter.definingScriptDigest = "BBBBBBBB";

        assert.equal(call(NAME), "page");
      } finally {
        Interpreter.definingScriptDigest = null;
      }

      assert.equal(call(NAME), "v1");
    });
  });

  describe("prepare()", () => {
    it("raises a clear error in a build with pausable execution off", () => {
      ERTS.scheduler = null;

      assert.throws(
        () => prepare(NAME, "v1"),
        HologramInterpreterError,
        "loading a module on the client needs pausable execution, which is off",
      );
    });
  });

  describe("preparedCode()", () => {
    it("returns null for terms that aren't prepared code", () => {
      const reference = ERTS.registerNativeObject({});

      for (const term of [
        Type.atom("abc"),
        Type.reference("a@b", 0, [1]),
        reference,
      ]) {
        assert.isNull(CodeLoader.preparedCode(term));
      }
    });

    it("returns null once the code is loaded", () => {
      compileTo({define: () => define(NAME, "v1"), onLoad: null});
      const reference = CodeLoader.prepare(NAME, Type.bitstring(""));

      assert.equal(CodeLoader.preparedCode(reference).name, NAME);

      CodeLoader.finishLoading([CodeLoader.preparedCode(reference)]);

      assert.isNull(CodeLoader.preparedCode(reference));
    });
  });

  describe("records that a version creates of its own module", () => {
    // Defines a record with the given fields, and create/0, which creates one with the given value in
    // the first field. An exported record can also be created from outside.
    const defineRecord = (interpreter, fieldNames, value) => {
      const {createNativeRecord} = interpreter;

      Interpreter.defineNativeRecord(
        NAME,
        "my_record",
        true,
        fieldNames.map((fieldName) => Type.atom(fieldName)),
        fieldNames.map(() => Type.atom("my_default")),
      );

      Interpreter.defineErlangFunction(NAME, "create", 0, () =>
        createNativeRecord(
          NAME,
          "my_record",
          false,
          [fieldNames[0]],
          [Type.integer(value)],
          true,
        ),
      );
    };

    const loadRecord = (fieldNames, value) =>
      loadVersion(NAME, (interpreter) =>
        defineRecord(interpreter, fieldNames, value),
      );

    const creator = () => {
      const fun = Interpreter.moduleProxy(NAME)["create/0"];
      return () => fun(contextFixture());
    };

    const fieldNamesOf = (record) =>
      Type.nativeRecordFieldNames(record).map((name) =>
        Type.atomToString(name),
      );

    const assertRecord = (record, fieldNames, value) => {
      assert.deepStrictEqual(fieldNamesOf(record), fieldNames);

      assert.deepStrictEqual(
        Type.nativeRecordGet(record, fieldNames[0]),
        Type.integer(value),
      );
    };

    const createFromOutside = () =>
      Interpreter.createNativeRecord(NAME, "my_record", true, [], [], true);

    it("are made as the version declares them, also when it's old code", () => {
      loadRecord(["a", "b"], 1);
      const createV1 = creator();
      loadRecord(["c"], 2);
      const createV2 = creator();

      assertRecord(createV1(), ["a", "b"], 1);
      assertRecord(createV2(), ["c"], 2);

      CodeTable.purge(NAME);
      load(NAME, "v3");

      assertRecord(createV2(), ["c"], 2);
    });

    it("are made as the page's module declares them after a version replaced it", () => {
      defineRecord(Interpreter, ["a", "b"], 1);
      const createPage = creator();
      assertRecord(createPage(), ["a", "b"], 1);

      loadRecord(["c"], 2);
      assertRecord(createPage(), ["a", "b"], 1);
      assertRecord(creator()(), ["c"], 2);

      CodeTable.purge(NAME);
      load(NAME, "v2");
      assertRecord(createPage(), ["a", "b"], 1);

      CodeTable.reset();
      assertRecord(createPage(), ["a", "b"], 1);
    });

    it("created from outside are made as the current version declares them", () => {
      defineRecord(Interpreter, ["a", "b"], 1);
      loadRecord(["c"], 2);

      assert.deepStrictEqual(fieldNamesOf(createFromOutside()), ["c"]);

      load(NAME, "v2");

      assertBoxedError(
        createFromOutside,
        "ErlangError",
        "Erlang error: {:badrecord, {:code_loader_test_module, :my_record}}",
      );
    });
  });

  describe("process that starts with code of a version", () => {
    const module = Type.atom(NAME);
    const wait = Type.atom("wait");
    const apply = [Type.atom("erlang"), Type.atom("apply")];

    afterEach(() => {
      globalThis.Hologram.config.stacktraces = false;
    });

    // Loads a version whose wait/0 is also the code of its fun, and returns the fun.
    const loadWithFun = () => {
      CodeLoader.finishLoading([
        {
          name: NAME,
          define: (interpreter) => defineWaiting(NAME, interpreter),
          onLoad: null,
        },
      ]);

      return Type.compiledFunction(
        module,
        "-run/0-fun-0-",
        0,
        0,
        12345,
        [],
        Interpreter.moduleProxy(NAME)["wait/0"],
      );
    };

    const applyArgs = (fun) => [...apply, Type.list([fun, Type.list()])];

    const applyCapture = (arity) =>
      Interpreter.buildFunctionCapture(...apply, arity);

    // Each starts a process with the given fun, and returns its PID or a tuple with it.
    const funStarts = {
      "spawn/1": (fun) => Erlang["spawn/1"](fun),
      "spawn/3 of apply/2": (fun) => Erlang["spawn/3"](...applyArgs(fun)),
      "spawn/3 of apply/2 through apply/3": (fun) =>
        Erlang["spawn/3"](...apply, Type.list(applyArgs(fun))),
      "spawn/3 of apply/2 with a capture of apply/2": (fun) =>
        Erlang["spawn/3"](
          ...apply,
          Type.list([applyCapture(2), Type.list([fun, Type.list()])]),
        ),
      "spawn/3 of apply/2 with a capture of apply/3": (fun) =>
        Erlang["spawn/3"](
          ...apply,
          Type.list([applyCapture(3), Type.list(applyArgs(fun))]),
        ),
      "spawn_link/3 of apply/2": (fun) =>
        Erlang["spawn_link/3"](...applyArgs(fun)),
      "spawn_opt/4 of apply/2": (fun) =>
        Erlang["spawn_opt/4"](
          ...applyArgs(fun),
          Type.list([Type.atom("monitor")]),
        ),
    };

    // These look the function up when they start, so they run the version that's current then, or fail
    // without running the given fun.
    const otherStarts = {
      "spawn/3 of a function": () =>
        Erlang["spawn/3"](module, wait, Type.list()),
      "spawn/1 of an external fun": () =>
        Erlang["spawn/1"](Interpreter.buildFunctionCapture(module, wait, 0)),
      "spawn/1 of a capture of apply/2": () =>
        Erlang["spawn/1"](applyCapture(2)),
      "spawn/3 of apply/3": () =>
        Erlang["spawn/3"](...apply, Type.list([module, wait, Type.list()])),
      "spawn/3 of apply/2 with a capture of apply/3 and a function": () =>
        Erlang["spawn/3"](
          ...apply,
          Type.list([applyCapture(3), Type.list([module, wait, Type.list()])]),
        ),
      "spawn/3 of apply/2 with a capture of apply/3 and two args": (fun) =>
        Erlang["spawn/3"](
          ...apply,
          Type.list([applyCapture(3), Type.list([fun, Type.list()])]),
        ),
      "spawn/3 of apply/3 with a function that isn't an atom": () =>
        Erlang["spawn/3"](
          ...apply,
          Type.list([apply[0], Type.integer(1), Type.list()]),
        ),
      "spawn/3 of apply/3 with args that aren't a proper list": (fun) =>
        Erlang["spawn/3"](
          ...apply,
          Type.list([...apply, Type.improperList([fun, Type.integer(1)])]),
        ),
    };

    const processOf = (result) =>
      Scheduler.lookup(
        Type.isPid(result) ? result : Type.tupleToArray(result)[0],
      );

    it("has the call it was spawned with as its initial call", () => {
      loadWithFun();
      const {initialCall} = processOf(otherStarts["spawn/3 of a function"]());

      assert.deepStrictEqual(
        initialCall,
        ERTS.callStack.newFrame(NAME, "wait", 0),
      );
    });

    for (const [title, start] of Object.entries(funStarts)) {
      it(`${title} with its fun runs it before its first turn`, () => {
        const fun = loadWithFun();
        const process = processOf(start(fun));
        assert.isFalse(CodeTable.isInOldCode(process, NAME));

        CodeTable.deleteModule(NAME);

        assert.isTrue(CodeTable.isInOldCode(process, NAME));
        assert.isFalse(CodeTable.softPurge(NAME));
        assert.isNull(process.exitReason);

        // The process that started it would end with it.
        Scheduler.unlink(process, Scheduler.current());

        assert.isTrue(CodeTable.purge(NAME));
        assert.deepStrictEqual(process.exitReason, Type.atom("killed"));
      });
    }

    it("is seen before its first turn when its fun is under a deep nesting of apply/3 calls", () => {
      let args = applyArgs(loadWithFun());

      for (let i = 0; i < 20_000; ++i) {
        args = [...apply, Type.list(args)];
      }

      const process = processOf(Erlang["spawn/3"](...args));
      CodeTable.deleteModule(NAME);

      assert.isTrue(CodeTable.isInOldCode(process, NAME));
    });

    it("is seen before its first turn when its fun was made before the version was loaded", () => {
      const fun = Type.compiledFunction(
        module,
        null,
        0,
        0,
        12345,
        [],
        Interpreter.PENDING_LAMBDA,
      );

      CodeLoader.finishLoading([
        {
          name: NAME,
          define: (interpreter) =>
            interpreter.defineCompiledLambda(
              NAME,
              "-run/0-fun-0-",
              0,
              0,
              12345,
              defineWaiting(NAME, interpreter),
            ),
          onLoad: null,
        },
      ]);

      const process = processOf(Erlang["spawn/1"](fun));
      CodeTable.deleteModule(NAME);

      assert.isTrue(CodeTable.isInOldCode(process, NAME));
      assert.isFalse(CodeTable.softPurge(NAME));
    });

    it("isn't seen when the page has no code for its fun", () => {
      const fun = Type.compiledFunction(
        module,
        null,
        0,
        0,
        67890,
        [],
        Interpreter.PENDING_LAMBDA,
      );

      loadWithFun();
      const process = processOf(Erlang["spawn/1"](fun));
      CodeTable.deleteModule(NAME);

      assert.isFalse(CodeTable.isInOldCode(process, NAME));
    });

    for (const [title, start] of Object.entries(otherStarts)) {
      it(`${title} doesn't run it before its first turn`, () => {
        const fun = loadWithFun();
        const process = processOf(start(fun));
        CodeTable.deleteModule(NAME);

        assert.isFalse(CodeTable.isInOldCode(process, NAME));
        assert.isFalse(CodeTable.purge(NAME));
        assert.isNull(process.exitReason);
      });
    }

    for (const stacktraces of [false, true]) {
      it(`leaves the version when the fun returns, with client stacktraces ${stacktraces ? "on" : "off"}`, () => {
        globalThis.Hologram.config.stacktraces = stacktraces;

        const process = processOf(Erlang["spawn/1"](loadWithFun()));
        CodeTable.deleteModule(NAME);
        Scheduler.run();

        assert.equal(process.status, "waiting");
        assert.isTrue(CodeTable.isInOldCode(process, NAME));

        Scheduler.resume(process, []);
        Scheduler.run();

        assert.deepStrictEqual(process.exitReason, Type.atom("normal"));
      });
    }

    it("is killed when the version is dropped before its first turn", () => {
      let process = null;

      const code = {
        name: NAME,
        onLoad: "init",
        define: (interpreter) => {
          const waiting = defineWaiting(NAME, interpreter);

          interpreter.definePausableFunction(NAME, "init", 0, (stack) => {
            const fun = Type.compiledFunction(
              module,
              "f",
              0,
              0,
              1,
              [],
              waiting,
            );
            process = processOf(Erlang["spawn/1"](fun));

            return stack.pop();
          });
        },
      };

      CodeLoader.finishLoading([code]);
      CodeLoader.callOnLoad(NAME);
      CodeLoader.finishOnLoad(NAME, false);

      assert.deepStrictEqual(process.exitReason, Type.atom("killed"));
    });
  });

  describe("processes that an on_load function started", () => {
    const start = {
      plain: () => Scheduler.spawn(() => waitBlock(), []),
      linked: () => {
        const process = start.plain();
        Scheduler.link(process, Scheduler.current());

        return process;
      },
      trapping: () => {
        const process = start.linked();
        process.trapExit = true;

        return process;
      },
    };

    const waitBlock = () => Scheduler.pause((stack) => stack.pop());

    // Loads a module through the server in a process of its own. Its on_load function starts one
    // process of each kind, and ends with the given function. Returns the processes, the loading
    // process and the server's answer.
    const loadStarting = (finish) => {
      const children = {};
      let answer = null;

      const loader = spawnRunning(() => {
        prepare(NAME, "v1", (stack) => {
          for (const [kind, startChild] of Object.entries(start)) {
            children[kind] = startChild();
          }

          children.monitored = processMonitoredBy(Scheduler.current());
          Scheduler.state.x[0] = finish();

          return stack.pop();
        });

        answer = CodeLoader.answer("load_module/5", [
          CodeLoader.prepare(NAME, Type.bitstring("")),
          Type.atom(NAME),
          Type.list(),
          Type.boolean(false),
          Type.boolean(false),
        ]);

        return waitBlock();
      });

      return {answer, children, loader};
    };

    const processMonitoredBy = () => {
      const process = start.plain();
      Erlang["monitor/2"](Type.atom("process"), process.pid);

      return process;
    };

    const assertEnded = ({children, loader}, assertReason) => {
      assertReason(children.linked.exitReason);

      for (const kind of ["monitored", "plain", "trapping"]) {
        assert.isNull(children[kind].exitReason, kind);
      }

      const [message] = children.trapping.mailbox.toArray();
      const [tag, pid, reason] = Type.tupleToArray(message);
      assert.deepStrictEqual(tag, Type.atom("EXIT"));
      assert.isTrue(Type.isPid(pid));
      assert.notDeepEqual(pid, loader.pid);
      assertReason(reason);

      // The loading process has nothing left of them, so their ends don't reach it.
      for (const child of Object.values(children)) {
        if (child.exitReason === null) {
          Scheduler.exitSignal(child.pid, child, Type.atom("kill"), "exit");
        }
      }

      Scheduler.run();
      assert.isNull(loader.exitReason);
      assert.equal(loader.status, "waiting");
      assert.equal(loader.mailbox.length, 0);
    };

    for (const result of ["ok", "failed"]) {
      it(`get ${result} as the exit of the process that ran it`, () => {
        const loading = loadStarting(() => Type.atom(result));

        assert.equal(
          Type.atomToString(Type.tupleToArray(loading.answer)[0]),
          result === "ok" ? "module" : "error",
        );

        assertEnded(loading, (reason) =>
          assert.deepStrictEqual(reason, Type.atom(result)),
        );
      });
    }

    const raises = {
      "erlang:error/1": [
        () => Erlang["error/1"](Type.atom("my_reason")),
        (reason) =>
          assert.deepStrictEqual(
            Type.tupleToArray(reason)[0],
            Type.atom("my_reason"),
          ),
      ],
      "erlang:exit/1": [
        () => Erlang["exit/1"](Type.atom("my_reason")),
        (reason) => assert.deepStrictEqual(reason, Type.atom("my_reason")),
      ],
      "erlang:throw/1": [
        () => Erlang["throw/1"](Type.atom("my_reason")),
        (reason) =>
          assert.deepStrictEqual(
            Type.tupleToArray(reason)[0],
            Type.tuple([Type.atom("nocatch"), Type.atom("my_reason")]),
          ),
      ],
    };

    for (const [title, [raise, assertReason]] of Object.entries(raises)) {
      it(`get the reason that ${title} ends it with`, () => {
        assertEnded(loadStarting(raise), assertReason);
      });
    }
  });

  describe("process that runs an on_load function", () => {
    const wait = () => Scheduler.pause((stack) => stack.pop());
    const self = () => Erlang["self/0"]();

    const spawnLinked = () => {
      const process = Scheduler.spawn(wait, []);
      Scheduler.link(process, Scheduler.current());

      return process;
    };

    // Loads a module through the server, with the given on_load function, in a process of its own that
    // prepares itself with the given function first. Returns the process, and the server's answer, which
    // is null when the process ended before it.
    const loadWith = (onLoad, prepareLoader = () => {}) => {
      const loading = {answer: null};

      loading.loader = spawnRunning(() => {
        prepareLoader();

        prepare(NAME, "v1", (stack) => {
          Scheduler.state.x[0] = onLoad();
          return stack.pop();
        });

        loading.answer = CodeLoader.answer("load_module/5", [
          CodeLoader.prepare(NAME, Type.bitstring("")),
          Type.atom(NAME),
          Type.list(),
          Type.boolean(false),
          Type.boolean(false),
        ]);

        return wait();
      });

      return loading;
    };

    const answers = {
      failed: Type.tuple([Type.atom("error"), Type.atom("on_load_failure")]),
      loaded: Type.tuple([Type.atom("module"), Type.atom(NAME)]),
    };

    const trapExits = () =>
      Erlang["process_flag/2"](Type.atom("trap_exit"), Type.boolean(true));

    const signals = {
      "sent to self()": () => Erlang["exit/2"](self(), Type.atom("kill")),
      "of a linked process it kills": () =>
        Erlang["exit/2"](spawnLinked().pid, Type.atom("kill")),
    };

    for (const [title, send] of Object.entries(signals)) {
      for (const prepareLoader of [undefined, trapExits]) {
        it(`goes on after an exit signal ${title}, when it ${prepareLoader ? "traps" : "doesn't trap"} exits`, () => {
          let linked = null;

          const {answer, loader} = loadWith(() => {
            linked = spawnLinked();
            send();

            return Type.atom("ok");
          }, prepareLoader);

          assert.deepStrictEqual(answer, answers.failed);
          assert.deepStrictEqual(linked.exitReason, Type.atom("killed"));
          assert.equal(loader.status, "waiting");
          assert.equal(loader.trapExit, prepareLoader !== undefined);
          assert.equal(loader.mailbox.length, 0);
          assert.isFalse(CodeLoader.hasPendingCode(NAME));
        });
      }
    }

    it("can run code again when the table of the function goes to an heir, after the function ended it", () => {
      const heir = Scheduler.spawn(wait, []);
      let loaderPid, stack;

      sinon.stub(Scheduler, "sendAnywayFor").callsFake(() => {
        stack = Scheduler.current().stack;
      });

      const {loader} = loadWith(
        () => {
          Erlang_Ets["new/2"](
            Type.atom("my_table"),
            Type.list([
              Type.tuple([Type.atom("heir"), heir.pid, Type.atom("my_data")]),
            ]),
          );

          Erlang["exit/2"](loaderPid, Type.atom("kill"));

          return Type.atom("failed");
        },
        () => {
          loaderPid = self();
        },
      );

      assert.isArray(stack);
      assert.deepStrictEqual(loader.exitReason, Type.atom("killed"));
    });

    for (const [title, act] of Object.entries({
      "links to": (pid) => Erlang["link/1"](pid),
      monitors: (pid) => Erlang["monitor/2"](Type.atom("process"), pid),
      "takes a monitor away from": (pid) => {
        const ref = Erlang["monitor/2"](Type.atom("process"), pid);

        Erlang["demonitor/2"](ref, Type.list([Type.atom("flush")]));
      },
    })) {
      for (const isInVersion of [false, true]) {
        it(`ends when the function ended it and code that runs with the end of ${isInVersion ? "a process in the dropped version" : "the function's process"} ${title} a process`, () => {
          const heir = Scheduler.spawn(wait, []);
          const child = Scheduler.spawn(wait, []);
          const current = [];
          let error = null;
          let loaderPid;

          sinon.stub(Scheduler, "sendAnywayFor").callsFake(() => {
            current.push(Scheduler.current());

            try {
              act(child.pid);
              Erlang["exit/2"](child.pid, Type.atom("my_reason"));
            } catch (thrown) {
              error = thrown;
            }
          });

          const {loader} = loadWith(
            () => {
              const table = Erlang_Ets["new/2"](
                Type.atom("my_table"),
                Type.list([
                  Type.tuple([
                    Type.atom("heir"),
                    heir.pid,
                    Type.atom("my_data"),
                  ]),
                ]),
              );

              if (isInVersion) {
                const inVersion = Scheduler.spawn(wait, []);

                inVersion.stack.push(
                  CodeTable.state.pendingModules.get(NAME).marker,
                );

                Erlang_Ets["give_away/3"](
                  table,
                  inVersion.pid,
                  Type.atom("my_gift"),
                );
              }

              Erlang["exit/2"](loaderPid, Type.atom("kill"));

              return Type.atom("failed");
            },
            () => {
              loaderPid = self();
            },
          );

          assert.deepStrictEqual(current, [Scheduler.rootProcess()]);
          assert.isNull(error);
          assert.isNull(loader.error);
          assert.deepStrictEqual(child.exitReason, Type.atom("my_reason"));
          assert.deepStrictEqual(loader.exitReason, Type.atom("killed"));
        });
      }
    }

    it("inherits no table after the function ended it, while the code is dropped", () => {
      const originalFinish = CodeLoader.finishOnLoad;
      const data = Type.atom("my_data");
      let loaderPid, owner, table;

      // Dropping the code ends the processes that run it.
      CodeLoader.finishOnLoad = (...args) => {
        Scheduler.exitSignal(owner.pid, owner, Type.atom("kill"), "exit");
        return originalFinish(...args);
      };

      try {
        const {answer, loader} = loadWith(
          () => {
            Erlang["exit/2"](loaderPid, Type.atom("kill"));
            return Type.atom("failed");
          },
          () => {
            loaderPid = self();
            owner = Scheduler.spawn(wait, []);

            table = Erlang_Ets["new/2"](
              Type.atom("my_table"),
              Type.list([Type.tuple([Type.atom("heir"), loaderPid, data])]),
            );

            Erlang_Ets["give_away/3"](table, owner.pid, data);
          },
        );

        assert.isNull(answer);
        assert.deepStrictEqual(loader.exitReason, Type.atom("killed"));
        assert.deepStrictEqual(owner.exitReason, Type.atom("killed"));

        assert.deepStrictEqual(
          Erlang_Ets["info/1"](table),
          Type.atom("undefined"),
        );
      } finally {
        CodeLoader.finishOnLoad = originalFinish;
      }
    });

    it("switches out as Scheduler.start() asks after the function ended it", () => {
      const switches = [];
      let loader = null;

      const load = () => {
        loader = Scheduler.current();
        const parent = loader.pid;

        prepare(NAME, "v1", (stack) => {
          Erlang["exit/2"](parent, Type.atom("kill"));
          Scheduler.state.x[0] = Type.atom("ok");

          return stack.pop();
        });

        CodeLoader.answer("load_module/5", [
          CodeLoader.prepare(NAME, Type.bitstring("")),
          Type.atom(NAME),
          Type.list(),
          Type.boolean(false),
          Type.boolean(false),
        ]);
      };

      assert.throws(() =>
        Scheduler.start(load, [], {
          switchIn: () => switches.push("in"),
          switchOut: () => switches.push("out"),
        }),
      );

      assert.deepStrictEqual(loader.exitReason, Type.atom("killed"));
      assert.deepStrictEqual(switches, ["in", "out"]);
    });

    it("counts as a spawned process while the function runs, so the function can't write to the database", () => {
      const seen = [];

      const load = () => {
        seen.push(Scheduler.isSpawnedProcessRunning());

        prepare(NAME, "v1", (stack) => {
          seen.push(Scheduler.isSpawnedProcessRunning());
          Scheduler.state.x[0] = Type.atom("ok");

          return stack.pop();
        });

        const answer = CodeLoader.answer("load_module/5", [
          CodeLoader.prepare(NAME, Type.bitstring("")),
          Type.atom(NAME),
          Type.list(),
          Type.boolean(false),
          Type.boolean(false),
        ]);

        seen.push(Scheduler.isSpawnedProcessRunning());

        return answer;
      };

      assert.deepStrictEqual(Scheduler.start(load, []), answers.loaded);
      assert.deepStrictEqual(seen, [false, true, false]);
    });

    it("gets the messages sent to it, but none of the function's own", () => {
      let received = null;
      let older = null;
      let own = null;

      const {answer, loader} = loadWith(
        () => {
          own = Scheduler.current();
          received = own.mailbox.length;
          const parent = Type.atom("code_loader_test_parent");
          Erlang["send/2"](parent, Type.atom("from_on_load"));
          Erlang["send/2"](self(), Type.atom("to_itself"));
          trapExits();

          for (const process of [Scheduler.spawn(wait, []), spawnLinked()]) {
            Erlang["monitor/2"](Type.atom("process"), process.pid);
            Erlang["exit/2"](process.pid, Type.atom("kill"));
          }

          Erlang["exit/2"](older.pid, Type.atom("kill"));

          return Type.atom("ok");
        },
        () => {
          trapExits();
          Erlang["register/2"](Type.atom("code_loader_test_parent"), self());
          Erlang["send/2"](self(), Type.atom("before"));
          older = spawnLinked();
        },
      );

      assert.deepStrictEqual(answer, answers.loaded);
      assert.equal(received, 0);
      assert.deepStrictEqual(own.exitReason, Type.atom("ok"));
      assert.isNull(Scheduler.lookup(own.pid));

      assert.deepStrictEqual(loader.mailbox.toArray(), [
        Type.atom("before"),
        Type.atom("from_on_load"),
        Type.tuple([Type.atom("EXIT"), older.pid, Type.atom("killed")]),
      ]);
    });

    it("isn't reached by a later signal to the function's process", () => {
      let child = null;

      const {loader} = loadWith(() => {
        const pid = self();

        child = Scheduler.spawn((stack) => {
          Erlang["exit/2"](pid, Type.atom("kill"));
          return stack.pop();
        }, []);

        return Type.atom("ok");
      });

      assert.equal(child.status, "done");
      assert.isNull(loader.exitReason);
    });

    it("ends when the function ends a process it's linked to, once the loading is done", () => {
      let older = null;

      const {answer, loader} = loadWith(
        () => {
          Erlang["exit/2"](older.pid, Type.atom("kill"));
          return Type.atom("ok");
        },
        () => {
          older = spawnLinked();
        },
      );

      assert.isNull(answer);
      assert.equal(loader.status, "exited");
      assert.deepStrictEqual(loader.exitReason, Type.atom("killed"));
      assert.isTrue(CodeTable.files.has(NAME));
      assert.equal(call(NAME), "v1");
    });

    for (const [title, finish] of Object.entries({
      "returns ok": () => Type.atom("ok"),
      "raises a JavaScript error": () => {
        throw new TypeError("my message");
      },
    })) {
      it(`ends as killed when it traps exits and the function kills it and ${title}`, () => {
        let loaderPid = null;

        const {answer, loader} = loadWith(
          () => {
            Erlang["exit/2"](loaderPid, Type.atom("kill"));
            return finish();
          },
          () => {
            trapExits();
            loaderPid = self();
          },
        );

        assert.isNull(answer);
        assert.isFalse(CodeLoader.hasPendingCode(NAME));

        if (title === "returns ok") {
          assert.equal(loader.status, "exited");
          assert.deepStrictEqual(loader.exitReason, Type.atom("killed"));
        } else {
          assert.equal(loader.error.message, "my message");
        }
      });
    }

    it("can be the root process", () => {
      const loadFromRoot = (onLoad) => {
        CodeTable.reset();

        prepare(NAME, "v1", (stack) => {
          Scheduler.state.x[0] = onLoad();
          return stack.pop();
        });

        return CodeLoader.answer("load_module/5", [
          CodeLoader.prepare(NAME, Type.bitstring("")),
          Type.atom(NAME),
          Type.list(),
          Type.boolean(false),
          Type.boolean(false),
        ]);
      };

      const root = Scheduler.current();
      let own = null;
      let linked = null;

      assert.deepStrictEqual(
        loadFromRoot(() => {
          own = Scheduler.current();
          linked = spawnLinked();

          return Type.atom("ok");
        }),
        answers.loaded,
      );

      assert.notEqual(own, root);
      assert.deepStrictEqual(linked.exitReason, Type.atom("ok"));

      for (const goOn of [
        () => {},
        () => Scheduler.link(Scheduler.current(), Scheduler.spawn(wait, [])),
      ]) {
        assert.deepStrictEqual(
          loadFromRoot(() => {
            linked = spawnLinked();
            Erlang["exit/2"](self(), Type.atom("kill"));
            goOn();

            return Type.atom("ok");
          }),
          answers.failed,
        );

        assert.deepStrictEqual(linked.exitReason, Type.atom("killed"));
      }

      const formerCount = ERTS.etsTables.all().length;

      loadFromRoot(() => {
        Erlang["exit/2"](self(), Type.atom("kill"));
        return Erlang_Ets["new/2"](Type.atom("my_table"), Type.list());
      });

      assert.equal(ERTS.etsTables.all().length, formerCount);

      const table = Erlang_Ets["new/2"](
        Type.atom("my_table"),
        Type.list([Type.atom("public")]),
      );

      loadFromRoot(() => {
        Erlang["exit/2"](self(), Type.atom("kill"));
        return Erlang_Ets["safe_fixtable/2"](table, Type.boolean(true));
      });

      const fixed = Erlang_Ets["info/2"](table, Type.atom("fixed"));
      Erlang_Ets["delete/1"](table);

      assert.deepStrictEqual(fixed, Type.boolean(false));

      const formerLockCount = ERTS.globalNames.locks.size;
      let lockResult = null;

      loadFromRoot(() => {
        Erlang["exit/2"](self(), Type.atom("kill"));

        lockResult = Erlang_Global["set_lock_on_nodes/2"](
          Type.tuple([Type.atom("my_resource"), Type.atom("my_requester")]),
          Type.list([Type.atom(ERTS.nodeTable.CLIENT_NODE)]),
        );

        return Type.atom("ok");
      });

      assert.deepStrictEqual(lockResult, Type.boolean(true));
      assert.equal(ERTS.globalNames.locks.size, formerLockCount);

      let flagResult = null;

      loadFromRoot(() => {
        Erlang["exit/2"](self(), Type.atom("kill"));

        flagResult = Erlang["system_flag/2"](
          Type.atom("multi_scheduling"),
          Type.atom("block"),
        );

        return Type.atom("ok");
      });

      assert.deepStrictEqual(flagResult, Type.atom("blocked"));
      assert.equal(ERTS.systemFlags.multiSchedulingState(), "enabled");

      assert.equal(Scheduler.current(), root);
      assert.isNull(root.exitReason);
    });

    it("ends with a process it was linked to before, once the loading is done", () => {
      let older = null;
      let children = null;

      const {answer, loader} = loadWith(
        () => {
          children = [spawnLinked(), spawnLinked()];
          Scheduler.link(older, children[0]);

          return Type.atom("ok");
        },
        () => {
          older = spawnLinked();
        },
      );

      for (const process of [...children, older, loader]) {
        assert.deepStrictEqual(process.exitReason, Type.atom("ok"));
      }

      assert.isNull(answer);
      assert.isFalse(CodeLoader.hasPendingCode(NAME));
      assert.isTrue(CodeTable.files.has(NAME));
      assert.equal(call(NAME), "v1");
    });

    it("ends as the drop of the version ends it, when the end of the function's process does too", () => {
      let loaderProcess = null;

      const {answer, loader} = loadWith(
        () => {
          Scheduler.link(Scheduler.current(), loaderProcess);

          const inVersion = Scheduler.spawn(wait, []);
          inVersion.stack.push(CodeTable.state.pendingModules.get(NAME).marker);
          Scheduler.link(inVersion, loaderProcess);

          return Type.atom("my_reason");
        },
        () => {
          loaderProcess = Scheduler.current();
        },
      );

      assert.isNull(answer);
      assert.deepStrictEqual(loader.exitReason, Type.atom("killed"));
      assert.isFalse(CodeLoader.hasPendingCode(NAME));
    });

    it("gets a JavaScript error of the function, with its own messages back", () => {
      let error = null;
      let messages = null;

      loadWith(
        () => {
          throw new TypeError("my message");
        },
        () => {
          const loader = Scheduler.current();
          Erlang["send/2"](self(), Type.atom("before"));
          const answer = CodeLoader.answer;

          CodeLoader.answer = (...args) => {
            try {
              return answer(...args);
            } catch (thrown) {
              error = thrown;
              messages = loader.mailbox.toArray();

              return null;
            } finally {
              CodeLoader.answer = answer;
            }
          };
        },
      );

      assert.instanceOf(error, TypeError);
      assert.deepStrictEqual(messages, [Type.atom("before")]);
      assert.isFalse(CodeLoader.hasPendingCode(NAME));
    });

    describe("from the root process", () => {
      const loadFromRoot = (onLoad, name = NAME) => {
        prepare(name, "v1", (stack) => {
          Scheduler.state.x[0] = onLoad();
          return stack.pop();
        });

        return CodeLoader.answer("load_module/5", [
          CodeLoader.prepare(name, Type.bitstring("")),
          Type.atom(name),
          Type.list(),
          Type.boolean(false),
          Type.boolean(false),
        ]);
      };

      const exit = (process, reason) =>
        Erlang["exit/2"](process.pid, Type.atom(reason));

      const assertStopped = (callable, reason) => {
        const root = Scheduler.current();
        let error = null;

        try {
          callable();
        } catch (thrown) {
          error = thrown;
        }

        assert.instanceOf(error, ProcessExit);
        assert.deepStrictEqual(error.reason, Type.atom(reason));
        assert.equal(Scheduler.current(), root);
        assert.isNull(root.exitReason);
        assert.equal(Scheduler.processTable.size, 0);

        for (const name of [NAME, OTHER_NAME]) {
          assert.isFalse(CodeLoader.hasPendingCode(name));
          assert.isFalse(CodeTable.isLoaded(name));
          assert.isFalse(CodeTable.files.has(name));
        }
      };

      it("gives a table the function makes after its process ended to the heir, with the message", () => {
        const data = Type.atom("my_data");
        const heir = Scheduler.spawn(wait, []);
        let own, table;

        loadFromRoot(() => {
          own = Scheduler.current();
          exit(own, "kill");

          table = Erlang_Ets["new/2"](
            Type.atom("my_table"),
            Type.list([Type.tuple([Type.atom("heir"), heir.pid, data])]),
          );

          return Type.atom("ok");
        });

        assert.deepStrictEqual(own.exitReason, Type.atom("killed"));

        assert.deepStrictEqual(
          Erlang_Ets["info/2"](table, Type.atom("owner")),
          heir.pid,
        );

        assert.deepStrictEqual(heir.mailbox.toArray(), [
          Type.tuple([Type.atom("ETS-TRANSFER"), table, own.pid, data]),
        ]);
      });

      it("stops the root's code when telling the heir of such a table ends it", () => {
        const root = Scheduler.current();
        const heir = Scheduler.spawn(wait, []);

        sinon.stub(Scheduler, "sendAnywayFor").callsFake(() => {
          exit(root, "my_reason");
        });

        let error = null;

        try {
          loadFromRoot(() => {
            exit(Scheduler.current(), "kill");

            Erlang_Ets["new/2"](
              Type.atom("my_table"),
              Type.list([
                Type.tuple([Type.atom("heir"), heir.pid, Type.atom("my_data")]),
              ]),
            );

            return Type.atom("ok");
          });
        } catch (thrown) {
          error = thrown;
        }

        assert.instanceOf(error, ProcessExit);
        assert.deepStrictEqual(error.reason, Type.atom("my_reason"));
        assert.isFalse(CodeLoader.hasPendingCode(NAME));
      });

      it("stops the root's code when the function ends it", () => {
        const root = Scheduler.current();
        let own = null;

        assertStopped(
          () =>
            loadFromRoot(() => {
              own = Scheduler.current();
              exit(root, "my_reason");

              return Type.atom("ok");
            }),
          "my_reason",
        );

        assert.deepStrictEqual(own.exitReason, Type.atom("my_reason"));
      });

      it("stops the root's code when the function ends a process it's linked to", () => {
        const older = spawnLinked();

        assertStopped(
          () =>
            loadFromRoot(() => {
              exit(older, "my_reason");
              return Type.atom("ok");
            }),
          "my_reason",
        );
      });

      it("stops the root's code when the function links itself to it and ends itself", () => {
        const root = Scheduler.current();

        assertStopped(
          () =>
            loadFromRoot(() => {
              Scheduler.link(Scheduler.current(), root);
              exit(Scheduler.current(), "my_reason");

              return Type.atom("ok");
            }),
          "my_reason",
        );
      });

      it("stops the root's code when the function of a module that the function loads ends it", () => {
        const root = Scheduler.current();
        let isGoingOn = false;

        assertStopped(
          () =>
            loadFromRoot(() => {
              loadFromRoot(() => {
                exit(root, "my_reason");
                return Type.atom("ok");
              }, OTHER_NAME);

              isGoingOn = true;

              return Type.atom("ok");
            }),
          "my_reason",
        );

        assert.isFalse(isGoingOn);
      });

      const pendingInstance = () => CodeTable.state.pendingModules.get(NAME);

      it("keeps the first reason when the end of the loading ends more processes linked to the root", () => {
        const root = Scheduler.current();

        assertStopped(
          () =>
            loadFromRoot(() => {
              // Killed as it runs the dropped version.
              const inVersion = Scheduler.spawn(wait, []);
              inVersion.stack.push(pendingInstance().marker);
              Scheduler.link(inVersion, root);

              // Ends with the function's process.
              const linked = spawnLinked();
              Scheduler.link(linked, root);

              exit(root, "my_reason");

              return Type.atom("ok");
            }),
          "my_reason",
        );
      });

      it("goes on when the root traps the exit signal", () => {
        const root = Scheduler.current();
        root.trapExit = true;
        let own = null;

        assert.deepStrictEqual(
          loadFromRoot(() => {
            own = Scheduler.current();
            exit(root, "my_reason");

            return Type.atom("ok");
          }),
          answers.loaded,
        );

        assert.deepStrictEqual(root.mailbox.toArray(), [
          Type.tuple([Type.atom("EXIT"), own.pid, Type.atom("my_reason")]),
        ]);
      });
    });

    it("goes on when the function of a module that the function loads ends itself", () => {
      let innerAnswer = null;

      const {answer, loader} = loadWith(() => {
        prepare(OTHER_NAME, "v1", (stack) => {
          Erlang["exit/2"](self(), Type.atom("kill"));
          return stack.pop();
        });

        innerAnswer = CodeLoader.answer("load_module/5", [
          CodeLoader.prepare(OTHER_NAME, Type.bitstring("")),
          Type.atom(OTHER_NAME),
          Type.list(),
          Type.boolean(false),
          Type.boolean(false),
        ]);

        return Type.atom("ok");
      });

      assert.deepStrictEqual(innerAnswer, answers.failed);
      assert.deepStrictEqual(answer, answers.loaded);
      assert.isNull(loader.exitReason);
    });
  });

  describe("on_load function that finishes the loading of its own module", () => {
    const finishers = {
      "erlang:finish_after_on_load/2": Erlang["finish_after_on_load/2"],
      "erts_code_purger:finish_after_on_load/2":
        Erlang_Erts_Code_Purger["finish_after_on_load/2"],
    };

    const loadFinishing = (finish, isKept, finishFunction = () => {}) => {
      prepare(NAME, "v2", (stack) => {
        finish(Type.atom(NAME), Type.boolean(isKept));
        finishFunction();
        Scheduler.state.x[0] = Type.atom("ok");

        return stack.pop();
      });

      return CodeLoader.answer("load_module/5", [
        CodeLoader.prepare(NAME, Type.bitstring("")),
        Type.atom(NAME),
        Type.charlist("v2.beam"),
        Type.boolean(false),
        Type.boolean(false),
      ]);
    };

    // Returns the args of the error that the given function raises, which has to be the badarg of
    // erlang:finish_after_on_load/2.
    const badargArgs = (callable) => {
      let error = null;

      try {
        callable();
      } catch (thrown) {
        error = thrown;
      }

      assert.instanceOf(error, HologramBoxedError);
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(error.value, Type.atom("badarg"));

      const [module, functionName, args] = Type.tupleToArray(
        Type.listToArray(Interpreter.boxStacktrace(error))[0],
      );

      assert.deepStrictEqual(module, Type.atom("erlang"));
      assert.deepStrictEqual(functionName, Type.atom("finish_after_on_load"));

      return Type.listToArray(args);
    };

    const stacktraces = globalThis.Hologram.config.stacktraces;

    beforeEach(() => {
      globalThis.Hologram.config.stacktraces = true;
    });

    afterEach(() => {
      globalThis.Hologram.config.stacktraces = stacktraces;
    });

    for (const [title, finish] of Object.entries(finishers)) {
      it(`raises badarg and leaves the module loaded when ${title} keeps it`, () => {
        load(NAME, "v1");
        const v1File = Type.charlist("v1.beam");
        CodeTable.files.set(NAME, v1File);

        assert.deepStrictEqual(
          badargArgs(() => loadFinishing(finish, true)),
          [Type.atom(NAME), Type.boolean(true)],
        );

        assert.equal(call(NAME), "v2");
        assert.isFalse(CodeLoader.hasPendingCode(NAME));
        assert.isTrue(CodeTable.hasOldCode(NAME));
        assert.equal(CodeTable.files.get(NAME), v1File);
        assert.equal(Scheduler.processTable.size, 0);

        // Both versions can still be deleted.
        CodeTable.purge(NAME);
        assert.isTrue(CodeTable.deleteModule(NAME));
        assert.isFalse(CodeTable.isLoaded(NAME));
      });
    }

    it("raises badarg and leaves the former version when erts_code_purger:finish_after_on_load/2 drops it", () => {
      load(NAME, "v1");

      assert.deepStrictEqual(
        badargArgs(() =>
          loadFinishing(
            finishers["erts_code_purger:finish_after_on_load/2"],
            false,
          ),
        ),
        [Type.atom(NAME), Type.boolean(false)],
      );

      assert.equal(call(NAME), "v1");
      assert.isFalse(CodeLoader.hasPendingCode(NAME));
      assert.isFalse(CodeTable.hasOldCode(NAME));
      assert.equal(Scheduler.processTable.size, 0);
    });

    it("loads the module when erlang:finish_after_on_load/2 is given false, which drops nothing", () => {
      assert.deepStrictEqual(
        loadFinishing(finishers["erlang:finish_after_on_load/2"], false),
        Type.tuple([Type.atom("module"), Type.atom(NAME)]),
      );

      assert.equal(call(NAME), "v2");
      assert.isTrue(CodeTable.files.has(NAME));
    });

    it("gives a JavaScript error of the function ahead of the badarg", () => {
      assert.throws(
        () =>
          loadFinishing(
            finishers["erlang:finish_after_on_load/2"],
            true,
            () => {
              throw new TypeError("my message");
            },
          ),
        TypeError,
        "my message",
      );

      assert.equal(call(NAME), "v2");
    });

    it("stops the root's code ahead of the badarg when it also ends the root process", () => {
      const root = Scheduler.current();

      assert.throws(
        () =>
          loadFinishing(finishers["erlang:finish_after_on_load/2"], true, () =>
            Erlang["exit/2"](root.pid, Type.atom("my_reason")),
          ),
        ProcessExit,
      );

      assert.equal(call(NAME), "v2");
    });

    it("raises badarg in a spawned process too", () => {
      let args = null;

      const loader = spawnRunning((stack) => {
        args = badargArgs(() =>
          loadFinishing(
            finishers["erts_code_purger:finish_after_on_load/2"],
            false,
          ),
        );

        return stack.pop();
      });

      assert.equal(loader.status, "done");
      assert.deepStrictEqual(args, [Type.atom(NAME), Type.boolean(false)]);
      assert.isFalse(CodeTable.isLoaded(NAME));
    });
  });

  describe("install()", () => {
    const importCopy = async (query) =>
      (await import(`../../../assets/js/erts/code_loader.mjs?${query}`))
        .default;

    it("gives the scheduler the search for start markers", async () => {
      const Copy = await importCopy("start_marker");
      const scheduler = {startMarker: null};

      Copy.install({
        ERTS: Object.create(ERTS, {
          argErrors: {value: new Map()},
          codeLoader: {value: undefined, writable: true},
          scheduler: {value: scheduler},
        }),
        HologramBoxedError,
        HologramInterpreterError,
        Interpreter: Object.create(Interpreter),
        Type,
      });

      assert.equal(scheduler.startMarker, Copy.startMarker);
    });

    it("leaves the first loader in place when the page runs a second copy of the script", async () => {
      const Copy = await importCopy("second");
      const nativeRecordEntry = Interpreter.nativeRecordEntry;

      Copy.install({
        ERTS,
        HologramBoxedError,
        HologramInterpreterError,
        Interpreter,
        Type,
      });

      assert.equal(ERTS.codeLoader, CodeLoader);
      assert.equal(ERTS.scheduler.startMarker, CodeLoader.startMarker);
      assert.equal(Interpreter.nativeRecordEntry, nativeRecordEntry);
    });

    it("keeps the first install when the script runs again, and the scripts after it define the page's modules", () => {
      const {nativeRecordEntry} = Interpreter;
      const install = sinon.spy(() => {
        CodeLoader.install({
          ERTS,
          HologramBoxedError,
          HologramInterpreterError,
          Interpreter,
          Type,
        });
      });

      define(NAME, "page");
      load(NAME, "v1");

      definePageScriptTwice(install, () =>
        define(NAME, "page", "defined_later"),
      );

      sinon.assert.calledTwice(install);
      assert.equal(ERTS.codeLoader, CodeLoader);
      assert.equal(Interpreter.nativeRecordEntry, nativeRecordEntry);

      assert.equal(call(NAME), "v1");
      CodeTable.deleteModule(NAME);

      assert.equal(call(NAME), "page");
      assert.equal(call(NAME, "defined_later"), "page");
    });

    // The scripts of a page run in any order, and a later page can bring the loader to a runtime that
    // has the table already.
    for (const [title, batches] of Object.entries({
      loader_first: [["loader", "table"]],
      table_first: [["table", "loader"]],
      table_from_an_earlier_page: [["table"], ["loader"]],
      loader_from_an_earlier_page: [["loader", "table"], ["table"]],
    })) {
      it(`works with the table's script: ${title.replaceAll("_", " ")}`, async () => {
        const LoaderCopy = await importCopy(title);

        const {default: TableCopy} = await import(
          `../../../assets/js/erts/code_table.mjs?${title}`
        );

        const deps = {
          ERTS: Object.create(ERTS, {
            argErrors: {value: new Map()},
            codeLoader: {value: undefined, writable: true},
            codeTable: {value: undefined, writable: true},
            scheduler: {value: null},
          }),
          HologramBoxedError,
          Interpreter: Object.create(Interpreter),
          Type,
        };

        const scripts = {
          loader: ({
            ERTS,
            HologramBoxedError,
            HologramInterpreterError,
            Interpreter,
            Type,
          }) =>
            LoaderCopy.install({
              ERTS,
              HologramBoxedError,
              HologramInterpreterError,
              Interpreter,
              Type,
            }),
          table: ({ERTS, Interpreter, Type}) =>
            TableCopy.install({ERTS, Interpreter, Type}),
        };

        try {
          for (const names of batches) {
            globalThis.Hologram.pendingScripts = names.map((name) => ({
              define: scripts[name],
              digest: name,
            }));

            ScriptRegistry.defineLoaded(deps);
          }

          assert.equal(deps.ERTS.codeLoader, LoaderCopy);
          assert.equal(deps.ERTS.codeTable, TableCopy);

          define(NAME, "page");

          for (const value of ["v1", "v2"]) {
            LoaderCopy.finishLoading([
              {name: NAME, define: () => define(NAME, value), onLoad: null},
            ]);
          }

          assert.equal(call(NAME), "v2");
          assert.isTrue(TableCopy.hasOldCode(NAME));

          TableCopy.deleteModule(NAME);
          assert.equal(call(NAME), "page");
        } finally {
          TableCopy.reset();
          delete globalThis.Hologram.pendingScripts;
          ScriptRegistry.statuses.clear();
        }
      });
    }
  });
});
