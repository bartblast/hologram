"use strict";

import Bitstring from "./bitstring.mjs";
import DeepWalk, {MAX_DEPTH} from "./deep_walk.mjs";
import ERTS from "./erts.mjs";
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
Unreleased: a capture of a named function sent to the client is written with the "c" prefix, as it is
for the server, instead of whole.
Unreleased: a Regex struct with a compiled pattern sent to the client is a map with the "p" key, which
holds the parsed pattern as plain JSON (see RegexAstFormat). The key is left out when there is no
parsed pattern, and the client then compiles the pattern from its source.
*/

// The levels after which a value is taken for one that goes on without end. This only catches a value
// with one endless field per object: one with more runs out of memory before it gets that deep.
const MAX_LEVELS = 1_000_000;

// How Object.prototype.toString names the objects JSON.stringify writes as the primitive value they
// wrap, like new Number(1). Unlike instanceof, it works for an object made in another frame.
const PRIMITIVE_WRAPPER_TAGS = new Set([
  "[object BigInt]",
  "[object Boolean]",
  "[object Number]",
  "[object String]",
]);

export default class Serializer {
  static CURRENT_VERSION = 4;

  // Can't use control characters in 0x00-0x1F (0-31) range
  // because they are escaped in JSON and result in multi-byte delimiter.
  // Can't use characters above 0x7F (128) because they mess up transmission encoding.
  // Using \x7F (DEL character) which is practically unused.
  static DELIMITER = "\x7F";

  // Writes the JSON text itself, with no call to JSON.stringify on the whole term, as that overflows
  // the stack on a deeply nested one. What JSON.stringify does with plain JavaScript values is kept:
  // toJSON(), the objects that wrap a primitive value, and which properties of an object are written.
  static serialize(term, destination = "server") {
    const walk = {
      destination: destination,
      // What each toJSON() returned, by the object and then the key it was called with.
      jsonForms: null,
      // The values read from the JavaScript objects and arrays, once the walk is known to be deep.
      nestedKeys: new Map(),
      nestedValues: new Map(),
    };

    const serialized = DeepWalk.fold(
      $._jsonForm(term, "", walk),
      (value, depth, results) => $._write(value, "", depth, results, walk),
      (value) => $.#childrenOf(value, walk),
      MAX_LEVELS,
    );

    return `[${$.CURRENT_VERSION},${serialized}]`;
  }

  // Returns what is written in place of the value: what its toJSON() gives when it has one, like a
  // Date, or the value itself. Each toJSON() result is kept, so a walk that starts over sees the
  // same objects again.
  //
  // This and the method below aren't # methods, as they run for every nested value and the es2021
  // bundle turns a call to a private static method into a checked one.
  static _jsonForm(value, key, walk) {
    const valueType = typeof value;

    if (
      value === null ||
      (valueType !== "object" &&
        valueType !== "function" &&
        valueType !== "bigint") ||
      typeof value.toJSON !== "function"
    ) {
      return value;
    }

    walk.jsonForms ??= new Map();
    let formsByKey = walk.jsonForms.get(value);

    if (formsByKey === undefined) {
      formsByKey = new Map();
      walk.jsonForms.set(value, formsByKey);
    }

    const keyText = String(key);

    if (!formsByKey.has(keyText)) {
      formsByKey.set(keyText, value.toJSON(keyText));
    }

    return formsByKey.get(keyText);
  }

  // Returns the JSON text of a value that _jsonForm() gave. The key is the one the value is under in
  // the JSON array or object it's written to.
  static _write(value, key, depth, results, walk) {
    switch (Type.typeOf(value)) {
      case "anonymous_function":
        if (walk.destination !== "client" || value.capturedModule !== null) {
          return JSON.stringify($.#serializeFunctionCapture(value));
        }

        return value.lambda === null
          ? $.#writeObject(value, depth, results, walk)
          : $.#writeCompiledFunction(value, depth, results, walk);

      case "atom":
        return JSON.stringify("a" + Type.atomToString(value));

      case "bitstring":
        return JSON.stringify(Bitstring.serialize(value));

      case "float": {
        const number = Type.floatToNumber(value);

        // JS prints -0 as "0", which would drop the sign.
        return JSON.stringify(Object.is(number, -0) ? "f-0" : `f${number}`);
      }

      case "integer":
        return `"i${value}"`;

      // The items of an improper list end with its last tail.
      case "list":
        return $.#writeItems(
          Type.isImproperList(value) ? "il" : "l",
          value,
          depth,
          results,
          walk,
        );

      case "map":
        return $.#writeMap(value, depth, results, walk);

      case "native_record":
        return $.#writeNativeRecord(value, depth, results, walk);

      case "pid":
        return JSON.stringify(
          $.#serializeBoxedIdentifier("PID", "p", value, walk.destination),
        );

      case "port":
        return JSON.stringify(
          $.#serializeBoxedIdentifier("port", "o", value, walk.destination),
        );

      case "reference": {
        const node = $.#writeReferenceField(value.node, walk);
        const creation = $.#writeReferenceField(value.creation, walk);

        const idWords = Array.from(value.idWords, (idWord) =>
          $.#writeReferenceField(idWord, walk),
        );

        return `{"t":"r","n":${node},"c":${creation},"i":[${idWords.join(",")}]}`;
      }

      case "tuple":
        return $.#writeItems("t", value, depth, results, walk);
    }

    return $.#writeJsValue(value, key, depth, results, walk);
  }

  // Returns the values _write() goes into from the given value, or null for a value it writes as a
  // whole.
  static #childrenOf(value, walk) {
    switch (Type.typeOf(value)) {
      case "anonymous_function":
        if (walk.destination !== "client" || value.capturedModule !== null) {
          return null;
        }

        return value.lambda === null
          ? $.#objectChildren(value, walk)
          : $.#compiledFunctionChildren(value, walk);

      case "list":
        return Type.listToArray(value).map((item, index) =>
          $._jsonForm(item, index, walk),
        );

      case "map":
        return Type.mapEntries(value).flatMap(([entryKey, entryValue]) => [
          $._jsonForm(entryKey, 0, walk),
          $._jsonForm(entryValue, 1, walk),
        ]);

      case "native_record":
        return Type.nativeRecordValues(value).map((fieldValue) =>
          $._jsonForm(fieldValue, 1, walk),
        );

      case "tuple":
        return $.#nestedValues(value, walk).map((item, index) =>
          $._jsonForm(item, index, walk),
        );

      case undefined:
        return value !== null &&
          typeof value === "object" &&
          !$.#isJsonValueObject(value)
          ? $.#objectChildren(value, walk)
          : null;

      default:
        return null;
    }
  }

  // Returns whether the JavaScript object stands for a single JSON value: it wraps a primitive value
  // or comes from JSON.rawJSON().
  static #isJsonValueObject(object) {
    return (
      PRIMITIVE_WRAPPER_TAGS.has(Object.prototype.toString.call(object)) ||
      JSON.isRawJSON?.(object) === true
    );
  }

  // Returns the keys of a JavaScript object, the ones #nestedValues() read its values under.
  static #nestedKeys(object, walk) {
    $.#nestedValues(object, walk);

    return walk.nestedKeys.get(object);
  }

  // Returns the values a JavaScript object or array holds, read only once in a deep walk: a getter
  // or a proxy can give a new object each time, and the walk knows the objects by identity. An
  // object's keys are kept with its values, as a getter can also change them.
  static #nestedValues(holder, walk) {
    let values = walk.nestedValues.get(holder);

    if (values === undefined) {
      if (Array.isArray(holder)) {
        // By index, not through the array's iterator, as JSON.stringify() reads an array
        values = [];
        const length = holder.length;

        for (let i = 0; i < length; ++i) values.push(holder[i]);
      } else {
        const keys = Object.keys(holder);

        values = keys.map((key) => holder[key]);
        walk.nestedKeys.set(holder, keys);
      }

      walk.nestedValues.set(holder, values);
    }

    return values;
  }

  static #objectChildren(object, walk) {
    const keys = $.#nestedKeys(object, walk);

    return $.#nestedValues(object, walk).map((value, index) =>
      $._jsonForm(value, keys[index], walk),
    );
  }

  // Returns the JSON text of the parsed pattern of a Regex struct, or null for any other map, for a
  // struct without its source or options, as on the server, and for a pattern the page doesn't know.
  // A pattern that came parsed keeps that form, also before it's built. One that came without it has
  // none until it's compiled from its source. That takes the regex compiler, so it's loaded when a
  // pattern is encoded here.
  static #parsedRegexText(map) {
    if (!Type.isStruct(map, "Regex")) return null;

    if (
      !Type.mapHas(map, Type.atom("opts")) ||
      !Type.mapHas(map, Type.atom("source"))
    ) {
      return null;
    }

    const pattern = ERTS.regexPatternRegistry.peekByTerm(
      Type.mapGet(map, Type.atom("re_pattern")),
    );

    if (pattern === null) return null;

    if (pattern.parsed !== undefined) return JSON.stringify(pattern.parsed);

    return pattern.build === undefined
      ? ERTS.regexCompiler.encodeAst(pattern.compiled.ast)
      : null;
  }

  static #raiseUnsupportedTypeError(value) {
    throw new HologramRuntimeError(
      `type "${typeof value}" is not supported by the serializer`,
    );
  }

  static #serializeBoxedIdentifier(typeName, typePrefix, term, destination) {
    if (term.node === NodeTable.CLIENT_NODE && destination === "server") {
      throw new HologramRuntimeError(
        `cannot serialize ${typeName}: origin is client but destination is server`,
      );
    }

    return `${typePrefix}${term.node}${$.DELIMITER}${term.segments.join(",")}`;
  }

  // A capture of a function of the module it's written in, &my_fun/2, is a compiled fun in compiled
  // code, named after that function. The other compiled funs have names like "-my_fun/2-fun-0-", so a
  // "-" alone isn't enough to tell them apart from a function like --/2. A fun whose code the page
  // doesn't hold has no name (see Interpreter.resolveCompiledFun()).
  static #serializeFunctionCapture(term) {
    let module = term.capturedModule;
    let functionName = term.capturedFunction;

    if (
      module === null &&
      term.lambda !== null &&
      term.name !== null &&
      !(term.name.startsWith("-") && term.name.includes("/")) &&
      term.env.length === 0
    ) {
      module = Type.capturedModuleName(term.context.module);
      functionName = term.name;
    }

    if (module === null) {
      throw new HologramRuntimeError(
        "cannot serialize function: not a named function capture",
      );
    }

    return `c${module}${$.DELIMITER}${functionName}${$.DELIMITER}${term.arity}`;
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

  // A compiled fun is written by name, since its lambda is only defined inside its module's code: the
  // deserializer looks the lambda up again. The name is null for a fun whose code the page doesn't
  // hold (see Interpreter.resolveCompiledFun()). The arity, index, old uniq and uniq are raw numbers,
  // and so is the old index, or null (see Type.compiledFunction()). The new uniq is a term (a
  // binary), or null, and the env is a JSON array of terms.
  static #writeCompiledFunction(fun, depth, results, walk) {
    if (depth === MAX_DEPTH) return DeepWalk.cut(fun, results);

    const writeNested = (value, key) =>
      $._write($._jsonForm(value, key, walk), key, depth + 1, results, walk);

    const module = writeNested(fun.context.module, "m");
    const name = writeNested(fun.name, "n");

    const newUniq =
      fun.newUniq === null ? "null" : writeNested(fun.newUniq, "q");

    const arity = $.#writeReferenceField(fun.arity + fun.env.length, walk);
    const index = $.#writeReferenceField(fun.index, walk);

    const oldIndex =
      fun.oldIndex === null
        ? "null"
        : $.#writeReferenceField(fun.oldIndex, walk);

    const oldUniq = $.#writeReferenceField(fun.oldUniq, walk);
    const uniq = $.#writeReferenceField(fun.uniq, walk);
    const env = fun.env.map((item, i) => writeNested(item, i));

    return `{"t":"cf","m":${module},"n":${name},"a":${arity},"i":${index},"x":${oldIndex},"o":${oldUniq},"q":${newUniq},"u":${uniq},"e":[${env.join(",")}]}`;
  }

  // The values #writeCompiledFunction() writes as terms: the module, the name, the new uniq when
  // there is one, then the env items.
  static #compiledFunctionChildren(fun, walk) {
    const children = [
      $._jsonForm(fun.context.module, "", walk),
      $._jsonForm(fun.name, "", walk),
    ];

    if (fun.newUniq !== null) children.push($._jsonForm(fun.newUniq, "", walk));

    fun.env.forEach((item, index) =>
      children.push($._jsonForm(item, index, walk)),
    );

    return children;
  }

  // Writes a list or a tuple.
  static #writeItems(tag, term, depth, results, walk) {
    if (depth === MAX_DEPTH) return DeepWalk.cut(term, results);

    let text = `{"t":"${tag}","d":[`;

    if (tag === "t") {
      // By index, not through the array's iterator, as JSON.stringify() reads an array
      const items = results === null ? term : $.#nestedValues(term, walk);
      const length = items.length;

      for (let index = 0; index < length; ++index) {
        if (index > 0) text += ",";

        text += $._write(
          $._jsonForm(items[index], index, walk),
          index,
          depth + 1,
          results,
          walk,
        );
      }
    } else {
      let index = 0;

      for (const item of Type.listItems(term)) {
        if (index > 0) text += ",";

        text += $._write(
          $._jsonForm(item, index, walk),
          index,
          depth + 1,
          results,
          walk,
        );

        ++index;
      }
    }

    return text + "]}";
  }

  static #writeJsValue(value, key, depth, results, walk) {
    // Cases ordered by expected frequency (most common first)
    switch (typeof value) {
      case "object":
        return value === null || $.#isJsonValueObject(value)
          ? JSON.stringify(value)
          : $.#writeObject(value, depth, results, walk);

      case "number":
        return JSON.stringify(value);

      case "string":
        return JSON.stringify($.#serializeJsString(value, key));

      case "function":
        return JSON.stringify(`u${value}`);

      // A query term a page snapshot holds can carry a boolean or a BigInt as a filter's value. A
      // BigInt past 2^53 is an integer term, written as one. The server reads no plain JavaScript
      // value of these kinds, so one bound there is refused below.
      case "bigint":
        if (walk.destination === "client") return `"n${value}"`;
        break;

      case "boolean":
        if (walk.destination === "client") return String(value);
        break;
    }

    $.#raiseUnsupportedTypeError(value);
  }

  static #writeMap(map, depth, results, walk) {
    if (depth === MAX_DEPTH) return DeepWalk.cut(map, results);

    let text = '{"t":"m","d":[';
    let separator = "[";

    for (const [key, value] of Type.mapEntries(map)) {
      text += separator;
      text += $._write($._jsonForm(key, 0, walk), 0, depth + 1, results, walk);
      text += ",";
      text += $._write(
        $._jsonForm(value, 1, walk),
        1,
        depth + 1,
        results,
        walk,
      );
      text += "]";

      separator = ",[";
    }

    const parsedRegex =
      walk.destination === "client" ? $.#parsedRegexText(map) : null;

    return parsedRegex === null ? `${text}]}` : `${text}],"p":${parsedRegex}}`;
  }

  // The name-value pairs keep the declaration order, which is part of a record's identity.
  static #writeNativeRecord(record, depth, results, walk) {
    if (depth === MAX_DEPTH) return DeepWalk.cut(record, results);

    const writeNested = (value, key) =>
      $._write($._jsonForm(value, key, walk), key, depth + 1, results, walk);

    const fieldNames = Type.nativeRecordFieldNames(record);
    const values = Type.nativeRecordValues(record);

    const module = writeNested(Type.nativeRecordModule(record), "m");
    const name = writeNested(Type.nativeRecordName(record), "n");

    const isExported = writeNested(
      Type.boolean(Type.nativeRecordIsExported(record)),
      "e",
    );

    let text = `{"t":"nr","m":${module},"n":${name},"e":${isExported},"d":[`;

    for (let i = 0; i < fieldNames.length; ++i) {
      if (i > 0) text += ",";

      text += "[";
      text += writeNested(fieldNames[i], 0);
      text += ",";
      text += writeNested(values[i], 1);
      text += "]";
    }

    return text + "]}";
  }

  static #writeObject(object, depth, results, walk) {
    if (depth === MAX_DEPTH) return DeepWalk.cut(object, results);

    const keys =
      results === null ? Object.keys(object) : $.#nestedKeys(object, walk);

    const values = results === null ? null : $.#nestedValues(object, walk);

    let text = "{";

    for (let i = 0; i < keys.length; ++i) {
      const key = keys[i];
      const value = values === null ? object[key] : values[i];

      if (i > 0) text += ",";

      text += JSON.stringify(key);
      text += ":";
      text += $._write(
        $._jsonForm(value, key, walk),
        key,
        depth + 1,
        results,
        walk,
      );
    }

    return text + "}";
  }

  // Writes a number, like the creation or an id word, as it is, without the mark of an integer term.
  // A plain object that only looks like a reference can hold anything in these fields. The walk
  // doesn't go into them, so an object there is refused.
  static #writeReferenceField(value, walk) {
    if (typeof value === "number") return JSON.stringify(value);

    if (typeof value === "object" && value !== null) {
      $.#raiseUnsupportedTypeError(value);
    }

    return $._write(value, "", 0, null, walk);
  }
}

const $ = Serializer;
