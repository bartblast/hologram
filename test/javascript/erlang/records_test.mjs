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

const EXPORTED = freeze(
  Type.map([[Type.atom("is_exported"), Type.boolean(true)]]),
);

const updatableRecord = freeze(
  nativeRecordFixture([integer1, integer2], {fieldNames: ["x", "y"]}),
);

function assertArgumentError(callable) {
  assertBoxedError(callable, "ArgumentError", "argument error");
}

function assertBadrecordError(callable) {
  assertBoxedError(callable, "ErlangError", "Erlang error: {:badrecord, 1}");
}

function assertErlangError(callable, reason) {
  assertBoxedError(callable, "ErlangError", `Erlang error: ${reason}`);
}

function assertBadmapError(callable) {
  assertBoxedError(callable, "BadMapError", "expected a map, got:\n\n    3\n");
}

function buildFields(pairs) {
  return Type.list(
    pairs.map(([name, value]) => Type.tuple([Type.atom(name), value])),
  );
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

  describe("create/4", () => {
    const create = Erlang_Records["create/4"];
    const nr = Type.atom("nr");
    const point = Type.atom("point");
    const integer3 = Type.integer(3);

    const badField = Type.tuple([integer1, integer2]);
    const goodField = Type.tuple([Type.atom("x"), integer1]);

    const createPoint = (fields, options = EXPORTED) =>
      create(nr, point, fields, options);

    it("exported record, with the fields in the given order", () => {
      assert.deepStrictEqual(
        createPoint(
          buildFields([
            ["y", integer1],
            ["x", integer2],
          ]),
        ),
        record,
      );
    });

    it("record that isn't exported", () => {
      assert.deepStrictEqual(
        create(
          nr,
          Type.atom("hidden"),
          buildFields([["a", integer1]]),
          Type.map([[Type.atom("is_exported"), Type.boolean(false)]]),
        ),
        hiddenRecord,
      );
    });

    it("record without fields", () => {
      assert.deepStrictEqual(
        create(nr, Type.atom("empty"), Type.list(), EXPORTED),
        emptyRecord,
      );
    });

    it("doesn't use the module's own definition", () => {
      const result = create(
        definitionsModule,
        Type.atom("point"),
        buildFields([["other", integer1]]),
        EXPORTED,
      );

      assert.deepStrictEqual(
        Erlang_Records["get_field_names/1"](result),
        Type.list([Type.atom("other")]),
      );
    });

    it("gives a record strictly equal to the one the module makes", () => {
      const made = Interpreter.createNativeRecord(
        DEFINITIONS_MODULE,
        "point",
        true,
        ["y"],
        [integer1],
        true,
      );

      const result = create(
        definitionsModule,
        Type.atom("point"),
        buildFields([
          ["y", integer1],
          ["x", Type.integer(5)],
          ["tag", Type.tuple([Type.atom("a"), integer1])],
        ]),
        EXPORTED,
      );

      assert.isTrue(Interpreter.isStrictlyEqual(result, made));
    });

    it("raises ErlangError if the name is not an atom", () => {
      assertErlangError(
        () => create(nr, integer2, Type.list(), EXPORTED),
        "{:badrecord, 2}",
      );

      assertErlangError(
        () => create(integer1, integer2, Type.list(), integer3),
        "{:badrecord, 2}",
      );
    });

    it("raises ErlangError with the name if the module is not an atom, before it checks the options", () => {
      assertErlangError(
        () => create(integer1, point, Type.list(), integer3),
        "{:badrecord, :point}",
      );
    });

    it("raises BadMapError if the options are not a map, before it checks the fields", () => {
      assertBadmapError(() => createPoint(Type.list([badField]), integer3));
    });

    it("raises ArgumentError if the options have no is_exported, before it checks the fields", () => {
      assertArgumentError(() => createPoint(Type.list([badField]), Type.map()));

      assertArgumentError(() =>
        createPoint(
          Type.list([badField]),
          Type.map([[Type.atom("a"), integer1]]),
        ),
      );
    });

    it("raises ArgumentError if the options have an extra key", () => {
      assertArgumentError(() =>
        createPoint(
          Type.list(),
          Type.map([
            [Type.atom("is_exported"), Type.boolean(true)],
            [Type.atom("a"), integer1],
          ]),
        ),
      );
    });

    it("raises ArgumentError if is_exported is not a boolean", () => {
      assertArgumentError(() =>
        createPoint(
          Type.list(),
          Type.map([[Type.atom("is_exported"), integer1]]),
        ),
      );
    });

    it("raises ArgumentError if the fields are not a list", () => {
      assertArgumentError(() => createPoint(Type.atom("foo")));
    });

    it("raises ArgumentError if the fields are an improper list, before it checks each of them", () => {
      assertArgumentError(() =>
        createPoint(Type.improperList([badField, Type.atom("z")])),
      );
    });

    it("raises ArgumentError if a field is not a pair", () => {
      assertArgumentError(() =>
        createPoint(Type.list([Type.atom("z"), badField])),
      );

      assertArgumentError(() =>
        createPoint(
          Type.list([Type.tuple([Type.atom("x"), integer1, integer2])]),
        ),
      );
    });

    it("raises ErlangError if a field's name is not an atom", () => {
      assertErlangError(
        () => createPoint(Type.list([badField, Type.atom("z")])),
        "{:badfield, {{:nr, :point}, 1}}",
      );
    });

    it("raises ArgumentError if a field is given twice", () => {
      assertArgumentError(() =>
        createPoint(
          buildFields([
            ["x", integer1],
            ["x", integer2],
          ]),
        ),
      );
    });

    it("checks all the fields before it looks for one given twice", () => {
      assertErlangError(
        () =>
          createPoint(
            Type.list([goodField, goodField, Type.tuple([integer3, integer3])]),
          ),
        "{:badfield, {{:nr, :point}, 3}}",
      );
    });

    it("error frame carries args", () => {
      assertErrorFrame("create", [nr, point, Type.atom("foo"), EXPORTED]);
    });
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

  describe("update/4", () => {
    const update = Erlang_Records["update/4"];
    const nr = Type.atom("nr");
    const point = Type.atom("point");
    const integer3 = Type.integer(3);
    const integer9 = Type.integer(9);

    const updatePoint = (pairs) =>
      update(
        updatableRecord,
        nr,
        point,
        Type.map(pairs.map((key) => [key, integer9])),
      );

    const assertBadKey = (keys, expected) =>
      assertErlangError(
        () => updatePoint(keys),
        `{:badfield, {{:nr, :point}, ${expected}}}`,
      );

    it("sets one field and leaves the given record as it was", () => {
      assert.deepStrictEqual(
        updatePoint([Type.atom("y")]),
        nativeRecordFixture([integer1, integer9]),
      );

      assert.deepStrictEqual(
        updatableRecord,
        nativeRecordFixture([integer1, integer2]),
      );
    });

    it("sets all the fields", () => {
      assert.deepStrictEqual(
        updatePoint([Type.atom("y"), Type.atom("x")]),
        nativeRecordFixture([integer9, integer9]),
      );
    });

    it("record that isn't exported", () => {
      assert.deepStrictEqual(
        update(
          hiddenRecord,
          nr,
          Type.atom("hidden"),
          Type.map([[Type.atom("a"), integer9]]),
        ),
        nativeRecordFixture([integer9], {
          name: "hidden",
          isExported: false,
          fieldNames: ["a"],
        }),
      );
    });

    it("empty map", () => {
      assert.deepStrictEqual(updatePoint([]), updatableRecord);
    });

    it("takes any record and module if the name is _", () => {
      const updates = Type.map([[Type.atom("x"), integer9]]);
      const expected = nativeRecordFixture([integer9, integer2]);

      assert.deepStrictEqual(
        update(updatableRecord, Type.atom("other"), Type.atom("_"), updates),
        expected,
      );

      assert.deepStrictEqual(
        update(updatableRecord, integer1, Type.atom("_"), updates),
        expected,
      );
    });

    it("names the record's own module and name in the error if the name is _", () => {
      assertErlangError(
        () =>
          update(
            updatableRecord,
            Type.atom("other"),
            Type.atom("_"),
            Type.map([[Type.atom("z"), integer1]]),
          ),
        "{:badfield, {{:nr, :point}, :z}}",
      );
    });

    it("raises ErlangError if the first argument is not a native record, before it checks the map", () => {
      assertErlangError(
        () => update(integer1, nr, point, integer3),
        "{:badrecord, 1}",
      );
    });

    it("raises ErlangError with the given name if the module is not the record's, before it checks the map", () => {
      for (const module of [Type.atom("z"), Type.atom("_"), integer1]) {
        assertErlangError(
          () => update(updatableRecord, module, point, integer3),
          "{:badrecord, :point}",
        );
      }
    });

    it("raises ErlangError with the given name if it is not the record's", () => {
      assertErlangError(
        () => update(updatableRecord, nr, Type.atom("c"), Type.map()),
        "{:badrecord, :c}",
      );

      assertErlangError(
        () => update(updatableRecord, nr, integer1, Type.map()),
        "{:badrecord, 1}",
      );
    });

    it("raises BadMapError if the last argument is not a map", () => {
      assertBadmapError(() => update(updatableRecord, nr, point, integer3));
    });

    it("raises ErlangError if the record doesn't have a field", () => {
      assertBadKey([Type.atom("x"), Type.atom("z")], ":z");
    });

    it("raises ErlangError if a key is a binary with a field's name", () => {
      assertBadKey([Type.atom("x"), Type.bitstring("x")], '"x"');
    });

    it("names false, then true, before the other atoms", () => {
      const aa = Type.atom("aa");

      assertBadKey([aa, Type.boolean(false)], "false");
      assertBadKey([aa, Type.boolean(true)], "true");
      assertBadKey([Type.boolean(true), Type.boolean(false)], "false");
    });

    it("names the smallest key across types", () => {
      const falseAtom = Type.boolean(false);
      const tuple = Type.tuple([integer1]);

      assertBadKey([falseAtom, integer1], "1");
      assertBadKey([falseAtom, Type.float(1.5)], "1.5");
      assertBadKey([tuple, Type.atom("zz")], ":zz");
      assertBadKey(
        [Type.bitstring("a"), Type.list(), Type.map(), tuple],
        "{1}",
      );
    });

    it("names an integer before a float", () => {
      assertBadKey([Type.float(1.0), integer2], "2");
    });

    it("names -0.0 before 0.0", () => {
      assertBadKey([Type.float(0.0), Type.float(-0.0)], "-0.0");
    });

    it("names the smallest key of a map with more than 32 keys", () => {
      const integers = Array.from({length: 40}, (_item, index) =>
        Type.integer(index + 1),
      );

      assertBadKey([Type.float(0.5), Type.atom("zz"), ...integers], "1");
    });

    it("error frame carries args", () => {
      assertErrorFrame("update", [updatableRecord, nr, point, integer3]);
    });
  });
});
