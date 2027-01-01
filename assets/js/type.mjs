"use strict";

import Bitstring from "./bitstring.mjs";
import DeepWalk, {MAX_DEPTH} from "./deep_walk.mjs";
import ERTS from "./erts.mjs";
import HologramInterpreterError from "./errors/interpreter_error.mjs";
import Interpreter from "./interpreter.mjs";

// The import cycle type -> persistent_map -> key_order/key_hash -> type is safe because no
// top-level code in persistent_map/ calls Type. Keep it that way: no module this file imports,
// directly or not, may call Type.map() while loading.
import KeyHash from "./persistent_map/key_hash.mjs";
import PersistentMap from "./persistent_map/persistent_map.mjs";

const TERM_TYPES = new Set([
  "anonymous_function",
  "atom",
  "bitstring",
  "float",
  "integer",
  "list",
  "map",
  "native_record",
  "pid",
  "port",
  "reference",
  "tuple",
]);

const MIN_SAFE_BIGINT = BigInt(Number.MIN_SAFE_INTEGER);
const MAX_SAFE_BIGINT = BigInt(Number.MAX_SAFE_INTEGER);

// The BEAM's integers are below 2^MAX_INTEGER_BITS in magnitude (65,535 words of 64 bits).
const MAX_INTEGER_BITS = 4_194_240;

// 2^MAX_INTEGER_BITS and its negation, the closest integers past the limit. They take 512 KB each,
// so Type.isPastIntegerLimit() builds them on the first integer that needs them.
let positiveIntegerLimit = null;
let negativeIntegerLimit = null;

// A float term. It keeps a type field, like ListCell, so Type.typeOf reads every term's type
// the same way, and a value field, the JS number (negative zero keeps its sign).
class Float {
  constructor(value) {
    this.type = "float";
    this.value = value;
  }
}

// A list cell. A non-empty list is a chain of cells: cellTail is the next cell, EMPTY_LIST, or
// for an improper list any non-list term (its last tail). itemCount is what listLength returns
// (the heads, plus 1 for an improper tail) and isProper tells whether the chain ends in
// EMPTY_LIST. Both are cached so listLength, isProperList and isImproperList stay O(1).
class ListCell {
  constructor(cellHead, cellTail, itemCount, isProper) {
    this.type = "list";
    this.cellHead = cellHead;
    this.cellTail = cellTail;
    this.itemCount = itemCount;
    this.isProper = isProper;
  }
}

// The only empty list. Not frozen, so every list keeps one object shape.
const EMPTY_LIST = new ListCell(null, null, 0, true);

// Every atom term, by name. Type.atom() hands out the stored atom for a name it has seen, so two
// atoms are equal exactly when they are the same object. The table never shrinks, like the BEAM's
// atom table. The define functions of the interpreter put each function's name in it, exported or
// not, as loading a module does on the BEAM.
const ATOMS = new Map();

// A single-pass iterator over a list's items: each head, then an improper list's tail last.
class ListItemsIterator {
  constructor(list) {
    this.current = list;
  }

  next() {
    const current = this.current;

    if (current === null) {
      return {value: undefined, done: true};
    }

    if (!Type.isList(current)) {
      this.current = null;
      return {value: current, done: false};
    }

    if (current.itemCount === 0) {
      this.current = null;
      return {value: undefined, done: true};
    }

    this.current = current.cellTail;
    return {value: current.cellHead, done: false};
  }

  [Symbol.iterator]() {
    return this;
  }
}

export default class Type {
  // Called with the name of each atom that atom() adds to the table. Null in an app without web workers.
  // See SharedState.
  static newAtomHook = null;

  static actionStruct(data = {}) {
    let {name, params, target, delay} = data;

    if (typeof name === "undefined") {
      name = Type.nil();
    }

    if (typeof params === "undefined") {
      params = Type.map();
    }

    if (typeof target === "undefined") {
      target = Type.nil();
    }

    if (typeof delay === "undefined") {
      delay = Type.integer(0);
    }

    return Type.struct("Hologram.Component.Action", [
      [Type.atom("name"), name],
      [Type.atom("params"), params],
      [Type.atom("target"), target],
      [Type.atom("delay"), delay],
    ]);
  }

  static alias(aliasStr) {
    return Type.atom(`Elixir.${aliasStr}`);
  }

  // Returns the one atom term for the given name. It's frozen, since every holder shares it.
  static atom(value) {
    let atom = ATOMS.get(value);

    if (atom === undefined) {
      atom = Object.freeze({type: "atom", value: value});
      ATOMS.set(value, atom);
      Type.newAtomHook?.(value);
    }

    return atom;
  }

  // The number of atoms in the table.
  static atomCount() {
    return ATOMS.size;
  }

  // Returns the atom's text, or null for any other term.
  static atomText(term) {
    return Type.isAtom(term) ? Type.atomToString(term) : null;
  }

  // Returns the atom's text, e.g. "Elixir.MyModule" for an alias.
  static atomToString(atom) {
    return atom.value;
  }

  // A string is text unless an encoding says otherwise, the default Buffer.from() has as well.
  // "hex" reads it as the hex digits of the bytes - how a binary that is not valid UTF-8 arrives,
  // since the client reads a string literal back through UTF-8 and such bytes have no spelling
  // there.
  static bitstring(arg, encoding = "utf8") {
    if (typeof arg === "string") {
      return encoding === "hex"
        ? Bitstring.fromHex(arg)
        : Bitstring.fromText(arg);
    }

    if (arg.length > 0 && typeof arg[0] === "object") {
      return Bitstring.fromSegments(arg);
    }

    return Bitstring.fromBits(arg);
  }

  static bitstringPattern(segments) {
    return {type: "bitstring_pattern", segments: segments};
  }

  static bitstringSegment(value, modifiers = {}) {
    const type = Type.#getOption(modifiers, "type");
    const size = Type.#getOption(modifiers, "size");
    const unit = Type.#getOption(modifiers, "unit");
    const signedness = Type.#getOption(modifiers, "signedness");
    const endianness = Type.#getOption(modifiers, "endianness");

    return {value, type, size, unit, signedness, endianness};
  }

  static boolean(value) {
    if (value === true) return TRUE_ATOM;
    if (value === false) return FALSE_ATOM;

    return Type.atom(value.toString());
  }

  // IMPORTANT!
  // JsCode.struct_type_key/1 in lib/hologram/compiler/js_code.ex is its twin, for the keys of
  // ERTS.structFields. Always update both together.
  //
  // Returns the module's name as a function capture keeps it: without the "Elixir." prefix, or with a
  // leading colon for an Erlang module.
  static capturedModuleName(module) {
    const name = Type.atomToString(module);

    // A name like Elixir.:foo keeps its full spelling, since :foo would mean the atom :foo.
    return name.startsWith("Elixir.") && !name.startsWith("Elixir.:")
      ? name.slice(7)
      : `:${name}`;
  }

  static charlist(string) {
    return Type.list(
      Array.from(string, (char) => Type.integer(char.codePointAt(0))),
    );
  }

  // Returns a distinct map term with the same entries.
  static cloneMap(map) {
    return {type: "map", data: map.data};
  }

  static commandStruct(data = {}) {
    let {name, params, target} = data;

    if (typeof name === "undefined") {
      name = Type.nil();
    }

    if (typeof params === "undefined") {
      params = Type.map();
    }

    if (typeof target === "undefined") {
      target = Type.nil();
    }

    return Type.struct("Hologram.Component.Command", [
      [Type.atom("name"), name],
      [Type.atom("params"), params],
      [Type.atom("target"), target],
    ]);
  }

  // A fun made by bytecode-compiled code (the BEAM's make_fun3). module is the module atom, name
  // the name of the function the fun runs (the lambda), arity the fun's arity, index and oldUniq
  // the BEAM's identity of the fun within its module, env the captured values and lambda the JS
  // function, called with the fun's args followed by env. env is never mutated. newUniq is the MD5
  // of the module version the lambda is of, as a binary term (see
  // Interpreter.defineCompiledLambda()), or null when it isn't known (a fun built by hand). oldIndex
  // is the old index a decoded fun was encoded with, which fun_info reports as its index, and null
  // on any other fun, whose index serves as both. asyncLambda is the lambda's waiting copy, called
  // the same way by waiting code, or null when the fun was made outside waiting code or its function
  // has no waiting copy.
  // The context is built directly, since Interpreter.buildContext() turns any module into an
  // Elixir alias.
  static compiledFunction(
    module,
    name,
    arity,
    index,
    oldUniq,
    env,
    lambda,
    newUniq = null,
    oldIndex = null,
    asyncLambda = null,
  ) {
    return {
      type: "anonymous_function",
      arity: arity,
      capturedFunction: null,
      capturedModule: null,
      context: {module: module, vars: {}},
      name: name,
      asyncLambda: asyncLambda,
      env: env,
      index: index,
      lambda: lambda,
      newUniq: newUniq,
      oldIndex: oldIndex,
      oldUniq: oldUniq,
    };
  }

  // A fun made of a lambda Interpreter.defineCompiledLambda() registered, given as the entry it
  // returned. The lambda takes the fun's args followed by env, so the env values make up the rest of
  // its arity. See compiledFunction() for env and asyncLambda.
  static compiledFunctionOf(definition, env, asyncLambda = null) {
    return Type.compiledFunction(
      definition.module,
      definition.name,
      definition.totalArity - env.length,
      definition.index,
      definition.oldUniq,
      env,
      definition.lambda,
      definition.newUniq,
      null,
      asyncLambda,
    );
  }

  static componentMetadataStruct(data = {}) {
    let {unready} = data;

    if (typeof unready === "undefined") {
      unready = Type.map();
    }

    return Type.struct("Hologram.Component.Metadata", [
      [Type.atom("unready"), unready],
    ]);
  }

  static componentStruct(data = {}) {
    let {
      derived,
      emittedContext,
      meta,
      nextAction,
      nextCommand,
      nextPage,
      props,
      state,
    } = data;

    if (typeof derived === "undefined") {
      derived = Type.map();
    }

    if (typeof emittedContext === "undefined") {
      emittedContext = Type.map();
    }

    if (typeof meta === "undefined") {
      meta = Type.componentMetadataStruct();
    }

    if (typeof nextAction === "undefined") {
      nextAction = Type.nil();
    }

    if (typeof nextCommand === "undefined") {
      nextCommand = Type.nil();
    }

    if (typeof nextPage === "undefined") {
      nextPage = Type.nil();
    }

    if (typeof props === "undefined") {
      props = Type.map();
    }

    if (typeof state === "undefined") {
      state = Type.map();
    }

    return Type.struct("Hologram.Component", [
      [Type.atom("derived"), derived],
      [Type.atom("emitted_context"), emittedContext],
      [Type.atom("next_action"), nextAction],
      [Type.atom("next_command"), nextCommand],
      [Type.atom("next_page"), nextPage],
      [Type.atom("props"), props],
      [Type.atom("state"), state],
      [Type.atom("__meta__"), meta],
    ]);
  }

  // Returns the list [head | tail]. A list tail gets the head in front, so [1 | [2 | 3]] is
  // [1, 2 | 3]; any other tail makes the improper list [head | tail].
  // The new list shares the tail, so it's O(1).
  static cons(head, tail) {
    if (Type.isList(tail)) {
      return new ListCell(head, tail, tail.itemCount + 1, tail.isProper);
    }

    return new ListCell(head, tail, 2, false);
  }

  static consPattern(head, tail) {
    return {type: "cons_pattern", head: head, tail: tail};
  }

  // Returns an empty map term to put the given number of pairs in, one mapPut at a time. All of the
  // pairs must have different keys (see PersistentMap.emptyFor).
  static emptyMapFor(pairCount) {
    return {type: "map", data: PersistentMap.emptyFor(pairCount)};
  }

  // The string a term keys by where the BEAM hashes its keys whatever their number, as
  // :persistent_term does. It's the encoded map key with the term's hash, which tells apart two equal
  // references with different numbers of ID words (see KeyHash.#feedReference).
  static encodeHashedKey(term) {
    return `${Type.encodeMapKey(term)}#${KeyHash.hash(term)}`;
  }

  // The string a term keys by in JS objects, Maps and Sets: two terms get the same string exactly
  // when they are the same key of a small map on the BEAM. A big map can tell two such keys apart
  // (see KeyHash.#feedReference).
  static encodeMapKey(term) {
    return DeepWalk.fold(term, Type._encodeMapKeyStep);
  }

  static errorStruct(aliasStr, message) {
    const data = [
      [Type.atom("__exception__"), Type.boolean(true)],
      [Type.atom("message"), Type.bitstring(message)],
    ];

    return Type.struct(aliasStr, data);
  }

  // Returns the atom with the given name, or null when the table has none. Unlike atom(), it never
  // makes one.
  static existingAtom(name) {
    return ATOMS.get(name) ?? null;
  }

  // Returns the items of a deep list in order, or null when any list in it is improper. Walks
  // nested lists with an explicit stack, so deep nesting can't overflow the call stack.
  static flattenedListToArray(list) {
    if (!Type.isProperList(list)) {
      return null;
    }

    const items = [];
    const stack = [Type.listItems(list)];

    while (stack.length > 0) {
      const {value: item, done} = stack[stack.length - 1].next();

      if (done) {
        stack.pop();
      } else if (Type.isList(item)) {
        if (!Type.isProperList(item)) {
          return null;
        }

        stack.push(Type.listItems(item));
      } else {
        items.push(item);
      }
    }

    return items;
  }

  static float(value) {
    return new Float(value);
  }

  // Returns the float as a JS number.
  static floatToNumber(float) {
    return float.value;
  }

  // A capture of a named function. A call runs the function itself, or its waiting version in
  // waiting code (see Interpreter.asyncCallAnonymousFunction()), so the capture has no body. When
  // the context has a module, the capture can call that module's private functions.
  static functionCapture(capturedModule, capturedFunction, arity, context) {
    return {
      type: "anonymous_function",
      arity: arity,
      capturedFunction: capturedFunction,
      capturedModule: capturedModule,
      context: Interpreter.buildContext({module: context.module, vars: {}}),
      // A capture is named by what it captures, so it needs no fun name.
      name: null,
      env: null,
      index: null,
      lambda: null,
      newUniq: null,
      oldIndex: null,
      oldUniq: null,
    };
  }

  // Calls the function without telling newAtomHook of the atoms it adds, and returns its result. For atoms
  // that the other threads get in another way. When the function raises, the hook is told of the atoms
  // after all, since the other threads may not get them: a script that raises isn't loaded in the web
  // workers. The function must not be async.
  static ignoringNewAtoms(fun) {
    const hook = Type.newAtomHook;

    if (hook === null) {
      return fun();
    }

    const names = [];
    Type.newAtomHook = (name) => names.push(name);

    try {
      return fun();
    } catch (error) {
      names.forEach((name) => hook(name));
      throw error;
    } finally {
      Type.newAtomHook = hook;
    }
  }

  static improperList(data) {
    if (data.length < 2) {
      throw new HologramInterpreterError(
        "improper list must have at least 2 items, received " + data.length,
      );
    }

    // A list as the last item is the rest of the list, as on the BEAM: [1 | [2]] is [1, 2].
    let result = data[data.length - 1];

    for (let i = data.length - 2; i >= 0; --i) {
      result = Type.cons(data[i], result);
    }

    return result;
  }

  // An integer term is a JS number inside the safe integer range (never -0) and a BigInt
  // outside it, so two equal integers are ===. Takes a number, a BigInt or a numeric string.
  static integer(value) {
    if (typeof value === "number" && Number.isSafeInteger(value)) {
      return value + 0;
    }

    if (typeof value !== "bigint") {
      value = BigInt(value);
    }

    return Type.#integerFromBigInt(value);
  }

  // The integer arithmetic helpers below take integer terms (callers check Type.isInteger first)
  // and return an integer term. Two numbers stay on number arithmetic while the result is a safe
  // integer: if the true result is safe, the number operation computes it exactly, and if it isn't,
  // the rounded result is at least 2^53 in magnitude and fails the check, so BigInt redoes it.
  // integerAdd, integerBand, integerBnot, integerBsl, integerBsr, integerBxor, integerMultiply and
  // integerSubtract return null when the result is past the BEAM's integer size limit, and the
  // caller raises system_limit.

  static integerAbs(integer) {
    if (typeof integer === "number") {
      return Math.abs(integer);
    }

    return Type.#integerFromBigInt(integer < 0n ? -integer : integer);
  }

  static integerAdd(left, right) {
    if (typeof left === "number" && typeof right === "number") {
      const result = left + right;

      if (Number.isSafeInteger(result)) {
        return result + 0;
      }
    }

    return Type.#integerWithinLimitFromBigInt(BigInt(left) + BigInt(right));
  }

  // JS number bitwise operators work on 32-bit signed integers, so two numbers take them only
  // when both fit in 32 bits. Everything else goes through BigInt.
  static integerBand(left, right) {
    if (Type.#isInt32(left) && Type.#isInt32(right)) {
      return left & right;
    }

    return Type.#integerWithinLimitFromBigInt(BigInt(left) & BigInt(right));
  }

  static integerBnot(integer) {
    if (typeof integer === "number") {
      // -integer - 1 is ~integer for any integer, not only 32-bit ones
      const result = -integer - 1;

      if (Number.isSafeInteger(result)) {
        return result;
      }
    }

    return Type.#integerWithinLimitFromBigInt(~BigInt(integer));
  }

  static integerBor(left, right) {
    if (Type.#isInt32(left) && Type.#isInt32(right)) {
      return left | right;
    }

    return Type.#integerFromBigInt(BigInt(left) | BigInt(right));
  }

  // Shifts left by shift bits, or right when shift is negative, like Erlang's bsl.
  static integerBsl(integer, shift) {
    if (typeof shift === "number") {
      if (shift < 0) {
        return Type.integerBsr(integer, -shift);
      }

      if (typeof integer === "number" && shift <= 53) {
        // Multiplying by a power of 2 is exact, so a safe result is the true one
        const result = integer * 2 ** shift;

        if (Number.isSafeInteger(result)) {
          return result + 0;
        }
      }
    }

    return Type.#integerShiftAsBigInt(integer, shift);
  }

  // Shifts right by shift bits, rounding toward negative infinity, or left when shift is negative,
  // like Erlang's bsr.
  static integerBsr(integer, shift) {
    if (typeof shift === "number") {
      if (shift < 0) {
        return Type.integerBsl(integer, -shift);
      }

      if (typeof integer === "number") {
        // Dividing by a power of 2 is exact. Past 53 bits every safe integer shifts out entirely.
        if (shift <= 53) {
          return Math.floor(integer / 2 ** shift) + 0;
        }

        return integer < 0 ? -1 : 0;
      }
    }

    return Type.#integerShiftAsBigInt(integer, -shift);
  }

  static integerBxor(left, right) {
    if (Type.#isInt32(left) && Type.#isInt32(right)) {
      return left ^ right;
    }

    return Type.#integerWithinLimitFromBigInt(BigInt(left) ^ BigInt(right));
  }

  // Truncates toward zero, like Erlang's div. The divisor must not be zero (callers check).
  static integerDiv(dividend, divisor) {
    if (typeof dividend === "number" && typeof divisor === "number") {
      // % is exact, so dividend - remainder is an exact multiple of divisor and the division is exact
      return (dividend - (dividend % divisor)) / divisor + 0;
    }

    return Type.#integerFromBigInt(BigInt(dividend) / BigInt(divisor));
  }

  static integerMultiply(left, right) {
    if (typeof left === "number" && typeof right === "number") {
      const result = left * right;

      if (Number.isSafeInteger(result)) {
        return result + 0;
      }
    }

    return Type.#integerWithinLimitFromBigInt(BigInt(left) * BigInt(right));
  }

  static integerNegate(integer) {
    if (typeof integer === "number") {
      return 0 - integer;
    }

    return Type.#integerFromBigInt(-integer);
  }

  // The result has the sign of the dividend, like Erlang's rem. The divisor must not be zero
  // (callers check).
  static integerRem(dividend, divisor) {
    if (typeof dividend === "number" && typeof divisor === "number") {
      return (dividend % divisor) + 0;
    }

    return Type.#integerFromBigInt(BigInt(dividend) % BigInt(divisor));
  }

  static integerSubtract(left, right) {
    if (typeof left === "number" && typeof right === "number") {
      const result = left - right;

      if (Number.isSafeInteger(result)) {
        return result + 0;
      }
    }

    return Type.#integerWithinLimitFromBigInt(BigInt(left) - BigInt(right));
  }

  // Returns the integer as a BigInt, for BigInt arithmetic.
  // Also reads a float term's value as it is, for callers that pass one unchecked.
  static integerToBigInt(integer) {
    if (typeof integer === "bigint") {
      return integer;
    }

    if (typeof integer === "number") {
      return BigInt(integer);
    }

    return integer.value;
  }

  // Returns the integer as a JS number, for indexes, sizes and Math. Beyond 2^53 it loses
  // precision, but comparing against a small constant, e.g. integerToNumber(x) === 1, stays exact.
  // Also reads a float term's value, for callers that pass one unchecked.
  static integerToNumber(integer) {
    if (typeof integer === "number") {
      return integer;
    }

    if (typeof integer === "bigint") {
      return Number(integer);
    }

    return Number(integer.value);
  }

  static isAlias(term) {
    return Type.isAtom(term) && term.value.startsWith("Elixir.");
  }

  static isAnonymousFunction(term) {
    return term.type === "anonymous_function";
  }

  static isAtom(term) {
    return term.type === "atom";
  }

  // Whether a text has more characters than an atom's name can have on the BEAM, which counts code
  // points. A text has at least as many UTF-16 units, so most texts need only one comparison.
  static isAtomTextTooLong(text) {
    if (text.length <= 255) {
      return false;
    }

    let codePointCount = 0;

    for (const _codePoint of text) {
      if (++codePointCount > 255) {
        return true;
      }
    }

    return false;
  }

  static isBinary(term) {
    return Type.isBitstring(term) && term.leftoverBitCount === 0;
  }

  static isBitstring(term) {
    return term.type === "bitstring";
  }

  static isBitstringPattern(term) {
    return term.type === "bitstring_pattern";
  }

  static isBoolean(term) {
    return term === TRUE_ATOM || term === FALSE_ATOM;
  }

  static isCharlist(term) {
    if (!Type.isProperList(term)) {
      return false;
    }

    for (let cell = term; cell.itemCount > 0; cell = cell.cellTail) {
      const elem = cell.cellHead;

      if (
        !Type.isInteger(elem) ||
        !Bitstring.validateCodePoint(Type.integerToNumber(elem))
      ) {
        return false;
      }
    }

    return true;
  }

  // TODO: check if the pattern is in the ERTS binary patterns registry
  static isCompiledPattern(term) {
    if (!Type.isTuple(term)) return false;

    if (Type.tupleSize(term) !== 2) return false;

    const algo = Type.tupleGet(term, 0);

    return (
      Type.isAtom(algo) &&
      (algo.value === "bm" || algo.value === "ac") &&
      Type.isReference(Type.tupleGet(term, 1))
    );
  }

  static isConsPattern(term) {
    return term.type === "cons_pattern";
  }

  static isEmptyList(term) {
    return Type.isList(term) && term.itemCount === 0;
  }

  // Whether the term is a struct that Exception.normalize/3 gives back as it is.
  static isException(term) {
    if (!Type.isMap(term)) return false;

    const module = Type.mapGet(term, Type.atom("__struct__"));

    return (
      module !== undefined &&
      Type.isAtom(module) &&
      Type.mapHas(term, Type.atom("__exception__"))
    );
  }

  static isFalse(term) {
    return term === FALSE_ATOM;
  }

  static isFalsy(term) {
    return Type.isFalse(term) || Type.isNil(term);
  }

  static isFloat(term) {
    return term instanceof Float;
  }

  static isImproperList(term) {
    return Type.isList(term) && term.isProper === false;
  }

  // Only canonical integers: a non-integer number or a BigInt inside the safe range isn't a term.
  static isInteger(term) {
    return (
      (typeof term === "number" && Number.isSafeInteger(term)) ||
      (typeof term === "bigint" &&
        (term < MIN_SAFE_BIGINT || term > MAX_SAFE_BIGINT))
    );
  }

  static isKeywordList(term) {
    if (!Type.isProperList(term)) {
      return false;
    }

    for (let cell = term; cell.itemCount > 0; cell = cell.cellTail) {
      const item = cell.cellHead;

      if (
        !Type.isTuple(item) ||
        Type.tupleSize(item) !== 2 ||
        !Type.isAtom(Type.tupleGet(item, 0))
      ) {
        return false;
      }
    }

    return true;
  }

  static isList(term) {
    return term.type === "list";
  }

  static isMap(term) {
    return term.type === "map";
  }

  static isMatchPattern(term) {
    return term.type === "match_pattern";
  }

  static isMatchPlaceholder(term) {
    return term.type === "match_placeholder";
  }

  static isNativeRecord(term) {
    return term.type === "native_record";
  }

  static isNativeValueStruct(term) {
    return Type.isStruct(term, "Hologram.JS.NativeValue");
  }

  static isNil(term) {
    return term === NIL_ATOM;
  }

  // Improper lists are lists too, so it's any list but [].
  static isNonemptyList(term) {
    return Type.isList(term) && term.itemCount !== 0;
  }

  static isNumber(term) {
    return Type.isInteger(term) || Type.isFloat(term);
  }

  // Whether a BigInt is too big for the BEAM. The conversion to a number is cheap and gives an
  // infinity only from about 2^1024, so smaller values never build the limits.
  static isPastIntegerLimit(value) {
    if (Number.isFinite(Number(value))) {
      return false;
    }

    if (positiveIntegerLimit === null) {
      positiveIntegerLimit = 1n << BigInt(MAX_INTEGER_BITS);
      negativeIntegerLimit = -positiveIntegerLimit;
    }

    return value >= positiveIntegerLimit || value <= negativeIntegerLimit;
  }

  static isPid(term) {
    return term.type === "pid";
  }

  static isPort(term) {
    return term.type === "port";
  }

  static isProperList(term) {
    return Type.isList(term) && term.isProper === true;
  }

  static isRange(term) {
    return Type.isStruct(term, "Range");
  }

  // Returns true when the term is a tuple of the given arity with the given
  // atom as its first element (the shape of an Erlang record).
  static isRecordTuple(term, tag, arity) {
    return (
      Type.isTuple(term) &&
      Type.tupleSize(term) === arity &&
      arity > 0 &&
      Type.isAtom(Type.tupleGet(term, 0)) &&
      Type.atomToString(Type.tupleGet(term, 0)) === tag
    );
  }

  static isReference(term) {
    return term.type === "reference";
  }

  // Deps: [:maps.is_key/2]
  static isStruct(term, module = null) {
    if (!Type.isMap(term)) return false;

    if (module === null) {
      return Type.isTrue(
        Erlang_Maps["is_key/2"](Type.atom("__struct__"), term),
      );
    }

    return Interpreter.isEqual(
      Type.mapGet(term, Type.atom("__struct__")) ?? Type.nil(),
      Type.alias(module),
    );
  }

  static isTrue(term) {
    return term === TRUE_ATOM;
  }

  static isTruthy(term) {
    return !Type.isFalsy(term);
  }

  static isTuple(term) {
    return Array.isArray(term);
  }

  static isTupleOfSize(term, size) {
    return Type.isTuple(term) && Type.tupleSize(term) === size;
  }

  static isVariablePattern(term) {
    return term.type === "variable_pattern";
  }

  // Builds the cells from the array's end. The list doesn't keep the array.
  static list(data = []) {
    let result = EMPTY_LIST;

    for (let i = data.length - 1; i >= 0; --i) {
      result = new ListCell(data[i], result, result.itemCount + 1, true);
    }

    return result;
  }

  static keywordList(data = []) {
    return Type.list(data.map((item) => Type.tuple(item)));
  }

  // Returns what is left after count cells: the list itself for 0, the empty list or the
  // improper tail after every head. Dropping more than the heads is the caller's bug.
  // It follows count cells, so it's O(count) and shares the rest with the list.
  static listDrop(list, count) {
    let result = list;

    for (let i = 0; i < count; ++i) {
      result = result.cellTail;
    }

    return result;
  }

  // Returns the first element of a non-empty list. On an empty list it's the caller's bug.
  static listHead(list) {
    return list.cellHead;
  }

  // Returns a single-pass iterator over the items listToArray gives: an improper list
  // yields its tail last. Use it to walk a whole list instead of repeated listTail.
  static listItems(list) {
    return new ListItemsIterator(list);
  }

  // Returns the number of items listToArray gives (an improper list counts its tail).
  static listLength(list) {
    return list.itemCount;
  }

  // Returns the rest after the head, the way tl/1 does: a proper list, the tail term of a
  // 2-item improper list, or an improper list of the rest. On an empty list it's the caller's
  // bug. It's O(1) and returns the same object the list was built on.
  static listTail(list) {
    return list.cellTail;
  }

  // Returns the items as an array, an improper list as its heads then its tail.
  // It builds a new array on every call, so ask once.
  static listToArray(list) {
    const result = new Array(list.itemCount);
    let cell = list;
    let i = 0;

    for (; Type.isList(cell); cell = cell.cellTail) {
      if (cell.itemCount === 0) {
        return result;
      }

      result[i++] = cell.cellHead;
    }

    result[i] = cell;

    return result;
  }

  // Takes an array of [key, value] pairs. For a duplicate key, the later value wins and the first
  // key object stays. Always returns a new map term.
  static map(data = []) {
    return {type: "map", data: PersistentMap.fromPairs(data)};
  }

  // Returns a new map without the key, leaving the given map unchanged.
  // A missing key returns the given map itself.
  static mapDelete(map, key) {
    return Type.#wrapPersistentMap(map, PersistentMap.delete(map.data, key));
  }

  // Returns new [key, value] pairs in the map's iteration order (see PersistentMap).
  static mapEntries(map) {
    return PersistentMap.entries(map.data);
  }

  // Returns the value under the key, or undefined when the key is missing.
  static mapGet(map, key) {
    return PersistentMap.get(map.data, key);
  }

  // Returns true when the map has the key.
  static mapHas(map, key) {
    return PersistentMap.has(map.data, key);
  }

  // Returns the keys in the map's iteration order (see PersistentMap). The array may be the
  // map's own storage, so callers must never change it: no sort, push, reverse, splice or index
  // write.
  static mapKeys(map) {
    return PersistentMap.keys(map.data);
  }

  // Returns a map with the keys of both maps, map2 winning on shared keys. Both given maps are
  // left unchanged. When the result holds the same entries as one of them, that map itself is
  // returned: map1 for an empty map2 or when map1 already holds every entry of map2, map2 for an
  // empty map1.
  static mapMerge(map1, map2) {
    if (PersistentMap.size(map2.data) === 0) {
      return map1;
    }

    if (PersistentMap.size(map1.data) === 0) {
      return map2;
    }

    let persistentMap = map1.data;

    for (const [key, value] of PersistentMap.entries(map2.data)) {
      persistentMap = PersistentMap.put(persistentMap, key, value);
    }

    return Type.#wrapPersistentMap(map1, persistentMap);
  }

  // Returns a new map with the key set to the value, leaving the given map unchanged.
  // When the key already holds the same value object, returns the given map itself.
  static mapPut(map, key, value) {
    return Type.#wrapPersistentMap(
      map,
      PersistentMap.put(map.data, key, value),
    );
  }

  // Returns the number of keys.
  static mapSize(map) {
    return PersistentMap.size(map.data);
  }

  // Returns the values in the map's iteration order (see PersistentMap). The array may be the
  // map's own storage, so callers must never change it: no sort, push, reverse, splice or index
  // write.
  static mapValues(map) {
    return PersistentMap.values(map.data);
  }

  static matchPattern(left, right) {
    return {type: "match_pattern", left: left, right: right};
  }

  static matchPlaceholder() {
    return {type: "match_placeholder"};
  }

  // The BEAM's biggest integer. It takes 512 KB and is rarely asked for, so it's built on each call
  // rather than kept.
  static maxInteger() {
    return (1n << BigInt(MAX_INTEGER_BITS)) - 1n;
  }

  static maybeNormalizeNumberTerms(term1, term2) {
    const type =
      Type.isFloat(term1) || Type.isFloat(term2) ? "float" : "integer";

    let value1, value2;

    if (type === "float" && Type.isInteger(term1)) {
      value1 = Type.float(Type.integerToNumber(term1));
    } else {
      value1 = term1;
    }

    if (type === "float" && Type.isInteger(term2)) {
      value2 = Type.float(Type.integerToNumber(term2));
    } else {
      value2 = term2;
    }

    return [type, value1, value2];
  }

  // Builds a native record from a definition made by nativeRecordDefinition and its values in the
  // definition's field order. Records built from the same definition share it.
  static nativeRecord(definition, values) {
    return {
      type: "native_record",
      recordDefinition: definition,
      fieldValues: values,
    };
  }

  // Builds the part of a native record that identifies it besides its values: the defining module
  // and the record name as atom terms, whether it is exported as a JS boolean, and the field names
  // as atom terms in declaration order. Defaults aren't part of it, as they aren't part of a
  // record's identity on the BEAM. The result and its field names are frozen, so every record built
  // from it can share it. Its name to index map can't be frozen, so callers must not mutate it.
  static nativeRecordDefinition(module, name, isExported, fieldNames) {
    const indexByName = new Map(
      fieldNames.map((fieldName, index) => [fieldName.value, index]),
    );

    return Object.freeze({
      module: module,
      name: name,
      isExported: isExported,
      fieldNames: Object.freeze([...fieldNames]),
      indexByName: indexByName,
    });
  }

  // Returns the index of the field with the given name (a JS string) in the definition's
  // declaration order, or undefined when the definition has no such field.
  static nativeRecordDefinitionFieldIndex(definition, fieldName) {
    return definition.indexByName.get(fieldName);
  }

  // Returns the definition's field names as atom terms in declaration order.
  // The array is the definition's own storage, so callers must not mutate it.
  static nativeRecordDefinitionFieldNames(definition) {
    return definition.fieldNames;
  }

  // Returns whether the definition is exported, as a JS boolean.
  static nativeRecordDefinitionIsExported(definition) {
    return definition.isExported;
  }

  // Returns the record's definition, to build a record with the same one and new values.
  static nativeRecordDefinitionOf(record) {
    return record.recordDefinition;
  }

  // Returns the field names as atom terms in declaration order.
  // The array is the definition's own storage, so callers must not mutate it.
  static nativeRecordFieldNames(record) {
    return record.recordDefinition.fieldNames;
  }

  // Returns the value of the field with the given name (a JS string), or undefined when the record
  // has no such field.
  static nativeRecordGet(record, fieldName) {
    const index = record.recordDefinition.indexByName.get(fieldName);

    return index === undefined ? undefined : record.fieldValues[index];
  }

  // Returns whether the record is exported, as a JS boolean.
  static nativeRecordIsExported(record) {
    return record.recordDefinition.isExported;
  }

  // Returns the defining module as an atom term.
  static nativeRecordModule(record) {
    return record.recordDefinition.module;
  }

  // Returns the record name as an atom term.
  static nativeRecordName(record) {
    return record.recordDefinition.name;
  }

  // Returns the values in declaration order.
  // The array may be the record's own storage, so callers must not mutate it.
  static nativeRecordValues(record) {
    return record.fieldValues;
  }

  static nativeValueStruct(jsType, boxedValue) {
    return Type.struct("Hologram.JS.NativeValue", [
      [Type.atom("type"), Type.atom(jsType)],
      [Type.atom("value"), boxedValue],
    ]);
  }

  static nil() {
    return NIL_ATOM;
  }

  // Returns an integer or float term's value as a JS number or BigInt, only for <, >, <=, >=
  // and loose == between number terms (JS orders and loosely compares numbers and BigInts
  // exactly across both). Never use it for === or arithmetic, where the two kinds don't mix.
  static numberValue(term) {
    return Type.isInteger(term) ? term : term.value;
  }

  // The fields the external term format writes for a PID (NEW_PID_EXT): the node name and
  // segments [id, serial, creation]. A PID of this page load has node NodeTable.CLIENT_NODE and
  // creation NodeTable.clientCreation.
  static pid(node, segments) {
    ERTS.nodeTable.registerNode(node);

    return {type: "pid", node: node, segments: segments};
  }

  // The fields the external term format writes for a port (V4_PORT_EXT): the node name and
  // segments [id, creation]. A port of this page load has node NodeTable.CLIENT_NODE and creation
  // NodeTable.clientCreation.
  static port(node, segments) {
    ERTS.nodeTable.registerNode(node);

    return {type: "port", node: node, segments: segments};
  }

  static range(first, last, step) {
    return Type.struct("Range", [
      [Type.atom("first"), Type.integer(first)],
      [Type.atom("last"), Type.integer(last)],
      [Type.atom("step"), Type.integer(step)],
    ]);
  }

  static reference(node, creation, idWords) {
    ERTS.nodeTable.registerNode(node);

    return {
      type: "reference",
      node: node,
      creation: creation,
      idWords: idWords,
    };
  }

  // Puts the names, given as JS strings, in the atom table. For names that code only compares with,
  // like the "archived" of a clause head, which make no term until the code runs.
  static registerAtoms(names) {
    for (const name of names) {
      Type.atom(name);
    }
  }

  // Returns the one definition kept for the given parts, which are the arguments of
  // nativeRecordDefinition(), building it the first time they arrive. For code that builds records
  // from the parts each of them carries, so that records of one type share a definition.
  static sharedNativeRecordDefinition(module, name, isExported, fieldNames) {
    let node = SHARED_NATIVE_RECORD_DEFINITIONS;

    for (const key of [module, name, isExported, ...fieldNames]) {
      let child = node.get(key);

      if (child === undefined) {
        child = new Map();
        node.set(key, child);
      }

      node = child;
    }

    let definition = node.get(DEFINITION_KEY);

    if (definition === undefined) {
      definition = Type.nativeRecordDefinition(
        module,
        name,
        isExported,
        fieldNames,
      );

      node.set(DEFINITION_KEY, definition);
    }

    return definition;
  }

  // Returns the ID words of the reference without the zeros at the end, which are the most significant
  // words. The BEAM counts a missing high word as zero, so two references of the same node and
  // creation are equal exactly when these words are. Returns the reference's own array when there's
  // nothing to cut, so don't change the result.
  static significantIdWords(reference) {
    const idWords = reference.idWords;
    let count = idWords.length;

    while (count > 0 && idWords[count - 1] === 0) --count;

    return count === idWords.length ? idWords : idWords.slice(0, count);
  }

  static string(value) {
    return {type: "string", value: value};
  }

  static struct(aliasStr, data) {
    const key = Type.atom("__struct__");
    const value = Type.alias(aliasStr);

    return Type.map(data.concat([[key, value]]));
  }

  static taskStruct(mfa, owner, ref, pid = Type.nil()) {
    return Type.struct("Task", [
      [Type.atom("mfa"), mfa],
      [Type.atom("owner"), owner],
      [Type.atom("pid"), pid],
      [Type.atom("ref"), ref],
    ]);
  }

  // A tuple is the array of its elements itself, not a copy.
  static tuple(data = []) {
    return data;
  }

  // Returns the element at a 0-based index, unlike element/2. Out of range is the caller's bug.
  static tupleGet(tuple, index) {
    return tuple[index];
  }

  // Sets the element at a 0-based index by changing the tuple itself. Only for compiled
  // set_tuple_element, which the validator allows only on the fresh result of setelement/3.
  static tupleSetInPlace(tuple, index, value) {
    tuple[index] = value;
  }

  // Returns the number of elements.
  static tupleSize(tuple) {
    return tuple.length;
  }

  // Returns the elements as an array.
  // The array is the tuple itself, so callers must never mutate it.
  static tupleToArray(tuple) {
    return tuple;
  }

  // Returns the term's type name, e.g. "atom" or "tuple", for switch statements that dispatch
  // on it, or undefined for anything that is not a term (null, JS values that aren't canonical
  // integers, pattern nodes). Integers are raw JS numbers and BigInts, see integer().
  static typeOf(value) {
    if (Type.isInteger(value)) {
      return "integer";
    }

    if (Array.isArray(value)) {
      return "tuple";
    }

    const type = value?.type;

    return TERM_TYPES.has(type) ? type : undefined;
  }

  static variablePattern(name) {
    return {type: "variable_pattern", name: name};
  }

  // Walks the hash trie of a map of more than 32 keys. A smaller map has no trie.
  // visitNode(node, slotCount) gets each node, the root first, and what is below a node is skipped
  // when it returns false. visitLeaf(leaf, key, value) gets each key with its value. Maps made from
  // one another share nodes and leaves, so callers can tell by === what two maps share. Keys whose
  // hashes are all equal come with their node as the leaf.
  static visitMapNodes(map, visitNode, visitLeaf) {
    PersistentMap.visitNodes(map.data, visitNode, visitLeaf);
  }

  static _encodeMapKeyStep(term, depth, results) {
    switch (Type.typeOf(term)) {
      case "anonymous_function":
        return Type.#encodeAnonymousFunctionTypeMapKey(term, depth, results);

      case "atom":
        return Type.#encodeAtomTypeMapKey(term);

      case "float":
        return Type.#encodeFloatTypeMapKey(term);

      case "integer":
        return Type.#encodeIntegerTypeMapKey(term);

      case "bitstring":
        return Bitstring.encodeMapKey(term);

      case "list":
      case "tuple":
        return Type.#encodeEnumTypeMapKey(term, depth, results);

      case "map":
        return Type.#encodeMapTypeMapKey(term, depth, results);

      case "native_record":
        return Type.#encodeNativeRecordTypeMapKey(term, depth, results);

      case "pid":
      case "port":
        return Type.#encodeIdentifierTypeMapKey(term);

      case "reference":
        return Type.#encodeReferenceTypeMapKey(term);
    }
  }

  // A fun's key follows its identity: a compiled fun's is its module, index, oldUniq, arity, newUniq
  // and env, and a capture's what it captures. The JSON parts keep whatever characters the names hold
  // from shifting one part into another.
  static #encodeAnonymousFunctionTypeMapKey(anonymousFunction, depth, results) {
    if (anonymousFunction.lambda !== null) {
      if (depth === MAX_DEPTH) return DeepWalk.cut(anonymousFunction, results);

      const definitionStr = JSON.stringify([
        Type.atomToString(anonymousFunction.context.module),
        anonymousFunction.index,
        anonymousFunction.oldUniq,
        anonymousFunction.arity,
        anonymousFunction.newUniq === null
          ? null
          : Bitstring.encodeMapKey(anonymousFunction.newUniq),
      ]);

      const envStr = Type.#encodeItems(anonymousFunction.env, depth, results);

      return "compiled_function(" + definitionStr + "," + envStr + ")";
    }

    const captureStr = JSON.stringify([
      anonymousFunction.capturedModule,
      anonymousFunction.capturedFunction,
      anonymousFunction.arity,
    ]);

    return "function_capture(" + captureStr + ")";
  }

  // The name carries its length, like a bitstring's text (see Bitstring.encodeMapKey()), so a name
  // holding a comma or a parenthesis can't run into the next item of a list or tuple key: {:a, :b}
  // and {:"a),atom(b"} are two keys.
  static #encodeAtomTypeMapKey(term) {
    return `a${term.value.length}:${term.value}`;
  }

  // An improper list's items end with its tail, so it is labelled apart from the proper list
  // holding the same items: [1, 2 | 3] and [1, 2, 3] are two keys.
  static #encodeEnumTypeMapKey(term, depth, results) {
    // Tuples go first, so that Type.isList(), which every walk over a list calls for each item,
    // never sees an array here: that would slow those walks down.
    if (Type.isTuple(term)) {
      if (depth === MAX_DEPTH) return DeepWalk.cut(term, results);

      const items = Type.tupleToArray(term);

      return "tuple(" + Type.#encodeItems(items, depth, results) + ")";
    }

    if (Type.isEmptyList(term)) return "list()";
    if (depth === MAX_DEPTH) return DeepWalk.cut(term, results);

    const label = term.isProper === false ? "improper_list" : "list";
    let str = label + "(";
    let separator = "";

    for (const item of Type.listItems(term)) {
      str += separator + Type._encodeMapKeyStep(item, depth + 1, results);
      separator = ",";
    }

    return str + ")";
  }

  // -0.0 and 0.0 are two keys on the BEAM, but both print as "0".
  static #encodeFloatTypeMapKey(term) {
    return `float(${Object.is(term.value, -0) ? "-0" : term.value})`;
  }

  // The node carries its length, like an atom's name, so a node holding a comma or a parenthesis
  // can't run into the next item of a list or tuple key.
  static #encodeIdentifierTypeMapKey(term) {
    return `${term.type}(${term.segments.join(".")},${term.node.length}:${term.node})`;
  }

  static #encodeIntegerTypeMapKey(term) {
    return `integer(${term})`;
  }

  // The text is built with +=, not join(), which would copy the nested text again at every level.
  static #encodeItems(items, depth, results) {
    let str = "";

    for (let i = 0; i < items.length; ++i) {
      if (i > 0) str += ",";
      str += Type._encodeMapKeyStep(items[i], depth + 1, results);
    }

    return str;
  }

  // The entries whose key isn't a container go first, sorted by the key's text, as their order in
  // the map follows the atoms' first use and the text can be kept past this page load. The ones
  // with container keys follow in the map's order, which is the same for two equal maps: sorting
  // their texts would compare a deeply nested key again at every level. A map of more than 32 keys
  // with several container keys, any of which holds an atom, can still give another text in another
  // page load.
  static #encodeMapTypeMapKey(map, depth, results) {
    if (depth === MAX_DEPTH) return DeepWalk.cut(map, results);

    const leafKeyEntries = [];
    let containerKeyEntriesStr = "";

    for (const [key, value] of Type.mapEntries(map)) {
      const keyStr = Type._encodeMapKeyStep(key, depth + 1, results);
      const valueStr = Type._encodeMapKeyStep(value, depth + 1, results);

      if (Type.#isContainer(key)) {
        if (containerKeyEntriesStr !== "") containerKeyEntriesStr += ",";
        containerKeyEntriesStr += keyStr + ":" + valueStr;
      } else {
        leafKeyEntries.push([keyStr, valueStr]);
      }
    }

    // Different keys have different texts, apart from the rare equal references a map can hold (see
    // KeyHash.#feedReference), which stay in the map's order.
    if (leafKeyEntries.length > 1) {
      leafKeyEntries.sort((entry1, entry2) => (entry1[0] < entry2[0] ? -1 : 1));
    }

    let str = "";

    for (const [keyStr, valueStr] of leafKeyEntries) {
      if (str !== "") str += ",";
      str += keyStr + ":" + valueStr;
    }

    if (str !== "" && containerKeyEntriesStr !== "") str += ",";

    return "map(" + str + containerKeyEntriesStr + ")";
  }

  // The definition goes in as JSON, so whatever characters its atoms hold can't shift one part of
  // it into another. The values join like a tuple's items.
  static #encodeNativeRecordTypeMapKey(record, depth, results) {
    if (depth === MAX_DEPTH) return DeepWalk.cut(record, results);

    const definition = record.recordDefinition;

    const definitionStr = JSON.stringify([
      definition.module.value,
      definition.name.value,
      definition.isExported,
      definition.fieldNames.map((fieldName) => fieldName.value),
    ]);

    const valuesStr = Type.#encodeItems(record.fieldValues, depth, results);

    return "native_record(" + definitionStr + "," + valuesStr + ")";
  }

  static #encodeReferenceTypeMapKey(term) {
    const localIncarnationId = ERTS.nodeTable.getLocalIncarnationId(
      term.node,
      term.creation,
    );

    return `r${localIncarnationId}.${Type.significantIdWords(term).toReversed().join(".")}`;
  }

  static #getOption(options, key) {
    return typeof options[key] !== "undefined" ? options[key] : null;
  }

  static #integerFromBigInt(value) {
    return value >= MIN_SAFE_BIGINT && value <= MAX_SAFE_BIGINT
      ? Number(value)
      : value;
  }

  // Shifts left by shift bits, or right when shift is negative, on BigInts. Returns null when the
  // result is past the BEAM's integer size limit.
  static #integerShiftAsBigInt(integer, shift) {
    if (shift < 0) {
      return Type.#integerFromBigInt(BigInt(integer) >> BigInt(-shift));
    }

    if (integer === 0) {
      return 0;
    }

    // The result is at least 2^shift in magnitude. Shifting this far could throw a RangeError.
    if (shift >= MAX_INTEGER_BITS) {
      return null;
    }

    return Type.#integerWithinLimitFromBigInt(BigInt(integer) << BigInt(shift));
  }

  // Like Type.#integerFromBigInt(), but returns null when the value is past the BEAM's integer size
  // limit.
  static #integerWithinLimitFromBigInt(value) {
    return Type.isPastIntegerLimit(value)
      ? null
      : Type.#integerFromBigInt(value);
  }

  // Whether the term is of a kind that can hold other terms, so it can be nested deeply.
  static #isContainer(term) {
    switch (Type.typeOf(term)) {
      case "anonymous_function":
        return term.lambda !== null;

      case "list":
      case "map":
      case "native_record":
      case "tuple":
        return true;

      default:
        return false;
    }
  }

  static #isInt32(integer) {
    return typeof integer === "number" && (integer | 0) === integer;
  }

  // The given map itself when the persistent map came back unchanged, otherwise a new map term.
  static #wrapPersistentMap(map, persistentMap) {
    return persistentMap === map.data
      ? map
      : {type: "map", data: persistentMap};
  }
}

const TRUE_ATOM = Type.atom("true");
const FALSE_ATOM = Type.atom("false");
const NIL_ATOM = Type.atom("nil");

// Every definition sharedNativeRecordDefinition() has built, as a tree of Maps. The path to a
// definition is the module atom, the name atom, whether the record is exported as a JS boolean,
// then each field name atom in declaration order. The definition is under DEFINITION_KEY in the
// path's last node, so one record's fields can be the start of another's. Atoms work as keys since
// Type.atom() interns them. The table never shrinks, like the atom table, and it grows with
// distinct record types, not with records.
const SHARED_NATIVE_RECORD_DEFINITIONS = new Map();

// A key no part can be, so a part that isn't an atom, like null from a broken snapshot, can't put a
// path's node where a definition belongs.
const DEFINITION_KEY = Symbol("definition");
