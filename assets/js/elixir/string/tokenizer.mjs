"use strict";

import ERTS from "../../erts.mjs";
import IdentifierUnicode from "../../erts/unicode/identifier_unicode.mjs";
import Interpreter from "../../interpreter.mjs";
import Type from "../../type.mjs";

// Manual port of Elixir's String.Tokenizer, whose transpiled form encodes the Unicode tables of
// identifiers as one clause per range of characters and would cost the bundle ~39 KB gzipped. The
// port keeps the logic of lib/elixir/unicode/tokenizer.ex. It gets the characters an identifier can
// have and their scripts from IdentifierUnicode, which answers from data read from the server's
// tokenizer and from the browser, and it normalizes to NFC with the browser.

// Stands in for a term that can't be a character. Like such a term on the server, it's above
// U+007F and has no class.
const NOT_A_CHARACTER = Infinity;

// A script set is an array of script names, empty when no script is left, or null for every script.
const EVERY_SCRIPT = null;
const LATIN = ["Latin"];

// Built on the first use, so a page that never asks about a character from U+0080 up doesn't pay
// for it.
let identifierUnicode = null;

const unicode = () =>
  (identifierUnicode ??= new IdentifierUnicode(ERTS.unicodeLiterals));

const isAsciiDigit = (codePoint) => codePoint >= 48 && codePoint <= 57;
const isAsciiLower = (codePoint) => codePoint >= 97 && codePoint <= 122;
const isAsciiUpper = (codePoint) => codePoint >= 65 && codePoint <= 90;

const intersect = (scriptSet1, scriptSet2) => {
  if (scriptSet1 === EVERY_SCRIPT) return scriptSet2;
  if (scriptSet2 === EVERY_SCRIPT) return scriptSet1;

  return scriptSet1.filter((script) => scriptSet2.includes(script));
};

const isEmpty = (scriptSet) =>
  scriptSet !== EVERY_SCRIPT && scriptSet.length === 0;

// Returns the number the server compares the term as. The server compares ASCII characters, so it
// takes a float for one, but it matches the ones from U+0080 up, which only an integer can be.
const codePointOf = (term) => {
  if (Type.isInteger(term)) {
    return Type.integerToNumber(term);
  }

  if (Type.isFloat(term)) {
    const number = Type.floatToNumber(term);

    return number <= 127 ? number : NOT_A_CHARACTER;
  }

  return NOT_A_CHARACTER;
};

// Mirrors codepoint_to_scriptset/1. NFC can give a character no identifier can have, which goes with
// every script.
const scriptSetOf = (codePoint) => {
  if (isAsciiLower(codePoint) || isAsciiUpper(codePoint)) {
    return LATIN;
  }

  if (codePoint <= 127 || unicode().classOf(codePoint) === null) {
    return EVERY_SCRIPT;
  }

  return unicode().scripts(codePoint);
};

// Mirrors chunks_single?/1: underscore splits an identifier into chunks, each of which must be
// single-script on its own - how "fox_狐" stays valid while "fox狐" does not.
const chunksSingle = (codePoints) => {
  let chunkSet = EVERY_SCRIPT;

  for (const codePoint of codePoints) {
    if (codePoint === 95) {
      if (isEmpty(chunkSet)) {
        return false;
      }

      chunkSet = EVERY_SCRIPT;
    } else {
      chunkSet = intersect(scriptSetOf(codePoint), chunkSet);
    }
  }

  return !isEmpty(chunkSet);
};

// Mirrors [name | List.delete(list, name)]: the name lands at the front whether or not it was
// already carried.
const moveToFront = (list, name) => {
  const index = list.indexOf(name);
  if (index !== -1) list.splice(index, 1);
  list.unshift(name);
};

const errorTuple = (reason) => Type.tuple([Type.atom("error"), reason]);

// Returns the line about a character in the mixed-script error.
const scriptLine = (codePoint) => {
  // The server pads the number to 4 digits and writes asterisks for one that doesn't fit in them.
  const hex =
    codePoint > 0xffff
      ? "****"
      : codePoint.toString(16).toUpperCase().padStart(4, "0");

  const scriptSet = scriptSetOf(codePoint);
  const scripts = scriptSet === EVERY_SCRIPT ? "" : ` {${scriptSet.join(",")}}`;

  return `  \\u${hex} ${String.fromCodePoint(codePoint)}${scripts}\n`;
};

const mixedScriptError = (codePoints, acc) => {
  const suffix =
    "\n\nMixed-script identifiers are not supported for security reasons. " +
    `'${String.fromCodePoint(...codePoints)}' is made of the following scripts:\n\n` +
    codePoints.map(scriptLine).join("") +
    "\nCharacters in identifiers from different scripts must be separated by underscore (_).\n";

  return errorTuple(
    Type.tuple([
      Type.atom("mixed_script"),
      acc,
      Type.tuple([
        Type.charlist("invalid mixed-script identifier found: "),
        Type.charlist(suffix),
      ]),
    ]),
  );
};

// Mirrors continue/6, from the second term on. The state has:
//   - acc: the terms of the identifier so far, in order
//   - asciiLetters, scriptSet and special: the server's arguments of the same names
//   - length: how many terms were read
// It's updated in place. Returns the term that can't be in an identifier, or null when there is none.
const continueTokens = (terms, tail, state) => {
  const {acc, special} = state;

  while (state.length < terms.length) {
    let term = terms[state.length];
    const codePoint = codePointOf(term);

    // The server matches these three, so a float isn't one of them.
    if (Type.isInteger(term)) {
      if (codePoint === 33 || codePoint === 63) {
        // ! and ? close the identifier.
        acc.push(term);
        special.unshift("punctuation");
        ++state.length;

        return null;
      }

      if (codePoint === 64) {
        acc.push(term);
        moveToFront(special, "at");
        ++state.length;
        continue;
      }
    }

    if (isAsciiLower(codePoint) || isAsciiUpper(codePoint)) {
      state.scriptSet = intersect(state.scriptSet, LATIN);
    } else if (codePoint <= 127) {
      if (codePoint !== 95 && !isAsciiDigit(codePoint)) {
        return null;
      }
    } else {
      const normalized = unicode().normalize(codePoint);

      if (normalized !== codePoint) {
        term = Type.integer(normalized);
        moveToFront(special, "nfkc");
      } else if (unicode().classOf(codePoint) === null) {
        return term;
      }

      state.asciiLetters = false;

      state.scriptSet = intersect(
        state.scriptSet,
        unicode().scripts(normalized),
      );
    }

    acc.push(term);
    ++state.length;
  }

  // The server calls itself with the tail of an improper list, which no clause takes.
  if (tail !== null) {
    Interpreter.raiseFunctionClauseError(
      "String.Tokenizer",
      "continue",
      6,
      [
        tail,
        Type.list([...acc].reverse()),
        Type.integer(state.length),
        Type.boolean(state.asciiLetters),
        Type.integer(unicode().scriptMask(state.scriptSet)),
        Type.list(special.map((name) => Type.atom(name))),
      ],
      null,
      {function: "tokenize", arityOrArgs: 1},
    );
  }

  return null;
};

// Rebuilds what the server hands back unread: an improper subject yields an
// improper rest, down to the bare tail once every term before it is read.
const buildRest = (unread, tail) => {
  if (tail === null) {
    return Type.list(unread);
  }

  return unread.length === 0 ? tail : Type.improperList([...unread, tail]);
};

// Mirrors validate/2 for an identifier without an unexpected term.
const validate = (state, kind, rest) => {
  const {asciiLetters, length, scriptSet, special} = state;

  let acc = Type.list(state.acc);

  if (!asciiLetters) {
    // The server normalizes the list, which can't have floats, in validate/2, which tokenize/1
    // tail-calls.
    if (state.acc.some((term) => Type.isFloat(term))) {
      Interpreter.raiseBifError(
        "badarg",
        "unicode",
        "characters_to_nfc_list",
        [acc],
        "erl_stdlib_errors",
        null,
        {function: "validate", arityOrArgs: 2},
      );
    }

    const original = String.fromCodePoint(...state.acc.map(codePointOf));
    const normalized = original.normalize("NFC");
    const codePoints = Array.from(normalized, (char) => char.codePointAt(0));

    acc = Type.list(codePoints.map((codePoint) => Type.integer(codePoint)));

    if (normalized !== original) {
      moveToFront(special, "nfkc");
    }

    if (isEmpty(scriptSet) && !chunksSingle(codePoints)) {
      return mixedScriptError(codePoints, acc);
    }
  }

  return Type.tuple([
    Type.atom(kind),
    acc,
    rest,
    Type.integer(length),
    Type.boolean(asciiLetters),
    Type.list(special.map((name) => Type.atom(name))),
  ]);
};

const Elixir_String_Tokenizer = {
  "tokenize/1": (subject) => {
    if (!Type.isList(subject)) {
      Interpreter.raiseFunctionClauseError("String.Tokenizer", "tokenize", 1, [
        subject,
      ]);
    }

    // listToArray gives an improper list's tail as its last item.
    const improper = Type.isImproperList(subject);
    const items = Type.listToArray(subject);
    const terms = improper ? items.slice(0, -1) : items;
    const tail = improper ? items.at(-1) : null;

    if (terms.length === 0) {
      return errorTuple(Type.atom("empty"));
    }

    const head = codePointOf(terms[0]);

    const state = {
      acc: [terms[0]],
      asciiLetters: true,
      length: 1,
      scriptSet: LATIN,
      special: [],
    };

    let kind = "identifier";

    if (isAsciiUpper(head)) {
      kind = "alias";
    } else if (head === 95) {
      state.scriptSet = EVERY_SCRIPT;
    } else if (!isAsciiLower(head)) {
      const normalized = unicode().normalize(head);

      if (normalized !== head) {
        state.acc = [Type.integer(normalized)];
        state.special = ["nfkc"];
      } else {
        const characterClass = unicode().classOf(head);

        if (characterClass === "atom") {
          kind = "atom";
        } else if (characterClass !== "start") {
          return errorTuple(Type.atom("empty"));
        }
      }

      state.asciiLetters = false;
      state.scriptSet = unicode().scripts(normalized);
    }

    const unexpected = continueTokens(terms, tail, state);

    if (unexpected !== null) {
      return errorTuple(
        Type.tuple([
          Type.atom("unexpected_token"),
          Type.list([...state.acc, unexpected]),
        ]),
      );
    }

    return validate(state, kind, buildRest(terms.slice(state.length), tail));
  },
};

export default Elixir_String_Tokenizer;
