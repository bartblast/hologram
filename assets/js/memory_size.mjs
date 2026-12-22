"use strict";

import Type from "./type.mjs";

// The costs are in bytes, measured in desktop Chrome, which compresses pointers to 4 bytes. Other
// browsers can differ, and Node takes about twice as much for most terms. A container's cost
// includes the slots for its items, so atoms (interned, so the atom table keeps them anyway) and
// integers in the safe range count as nothing themselves, though an integer that doesn't fit in
// signed 31 bits can take up to 12 bytes more than its slot.

const BIGINT_COST = 8;
const BIGINT_WORD_COST = 8;

const BITSTRING_COST = 36;
// The Uint8Array and its buffer object, without the buffer's bytes.
const BYTES_COST = 112;

const FLOAT_COST = 32;

const FUN_COST = 128;
const FUN_VALUE_COST = 4;

const IDENTIFIER_COST = 60;

const LIST_CELL_COST = 32;

// A flat map holds up to 32 keys, a bigger map is a hash trie (see PersistentMap).
const FLAT_MAP_MAX_SIZE = 32;
const FLAT_MAP_COST = 88;
const FLAT_MAP_ENTRY_COST = 8;

const NATIVE_RECORD_COST = 48;
const NATIVE_RECORD_FIELD_COST = 4;
// The definition's index by field name grows in steps, so this is the average.
const NATIVE_RECORD_DEFINITION_COST = 140;
const NATIVE_RECORD_DEFINITION_FIELD_COST = 18;

const REFERENCE_COST = 64;

const STRING_COST = 12;

const TUPLE_COST = 24;
const TUPLE_ITEM_COST = 4;

// Estimates the memory terms take in the browser. It's a rough number, for spotting growth or
// limiting a cache, and not the one the BEAM gives.
//
// Measuring must not grow the terms, so nothing here may call a function that fills a term's caches,
// like Bitstring.toBytes() or Bitstring.toText().
export default class MemorySize {
  // What a hash trie takes for each of its keys, without the key and the value themselves.
  static HASH_MAP_ENTRY_COST = 56;

  // Returns the number of bytes the terms in the given JS array take together. An object used many
  // times is counted once. Anything that isn't a term counts as 0.
  static estimate(roots) {
    // An explicit stack, since a list or nested terms can be too deep for recursion.
    const stack = [...roots];
    const visited = new Set();
    let size = 0;

    while (stack.length > 0) {
      const term = stack.pop();
      const type = Type.typeOf(term);

      if (type === undefined || type === "atom") {
        continue;
      }

      if (type === "integer") {
        size += $.#integerSize(term);
        continue;
      }

      if (!visited.has(term)) {
        visited.add(term);
        size += $.#visit(term, type, stack, visited);
      }
    }

    return size;
  }

  // Returns the number of bytes a JS string takes. A string holding a character past U+00FF takes 2
  // bytes per character, any other string 1.
  static stringSize(string) {
    const bytesPerChar = /[\u0100-\uffff]/.test(string) ? 2 : 1;

    return STRING_COST + Math.ceil((string.length * bytesPerChar) / 4) * 4;
  }

  static #bitstringSize(bitstring, visited) {
    let size = BITSTRING_COST;

    if (typeof bitstring.text === "string") {
      size += $.stringSize(bitstring.text);
    }

    if (bitstring.hex !== null) {
      size += $.stringSize(bitstring.hex);
    }

    if (bitstring.bytes !== null) {
      size += BYTES_COST;

      // A small view keeps its whole buffer alive, and many views can share one buffer.
      const buffer = bitstring.bytes.buffer;

      if (!visited.has(buffer)) {
        visited.add(buffer);
        size += buffer.byteLength;
      }
    }

    return size;
  }

  static #integerSize(integer) {
    if (typeof integer === "number") {
      return 0;
    }

    const magnitude = integer < 0n ? -integer : integer;
    const wordCount = Math.ceil(magnitude.toString(16).length / 16);

    return BIGINT_COST + wordCount * BIGINT_WORD_COST;
  }

  static #nativeRecordSize(record, visited) {
    const fieldCount = Type.nativeRecordValues(record).length;
    const definition = Type.nativeRecordDefinitionOf(record);

    let size = NATIVE_RECORD_COST + fieldCount * NATIVE_RECORD_FIELD_COST;

    // Records of one type share a definition, so it counts once.
    if (!visited.has(definition)) {
      visited.add(definition);

      size +=
        NATIVE_RECORD_DEFINITION_COST +
        fieldCount * NATIVE_RECORD_DEFINITION_FIELD_COST;
    }

    return size;
  }

  // Not stack.push(...items), which overflows the call stack for a huge array.
  static #pushAll(stack, items) {
    for (const item of items) {
      stack.push(item);
    }
  }

  // Returns the term's own cost and pushes the terms it holds onto the stack.
  static #visit(term, type, stack, visited) {
    switch (type) {
      case "anonymous_function": {
        // The browser keeps every variable in scope alive, not only the ones the fun uses.
        const vars = Object.values(term.context.vars);
        const env = term.env ?? [];

        $.#pushAll(stack, vars);
        $.#pushAll(stack, env);

        // Null, or a term when the fun was made where a stacktrace was in scope.
        stack.push(term.context.stacktrace);

        return FUN_COST + (vars.length + env.length) * FUN_VALUE_COST;
      }

      case "bitstring":
        return $.#bitstringSize(term, visited);

      case "float":
        return FLOAT_COST;

      case "list":
        if (Type.isEmptyList(term)) {
          return 0;
        }

        // The head goes last, so it's popped first and the stack stays short along the list.
        stack.push(Type.listTail(term), Type.listHead(term));

        return LIST_CELL_COST;

      case "map": {
        const entryCount = Type.mapSize(term);

        $.#pushAll(stack, Type.mapKeys(term));
        $.#pushAll(stack, Type.mapValues(term));

        return entryCount <= FLAT_MAP_MAX_SIZE
          ? FLAT_MAP_COST + entryCount * FLAT_MAP_ENTRY_COST
          : entryCount * $.HASH_MAP_ENTRY_COST;
      }

      case "native_record":
        $.#pushAll(stack, Type.nativeRecordValues(term));

        return $.#nativeRecordSize(term, visited);

      case "pid":
      case "port":
        return IDENTIFIER_COST;

      case "reference":
        return REFERENCE_COST;

      case "tuple":
        $.#pushAll(stack, Type.tupleToArray(term));

        return TUPLE_COST + Type.tupleSize(term) * TUPLE_ITEM_COST;
    }
  }
}

const $ = MemorySize;
