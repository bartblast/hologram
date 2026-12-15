"use strict";

import Bitstring from "../bitstring.mjs";
import HologramInterpreterError from "../errors/interpreter_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// UTF-8 prefixes (as lowercase hex) shared by two or more characters in Elixir's
// String.Unicode casing tables. At a byte that starts no valid UTF-8 sequence, the server
// passes such a prefix and the byte after it through unchanged. Regenerate the downcase set
// with (upcase: String.upcase and "a"):
// elixir -e 'IO.inspect(for(cp <- Enum.concat(0..0xD7FF, 0xE000..0x10FFFF), b = <<cp::utf8>>, n <- 1..3//1, n < byte_size(b), p = binary_part(b, 0, n), String.downcase(p <> "A") == p <> "A", uniq: true, do: Base.encode16(p, case: :lower)) |> Enum.sort(), limit: :infinity)'
const DOWNCASE_PREFIXES = new Set([
  "c3",
  "c4",
  "c5",
  "c6",
  "c7",
  "c8",
  "c9",
  "cd",
  "ce",
  "cf",
  "d0",
  "d1",
  "d2",
  "d3",
  "d4",
  "d5",
  "e182",
  "e183",
  "e18e",
  "e18f",
  "e1b2",
  "e1b8",
  "e1b9",
  "e1ba",
  "e1bb",
  "e1bc",
  "e1bd",
  "e1be",
  "e1bf",
  "e284",
  "e285",
  "e292",
  "e293",
  "e2b0",
  "e2b1",
  "e2b2",
  "e2b3",
  "ea99",
  "ea9a",
  "ea9c",
  "ea9d",
  "ea9e",
  "ea9f",
  "efbc",
  "f09090",
  "f09092",
  "f09093",
  "f09095",
  "f09096",
  "f090b2",
  "f090b5",
  "f091a2",
  "f096b9",
  "f096ba",
  "f09ea4",
]);

const UPCASE_PREFIXES = new Set([
  "c3",
  "c4",
  "c5",
  "c6",
  "c7",
  "c8",
  "c9",
  "ca",
  "cd",
  "ce",
  "cf",
  "d0",
  "d1",
  "d2",
  "d3",
  "d4",
  "d5",
  "d6",
  "e183",
  "e18f",
  "e1b2",
  "e1b5",
  "e1b8",
  "e1b9",
  "e1ba",
  "e1bb",
  "e1bc",
  "e1bd",
  "e1be",
  "e1bf",
  "e285",
  "e293",
  "e2b0",
  "e2b1",
  "e2b2",
  "e2b3",
  "e2b4",
  "ea99",
  "ea9a",
  "ea9c",
  "ea9d",
  "ea9e",
  "ea9f",
  "eaad",
  "eaae",
  "efac",
  "efbd",
  "f09090",
  "f09091",
  "f09093",
  "f09096",
  "f090b3",
  "f090b5",
  "f090b6",
  "f091a3",
  "f096b9",
  "f096ba",
  "f096bb",
  "f09ea4",
  "f09ea5",
]);

// The modes String.downcase/2 and String.upcase/2 accept.
const CASE_MODES = new Set(["default", "ascii", "greek", "turkic"]);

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

  // Deps: [String.downcase/2]
  "downcase/1": (string) => {
    return Elixir_String["downcase/2"](string, Type.atom("default"));
  },

  // TODO: support mode param (see: https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/String/toLocaleLowerCase)
  "downcase/2": function (string, mode) {
    if (
      !Type.isBinary(string) ||
      !Type.isAtom(mode) ||
      !CASE_MODES.has(Type.atomToString(mode))
    ) {
      Interpreter.raiseFunctionClauseError("String", "downcase", 2, [
        string,
        mode,
      ]);
    }

    const modeValue = Type.atomToString(mode);

    if (modeValue !== "default") {
      throw new HologramInterpreterError(
        "String.downcase/2 modes other than :default are not yet implemented in Hologram",
      );
    }

    if (Bitstring.isText(string)) {
      return Type.bitstring(Bitstring.toText(string).toLowerCase());
    }

    const runs = Bitstring.toUtf8Runs(string, DOWNCASE_PREFIXES);

    return Bitstring.fromUtf8Runs(
      runs.map((run) => (typeof run === "string" ? run.toLowerCase() : run)),
    );
  },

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

  // Deps: [String.upcase/2]
  "upcase/1": (string) => {
    return Elixir_String["upcase/2"](string, Type.atom("default"));
  },

  // TODO: support mode param (see: https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/String/toLocaleUpperCase)
  "upcase/2": function (string, mode) {
    if (
      !Type.isBinary(string) ||
      !Type.isAtom(mode) ||
      !CASE_MODES.has(Type.atomToString(mode))
    ) {
      Interpreter.raiseFunctionClauseError("String", "upcase", 2, [
        string,
        mode,
      ]);
    }

    const modeValue = Type.atomToString(mode);

    if (modeValue !== "default") {
      throw new HologramInterpreterError(
        "String.upcase/2 modes other than :default are not yet implemented in Hologram",
      );
    }

    if (Bitstring.isText(string)) {
      return Type.bitstring(Bitstring.toText(string).toUpperCase());
    }

    const runs = Bitstring.toUtf8Runs(string, UPCASE_PREFIXES);

    return Bitstring.fromUtf8Runs(
      runs.map((run) => (typeof run === "string" ? run.toUpperCase() : run)),
    );
  },
};

export default Elixir_String;
