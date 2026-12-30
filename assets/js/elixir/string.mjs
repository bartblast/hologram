"use strict";

import Bitstring from "../bitstring.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// The characters Elixir's String.trim/1 removes. JavaScript's trim() has the same ones, except that
// it also removes U+FEFF and keeps U+0085. Each of them is a single UTF-16 code unit.
const WHITESPACE = new Set(
  "\t\n\v\f\r \u0085\u00a0\u1680" +
    "\u2000\u2001\u2002\u2003\u2004\u2005\u2006\u2007\u2008\u2009\u200a" +
    "\u2028\u2029\u202f\u205f\u3000",
);

// Whether the subject binary contains the pattern binary. Compares text when both are valid UTF-8,
// bytes otherwise.
function includes(subject, pattern) {
  if (Bitstring.isText(subject) && Bitstring.isText(pattern)) {
    return Bitstring.toText(subject).includes(Bitstring.toText(pattern));
  }

  if (Bitstring.isEmpty(pattern)) {
    return true;
  }

  return Bitstring.indexOfBytes(subject, pattern, 0) !== -1;
}

// Whether the subject binary contains any of the patterns, checked in the order the server's private
// String.list_contains?/4 checks them.
function listContains(subject, patterns) {
  const caller = {function: "list_contains?", arityOrArgs: 4};
  const items = [];
  let rest = patterns;

  for (; Type.isNonemptyList(rest); rest = Type.listTail(rest)) {
    const pattern = Type.listHead(rest);

    // The server sizes each pattern first, so a non-bitstring fails in the byte_size BIF.
    if (!Type.isBitstring(pattern)) {
      Interpreter.raiseBifError(
        "badarg",
        "erlang",
        "byte_size",
        [pattern],
        "erl_erts_errors",
        null,
        caller,
      );
    }

    // The server doesn't look at the patterns after an empty one.
    if (Bitstring.isEmpty(pattern)) {
      return true;
    }

    items.push(pattern);
  }

  const isProper = Type.isList(rest);

  // Sizing encodes text to bytes, so it's left to the calls whose result depends on it.
  if (isProper && items.every((item) => Type.isBinary(item))) {
    return items.some((item) => includes(subject, item));
  }

  // The server skips the patterns larger than the subject and collects the others in reverse order.
  const subjectSize = Bitstring.byteCount(subject);

  const kept = items
    .filter((item) => Bitstring.byteCount(item) <= subjectSize)
    .reverse();

  if (!isProper) {
    Interpreter.raiseFunctionClauseError("String", "list_contains?", 4, [
      subject,
      Type.integer(subjectSize),
      rest,
      Type.list(kept),
    ]);
  }

  // The server searches with binary:match/2, which takes only binaries.
  if (!kept.every((item) => Type.isBinary(item))) {
    raiseInvalidPatternError(subject, Type.list(kept), caller);
  }

  return kept.some((item) => includes(subject, item));
}

// Raises the error of :binary.match/2 for an invalid pattern, called by the given function of String.
function raiseInvalidPatternError(subject, pattern, caller) {
  Interpreter.raiseBifError(
    "badarg",
    "binary",
    "match",
    [subject, pattern],
    "erl_stdlib_errors",
    null,
    caller,
  );
}

// Replaces every non-overlapping occurrence of the non-empty pattern in the subject, left to right,
// comparing bytes. Used when one of the binaries isn't valid UTF-8.
function replaceBytes(subject, pattern, replacement) {
  let matchIndex = Bitstring.indexOfBytes(subject, pattern, 0);

  if (matchIndex === -1) {
    return subject;
  }

  const bytes = Bitstring.toBytes(subject);
  const patternLength = Bitstring.toBytes(pattern).length;
  const parts = [];
  let from = 0;

  while (matchIndex !== -1) {
    parts.push(Bitstring.fromBytes(bytes.subarray(from, matchIndex)));
    parts.push(replacement);
    from = matchIndex + patternLength;
    matchIndex = Bitstring.indexOfBytes(subject, pattern, from);
  }

  parts.push(Bitstring.fromBytes(bytes.subarray(from)));

  return Bitstring.concat(parts);
}

// Whether String.replace/3 with these args is one for the compiled String.replace/4: any but a
// non-empty binary pattern with a binary replacement.
function needsCompiledReplace(pattern, replacement) {
  return (
    !Type.isBinary(pattern) ||
    Bitstring.isEmpty(pattern) ||
    !Type.isBinary(replacement)
  );
}

// Removes the characters Elixir takes for whitespace from the end of the text.
function trimEnd(text) {
  let end = text.length;

  while (end > 0 && WHITESPACE.has(text[end - 1])) {
    end--;
  }

  return text.slice(0, end);
}

// Removes the characters Elixir takes for whitespace from the start of the text.
function trimStart(text) {
  let start = 0;

  while (start < text.length && WHITESPACE.has(text[start])) {
    start++;
  }

  return text.slice(start);
}

const Elixir_String = {
  // Hand-ported, not compiled: Elixir's version was 37 to 63 times slower when measured.
  // Deps: [:binary.match/2]
  "contains?/2": (subject, patternOrPatterns) => {
    if (!Type.isBinary(subject)) {
      Interpreter.raiseFunctionClauseError("String", "contains?", 2, [
        subject,
        patternOrPatterns,
      ]);
    }

    if (Type.isBinary(patternOrPatterns)) {
      return Type.boolean(includes(subject, patternOrPatterns));
    }

    if (Type.isList(patternOrPatterns)) {
      return Type.boolean(listContains(subject, patternOrPatterns));
    }

    if (Type.isCompiledPattern(patternOrPatterns)) {
      return Type.boolean(
        Type.isTuple(Erlang_Binary["match/2"](subject, patternOrPatterns)),
      );
    }

    // The server searches with binary:match/2, so an invalid pattern
    // reports that identity.
    raiseInvalidPatternError(subject, patternOrPatterns, {
      function: "contains?",
      arityOrArgs: 2,
    });
  },

  // A port can't pause, so a replacement function can't wait for a message here. Pausable code enters
  // Scheduler.replaceString instead, which lets it wait. In an action, the async version of the port
  // awaits a task.
  // Hand-ported, not compiled: Elixir's version was 13 to 42 times slower when measured.
  // Deps: [String.replace/4]
  "replace/3": function (subject, pattern, replacement) {
    if (!Type.isBinary(subject)) {
      Interpreter.raiseFunctionClauseError("String", "replace", 4, [
        subject,
        pattern,
        replacement,
        Type.list(),
      ]);
    }

    // The compiled function takes the other patterns and replacements, and raises for the wrong ones.
    // It's on the global, which this module's constant hides.
    if (needsCompiledReplace(pattern, replacement)) {
      Interpreter.markTailCall();

      return globalThis.Elixir_String["replace/4"](
        subject,
        pattern,
        replacement,
        Type.list(),
      );
    }

    if (
      Bitstring.isText(subject) &&
      Bitstring.isText(pattern) &&
      Bitstring.isText(replacement)
    ) {
      // A function replacement keeps $&, $$ and the like literal, as on the server.
      return Type.bitstring(
        Bitstring.toText(subject).replaceAll(Bitstring.toText(pattern), () =>
          Bitstring.toText(replacement),
        ),
      );
    }

    return replaceBytes(subject, pattern, replacement);
  },

  // What waiting code calls in place of replace/3, so a replacement function that waits is waited for.
  "replace@async/3": async function (subject, pattern, replacement) {
    if (
      !Type.isBinary(subject) ||
      !needsCompiledReplace(pattern, replacement)
    ) {
      return Elixir_String["replace/3"](subject, pattern, replacement);
    }

    Interpreter.markTailCall();

    return globalThis.Elixir_String["replace@async/4"](
      subject,
      pattern,
      replacement,
      Type.list(),
    );
  },

  // Hand-ported, not compiled: Elixir's version was 3 to 44 times slower when measured, except on
  // 10,000 non-ASCII characters, where it was faster.
  "trim/1": function (string) {
    if (!Type.isBinary(string)) {
      Interpreter.raiseFunctionClauseError("String", "trim", 1, [string]);
    }

    if (Bitstring.isText(string)) {
      return Type.bitstring(trimEnd(trimStart(Bitstring.toText(string))));
    }

    // A binary that isn't valid UTF-8 always has a byte run, which stops trimming at its end.
    const runs = Bitstring.toUtf8Runs(string);
    const lastIndex = runs.length - 1;

    if (typeof runs[0] === "string") {
      runs[0] = trimStart(runs[0]);
    }

    if (typeof runs[lastIndex] === "string") {
      runs[lastIndex] = trimEnd(runs[lastIndex]);
    }

    return Bitstring.fromUtf8Runs(runs);
  },
};

export default Elixir_String;
