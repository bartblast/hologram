"use strict";

import Bitstring from "../bitstring.mjs";
import Erlang from "./erlang.mjs";
import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Erts_Debug = {
  // Returns the size of the term in the BEAM's 64-bit words, as a JS number. seen is an array of JS
  // Sets that collect the terms already counted, so that a term used many times counts once, or
  // null to count it each time. It starts with one empty Set.
  // Start _term_words/2
  "_term_words/2": (term, seen) => {
    // Remembers the term, or a part of one that the BEAM shares, and returns whether it was already
    // counted.
    // The BEAM also keeps a literal, like the [1, 2] of def l, do: [1, 2], as one term. So does code
    // compiled from bytecode, but Elixir code compiled from its IR builds the literal again on each
    // use, so each counts: {l(), l()} takes 11 words then, while the BEAM gives 7.
    const isSeen = (item) => {
      if (seen === null) {
        return false;
      }

      for (const set of seen) {
        if (set.has(item)) {
          return true;
        }
      }

      // V8 raises when a Set gets more than 2^24 items.
      if (seen[seen.length - 1].size === 2 ** 24) {
        seen.push(new Set());
      }

      seen[seen.length - 1].add(item);

      return false;
    };

    // A term of many list cells can hold one big integer in most of them, so the size of the last
    // one is kept.
    let lastBigInteger = null;
    let lastBigIntegerWords = 0;

    const bigIntegerWords = (integer) => {
      if (integer !== lastBigInteger) {
        lastBigInteger = integer;

        // The BEAM keeps an integer of up to 60 bits, sign included, in the word that holds it.
        if (BigInt.asIntN(60, integer) === integer) {
          lastBigIntegerWords = 0;
        } else {
          const magnitude = integer < 0n ? -integer : integer;

          lastBigIntegerWords =
            1 + Math.ceil(magnitude.toString(16).length / 16);
        }
      }

      return lastBigIntegerWords;
    };

    // Two integers built apart count once when looking for sharing, unlike on the BEAM, since JS
    // can't tell two equal bigints apart. They're remembered as text, since V8 hashes a bigint by
    // its low 64 bits only, which makes a Set of ones that share those bits slow. V8 hashes text
    // past 16,383 characters by its length, so thousands of integers that big are still slow. The
    // last one counted is compared first, which saves making the text again.
    const isBigIntegerSeen = (integer) =>
      integer === lastBigInteger || isSeen(integer.toString(16));

    // An explicit stack, since nested terms can be too deep for recursion.
    const stack = [term];
    let words = 0;

    // Not stack.push(...items), which overflows the call stack for a huge tuple.
    const pushAll = (items) => {
      for (const item of items) {
        stack.push(item);
      }
    };

    // Counts a term that isn't an integer or a non-empty list, and pushes the terms it holds onto
    // the stack.
    const visit = (current) => {
      if (seen !== null) {
        // Captures of the same function are one term on the BEAM, so they're told apart by what
        // they capture. A fun with no free variables is also one term there each time the same code
        // makes it, but the client makes a new one, so each counts.
        const identity =
          Type.isAnonymousFunction(current) && current.capturedModule !== null
            ? JSON.stringify([
                current.capturedModule,
                current.capturedFunction,
                current.arity,
              ])
            : current;

        if (isSeen(identity)) {
          return;
        }
      }

      switch (Type.typeOf(current)) {
        case "anonymous_function": {
          words += 2;

          // An interpreted fun keeps every variable in scope, so it can come out bigger than on the
          // BEAM, which counts only the ones the fun uses.
          if (current.capturedModule === null) {
            const {env} = Erlang["_fun_identity/1"](current);

            words += env.length;
            pushAll(env);
          }

          return;
        }

        case "bitstring": {
          const bitCount = Bitstring.calculateBitCount(current);

          // The BEAM keeps the bytes of a longer bitstring outside the process heap. It also does
          // so, unlike here, for a shorter one whose construction starts with a whole binary that
          // isn't a literal, like a <> "c", or that comes from a binary comprehension.
          words += bitCount <= 512 ? 2 + Math.ceil(bitCount / 64) : 8;

          return;
        }

        case "float":
          words += 2;
          return;

        case "map": {
          const size = Type.mapSize(current);

          if (size <= 32) {
            const keys = Type.mapKeys(current);

            words += 3 + size;
            pushAll(Type.mapValues(current));

            // The keys are in a tuple of their own, which maps made from one another can share. The
            // BEAM also shares it between maps built by the map expressions of one module with the
            // same literal keys, Elixir structs included, but the client counts it for each map.
            if (size > 0 && !isSeen(keys)) {
              words += 1 + size;
              pushAll(keys);
            }

            return;
          }

          // The number of nodes comes from the client's trie. The BEAM's can differ, since it
          // hashes the keys in another way.
          words += 1;

          let lastNode = null;

          Type.visitMapNodes(
            current,
            (node, slotCount) => {
              if (isSeen(node)) {
                return false;
              }

              lastNode = node;
              words += 1 + slotCount;

              return true;
            },
            (leaf, key, value) => {
              // Keys whose hashes are all equal come with their node as the leaf, so each counts.
              if (leaf === lastNode || !isSeen(leaf)) {
                words += 2;
                stack.push(key, value);
              }
            },
          );

          return;
        }

        case "native_record": {
          const values = Type.nativeRecordValues(current);

          // The record's definition is included.
          words += values.length === 0 ? 8 : 9 + 3 * values.length;

          if (seen === null) {
            pushAll(values);
          } else {
            // The BEAM doesn't look for terms shared with or inside a record's values.
            for (const value of values) {
              words += Erlang_Erts_Debug["_term_words/2"](value, null);
            }
          }

          return;
        }

        case "pid":
          if (!ERTS.nodeTable.isLocal(current.node, current.segments[2])) {
            words += 4;
          }

          return;

        case "port":
          if (!ERTS.nodeTable.isLocal(current.node, current.segments[1])) {
            words += 4;
          }

          return;

        case "reference":
          // An alias takes 4 words on the BEAM, but the client can't tell it from another
          // reference.
          words += ERTS.nodeTable.isLocal(current.node, current.creation)
            ? 3
            : 3 + Math.ceil((current.idWords.length + 1) / 2);

          return;

        case "tuple": {
          const arity = Type.tupleSize(current);

          if (arity > 0) {
            words += 1 + arity;
            pushAll(Type.tupleToArray(current));
          }
        }
      }
    };

    // These are kept out of the closures above and the loop below, which makes them cheaper to use
    // for each list cell.
    const EMPTY_LIST = Type.list();
    const looksForSharing = seen !== null;
    let cellCount = 0;

    // An integer that is a JS number has up to 54 bits, so it takes no words of its own.
    while (stack.length > 0) {
      let current = stack.pop();

      while (Type.isNonemptyList(current)) {
        if (looksForSharing && isSeen(current)) {
          // The rest of the list was counted with this cell, and an empty list takes no words.
          current = EMPTY_LIST;
          break;
        }

        ++cellCount;

        const head = Type.listHead(current);

        if (typeof head === "bigint") {
          if (!looksForSharing || !isBigIntegerSeen(head)) {
            words += bigIntegerWords(head);
          }
        } else if (typeof head !== "number" && !Type.isAtom(head)) {
          stack.push(head);
        }

        current = Type.listTail(current);
      }

      if (typeof current === "bigint") {
        if (!looksForSharing || !isBigIntegerSeen(current)) {
          words += bigIntegerWords(current);
        }
      } else if (typeof current !== "number") {
        visit(current);
      }
    }

    return words + 2 * cellCount;
  },
  // End _term_words/2
  // Deps: [:erlang._fun_identity/1]

  // Start flat_size/1
  "flat_size/1": (term) =>
    Type.integer(Erlang_Erts_Debug["_term_words/2"](term, null)),
  // End flat_size/1
  // Deps: [:erts_debug._term_words/2]

  // Start same/2
  "same/2": (left, right) => {
    // Whether the BEAM has only one copy of the term, as an immediate or a shared one, while the
    // client may build it twice.
    const hasSingleCopyOnBeam = (term) => {
      if (Type.isTuple(term)) {
        return Type.tupleSize(term) === 0;
      }

      if (Type.isPid(term)) {
        return ERTS.nodeTable.isLocal(term.node, term.segments[2]);
      }

      if (Type.isPort(term)) {
        return ERTS.nodeTable.isLocal(term.node, term.segments[1]);
      }

      return Type.isAnonymousFunction(term) && term.capturedModule !== null;
    };

    // Two integers past 60 bits built apart are the same here but not on the BEAM, since JS can't
    // tell two equal bigints apart. So are &my_fun/1 and &MyModule.my_fun/1 inside MyModule, since
    // compiled Elixir code builds the same capture for both. Two funs with no free variables made
    // by the same code are the same on the BEAM but not here, since the client makes a new one each
    // time. The same goes for two uses of one literal in Elixir code compiled from its IR, which
    // builds the literal again on each use.
    return Type.boolean(
      left === right ||
        (hasSingleCopyOnBeam(left) && Interpreter.isStrictlyEqual(left, right)),
    );
  },
  // End same/2
  // Deps: []

  // Start size/1
  "size/1": (term) =>
    Type.integer(Erlang_Erts_Debug["_term_words/2"](term, [new Set()])),
  // End size/1
  // Deps: [:erts_debug._term_words/2]

  // Returns the bitstring as it is, since Erlang code can't see where its bits sit in memory.
  // The BEAM raises with no error_info.
  // Start unaligned_bitstring/2
  "unaligned_bitstring/2": (bitstring, offset) => {
    if (
      !Type.isBitstring(bitstring) ||
      !Type.isInteger(offset) ||
      Type.integerToBigInt(offset) < 1n ||
      Type.integerToBigInt(offset) > 7n
    ) {
      Interpreter.raiseBifError(
        "badarg",
        "erts_debug",
        "unaligned_bitstring",
        [bitstring, offset],
        null,
      );
    }

    return bitstring;
  },
  // End unaligned_bitstring/2
  // Deps: []
};

export default Erlang_Erts_Debug;
