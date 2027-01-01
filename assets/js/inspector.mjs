"use strict";

import Bitstring from "./bitstring.mjs";
import CallStack from "./erts/call_stack.mjs";
import Config from "./config.mjs";
import ErlangTermPrinter from "./erlang_term_printer.mjs";
import ERTS from "./erts.mjs";
import HologramBoxedError from "./errors/boxed_error.mjs";
import HologramInterpreterError from "./errors/interpreter_error.mjs";
import InspectAlgebra from "./inspect_algebra.mjs";
import Interpreter from "./interpreter.mjs";
import NodeTable from "./erts/node_table.mjs";
import Type from "./type.mjs";
import Utils from "./utils.mjs";

// The import cycle interpreter -> inspector -> interpreter is safe because no top-level code in
// either file calls the other.

// An atom whose name matches is an alias. It mirrors Macro's valid_alias?/1: "Elixir" followed by
// dot-separated segments, each starting with an uppercase letter.
const ALIAS_REGEX = /^Elixir(\.[A-Z][a-zA-Z0-9_]*)*$/;

// The default of the printable_limit option, the same in every supported Elixir version.
const DEFAULT_PRINTABLE_LIMIT = 4096;

// The functions that color the delimiters of a container on the server, by the color key.
const DELIMITER_COLORERS = {
  list: {module: "Inspect.List", function: "inspect", arityOrArgs: 2},
  map: {module: "Inspect.Map", function: "map_container_doc", arityOrArgs: 4},
  tuple: {module: "Inspect.Tuple", function: "inspect", arityOrArgs: 2},
};

// The options the documents are built with, by their names in Elixir.
const DOC_OPTION_NAMES = [
  "base",
  "binaries",
  "char_lists",
  "charlists",
  "custom_options",
  "inspect_fun",
  "limit",
  "printable_limit",
  "structs",
  "syntax_colors",
];

// The type of the terms each Inspect implementation of a built-in type takes, as Type.typeOf() gives it.
const IMPL_TERM_TYPES = {
  "Inspect.Atom": "atom",
  "Inspect.BitString": "bitstring",
  "Inspect.Float": "float",
  "Inspect.Function": "anonymous_function",
  "Inspect.Integer": "integer",
  "Inspect.List": "list",
  "Inspect.Map": "map",
  "Inspect.PID": "pid",
  "Inspect.Port": "port",
  "Inspect.Reference": "reference",
  "Inspect.Tuple": "tuple",
};

// The name concat/2 of Inspect.Algebra has in errors where the Erlang compiler inlined it.
const INLINED_CONCAT = "-inlined-concat/2-";

// The process dictionary key that is set while a struct is printed for the text of an Inspect.Error.
const INSPECT_TRAP = "inspect_trap";

// The radix and the prefix of each value of the base option.
const INTEGER_BASES = new Map([
  ["binary", {prefix: "0b", radix: 2}],
  ["decimal", {prefix: "", radix: 10}],
  ["hex", {prefix: "0x", radix: 16}],
  ["octal", {prefix: "0o", radix: 8}],
]);

// The messages of the errors that the JS engines throw when the JS stack runs out, by the name of the
// error: V8's and Safari's, which ends with a dot, and Firefox's.
const STACK_OVERFLOW_MESSAGES = {
  InternalError: ["too much recursion"],
  RangeError: [
    "Maximum call stack size exceeded",
    "Maximum call stack size exceeded.",
  ],
};

// The function of the server that prints a struct with its implementation, as [module, name, arity].
const STRUCT_PRINTER = ["Inspect.Algebra", "to_doc_with_opts", 2];

// The characters with a short escape sequence: null, the control characters that
// have a letter escape, and the quote and backslash that would otherwise close
// or escape the literal.
const TEXT_ESCAPES = {
  0: "\\0",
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

// What text doesn't spell as itself: the characters above, the ones that aren't
// printable, the invisible codepoints - spaces other than the plain one,
// joiners, direction marks and annotation controls, which String.printable?/2
// still accepts - and the interpolation opener, matched as a pair since a "#"
// alone stands for itself.
const TEXT_ESCAPE_REGEX =
  // The control characters are matched on purpose, and every codepoint below
  // is written as an escape - so the pair the character class rule reads as one
  // combined character is two that the text really holds.
  // eslint-disable-next-line no-control-regex, no-misleading-character-class
  /#\{|[\x00-\x1F"\\\x7F-\u00A0\u034F\u061C\u2000-\u200F\u2028-\u202E\u205F-\u2064\u2066-\u2069\uFEFF\uFFF9-\uFFFC\uFFFE\uFFFF]/g;

// What counts as one character against the printable limit of a string: the interpolation opener or
// a code point.
const TEXT_UNIT_REGEX = /#\{|./gsu;

// Prints terms the way Kernel.inspect/2 and IO.inspect/3 do: the built-in types and queries with the
// code below, and any other struct with its Inspect implementation, which is compiled code.
export default class Inspector {
  // Converts a query term, the plain object the query stages build, to the boxed struct it prints
  // as. It returns null for an object that isn't one. The data layer sets it, as an app with no
  // data model has no query terms and ships no code for them.
  static structFromQueryTerm = null;

  // Whether the inspect() call under way prints with a custom inspect_fun, given in its options or
  // installed by an implementation in the options it gave back.
  static #isFunCustom = false;

  // Returns what the Inspect implementation of the structs without one of their own gives. Like
  // Elixir 1.20, which takes any other term for a native record, it prints the term in Erlang syntax,
  // as the bytes of :io_lib.format("~p", [term]). Elixir 1.19 raises for such a term.
  // Based on Inspect.Any.inspect/2, which reads the fields from __info__/1 of the type's module
  // Deps: [Inspect.Map.inspect_as_struct/4]
  static anyImplResult(term, opts) {
    const struct = Inspector.#hasStructModule(term)
      ? term
      : Inspector.#queryStruct(term);

    if (struct === null) {
      // No server term is like a value without a boxed type
      if (Type.typeOf(term) === undefined) {
        Interpreter.raiseFunctionClauseError("Inspect.Any", "inspect", 2, [
          term,
          Inspector.boxedTerm(opts),
        ]);
      }

      const byteText = ErlangTermPrinter.printAfter("", term);

      return Bitstring.fromBytes(
        Uint8Array.from(byteText, (char) => char.charCodeAt(0)),
      );
    }

    const module = Type.mapGet(struct, Type.atom("__struct__"));
    const fieldNames = ERTS.structFieldNames(module);

    if (fieldNames === null) {
      Interpreter.raiseUndefinedFunctionError(module, "__info__", [
        Type.atom("struct"),
      ]);
    }

    const infos = fieldNames
      .filter((name) => name !== "__exception__")
      .map((name) => Type.map([[Type.atom("field"), Type.atom(name)]]));

    return globalThis.Elixir_Inspect_Map["inspect_as_struct/4"](
      struct,
      Type.bitstring(Inspector.inspectAtom(module)),
      Type.list(infos),
      opts,
    );
  }

  // Returns the term as the server has it: a query term as its boxed struct, and any other term as it is.
  // A query term that can't be converted comes back as it is too, see #queryStruct().
  static boxedTerm(term) {
    return Inspector.#queryStruct(term) ?? term;
  }

  // Returns the document in the color the boxed options give for the key, or the document itself when
  // they give none.
  // Based on Inspect.Algebra.color_doc/3
  static colorDoc(doc, key, opts) {
    return Inspector.#colorDoc(doc, key, Inspector.#unboxOptions(opts));
  }

  // Joins the documents, and raises the error of the server when one of them isn't a document. The last
  // one isn't checked.
  // Based on Inspect.Algebra.concat/1
  static concatDocs(docs) {
    return docs.reduceRight((right, left) => {
      if (!InspectAlgebra.isDoc(left)) {
        Inspector.#raiseInvalidDoc("concat", [left, right]);
      }

      return InspectAlgebra.concat(left, right);
    });
  }

  // Spells text the way a string or charlist literal does: the characters that
  // stand for themselves as they are, the rest as escapes.
  static escapeText(text) {
    return text.replace(TEXT_ESCAPE_REGEX, (match) => {
      if (match === "#{") {
        return "\\#{";
      }

      const codePoint = match.codePointAt(0);
      const shortEscape = TEXT_ESCAPES[codePoint];

      if (shortEscape !== undefined) return shortEscape;

      // The no-break space is the first of the invisible characters
      if (codePoint < 0xa0) return Inspector.#escapeByte(codePoint);

      const hex = codePoint.toString(16).toUpperCase().padStart(4, "0");

      return Bitstring.isPrintableCodePoint(codePoint)
        ? `\\u${hex}`
        : `\\x{${hex}}`;
    });
  }

  // Returns what the Inspect implementation of floats gives, which is only a document. It takes the
  // integers that print like a whole float too, with all their digits.
  // Based on Inspect.Float.inspect/2
  static floatImplResult(term, opts) {
    const options = Inspector.#unboxOptions(opts);

    if (!Type.isInteger(term)) {
      Inspector.#assertImplTerm("Inspect.Float", term, options);

      return Inspector.#leafDoc(term, options);
    }

    const value = Type.integerToBigInt(term);
    const abs = value < 0n ? -value : value;

    if (abs < 1n || abs >= 10_000_000_000_000_000n) {
      Inspector.#raiseBadarg("float_to_list", [
        term,
        Type.list([Type.atom("short")]),
      ]);
    }

    return Inspector.#colorDoc(Type.bitstring(`${value}.0`), "number", options);
  }

  // Whether terms are printed with a function set with Inspect.Opts.default_inspect_fun/1 when the
  // inspect_fun option isn't given.
  static hasCustomDefaultFun() {
    return !Inspector.#isProtocolFun(Inspector.#defaultInspectFun());
  }

  // Returns what the Inspect implementation of a built-in type, the module with the given name, gives
  // for a term of its type: a document, or a tuple of it and the options left for what comes next. Floats
  // and maps have functions of their own.
  static implResult(moduleName, term, opts) {
    const options = Inspector.#unboxOptions(opts);
    Inspector.#assertImplTerm(moduleName, term, options);

    return Inspector.#boxImplResult(Inspector.#termDoc(term, options, true));
  }

  // Returns what the Inspect implementation of a type that doesn't read the options gives.
  static implResultWithoutOpts(moduleName, term) {
    Inspector.#assertImplTerm(moduleName, term);

    return Inspector.#leafDoc(term, {syntaxColors: null});
  }

  // TODO: use String.Chars (to_string/1) protocol for structs
  // Kernel.inspect/2 follows the width option only with pretty, and IO.inspect/3 always does, whatever
  // pretty is.
  static inspect(term, opts, followsWidthAlways = false) {
    const options = Inspector.#parseOptions(opts, followsWidthAlways);

    // A custom inspect_fun is called for each nested term, so printing without structs could run out of
    // the stack too. When the fun calls inspect() itself, each call would print again, and the time would
    // double with each level. Printing without the fun could show data that it hides. So the RangeError
    // is let through, also when the fun came from the options that an implementation gave back.
    const wasFunCustom = Inspector.#isFunCustom;
    Inspector.#isFunCustom = options.customFun !== null;

    try {
      return Inspector.#printWithinStack(
        (isWithoutStructs) =>
          Inspector.#termText(
            term,
            isWithoutStructs ? Inspector.#withoutStructs(options) : options,
          ),
        () => !Inspector.#isFunCustom,
      );
    } finally {
      Inspector.#isFunCustom = wasFunCustom;
    }
  }

  static inspectAtom(term) {
    const atomStr = Type.atomToString(term);

    if (Type.isBoolean(term) || Type.isNil(term)) {
      return atomStr;
    }

    // An alias drops its "Elixir." prefix, unless what follows is Elixir
    // itself - the prefix is then what tells :"Elixir.Elixir" from :Elixir.
    if (Inspector.isAliasName(atomStr)) {
      const isElixirItself =
        atomStr === "Elixir" ||
        atomStr === "Elixir.Elixir" ||
        atomStr.startsWith("Elixir.Elixir.");

      return isElixirItself ? atomStr : Interpreter.moduleExName(term);
    }

    return Interpreter.inspectAtomAs("literal", atomStr);
  }

  static isAliasName(name) {
    return ALIAS_REGEX.test(name);
  }

  // Returns what the Inspect implementation of maps gives. It prints a struct as a map too.
  static mapImplResult(term, opts) {
    const options = Inspector.#unboxOptions(opts);
    const map = Inspector.boxedTerm(term);
    Inspector.#assertImplTerm("Inspect.Map", map, options);

    return Inspector.#boxImplResult(
      Inspector.#buildDoc(Inspector.#plainMapDoc(map, options.limit, options)),
    );
  }

  // Returns what the Inspect implementation of queries gives, which is only a document.
  static queryImplResult(term, opts) {
    const options = Inspector.#unboxOptions(opts);
    const struct = Inspector.boxedTerm(term);

    return Inspector.#buildDoc(
      Inspector.#queryDoc(struct, options.limit, options),
    ).doc;
  }

  // Returns the document of a term and the options left for what comes next, both boxed.
  // Based on Inspect.Algebra.to_doc_with_opts/2
  static toDocWithOpts(term, opts) {
    const result = Inspector.#termDoc(term, Inspector.#unboxOptions(opts));

    return {
      doc: result.doc,
      opts: Inspector.#putLimit(result.limit, result.options),
    };
  }

  // Raises the error of the server when the term isn't of the type that the Inspect implementation with
  // the given module name takes: the one of the first function there that refuses the term. What the
  // options make raise before that function raises here first too. The implementations that don't read
  // the options pass none.
  static #assertImplTerm(moduleName, term, options = null) {
    if (Type.typeOf(term) === IMPL_TERM_TYPES[moduleName]) return;

    const refusedTerm = Inspector.boxedTerm(term);

    switch (moduleName) {
      case "Inspect.Atom":
        return Interpreter.raiseFunctionClauseError(
          "Macro",
          "inspect_atom",
          3,
          [Type.atom("literal"), refusedTerm, Type.list()],
          {function: "inspect", arityOrArgs: 2},
        );

      // The frame of each_bit/3, which is between the two for bit_size/1, is left out
      case "Inspect.BitString":
        Inspector.#leftBitstringDelimiter(refusedTerm, options);

        return Inspector.#raiseBadarg(
          options.limit === 0 ? "byte_size" : "bit_size",
          [refusedTerm],
          "inspect_bitstring",
        );

      case "Inspect.Float":
        return Inspector.#raiseBadarg("abs", [refusedTerm]);

      case "Inspect.Function":
        return Inspector.#raiseBadarg("fun_info", [refusedTerm]);

      case "Inspect.Integer":
        return Inspector.#raiseBadarg("integer_to_binary", [
          refusedTerm,
          Type.integer(
            Inspector.#integerBase(Inspector.#baseValue(refusedTerm, options))
              .radix,
          ),
        ]);

      case "Inspect.List":
        return Inspector.#raiseNotList(refusedTerm, options);

      case "Inspect.Map":
        Inspector.#sortMapsValue(options);

        return Interpreter.raiseBifError(
          ["badmap", refusedTerm],
          "maps",
          "to_list",
          [refusedTerm],
          undefined,
          null,
          {function: "inspect_as_map", arityOrArgs: 2},
        );

      case "Inspect.PID":
        return Inspector.#raiseBadarg("pid_to_list", [refusedTerm]);

      case "Inspect.Port":
        return Inspector.#raiseBadarg("port_to_list", [refusedTerm]);

      case "Inspect.Reference":
        return Inspector.#raiseBadarg("ref_to_list", [refusedTerm]);

      case "Inspect.Tuple":
        Inspector.#containerDelimiters("{", "}", "tuple", options);

        return Inspector.#raiseBadarg("tuple_to_list", [refusedTerm]);
    }
  }

  // Raises the error of the server for two items of a container when one of them isn't a document.
  static #assertJoinable(left, right, isFlex, separator) {
    if (!InspectAlgebra.isDoc(left)) {
      Inspector.#raiseInvalidDoc(INLINED_CONCAT, [left, separator]);
    }

    if (!InspectAlgebra.isDoc(right)) {
      Inspector.#raiseInvalidDoc(INLINED_CONCAT, [
        InspectAlgebra.breakDoc(" ", isFlex ? "flex" : "strict"),
        right,
      ]);
    }
  }

  // Raises the error of the server, which subtracts from the limit without checking it first.
  static #assertNumericLimit(limit) {
    if (typeof limit !== "number") {
      Interpreter.raiseBifError("badarith", "erlang", "-", [
        limit,
        Type.integer(1),
      ]);
    }
  }

  // Based on Inspect.Atom.color_key/1
  static #atomColorKey(term) {
    if (Type.isBoolean(term)) return "boolean";

    return Type.isNil(term) ? "nil" : "atom";
  }

  // The separator is the document between the key and the value.
  // Based on Inspect.Map.to_assoc/3
  static *#assocItemDoc([key, value], separator, limit, options) {
    const keyResult = yield {term: key, limit, options};

    const valueResult = yield {
      term: value,
      limit: keyResult.limit,
      options: keyResult.options,
    };

    if (Inspector.#isInvalidDoc(keyResult)) {
      Inspector.#raiseInvalidDoc("concat", [keyResult.doc, separator]);
    }

    const keyDoc = InspectAlgebra.concat(keyResult.doc, separator);

    if (Inspector.#isInvalidDoc(valueResult)) {
      Inspector.#raiseInvalidDoc("concat", [keyDoc, valueResult.doc]);
    }

    return {
      doc: InspectAlgebra.concat(keyDoc, valueResult.doc),
      limit: valueResult.limit,
      options: valueResult.options,
    };
  }

  // Returns the value of the base option, which the implementation of integers reads in its clause head.
  // The integer is boxed.
  // Based on Inspect.Integer.inspect/2
  static #baseValue(integer, {base, opts}) {
    if (base === undefined) {
      Interpreter.raiseFunctionClauseError("Inspect.Integer", "inspect", 2, [
        integer,
        opts,
      ]);
    }

    return base;
  }

  // Returns the document of a bitstring with what is left of the limit. A string takes nothing of
  // the limit, the bytes of any other bitstring count against it.
  // Based on Inspect.BitString.inspect/2
  static #bitstringDoc(term, limit, options) {
    if (Inspector.#isPrintedAsString(term, options)) {
      return {
        doc: Inspector.#colorDoc(
          Type.bitstring(Inspector.#stringText(term, options)),
          "string",
          options,
        ),
        limit,
        options,
        isDocOnly: true,
      };
    }

    if (Bitstring.isEmpty(term)) {
      return {
        doc: Inspector.#colorDoc(Type.bitstring("<<>>"), "binary", options),
        limit,
        options,
        isDocOnly: true,
      };
    }

    // Elixir colors both before the bytes, so a refused color for them raises first
    const left = Inspector.#leftBitstringDelimiter(term, options);
    const right = Inspector.#colorDoc(Type.bitstring(">>"), "binary", options);

    const bytes = Bitstring.toBytes(term);

    // Elixir counts the limit down to exactly 0, which a negative limit or a float never gets to
    const isCut = Number.isInteger(limit) && limit >= 0 && limit < bytes.length;

    const shownBytes = isCut ? bytes.subarray(0, limit) : bytes;
    const leftoverBitCount = Bitstring.leftoverBitCount(term);

    const hasSizedItem = !isCut && leftoverBitCount > 0;

    const itemDocs = Array.from(shownBytes, (byte, index) => {
      // The bits of a partial byte are its high ones
      const isPartial = hasSizedItem && index === bytes.length - 1;

      return Inspector.#integerDoc(
        isPartial ? byte >>> (8 - leftoverBitCount) : byte,
        options,
      );
    });

    // Elixir prints a byte before it subtracts from the limit, so a refused base or color raises first
    Inspector.#assertNumericLimit(limit);

    if (isCut) {
      itemDocs.push(Type.bitstring("..."));
    } else if (hasSizedItem) {
      itemDocs[itemDocs.length - 1] = InspectAlgebra.concat(
        itemDocs.at(-1),
        Type.bitstring(`::size(${leftoverBitCount})`),
      );
    }

    const itemsDoc = Inspector.#joinDocs(itemDocs, Type.bitstring(","), true);

    const doc = InspectAlgebra.group(
      InspectAlgebra.concat(
        InspectAlgebra.concat(left, InspectAlgebra.nest(itemsDoc, 2)),
        right,
      ),
    );

    return {doc, limit: Math.max(0, limit - bytes.length), options};
  }

  // Boxes what the implementation of a built-in type gives. In Elixir only the ones that count
  // something against the limit give the options too. The results of the others are marked with
  // isDocOnly.
  static #boxImplResult({doc, limit, options, isDocOnly = false}) {
    return isDocOnly
      ? doc
      : Type.tuple([doc, Inspector.#putLimit(limit, options)]);
  }

  // Returns the options as an %Inspect.Opts{}, which only the compiled code reads, so for a call that
  // gave none it's built when the first struct is printed.
  static #boxOptions(options) {
    options.opts ??= Type.struct(
      "Inspect.Opts",
      Object.entries(options.values).map(([name, value]) => [
        Type.atom(name),
        value,
      ]),
    );

    return options.opts;
  }

  // Runs a generator that builds a document (see #nestedDoc()) and returns its result. The generators
  // of the containers being printed are kept in an array rather than on the JS stack, as terms can
  // nest deeper than the stack allows. A custom inspect_fun can be skipped for the terms the root
  // generator yields, not for the ones in them.
  static #buildDoc(rootGenerator, isInspectFunSkipped = false) {
    const generators = [rootGenerator];
    let result;

    while (generators.length > 0) {
      // The first call of a generator ignores the result, which isn't one of its terms
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      const {done, value} = generators.at(-1).next(result);

      if (done) {
        generators.pop();
        result = value;
        continue;
      }

      const {term, limit} = value;
      const options = Inspector.#optionsAtLimit(limit, value.options);

      const skipsInspectFun = generators.length === 1 && isInspectFunSkipped;

      if (options.customFun === undefined && !skipsInspectFun) {
        Interpreter.raiseFunctionClauseError(
          "Inspect.Algebra",
          "to_doc_with_opts",
          2,
          [Inspector.boxedTerm(term), options.opts],
        );
      }

      // Structs are left to #mapDoc(), as the ones printed as maps don't go to the fun and the errors of
      // the others are caught. A value no boxed type describes can't be passed to it.
      if (
        options.customFun !== null &&
        !skipsInspectFun &&
        Type.typeOf(term) !== undefined &&
        !Inspector.#hasStructModule(term)
      ) {
        result = Inspector.#inspectFunDoc(term, limit, options);
        continue;
      }

      const generator = Inspector.#nestedDoc(term, limit, options);

      if (generator !== null) {
        generators.push(generator);
      } else if (Type.typeOf(term) === "bitstring") {
        result = Inspector.#bitstringDoc(term, limit, options);
      } else {
        result = {
          doc: Inspector.#leafDoc(term, options),
          limit,
          options,
          isDocOnly: true,
        };
      }
    }

    return result;
  }

  // Spells a nonempty list the way a charlist literal does, up to the printable limit, or returns
  // null for a list that isn't printed as a charlist. Only the items within the limit are checked, so
  // the tail of an improper list counts only when it is reached. An unknown value of the charlists
  // option acts as :as_lists, as in Elixir. The value is the one #charlistsValue() gives.
  // Based on Inspect.List.inspect/2, List.ascii_printable?/2 and Enum.split/2
  static #charlistText(term, charlists, {printableLimit, printableLimitTerm}) {
    const mode = Type.atomText(charlists);

    if (mode !== "infer" && mode !== "as_charlists") return null;

    const isValidLimit = Inspector.#isValidPrintableLimit(printableLimit);

    if (mode === "infer" && !isValidLimit) {
      Interpreter.raiseFunctionClauseError("List", "ascii_printable?", 2, [
        term,
        printableLimitTerm,
      ]);
    }

    const isCharlistItem =
      mode === "infer"
        ? Inspector.#isPrintableAsciiItem
        : Inspector.#isCodePointItem;

    // Elixir counts the limit down to exactly 0, which a negative limit or a float never gets to
    const checkedCount = isValidLimit ? printableLimit : Infinity;

    const isLimitNumeric =
      printableLimit !== null || Type.isFloat(printableLimitTerm);

    const chars = [];
    let rest = term;

    while (chars.length < checkedCount && !Type.isEmptyList(rest)) {
      if (!Type.isList(rest)) return null;

      const item = Type.listHead(rest);

      if (!isCharlistItem(item)) return null;

      // Elixir checks an item before it subtracts from the limit
      if (!isLimitNumeric) Inspector.#assertNumericLimit(printableLimitTerm);

      chars.push(String.fromCodePoint(Type.integerToNumber(item)));
      rest = Type.listTail(rest);
    }

    // A negative limit leaves out that many items from the end
    const isNegativeLimit = printableLimit !== null && printableLimit < 0;
    const shownChars = isNegativeLimit ? chars.slice(0, printableLimit) : chars;
    const isCut = isNegativeLimit || !Type.isEmptyList(rest);
    const text = Inspector.escapeText(shownChars.join(""));

    return `~c"${text}"${isCut ? " ++ ..." : ""}`;
  }

  // Returns the value of the charlists option, or, with a warning, of the deprecated char_lists option
  // when charlists is :infer and char_lists isn't. As in Elixir, each nonempty list printed warns.
  // Based on Inspect.List.inspect/2
  // Deps: [IO.warn/1]
  static #charlistsValue({charLists, charlists, opts, printableLimitTerm}) {
    if (
      charLists === undefined ||
      charlists === undefined ||
      printableLimitTerm === undefined
    ) {
      Interpreter.raiseMatchError(opts);
    }

    if (
      Type.atomText(charlists) !== "infer" ||
      Type.atomText(charLists) === "infer"
    ) {
      return charlists;
    }

    const isOldValue = Type.atomText(charLists) === "as_char_lists";

    // Called through the global, since importing the port would make an import cycle, and the port
    // leaves its own frame, which only the global's function has, out of the stacktrace.
    Elixir_IO["warn/1"](
      Type.bitstring(
        isOldValue
          ? "the :char_lists inspect option and its :as_char_lists value are deprecated, use the :charlists option and its :as_charlists value instead"
          : "the :char_lists inspect option is deprecated, use :charlists instead",
      ),
    );

    return isOldValue ? Type.atom("as_charlists") : charLists;
  }

  // Returns the document in the color the options give for the key. Without colors it's the document
  // itself, and no code for colors runs. The caller is the one of Interpreter.raiseFunctionClauseError(),
  // for a function that doesn't tail-call the server's.
  static #colorDoc(doc, key, {opts, syntaxColors}, caller = null) {
    if (syntaxColors === null) return doc;

    const colorKey = Type.atom(key);

    if (syntaxColors === undefined) {
      Interpreter.raiseFunctionClauseError(
        "Inspect.Algebra",
        "color_doc",
        3,
        [doc, colorKey, opts],
        caller,
      );
    }

    return InspectAlgebra.colorDoc(doc, colorKey, syntaxColors);
  }

  // Returns the delimiters and the separator of a container in the color the options give for the key.
  // They are made before any item, so a refused color for them raises first.
  static #containerDelimiters(left, right, key, options) {
    return {
      left: Inspector.#colorDoc(
        Type.bitstring(left),
        key,
        options,
        DELIMITER_COLORERS[key],
      ),
      right: Inspector.#colorDoc(Type.bitstring(right), key, options),
      separator: Inspector.#colorDoc(Type.bitstring(","), key, options),
    };
  }

  // Prints the items until the limit runs out, each with what the ones before it left of the limit and
  // with the options they gave back, which only a struct's implementation or a custom inspect_fun
  // changes. The left and right delimiters and the separator are documents. breakMode is the :break
  // option of Elixir's function. The last item of an improper list is its tail. The items are terms,
  // and itemFun is the [module, name] of the server's function for the one that itemDoc ports, with the
  // index of its fun in the module and the fun's env when the server captures it as a local one.
  // Based on Inspect.Algebra.container_doc_with_opts/6
  static *#containerDoc(items, limit, options, config) {
    const {
      left,
      right,
      separator,
      breakMode,
      itemDoc,
      itemFun,
      isImproper = false,
    } = config;

    if (items.length === 0) {
      return {doc: InspectAlgebra.concat(left, right), limit, options};
    }

    const docs = [];
    const headCount = isImproper ? items.length - 1 : items.length;
    let isSimple = breakMode === "maybe";
    let isIrregular = false;

    for (let i = 0; i < headCount; ++i) {
      // A tuple is a JS array, which compares with a number
      if (typeof limit === "number" && limit <= 0) {
        docs.push(Type.bitstring("..."));
        break;
      }

      const result = yield* itemDoc(
        items[i],
        Inspector.#itemLimit(items[i], itemFun, limit, options),
        options,
      );

      let doc = result.doc;
      limit = result.limit;
      options = result.options;
      isIrregular ||= result.isIrregular === true;
      isSimple = isSimple && InspectAlgebra.isSimple(doc);

      if (isImproper && i === headCount - 1) {
        // What the tail takes of the limit isn't passed on, as in Elixir
        const tailResult = yield* itemDoc(
          items[headCount],
          Inspector.#itemLimit(items[headCount], itemFun, limit, options),
          options,
        );

        isSimple = isSimple && InspectAlgebra.isSimple(tailResult.doc);
        isIrregular ||= tailResult.isIrregular === true;

        doc = Inspector.#joinDocs(
          [doc, tailResult.doc],
          Type.bitstring(" |"),
          isSimple,
          isIrregular,
        );
      }

      docs.push(doc);
    }

    const isFlex = isSimple || breakMode === "flex";
    const itemsDoc = Inspector.#joinDocs(docs, separator, isFlex, isIrregular);

    if (Inspector.#isInvalidDoc({doc: itemsDoc, isIrregular})) {
      if (isFlex) {
        Inspector.#raiseInvalidDoc("nest", [
          itemsDoc,
          Type.integer(1),
          Type.atom("always"),
        ]);
      }

      Inspector.#raiseInvalidDoc("concat", [
        InspectAlgebra.breakDoc("", "strict"),
        itemsDoc,
      ]);
    }

    const doc = isFlex
      ? InspectAlgebra.concat(
          InspectAlgebra.concat(left, InspectAlgebra.nest(itemsDoc, 1)),
          right,
        )
      : InspectAlgebra.glue(
          InspectAlgebra.nest(InspectAlgebra.glue(left, "", itemsDoc), 2),
          "",
          right,
        );

    return {doc: InspectAlgebra.group(doc), limit, options};
  }

  // Based on Inspect.Opts.default_inspect_fun/0
  // Deps: [:persistent_term.get/2]
  static #defaultInspectFun() {
    const protocolFun = Inspector.#protocolInspectFun();

    return HologramBoxedError.isRawForm
      ? protocolFun
      : Erlang_Persistent_Term["get/2"](
          Type.tuple([Type.alias("Inspect.Opts"), Type.atom("inspect_fun")]),
          protocolFun,
        );
  }

  // Spells a byte that isn't a part of a valid UTF-8 character, or a character below 0x100 that isn't
  // printable.
  static #escapeByte(byte) {
    return `\\x${byte.toString(16).toUpperCase().padStart(2, "0")}`;
  }

  // Returns the document of an Inspect.Error for the error raised while the struct was printed, or
  // raises it when the safe option is off. While its text is built, the trap makes the structs in the
  // struct that can't be printed either print as maps. A JS error that the boxed one stands for is
  // thrown itself when the option is off, before the text is built, as building it can throw another.
  // Based on Inspect.Algebra.to_doc_with_opts/2
  // Deps: [Inspect.Error.exception/1]
  static #errorDoc(error, jsError, struct, limit, options) {
    const trapKey = Type.atom(INSPECT_TRAP);
    const opts = Inspector.#putLimit(limit, options);
    const safe = Type.mapGet(opts, Type.atom("safe"));
    const isSafe = safe === undefined || Type.isTruthy(safe);

    if (!isSafe && jsError !== null) throw jsError;

    try {
      ERTS.processDictionary.put(trapKey, Type.boolean(true));

      const stacktrace = Interpreter.boxStacktrace(error);

      const inspectError = Interpreter.applySync(
        Type.alias("Inspect.Error"),
        Type.atom("exception"),
        Type.list([
          Type.keywordList([
            [
              Type.atom("exception"),
              // An error raised while another one's message is worked out may have no struct
              error.struct ??
                // eslint-disable-next-line hologram/no-term-field-access -- not a term
                Interpreter.normalizeError(error.value, stacktrace),
            ],
            [
              Type.atom("stacktrace"),
              // The text has no nameless frame, like the report of an error, but code gets it
              isSafe ? CallStack.dropNamelessEntries(stacktrace) : stacktrace,
            ],
            [
              Type.atom("inspected_struct"),
              Type.bitstring(Inspector.#structTextAsMap(struct, opts)),
            ],
          ]),
        ]),
      );

      // Elixir reads the option only once it has the text
      Inspector.#optionValue("safe", safe, {opts}, STRUCT_PRINTER);

      if (!isSafe) {
        Interpreter.rawRaise(Type.atom("error"), inspectError, error);
      }

      return Inspector.#inspectFunDoc(inspectError, limit, options, null);
    } finally {
      ERTS.processDictionary.delete(trapKey);
    }
  }

  // Based on Kernel.is_struct/1
  static #hasStructModule(term) {
    return (
      Type.isMap(term) &&
      Type.typeOf(Type.mapGet(term, Type.atom("__struct__"))) === "atom"
    );
  }

  // Whether a map that names a struct type has exactly the type's fields. A type the client doesn't
  // have has none.
  // Based on valid_struct?/1
  static #hasTypeFields(term) {
    const fieldNames = ERTS.structFieldNames(
      Type.mapGet(term, Type.atom("__struct__")),
    );

    return (
      fieldNames !== null &&
      Type.mapSize(term) === fieldNames.length + 1 &&
      fieldNames.every((name) => Type.mapHas(term, Type.atom(name)))
    );
  }

  // Whether the client has the Inspect implementation of the struct. It doesn't when only the
  // hand-written runtime built the struct, like an exception, and no script the page loaded names its
  // type. A page that calls only another function of the implementation has the module without inspect/2.
  // Without protocol consolidation, impl_for/1 gives Inspect.Any for a type whose implementation isn't
  // there, which can't be told from a type that has none. Such a struct prints as %Date{...}, with the
  // same fields as the map of a consolidated build.
  // Deps: [Inspect.impl_for/1]
  static #isImplLoaded(struct) {
    const impl = Elixir_Inspect["impl_for/1"](struct);
    const moduleProxy = Interpreter.moduleProxy(impl);

    return moduleProxy !== undefined && "inspect/2" in moduleProxy;
  }

  // Whether the error is the one of calling inspect/2 of the struct's Inspect implementation when the
  // client doesn't have it. Without protocol consolidation there's no such error when the whole
  // module is missing, as Inspect.inspect/2 calls Inspect.Any for the struct then (see
  // #isImplLoaded()).
  // Deps: [Inspect.impl_for/1]
  static #isImplMissing(error, struct) {
    const {struct: exception} = error;

    // An error raised while another one's message is worked out may have no struct
    if (!exception || !Type.isStruct(exception, "UndefinedFunctionError")) {
      return false;
    }

    const mfa = ["module", "function", "arity"].map((name) =>
      Type.mapGet(exception, Type.atom(name)),
    );

    return Interpreter.isStrictlyEqual(
      Type.tuple(mfa),
      Type.tuple([
        Elixir_Inspect["impl_for/1"](struct),
        Type.atom("inspect"),
        Type.integer(2),
      ]),
    );
  }

  static #inspectAnonymousFunction(term) {
    if (term.capturedModule) {
      const module = Type.atom(
        Interpreter.capturedModuleAtomText(term.capturedModule),
      );

      const functionName = Interpreter.inspectAtomAs(
        "remote_call",
        term.capturedFunction,
      );

      return `&${Inspector.inspectAtom(module)}.${functionName}/${term.arity}`;
    }

    Interpreter.resolveCompiledFun(term);

    const place = Interpreter.compiledFunctionPlace(term);
    return `#Function<${term.index}.${term.oldUniq}/${term.arity} in ${place}>`;
  }

  // Mirrors Elixir's Inspect.Float: whole floats from 1.0 up to (not including)
  // 1.0e16 print as their integer digits plus ".0", the rest as the shortest
  // round-tripping form. No float term holds Infinity or NaN: JS interop boxes
  // them as native values, and arithmetic and float segments refuse them. The
  // branch for them only keeps a value from a runtime bug printable, as
  // JavaScript writes it.
  // Deps: [:erlang.float_to_binary/2]
  static #inspectFloat(term) {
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

  // Returns the document that the fun gives for a term. It's the custom inspect_fun by default, and null
  // stands for &Inspect.inspect/2. The fun can give back changed options too. The result is marked as
  // irregular when what the fun returned for the document can't be treated as the printer's own ones: it
  // isn't a document, or it's the empty one.
  // Based on Inspect.Algebra.to_doc_with_opts/2 and pack_opts/2
  // Deps: [Inspect.inspect/2]
  static #inspectFunDoc(term, limit, options, fun = options.customFun) {
    const opts = Inspector.#putLimit(limit, options);

    const returned = Interpreter.callAnonymousFunctionSync(
      fun ?? Inspector.#protocolInspectFun(),
      [term, opts],
    );

    const hasOpts =
      Type.isTupleOfSize(returned, 2) &&
      Type.isStruct(Type.tupleGet(returned, 1), "Inspect.Opts");

    const doc = hasOpts ? Type.tupleGet(returned, 0) : returned;
    const nextOpts = hasOpts ? Type.tupleGet(returned, 1) : opts;
    const isIrregular = !InspectAlgebra.isDoc(doc) || Type.isEmptyList(doc);

    if (nextOpts === opts) return {doc, limit, options, isIrregular};

    const nextOptions = Inspector.#unboxOptions(nextOpts);
    if (nextOptions.customFun !== null) Inspector.#isFunCustom = true;

    return {doc, limit: nextOptions.limit, options: nextOptions, isIrregular};
  }

  static #inspectPid(term) {
    const [id, serial, creation] = term.segments;

    const localIncarnationId = NodeTable.getLocalIncarnationId(
      term.node,
      creation,
    );

    return `#PID<${localIncarnationId}.${id}.${serial}>`;
  }

  static #inspectPort(term) {
    const [id, creation] = term.segments;

    const localIncarnationId = NodeTable.getLocalIncarnationId(
      term.node,
      creation,
    );

    return `#Port<${localIncarnationId}.${id}>`;
  }

  static #inspectReference(term) {
    const localIncarnationId = NodeTable.getLocalIncarnationId(
      term.node,
      term.creation,
    );

    return `#Reference<${localIncarnationId}.${term.idWords.toReversed().join(".")}>`;
  }

  // A value no boxed type describes - a plain object that isn't a query term,
  // or a query term that can't be converted to its struct - prints as its JSON,
  // so a message names what it was handed rather than "undefined", a BigInt as
  // its digits. JSON answers undefined for a function, a symbol or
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

  // Returns the radix and the prefix of a value of the base option.
  // Based on base_to_value/1 of Inspect.Integer
  static #integerBase(base) {
    const integerBase = INTEGER_BASES.get(Type.atomText(base));

    if (integerBase === undefined) {
      Interpreter.raiseCaseClauseError(base);
    }

    return integerBase;
  }

  // Returns the document of a JS integer, a number or a BigInt.
  // Based on Inspect.Integer.inspect/2
  static #integerDoc(value, options) {
    const base = Inspector.#baseValue(Type.integer(value), options);

    return Inspector.#colorDoc(
      Type.bitstring(Inspector.#integerText(value, base)),
      "number",
      options,
    );
  }

  // Spells a JS integer, a number or a BigInt, in the given base. The minus goes before the prefix.
  // Based on Integer.to_string/2 and prepend_prefix/2 of Inspect.Integer
  static #integerText(value, base) {
    const {prefix, radix} = Inspector.#integerBase(base);
    const text = value.toString(radix).toUpperCase();

    return value < 0 ? `-${prefix}${text.slice(1)}` : `${prefix}${text}`;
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

  // Whether a list item is a code point that text can hold, which a surrogate isn't.
  // Based on Inspect.List.unicode_list?/2
  static #isCodePointItem(item) {
    return (
      Type.isInteger(item) &&
      Bitstring.validateCodePoint(item) &&
      !(item >= 0xd800 && item <= 0xdfff)
    );
  }

  // Whether a map is a struct, one whose __struct__ is an atom, that the structs option doesn't turn
  // into a plain map. Any other map doesn't read the option.
  // Based on Inspect.Algebra.to_doc_with_opts/2
  // Deps: [:erlang.error/1]
  static #isFormattedStruct(term, options) {
    if (!Inspector.#hasStructModule(term)) return false;

    const structs = Inspector.#optionValue(
      "structs",
      options.structs,
      options,
      STRUCT_PRINTER,
    );

    if (!Type.isBoolean(structs)) {
      Erlang["error/1"](
        Type.tuple([Type.atom("badbool"), Type.atom("and"), structs]),
      );
    }

    return Type.isTrue(structs);
  }

  // Whether the document of a result is something else that an implementation returned.
  static #isInvalidDoc({doc, isIrregular}) {
    return isIrregular === true && !InspectAlgebra.isDoc(doc);
  }

  // Whether a list item is one of the characters List.ascii_printable?/2 accepts. Unlike
  // String.printable?/2, it doesn't accept the delete character, 127.
  static #isPrintableAsciiItem(item) {
    return (
      Type.isInteger(item) &&
      item < 127 &&
      Bitstring.isPrintableCodePoint(Type.integerToNumber(item))
    );
  }

  // Mirrors Inspect.List.keyword?/1 on a nonempty list: an alias key keeps the whole list in the
  // "{key, value}" form, since Foo: would read as the atom :Foo, not Foo.
  static #isPrintedAsKeywordList(term) {
    if (!Type.isKeywordList(term)) {
      return false;
    }

    for (const item of Type.listItems(term)) {
      if (Type.isAlias(Type.tupleGet(item, 0))) {
        return false;
      }
    }

    return true;
  }

  // A map that names Hologram.Query as its struct but has other keys than a query's prints as a map.
  static #isPrintedAsQuery(term) {
    if (!Type.isStruct(term, "Hologram.Query")) return false;

    const fields = Inspector.#queryFields();

    return (
      Type.mapSize(term) === fields.length + 1 &&
      fields.every(([name]) => Type.mapHas(term, Type.atom(name)))
    );
  }

  // Whether none of the first limit characters of a binary is an invalid byte or a character that
  // isn't printable.
  // Based on String.printable?/2
  static #isPrintableBinary(binary, limit) {
    const shortText = Inspector.#shortText(binary, limit);

    const runs =
      shortText === null
        ? Bitstring.leadingUtf8Runs(binary, limit)
        : [shortText];

    let remaining = limit;

    for (const run of runs) {
      if (remaining === 0) return true;
      if (typeof run !== "string") return false;

      for (const char of run) {
        if (remaining === 0) return true;
        if (!Bitstring.isPrintableCodePoint(char.codePointAt(0))) return false;

        --remaining;
      }
    }

    return true;
  }

  // An unknown value of the binaries option acts as :as_binaries, as in Elixir.
  static #isPrintedAsString(term, options) {
    if (!Type.isBinary(term)) return false;

    const {base, binaries, opts, printableLimit, printableLimitTerm} = options;

    if (
      base === undefined ||
      binaries === undefined ||
      printableLimitTerm === undefined
    ) {
      Interpreter.raiseMatchError(opts);
    }

    switch (Type.atomText(binaries)) {
      case "as_strings":
        return true;

      case "infer":
        // Elixir reads the printable limit before the base
        if (!Inspector.#isValidPrintableLimit(printableLimit)) {
          Interpreter.raiseFunctionClauseError("String", "printable?", 2, [
            term,
            printableLimitTerm,
          ]);
        }

        return (
          Type.atomText(base) === "decimal" &&
          Inspector.#isPrintableBinary(term, printableLimit)
        );

      default:
        return false;
    }
  }

  // Whether an inspect_fun is &Inspect.inspect/2, the one that terms are printed with by default.
  static #isProtocolFun(fun) {
    return (
      fun.capturedModule === "Inspect" &&
      fun.capturedFunction === "inspect" &&
      fun.arity === 2
    );
  }

  // Whether a thrown value is the error of a JS engine for a JS stack that ran out. JS code can throw
  // anything, and reading some values throws, like a revoked proxy, which would replace the thrown value.
  static #isStackOverflow(error) {
    try {
      return (
        Object.hasOwn(STACK_OVERFLOW_MESSAGES, error.name) &&
        STACK_OVERFLOW_MESSAGES[error.name].includes(error.message)
      );
    } catch {
      return false;
    }
  }

  static #isValidPrintableLimit(printableLimit) {
    return printableLimit !== null && printableLimit >= 0;
  }

  // Returns the limit the item of a container is printed with. The item and its function are the ones
  // of #containerDoc(). The client has no code for a local fun, and its uniq isn't the server's, which
  // is another one in each Elixir version.
  // Based on call_container_fun/3
  static #itemLimit(item, itemFunData, limit, options) {
    if (limit === undefined) {
      const [moduleName, functionName, localIndex = null, env = []] =
        itemFunData;
      const module = Type.alias(moduleName);

      const itemFun =
        localIndex === null
          ? Interpreter.buildFunctionCapture(module, Type.atom(functionName), 2)
          : Type.compiledFunction(
              module,
              functionName,
              2,
              localIndex,
              0,
              env,
              Interpreter.PENDING_LAMBDA,
            );

      Interpreter.raiseFunctionClauseError(
        "Inspect.Algebra",
        "call_container_fun",
        3,
        [itemFun, item, options.opts],
        {module: "Inspect.Algebra", function: "container_each", arityOrArgs: 5},
      );
    }

    Inspector.#assertNumericLimit(limit);

    return limit <= 0 ? limit : limit - 1;
  }

  // The documents are irregular when one may be empty, which gets no separator, or not a document (see
  // #inspectFunDoc()).
  // Based on join/4
  static #joinDocs(docs, separator, isFlex, isIrregular = false) {
    let result = docs.at(-1);

    for (let i = docs.length - 2; i >= 0; --i) {
      if (isIrregular) {
        if (Type.isEmptyList(result)) {
          result = docs[i];
          continue;
        }

        if (Type.isEmptyList(docs[i])) continue;

        Inspector.#assertJoinable(docs[i], result, isFlex, separator);
      }

      const left = InspectAlgebra.concat(docs[i], separator);

      result = isFlex
        ? InspectAlgebra.flexGlue(left, " ", result)
        : InspectAlgebra.glue(left, " ", result);
    }

    return result;
  }

  // Based on Inspect.List.keyword/2
  static *#keywordItemDoc([key, value], limit, options) {
    // Elixir colors the key before it prints the value, so a refused color for it raises first
    const keyDoc = Inspector.#colorDoc(
      Type.bitstring(Interpreter.inspectAtomAs("key", Type.atomToString(key))),
      "atom",
      Inspector.#optionsAtLimit(limit, options),
      {module: "Inspect.List", function: "keyword", arityOrArgs: 2},
    );

    const result = yield {term: value, limit, options};

    if (Inspector.#isInvalidDoc(result)) {
      Inspector.#raiseInvalidDoc("concat", [Type.bitstring(" "), result.doc]);
    }

    return {
      doc: InspectAlgebra.concat(
        keyDoc,
        InspectAlgebra.concat(Type.bitstring(" "), result.doc),
      ),
      limit: result.limit,
      options: result.options,
    };
  }

  // Returns the document of a term, other than a bitstring, that is printed as a whole.
  static #leafDoc(term, options) {
    // Cases ordered by expected frequency (most common first)
    switch (Type.typeOf(term)) {
      case "atom":
        return Inspector.#colorDoc(
          Type.bitstring(Inspector.inspectAtom(term)),
          Inspector.#atomColorKey(term),
          options,
        );

      case "integer":
        return Inspector.#integerDoc(Type.integerToBigInt(term), options);

      // Any other list has a document of its own
      case "list":
        return Inspector.#colorDoc(Type.bitstring("[]"), "list", options);

      case "anonymous_function":
        return Type.bitstring(Inspector.#inspectAnonymousFunction(term));

      case "float":
        return Inspector.#colorDoc(
          Type.bitstring(Inspector.#inspectFloat(term)),
          "number",
          options,
        );

      case "pid":
        return Type.bitstring(Inspector.#inspectPid(term));

      case "reference":
        return Type.bitstring(Inspector.#inspectReference(term));

      case "port":
        return Type.bitstring(Inspector.#inspectPort(term));

      // Elixir prints a native record in Erlang syntax, with :io_lib.format("~p", [record]).
      case "native_record":
        return Type.bitstring(ErlangTermPrinter.print(term));

      default:
        return Type.bitstring(Inspector.#inspectUnboxed(term));
    }
  }

  // Returns the left delimiter of a bitstring that isn't printed as a string. It's the first thing
  // Elixir makes for one, once it has read the limit.
  // Based on inspect_bitstring/2 of Inspect.BitString
  static #leftBitstringDelimiter(term, options) {
    if (options.limit === undefined) {
      Interpreter.raiseFunctionClauseError(
        "Inspect.BitString",
        "inspect_bitstring",
        2,
        [term, options.opts],
      );
    }

    return Inspector.#colorDoc(Type.bitstring("<<"), "binary", options, {
      module: "Inspect.BitString",
      function: "inspect_bitstring",
      arityOrArgs: 2,
    });
  }

  static *#listDoc(term, limit, options) {
    // Elixir warns about char_lists first, then colors the delimiters, also for a charlist
    const charlists = Inspector.#charlistsValue(options);

    const delimiters = Inspector.#containerDelimiters(
      "[",
      "]",
      "list",
      options,
    );

    const charlistText = Inspector.#charlistText(term, charlists, options);

    if (charlistText !== null) {
      return {
        doc: Inspector.#colorDoc(
          Type.bitstring(charlistText),
          "charlist",
          options,
        ),
        limit,
        options,
        isDocOnly: true,
      };
    }

    const items = Type.listToArray(term);

    if (Inspector.#isPrintedAsKeywordList(term)) {
      return yield* Inspector.#containerDoc(items, limit, options, {
        ...delimiters,
        breakMode: "strict",
        itemDoc: Inspector.#keywordItemDoc,
        itemFun: ["Inspect.List", "keyword", 0],
      });
    }

    return yield* Inspector.#containerDoc(items, limit, options, {
      ...delimiters,
      breakMode: "maybe",
      itemDoc: Inspector.#termItemDoc,
      itemFun: ["Inspect.Algebra", "to_doc_with_opts"],
      isImproper: !Type.isProperList(term),
    });
  }

  // A struct with other keys than its type's fields prints as a map, and so does one whose
  // implementation the client doesn't have, unless a custom inspect_fun prints it.
  // Based on Inspect.Algebra.to_doc_with_opts/2
  static #mapDoc(term, limit, options) {
    if (Inspector.#isFormattedStruct(term, options)) {
      const isFunCustom = options.customFun !== null;
      const isQuery = Inspector.#isPrintedAsQuery(term);

      if (
        isQuery ||
        (Inspector.#hasTypeFields(term) &&
          (isFunCustom || Inspector.#isImplLoaded(term)))
      ) {
        return Inspector.#rescuedDoc(term, limit, options, () =>
          isQuery && !isFunCustom
            ? Inspector.#buildDoc(Inspector.#queryDoc(term, limit, options))
            : Inspector.#inspectFunDoc(term, limit, options),
        );
      }
    }

    return Inspector.#plainMapDoc(term, limit, options);
  }

  // Returns the pairs as tuples. The sorted ones stay an array: a map rebuilt from them wouldn't keep
  // their order.
  // Deps: [:lists.sort/1]
  static #mapPairs(term, options) {
    const sortMaps = Inspector.#sortMapsValue(options);
    const pairs = Type.mapEntries(term).map((pair) => Type.tuple(pair));

    return Type.isTruthy(sortMaps)
      ? Type.listToArray(Erlang_Lists["sort/1"](Type.list(pairs)))
      : pairs;
  }

  // Returns the generator that builds the document of a term with other terms in it, or null for a
  // term printed as a whole. The generator yields each nested term with the limit and the options to
  // print it with, and gets back its document with what is left of the limit and the options for what
  // comes next. It returns the same for its term, with the isDocOnly mark for a charlist (see
  // #boxImplResult()). A charlist and a struct printed by its implementation have generators too, which
  // yield nothing, unless the struct is printed as a map after an error.
  static #nestedDoc(term, limit, options) {
    switch (Type.typeOf(term)) {
      case "list":
        return Type.isEmptyList(term)
          ? null
          : Inspector.#listDoc(term, limit, options);

      case "map":
        return Inspector.#mapDoc(term, limit, options);

      case "tuple":
        return Inspector.#containerDoc(
          Type.tupleToArray(term),
          limit,
          options,
          {
            ...Inspector.#containerDelimiters("{", "}", "tuple", options),
            breakMode: "flex",
            itemDoc: Inspector.#termItemDoc,
            itemFun: ["Inspect.Algebra", "to_doc_with_opts"],
          },
        );

      default: {
        const struct = Inspector.#queryStruct(term);

        return struct === null
          ? null
          : Inspector.#mapDoc(struct, limit, options);
      }
    }
  }

  // Returns the options with what is left of the limit in the boxed ones too, which an error has in its
  // args. Only options without a field of %Inspect.Opts{} make such an error, so the others come back
  // as they are.
  static #optionsAtLimit(limit, options) {
    return options.isIncomplete
      ? Inspector.#unboxOptions(Inspector.#putLimit(limit, options))
      : options;
  }

  // Returns the value of an option that Elixir reads with a dot, or raises the error of that when the
  // boxed options don't have it. An atom in place of the options is a module, whose function is called.
  // mfa is the [module, name, arity] of the server's function that reads the option.
  static #optionValue(name, value, {opts}, mfa) {
    if (value !== undefined) return value;

    if (Type.isAtom(opts) && !Type.isNil(opts) && !Type.isBoolean(opts)) {
      return Interpreter.dotOperator(opts, Type.atom(name));
    }

    const reason = Type.isMap(opts)
      ? ["badkey", Type.atom(name), opts]
      : ["badmap", opts];

    Interpreter.raiseFromFunction(reason, ...mfa);
  }

  // Returns the options the printer reads, with the values to box them from. The last one with a given
  // key counts, and the unknown ones are ignored.
  // Based on Inspect.Opts.new/1, Kernel.inspect/2 and IO.inspect/3
  static #parseOptions(opts, followsWidthAlways) {
    const values = {
      base: Type.atom("decimal"),
      binaries: Type.atom("infer"),
      char_lists: Type.atom("infer"),
      charlists: Type.atom("infer"),
      custom_options: Type.list(),
      inspect_fun: Inspector.#defaultInspectFun(),
      limit: Type.integer(Config.inspectLimit()),
      pretty: Type.boolean(false),
      printable_limit: Type.integer(DEFAULT_PRINTABLE_LIMIT),
      safe: Type.boolean(true),
      structs: Type.boolean(true),
      syntax_colors: Type.list(),
      width: Type.integer(80),
    };

    const items = Type.listToArray(opts);
    const headCount = Type.isProperList(opts) ? items.length : items.length - 1;

    for (let i = 0; i < headCount; ++i) {
      if (!Type.isTupleOfSize(items[i], 2)) {
        Interpreter.raiseFunctionClauseError("Kernel", "-struct/2-fun-0-", 2);
      }

      const [key, value] = Type.tupleToArray(items[i]);
      const name = Type.atomText(key);

      if (name !== null && Object.hasOwn(values, name)) values[name] = value;
    }

    if (!Type.isProperList(opts)) {
      Interpreter.raiseFunctionClauseError(
        "Enum",
        "-reduce/3-lists^foldl/2-0-",
        3,
      );
    }

    if (!followsWidthAlways && !Type.isBoolean(values.pretty)) {
      Interpreter.raiseCaseClauseError(values.pretty);
    }

    return {
      ...Inspector.#toDocOptions(values),
      values,
      width:
        followsWidthAlways || Type.isTrue(values.pretty)
          ? values.width
          : Type.atom("infinity"),
    };
  }

  // Based on Inspect.Map.inspect_as_map/2
  static #plainMapDoc(term, limit, options) {
    const pairs = Inspector.#mapPairs(term, options);
    let itemDoc = Inspector.#keywordItemDoc;
    let itemFun = ["Inspect.List", "keyword"];

    if (!Inspector.#isAtomKeyMapPairs(pairs)) {
      const assocSeparator = Inspector.#colorDoc(
        Type.bitstring(" => "),
        "map",
        options,
        {module: "Inspect.Map", function: "inspect_as_map", arityOrArgs: 2},
      );

      itemDoc = (pair, itemLimit, itemOptions) =>
        Inspector.#assocItemDoc(pair, assocSeparator, itemLimit, itemOptions);

      itemFun = [
        "Inspect.Map",
        "-inspect_as_map/2-fun-0-",
        0,
        [assocSeparator],
      ];
    }

    return Inspector.#containerDoc(pairs, limit, options, {
      ...Inspector.#containerDelimiters("%{", "}", "map", options),
      breakMode: "strict",
      itemDoc,
      itemFun,
    });
  }

  // Returns the text that the print function gives when it's called with false, or, when the JS stack
  // runs out in that call, the one it gives with true, which must print nested structs as maps.
  // The implementations of nested structs call each other, so structs nested deep enough run out of the
  // stack, unlike on the server. Maps take no more of the stack for a deeper term. A call of inspect()
  // made by an implementation does this for its own term, so an error whose message prints a deep term
  // isn't lost. The error is let through when canPrintAgain gives false.
  static #printWithinStack(print, canPrintAgain = () => true) {
    const frames = ERTS.callStack.frames();
    const frameCount = frames.length;
    const trap = ERTS.processDictionary.get(Type.atom(INSPECT_TRAP));

    try {
      return print(false);
    } catch (error) {
      if (!Inspector.#isStackOverflow(error) || !canPrintAgain()) throw error;

      // The unwinding can run out of the stack too, which leaves the frames of the calls and the trap
      // behind.
      frames.length = Math.min(frames.length, frameCount);
      Inspector.#restoreTrap(trap);

      return print(true);
    }
  }

  // Returns &Inspect.inspect/2.
  static #protocolInspectFun() {
    return Interpreter.buildFunctionCapture(
      Type.alias("Inspect"),
      Type.atom("inspect"),
      2,
    );
  }

  // Returns the boxed options with what is left of the limit. What was subtracted from a float limit is
  // subtracted from its term, as the options hold the limit moved (see #toDocOptions()).
  static #putLimit(limit, options) {
    const opts = Inspector.#boxOptions(options);

    if (limit === options.limit) return opts;

    // A bitstring leaves an integer 0 of any limit it takes more than, also of a float one
    const limitTerm =
      limit === 0 || Type.isInteger(options.limitTerm)
        ? Type.integer(limit)
        : Type.float(
            Type.floatToNumber(options.limitTerm) - (options.limit - limit),
          );

    return Type.mapPut(opts, Type.atom("limit"), limitTerm);
  }

  // Mirrors Inspect.Hologram.Query: only the fields that differ from their default are printed, and
  // they change nothing in the limit and the options of what follows the query. As on the server, only
  // the values have colors.
  static *#queryDoc(term, limit, options) {
    const shownFields = Inspector.#queryFields()
      .map(([name, defaultValue]) => [
        name,
        Interpreter.dotOperator(term, Type.atom(name)),
        defaultValue,
      ])
      .filter(
        ([_name, value, defaultValue]) =>
          !Interpreter.isStrictlyEqual(value, defaultValue),
      )
      .map(([name, value]) => Type.tuple([Type.atom(name), value]));

    const {doc} = yield* Inspector.#containerDoc(shownFields, limit, options, {
      left: Type.bitstring("%Hologram.Query{"),
      right: Type.bitstring("}"),
      separator: Type.bitstring(","),
      breakMode: "maybe",
      itemDoc: Inspector.#queryFieldItemDoc,
      itemFun: ["Inspect.Hologram.Query", "field_doc", 1],
    });

    return {doc, limit, options};
  }

  // What the value takes of the limit isn't passed on to the next field, as on the server.
  static *#queryFieldItemDoc([name, value], limit, options) {
    const result = yield {term: value, limit, options};

    if (Inspector.#isInvalidDoc(result)) {
      Inspector.#raiseInvalidDoc("concat", [Type.bitstring(": "), result.doc]);
    }

    return {
      doc: InspectAlgebra.concat(
        Type.bitstring(Type.atomToString(name)),
        InspectAlgebra.concat(Type.bitstring(": "), result.doc),
      ),
      limit,
      options,
    };
  }

  // The fields of the Hologram.Query struct with their defaults, in the order they are printed in.
  static #queryFields() {
    return [
      ["cardinality", Type.atom("set")],
      ["entity", Type.nil()],
      ["filter", Type.list()],
      ["include", Type.map()],
      ["skip", Type.nil()],
      ["sort", Type.list()],
      ["source", Type.nil()],
      ["take", Type.nil()],
      ["trust", Type.boolean(false)],
    ];
  }

  // Returns the boxed struct of a query term, or null for any other value. A term the conversion
  // raises for, like one with a name the model doesn't hold, counts as any other value, so that the
  // message being built isn't lost.
  static #queryStruct(term) {
    if (
      Inspector.structFromQueryTerm === null ||
      term === null ||
      typeof term !== "object" ||
      !("entity" in term)
    ) {
      return null;
    }

    try {
      return Inspector.structFromQueryTerm(term);
    } catch {
      return null;
    }
  }

  // Raises badarg from a function of the :erlang module. The caller is the function of arity 2 of the
  // implementation that calls it on the server.
  static #raiseBadarg(functionName, args, callerName = "inspect") {
    Interpreter.raiseBifError(
      "badarg",
      "erlang",
      functionName,
      args,
      undefined,
      null,
      {function: callerName, arityOrArgs: 2},
    );
  }

  // Raises the error of the server for something else than a document that an implementation returned:
  // the function of Inspect.Algebra that takes it next refuses it.
  static #raiseInvalidDoc(functionName, args) {
    Interpreter.raiseFunctionClauseError(
      "Inspect.Algebra",
      functionName,
      args.length,
      args.map(Inspector.boxedTerm),
    );
  }

  // Raises the error of the server for a term that isn't a list given to the implementation of lists.
  // Based on Inspect.List.inspect/2
  static #raiseNotList(term, options) {
    const charlists = Inspector.#charlistsValue(options);

    const {left, right, separator} = Inspector.#containerDelimiters(
      "[",
      "]",
      "list",
      options,
    );

    if (Type.atomText(charlists) === "infer") {
      Interpreter.raiseFunctionClauseError(
        "List",
        "ascii_printable?",
        2,
        [term, options.printableLimitTerm],
        {function: "inspect", arityOrArgs: 2},
      );
    }

    // With :as_charlists and a printable limit of 0 Elixir splits the term with Enum.split/2 instead,
    // which prints a map as an empty charlist. That's an accident, so it isn't followed.
    Interpreter.raiseFunctionClauseError(
      "Inspect.Algebra",
      "container_doc_with_opts",
      6,
      [
        left,
        term,
        right,
        options.opts,
        Interpreter.buildFunctionCapture(
          Type.alias("Inspect.Algebra"),
          Type.atom("to_doc_with_opts"),
          2,
        ),
        Type.keywordList([[Type.atom("separator"), separator]]),
      ],
    );
  }

  // Returns the generator that gives what printStruct returns for a struct, or, when that raises, the
  // document of an Inspect.Error, or of the struct as a map when that happens inside the text of
  // another Inspect.Error. The JS error of a function the client doesn't have counts as a RuntimeError
  // with its message. A throw, an exit and any other JS error pass through. With a custom
  // inspect_fun, which can call an implementation the client doesn't have, such a struct is printed as
  // a map too. But when the fun gives Inspect.inspect/2 another struct than the one it got, the
  // Inspect.Error can name the implementation of that struct.
  // Based on Inspect.Algebra.to_doc_with_opts/2
  static *#rescuedDoc(struct, limit, options, printStruct) {
    const previous = HologramBoxedError.deferring;
    let error;
    let jsError = null;

    HologramBoxedError.deferring = true;

    try {
      return printStruct();
    } catch (thrown) {
      if (HologramInterpreterError.isUnported(thrown)) {
        jsError = thrown;

        error = HologramBoxedError.underived(
          Type.errorStruct("RuntimeError", thrown.message),
        );
      } else if (HologramBoxedError.isError(thrown)) {
        error = thrown;
      } else {
        throw HologramBoxedError.settle(thrown, previous);
      }

      Interpreter.catchError(error);
    } finally {
      HologramBoxedError.deferring = previous;
    }

    const trap = ERTS.processDictionary.get(Type.atom(INSPECT_TRAP));

    return (trap !== undefined && Type.isTruthy(trap)) ||
      (options.customFun !== null && Inspector.#isImplMissing(error, struct))
      ? yield* Inspector.#plainMapDoc(struct, limit, options)
      : Inspector.#errorDoc(error, jsError, struct, limit, options);
  }

  // Puts back the value the trap had before the current process went on to print a term.
  static #restoreTrap(trap) {
    const key = Type.atom(INSPECT_TRAP);

    if (trap === undefined) {
      ERTS.processDictionary.delete(key);
    } else {
      ERTS.processDictionary.put(key, trap);
    }
  }

  // The text of a binary that is valid UTF-8 and can't have more characters than the limit, null for
  // any other. Such a binary needs no counting.
  static #shortText(binary, limit) {
    let text = Bitstring.cachedText(binary);

    if (text === null && Bitstring.byteCount(binary) <= limit) {
      text = Bitstring.toText(binary);
    }

    return typeof text === "string" && text.length <= limit ? text : null;
  }

  // Returns the value of the custom option that says whether the pairs of maps are sorted. Reading it is
  // the first thing Elixir does for a map.
  // Based on Inspect.Map.inspect_as_map/2
  static #sortMapsValue(options) {
    return Interpreter.keywordGet(
      Inspector.#optionValue("custom_options", options.customOptions, options, [
        "Inspect.Map",
        "inspect_as_map",
        2,
      ]),
      Type.atom("sort_maps"),
      Type.nil(),
    );
  }

  // Spells a binary the way a string literal does, up to the printable limit. It doesn't have to be
  // valid UTF-8.
  // Based on Inspect.BitString.inspect/2 and Code.Identifier.escape/4
  static #stringText(binary, {printableLimit}) {
    if (!Inspector.#isValidPrintableLimit(printableLimit)) {
      Interpreter.raiseFunctionClauseError("Code.Identifier", "escape", 4);
    }

    const shortText = Inspector.#shortText(binary, printableLimit);

    if (shortText !== null) return `"${Inspector.escapeText(shortText)}"`;

    // One character more than the limit tells whether something is left
    const runs = Bitstring.leadingUtf8Runs(binary, printableLimit + 1);

    let text = "";
    let remaining = printableLimit;

    for (const run of runs) {
      const isText = typeof run === "string";
      const units = isText ? run.match(TEXT_UNIT_REGEX) : Array.from(run);
      const shownUnits = units.slice(0, remaining);

      text += isText
        ? Inspector.escapeText(shownUnits.join(""))
        : shownUnits.map((byte) => Inspector.#escapeByte(byte)).join("");

      if (shownUnits.length < units.length) return `"${text}" <> ...`;

      remaining -= shownUnits.length;
    }

    return `"${text}"`;
  }

  // Returns the text of a struct printed as a map, without colors and with the default printing function.
  // The width is followed also without pretty. A struct that holds structs nested too deep for the JS
  // stack gets a text too, as otherwise the error the text is for would be lost.
  static #structTextAsMap(struct, opts) {
    const colorsKey = Type.atom("syntax_colors");

    // Elixir puts the options with the syntax for updating a map
    if (Type.mapGet(opts, colorsKey) === undefined) {
      Interpreter.raiseFromFunction(["badkey", colorsKey], ...STRUCT_PRINTER);
    }

    const textOpts = Type.mapPut(
      Type.mapPut(opts, colorsKey, Type.list()),
      Type.atom("inspect_fun"),
      Inspector.#defaultInspectFun(),
    );

    return Inspector.#printWithinStack((isWithoutStructs) => {
      const options = Inspector.#unboxOptions(
        isWithoutStructs
          ? Type.mapPut(textOpts, Type.atom("structs"), Type.boolean(false))
          : textOpts,
      );

      const {doc} = Inspector.#buildDoc(
        Inspector.#plainMapDoc(struct, options.limit, options),
      );

      return InspectAlgebra.format(
        doc,
        Inspector.#optionValue(
          "width",
          Type.mapGet(opts, Type.atom("width")),
          {opts},
          STRUCT_PRINTER,
        ),
      );
    });
  }

  // Returns the document of the term with what is left of the limit and the options for what comes
  // next. The implementation of a built-in type skips a custom inspect_fun, which is what calls it, for
  // the term itself but not for the terms in it.
  static #termDoc(term, options, isInspectFunSkipped = false) {
    return Inspector.#buildDoc(
      Inspector.#termItemDoc(term, options.limit, options),
      isInspectFunSkipped,
    );
  }

  static *#termItemDoc(term, limit, options) {
    return yield {term, limit, options};
  }

  // Returns the text of the term. The options are the ones #parseOptions() gives.
  static #termText(term, options) {
    const result = Inspector.#termDoc(term, options);

    if (Inspector.#isInvalidDoc(result)) {
      Inspector.#raiseInvalidDoc("group", [result.doc, Type.atom("normal")]);
    }

    return InspectAlgebra.format(
      InspectAlgebra.group(result.doc),
      options.width,
    );
  }

  // Returns the options the documents are built with, from their terms by name. The limit is a JS
  // number, or the term itself when it isn't one: Elixir compares the limit with 0 and raises only
  // when it subtracts from it. A float is moved to half below the next integer, which shows as many
  // items and stays distinct from an integer limit. The base isn't checked: Elixir raises for it only
  // when it prints an integer or a byte. The printable limit isn't checked either: it is a JS number,
  // or null when it isn't an integer or :infinity, next to its term. The structs option is checked
  // only when a struct is printed. The colors are null when there are none, so that printing without
  // them doesn't look for one, and they are checked only when a color is looked up. An option that
  // isn't among the values is undefined.
  static #toDocOptions(values) {
    let limit = values.limit;

    if (Type.isInteger(limit) || Type.isFloat(limit)) {
      limit = Type.isInteger(limit)
        ? Number(Type.integerToBigInt(limit))
        : Math.ceil(Type.floatToNumber(limit)) - 0.5;
    } else if (limit !== undefined && Type.atomText(limit) === "infinity") {
      limit = Infinity;
    }

    let printableLimit = null;

    if (Type.isInteger(values.printable_limit)) {
      printableLimit = Number(Type.integerToBigInt(values.printable_limit));
    } else if (
      values.printable_limit !== undefined &&
      Type.atomText(values.printable_limit) === "infinity"
    ) {
      printableLimit = Infinity;
    }

    const inspectFun = values.inspect_fun;

    return {
      base: values.base,
      binaries: values.binaries,
      charLists: values.char_lists,
      charlists: values.charlists,
      customFun:
        inspectFun !== undefined && Inspector.#isProtocolFun(inspectFun)
          ? null
          : inspectFun,
      customOptions: values.custom_options,
      limit,
      limitTerm: values.limit,
      opts: null,
      printableLimit,
      printableLimitTerm: values.printable_limit,
      structs: values.structs,
      syntaxColors:
        values.syntax_colors !== undefined &&
        Type.isEmptyList(values.syntax_colors)
          ? null
          : values.syntax_colors,
    };
  }

  // Returns the options the documents are built with, from boxed ones, which can be any term when an
  // Inspect implementation is called by hand. What they don't have is undefined, and the code that
  // reads it raises what the server does there. Elixir matches on %Inspect.Opts{} for all of them but
  // the limit and the custom options, which it reads from any map.
  static #unboxOptions(opts) {
    const boxedOpts = Inspector.boxedTerm(opts);

    const names = Type.isStruct(boxedOpts, "Inspect.Opts")
      ? DOC_OPTION_NAMES
      : ["custom_options", "limit"];

    const values = Type.isMap(boxedOpts)
      ? Object.fromEntries(
          names.map((name) => [name, Type.mapGet(boxedOpts, Type.atom(name))]),
        )
      : {};

    const options = Inspector.#toDocOptions(values);

    options.opts = boxedOpts;

    options.isIncomplete = DOC_OPTION_NAMES.some(
      (name) => values[name] === undefined,
    );

    return options;
  }

  // Returns the options #parseOptions() gave, with the structs option off.
  static #withoutStructs(options) {
    const values = {...options.values, structs: Type.boolean(false)};

    return {...options, opts: null, structs: values.structs, values};
  }
}
