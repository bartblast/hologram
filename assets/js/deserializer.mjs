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
  // A fun of a compiled Erlang module is written by name, and its lambda is the one its module's
  // code registered (see Interpreter.resolveCompiledFun()). Saved state is read before the page's
  // own code is defined, so when the lambda isn't registered yet the fun keeps
  // Interpreter.PENDING_LAMBDA, which a call looks up again. A fun whose code never comes raises on
  // a call, as on the BEAM (see Interpreter.canCallFun()).
  static deserialize(serialized) {
    const [version, data] =
      typeof serialized === "string" ? JSON.parse(serialized) : serialized;

    const state = {
      base: ERTS.funSequence.current(),
      funs: new Map(),
      maxUniq: 0,
      // The refs read so far, by their serialized fields.
      refs: new Map(),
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
  // the binary_to_term/2 decoder and the encoder give it.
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

    const fun = Type.compiledFunction(
      read(obj.m),
      read(obj.n),
      obj.a - env.length,
      obj.i,
      obj.o,
      env,
      Interpreter.PENDING_LAMBDA,
      // A payload written before the new uniq was added has none.
      obj.q === undefined ? null : read(obj.q),
      // A payload written before the old index was added has none.
      obj.x ?? null,
    );

    Interpreter.resolveCompiledFun(fun);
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
        $.#maybeRegisterRegexPattern(map, obj.p);

        return map;
      }

      // Records of one type share a definition, looked up by the parts each record carries.
      case "nr": {
        const pairs = read(obj.d);

        const definition = Type.sharedNativeRecordDefinition(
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
        return $.#deserializeReference(obj, version, state);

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

  // Equal refs read in one call become one object. A compiled pattern can be read before the Regex
  // struct that registers it, and has to keep the entry when the struct is gone.
  static #deserializeReference(obj, version, state) {
    const key = `${obj.c}:${obj.i}:${obj.n}`;

    let ref = state.refs.get(key);

    if (ref === undefined) {
      ref = ERTS.copiedReference(
        $.#maybeDeserializeFromString(obj.n, version),
        obj.c,
        obj.i,
      );

      state.refs.set(key, ref);
    }

    return ref;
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

  // The compiled pattern of a Regex struct is rebuilt here under the ref it has
  // on the sender side, when the pattern is first used. It's built from the
  // parsed pattern the struct is sent with. A struct without it, like one the
  // server saved before it sent any, is compiled from its source, which raises
  // on a page without the regex compiler. Registration is skipped when the ref
  // is already known, which makes round-tripped client structs a no-op, unless
  // only this struct has the parsed pattern and the known one isn't built.
  static #maybeRegisterRegexPattern(map, parsed) {
    if (!Type.isStruct(map, "Regex")) return;

    const opts = $.#regexStructField(map, "opts");
    const rePattern = $.#regexStructField(map, "re_pattern");
    const source = $.#regexStructField(map, "source");

    // An exported pattern has no ref, and a struct changed by hand can lack a
    // field
    if (
      opts === undefined ||
      source === undefined ||
      !Type.isRecordTuple(rePattern, "re_pattern", 5)
    ) {
      return;
    }

    const ref = Type.tupleGet(rePattern, 4);

    if (ERTS.regexPatternRegistry.has(ref)) {
      const known = ERTS.regexPatternRegistry.peek(ref);

      // The parsed pattern replaces an entry that has only the source to
      // compile, or that couldn't be built
      const isReplaced =
        parsed !== undefined &&
        (known === null ||
          (known.build !== undefined && known.parsed === undefined));

      if (!isReplaced) return;
    }

    const build = () =>
      parsed === undefined
        ? ERTS.regex.entryFromSource(opts, source)
        : ERTS.regex.entryFromParsed(opts, parsed);

    ERTS.regexPatternRegistry.putUnbuilt(ref, build, parsed);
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
