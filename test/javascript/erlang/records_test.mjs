"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedFalse,
  assertBoxedTrue,
  defineRuntimeGlobals,
  freeze,
  nativeRecordFixture,
} from "../support/helpers.mjs";

import Erlang_Records from "../../../assets/js/erlang/records.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/records_test.exs
// Always update both together.

const DEFINITIONS_MODULE = "ex_js_consistency_erlang_records_test";

const integer1 = freeze(Type.integer(1));
const integer2 = freeze(Type.integer(2));
const definitionsModule = freeze(Type.atom(DEFINITIONS_MODULE));

const record = freeze(
  nativeRecordFixture([integer1, integer2], {fieldNames: ["y", "x"]}),
);

const hiddenRecord = freeze(
  nativeRecordFixture([integer1], {
    name: "hidden",
    isExported: false,
    fieldNames: ["a"],
  }),
);

const emptyRecord = freeze(
  nativeRecordFixture([], {name: "empty", fieldNames: []}),
);

function assertArgumentError(callable) {
  assertBoxedError(callable, "ArgumentError", "argument error");
}

function assertBadrecordError(callable) {
  assertBoxedError(callable, "ErlangError", "Erlang error: {:badrecord, 1}");
}

function assertErrorFrame(functionName, args) {
  let caught;

  try {
    Erlang_Records[`${functionName}/${args.length}`](...args);
  } catch (error) {
    caught = error;
  }

  assert.deepStrictEqual(caught.stacktrace, [
    {
      module: "records",
      function: functionName,
      arityOrArgs: Type.list(args),
      file: null,
      line: null,
      errorInfo: null,
    },
  ]);
}

describe("Erlang_Records", () => {
  before(() => {
    const define = (name, isExported, fields) =>
      Interpreter.defineNativeRecord(
        DEFINITIONS_MODULE,
        name,
        isExported,
        fields.map(([fieldName]) => Type.atom(fieldName)),
        fields.map(([_fieldName, defaultValue]) => defaultValue),
      );

    define("point", true, [
      ["y"],
      ["x", Type.integer(5)],
      ["tag", Type.tuple([Type.atom("a"), integer1])],
    ]);

    define("hidden", false, [["b", Type.atom("undefined")], ["a"]]);
    define("empty", false, []);
  });

  describe("get/2", () => {
    const get = Erlang_Records["get/2"];

    it("returns the value of the field", () => {
      assert.deepStrictEqual(get(Type.atom("y"), record), integer1);
      assert.deepStrictEqual(get(Type.atom("x"), record), integer2);
    });

    it("returns the value of a field of a record that isn't exported", () => {
      assert.deepStrictEqual(get(Type.atom("a"), hiddenRecord), integer1);
    });

    it("raises ArgumentError if the record doesn't have the field", () => {
      assertArgumentError(() => get(Type.atom("z"), record));
    });

    it("raises ArgumentError if the first argument is not an atom", () => {
      assertArgumentError(() => get(integer1, record));
    });

    it("raises ArgumentError if the first argument is a binary with a field's name", () => {
      assertArgumentError(() => get(Type.bitstring("x"), record));
    });

    it("raises ArgumentError if the second argument is not a native record", () => {
      assertArgumentError(() =>
        get(Type.atom("x"), Type.tuple([Type.atom("a")])),
      );
    });

    it("error frame carries args", () => {
      assertErrorFrame("get", [Type.atom("x"), Type.tuple([Type.atom("a")])]);
    });
  });

  describe("get_definition/2", () => {
    const getDefinition = Erlang_Records["get_definition/2"];

    const buildDefinition = (isExported, fields) =>
      Type.tuple([
        Type.map([[Type.atom("is_exported"), Type.boolean(isExported)]]),
        Type.list(fields),
      ]);

    it("exported record, with defaults for some of the fields", () => {
      assert.deepStrictEqual(
        getDefinition(definitionsModule, Type.atom("point")),
        buildDefinition(true, [
          Type.atom("y"),
          Type.tuple([Type.atom("x"), Type.integer(5)]),
          Type.tuple([
            Type.atom("tag"),
            Type.tuple([Type.atom("a"), integer1]),
          ]),
        ]),
      );
    });

    it("record that isn't exported, with undefined as a default", () => {
      assert.deepStrictEqual(
        getDefinition(definitionsModule, Type.atom("hidden")),
        buildDefinition(false, [
          Type.tuple([Type.atom("b"), Type.atom("undefined")]),
          Type.atom("a"),
        ]),
      );
    });

    it("record without fields", () => {
      assert.deepStrictEqual(
        getDefinition(definitionsModule, Type.atom("empty")),
        buildDefinition(false, []),
      );
    });

    it("raises ArgumentError if the module doesn't define the record", () => {
      assertArgumentError(() =>
        getDefinition(definitionsModule, Type.atom("missing")),
      );
    });

    it("raises ArgumentError if the module isn't there", () => {
      assertArgumentError(() =>
        getDefinition(
          Type.atom("ex_js_consistency_missing_module"),
          Type.atom("point"),
        ),
      );
    });

    it("raises ArgumentError if the first argument is not an atom", () => {
      assertArgumentError(() => getDefinition(integer1, Type.atom("point")));
    });

    it("raises ArgumentError if the second argument is not an atom", () => {
      assertArgumentError(() => getDefinition(definitionsModule, integer1));
    });

    it("error frame carries args", () => {
      assertErrorFrame("get_definition", [integer1, Type.atom("point")]);
    });
  });

  describe("get_field_names/1", () => {
    const getFieldNames = Erlang_Records["get_field_names/1"];

    it("returns the names in declaration order", () => {
      assert.deepStrictEqual(
        getFieldNames(record),
        Type.list([Type.atom("y"), Type.atom("x")]),
      );
    });

    it("record without fields", () => {
      assert.deepStrictEqual(getFieldNames(emptyRecord), Type.list());
    });

    it("raises ErlangError if the argument is not a native record", () => {
      assertBadrecordError(() => getFieldNames(integer1));
    });

    it("error frame carries args", () => {
      assertErrorFrame("get_field_names", [integer1]);
    });
  });

  describe("get_module/1", () => {
    const getModule = Erlang_Records["get_module/1"];

    it("returns the module", () => {
      assert.deepStrictEqual(getModule(record), Type.atom("nr"));
    });

    it("raises ArgumentError if the argument is not a native record", () => {
      assertArgumentError(() => getModule(integer1));
    });

    it("error frame carries args", () => {
      assertErrorFrame("get_module", [integer1]);
    });
  });

  describe("get_name/1", () => {
    const getName = Erlang_Records["get_name/1"];

    it("returns the name", () => {
      assert.deepStrictEqual(getName(record), Type.atom("point"));
    });

    it("raises ArgumentError if the argument is not a native record", () => {
      assertArgumentError(() => getName(integer1));
    });

    it("error frame carries args", () => {
      assertErrorFrame("get_name", [integer1]);
    });
  });

  describe("is_exported/1", () => {
    const isExported = Erlang_Records["is_exported/1"];

    it("exported record", () => {
      assertBoxedTrue(isExported(record));
    });

    it("record that isn't exported", () => {
      assertBoxedFalse(isExported(hiddenRecord));
    });

    it("raises ErlangError if the argument is not a native record", () => {
      assertBadrecordError(() => isExported(integer1));
    });

    it("error frame carries args", () => {
      assertErrorFrame("is_exported", [integer1]);
    });
  });
});
