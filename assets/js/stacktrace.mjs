"use strict";

import Bitstring from "./bitstring.mjs";
import ERTS from "./erts.mjs";
import Interpreter from "./interpreter.mjs";
import Type from "./type.mjs";

// The parts Elixir renders a stack frame in, kept apart rather than joined.
//
// Exception.format_stacktrace/1 joins them into the line the server prints. The
// error overlay reads them as they are, giving each its own tone - which is why
// they are worked out here rather than inside the rendering: an overlay reading
// the rendered line back would be reading a shape Elixir owns, and telling
// where a location ends and what was running begins is exactly what it can't do
// reliably from text.

// What stands under the frame of a function raising for a malformed frame.
const ENTRY_CALLER = {
  module: "Exception",
  function: "format_stacktrace_entry",
  arityOrArgs: 1,
};

// The text of a charlist, or null for a list of anything but the code points
// text can hold.
function charlistToText(list) {
  if (!Type.isCharlist(list)) {
    return null;
  }

  const codePoints = Array.from(Type.listItems(list), (codePoint) =>
    Type.integerToNumber(codePoint),
  );

  return codePoints.every((codePoint) =>
    Bitstring.isUnicodeScalarValue(codePoint),
  )
    ? String.fromCodePoint(...codePoints)
    : null;
}

// The name a generated anonymous function was defined under, and that
// function's arity, or null when the name isn't one Elixir generated for an
// anonymous function - it generates others, comprehensions among them, and
// those name no function they came from.
function extractAnonymousFunParent(name) {
  const match = /^-(.+)\/(\d+)-fun-\d+-$/.exec(name);

  return match === null ? null : {arity: match[2], name: match[1]};
}

// The application a frame's module belongs to, with its version. The server writes
// out only a version that is a list, an empty one included, and names the
// application alone for any other term.
function formatApp(appName) {
  if (appName === null) {
    return "";
  }

  const version = ERTS.appVersions.get(appName);

  return version !== undefined && Type.isList(version)
    ? `(${appName} ${interpolate(version)}) `
    : `(${appName}) `;
}

// What a frame says was passed: the arity when that is all it kept, and the
// arguments themselves when it kept those.
function formatArity(arityOrArgs) {
  if (Type.isList(arityOrArgs)) {
    // The name of the function that walks the list on the server.
    if (!Type.isEmptyList(arityOrArgs) && !Type.isProperList(arityOrArgs)) {
      Interpreter.raiseFunctionClauseError(
        "Enum",
        "-map/2-lists^map/1-1-",
        2,
        null,
        null,
        ENTRY_CALLER,
      );
    }

    const args = Array.from(Type.listItems(arityOrArgs), (arg) =>
      Interpreter.inspect(arg),
    );

    return `(${args.join(", ")})`;
  }

  if (!Type.isInteger(arityOrArgs)) {
    raiseNoClause("format_arity", [arityOrArgs]);
  }

  return `/${Type.integerToBigInt(arityOrArgs)}`;
}

// What was running in a frame that names a function value.
function formatFa(funTerm, arityOrArgs) {
  if (!Type.isAnonymousFunction(funTerm)) {
    raiseNoClause("format_fa", [funTerm, arityOrArgs]);
  }

  return `${Interpreter.inspect(funTerm)}${formatArity(arityOrArgs)}`;
}

// A file and where in it, each dropped once the one before it is missing - a
// line or column of zero counts as missing, as it does on the BEAM. A dropped
// value isn't turned into text, which could raise.
function formatLocation(location) {
  if (!Type.isList(location)) {
    raiseNoClause("format_location", [location]);
  }

  // Read first, as Elixir does, so an improper list raises for the same key.
  const column = $.locationValue(location, "column");
  const file = $.locationValue(location, "file");
  const line = $.locationValue(location, "line");

  if (Type.isNil(file)) {
    return "";
  }

  if (isMissingPosition(line)) {
    return `${interpolate(file)}: `;
  }

  if (isMissingPosition(column)) {
    return `${interpolate(file)}:${interpolate(line)}: `;
  }

  return `${interpolate(file)}:${interpolate(line)}:${interpolate(column)}: `;
}

// What was running in a frame. An anonymous function is named after the one it
// was defined in, since that is the name whoever reads the frame knows it by -
// and the arity in front of that name is the frame's, not that function's.
function formatMfa(moduleTerm, functionTerm, arityOrArgs) {
  if (!Type.isAtom(moduleTerm) || !Type.isAtom(functionTerm)) {
    raiseNoClause("format_mfa", [moduleTerm, functionTerm, arityOrArgs]);
  }

  const moduleText = Interpreter.inspect(moduleTerm);
  const parent = extractAnonymousFunParent(Type.atomToString(functionTerm));

  if (parent !== null) {
    const parentName = Interpreter.inspectAtomAs("remote_call", parent.name);

    return (
      `anonymous fn${formatArity(arityOrArgs)} in ` +
      `${moduleText}.${parentName}/${parent.arity}`
    );
  }

  const name = Interpreter.inspectAtomAs(
    "remote_call",
    Type.atomToString(functionTerm),
  );

  return `${moduleText}.${name}${formatArity(arityOrArgs)}`;
}

// The text "#{term}" gives. The BEAM's own frames hold a charlist and integers,
// which are spared the protocol dispatch, but a frame an app builds can hold any
// term that has String.Chars.
function interpolate(term) {
  if (Type.isInteger(term)) {
    return `${Type.integerToBigInt(term)}`;
  }

  const charlistText = charlistToText(term);

  if (charlistText !== null) {
    return charlistText;
  }

  const binary = Type.isBinary(term)
    ? term
    : Elixir_String_Chars["to_string/1"](term);

  // The server keeps invalid UTF-8 as the bytes it is, which a terminal shows as
  // U+FFFD. The parts are JS text, so they hold that already.
  return Bitstring.toDisplayText(binary);
}

function isMissingPosition(term) {
  return Type.isNil(term) || Interpreter.isEqual(term, Type.integer(0));
}

// Raises what a malformed frame raises on the server, from the function of
// Exception that has no clause for the part of the frame that is wrong.
function raiseNoClause(functionName, args) {
  // An empty caller keeps the running function's own frame as it is.
  const caller = functionName === "format_stacktrace_entry" ? {} : ENTRY_CALLER;

  Interpreter.raiseFunctionClauseError(
    "Exception",
    functionName,
    args.length,
    args,
    null,
    caller,
  );
}

export default class Stacktrace {
  // The application a module's code was compiled into, or null when the bundle
  // carries no metadata for it - which is what :application.get_application/1
  // answers :undefined for on the server.
  static appOf(moduleTerm) {
    // An Elixir module is keyed by its name without the Elixir prefix, an
    // Erlang one by the atom it is - the way each is keyed when its metadata is
    // emitted.
    const key = Type.isAlias(moduleTerm)
      ? Interpreter.moduleExName(moduleTerm)
      : Type.atomToString(moduleTerm);

    return ERTS.moduleMetadata[key]?.app ?? null;
  }

  // A frame as the line Exception.format_stacktrace_entry/1 writes.
  static formatEntry(frame) {
    const {app, location, running} = $.frameParts(frame);

    return `${app}${location}${running}`;
  }

  // A frame in the parts it reads in: the application it came from, where in
  // the source it was, and what was running there. Joined in that order, they
  // are the line Exception.format_stacktrace_entry/1 writes.
  //
  // The entries naming __MODULE__ and __FILE__ come from code the compiler
  // generates, and the three-element one names a function value rather than a
  // module and a name. None of them names an application.
  static frameParts(frame) {
    if (!Type.isTupleOfSize(frame, 3) && !Type.isTupleOfSize(frame, 4)) {
      raiseNoClause("format_stacktrace_entry", [frame]);
    }

    if (Type.tupleSize(frame) === 3) {
      const [funTerm, arityOrArgs, location] = Type.tupleToArray(frame);

      return {
        app: "",
        appName: null,
        location: formatLocation(location),
        running: formatFa(funTerm, arityOrArgs),
      };
    }

    const [moduleTerm, functionTerm, arityOrArgs, location] =
      Type.tupleToArray(frame);

    const functionName = Type.isAtom(functionTerm)
      ? Type.atomToString(functionTerm)
      : null;

    const arity = Type.isInteger(arityOrArgs)
      ? Type.integerToNumber(arityOrArgs)
      : null;

    const generatedParts = () => ({
      app: "",
      appName: null,
      location: formatLocation(location),
    });

    if (functionName === "__MODULE__" && arity === 0) {
      return {
        ...generatedParts(),
        running: `${Interpreter.inspect(moduleTerm)} (module)`,
      };
    }

    if (functionName === "__MODULE__" && arity === 1) {
      return {...generatedParts(), running: "(module)"};
    }

    if (functionName === "__FILE__" && arity === 1) {
      return {...generatedParts(), running: "(file)"};
    }

    // Checked before the location, as Elixir does, so a frame wrong in both raises
    // for the module. A PID gets past :application.get_application/1, which takes
    // one too.
    if (!Type.isAtom(moduleTerm) && !Type.isPid(moduleTerm)) {
      Interpreter.raiseFunctionClauseError(
        "application",
        "get_application",
        1,
        [moduleTerm],
        null,
        ENTRY_CALLER,
      );
    }

    const appName = Type.isAtom(moduleTerm) ? $.appOf(moduleTerm) : null;

    return {
      app: formatApp(appName),
      appName,
      location: formatLocation(location),
      running: formatMfa(moduleTerm, functionTerm, arityOrArgs),
    };
  }

  // What location[key] gives, for the location of a frame or the keyword list
  // given to IO.warn/2. Both can hold entries an app built wrong.
  static locationValue(location, key) {
    const entry = Erlang_Lists["keyfind/3"](
      Type.atom(key),
      Type.integer(1),
      location,
    );

    if (!Type.isTuple(entry)) {
      return Type.nil();
    }

    if (Type.tupleSize(entry) !== 2) {
      Interpreter.raiseCaseClauseError(entry);
    }

    return Type.tupleGet(entry, 1);
  }
}

const $ = Stacktrace;
