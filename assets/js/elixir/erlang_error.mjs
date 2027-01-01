"use strict";

import {
  Bitstring,
  HologramBoxedError,
  Interpreter,
  Type,
  WaitingCall,
} from "./error_deps.mjs";

// The call stack frames of the functions the port stands for besides its own (see
// Interpreter.withFrame()).
const ERROR_INFO_FRAME = {
  module: "ErlangError",
  moduleIsAtom: false,
  function: "error_info",
  arityOrArgs: 3,
  file: null,
  line: null,
  errorInfo: null,
  hidden: false,
  site: 0,
};

const KEYWORD_PUT_FRAME = {
  ...ERROR_INFO_FRAME,
  module: "Keyword",
  function: "put",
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

// The call of the formatter that the top frame's error_info names, as its module, function and args, or
// null when there is none.
// Deps: [:lists.keyfind/3]
const formatterCall = (reason, stacktrace, frame) => {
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

  return [
    Type.mapGet(errorInfo, Type.atom("module")) ?? module,
    Type.mapGet(errorInfo, Type.atom("function")) ?? Type.atom("format_error"),
    Type.list([reason, fullStacktrace]),
  ];
};

// What the formatter's result says was wrong with the call. Returns the details as a binary and the
// formatter's own reason (undefined when it gives none), or null when there are no details.
// Deps: [:erlang.error/1, :erlang.length/1, IO.chardata_to_string/1, String.Chars.to_string/1]
const readFragments = (fragments, arityOrArgs) => {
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

// Based on: ErlangError.error_info/3. Asks the formatter what was wrong with the call, and returns the
// details (see readFragments()), or null when there are none. With canWait it returns a WaitingCall
// that gives them when there is a formatter to ask. An error of the formatter gives no details, but a
// throw or an exit goes on to the caller, and so does an error of its result, like a term that isn't a
// map. Runs under ERROR_INFO_FRAME.
// Deps: [:erlang.error/1, :erlang.length/1, :lists.keyfind/3, IO.chardata_to_string/1, String.Chars.to_string/1]
const askFormatter = (reason, stacktrace, frame, canWait) => {
  const call = formatterCall(reason, stacktrace, frame);

  if (call === null) return null;

  const finish = (fragments) => readFragments(fragments, frame.arityOrArgs);

  if (canWait) {
    return new WaitingCall(
      (scheduler) => scheduler.apply(...call),
      finish,
      (error) => {
        if (!HologramBoxedError.isError(error)) throw error;

        return finish(Type.map());
      },
    );
  }

  const previous = HologramBoxedError.deferring;
  let fragments;

  HologramBoxedError.deferring = true;

  try {
    fragments = Interpreter.applySync(...call);
  } catch (error) {
    if (!HologramBoxedError.isError(error)) {
      throw HologramBoxedError.settle(error, previous);
    }

    fragments = Type.map();
  } finally {
    HologramBoxedError.deferring = previous;
  }

  return finish(fragments);
};

// Returns what buildException gives for the details of askFormatter(), or with canWait a WaitingCall that
// gives it. On the server the details come from a private function, so only that step has its frame.
// Deps: [:erlang.error/1, :erlang.length/1, :lists.keyfind/3, IO.chardata_to_string/1, String.Chars.to_string/1]
const withErrorDetails = (
  reason,
  stacktrace,
  frame,
  canWait,
  buildException,
) => {
  const step = () => askFormatter(reason, stacktrace, frame, canWait);

  return canWait
    ? new WaitingCall(
        (scheduler) => scheduler.waitingStep(ERROR_INFO_FRAME, step),
        buildException,
      )
    : buildException(Interpreter.withFrame(ERROR_INFO_FRAME, step));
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
const putErrorInfo = (options, errorInfo) =>
  Interpreter.withFrame(KEYWORD_PUT_FRAME, () => {
    const key = Type.atom("error_info");

    if (!Type.isList(options)) {
      Interpreter.raiseFunctionClauseError("Keyword", "put", 3, [
        options,
        key,
        errorInfo,
      ]);
    }

    return Type.cons(
      Type.tuple([key, errorInfo]),
      Interpreter.keywordDeleteKey(options, key, KEYWORD_PUT_FRAME),
    );
  });

const topFrame = (stacktrace) => {
  if (!Type.isNonemptyList(stacktrace)) return null;

  const frame = Type.listHead(stacktrace);

  if (!Type.isTupleOfSize(frame, 4)) return null;

  const [module, functionName, arityOrArgs, location] =
    Type.tupleToArray(frame);

  return {arityOrArgs, functionName, location, module};
};

// The exception of a reason that is an atom, or null when no clause matches it. With canWait it can be a
// WaitingCall that gives the exception.
const normalizeAtom = (reason, stacktrace, frame, canWait) => {
  switch (Type.atomToString(reason)) {
    case "badarg": {
      const applyMessage = badApplyMessage(frame);

      if (applyMessage !== null) {
        return Type.errorStruct("ArgumentError", applyMessage);
      }

      return withErrorDetails(reason, stacktrace, frame, canWait, (details) =>
        exception("ArgumentError", {
          message: messageWithDetails(
            details,
            "errors were found at the given arguments",
            "argument error",
          ),
        }),
      );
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
      return withErrorDetails(reason, stacktrace, frame, canWait, (details) =>
        exception("SystemLimitError", {
          message: messageWithDetails(
            details,
            "a system limit has been reached due to errors at the given arguments",
            "a system limit has been reached",
          ),
        }),
      );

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
const normalizePair = (tag, term, stacktrace) => {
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
        term: HologramBoxedError.keyErrorTerm(stacktrace),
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

const normalizeKnown = (reason, stacktrace, frame, canWait) => {
  if (Type.isAtom(reason)) {
    return normalizeAtom(reason, stacktrace, frame, canWait);
  }

  if (!Type.isTuple(reason) || Type.tupleSize(reason) < 2) return null;

  const [tag, ...terms] = Type.tupleToArray(reason);
  const tagText = Type.atomText(tag);

  switch (terms.length) {
    case 1:
      return normalizePair(tagText, terms[0], stacktrace);

    case 2:
      return normalizeTriple(tagText, terms[0], terms[1]);

    default:
      return null;
  }
};

// Hand-ported, not compiled: the compiled form would bring the functions only it needs into the error
// bundle. They took about 1.8 KB (Brotli) when this code was still in the runtime bundle.
// The scheduler's entry block of this function gives it one more argument, canWait. When it's true, it
// returns a WaitingCall (erts/waiting_call.mjs) in place of the result when the error may name a
// formatter, which can wait. Without it, it makes a plain call, and the details of a formatter that
// waits are left out, since waiting raises there and an error of a formatter gives no details.
const Elixir_ErlangError = {
  // Deps: [:erlang.error/1, :erlang.length/1, :lists.keyfind/3, IO.chardata_to_string/1, String.Chars.to_string/1]
  "normalize/2": (reason, stacktrace, canWait) => {
    const frame = topFrame(stacktrace);
    const known = normalizeKnown(reason, stacktrace, frame, canWait);

    if (known !== null) return known;

    return withErrorDetails(reason, stacktrace, frame, canWait, (details) =>
      exception("ErlangError", {
        original: reason,
        reason: details?.content ?? Type.nil(),
      }),
    );
  },
};

export default Elixir_ErlangError;
