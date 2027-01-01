"use strict";

import {
  assert,
  assertBoxedError,
  buildFunctionClauseErrorMsg,
  buildUndefinedFunctionErrorMsg,
  contextFixture,
  defineInspectFixture,
  defineRuntimeGlobals,
  nativeRecordFixture,
  sinon,
} from "../../support/helpers.mjs";

import Bitstring from "../../../../assets/js/bitstring.mjs";
import * as Elixir_Protocol_UndefinedError from "../../../../assets/js/elixir/protocol/undefined_error.mjs";
import NodeTable from "../../../../assets/js/erts/node_table.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/protocol/undefined_error_test.exs
// Always update both together.

function defineProtocol(name, impls) {
  globalThis[`Elixir_${name}`] = {"__protocol__/1": (_key) => impls};
}

function expectedMessage(type, inspected) {
  return `protocol MyProtocol1 not implemented for ${type}\n\nGot value:\n\n    ${inspected}\n`;
}

function message(protocol, value, description = Type.bitstring("")) {
  const struct = Type.struct("Protocol.UndefinedError", [
    [Type.atom("__exception__"), Type.boolean(true)],
    [Type.atom("description"), description],
    [Type.atom("protocol"), Type.alias(protocol)],
    [Type.atom("value"), value],
  ]);

  return Bitstring.toText(Elixir_Protocol_UndefinedError["message/1"](struct));
}

describe("Elixir_Protocol_UndefinedError", () => {
  let undefineInspectFixture;

  before(() => {
    undefineInspectFixture = defineInspectFixture();

    defineProtocol("MyProtocol1", Type.atom("not_consolidated"));

    defineProtocol(
      "MyProtocol2",
      Type.tuple([Type.atom("consolidated"), Type.list()]),
    );

    defineProtocol(
      "MyProtocol3",
      Type.tuple([
        Type.atom("consolidated"),
        Type.list([
          Type.alias("Atom"),
          Type.atom("my_type"),
          Type.alias("List"),
        ]),
      ]),
    );

    globalThis.Elixir_MyProtocol4 = {__exports__: new Set()};
  });

  after(() => {
    undefineInspectFixture();

    delete globalThis.Elixir_MyProtocol1;
    delete globalThis.Elixir_MyProtocol2;
    delete globalThis.Elixir_MyProtocol3;
    delete globalThis.Elixir_MyProtocol4;
  });

  describe("message/1", () => {
    it("atom", () => {
      assert.equal(
        message("MyProtocol1", Type.atom("abc")),
        expectedMessage("Atom", ":abc"),
      );
    });

    it("binary", () => {
      assert.equal(
        message("MyProtocol1", Type.bitstring("abc")),
        expectedMessage("BitString", '"abc"'),
      );
    });

    it("bitstring that isn't a binary", () => {
      assert.equal(
        message("MyProtocol1", Type.bitstring([1, 0, 1])),
        expectedMessage("BitString", "<<5::size(3)>>"),
      );
    });

    it("float", () => {
      assert.equal(
        message("MyProtocol1", Type.float(1.5)),
        expectedMessage("Float", "1.5"),
      );
    });

    it("function", () => {
      const fun = Type.functionCapture(
        "String",
        "contains?",
        2,
        contextFixture(),
      );

      assert.equal(
        message("MyProtocol1", fun),
        expectedMessage("Function", "&String.contains?/2"),
      );
    });

    it("integer", () => {
      assert.equal(
        message("MyProtocol1", Type.integer(123)),
        expectedMessage("Integer", "123"),
      );
    });

    it("list", () => {
      assert.equal(
        message("MyProtocol1", Type.list([Type.integer(1), Type.integer(2)])),
        expectedMessage("List", "[1, 2]"),
      );
    });

    it("map", () => {
      assert.equal(
        message("MyProtocol1", Type.map([[Type.atom("a"), Type.integer(1)]])),
        expectedMessage("Map", "%{a: 1}"),
      );
    });

    it("PID", () => {
      assert.equal(
        message(
          "MyProtocol1",
          Type.pid(NodeTable.CLIENT_NODE, [11, 222, NodeTable.clientCreation]),
        ),
        expectedMessage("PID", "#PID<0.11.222>"),
      );
    });

    it("port", () => {
      assert.equal(
        message(
          "MyProtocol1",
          Type.port(NodeTable.CLIENT_NODE, [11, NodeTable.clientCreation]),
        ),
        expectedMessage("Port", "#Port<0.11>"),
      );
    });

    it("reference", () => {
      assert.equal(
        message(
          "MyProtocol1",
          Type.reference(
            NodeTable.CLIENT_NODE,
            NodeTable.clientCreation,
            [3, 2, 1],
          ),
        ),
        expectedMessage("Reference", "#Reference<0.1.2.3>"),
      );
    });

    it("struct", () => {
      assert.equal(
        message("MyProtocol1", Type.range(1, 3, 1)),
        expectedMessage("Range (a struct)", "1..3"),
      );
    });

    it("tuple", () => {
      assert.equal(
        message("MyProtocol1", Type.tuple([Type.integer(1), Type.integer(2)])),
        expectedMessage("Tuple", "{1, 2}"),
      );
    });

    it("value wider than 80 columns", () => {
      const text = "a".repeat(40);

      const value = Type.tuple([Type.bitstring(text), Type.bitstring(text)]);

      assert.equal(
        message("MyProtocol1", value),
        expectedMessage("Tuple", `{"${text}",\n     "${text}"}`),
      );
    });

    it("with description", () => {
      assert.equal(
        message(
          "MyProtocol1",
          Type.integer(123),
          Type.bitstring("my description"),
        ),
        expectedMessage("Integer, my description", "123"),
      );
    });

    it("with description that is not a binary", () => {
      assertBoxedError(
        () => message("MyProtocol1", Type.integer(123), Type.atom("abc")),
        "ArgumentError",
        "construction of binary failed: segment 2 of type 'binary': expected a binary but got: :abc",
      );
    });

    it("protocol with no implementations", () => {
      assert.equal(
        message(
          "MyProtocol2",
          Type.integer(123),
          Type.bitstring("my description"),
        ),
        "protocol MyProtocol2 not implemented for Integer, my description. There are no implementations for this protocol.\n\nGot value:\n\n    123\n",
      );
    });

    it("protocol with several implementations", () => {
      assert.equal(
        message("MyProtocol3", Type.integer(123)),
        "protocol MyProtocol3 not implemented for Integer. This protocol is implemented for: Atom, :my_type, List\n\nGot value:\n\n    123\n",
      );
    });

    it("protocol module without the __protocol__/1 function", () => {
      assertBoxedError(
        () => message("MyProtocol4", Type.integer(123)),
        "UndefinedFunctionError",
        buildUndefinedFunctionErrorMsg(
          Type.alias("MyProtocol4"),
          "__protocol__",
          1,
        ),
      );
    });

    it("raises FunctionClauseError if the value is a native record", () => {
      const value = nativeRecordFixture();

      assertBoxedError(
        () => message("MyProtocol1", value),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Protocol.UndefinedError.value_type/1", [
          value,
        ]),
      );
    });

    it("raises FunctionClauseError if the struct lacks the protocol", () => {
      const struct = Type.map([
        [Type.atom("value"), Type.integer(123)],
        [Type.atom("description"), Type.bitstring("")],
      ]);

      assertBoxedError(
        () => Elixir_Protocol_UndefinedError["message/1"](struct),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Protocol.UndefinedError.message/1", [
          struct,
        ]),
      );
    });

    it("raises FunctionClauseError if the struct lacks the value", () => {
      const struct = Type.map([
        [Type.atom("protocol"), Type.alias("MyProtocol1")],
        [Type.atom("description"), Type.bitstring("")],
      ]);

      assertBoxedError(
        () => Elixir_Protocol_UndefinedError["message/1"](struct),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Protocol.UndefinedError.message/1", [
          struct,
        ]),
      );
    });

    it("raises FunctionClauseError if the struct lacks the description", () => {
      const struct = Type.map([
        [Type.atom("protocol"), Type.alias("MyProtocol1")],
        [Type.atom("value"), Type.integer(123)],
      ]);

      assertBoxedError(
        () => Elixir_Protocol_UndefinedError["message/1"](struct),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Protocol.UndefinedError.message/1", [
          struct,
        ]),
      );
    });

    it("raises FunctionClauseError if the argument is not a map", () => {
      const arg = Type.atom("abc");

      assertBoxedError(
        () => Elixir_Protocol_UndefinedError["message/1"](arg),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Protocol.UndefinedError.message/1", [arg]),
      );
    });

    // The client's inspect doesn't use the Inspect protocol, so it's stubbed.
    it("indents only the lines with contents when the inspected value has several lines", () => {
      const value = Type.struct("MyStruct", []);
      const originalInspect = globalThis.Elixir_Kernel["inspect/2"];

      const stub = sinon
        .stub(globalThis.Elixir_Kernel, "inspect/2")
        .callsFake((term, opts) =>
          term === value
            ? Type.bitstring("line 1\n\n  line 3")
            : originalInspect(term, opts),
        );

      try {
        assert.equal(
          message("MyProtocol1", value),
          expectedMessage("MyStruct (a struct)", "line 1\n\n      line 3"),
        );
      } finally {
        stub.restore();
      }
    });
  });
});
