"use strict";

import {Bitstring, Inspector, Interpreter, Type} from "./regex_deps.mjs";

// The characters a regex literal spells otherwise than a string literal does: it escapes the slash
// instead of the quote and the backslash, and has no short escape for the last three.
const LITERAL_ESCAPES = {
  '"': '"',
  "\\": "\\",
  "/": "\\/",
  "\b": "\\x08",
  "\x1B": "\\x1B",
  "\x7F": "\\x7F",
};

// eslint-disable-next-line no-control-regex -- the control characters are matched on purpose
const LITERAL_ESCAPE_REGEX = /(["\\/\x08\x1B\x7F])/;

// The modifiers of a regex literal by the option they stand for.
const MODIFIERS = {
  caseless: "i",
  export: "E",
  extended: "x",
  firstline: "f",
  multiline: "m",
  ungreedy: "U",
};

// Returns what the Inspect implementation of regexes gives. It's kept with the engine, not in the
// runtime, since every page that can hold a regex loads the engine.
// Based on Inspect.Regex.inspect/2
export function inspectImplResult(term, opts) {
  const regexOpts = Type.isMap(term)
    ? Type.mapGet(term, Type.atom("opts"))
    : undefined;

  if (
    regexOpts === undefined ||
    !Type.isList(regexOpts) ||
    !Type.isStruct(opts, "Inspect.Opts")
  ) {
    Interpreter.raiseFunctionClauseError("Inspect.Regex", "inspect", 2, [
      term,
      opts,
    ]);
  }

  const source = Interpreter.dotOperator(term, Type.atom("source"));
  const modifiers = literalModifiers(regexOpts);

  if (modifiers !== null) {
    const text = `~r/${literalText(source)}/${modifiers}`;

    return Inspector.colorDoc(Type.bitstring(text), "regex", opts);
  }

  return Inspector.concatDocs([
    Type.bitstring("Regex.compile!("),
    Inspector.toDocWithOpts(source, opts).doc,
    Type.bitstring(", "),
    Inspector.toDocWithOpts(regexOpts, opts).doc,
    Type.bitstring(")"),
  ]);
}

// Whether the term is {:newline, :anycrlf}.
function isAnyCrlf(term) {
  return (
    term !== undefined &&
    Type.isTupleOfSize(term, 2) &&
    isAtomNamed(Type.tupleGet(term, 0), "newline") &&
    isAtomNamed(Type.tupleGet(term, 1), "anycrlf")
  );
}

function isAtomNamed(term, name) {
  return (
    term !== undefined && Type.isAtom(term) && Type.atomToString(term) === name
  );
}

// Returns the modifiers of the regex literal with the given options, or null when no literal has them.
// Based on translate_options/2, which puts the last option first
function literalModifiers(regexOpts) {
  if (!Type.isProperList(regexOpts)) return null;

  const options = Type.listToArray(regexOpts);
  let modifiers = "";

  for (let i = 0; i < options.length; i++) {
    const [option, next] = options.slice(i, i + 2);
    let modifier;

    if (isAtomNamed(option, "dotall") && isAnyCrlf(next)) {
      modifier = "s";
      i++;
    } else if (isAtomNamed(option, "unicode") && isAtomNamed(next, "ucp")) {
      modifier = "u";
      i++;
    } else {
      modifier = Object.entries(MODIFIERS).find(([name]) =>
        isAtomNamed(option, name),
      )?.[1];
    }

    if (modifier === undefined) return null;

    modifiers = modifier + modifiers;
  }

  return modifiers;
}

// Based on normalize/2 and Code.Identifier.escape/4 with escape_map/1 of Inspect.Regex
function literalText(source) {
  if (!Type.isBinary(source)) {
    Interpreter.raiseFunctionClauseError("Inspect.Regex", "normalize", 2, [
      source,
      Type.bitstring(""),
    ]);
  }

  return Bitstring.toUtf8Runs(source)
    .map((run) =>
      typeof run === "string"
        ? textRunLiteral(run)
        : Array.from(
            run,
            (byte) => `\\x${byte.toString(16).toUpperCase()}`,
          ).join(""),
    )
    .join("");
}

function textRunLiteral(run) {
  return (
    run
      // An escaped slash or interpolation opener stands for itself, as it's escaped again below
      .replace(/\\(\\|\/|#\{)/g, (match, escaped) =>
        escaped === "\\" ? match : escaped,
      )
      .split(LITERAL_ESCAPE_REGEX)
      // The parts at the odd indexes are the characters it's split at
      .map((part, index) =>
        index % 2 === 1 ? LITERAL_ESCAPES[part] : Inspector.escapeText(part),
      )
      .join("")
  );
}
