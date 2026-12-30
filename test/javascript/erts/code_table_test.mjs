"use strict";

import {
  assert,
  contextFixture,
  defineFunctionFixture,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import CodeTable from "../../../assets/js/erts/code_table.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import ScriptRegistry from "../../../assets/js/script_registry.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const NAME = "code_table_test_module";
const OTHER_NAME = "code_table_test_other_module";

const buildFun = (value) => () => Type.atom(value);

const define = (name, value, functionName = "version") =>
  Interpreter.defineErlangFunction(name, functionName, 0, buildFun(value));

const call = (name, functionName = "version") =>
  Type.atomToString(
    Interpreter.moduleProxy(name)[`${functionName}/0`](contextFixture()),
  );

const load = (name, value) =>
  CodeTable.loadModule(name, () => define(name, value));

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

describe("CodeTable", () => {
  afterEach(() => {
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

    it("puts back the page's modules when the client's scheduler is reset", async () => {
      const {default: Copy} =
        await import("../../../assets/js/erts/code_table.mjs?scheduler");

      const originalReset = Scheduler.reset;

      Copy.install({
        ERTS: {argErrors: new Map(), scheduler: Scheduler, structFields: {}},
        Interpreter: Object.create(Interpreter),
        Type,
      });

      try {
        define(NAME, "page");
        Copy.loadModule(NAME, () => define(NAME, "v1"));
        assert.equal(call(NAME), "v1");

        Scheduler.reset();

        assert.equal(call(NAME), "page");
      } finally {
        Scheduler.reset = originalReset;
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

  describe("isLoaded()", () => {
    it("tells whether the module has a current version", () => {
      assert.isFalse(CodeTable.isLoaded(NAME));

      define(NAME, "page");
      assert.isTrue(CodeTable.isLoaded(NAME));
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

  describe("loadModule()", () => {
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

  describe("reset()", () => {
    it("drops what was loaded at run time and puts back the page's modules", () => {
      define(NAME, "page");
      load(NAME, "v1");
      load(NAME, "v2");
      load(OTHER_NAME, "v1");

      CodeTable.reset();

      assert.equal(call(NAME), "page");
      assert.isFalse(CodeTable.hasOldCode(NAME));
      assert.isFalse(CodeTable.isLoaded(OTHER_NAME));
    });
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
