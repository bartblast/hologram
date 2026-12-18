"use strict";

import Bitstring from "./bitstring.mjs";
import HologramRuntimeError from "./errors/runtime_error.mjs";
import NodeTable from "./erts/node_table.mjs";
import Type from "./type.mjs";

/*
Serializer Format Changelog

Release 0.7.0: switched to version 3.
Release 0.13.0: switched to version 4 - a bitstring that is a valid string is written as "s" followed
by the string, and a plain JavaScript string as "j" followed by the string. Version 3 wrote every
bitstring as hex and marked a plain JavaScript string with "s".
Unreleased: an improper list is written with the "il" tag, its last tail as the last item. A PID is
written as its node and its id, serial and creation, a port as its node and its id and creation, with
no origin.
Unreleased: a native record is written with the "nr" tag, its fields as name-value pairs in
declaration order.
Unreleased: integers are JavaScript numbers and BigInts, so a plain JavaScript safe integer number
is written with the "i" prefix instead of as a raw JSON number, and a plain BigInt past 2^53 with
the "i" prefix instead of "n" (client) or being refused (server). A reference keeps its creation
and id words as raw JSON numbers.
Unreleased: a tuple is a plain JavaScript array, so a plain JavaScript array is written as a tuple
({"t":"t","d":[...]}), also inside a fun or plain object sent to the client.
Unreleased: a fun of a compiled Erlang module sent to the client is written with the "cf" tag, as
its module, name, total arity, index, old index, old uniq, new uniq, uniq and env, without its code.
*/

export default class Serializer {
  static CURRENT_VERSION = 4;

  // Can't use control characters in 0x00-0x1F (0-31) range
  // because they are escaped in JSON and result in multi-byte delimiter.
  // Can't use characters above 0x7F (128) because they mess up transmission encoding.
  // Using \x7F (DEL character) which is practically unused.
  static DELIMITER = "\x7F";

  static serialize(term, destination = "server") {
    // Objects whose number children are written as raw JSON numbers, not integer terms.
    const rawHolders = new WeakSet();

    // Objects the replacer builds, whose array children are written as raw JSON arrays. A tuple is
    // a plain array, so without this a payload's own "d" array would be wrapped as a tuple again,
    // without end. The check is on the holder, so a term's array is still wrapped wherever it sits.
    const payloads = new WeakSet();

    const serialized = JSON.stringify(term, function (key, value) {
      if (typeof value === "number" && rawHolders.has(this)) {
        return value;
      }

      if (Array.isArray(value) && payloads.has(this)) {
        return value;
      }

      switch (Type.typeOf(value)) {
        case "anonymous_function":
          return $.#serializeBoxedFunction(
            value,
            destination,
            rawHolders,
            payloads,
          );

        case "atom":
          return `a${Type.atomToString(value)}`;

        case "bitstring":
          return Bitstring.serialize(value);

        case "float":
          // JS prints -0 as "0", which would drop the sign.
          return Object.is(Type.floatToNumber(value), -0)
            ? "f-0"
            : `f${Type.floatToNumber(value)}`;

        case "integer":
          return `i${Type.integerToBigInt(value)}`;

        // listToArray gives an improper list's last tail as the last item.
        case "list": {
          const payload = Type.isImproperList(value)
            ? {t: "il", d: Type.listToArray(value)}
            : {t: "l", d: Type.listToArray(value)};

          payloads.add(payload);

          return payload;
        }

        // The entries array holds the [key, value] pairs, written raw.
        case "map": {
          const entries = Type.mapEntries(value);
          const payload = {t: "m", d: entries};

          payloads.add(payload);
          payloads.add(entries);

          return payload;
        }

        // Pairs keep the declaration order, which is part of a record's identity. They're new
        // arrays, so the definition's and the record's own arrays stay untouched.
        case "native_record": {
          const fieldNames = Type.nativeRecordFieldNames(value);
          const values = Type.nativeRecordValues(value);
          const pairs = fieldNames.map((fieldName, index) => [
            fieldName,
            values[index],
          ]);

          const payload = {
            t: "nr",
            m: Type.nativeRecordModule(value),
            n: Type.nativeRecordName(value),
            e: Type.boolean(Type.nativeRecordIsExported(value)),
            d: pairs,
          };

          payloads.add(payload);
          payloads.add(pairs);

          return payload;
        }

        case "pid":
          return $.#serializeBoxedIdentifier("PID", "p", value, destination);

        case "port":
          return $.#serializeBoxedIdentifier("port", "o", value, destination);

        // The creation and the id words are raw numbers, the node goes through the replacer.
        // The id words are copied, so the term's own array never lands in rawHolders.
        case "reference": {
          const idWords = [...value.idWords];
          const payload = {
            t: "r",
            n: value.node,
            c: value.creation,
            i: idWords,
          };

          rawHolders.add(payload);
          rawHolders.add(idWords);
          payloads.add(payload);

          return payload;
        }

        case "tuple": {
          const payload = {t: "t", d: Type.tupleToArray(value)};

          payloads.add(payload);

          return payload;
        }
      }

      const valueType = typeof value;

      if (valueType === "number" || valueType === "object") {
        return value;
      }

      // A query term a page snapshot holds can carry either as a filter's value. A BigInt past 2^53
      // is an integer term, written above. The server reads no plain JavaScript value of these
      // kinds, so one bound there stays refused below.
      if (destination === "client") {
        if (valueType === "bigint") {
          return `n${value}`;
        }

        if (valueType === "boolean") {
          return value;
        }
      }

      // Cases ordered by expected frequency (most common first)
      switch (valueType) {
        case "object":
        case "number":
          return value;

        case "string":
          return $.#serializeJsString(value, key);

        case "function":
          return `u${value}`;
      }

      throw new HologramRuntimeError(
        `type "${valueType}" is not supported by the serializer`,
      );
    });

    return `[${$.CURRENT_VERSION},${serialized}]`;
  }

  // A compiled fun sent to the client is written by name, since its lambda is only defined inside
  // its module's code: the deserializer looks the lambda up again. The name is null for a fun whose
  // code the page doesn't hold (see Interpreter.resolveCompiledFun()). The arity, index, old uniq
  // and uniq are raw numbers, and so is the old index, or null (see Type.compiledFunction()). The new uniq is a term (a binary, or null). The env array is written
  // raw, its items as terms.
  static #serializeBoxedFunction(term, destination, rawHolders, payloads) {
    if (destination === "client") {
      if (term.lambda === null) {
        return term;
      }

      const payload = {
        t: "cf",
        m: term.context.module,
        n: term.name,
        a: term.arity + term.env.length,
        i: term.index,
        x: term.oldIndex,
        o: term.oldUniq,
        q: term.newUniq,
        u: term.uniq,
        e: term.env,
      };

      rawHolders.add(payload);
      payloads.add(payload);

      return payload;
    }

    if (term.capturedModule === null) {
      throw new HologramRuntimeError(
        "cannot serialize function: not a named function capture",
      );
    }

    return `c${term.capturedModule}${$.DELIMITER}${term.capturedFunction}${$.DELIMITER}${term.arity}`;
  }

  static #serializeBoxedIdentifier(typeName, typePrefix, term, destination) {
    if (term.node === NodeTable.CLIENT_NODE && destination === "server") {
      throw new HologramRuntimeError(
        `cannot serialize ${typeName}: origin is client but destination is server`,
      );
    }

    return `${typePrefix}${term.node}${$.DELIMITER}${term.segments.join(",")}`;
  }

  static #serializeJsString(value, key) {
    // Don't add prefix for the type marker in serialized boxed collection types
    if (
      key === "t" &&
      (value === "cf" ||
        value === "il" ||
        value === "l" ||
        value === "m" ||
        value === "nr" ||
        value === "r" ||
        value === "t")
    ) {
      return value;
    }

    return `j${value}`;
  }
}

const $ = Serializer;
