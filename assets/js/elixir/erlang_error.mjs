"use strict";

import Bitstring from "../bitstring.mjs";
import HologramBoxedError from "../errors/boxed_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// The functions whose failed call has the map a key is missing from among its args, with the
// position of the map.
const KEY_ERROR_MAP_INDEXES = {
  "Elixir.Map": {"get_and_update!/3": 0, "update!/3": 0},
  erlang: {"map_get/2": 1},
  maps: {"get/2": 1, "update/3": 2},
};

// The frame that stays under the one of a private function's or another module's failed clause.
const NORMALIZE_CALLER = {
  module: "ErlangError",
  function: "normalize",
  arityOrArgs: 2,
};

// The exceptions of the {tag, term} reasons whose only field is the term.
const TERM_ERRORS = {
  badfun: "BadFunctionError",
  badmap: "BadMapError",
  badmatch: "MatchError",
  case_clause: "CaseClauseError",
  else_clause: "WithClauseError",
  try_clause: "TryClauseError",
};

// Based on: the :badarg clause of ErlangError.normalize/2. Returns the message for an apply/3 call
// whose module isn't an atom, or null when the frame is of another call.
const badApplyMessage = (frame) => {
  if (
    frame === null ||
    Type.atomText(frame.module) !== "erlang" ||
    Type.atomText(frame.functionName) !== "apply" ||
    !Type.isProperList(frame.arityOrArgs) ||
    Type.listLength(frame.arityOrArgs) !== 3
  ) {
    return null;
  }

  const [module, functionName, args] = Type.listToArray(frame.arityOrArgs);

  if (Type.isAtom(module)) return null;

  const start = "you attempted to apply a function";

  const hint =
    "If you are using Kernel.apply/3, make sure the module is an atom. ";

  if (
    Type.isMap(module) &&
    Type.isAtom(functionName) &&
    Type.mapHas(module, functionName)
  ) {
    const field = Type.isNil(functionName)
      ? ""
      : Type.atomToString(functionName);

    const fieldHint = Type.isAnonymousFunction(
      Type.mapGet(module, functionName),
    )
      ? `If you are trying to invoke an anonymous function in a map/struct, add a dot between the function name and the parenthesis: map.${field}.()`
      : `If you are using the dot syntax, ensure there are no parentheses after the field name, such as map.${field}`;

    return `${start} named ${Interpreter.inspect(functionName)} on a map/struct. ${hint}${fieldHint}`;
  }

  if (Type.isAtom(functionName) && Type.isEmptyList(args)) {
    return `${start} named ${Interpreter.inspect(functionName)} on ${Interpreter.inspect(module)}. ${hint}If you are using the dot syntax, such as module.function(), make sure the left-hand side of the dot is an atom representing a module`;
  }

  return `${start} on ${Interpreter.inspect(module)}. Modules (the first argument of apply) must always be an atom`;
};

// Based on: ErlangError.error_info/3. Asks the formatter that the top frame's error_info names what
// was wrong with the call. Returns the details as a binary and the formatter's own reason (undefined
// when it gives none), or null when there are no details.
// Deps: [:erlang.error/1, :erlang.length/1, :lists.keyfind/3, IO.chardata_to_string/1, String.Chars.to_string/1]
const errorDetails = (reason, stacktrace, frame) => {
  if (frame === null) return null;

  const {arityOrArgs, functionName, location, module} = frame;
  const errorInfoKey = Type.atom("error_info");

  // The server reads the options with Access, so they can also be nil or a map.
  if (Type.isNil(location)) return null;

  const errorInfo = Type.isMap(location)
    ? (Type.mapGet(location, errorInfoKey) ?? Type.nil())
    : Interpreter.accessKeywordListElement(location, errorInfoKey, Type.nil());

  if (!Type.isMap(errorInfo)) return null;

  const fullErrorInfo = Type.mapPut(
    errorInfo,
    Type.atom("pretty_printer"),
    Interpreter.buildFunctionCapture(
      Type.alias("Kernel"),
      Type.atom("inspect"),
      1,
    ),
  );

  const fullLocation = putErrorInfo(location, fullErrorInfo);

  const fullStacktrace = Type.cons(
    Type.tuple([module, functionName, arityOrArgs, fullLocation]),
    Type.listTail(stacktrace),
  );

  const previous = HologramBoxedError.deferring;
  let fragments;

  HologramBoxedError.deferring = true;

  try {
    fragments = Interpreter.applySync(
      Type.mapGet(errorInfo, Type.atom("module")) ?? module,
      Type.mapGet(errorInfo, Type.atom("function")) ??
        Type.atom("format_error"),
      Type.list([reason, fullStacktrace]),
    );
  } catch (error) {
    if (!HologramBoxedError.isError(error)) {
      throw HologramBoxedError.settle(error, previous);
    }

    fragments = Type.map();
  } finally {
    HologramBoxedError.deferring = previous;
  }

  const arity = Type.integerToNumber(
    Type.isInteger(arityOrArgs) ? arityOrArgs : Erlang["length/1"](arityOrArgs),
  );

  if (!Type.isMap(fragments)) {
    Erlang["error/1"](Type.tuple([Type.atom("badmap"), fragments]));
  }

  const argParts = [];

  for (let position = 1; position <= arity; position++) {
    const message = Type.mapGet(fragments, Type.integer(position));

    if (message !== undefined) {
      argParts.push(
        Type.bitstring(`  * ${ordinal(position)} argument: `),
        Elixir_String_Chars["to_string/1"](message),
        Type.bitstring("\n"),
      );
    }
  }

  const ownReason = Type.mapGet(fragments, Type.atom("reason"));

  if (argParts.length > 0) {
    return {
      ownReason,
      content: Bitstring.concat([Type.bitstring(":\n\n"), ...argParts]),
    };
  }

  const general = Type.mapGet(fragments, Type.atom("general")) ?? Type.nil();

  if (Type.isFalsy(general)) return null;

  return {
    ownReason,
    content: Bitstring.concat([
      Type.bitstring(": "),
      Elixir_IO["chardata_to_string/1"](general),
    ]),
  };
};

const exception = (aliasStr, fields) =>
  Type.struct(aliasStr, [
    [Type.atom("__exception__"), Type.boolean(true)],
    ...Object.entries(fields).map(([name, value]) => [Type.atom(name), value]),
  ]);

// Based on: ErlangError.from_stacktrace/1
// Deps: [:erlang.length/1]
const functionFields = (frame) => {
  if (frame === null) {
    return {arity: Type.nil(), function: Type.nil(), module: Type.nil()};
  }

  const {arityOrArgs, functionName, module} = frame;

  const arity = Type.isList(arityOrArgs)
    ? Erlang["length/1"](arityOrArgs)
    : arityOrArgs;

  return {arity, function: functionName, module};
};

const inspectWhole = (term) =>
  Interpreter.inspect(
    term,
    Type.keywordList([
      [Type.atom("pretty"), Type.boolean(true)],
      [Type.atom("limit"), Type.atom("infinity")],
    ]),
  );

// The map a key is missing from, when the frame's args have it, or nil.
const keyErrorTerm = (frame) => {
  if (frame === null || !Type.isProperList(frame.arityOrArgs))
    return Type.nil();

  const args = Type.listToArray(frame.arityOrArgs);
  const module = Type.atomText(frame.module);
  const functionName = Type.atomText(frame.functionName);
  const index =
    KEY_ERROR_MAP_INDEXES[module]?.[`${functionName}/${args.length}`];

  return index === undefined ? Type.nil() : args[index];
};

// The message of the exception for a reason with details, or the given plain one without them.
const messageWithDetails = (details, defaultReason, plainMessage) => {
  if (details === null) return Type.bitstring(plainMessage);

  const reason = details.ownReason ?? Type.bitstring(defaultReason);

  // The server joins the two with <>.
  if (!Type.isBinary(reason)) {
    const errorTag = Type.isBitstring(reason) ? "unit" : "type";

    Interpreter.raiseBitstringConstructionError(1, "binary", errorTag, reason);
  }

  return Bitstring.concat([reason, details.content]);
};

// The server's rule, which gives 21th, not 21st.
const ordinal = (number) =>
  `${number}${["st", "nd", "rd"][number - 1] ?? "th"}`;

// Based on: Keyword.put/3, which puts the error_info in the frame's options on the server.
const putErrorInfo = (options, errorInfo) => {
  const key = Type.atom("error_info");

  if (!Type.isList(options)) {
    Interpreter.raiseFunctionClauseError(
      "Keyword",
      "put",
      3,
      [options, key, errorInfo],
      NORMALIZE_CALLER,
    );
  }

  const result = [Type.tuple([key, errorInfo])];
  let rest = options;

  while (!Type.isEmptyList(rest)) {
    const option = Type.isList(rest) ? Type.listHead(rest) : null;

    if (option === null || !Type.isTupleOfSize(option, 2)) {
      Interpreter.raiseFunctionClauseError(
        "Keyword",
        "delete_key",
        2,
        [rest, key],
        NORMALIZE_CALLER,
      );
    }

    if (Type.tupleGet(option, 0) !== key) result.push(option);

    rest = Type.listTail(rest);
  }

  return Type.list(result);
};

const topFrame = (stacktrace) => {
  if (!Type.isNonemptyList(stacktrace)) return null;

  const frame = Type.listHead(stacktrace);

  if (!Type.isTupleOfSize(frame, 4)) return null;

  const [module, functionName, arityOrArgs, location] =
    Type.tupleToArray(frame);

  return {arityOrArgs, functionName, location, module};
};

// The exception of a reason that is an atom, or null when no clause matches it.
const normalizeAtom = (reason, stacktrace, frame) => {
  switch (Type.atomToString(reason)) {
    case "badarg": {
      const applyMessage = badApplyMessage(frame);

      const message =
        applyMessage === null
          ? messageWithDetails(
              errorDetails(reason, stacktrace, frame),
              "errors were found at the given arguments",
              "argument error",
            )
          : Type.bitstring(applyMessage);

      return exception("ArgumentError", {message});
    }

    case "badarith":
      return Type.errorStruct(
        "ArithmeticError",
        "bad argument in arithmetic expression",
      );

    case "cond_clause":
      return exception("CondClauseError", {});

    case "function_clause":
      return exception("FunctionClauseError", {
        ...functionFields(frame),
        args: Type.nil(),
        clauses: Type.nil(),
        kind: Type.nil(),
      });

    case "system_limit":
      return exception("SystemLimitError", {
        message: messageWithDetails(
          errorDetails(reason, stacktrace, frame),
          "a system limit has been reached due to errors at the given arguments",
          "a system limit has been reached",
        ),
      });

    case "undef":
      return exception("UndefinedFunctionError", {
        ...functionFields(frame),
        message: Type.nil(),
        reason: Type.nil(),
      });

    default:
      return null;
  }
};

// The exception of a {tag, term} reason, or null when no clause matches it.
const normalizePair = (tag, term, frame) => {
  if (Object.hasOwn(TERM_ERRORS, tag)) {
    return exception(TERM_ERRORS[tag], {term});
  }

  switch (tag) {
    case "badarg":
      return Type.errorStruct(
        "ArgumentError",
        `argument error: ${Interpreter.inspect(term)}`,
      );

    case "badarity":
      return Type.isTupleOfSize(term, 2)
        ? exception("BadArityError", {
            args: Type.tupleGet(term, 1),
            function: Type.tupleGet(term, 0),
          })
        : null;

    case "badkey":
      return exception("KeyError", {
        key: term,
        message: Type.nil(),
        term: keyErrorTerm(frame),
      });

    default:
      return null;
  }
};

// The exception of a {tag, term1, term2} reason, or null when no clause matches it.
const normalizeTriple = (tag, term1, term2) => {
  switch (tag) {
    case "badbool":
      return exception("BadBooleanError", {operator: term1, term: term2});

    case "badkey": {
      const message = Type.isMap(term2)
        ? Type.nil()
        : Type.bitstring(
            `key ${Interpreter.inspect(term1)} not found in: ${inspectWhole(term2)}\n\nIf you are using the dot syntax, such as map.field, make sure the left-hand side of the dot is a map`,
          );

      return exception("KeyError", {key: term1, message, term: term2});
    }

    // Elixir 1.20 has neither the exception nor the clause.
    case "badstruct":
      return Interpreter.moduleProxy(Type.alias("BadStructError"))
        ? exception("BadStructError", {struct: term1, term: term2})
        : null;

    default:
      return null;
  }
};

const normalizeKnown = (reason, stacktrace, frame) => {
  if (Type.isAtom(reason)) return normalizeAtom(reason, stacktrace, frame);

  if (!Type.isTuple(reason) || Type.tupleSize(reason) < 2) return null;

  const [tag, ...terms] = Type.tupleToArray(reason);
  const tagText = Type.atomText(tag);

  switch (terms.length) {
    case 1:
      return normalizePair(tagText, terms[0], frame);

    case 2:
      return normalizeTriple(tagText, terms[0], terms[1]);

    default:
      return null;
  }
};

// Hand-ported, not compiled: with the functions only it needs, the compiled form would add about
// 1.8 KB (Brotli) to every page.
const Elixir_ErlangError = {
  // TODO: in #2996, when the async transform goes and compiled code pauses at Task.await/1 itself,
  // let a formatter named by an error_info await a task. Until then its details are left out, as
  // applySync() raises for it and an error of a formatter is ignored.
  // Deps: [:erlang.error/1, :erlang.length/1, :lists.keyfind/3, IO.chardata_to_string/1, String.Chars.to_string/1]
  "normalize/2": (reason, stacktrace) => {
    const frame = topFrame(stacktrace);
    const known = normalizeKnown(reason, stacktrace, frame);

    if (known !== null) return known;

    const details = errorDetails(reason, stacktrace, frame);

    return exception("ErlangError", {
      original: reason,
      reason: details?.content ?? Type.nil(),
    });
  },
};

export default Elixir_ErlangError;
