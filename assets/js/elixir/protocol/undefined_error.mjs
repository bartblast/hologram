"use strict";

import Bitstring from "../../bitstring.mjs";
import Interpreter from "../../interpreter.mjs";
import Type from "../../type.mjs";

// Ported rather than transpiled because Elixir indents the inspected value with
// a regex. The runtime script of every app holds this function, so the regex
// would make every app need the regex engine.
const Elixir_Protocol_UndefinedError = {
  // Deps: [Kernel.inspect/2]
  "message/1": (struct) => {
    // The one clause matches a map with these keys, whatever their values.
    if (
      !Type.isMap(struct) ||
      ["protocol", "value", "description"].some(
        (key) => Type.mapGet(struct, Type.atom(key)) === undefined,
      )
    ) {
      Interpreter.raiseFunctionClauseError(
        "Protocol.UndefinedError",
        "message",
        1,
        [struct],
      );
    }

    const protocol = Type.mapGet(struct, Type.atom("protocol"));
    const value = Type.mapGet(struct, Type.atom("value"));
    const description = Type.mapGet(struct, Type.atom("description"));

    const inspectedValue = inspect(
      value,
      Type.keywordList([[Type.atom("pretty"), Type.boolean(true)]]),
    );

    return Bitstring.concat([
      Type.bitstring(
        `protocol ${inspect(protocol)} not implemented for ${valueType(value)}`,
      ),
      renderDescription(description),
      Type.bitstring(
        `${renderImplementations(protocol)}\n\nGot value:\n\n${indent(inspectedValue)}\n`,
      ),
    ]);
  },
};

// Pads only the lines with contents on them, the way Elixir's ~r/^(?=.+)/m does.
function indent(text) {
  return text
    .split("\n")
    .map((line) => (line === "" ? line : `    ${line}`))
    .join("\n");
}

function inspect(term, opts = Type.keywordList()) {
  return Bitstring.toText(Elixir_Kernel["inspect/2"](term, opts));
}

// Built from segments, so that a description that isn't a binary raises what
// the <> operator raises.
function renderDescription(description) {
  if (Interpreter.isStrictlyEqual(description, Type.bitstring(""))) {
    return description;
  }

  return Type.bitstring([
    Type.bitstringSegment(Type.bitstring(", "), {type: "binary"}),
    Type.bitstringSegment(description, {type: "binary"}),
  ]);
}

// A bundle that holds a protocol's impl_for!/1, which raises this error, holds its
// __protocol__/1 too (see add_protocol_call_graph_edges/2 in call_graph.ex). For a
// module that isn't a protocol the call raises UndefinedFunctionError, and
// Exception.message/1 puts that in the message, as on the server.
function renderImplementations(protocol) {
  const result = Interpreter.callNamedFunction(
    protocol,
    Type.atom("__protocol__"),
    Type.list([Type.atom("impls")]),
    Interpreter.buildContext(),
  );

  // The result is :not_consolidated or {:consolidated, types}.
  if (!Type.isTuple(result)) {
    return "";
  }

  const types = Type.tupleGet(result, 1);

  if (Type.isEmptyList(types)) {
    return ". There are no implementations for this protocol.";
  }

  const typesText = Array.from(Type.listItems(types), (type) =>
    inspect(type),
  ).join(", ");

  return `. This protocol is implemented for: ${typesText}`;
}

function valueType(value) {
  switch (Type.typeOf(value)) {
    case "anonymous_function":
      return "Function";

    case "atom":
      return "Atom";

    case "bitstring":
      return "BitString";

    case "float":
      return "Float";

    case "integer":
      return "Integer";

    case "list":
      return "List";

    case "map": {
      const struct = Type.mapGet(value, Type.atom("__struct__"));
      return struct === undefined ? "Map" : `${inspect(struct)} (a struct)`;
    }

    case "pid":
      return "PID";

    case "port":
      return "Port";

    case "reference":
      return "Reference";

    case "tuple":
      return "Tuple";

    default:
      Interpreter.raiseFunctionClauseError(
        "Protocol.UndefinedError",
        "value_type",
        1,
        [value],
      );
  }
}

export default Elixir_Protocol_UndefinedError;
