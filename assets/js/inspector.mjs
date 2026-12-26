"use strict";

import Bitstring from "./bitstring.mjs";
import DeepWalk, {MAX_DEPTH} from "./deep_walk.mjs";
import ErlangTermPrinter from "./erlang_term_printer.mjs";
import Interpreter from "./interpreter.mjs";
import NodeTable from "./erts/node_table.mjs";
import Type from "./type.mjs";
import Utils from "./utils.mjs";

// The import cycle interpreter -> inspector -> interpreter is safe because no top-level code in
// either file calls the other.

// An atom whose name matches is an alias. It mirrors Macro's valid_alias?/1: "Elixir" followed by
// dot-separated segments, each starting with an uppercase letter.
const ALIAS_REGEX = /^Elixir(\.[A-Z][a-zA-Z0-9_]*)*$/;

// The characters printable text shows as an escape sequence instead of itself:
// the control characters that have a letter escape, and the quote and backslash
// that would otherwise close or escape the literal. Anything the regex below
// matches without an entry here is invisible and renders as \uXXXX.
const TEXT_ESCAPES = {
  7: "\\a",
  8: "\\b",
  9: "\\t",
  10: "\\n",
  11: "\\v",
  12: "\\f",
  13: "\\r",
  27: "\\e",
  34: '\\"',
  92: "\\\\",
  127: "\\d",
};

// What printable text doesn't spell as itself: the characters above, the
// invisible codepoints - spaces other than the plain one, joiners, direction
// marks and annotation controls, which String.printable?/2 still accepts - and
// the interpolation opener, matched as a pair since a "#" alone stands for
// itself.
const TEXT_ESCAPE_REGEX =
  // The control characters are matched on purpose, and every codepoint below
  // is written as an escape - so the pair the character class rule reads as one
  // combined character is two that the text really holds.
  // eslint-disable-next-line no-control-regex, no-misleading-character-class
  /#\{|[\x07-\x0D\x1B"\\\x7F\u00A0\u034F\u061C\u2000-\u200F\u2028-\u202E\u205F-\u2064\u2066-\u2069\uFEFF\uFFF9-\uFFFC]/g;

// Prints terms the way Kernel.inspect/2 does.
export default class Inspector {
  // TODO: use String.Chars (to_string/1) protocol for structs
  // TODO: implement opts param
  static inspect(term, opts) {
    switch (Type.typeOf(term)) {
      case "list":
      case "map":
      case "tuple":
        return DeepWalk.fold(
          term,
          (nested, depth, results) =>
            Inspector._inspectStep(nested, depth, results, opts),
          Inspector.#inspectedChildrenOf,
        );

      // The other terms have nothing to walk, so they're spared its cost
      default:
        return Inspector._inspectStep(term, 0, null, opts);
    }
  }

  static inspectAtom(term, _opts) {
    const atomStr = Type.atomToString(term);

    if (Type.isBoolean(term) || Type.isNil(term)) {
      return atomStr;
    }

    // An alias drops its "Elixir." prefix, unless what follows is Elixir
    // itself - the prefix is then what tells :"Elixir.Elixir" from :Elixir.
    if (ALIAS_REGEX.test(atomStr)) {
      const isElixirItself =
        atomStr === "Elixir" ||
        atomStr === "Elixir.Elixir" ||
        atomStr.startsWith("Elixir.Elixir.");

      return isElixirItself ? atomStr : Interpreter.moduleExName(term);
    }

    return Interpreter.inspectAtomAs("literal", atomStr);
  }

  // It runs for every nested term. It isn't a # method, as the es2021 bundle turns a call to a
  // private static method into a checked one.
  static _inspectStep(term, depth, results, opts) {
    // Cases ordered by expected frequency (most common first)
    switch (Type.typeOf(term)) {
      case "atom":
        return Inspector.inspectAtom(term, opts);

      case "map":
        if (depth === MAX_DEPTH) return DeepWalk.cut(term, results);

        return Inspector.#inspectMap(term, depth, results, opts);

      case "bitstring":
        return Inspector.#inspectBitstring(term, opts);

      case "list":
        if (depth === MAX_DEPTH && !Type.isEmptyList(term)) {
          return DeepWalk.cut(term, results);
        }

        return Inspector.#inspectList(term, depth, results, opts);

      case "integer":
        return Type.integerToBigInt(term).toString();

      case "tuple":
        if (depth === MAX_DEPTH) return DeepWalk.cut(term, results);

        return Inspector.#inspectTuple(term, depth, results, opts);

      case "anonymous_function":
        return Inspector.#inspectAnonymousFunction(term, opts);

      case "float":
        return Inspector.#inspectFloat(term, opts);

      case "pid":
        return Inspector.#inspectPid(term, opts);

      case "reference":
        return Inspector.#inspectReference(term, opts);

      case "port":
        return Inspector.#inspectPort(term, opts);

      // Elixir prints a native record in Erlang syntax, with :io_lib.format("~p", [record]).
      case "native_record":
        return ErlangTermPrinter.print(term);

      default:
        return Inspector.#inspectUnboxed(term);
    }
  }

  // Spells printable text the way a string or charlist literal does: the
  // characters that stand for themselves as they are, the rest as escapes.
  static #escapeText(text) {
    return text.replace(TEXT_ESCAPE_REGEX, (match) => {
      if (match === "#{") {
        return "\\#{";
      }

      const codePoint = match.codePointAt(0);

      return (
        TEXT_ESCAPES[codePoint] ??
        `\\u${codePoint.toString(16).toUpperCase().padStart(4, "0")}`
      );
    });
  }

  static #inspectAnonymousFunction(term, _opts) {
    if (term.capturedModule) {
      return `&${term.capturedModule}.${term.capturedFunction}/${term.arity}`;
    }

    if (term.lambda !== null) {
      Interpreter.resolveCompiledFun(term);

      const place = Interpreter.compiledFunctionPlace(term);
      return `#Function<${term.index}.${term.oldUniq}/${term.arity} in ${place}>`;
    }

    const moduleName = Interpreter.moduleExName(term.context.module);

    // The two numbers are the fun's index and the uniq of the code it was
    // defined in, taken from the same source :erlang.fun_info/1 reports them.
    const id = `${term.uniq}.${term.uniq}`;

    const definition = Interpreter.anonymousFunctionDefinition(term);

    return `#Function<${id}/${term.arity} in ${moduleName}${definition}>`;
  }

  static #inspectBitstring(term, _opts) {
    if (Bitstring.isPrintableText(term)) {
      return `"${Inspector.#escapeText(Bitstring.cachedText(term))}"`;
    }

    const bytes = Bitstring.toBytes(term);
    const leftoverBitCount = Bitstring.leftoverBitCount(term);

    if (leftoverBitCount === 0) {
      return `<<${bytes.join(", ")}>>`;
    }

    const leftoverBitsValue = bytes.at(-1) >>> (8 - leftoverBitCount);
    const leftoverBitsStr = `${leftoverBitsValue}::size(${leftoverBitCount}`;

    if (bytes.length > 1) {
      return `<<${bytes.slice(0, -1).join(", ")}, ${leftoverBitsStr})>>`;
    }

    return `<<${leftoverBitsStr})>>`;
  }

  // Returns the terms _inspectStep() goes into from the given term, or null for a term it prints as
  // a whole. A keyword list doesn't show its tuples, so their keys and values count as its items.
  static #inspectedChildrenOf(term) {
    switch (Type.typeOf(term)) {
      case "anonymous_function":
      case "native_record":
        return null;

      case "list":
        return Inspector.#isPrintedAsKeywordList(term)
          ? Type.listToArray(term).flatMap((item) => Type.tupleToArray(item))
          : DeepWalk.childrenOf(term);

      // A range shows only these fields, and its step only when #inspectRange() does, so a field
      // it doesn't show is never inspected
      case "map": {
        if (!Type.isRange(term)) return DeepWalk.childrenOf(term);

        const children = ["first", "last"]
          .map((name) => Type.atom(name))
          .filter((key) => Type.mapHas(term, key))
          .map((key) => Type.mapGet(term, key));

        const stepKey = Type.atom("step");

        if (
          Type.mapHas(term, stepKey) &&
          Type.integerToNumber(Type.mapGet(term, stepKey)) > 1
        ) {
          children.push(Type.mapGet(term, stepKey));
        }

        return children;
      }

      default:
        return DeepWalk.childrenOf(term);
    }
  }

  // Mirrors Elixir's Inspect.Float: whole floats from 1.0 up to (not including)
  // 1.0e16 print as their integer digits plus ".0", the rest as the shortest
  // round-tripping form. No float term holds Infinity or NaN: JS interop boxes
  // them as native values, and arithmetic and float segments refuse them. The
  // branch for them only keeps a value from a runtime bug printable, as
  // JavaScript writes it.
  // Deps: [:erlang.float_to_binary/2]
  static #inspectFloat(term, _opts) {
    const value = Type.floatToNumber(term);

    if (!Number.isFinite(value)) {
      return String(value);
    }

    const abs = Math.abs(value);

    if (abs >= 1 && abs < 1e16 && Number.isInteger(value)) {
      return BigInt(value).toString() + ".0";
    }

    return Bitstring.toText(
      Erlang["float_to_binary/2"](term, Type.list([Type.atom("short")])),
    );
  }

  // The texts are put together with +=, as join() would copy the nested text again at every level.
  static #inspectItems(items, depth, results, opts) {
    let text = "";

    for (const item of items) {
      if (text !== "") text += ", ";
      text += Inspector._inspectStep(item, depth + 1, results, opts);
    }

    return text;
  }

  // The keys and values count as nested directly in the list, see #inspectedChildrenOf().
  static #inspectKeywordList(term, depth, results, opts) {
    let text = "";

    for (const item of Type.listItems(term)) {
      const [key, value] = Type.tupleToArray(item);

      if (text !== "") text += ", ";

      text +=
        Interpreter.inspectAtomAs("key", Type.atomToString(key)) +
        " " +
        Inspector._inspectStep(value, depth + 1, results, opts);
    }

    return `[${text}]`;
  }

  static #inspectList(term, depth, results, opts) {
    if (Inspector.#isPrintableCharlist(term)) {
      const text = Array.from(Type.listItems(term), (item) =>
        String.fromCodePoint(Type.integerToNumber(item)),
      ).join("");

      return `~c"${Inspector.#escapeText(text)}"`;
    }

    if (Inspector.#isPrintedAsKeywordList(term)) {
      return Inspector.#inspectKeywordList(term, depth, results, opts);
    }

    if (Type.isProperList(term)) {
      return `[${Inspector.#inspectItems(Type.listItems(term), depth, results, opts)}]`;
    }

    const items = Type.listToArray(term);

    const headsText = Inspector.#inspectItems(
      items.slice(0, -1),
      depth,
      results,
      opts,
    );

    const tailText = Inspector._inspectStep(
      items.at(-1),
      depth + 1,
      results,
      opts,
    );

    return `[${headsText} | ${tailText}]`;
  }

  // TODO: inspect structs
  // Deps: [:lists.sort/1]
  static #inspectMap(term, depth, results, opts) {
    if (Type.isRange(term)) {
      return Inspector.#inspectRange(term, depth, results, opts);
    }

    const optCustomOptions =
      Interpreter.accessKeywordListElement(opts, Type.atom("custom_options")) ||
      Type.keywordList();

    const optSortMaps =
      Interpreter.accessKeywordListElement(
        optCustomOptions,
        Type.atom("sort_maps"),
      ) || Type.boolean(false);

    // The sorted pairs stay an array: a map rebuilt from them wouldn't keep
    // their order.
    const pairs = Type.isTrue(optSortMaps)
      ? Array.from(
          Type.listItems(
            Erlang_Lists["sort/1"](
              Type.list(Type.mapEntries(term).map((pair) => Type.tuple(pair))),
            ),
          ),
          (tuple) => Type.tupleToArray(tuple),
        )
      : Type.mapEntries(term);

    const isAtomKeyMap = Inspector.#isAtomKeyMapPairs(pairs);

    let itemsStr = "";

    for (const [key, value] of pairs) {
      if (itemsStr !== "") itemsStr += ", ";

      itemsStr += isAtomKeyMap
        ? Interpreter.inspectAtomAs("key", Type.atomToString(key)) + " "
        : Inspector._inspectStep(key, depth + 1, results, opts) + " => ";

      itemsStr += Inspector._inspectStep(value, depth + 1, results, opts);
    }

    return "%{" + itemsStr + "}";
  }

  static #inspectPid(term, _opts) {
    const [id, serial, creation] = term.segments;

    const localIncarnationId = NodeTable.getLocalIncarnationId(
      term.node,
      creation,
    );

    return `#PID<${localIncarnationId}.${id}.${serial}>`;
  }

  static #inspectPort(term, _opts) {
    const [id, creation] = term.segments;

    const localIncarnationId = NodeTable.getLocalIncarnationId(
      term.node,
      creation,
    );

    return `#Port<${localIncarnationId}.${id}>`;
  }

  // Deps: [:maps.get/2]
  static #inspectRange(term, depth, results, opts) {
    const first = Erlang_Maps["get/2"](Type.atom("first"), term);
    const last = Erlang_Maps["get/2"](Type.atom("last"), term);
    const step = Erlang_Maps["get/2"](Type.atom("step"), term);

    const inspectNested = (nested) =>
      Inspector._inspectStep(nested, depth + 1, results, opts);

    const stepStr =
      Type.integerToNumber(step) > 1 ? `//${inspectNested(step)}` : "";

    return `${inspectNested(first)}..${inspectNested(last)}${stepStr}`;
  }

  static #inspectReference(term, _opts) {
    const localIncarnationId = NodeTable.getLocalIncarnationId(
      term.node,
      term.creation,
    );

    return `#Reference<${localIncarnationId}.${term.idWords.toReversed().join(".")}>`;
  }

  static #inspectTuple(term, depth, results, opts) {
    return `{${Inspector.#inspectItems(Type.tupleToArray(term), depth, results, opts)}}`;
  }

  // A value no boxed type describes - a query term, which the query stages
  // build as a plain object, passed where something else goes - prints as its
  // JSON, so a message names what it was handed rather than "undefined", a
  // BigInt as its digits. JSON answers undefined for a function, a symbol or
  // undefined, which print as String spells them, and throws on a cycle, which
  // prints as its object tag ("[object Object]") - neither may lose the message
  // being built.
  static #inspectUnboxed(term) {
    try {
      return Utils.stringify(term) ?? String(term);
    } catch {
      return Object.prototype.toString.call(term);
    }
  }

  // Mirrors Inspect.List.keyword?/1: an alias key keeps the whole map in the
  // "key => value" form, since Foo: would read as the atom :Foo, not Foo.
  static #isAtomKeyMapPairs(pairs) {
    for (const [key, _value] of pairs) {
      if (!Type.isAtom(key) || Type.isAlias(key)) {
        return false;
      }
    }

    return true;
  }

  // Mirrors List.ascii_printable?/1 on a proper, nonempty list: 7..13 are the
  // characters "\a\b\t\n\v\f\r", 27 is "\e", and 32..126 are the printable
  // ASCII ones. Such a list is what Elixir shows as a charlist.
  static #isPrintableCharlist(term) {
    if (!Type.isProperList(term) || Type.isEmptyList(term)) {
      return false;
    }

    for (const item of Type.listItems(term)) {
      if (!Type.isInteger(item)) {
        return false;
      }

      const value = Type.integerToBigInt(item);

      if (!(
        (value >= 7n && value <= 13n) ||
        value === 27n ||
        (value >= 32n && value <= 126n)
      )) {
        return false;
      }
    }

    return true;
  }

  // Mirrors Inspect.List.keyword?/1 on a nonempty list: an alias key keeps the whole list in the
  // "{key, value}" form, since Foo: would read as the atom :Foo, not Foo.
  static #isPrintedAsKeywordList(term) {
    if (Type.isEmptyList(term) || !Type.isKeywordList(term)) {
      return false;
    }

    for (const item of Type.listItems(term)) {
      if (Type.isAlias(Type.tupleGet(item, 0))) {
        return false;
      }
    }

    return true;
  }
}
