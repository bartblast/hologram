"use strict";

import Bitstring from "../../bitstring.mjs";
import Interpreter from "../../interpreter.mjs";
import Type from "../../type.mjs";

// Manual port of the parts of Elixir's String.Unicode that hold its Unicode tables, which would cost
// a page more than 11 KB compiled. The tables are the ones of Unicode 17 in every Elixir version Hologram
// supports. The port gets the same answers from the browser, and has the few characters browsers
// with Unicode 15 or 16 don't know. A browser with a newer Unicode than 17 also changes the case
// of the letters added since, which the server leaves as they are. That's accepted, because the list
// of characters Elixir doesn't know would cost every page about 1.1 KB.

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

// The uppercase letters added in Unicode 16 and 17 that have a lowercase one, as ranges: the first and
// the last code point, and what to add to get the lowercase letter.
const RECENT_UPPERCASE = [
  [0x1c89, 0x1c89, 1],
  [0xa7cb, 0xa7cb, 0x0264 - 0xa7cb],
  [0xa7cc, 0xa7cc, 1],
  [0xa7ce, 0xa7ce, 1],
  [0xa7d2, 0xa7d2, 1],
  [0xa7d4, 0xa7d4, 1],
  [0xa7da, 0xa7da, 1],
  [0xa7dc, 0xa7dc, 0x019b - 0xa7dc],
  [0x10d50, 0x10d65, 0x20],
  [0x16ea0, 0x16eb8, 0x1b],
];

const RECENT_LOWERCASE = RECENT_UPPERCASE.map(([first, last, offset]) => [
  first + offset,
  last + offset,
  -offset,
]);

const RECENT_UPPERCASE_REGEX = new RegExp(
  `[${rangesPattern(RECENT_UPPERCASE)}]`,
  "gu",
);
const RECENT_LOWERCASE_REGEX = new RegExp(
  `[${rangesPattern(RECENT_LOWERCASE)}]`,
  "gu",
);

// The characters that got Case_Ignorable and Cased after Unicode 15, as ranges. The two that lost them
// are in contextOf().
const RECENT_CASE_IGNORABLE = [
  [0x0897, 0x0897],
  [0x1acf, 0x1add],
  [0x1ae0, 0x1aeb],
  [0xa7f1, 0xa7f1],
  [0x10d4e, 0x10d4e],
  [0x10d69, 0x10d6d],
  [0x10d6f, 0x10d6f],
  [0x10ec5, 0x10ec5],
  [0x10efa, 0x10efc],
  [0x113bb, 0x113c0],
  [0x113ce, 0x113ce],
  [0x113d0, 0x113d0],
  [0x113d2, 0x113d2],
  [0x113e1, 0x113e2],
  [0x11b60, 0x11b60],
  [0x11b62, 0x11b64],
  [0x11b66, 0x11b66],
  [0x11dd9, 0x11dd9],
  [0x11f5a, 0x11f5a],
  [0x1611e, 0x16129],
  [0x1612d, 0x1612f],
  [0x16d40, 0x16d42],
  [0x16d6b, 0x16d6c],
  [0x16ff2, 0x16ff3],
  [0x1e5ee, 0x1e5ef],
  [0x1e6e3, 0x1e6e3],
  [0x1e6e6, 0x1e6e6],
  [0x1e6ee, 0x1e6ef],
  [0x1e6f5, 0x1e6f5],
  [0x1e6ff, 0x1e6ff],
];

const RECENT_CASED = [
  [0x1c89, 0x1c8a],
  [0xa7cb, 0xa7cf],
  [0xa7d2, 0xa7d2],
  [0xa7d4, 0xa7d4],
  [0xa7da, 0xa7dc],
  [0x10d50, 0x10d65],
  [0x10d70, 0x10d85],
  [0x16ea0, 0x16eb8],
  [0x16ebb, 0x16ed3],
];

const CASE_IGNORABLE_REGEX = new RegExp(
  `[\\p{Case_Ignorable}${rangesPattern(RECENT_CASE_IGNORABLE)}]`,
  "u",
);

const CASED_REGEX = new RegExp(
  `[\\p{Cased}${rangesPattern(RECENT_CASED)}]`,
  "u",
);

// Cased characters that aren't letters with a case, which Elixir older than 1.20.4 has as not cased.
const CASED_NON_LETTER_REGEX = /[\p{Lo}\p{N}\p{S}]/u;

function addRecentCase(text, ranges, regex) {
  return text.replace(regex, (char) => {
    const codePoint = char.codePointAt(0);

    const [_first, _last, offset] = ranges.find(
      ([first, last]) => codePoint >= first && codePoint <= last,
    );

    return String.fromCodePoint(codePoint + offset);
  });
}

// Maps the text parts of the binary with textFn and gives the binary the server builds by adding the
// result to the reversed iolist in acc.
function convert(string, acc, swallowPrefixes, textFn) {
  const result = Bitstring.isText(string)
    ? Type.bitstring(textFn(Bitstring.toText(string)))
    : Bitstring.fromUtf8Runs(
        Bitstring.toUtf8Runs(string, swallowPrefixes).map((run) =>
          typeof run === "string" ? textFn(run) : run,
        ),
      );

  if (Type.isEmptyList(acc)) {
    return result;
  }

  return Erlang["iolist_to_binary/1"](
    Type.list([...Type.listToArray(acc).reverse(), result]),
  );
}

function contextOf(char) {
  // U+0295 isn't cased since Unicode 17, and U+1171E isn't ignorable since Unicode 16.
  if (char === "\u0295" || char === "\u{1171e}") {
    return "other";
  }

  if (CASE_IGNORABLE_REGEX.test(char)) {
    return "ignorable";
  }

  return CASED_REGEX.test(char) ? "cased" : "other";
}

// The context of a character in Elixir older than 1.20.4.
function oldContextOf(char) {
  const context = contextOf(char);

  return char === "\u055f" ||
    (context === "cased" && CASED_NON_LETTER_REGEX.test(char))
    ? "other"
    : context;
}

export function downcaseText(text, mode) {
  let result = text;

  if (mode === "turkic") {
    result = result.replace(/\u0130|I\u0307?/g, (match) =>
      match === "I" ? "\u0131" : "i",
    );
  }

  // The browser would make every sigma at the end of a word a final one.
  result = result.replace(/\u03a3/g, (_match, index) =>
    mode === "greek" && isFinalSigma(result, index) ? "\u03c2" : "\u03c3",
  );

  return addRecentCase(
    result,
    RECENT_UPPERCASE,
    RECENT_UPPERCASE_REGEX,
  ).toLowerCase();
}

// Whether the capital sigma at the index ends a word, the way Elixir older than 1.20.4 tells it. Newer
// versions tell it in String.Unicode.downcase_greek/2,3 and never call downcase/3 with :greek.
function isFinalSigma(text, index) {
  let context = "ignorable";

  for (let i = index; i > 0 && context === "ignorable";) {
    const char = String.fromCodePoint(
      text.codePointAt(i - (i > 1 && isSurrogatePair(text, i - 2) ? 2 : 1)),
    );

    i -= char.length;
    context = isKeptWhole(char) ? oldContextOf(char.toLowerCase()) : "other";
  }

  if (context !== "cased") {
    return false;
  }

  for (let i = index + 1; i < text.length;) {
    const char = String.fromCodePoint(text.codePointAt(i));
    context = oldContextOf(char);

    if (context !== "ignorable") {
      return context !== "cased";
    }

    i += char.length;
  }

  return true;
}

// Whether Elixir older than 1.20.4 puts the lowercase character in the reversed iolist as one binary.
// It puts the others there byte by byte, ASCII letters but I included, and then doesn't see them when
// it looks for a cased letter before a sigma. The dotted capital I becomes two characters, which it
// doesn't see either.
function isKeptWhole(char) {
  if (char === "I") {
    return true;
  }

  if (char <= "\u007f" || char === "\u0130") {
    return false;
  }

  const prefix = Array.from(
    Bitstring.toBytes(Type.bitstring(char)).subarray(0, -1),
    (byte) => byte.toString(16),
  ).join("");

  return DOWNCASE_PREFIXES.has(prefix) || char.toLowerCase() !== char;
}

function isSurrogatePair(text, index) {
  return text.codePointAt(index) > 0xffff;
}

// The part of a regex character class that matches the ranges.
function rangesPattern(ranges) {
  return ranges
    .map(
      ([first, last]) => `\\u{${first.toString(16)}}-\\u{${last.toString(16)}}`,
    )
    .join("");
}

function upcaseText(text, mode) {
  const result = mode === "turkic" ? text.replaceAll("i", "\u0130") : text;

  return addRecentCase(
    result,
    RECENT_LOWERCASE,
    RECENT_LOWERCASE_REGEX,
  ).toUpperCase();
}

const Elixir_String_Unicode = {
  // Elixir has it since 1.20.4. That version alone has U+055F as not ignorable, so there a capital sigma
  // after a letter and that sign is downcased to a final sigma here with :greek, but not on the server.
  // That's accepted, because it's one sign in one patch release.
  "case_context/1": (codePoint) => {
    return Type.atom(contextOf(String.fromCodePoint(Number(codePoint))));
  },

  // Deps: [:erlang.iolist_to_binary/1]
  "downcase/3": (string, acc, mode) => {
    if (!Type.isBinary(string)) {
      Interpreter.raiseFunctionClauseError("String.Unicode", "downcase", 3, [
        string,
        acc,
        mode,
      ]);
    }

    return convert(string, acc, DOWNCASE_PREFIXES, (text) =>
      downcaseText(text, Type.isAtom(mode) ? Type.atomToString(mode) : null),
    );
  },

  // Deps: [:erlang.iolist_to_binary/1]
  "upcase/3": (string, acc, mode) => {
    if (!Type.isBinary(string)) {
      Interpreter.raiseFunctionClauseError("String.Unicode", "upcase", 3, [
        string,
        acc,
        mode,
      ]);
    }

    return convert(string, acc, UPCASE_PREFIXES, (text) =>
      upcaseText(text, Type.isAtom(mode) ? Type.atomToString(mode) : null),
    );
  },
};

export default Elixir_String_Unicode;
