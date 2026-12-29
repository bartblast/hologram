"use strict";

import Bitstring from "../bitstring.mjs";
import ERTS from "../erts.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// OTP writes the module in Erlang, so its functions are compiled from bytecode. Only gc/1 is written by hand, to save
// size: the compiled one brings the grouping rules and their character tables to every page.

const Erlang_Unicode_Util = {
  // Tells whether the first item of the character data isn't a valid character: a binary, or a term that can't be in
  // character data. Data without any items gives false. It can be nested deeper than JS recursion goes.
  // Start _starts_with_non_character/1
  "_starts_with_non_character/1": (chardata) => {
    const pendingTails = [];
    let term = chardata;

    for (;;) {
      if (Type.isNonemptyList(term)) {
        const tail = Type.listTail(term);

        if (!Type.isEmptyList(tail)) {
          pendingTails.push(tail);
        }

        term = Type.listHead(term);
      } else if (Type.isEmptyList(term) && pendingTails.length > 0) {
        term = pendingTails.pop();
      } else {
        return (
          !Type.isEmptyList(term) &&
          !(Type.isInteger(term) && term >= 0 && term <= 0x10ffff)
        );
      }
    }
  },
  // End _starts_with_non_character/1
  // Deps: []

  // Which characters join comes from the server (see GraphemeUnicode). What the rest looks like, like whether it stays
  // a binary, follows the newest patch releases of OTP 28 and 29.
  // Start gc/1
  "gc/1": (chardata) => {
    // The data as a list that starts with the first character, or null when only cp/1 can tell it.
    let characters = null;
    let codePoint;
    let rest;

    // No two Latin-1 characters join, except a CR and an LF, so the next one ends the grapheme without any lookups.
    if (Type.isBinary(chardata)) {
      const context = Bitstring.startMatch(chardata);
      codePoint = Bitstring.matchUtf8(context);

      if (codePoint !== null) {
        const restOffset = context.offset;

        if (codePoint < 256 && codePoint !== 13) {
          const next = Bitstring.matchUtf8(context);
          context.offset = restOffset;

          if (next !== null && next < 256) {
            return Type.cons(codePoint, Bitstring.matchTail(context));
          }
        }

        rest = Bitstring.matchTail(context);
        characters = Type.cons(codePoint, rest);
      }
    } else if (Type.isNonemptyList(chardata)) {
      codePoint = Type.listHead(chardata);
      rest = Type.listTail(chardata);

      if (
        Type.isInteger(codePoint) &&
        codePoint >= 0 &&
        codePoint <= 0x10ffff
      ) {
        if (codePoint < 256 && codePoint !== 13 && Type.isNonemptyList(rest)) {
          const next = Type.listHead(rest);

          if (Type.isInteger(next) && next >= 0 && next < 256) {
            return chardata;
          }
        }

        characters = chardata;
      }
    }

    // Compiled from bytecode, so it isn't in this file's module object.
    const cp = globalThis.Erlang_Unicode_Util["cp/1"];

    if (characters === null) {
      characters = cp(chardata);

      // No characters, or an error tuple for an invalid one.
      if (!Type.isNonemptyList(characters)) {
        return characters;
      }

      codePoint = Type.listHead(characters);
      rest = Type.listTail(characters);
    }

    if (Type.isEmptyList(rest)) {
      return characters;
    }

    if (codePoint === 13) {
      const next = cp(rest);

      return Type.isNonemptyList(next) && Type.listHead(next) === 10
        ? Type.cons(Type.list([13, 10]), Type.listTail(next))
        : characters;
    }

    // After a Latin-1 character the server flattens a nested rest, but not one that starts with a binary. It also
    // flattens one that starts with an integer that isn't a character. That one is left as it is here, which shows only
    // after a control character, since cp/1 raises for it after any other.
    if (
      codePoint < 256 &&
      Type.isNonemptyList(rest) &&
      !Type.isInteger(Type.listHead(rest)) &&
      !Erlang_Unicode_Util["_starts_with_non_character/1"](rest)
    ) {
      rest = cp(rest);
    }

    const cluster = [codePoint];
    let state = ERTS.graphemes.start(codePoint);

    // How many characters that join any next one, the ones with the state "p", the cluster starts with.
    let prependCount = 0;

    while (state !== "c") {
      const next = cp(rest);

      if (Type.isTuple(next)) {
        // The next character is invalid. The server puts the invalid part in a list after some clusters of more than
        // one character, and gives it as it is after the others.
        rest = Type.tupleGet(next, 1);

        if (cluster.length - prependCount > 1 && !"ijxy".includes(state)) {
          rest = Type.list([rest]);
        }

        break;
      }

      if (Type.isEmptyList(next)) {
        if (state === "p") {
          rest = next;
        }

        break;
      }

      const nextCodePoint = Type.listHead(next);
      const nextState = ERTS.graphemes.next(state, nextCodePoint);

      if (nextState === null) {
        break;
      }

      if (state === "p") {
        prependCount = cluster.length;
      }

      cluster.push(nextCodePoint);
      rest = Type.listTail(next);
      state = nextState;
    }

    return Type.cons(
      cluster.length === 1 ? codePoint : Type.list(cluster),
      rest,
    );
  },
  // End gc/1
  // Deps: [:unicode_util._starts_with_non_character/1, :unicode_util.cp/1]
};

export default Erlang_Unicode_Util;
