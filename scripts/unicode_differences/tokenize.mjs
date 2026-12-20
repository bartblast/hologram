"use strict";

// Runs the client's String.Tokenizer in Node for every character from U+0080 up and prints what it
// gives as JSON: the sorted runs of neighbouring characters with equal texts, each as its first and
// last code point and the text.
//
// Usage:
//
//   node scripts/unicode_differences/tokenize.mjs <input>
//
// The input is a JS module whose default export is the object for ERTS.unicodeLiterals.
//
// A character's text has the results for two lists, separated by a space: the character alone, which
// shows what it can start, and the character after letters of two scripts and a digit, which shows
// whether it can stand inside an identifier and, from the mixed-script error, its scripts. Each
// result is written as parts separated by "|":
//   - the kind of the identifier, or the name of the error
//   - the returned code points relative to the character, when they aren't the ones of the list
//   - the special list of an identifier, or the part of the mixed-script error's last line about a
//     character that comes after the character
//
// The tokenizer test in test/elixir/hologram/compiler/unicode_differences_test.exs makes the same
// texts from the server's results.

import {resolve} from "node:path";
import {pathToFileURL} from "node:url";

import ERTS from "../../assets/js/erts.mjs";
import Elixir_String_Tokenizer from "../../assets/js/elixir/string/tokenizer.mjs";
import Type from "../../assets/js/type.mjs";

const FIRST_CODE_POINT = 0x80;
const MAX_CODE_POINT = 0x10ffff;

const SURROGATES_FIRST = 0xd800;
const SURROGATES_LAST = 0xdfff;

// a, Greek alpha and 1. The digit keeps NFC from composing the character with a letter.
const MIXED_SCRIPT_PREFIX = [0x61, 0x03b1, 0x31];

const {default: literals} = await import(
  pathToFileURL(resolve(process.argv[2]))
);

ERTS.unicodeLiterals = literals;

const runs = [];

for (
  let codePoint = FIRST_CODE_POINT;
  codePoint <= MAX_CODE_POINT;
  codePoint++
) {
  if (codePoint >= SURROGATES_FIRST && codePoint <= SURROGATES_LAST) {
    continue;
  }

  const text = characterText(codePoint);
  const run = runs.at(-1);

  if (run?.[1] === codePoint - 1 && run[2] === text) {
    run[1] = codePoint;
  } else {
    runs.push([codePoint, codePoint, text]);
  }
}

console.log(JSON.stringify(runs));

function characterText(codePoint) {
  const alone = resultText([codePoint], codePoint);
  const mixed = resultText([...MIXED_SCRIPT_PREFIX, codePoint], codePoint);

  return `${alone} ${mixed}`;
}

function codePointsOf(list) {
  return Type.listToArray(list).map((term) => Type.integerToNumber(term));
}

// Returns an empty text when the code points are the ones of the tokenized list.
function codePointsText(list, input, codePoint) {
  const codePoints = codePointsOf(list);

  return codePoints.join() === input.join()
    ? ""
    : codePoints.map((item) => `@${item - codePoint}`).join(",");
}

function resultText(input, codePoint) {
  const [kind, value, ...others] = Elixir_String_Tokenizer["tokenize/1"](
    Type.list(input.map((item) => Type.integer(item))),
  );

  if (Type.atomToString(kind) !== "error") {
    const special = Type.listToArray(others.at(-1)).map((name) =>
      Type.atomToString(name),
    );

    return [
      Type.atomToString(kind),
      codePointsText(value, input, codePoint),
      special.join(","),
    ].join("|");
  }

  if (Type.isAtom(value)) {
    return Type.atomToString(value);
  }

  const [name, list, message] = value;
  const scripts =
    Type.atomToString(name) === "mixed_script" ? scriptsText(message) : "";

  return [
    Type.atomToString(name),
    codePointsText(list, input, codePoint),
    scripts,
  ].join("|");
}

// A line about a character is "  \u", its hex number, a space, the character and its scripts.
function scriptsText(message) {
  const lines = String.fromCodePoint(...codePointsOf(message[1])).split("\n");

  const line = lines.findLast((line) => line.startsWith("  \\u"));
  const [, , , , ...scripts] = line.split(" ");

  return scripts.join(" ");
}
