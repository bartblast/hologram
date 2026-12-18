"use strict";

import Bitstring from "./bitstring.mjs";
import DeepWalk, {MAX_DEPTH} from "./deep_walk.mjs";
import ERTS from "./erts.mjs";
import HologramRuntimeError from "./errors/runtime_error.mjs";
import Interpreter from "./interpreter.mjs";
import Serializer from "./serializer.mjs";
import Type from "./type.mjs";

export default class Deserializer {
  // Reads a value serialized by Serializer.serialize or by the server, given as the serialized
  // text or as the [version, data] array the text parses to, which is how a term arrives as a
  // field of a response the client has already parsed.
  //
  // The text is parsed plain and the result walked: JSON.parse takes a slow path when given a
  // reviver, and a walk over the parsed value builds the same terms in a quarter of the time.
  //
  // The version decides what an "s" string is: a string under version 4, a plain JavaScript string
  // under version 3, the form stored by earlier releases.
  //
  // A fun written whole, as client-destination serialization writes it, gets a new uniq: the fun
  // sequence starts over on each page load, so the saved number could belong to a fun made since.
  // The new uniq is the saved one added to the sequence's current value, which keeps the restored
  // funs' order among themselves, and the sequence moves past the largest one, so funs made later
  // get larger numbers. Copies of one fun within the serialized value come back as one fun.
  //
  // A fun of a compiled Erlang module is written by name, and its lambda is the one its module's code
  // registered. Saved state is read before the page's own code is defined, so when the lambda isn't
  // registered yet the fun gets Interpreter.PENDING_LAMBDA, which a call looks up again. A fun whose
  // code never comes raises on a call, as on the BEAM (see Interpreter.canCallFun()).
  static deserialize(serialized) {
    const [version, data] =
      typeof serialized === "string" ? JSON.parse(serialized) : serialized;

    const state = {
      base: ERTS.funSequence.current(),
      funs: new Map(),
      maxUniq: 0,
    };

    const result = DeepWalk.fold(
      data,
      (value, depth, results) =>
        $._deserializeValue(value, version, state, depth, results),
      $.#childrenOf,
    );

    ERTS.funSequence.advanceTo(state.base + state.maxUniq);

    return result;
  }

  // Walks a parsed JSON value bottom-up: the items of a collection are read before the collection
  // is built from them, as a reviver would read them.
  //
  // Not a # method, as it runs for every nested value and the es2021 bundle turns a call to a
  // private static method into a checked one.
  static _deserializeValue(value, version, state, depth, results) {
    if (typeof value === "string") {
      return $.#maybeDeserializeFromString(value, version);
    }

    if (value === null || typeof value !== "object") {
      return value;
    }

    if (depth === MAX_DEPTH) return DeepWalk.cut(value, results);

    if (Array.isArray(value)) {
      return value.map((item) =>
        $._deserializeValue(item, version, state, depth + 1, results),
      );
    }

    return $.#deserializeObject(value, version, state, depth, results);
  }

  // Returns the values _deserializeValue() goes into from the given parsed JSON value, or null for a
  // value that can't hold any.
  static #childrenOf(value) {
    if (value === null || typeof value !== "object") return null;

    switch (value.t) {
      case "il":
      case "l":
      case "m":
      case "t":
        return [value.d];

      case "nr":
        return [value.d, value.m, value.n, value.e];

      case "cf":
        return [value.e, value.m, value.n];

      case "r":
        return [];

      default:
        return Object.values(value);
    }
  }

  static #deserializeBoxedBitstring(serialized) {
    if (serialized === "b") {
      return Type.bitstring("");
    }

    return Bitstring.fromHex(serialized.slice(2), parseInt(serialized[1]));
  }

  // The capture is built the way :erlang.make_fun/3 builds one, so it can be called: its one
  // clause calls the named function with the arity's worth of arguments. An Erlang module is
  // written with a leading colon, an Elixir module without its Elixir prefix.
  static #deserializeBoxedFunctionCapture(serialized) {
    const [capturedModule, functionName, arity] = serialized.split(
      Serializer.DELIMITER,
    );

    const module = capturedModule.startsWith(":")
      ? Type.atom(capturedModule.slice(1))
      : Type.atom(`Elixir.${capturedModule}`);

    return Interpreter.buildFunctionCapture(
      module,
      Type.atom(functionName),
      parseInt(arity),
    );
  }

  // A PID or port is written as its node and its numbers: [id, serial, creation] for a PID,
  // [id, creation] for a port. Text in any other form, like the three-part form with an origin
  // that earlier releases wrote, is refused instead of misread.
  static #deserializeBoxedIdentifier(identifierType, serialized) {
    const parts = serialized.split(Serializer.DELIMITER);

    if (parts.length !== 2) {
      throw new HologramRuntimeError(
        `can't deserialize ${identifierType}: expected node and segments, got: ${serialized}`,
      );
    }

    return Type[identifierType](
      parts[0],
      parts[1].split(",").map((segment) => $.#parseIdentifierField(segment)),
    );
  }

  // A Number, or a BigInt when a Number can't hold it exactly (a port id over 2^53), the same form
  // the binary_to_term/1 decoder and the encoder give it.
  static #parseIdentifierField(segment) {
    const number = Number(segment);

    return Number.isSafeInteger(number) ? number : BigInt(segment);
  }

  // A copy of a fun already restored is that fun, found before a new one is built. The read
  // function reads a nested value at the next depth of the walk.
  static #deserializeCompiledFunction(obj, read, state) {
    const env = read(obj.e);
    const restored = state.funs.get(obj.u);

    if (restored !== undefined) {
      return restored;
    }

    const module = read(obj.m);
    const entry = Interpreter.compiledLambda(
      Type.atomToString(module),
      obj.i,
      obj.o,
    );

    const fun = Type.compiledFunction(
      module,
      read(obj.n),
      obj.a - env.length,
      obj.i,
      obj.o,
      env,
      entry === null ? Interpreter.PENDING_LAMBDA : entry.lambda,
    );

    fun.uniq = obj.u;

    return $.#restoreFunction(fun, state);
  }

  // An object labelled by its "t" key is a boxed collection or a reference, any other object is a
  // plain JavaScript object whose properties hold values of their own. It's built anew, as a walk of
  // a deeply nested value can read the same object twice.
  static #deserializeObject(obj, version, state, depth, results) {
    const read = (value) =>
      $._deserializeValue(value, version, state, depth + 1, results);

    switch (obj.t) {
      case "cf":
        return $.#deserializeCompiledFunction(obj, read, state);

      case "il":
        return Type.improperList(read(obj.d));

      case "l":
        return Type.list(read(obj.d));

      case "m": {
        const map = Type.map(read(obj.d));
        $.#maybeRegisterRegexPattern(map);

        return map;
      }

      // Records of one type share a definition, looked up by the parts each record carries.
      case "nr": {
        const pairs = read(obj.d);

        const definition = $.#nativeRecordDefinition(
          read(obj.m),
          read(obj.n),
          Type.isTrue(read(obj.e)),
          pairs.map(([fieldName]) => fieldName),
        );

        return Type.nativeRecord(
          definition,
          pairs.map(([, value]) => value),
        );
      }

      case "r":
        return Type.reference(
          $.#maybeDeserializeFromString(obj.n, version),
          obj.c,
          obj.i,
        );

      case "t":
        return Type.tuple(read(obj.d));
    }

    const result = {};

    for (const key of Object.keys(obj)) {
      const value = read(obj[key]);

      // Assigning to __proto__ would set the prototype
      if (key === "__proto__") {
        Object.defineProperty(result, key, {
          configurable: true,
          enumerable: true,
          value: value,
          writable: true,
        });
      } else {
        result[key] = value;
      }
    }

    if (Type.isAnonymousFunction(result)) {
      return $.#restoreFunction(result, state);
    }

    return result;
  }

  static #maybeDeserializeFromString(serialized, version) {
    const data = serialized.slice(1);

    switch (serialized[0]) {
      case "a":
        return Type.atom(data);

      case "b":
        return $.#deserializeBoxedBitstring(serialized);

      case "c":
        return $.#deserializeBoxedFunctionCapture(data);

      case "f":
        return Type.float(Number(data));

      case "i":
        return Type.integer(BigInt(data));

      case "j":
        return data;

      // A plain BigInt, which a query term held in a page snapshot can carry.
      case "n":
        return /^-?\d+$/.test(data) ? BigInt(data) : serialized;

      case "o":
        return $.#deserializeBoxedIdentifier("port", data);

      case "p":
        return $.#deserializeBoxedIdentifier("pid", data);

      case "s":
        return version === 3 ? data : Type.bitstring(data);

      case "u":
        return Interpreter.evaluateJavaScriptExpression(data);
    }

    return serialized;
  }

  // A Regex struct carries its pattern source and compile options, so the
  // compiled pattern registered on the sender side is rebuilt here under
  // the same ref. Registration is skipped when the ref is already known,
  // which makes round-tripped client structs a no-op.
  static #maybeRegisterRegexPattern(map) {
    if (!Type.isStruct(map, "Regex")) return;

    const ref = Type.tupleGet($.#regexStructField(map, "re_pattern"), 4);

    if (ERTS.regexPatternRegistry.get(ref) !== null) return;

    const source = $.#regexStructField(map, "source");
    const opts = $.#regexStructField(map, "opts");

    const result = Interpreter.moduleProxy("re")["compile/2"](source, opts);
    const compiledRef = Type.tupleGet(Type.tupleGet(result, 1), 4);

    ERTS.regexPatternRegistry.put(
      ref,
      ERTS.regexPatternRegistry.get(compiledRef),
    );
  }

  // Returns the one definition the deserializer keeps for the given parts, which are the arguments
  // of Type.nativeRecordDefinition, building it the first time they arrive.
  static #nativeRecordDefinition(module, name, isExported, fieldNames) {
    let node = NATIVE_RECORD_DEFINITIONS;

    for (const key of [module, name, isExported, ...fieldNames]) {
      let child = node.get(key);

      if (child === undefined) {
        child = new Map();
        node.set(key, child);
      }

      node = child;
    }

    let definition = node.get(null);

    if (definition === undefined) {
      definition = Type.nativeRecordDefinition(
        module,
        name,
        isExported,
        fieldNames,
      );

      node.set(null, definition);
    }

    return definition;
  }

  // See deserialize() for why a restored fun gets a new uniq.
  static #restoreFunction(fun, state) {
    const oldUniq = fun.uniq;
    const restored = state.funs.get(oldUniq);

    if (restored !== undefined) {
      return restored;
    }

    fun.uniq = state.base + oldUniq;
    state.funs.set(oldUniq, fun);
    state.maxUniq = Math.max(state.maxUniq, oldUniq);

    return fun;
  }

  static #regexStructField(map, key) {
    return Type.mapGet(map, Type.atom(key));
  }
}

const $ = Deserializer;

// Every native record definition the deserializer has built, as a tree of Maps. The path to a
// definition is the module atom, the name atom, whether the record is exported as a JS boolean,
// then each field name atom in declaration order. The definition is under the null key of the
// path's last node, so one record's fields can be the start of another's. Atoms work as keys since
// Type.atom() interns them. The table never shrinks, like the atom table, and it grows with
// distinct record types, not with records.
//
// A module-level constant rather than a private static field, for the reason given above TRUE_ATOM
// in type.mjs.
const NATIVE_RECORD_DEFINITIONS = new Map();
