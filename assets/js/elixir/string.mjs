"use strict";

import Bitstring from "../bitstring.mjs";
import Elixir_String_Unicode from "./string/unicode.mjs";
import HologramInterpreterError from "../errors/interpreter_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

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

const Elixir_String = {
  // Hand-ported, not compiled: Elixir's version was 37 to 63 times slower when measured.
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
      let result = false;

      for (const pattern of Type.listItems(patternOrPatterns)) {
        // The server sizes each pattern element first, so a non-bitstring
        // fails in the byte_size BIF.
        if (!Type.isBitstring(pattern)) {
          Interpreter.raiseBifError("badarg", "erlang", "byte_size", [pattern]);
        }

        // The server searches with binary:match/2, so an invalid pattern
        // reports that identity with the whole pattern list.
        if (!Type.isBinary(pattern)) {
          Interpreter.raiseBifError("badarg", "binary", "match", [
            subject,
            patternOrPatterns,
          ]);
        }

        if (includes(subject, pattern)) {
          result = true;
        }
      }

      return Type.boolean(result);
    }

    if (Type.isCompiledPattern(patternOrPatterns)) {
      throw new HologramInterpreterError(
        "String.contains?/2 with compiled patterns is not yet implemented in Hologram",
      );
    }

    // The server searches with binary:match/2, so an invalid pattern
    // reports that identity.
    Interpreter.raiseBifError("badarg", "binary", "match", [
      subject,
      patternOrPatterns,
    ]);
  },

  // Hand-ported, not compiled: #2298 keeps the port for its fast path in the default mode, which
  // lowers valid UTF-8 with the browser.
  // Deps: [String.Unicode.downcase/3]
  "downcase/1": (string) => {
    const mode = Type.atom("default");

    if (!Type.isBinary(string)) {
      Interpreter.raiseFunctionClauseError("String", "downcase", 2, [
        string,
        mode,
      ]);
    }

    // TODO: in #2411, call the port of String.Unicode.downcase/3 for every string. The browser
    // lowers a capital sigma at the end of a word to a final one, and the server doesn't.
    if (Bitstring.isText(string)) {
      return Type.bitstring(Bitstring.toText(string).toLowerCase());
    }

    return Elixir_String_Unicode["downcase/3"](string, Type.list(), mode);
  },

  // Hand-ported, not compiled: Elixir's version was 13 to 42 times slower when measured.
  "replace/3": function (subject, pattern, replacement) {
    if (!Type.isBinary(subject)) {
      Interpreter.raiseFunctionClauseError("String", "replace", 4, [
        subject,
        pattern,
        replacement,
        Type.list(),
      ]);
    }

    if (!Type.isBinary(pattern) || Bitstring.isEmpty(pattern)) {
      throw new HologramInterpreterError(
        "using String.replace/3 pattern argument other than non-empty binary is not yet implemented in Hologram",
      );
    }

    if (!Type.isBinary(replacement)) {
      throw new HologramInterpreterError(
        "using String.replace/3 replacement argument other than binary is not yet implemented in Hologram",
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

  // Hand-ported, not compiled: Elixir's version was 3 to 44 times slower when measured, except on
  // 10,000 non-ASCII characters, where it was faster.
  "trim/1": function (string) {
    if (!Type.isBinary(string)) {
      Interpreter.raiseFunctionClauseError("String", "trim", 1, [string]);
    }

    if (Bitstring.isText(string)) {
      return Type.bitstring(Bitstring.toText(string).trim());
    }

    // A binary that isn't valid UTF-8 always has a byte run, which stops trimming at its end.
    const runs = Bitstring.toUtf8Runs(string);
    const lastIndex = runs.length - 1;

    if (typeof runs[0] === "string") {
      runs[0] = runs[0].trimStart();
    }

    if (typeof runs[lastIndex] === "string") {
      runs[lastIndex] = runs[lastIndex].trimEnd();
    }

    return Bitstring.fromUtf8Runs(runs);
  },

  // Hand-ported, not compiled: #2298 keeps the port for the default mode, like downcase/1. The port
  // of String.Unicode.upcase/3 has the fast path.
  // Deps: [String.Unicode.upcase/3]
  "upcase/1": (string) => {
    const mode = Type.atom("default");

    if (!Type.isBinary(string)) {
      Interpreter.raiseFunctionClauseError("String", "upcase", 2, [
        string,
        mode,
      ]);
    }

    return Elixir_String_Unicode["upcase/3"](string, Type.list(), mode);
  },
};

export default Elixir_String;
