"use strict";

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

// A location's file is a charlist, the way the BEAM writes one.
function charlistToText(charlist) {
  const codePoints = Array.from(Type.listItems(charlist), (codePoint) =>
    Type.integerToNumber(codePoint),
  );

  return String.fromCodePoint(...codePoints);
}

// The name a generated anonymous function was defined under, and that
// function's arity, or null when the name isn't one Elixir generated for an
// anonymous function - it generates others, comprehensions among them, and
// those name no function they came from.
function extractAnonymousFunParent(name) {
  const match = /^-(.+)\/(\d+)-fun-\d+-$/.exec(name);

  return match === null ? null : {arity: match[2], name: match[1]};
}

// What a frame says was passed: the arity when that is all it kept, and the
// arguments themselves when it kept those.
function formatArity(arityOrArgs) {
  if (Type.isList(arityOrArgs)) {
    const args = Array.from(Type.listItems(arityOrArgs), (arg) =>
      Interpreter.inspect(arg),
    );

    return `(${args.join(", ")})`;
  }

  return `/${Type.integerToBigInt(arityOrArgs)}`;
}

// A file and where in it, each dropped once the one before it is missing - a
// line or column of zero counts as missing, as it does on the BEAM.
function formatFileLine(file, line, column) {
  if (file === null) {
    return "";
  }

  if (line === null || line === 0n) {
    return `${file}: `;
  }

  if (column === null || column === 0n) {
    return `${file}:${line}: `;
  }

  return `${file}:${line}:${column}: `;
}

function formatLocation(location) {
  const value = (key) => {
    for (const entry of Type.listItems(location)) {
      if (
        Type.isTuple(entry) &&
        Type.atomToString(Type.tupleGet(entry, 0)) === key
      ) {
        return Type.tupleGet(entry, 1);
      }
    }

    return undefined;
  };

  const file = value("file");
  const line = value("line");
  const column = value("column");

  return formatFileLine(
    file === undefined ? null : charlistToText(file),
    line === undefined ? null : Type.integerToBigInt(line),
    column === undefined ? null : Type.integerToBigInt(column),
  );
}

// What was running in a frame. An anonymous function is named after the one it
// was defined in, since that is the name whoever reads the frame knows it by -
// and the arity in front of that name is the frame's, not that function's.
function formatMfa(moduleTerm, functionTerm, arityOrArgs) {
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

  // A frame in the parts it reads in: the application it came from, where in
  // the source it was, and what was running there. Joined in that order, they
  // are the line Exception.format_stacktrace_entry/1 writes.
  //
  // The entries naming __MODULE__ and __FILE__ come from code the compiler
  // generates, and the three-element one names a function value rather than a
  // module and a name. None of them names an application.
  static frameParts(frame) {
    if (Type.tupleSize(frame) === 3) {
      const [funTerm, arityOrArgs, location] = Type.tupleToArray(frame);

      return {
        app: "",
        appName: null,
        location: formatLocation(location),
        running: `${Interpreter.inspect(funTerm)}${formatArity(arityOrArgs)}`,
      };
    }

    const [moduleTerm, functionTerm, arityOrArgs, location] =
      Type.tupleToArray(frame);
    const functionName = Type.atomToString(functionTerm);

    const arity = Type.isInteger(arityOrArgs)
      ? Type.integerToNumber(arityOrArgs)
      : null;

    const generated = {
      app: "",
      appName: null,
      location: formatLocation(location),
    };

    if (functionName === "__MODULE__" && arity === 0) {
      return {
        ...generated,
        running: `${Interpreter.inspect(moduleTerm)} (module)`,
      };
    }

    if (functionName === "__MODULE__" && arity === 1) {
      return {...generated, running: "(module)"};
    }

    if (functionName === "__FILE__" && arity === 1) {
      return {...generated, running: "(file)"};
    }

    const appName = $.appOf(moduleTerm);
    const version = appName === null ? null : ERTS.appVersions[appName];

    let app = "";

    if (appName !== null) {
      app = version ? `(${appName} ${version}) ` : `(${appName}) `;
    }

    return {
      app,
      appName,
      location: formatLocation(location),
      running: formatMfa(moduleTerm, functionTerm, arityOrArgs),
    };
  }
}

const $ = Stacktrace;
