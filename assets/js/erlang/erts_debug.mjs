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
  // Returns the size of the term in the BEAM's 64-bit words, as a JS number. A term used many times
  // counts each time.
  // Start _term_words/1
  "_term_words/1": (term) => {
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
            // The keys are in a tuple of their own.
            words += 3 + size + (size === 0 ? 0 : 1 + size);
            pushAll(Type.mapKeys(current));
            pushAll(Type.mapValues(current));

            return;
          }

          // The number of nodes comes from the client's trie. The BEAM's can differ, since it
          // hashes the keys in another way.
          words += 1;

          Type.visitMapNodes(
            current,
            (_node, slotCount) => {
              words += 1 + slotCount;
              return true;
            },
            (_leaf, key, value) => {
              words += 2;
              stack.push(key, value);
            },
          );

          return;
        }

        case "native_record": {
          const values = Type.nativeRecordValues(current);

          // The record's definition is included.
          words += values.length === 0 ? 8 : 9 + 3 * values.length;
          pushAll(values);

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

    // An integer that is a JS number has up to 54 bits, so it takes no words of its own.
    while (stack.length > 0) {
      let current = stack.pop();

      while (Type.isNonemptyList(current)) {
        words += 2;

        const head = Type.listHead(current);

        if (typeof head === "bigint") {
          words += bigIntegerWords(head);
        } else if (typeof head !== "number" && !Type.isAtom(head)) {
          stack.push(head);
        }

        current = Type.listTail(current);
      }

      if (typeof current === "bigint") {
        words += bigIntegerWords(current);
      } else if (typeof current !== "number") {
        visit(current);
      }
    }

    return words;
  },
  // End _term_words/1
  // Deps: [:erlang._fun_identity/1]

  // Start flat_size/1
  "flat_size/1": (term) =>
    Type.integer(Erlang_Erts_Debug["_term_words/1"](term)),
  // End flat_size/1
  // Deps: [:erts_debug._term_words/1]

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
    // compiled Elixir code builds the same capture for both.
    return Type.boolean(
      left === right ||
        (hasSingleCopyOnBeam(left) && Interpreter.isStrictlyEqual(left, right)),
    );
  },
  // End same/2
  // Deps: []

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
