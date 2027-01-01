"use strict";

import {
  assert,
  collectGarbage,
  defineRuntimeGlobals,
  resetNodeTable,
} from "./support/helpers.mjs";

import {buildRegexUnicode} from "./support/regex_unicode.mjs";
import {UNICODE_LITERALS} from "./support/unicode_runs.mjs";

import Erlang from "../../assets/js/erlang/erlang.mjs";
import ERTS from "../../assets/js/erts.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import ProcessNumber from "../../assets/js/erts/process_number.mjs";
import Scheduler from "../../assets/js/erts/scheduler.mjs";
import Threads from "../../assets/js/erts/threads.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

ERTS.unicodeLiterals = UNICODE_LITERALS;

describe("ERTS", () => {
  describe("INIT_PID", () => {
    const clientCreation = ERTS.nodeTable.clientCreation;

    afterEach(() => {
      ERTS.nodeTable.clientCreation = clientCreation;
    });

    it("is the PID of the client node's process 0, with this page load's creation", () => {
      assert.deepStrictEqual(
        ERTS.INIT_PID,
        Type.pid(ERTS.nodeTable.CLIENT_NODE, [0, 0, clientCreation]),
      );
    });

    it("is the same object on each read", () => {
      assert.strictEqual(ERTS.INIT_PID, ERTS.INIT_PID);
    });

    it("is made again after the creation changes", () => {
      const oldPid = ERTS.INIT_PID;
      ERTS.nodeTable.clientCreation = (clientCreation ^ 1) >>> 0;
      const newPid = ERTS.INIT_PID;

      assert.strictEqual(oldPid.segments[2], clientCreation);
      assert.strictEqual(newPid.segments[2], ERTS.nodeTable.clientCreation);
      assert.strictEqual(ERTS.INIT_PID, newPid);
    });
  });

  describe("copiedReference()", () => {
    beforeEach(() => {
      resetNodeTable();
    });

    it("builds a reference", () => {
      assert.deepStrictEqual(
        ERTS.copiedReference("my_node@my_host", 4, [3, 2, 1]),
        Type.reference("my_node@my_host", 4, [3, 2, 1]),
      );
    });

    for (const registryName of [
      "binaryPatternRegistry",
      "matchSpecRegistry",
      "nativeObjectRegistry",
      "promiseRegistry",
      "regexPatternRegistry",
    ]) {
      it(`keeps the entry of an equal reference in ${registryName}`, async () => {
        const registry = ERTS[registryName];

        const copy = (() => {
          const ref = ERTS.uniqueReference();
          registry.put(ref, {a: 1});

          return ERTS.copiedReference(ref.node, ref.creation, ref.idWords);
        })();

        await collectGarbage();

        assert.equal(registry.size, 1);
        assert.deepStrictEqual(registry.get(copy), {a: 1});
      });
    }

    it("keeps the entry of an equal reference of another node", async () => {
      const copy = (() => {
        const ref = Type.reference("my_node@my_host", 4, [3, 2, 1]);
        ERTS.regexPatternRegistry.put(ref, "dummy");

        return ERTS.copiedReference("my_node@my_host", 4, [3, 2, 1]);
      })();

      await collectGarbage();

      assert.equal(ERTS.regexPatternRegistry.get(copy), "dummy");
    });

    it("returns the original object for the reference of an ETS table", () => {
      const ref = ERTS.etsTables.create({
        heir: null,
        isNamed: false,
        keypos: 1,
        name: Type.atom("my_table"),
        protection: "protected",
        type: "set",
      }).id;

      try {
        assert.strictEqual(
          ERTS.copiedReference(ref.node, ref.creation, ref.idWords),
          ref,
        );
      } finally {
        ERTS.etsTables.reset();
      }
    });

    it("gives an unseen node no local incarnation ID", () => {
      ERTS.copiedReference("my_node@my_host", 4, [3, 2, 1]);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(ERTS.nodeTable.data.size, 0);
    });
  });

  describe("formatErrorMap()", () => {
    const expandError = (fragment) => Type.bitstring(`expanded ${fragment}`);

    it("names the argument positions the fragments describe", () => {
      const result = ERTS.formatErrorMap(
        ["not_atom", "not_list"],
        1,
        Type.map(),
        expandError,
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.integer(1), Type.bitstring("expanded not_atom")],
          [Type.integer(2), Type.bitstring("expanded not_list")],
        ]),
      );
    });

    it("counts the argument positions from the given number", () => {
      const result = ERTS.formatErrorMap(
        ["not_atom"],
        3,
        Type.map(),
        expandError,
      );

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(3), Type.bitstring("expanded not_atom")]]),
      );
    });

    it("leaves the position of an empty fragment unnamed", () => {
      const result = ERTS.formatErrorMap(
        ["", "not_list"],
        1,
        Type.map(),
        expandError,
      );

      assert.deepStrictEqual(
        result,
        Type.map([[Type.integer(2), Type.bitstring("expanded not_list")]]),
      );
    });

    it("names the call as a whole for a general fragment", () => {
      const result = ERTS.formatErrorMap(
        [{general: "bad_options"}, "not_list"],
        1,
        Type.map(),
        expandError,
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.atom("general"), Type.bitstring("expanded bad_options")],
          [Type.integer(1), Type.bitstring("expanded not_list")],
        ]),
      );
    });

    it("keeps the entries the given map already holds", () => {
      const map = Type.map([[Type.atom("reason"), Type.bitstring("boom")]]);

      const result = ERTS.formatErrorMap(["not_atom"], 1, map, expandError);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.atom("reason"), Type.bitstring("boom")],
          [Type.integer(1), Type.bitstring("expanded not_atom")],
        ]),
      );
    });

    it("leaves the given map untouched", () => {
      const map = Type.map();

      ERTS.formatErrorMap(["not_atom"], 1, map, expandError);

      assert.deepStrictEqual(map, Type.map());
    });
  });

  describe("graphemes", () => {
    it("answers from the server's literals", () => {
      assert.equal(ERTS.graphemes.start(0x2764), "x");
      assert.equal(ERTS.graphemes.next("x", 0x200d), "y");
      assert.isNull(ERTS.graphemes.next("x", 0x61));
    });

    it("is built once", () => {
      assert.strictEqual(ERTS.graphemes, ERTS.graphemes);
    });
  });

  describe("initCall()", () => {
    it("is the frame of erl_init:start/2", () => {
      assert.deepStrictEqual(
        ERTS.initCall(),
        ERTS.callStack.newFrame("erl_init", "start", 2),
      );
    });
  });

  describe("isPromiseTask()", () => {
    it("returns true for a task registered for a promise", () => {
      const task = ERTS.registerPromise(Promise.resolve(42));

      assert.isTrue(ERTS.isPromiseTask(task));
    });

    it("returns true for a task whose promise was taken", () => {
      const task = ERTS.registerPromise(Promise.resolve(42));
      ERTS.takePromise(task);

      assert.isTrue(ERTS.isPromiseTask(task));
    });

    it("returns false for a task made in Elixir", () => {
      const mfa = Type.tuple([
        Type.atom("erlang"),
        Type.atom("apply"),
        Type.integer(2),
      ]);

      const task = Type.taskStruct(mfa, ERTS.INIT_PID, ERTS.uniqueReference());

      assert.isFalse(ERTS.isPromiseTask(task));
    });

    it("returns false for a Task struct without the mfa field", () => {
      assert.isFalse(ERTS.isPromiseTask(Type.struct("Task", [])));
    });
  });

  describe("isRegexCompilerLoaded()", () => {
    let originalCompiler, originalData, originalEngine;

    beforeEach(() => {
      originalCompiler = ERTS.regexCompiler;
      originalData = ERTS.regexUnicode;
      originalEngine = ERTS.regex;
    });

    afterEach(() => {
      ERTS.regexCompiler = originalCompiler;
      ERTS.regexUnicode = originalData;
      ERTS.regex = originalEngine;
    });

    it("is true when a compiler, an engine and the Unicode data were set", () => {
      ERTS.regexCompiler = {};
      ERTS.regex = {};
      ERTS.regexUnicode = {};

      assert.isTrue(ERTS.isRegexCompilerLoaded());
    });

    it("is false when no compiler was set", () => {
      ERTS.regexCompiler = null;

      assert.isFalse(ERTS.isRegexCompilerLoaded());
    });

    // The compiler's script can come before the engine's.
    it("is false when a compiler was set and no engine", () => {
      ERTS.regex = null;

      assert.isFalse(ERTS.isRegexCompilerLoaded());
    });

    // The compiler's script can come before the one with the data.
    it("is false when a compiler and an engine were set and no Unicode data", () => {
      ERTS.regexUnicode = null;

      assert.isFalse(ERTS.isRegexCompilerLoaded());
    });
  });

  describe("isRegexLoaded()", () => {
    let originalEngine;

    beforeEach(() => {
      originalEngine = ERTS.regex;
    });

    afterEach(() => {
      ERTS.regex = originalEngine;
    });

    it("is true when an engine was set", () => {
      ERTS.regex = {};

      assert.isTrue(ERTS.isRegexLoaded());
    });

    it("is false when no engine was set", () => {
      ERTS.regex = null;

      assert.isFalse(ERTS.isRegexLoaded());
    });
  });

  describe("regex", () => {
    let originalEngine;

    beforeEach(() => {
      originalEngine = ERTS.regex;
    });

    afterEach(() => {
      ERTS.regex = originalEngine;
    });

    it("gives the engine that was set", () => {
      const engine = {};
      ERTS.regex = engine;

      assert.strictEqual(ERTS.regex, engine);
    });

    it("raises when no engine was set", () => {
      ERTS.regex = null;

      assert.throws(
        () => ERTS.regex,
        HologramRuntimeError,
        "The regex engine is not loaded",
      );
    });
  });

  describe("regexCompiler", () => {
    let originalCompiler;

    beforeEach(() => {
      originalCompiler = ERTS.regexCompiler;
    });

    afterEach(() => {
      ERTS.regexCompiler = originalCompiler;
    });

    it("gives the compiler that was set", () => {
      const compiler = {};
      ERTS.regexCompiler = compiler;

      assert.strictEqual(ERTS.regexCompiler, compiler);
    });

    it("raises when no compiler was set", () => {
      ERTS.regexCompiler = null;

      assert.throws(
        () => ERTS.regexCompiler,
        HologramRuntimeError,
        "The regex compiler is not loaded",
      );
    });
  });

  describe("regex Unicode data", () => {
    const allData = ERTS.regexUnicode;

    afterEach(() => {
      ERTS.regexUnicode = allData;
      ERTS.usedRegexUnicode = null;
    });

    describe("loadedRegexUnicode", () => {
      it("gives the data of every property when both are loaded", () => {
        ERTS.usedRegexUnicode = buildRegexUnicode();

        assert.strictEqual(ERTS.loadedRegexUnicode, allData);
      });

      it("gives the data of the used properties when it's the only one", () => {
        ERTS.regexUnicode = null;
        ERTS.usedRegexUnicode = buildRegexUnicode();

        assert.strictEqual(ERTS.loadedRegexUnicode, ERTS.usedRegexUnicode);
      });

      it("is null without any data", () => {
        ERTS.regexUnicode = null;

        assert.isNull(ERTS.loadedRegexUnicode);
      });
    });

    describe("regexCharSet()", () => {
      it("returns the characters from the loaded data", () => {
        ERTS.regexUnicode = buildRegexUnicode([
          [0x31, 0x31, ["L"]],
          [0x62, 0x62, []],
        ]);

        assert.deepStrictEqual(ERTS.regexCharSet(["L"]), {
          content: "\\p{L}\\u{31}",
          removed: "\\u{62}",
        });
      });

      it("raises without any data", () => {
        ERTS.regexUnicode = null;

        assert.throws(
          () => ERTS.regexCharSet(["L", "Nd"]),
          HologramRuntimeError,
          "The Unicode data of \\p{L} is not loaded",
        );
      });

      it("raises for the property the data doesn't have", () => {
        assert.throws(
          () => ERTS.regexCharSet(["L", "scx=Arab"]),
          HologramRuntimeError,
          "The Unicode data of \\p{scx=Arab} is not loaded",
        );
      });
    });
  });

  describe("registerModuleMetadata()", () => {
    afterEach(() => {
      ERTS.moduleMetadata = {};
    });

    it("takes in the entries of a bundle", () => {
      ERTS.registerModuleMetadata({
        "Aaa.Bbb": {app: "my_app"},
      });

      assert.deepStrictEqual(ERTS.moduleMetadata, {
        "Aaa.Bbb": {app: "my_app"},
      });
    });

    // The runtime bundle registers its modules and each page bundle registers
    // its own, so what a later bundle brings joins what is already there.
    it("keeps the entries of the bundles registered before it", () => {
      ERTS.registerModuleMetadata({
        "Aaa.Bbb": {app: "my_app"},
      });

      ERTS.registerModuleMetadata({
        "Ccc.Ddd": {app: "my_app"},
      });

      assert.deepStrictEqual(ERTS.moduleMetadata, {
        "Aaa.Bbb": {app: "my_app"},
        "Ccc.Ddd": {app: "my_app"},
      });
    });
  });

  describe("registerStructFields()", () => {
    afterEach(() => {
      ERTS.structFields = {};
    });

    it("takes in the entries of a bundle", () => {
      ERTS.registerStructFields({"Aaa.Bbb": ["b", "a"]});

      assert.deepStrictEqual(ERTS.structFields, {"Aaa.Bbb": ["b", "a"]});
    });

    it("keeps the entries of the bundles registered before it", () => {
      ERTS.registerStructFields({"Aaa.Bbb": ["b", "a"]});
      ERTS.registerStructFields({"Ccc.Ddd": ["c"]});

      assert.deepStrictEqual(ERTS.structFields, {
        "Aaa.Bbb": ["b", "a"],
        "Ccc.Ddd": ["c"],
      });
    });

    it("replaces the entry of a type registered before", () => {
      ERTS.registerStructFields({"Aaa.Bbb": ["b", "a"]});
      ERTS.registerStructFields({"Aaa.Bbb": ["a", "b"]});

      assert.deepStrictEqual(ERTS.structFields, {"Aaa.Bbb": ["a", "b"]});
    });
  });

  describe("structFieldNames()", () => {
    let originalEntityFieldNames;

    beforeEach(() => {
      originalEntityFieldNames = ERTS.entityFieldNames;
      ERTS.entityFieldNames = null;
    });

    afterEach(() => {
      ERTS.entityFieldNames = originalEntityFieldNames;
      ERTS.structFields = {};
    });

    it("returns the registered names in their order", () => {
      ERTS.registerStructFields({"Aaa.Bbb": ["b", "a"]});

      assert.deepStrictEqual(ERTS.structFieldNames(Type.alias("Aaa.Bbb")), [
        "b",
        "a",
      ]);
    });

    it("tells apart types that differ only in the Elixir prefix", () => {
      ERTS.registerStructFields({":Aaa": ["b"], Aaa: ["a"]});

      assert.deepStrictEqual(ERTS.structFieldNames(Type.atom("Aaa")), ["b"]);
      assert.deepStrictEqual(ERTS.structFieldNames(Type.alias("Aaa")), ["a"]);
    });

    it("returns null for a type with no entry", () => {
      assert.isNull(ERTS.structFieldNames(Type.alias("Aaa.Bbb")));
    });

    it("returns null for a type named like a property of every JS object", () => {
      assert.isNull(ERTS.structFieldNames(Type.alias("toString")));
    });

    it("asks the data layer first", () => {
      ERTS.registerStructFields({"Aaa.Bbb": ["b", "a"]});
      ERTS.entityFieldNames = (name) => (name === "Aaa.Bbb" ? ["c"] : null);

      assert.deepStrictEqual(ERTS.structFieldNames(Type.alias("Aaa.Bbb")), [
        "c",
      ]);
    });

    it("falls back to the registered names for a type the data layer doesn't know", () => {
      ERTS.registerStructFields({"Aaa.Bbb": ["b", "a"]});
      ERTS.entityFieldNames = () => null;

      assert.deepStrictEqual(ERTS.structFieldNames(Type.alias("Aaa.Bbb")), [
        "b",
        "a",
      ]);
    });
  });

  describe("registerNativeObject()", () => {
    it("returns a reference", () => {
      const obj = {a: 1};
      const ref = ERTS.registerNativeObject(obj);

      assert.isTrue(Type.isReference(ref));
    });

    it("stores the object in the NativeObjectRegistry", () => {
      const obj = {a: 1};
      const ref = ERTS.registerNativeObject(obj);

      assert.strictEqual(ERTS.nativeObjectRegistry.get(ref), obj);
    });

    it("returns unique references for different objects", () => {
      const ref1 = ERTS.registerNativeObject({a: 1});
      const ref2 = ERTS.registerNativeObject({b: 2});

      assert.isFalse(Interpreter.isEqual(ref1, ref2));
    });

    it("returns an equal reference for an object that is already registered", () => {
      ERTS.nativeObjectRegistry.clear();

      const obj = {a: 1};
      const ref1 = ERTS.registerNativeObject(obj);
      const ref2 = ERTS.registerNativeObject(obj);

      assert.isTrue(Interpreter.isStrictlyEqual(ref1, ref2));
      assert.equal(ERTS.nativeObjectRegistry.size, 1);
    });
  });

  describe("registerPromise()", () => {
    it("returns a Task struct with correct fields", () => {
      const promise = Promise.resolve(42);
      const task = ERTS.registerPromise(promise);

      const mfa = Type.tuple([
        Type.alias("Hologram.JS"),
        Type.atom("call"),
        Type.integer(3),
      ]);

      const ref = Type.mapGet(task, Type.atom("ref"));

      const expected = Type.taskStruct(mfa, ERTS.INIT_PID, ref);

      assert.deepStrictEqual(task, expected);
    });

    it("has the worker's root process as the owner in a web worker", () => {
      const originalScheduler = ERTS.scheduler;

      Scheduler.reset();
      ERTS.scheduler = Scheduler;
      ERTS.threads = Threads;
      Threads.ownSlot = 2;

      try {
        const task = ERTS.registerPromise(Promise.resolve(42));
        const owner = Type.mapGet(task, Type.atom("owner"));

        assert.deepStrictEqual(
          owner,
          Scheduler.pidFor(ProcessNumber.ofRoot(2)),
        );
      } finally {
        Scheduler.reset();
        Threads.reset();
        ERTS.scheduler = originalScheduler;
        ERTS.threads = null;
      }
    });

    it("returns unique Task structs for different promises", () => {
      const task1 = ERTS.registerPromise(Promise.resolve(1));
      const task2 = ERTS.registerPromise(Promise.resolve(2));

      const ref1 = Type.mapGet(task1, Type.atom("ref"));
      const ref2 = Type.mapGet(task2, Type.atom("ref"));

      assert.isFalse(Interpreter.isEqual(ref1, ref2));
    });

    it("releases the promises whose Task structs are no longer in memory", async () => {
      ERTS.promiseRegistry.clear();

      const heldPromise = Promise.resolve(42);
      const heldTask = ERTS.registerPromise(heldPromise);

      (() => {
        for (let i = 0; i < 100; i++) {
          ERTS.registerPromise(Promise.resolve(i));
        }
      })();

      await collectGarbage();

      assert.equal(ERTS.promiseRegistry.size, 1);
      assert.strictEqual(ERTS.takePromise(heldTask), heldPromise);
    });
  });

  describe("takePromise()", () => {
    it("returns the stored Promise for a registered Task struct", () => {
      const promise = Promise.resolve(42);
      const task = ERTS.registerPromise(promise);

      assert.strictEqual(ERTS.takePromise(task), promise);
    });

    it("removes the Promise from the registry after taking", () => {
      const promise = Promise.resolve(42);
      const task = ERTS.registerPromise(promise);

      ERTS.takePromise(task);

      assert.isNull(ERTS.takePromise(task));
    });

    it("returns null for a copy of a Task struct that was taken", () => {
      const task = ERTS.registerPromise(Promise.resolve(42));
      const ref = Type.mapGet(task, Type.atom("ref"));

      const copiedTask = Type.taskStruct(
        "dummy_mfa",
        "dummy_owner",
        ERTS.copiedReference(ref.node, ref.creation, ref.idWords),
      );

      ERTS.takePromise(task);

      assert.isNull(ERTS.takePromise(copiedTask));
    });

    it("returns null when the ref is not in the registry", () => {
      const ref = ERTS.uniqueReference();
      const task = Type.taskStruct("dummy_mfa", "dummy_owner", ref);

      assert.isNull(ERTS.takePromise(task));
    });
  });

  describe("referenceOfKey()", () => {
    it("returns the reference with the key", () => {
      const ref = ERTS.uniqueReference();

      assert.deepStrictEqual(ERTS.referenceOfKey(Type.encodeMapKey(ref)), ref);
    });

    it("returns a reference whose highest word isn't zero", () => {
      const {CLIENT_NODE, clientCreation} = ERTS.nodeTable;
      const ref = Type.reference(CLIENT_NODE, clientCreation, [1, 2, 3]);

      assert.deepStrictEqual(ERTS.referenceOfKey(Type.encodeMapKey(ref)), ref);
    });
  });

  describe("uniqueReference()", () => {
    it("returns a reference", () => {
      const result = ERTS.uniqueReference();

      assert.isTrue(Type.isReference(result));
    });

    it("uses the client node", () => {
      const result = ERTS.uniqueReference();

      assert.strictEqual(result.node, ERTS.nodeTable.CLIENT_NODE);
    });

    it("uses this page load's creation", () => {
      const result = ERTS.uniqueReference();

      assert.strictEqual(result.creation, ERTS.nodeTable.clientCreation);
    });

    it("consecutive calls return unique references", () => {
      const ref1 = ERTS.uniqueReference();
      const ref2 = ERTS.uniqueReference();

      assert.isFalse(Interpreter.isEqual(ref1, ref2));
    });

    describe("ID words", () => {
      const referenceCounter = ERTS.referenceCounter;

      afterEach(() => {
        ERTS.referenceCounter = referenceCounter;
        ERTS.scheduler = null;
        ERTS.threads = null;
        Scheduler.reset();
        Threads.reset();
      });

      // Makes the running code act for the given slot, as the root process of its thread.
      const actAs = (slot) => {
        Scheduler.reset();
        ERTS.scheduler = Scheduler;
        ERTS.threads = Threads;
        Threads.ownSlot = slot;
      };

      // Returns the ID words of the reference made after the counter had the given halves.
      const idWordsAfter = (high, low) => {
        ERTS.referenceCounter = {high, low};

        return ERTS.uniqueReference().idWords;
      };

      it("hold the counter's low 18 bits, its next 14 bits and its high 32 bits", () => {
        assert.deepStrictEqual(
          idWordsAfter(0x89abcdef, 0xfffffffe),
          [0x3ffff, 0xfffc0000, 0x89abcdef],
        );

        assert.deepStrictEqual(
          idWordsAfter(0xffffffff, 0x80040006),
          [7, 0x80040000, 0xffffffff],
        );
      });

      it("carry from one word to the next", () => {
        assert.deepStrictEqual(idWordsAfter(5, 0x3ffff), [0, 0x40000, 5]);
        assert.deepStrictEqual(idWordsAfter(5, 0xffffffff), [0, 0, 6]);
      });

      it("have the acting slot in the scheduler bits of the middle one", () => {
        actAs(1);
        assert.deepStrictEqual(idWordsAfter(5, 6), [7, 1, 5]);

        actAs(255);

        assert.deepStrictEqual(
          idWordsAfter(0x89abcdef, 0xfffffffe),
          [0x3ffff, 0xfffc00ff, 0x89abcdef],
        );
      });

      it("differ between two threads whose counters are the same", () => {
        const pageIdWords = idWordsAfter(5, 6);
        actAs(1);

        assert.notDeepEqual(idWordsAfter(5, 6), pageIdWords);
      });

      it("make a later reference greater, also when a word carries", () => {
        for (const low of [0, 0x3fffe, 0x7ffffffe, 0xfffffffe]) {
          ERTS.referenceCounter = {high: 0x7fffffff, low};

          const refs = [1, 2, 3].map(() => ERTS.uniqueReference());

          assert.isAtLeast(refs[0].idWords[2], 0x7fffffff);
          assert.isTrue(Interpreter.compareTerms(refs[0], refs[1]) < 0);
          assert.isTrue(Interpreter.compareTerms(refs[1], refs[2]) < 0);
        }
      });

      it("are within the limits the BEAM has for its own references", () => {
        const ref = ERTS.uniqueReference();
        const [first, middle] = ref.idWords;

        assert.isAtMost(first, 0x3ffff);
        assert.strictEqual(middle & 0x3ffff, 0);

        const copy = Erlang["list_to_ref/1"](Erlang["ref_to_list/1"](ref));
        assert.deepStrictEqual(copy, ref);
      });
    });
  });
});
