"use strict";

import {assert} from "../../../assets/node_modules/chai/index.js";

import Batches from "../../../assets/js/batches.mjs";
import Bitstring from "../../../assets/js/bitstring.mjs";
import CallStack from "../../../assets/js/erts/call_stack.mjs";
import ComponentRegistry from "../../../assets/js/component_registry.mjs";
import Config from "../../../assets/js/config.mjs";
import DataLayer from "../../../assets/js/data_layer.mjs";
import Elixir_Code from "../../../assets/js/elixir/code.mjs";
import Elixir_Exception from "../../../assets/js/elixir/exception.mjs";
import Elixir_FunctionClauseError from "../../../assets/js/elixir/function_clause_error.mjs";
import Elixir_Hologram_Query_Stage from "../../../assets/js/elixir/hologram/query/stage.mjs";
import Elixir_Kernel from "../../../assets/js/elixir/kernel.mjs";
import Erlang from "../../../assets/js/erlang/erlang.mjs";
import Erlang_Binary from "../../../assets/js/erlang/binary.mjs";
import Erlang_Code from "../../../assets/js/erlang/code.mjs";
import Erlang_Erl_Erts_Errors from "../../../assets/js/erlang/erl_erts_errors.mjs";
import Erlang_Erl_Kernel_Errors from "../../../assets/js/erlang/erl_kernel_errors.mjs";
import Erlang_Erl_Stdlib_Errors from "../../../assets/js/erlang/erl_stdlib_errors.mjs";
import Erlang_Erts_Internal from "../../../assets/js/erlang/erts_internal.mjs";
import Erlang_File from "../../../assets/js/erlang/file.mjs";
import Erlang_Filelib from "../../../assets/js/erlang/filelib.mjs";
import Erlang_Filename from "../../../assets/js/erlang/filename.mjs";
import Erlang_Init from "../../../assets/js/erlang/init.mjs";
import Erlang_Lists from "../../../assets/js/erlang/lists.mjs";
import Erlang_Maps from "../../../assets/js/erlang/maps.mjs";
import Erlang_Math from "../../../assets/js/erlang/math.mjs";
import Erlang_Os from "../../../assets/js/erlang/os.mjs";
import Erlang_Persistent_Term from "../../../assets/js/erlang/persistent_term.mjs";
import Erlang_Rand from "../../../assets/js/erlang/rand.mjs";
import Erlang_Re from "../../../assets/js/erlang/re.mjs";
import Erlang_Sets from "../../../assets/js/erlang/sets.mjs";
import Erlang_Unicode from "../../../assets/js/erlang/unicode.mjs";
import Erlang_Uri_String from "../../../assets/js/erlang/uri_string.mjs";
import Erlang_Zlib from "../../../assets/js/erlang/zlib.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Hologram from "../../../assets/js/hologram.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import RegexParseError from "../../../assets/js/erts/regex/regex_parse_error.mjs";
import RegexParser from "../../../assets/js/erts/regex/regex_parser.mjs";
import Renderer from "../../../assets/js/renderer.mjs";
import ScriptEvaluator from "../../../assets/js/script_evaluator.mjs";
import Serializer from "../../../assets/js/serializer.mjs";
import Type from "../../../assets/js/type.mjs";
import Utils from "../../../assets/js/utils.mjs";

export {assert} from "../../../assets/node_modules/chai/index.js";

import {JSDOM} from "../../../assets/node_modules/jsdom/lib/api.js";
export {JSDOM};

import * as sinon from "../../../assets/node_modules/sinon/pkg/sinon-esm.js";
export {sinon};
export {h as vnode} from "../../../assets/js/vendor/snabbdom/build/index.js";

export const UUID_REGEX =
  /^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;

// The depth the tests of deeply nested terms use. Plain recursion overflows the stack well before it.
export const DEEP_NESTING = 50_000;

// How deepTermFixture() can wrap a term, once for each level.
const DEEP_TERM_WRAPPERS = {
  compiledFun: (term) =>
    Type.compiledFunction(
      Type.atom("my_module"),
      "-f/1-fun-0-",
      1,
      0,
      123,
      [term],
      () => null,
    ),
  improperList: (term) => Type.improperList([term, Type.integer(1)]),
  list: (term) => Type.list([term]),
  mapKey: (term) => Type.map([[term, Type.integer(1)]]),
  mapValue: (term) => Type.map([[Type.atom("a"), term]]),
  nativeRecord: (term) => nativeRecordFixture([term, Type.integer(1)]),
  tuple: (term) => Type.tuple([term]),
};

// "mix" goes through all the other shapes in turn.
export const DEEP_TERM_SHAPES = [...Object.keys(DEEP_TERM_WRAPPERS), "mix"];

// What a boxed error names itself: the exception module and what it says about
// itself. Its message carries the whole report a browser prints for an error
// nobody caught, so the two parts are put back together here.
export function boxedErrorMessage(error) {
  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  return `(${error.type}) ${error.text}`;
}

// Asserts that the call raises when its writes take the running batch one byte over the limit, leaving
// the batch as it was, and goes through when they take it exactly to the limit.
export function assertBatchLimit(callable) {
  const {writes} = Batches.current();
  const before = [...writes];
  const maxBatchSize = Config.maxBatchSize;

  callable();
  const size = Buffer.byteLength(JSON.stringify(writes));
  const count = writes.length;
  writes.length = before.length;

  try {
    Config.maxBatchSize = size - 1;

    assertBoxedError(
      callable,
      "Hologram.WriteBatchTooLargeError",
      `this action's writes are too big to send: ${size} bytes, and the limit is ${size - 1} bytes - make them in smaller actions`,
    );

    assert.deepStrictEqual(writes, before);

    Config.maxBatchSize = size;
    callable();

    assert.isAbove(count, before.length);
    assert.equal(writes.length, count);
  } finally {
    Config.maxBatchSize = maxBatchSize;
  }
}

export function assertBoxedError(
  callable,
  expectedErrorType,
  expectedErrorMessage,
) {
  let error;

  try {
    callable();
  } catch (e) {
    error = e;
  }

  assertCapturedBoxedError(error, expectedErrorType, expectedErrorMessage);
}

export async function assertBoxedErrorAsync(
  asyncCallable,
  expectedErrorType,
  expectedErrorMessage,
) {
  let error;

  try {
    await asyncCallable();
  } catch (e) {
    error = e;
  }

  assertCapturedBoxedError(error, expectedErrorType, expectedErrorMessage);
}

export function assertBoxedFalse(boxed) {
  assert.isTrue(Type.isFalse(boxed));
}

export function assertBoxedStrictEqual(left, right) {
  if (!Interpreter.isStrictlyEqual(left, right)) {
    const inspectLeft = Interpreter.inspect(left);
    const inspectRight = Interpreter.inspect(right);
    const failMessage = `expected (boxed) ${inspectLeft} to strictly equal (boxed) ${inspectRight}`;

    assert.fail(failMessage);
  }
}

export function assertBoxedTrue(boxed) {
  assert.isTrue(Type.isTrue(boxed));
}

// Asserts that the call raises the error code that can't wait gives when it gets the promise a
// fun built by asyncFunFixture() returns, called from the given caller, or from code that names
// none.
export function assertCallbackCantWaitError(callable, caller = null) {
  const reason =
    caller === null
      ? "it was called from code that can't wait for it"
      : `it was called from ${caller}, which can't wait for it`;

  assertBoxedError(
    callable,
    "Hologram.MisuseError",
    buildCantWaitErrorMsg("the anonymous function in MyModule", reason),
  );
}

function assertCapturedBoxedError(
  error,
  expectedErrorType,
  expectedErrorMessage,
) {
  const isRegex = expectedErrorMessage instanceof RegExp;

  const expectedMessageDisplay = isRegex
    ? expectedErrorMessage.toString()
    : expectedErrorMessage;

  const failMessagePrefix = `\nexpected:\n${expectedErrorType}: ${expectedMessageDisplay}\n`;

  if (!error) {
    assert.fail(failMessagePrefix + "but got no error");
  }

  if (!(error instanceof HologramBoxedError)) {
    assert.fail(
      failMessagePrefix + `but got:\n${error.name}: ${error.message}`,
    );
  }

  const receivedErrorType = Interpreter.getErrorType(error);

  // The blamed struct is compared, matching the Elixir consistency helper,
  // which resolves the expected message through Exception.blame/3 as well.
  const receivedErrorMessage = Interpreter.resolveErrorMessage(
    error.blamedStruct,
  );

  const typeMatches = receivedErrorType === expectedErrorType;

  // The derived message text is compared, not the struct shape - errors
  // raised as field-bearing structs and errors raised with an eager :message
  // both pass when they produce the expected text.
  const messageMatches = isRegex
    ? expectedErrorMessage.test(receivedErrorMessage)
    : receivedErrorMessage === expectedErrorMessage;

  if (!typeMatches || !messageMatches) {
    assert.fail(
      failMessagePrefix +
        `but got:\n${receivedErrorType}: ${receivedErrorMessage}`,
    );
  }
}

// Asserts that what the callable queued with queueMicrotask raises one error, of the given class
// and with the given message (see errorsRaisedLater).
export function assertRaisedLater(callable, errorClass, message) {
  const errors = errorsRaisedLater(callable);

  assert.equal(errors.length, 1);
  assert.instanceOf(errors[0], errorClass);
  assert.equal(errors[0].message, message);
}

export function assertRegexParseError(source, message, position, opts = {}) {
  let error = null;

  try {
    RegexParser.parse(source, opts);
  } catch (thrownError) {
    error = thrownError;
  }

  assert.instanceOf(error, RegexParseError);
  assert.equal(error.message, message);
  assert.equal(error.position, position);
}

// An anonymous function whose body waits without setting a timer, for tests
// that check code which can't wait raises and so never waits for the fun.
export function waitingFunFixture(paramNames, body) {
  return Type.anonymousFunction(
    paramNames.length,
    [
      {
        params: (_context) =>
          paramNames.map((name) => Type.variablePattern(name)),
        guards: [],
        body: async (context) => {
          await Promise.resolve();
          return body(context);
        },
      },
    ],
    contextFixture(),
  );
}

// Builds an anonymous function whose body returns a promise. The earlier an
// integer 1-3 first argument is in a list, the later the promise resolves, so a
// port that doesn't wait for each callback before the next one gets the order
// wrong. Each call logs its start and end to calls.
export function asyncFunFixture(paramNames, body, calls = []) {
  return Type.anonymousFunction(
    paramNames.length,
    [
      {
        params: (_context) =>
          paramNames.map((name) => Type.variablePattern(name)),
        guards: [],
        body: async (context) => {
          const first = context.vars[paramNames[0]];
          calls.push(["start", first]);

          const delay = Type.isInteger(first)
            ? 4 - Type.integerToNumber(first)
            : 0;
          await new Promise((resolve) => setTimeout(resolve, delay));

          calls.push(["end", first]);

          return body(context);
        },
      },
    ],
    contextFixture(),
  );
}

export function buildArgumentErrorMsg(argumentIndex, message) {
  return buildMultiArgumentErrorMsg([[argumentIndex, message]]);
}

// Keep this message in sync with build_bad_arity_error_msg in Hologram.Commons.TestUtils.
export function buildBadArityErrorMsg(fun, args) {
  let count = "no arguments";

  if (args.length > 0) {
    const inspectedArgs = args
      .map((arg) => Interpreter.inspect(arg))
      .join(", ");
    const noun = args.length === 1 ? "argument" : "arguments";

    count = `${args.length} ${noun} (${inspectedArgs})`;
  }

  return `${Interpreter.inspect(fun)} with arity ${fun.arity} called with ${count}`;
}

// Keep this message in sync with build_bad_function_error_msg in Hologram.Commons.TestUtils.
export function buildBadFunctionErrorMsg(term) {
  return "expected a function, got: " + Interpreter.inspect(term);
}

// Keep this message in sync with build_bad_map_error_msg in Hologram.Commons.TestUtils.
export function buildBadMapErrorMsg(arg) {
  return "expected a map, got:\n\n    " + Interpreter.inspect(arg) + "\n";
}

// Keep this message in sync with Interpreter.raiseCantWaitError().
export function buildCantWaitErrorMsg(waiter, reason) {
  return (
    `${waiter} awaits a task with Task.await/1, but ${reason}. ` +
    "Code can't wait in a template, init/2, a derived field, a callback JavaScript calls " +
    "or a function called in a way the compiler can't follow, like apply/3 or a function " +
    "capture passed around. Await the task in an action instead, or use a for comprehension " +
    "in place of the callback."
  );
}

// Keep this message in sync with build_case_clause_error_msg in Hologram.Commons.TestUtils.
export function buildCaseClauseErrorMsg(arg) {
  return "no case clause matching:\n\n    " + Interpreter.inspect(arg) + "\n";
}

// Keep this message in sync with build_erlang_error_msg in Hologram.Commons.TestUtils.
export function buildErlangErrorMsg(message) {
  return `Erlang error: ${message}`;
}

// Builds the message a clause mismatch produces when no attempted clauses are
// reported, which is what a unit test sees - the clause heads are registered by
// the runtime script, which unit tests don't run.
// Keep this message in sync with build_function_clause_error_msg in Hologram.Commons.TestUtils.
export function buildFunctionClauseErrorMsg(funName, args = null) {
  let argsInfo = "";

  if (args && args.length > 0) {
    argsInfo = Array.from(args).reduce(
      (acc, arg, idx) =>
        `${acc}\n    # ${idx + 1}\n    ${Interpreter.inspect(arg)}\n`,
      `\n\nThe following arguments were given to ${funName}:\n`,
    );
  }

  return `no function clause matching in ${funName}${argsInfo}`;
}

// Keep this message in sync with build_key_error_msg in Hologram.Commons.TestUtils.
export function buildKeyErrorMsg(key, map) {
  const opts = Type.keywordList([
    [
      Type.atom("custom_options"),
      Type.keywordList([[Type.atom("sort_maps"), Type.boolean(true)]]),
    ],
  ]);

  return `key ${Interpreter.inspect(key)} not found in:\n\n    ${Interpreter.inspect(map, opts)}\n`;
}

// Keep this message in sync with build_match_error_msg in Hologram.Commons.TestUtils.
export function buildMatchErrorMsg(right) {
  return (
    "no match of right hand side value:\n\n    " +
    Interpreter.inspect(right) +
    "\n"
  );
}

// Builds the message for errors at multiple arguments from [index, message]
// entries. Entries with a nullish message are skipped.
// Keep this message in sync with build_multi_argument_error_msg in Hologram.Commons.TestUtils.
export function buildMultiArgumentErrorMsg(entries) {
  const bullets = entries
    .filter(([_index, message]) => message != null)
    .map(
      ([index, message]) =>
        `  * ${Utils.ordinal(index)} argument: ${message}\n`,
    )
    .join("");

  return `errors were found at the given arguments:\n\n${bullets}`;
}

// Keep this message in sync with build_try_clause_error_msg in Hologram.Commons.TestUtils.
export function buildTryClauseErrorMsg(arg) {
  return "no try clause matching:\n\n    " + Interpreter.inspect(arg) + "\n";
}

// Keep this message in sync with build_undefined_function_error_msg in Hologram.Commons.TestUtils.
export function buildUndefinedFunctionErrorMsg(
  module,
  functionName,
  arity,
  isModuleAvailable = true,
) {
  const moduleName = Interpreter.inspect(module);

  if (isModuleAvailable) {
    return `function ${moduleName}.${functionName}/${arity} is undefined or private`;
  }

  return `function ${moduleName}.${functionName}/${arity} is undefined (module ${moduleName} is not available). Make sure the module name is correct and has been specified in full (or that an alias has been defined)`;
}

// Keep this message in sync with build_with_clause_error_msg in Hologram.Commons.TestUtils.
export function buildWithClauseErrorMsg(arg) {
  return "no with clause matching:\n\n    " + Interpreter.inspect(arg) + "\n";
}

export function callsInOrder(elems) {
  return elems.flatMap((elem) => [
    ["start", elem],
    ["end", elem],
  ]);
}

export async function catchAsync(callable) {
  try {
    await callable();
  } catch (e) {
    return e;
  }

  return null;
}

// The real ScriptEvaluator.compile, which defineRuntimeGlobals replaces with compileInTestRealm.
export const compileInScriptElement = ScriptEvaluator.compile;

// Compiles code into a function the way ScriptEvaluator.compile does, in the tests' own realm.
export function compileInTestRealm(code) {
  return new Function("context", "Type", "Interpreter", code);
}

export function componentRegistryEntryFixture(data = {}) {
  let {module} = data;

  if (typeof module === "undefined") {
    module = Type.alias("MyModule");
  }

  return Type.map([
    [Type.atom("module"), module],
    [Type.atom("struct"), Type.componentStruct(data)],
  ]);
}

export function contextFixture(data = {}) {
  let {module, stacktrace, vars} = data;

  if (typeof module === "undefined") {
    module = "MyModule";
  }

  if (typeof vars === "undefined") {
    vars = {};
  }

  return Interpreter.buildContext({
    module: module,
    stacktrace: stacktrace,
    vars: vars,
  });
}

// Builds the leaf nested the given number of levels deep in containers of the given shape, one of
// DEEP_TERM_SHAPES.
export function deepTermFixture(
  shape,
  {depth = DEEP_NESTING, leaf = Type.integer(1)} = {},
) {
  const wrappers =
    shape === "mix"
      ? Object.values(DEEP_TERM_WRAPPERS)
      : [DEEP_TERM_WRAPPERS[shape]];

  let term = leaf;

  for (let i = 0; i < depth; ++i) {
    term = wrappers[i % wrappers.length](term);
  }

  return term;
}

// Builds nested proper lists with the leaf the given number of levels deep, which flatten to an
// integer 1 for each level, the leaf, then an integer 2 for each level.
export function deepCharDataFixture({
  depth = DEEP_NESTING,
  leaf = Type.list(),
} = {}) {
  const integer1 = Type.integer(1);
  const integer2 = Type.integer(2);

  let charData = leaf;

  for (let i = 0; i < depth; ++i) {
    charData = Type.list([integer1, charData, integer2]);
  }

  return charData;
}

// Builds an iolist with the leaf nested the given number of levels deep, which gives a byte 1 for
// each level, the leaf's bytes, then a byte 2 for each level. Every other level is an improper list.
export function deepIolistFixture({
  depth = DEEP_NESTING,
  leaf = Type.list(),
} = {}) {
  const byte1 = Type.integer(1);
  const byte2 = Type.integer(2);
  const binary2 = Bitstring.fromBytes([2]);

  let iolist = leaf;

  for (let i = 0; i < depth; ++i) {
    iolist =
      i % 2 === 0
        ? Type.list([byte1, iolist, byte2])
        : Type.improperList([byte1, iolist, binary2]);
  }

  return iolist;
}

// Runs the function and returns how many times it called the UTF-8 decoder.
export function countDecodeCalls(fun) {
  const decodeSpy = sinon.spy(ERTS.utf8Decoder, "decode");

  try {
    fun();
    return decodeSpy.callCount;
  } finally {
    decodeSpy.restore();
  }
}

function defineElixirArithmeticErrorModule() {
  const unaryOps = ["+", "-"];
  const binaryOps = ["*", "+", "-", "/"];
  const binaryFuns = ["div", "rem"];
  const bitwiseBinaryFuns = ["band", "bor", "bsl", "bsr", "bxor"];

  // Mirrors ArithmeticError.blame/2: an :erlang frame with the failed call's
  // args at the top of the stacktrace renders the operation into the message.
  const buildOperationText = (functionName, args) => {
    const inspected = args.map((arg) => Interpreter.inspect(arg));

    if (args.length === 1 && unaryOps.includes(functionName)) {
      return `: ${functionName}(${inspected[0]})`;
    }

    if (args.length === 2 && binaryOps.includes(functionName)) {
      return `: ${inspected[0]} ${functionName} ${inspected[1]}`;
    }

    if (args.length === 2 && binaryFuns.includes(functionName)) {
      return `: ${functionName}(${inspected[0]}, ${inspected[1]})`;
    }

    if (args.length === 2 && bitwiseBinaryFuns.includes(functionName)) {
      return `: Bitwise.${functionName}(${inspected[0]}, ${inspected[1]})`;
    }

    if (args.length === 1 && functionName === "bnot") {
      return `: Bitwise.bnot(${inspected[0]})`;
    }

    return "";
  };

  return {
    "blame/2": (struct, stacktrace) => {
      const topFrame =
        Type.isList(stacktrace) && !Type.isEmptyList(stacktrace)
          ? Type.listHead(stacktrace)
          : undefined;

      let operationText = "";

      if (
        topFrame !== undefined &&
        Type.isAtom(Type.tupleGet(topFrame, 0)) &&
        Type.atomToString(Type.tupleGet(topFrame, 0)) === "erlang" &&
        Type.isList(Type.tupleGet(topFrame, 2))
      ) {
        operationText = buildOperationText(
          Type.atomToString(Type.tupleGet(topFrame, 1)),
          Type.listToArray(Type.tupleGet(topFrame, 2)),
        );
      }

      const message =
        Bitstring.toText(Type.mapGet(struct, Type.atom("message"))) +
        operationText;

      return Type.tuple([
        Type.errorStruct("ArithmeticError", message),
        stacktrace,
      ]);
    },
  };
}

function defineElixirEnumModule() {
  return {
    "reverse/1": (term) => {
      if (Type.isTuple(term)) {
        return Type.tuple(Type.tupleToArray(term).toReversed());
      }

      if (Type.isProperList(term)) {
        return Type.list(Type.listToArray(term).toReversed());
      }

      throw new HologramInterpreterError(
        `not a proper list or tuple: ${inspectEx(term)}`,
      );
    },
  };
}

// The module, function and arity of a boxed stacktrace's raising frame, as
// ErlangError.normalize/2 reads them: all nil without a frame.
function topFrameMfa(stacktrace) {
  const topFrame = CallStack.unboxTopFrame(stacktrace);

  if (topFrame === null) {
    return [Type.nil(), Type.nil(), Type.nil()];
  }

  const arity = Type.isList(topFrame.arityOrArgs)
    ? Type.integer(Type.listLength(topFrame.arityOrArgs))
    : topFrame.arityOrArgs;

  return [topFrame.module, topFrame.function, arity];
}

function defineElixirExceptionModule() {
  const moduleObj = {
    // Mirrors Exception.blame(:error, reason, stacktrace): the reason is
    // normalized and the exception module's blame/2 callback refines the
    // result when the module defines one.
    "blame/3": (kind, reason, stacktrace) => {
      const struct = moduleObj["normalize/3"](kind, reason, stacktrace);
      const structModule = Type.mapGet(struct, Type.atom("__struct__"));
      const moduleProxy = Interpreter.moduleProxy(structModule);

      if (moduleProxy && "blame/2" in moduleProxy) {
        return moduleProxy["blame/2"](struct, stacktrace);
      }

      return Type.tuple([struct, stacktrace]);
    },

    // Mirrors Exception.format_mfa/3, which spells a call the way source
    // would.
    "format_mfa/3": (module, fun, arity) =>
      Type.bitstring(
        formatMfa(module, Type.atomToString(fun), Type.integerToNumber(arity)),
      ),

    // Mirrors Exception.message/1, which delegates to the exception module's
    // message/1 callback. When a test defines the exception module as a
    // global, it is dispatched to. Otherwise the default defexception
    // callback (return the :message field) is mirrored directly, with the
    // inspected struct as a fallback for exceptions without a message field
    // whose modules are not defined.
    "message/1": (struct) => {
      const structModule = Type.mapGet(struct, Type.atom("__struct__"));
      const moduleProxy = Interpreter.moduleProxy(structModule);

      if (moduleProxy && "message/1" in moduleProxy) {
        return moduleProxy["message/1"](struct);
      }

      const message = Type.mapGet(struct, Type.atom("message"));

      if (message !== undefined) {
        return message;
      }

      return Type.bitstring(Interpreter.inspect(struct));
    },

    // Mirrors Exception.normalize(:error, reason, stacktrace): an exception
    // struct passes through unchanged, bare reasons become their exception
    // structs via the ErlangError.normalize clauses (only the ones exercised
    // by tests are mirrored), and any other bare reason is wrapped in an
    // ErlangError struct.
    "normalize/3": (_kind, reason, stacktrace) => {
      if (Type.isStruct(reason)) {
        return reason;
      }

      if (Type.isAtom(reason) && Type.atomToString(reason) === "badarg") {
        const applyMessage = deriveApplyErrorMessage(stacktrace);

        if (applyMessage !== null) {
          return Type.errorStruct("ArgumentError", applyMessage);
        }

        const message = deriveErrorInfoMessage(reason, stacktrace);

        return Type.errorStruct("ArgumentError", message ?? "argument error");
      }

      if (Type.isAtom(reason) && Type.atomToString(reason) === "undef") {
        // Mirrors ErlangError.normalize(:undef, stacktrace), which reads the
        // missing function from the raising frame.
        const [module, fun, arity] = topFrameMfa(stacktrace);

        return Type.struct("UndefinedFunctionError", [
          [Type.atom("__exception__"), Type.boolean(true)],
          [Type.atom("arity"), arity],
          [Type.atom("function"), fun],
          [Type.atom("message"), Type.nil()],
          [Type.atom("module"), module],
          [Type.atom("reason"), Type.nil()],
        ]);
      }

      if (
        Type.isAtom(reason) &&
        Type.atomToString(reason) === "function_clause"
      ) {
        // Mirrors ErlangError.normalize(:function_clause, stacktrace), which
        // reads the function from the raising frame and leaves the args, the
        // clauses and the kind to blame/2.
        const [module, fun, arity] = topFrameMfa(stacktrace);

        return Type.struct("FunctionClauseError", [
          [Type.atom("__exception__"), Type.boolean(true)],
          [Type.atom("args"), Type.nil()],
          [Type.atom("arity"), arity],
          [Type.atom("clauses"), Type.nil()],
          [Type.atom("function"), fun],
          [Type.atom("kind"), Type.nil()],
          [Type.atom("module"), module],
        ]);
      }

      if (Type.isAtom(reason) && Type.atomToString(reason) === "system_limit") {
        const message = deriveErrorInfoMessage(reason, stacktrace);

        return Type.errorStruct(
          "SystemLimitError",
          message ?? "a system limit has been reached",
        );
      }

      if (Type.isAtom(reason) && Type.atomToString(reason) === "badarith") {
        return Type.errorStruct(
          "ArithmeticError",
          "bad argument in arithmetic expression",
        );
      }

      const isTaggedTuple = (tag) =>
        Type.isTuple(reason) &&
        Type.tupleSize(reason) === 2 &&
        Type.isAtom(Type.tupleGet(reason, 0)) &&
        Type.atomToString(Type.tupleGet(reason, 0)) === tag;

      if (isTaggedTuple("badarg")) {
        return Type.errorStruct(
          "ArgumentError",
          `argument error: ${Interpreter.inspect(Type.tupleGet(reason, 1))}`,
        );
      }

      if (isTaggedTuple("badarity")) {
        const [fun, args] = Type.tupleToArray(Type.tupleGet(reason, 1));

        return Type.struct("BadArityError", [
          [Type.atom("__exception__"), Type.boolean(true)],
          [Type.atom("args"), args],
          [Type.atom("function"), fun],
        ]);
      }

      if (isTaggedTuple("badfun")) {
        return Type.struct("BadFunctionError", [
          [Type.atom("__exception__"), Type.boolean(true)],
          [Type.atom("term"), Type.tupleGet(reason, 1)],
        ]);
      }

      if (isTaggedTuple("badmap")) {
        return Type.struct("BadMapError", [
          [Type.atom("__exception__"), Type.boolean(true)],
          [Type.atom("term"), Type.tupleGet(reason, 1)],
        ]);
      }

      if (isTaggedTuple("badkey")) {
        // Mirrors the term recovery from the known stacktrace frame shapes -
        // only the :maps and :erlang.map_get ones are mirrored.
        let term = Type.nil();

        if (Type.isList(stacktrace) && !Type.isEmptyList(stacktrace)) {
          const topFrame = Type.listHead(stacktrace);

          if (
            Type.isTuple(topFrame) &&
            Type.tupleSize(topFrame) === 4 &&
            Type.isAtom(Type.tupleGet(topFrame, 0)) &&
            Type.isList(Type.tupleGet(topFrame, 2))
          ) {
            const moduleName = Type.atomToString(Type.tupleGet(topFrame, 0));
            const funName = Type.atomToString(Type.tupleGet(topFrame, 1));
            const args = Type.listToArray(Type.tupleGet(topFrame, 2));

            if (
              moduleName === "maps" &&
              funName === "get" &&
              args.length === 2
            ) {
              term = args[1];
            } else if (
              moduleName === "maps" &&
              funName === "update" &&
              args.length === 3
            ) {
              term = args[2];
            } else if (
              moduleName === "erlang" &&
              funName === "map_get" &&
              args.length === 2
            ) {
              term = args[1];
            }
          }
        }

        return Type.struct("KeyError", [
          [Type.atom("__exception__"), Type.boolean(true)],
          [Type.atom("key"), Type.tupleGet(reason, 1)],
          [Type.atom("message"), Type.nil()],
          [Type.atom("term"), term],
        ]);
      }

      return Type.struct("ErlangError", [
        [Type.atom("__exception__"), Type.boolean(true)],
        [Type.atom("original"), reason],
        [Type.atom("reason"), Type.nil()],
      ]);
    },
  };

  return moduleObj;
}

function defineElixirHologramRouterHelpersModule() {
  return {
    "page_path/1": (arg) => {
      const page_path_2 = Elixir_Hologram_Router_Helpers["page_path/2"];

      if (Type.isTuple(arg)) {
        return page_path_2(Type.tupleGet(arg, 0), Type.tupleGet(arg, 1));
      }

      return page_path_2(arg, Type.keywordList());
    },

    // Deps: [String.Chars.to_string/1, :lists.keyfind/3, :maps.to_list/1]
    "page_path/2": (pageModule, params) => {
      const context = Interpreter.buildContext();

      if (Type.isMap(params)) {
        params = Erlang_Maps["to_list/1"](params);
      }

      const declaredParams = Interpreter.callNamedFunction(
        pageModule,
        Type.atom("__params__"),
        Type.list(),
        context,
      );

      const route = Interpreter.callNamedFunction(
        pageModule,
        Type.atom("__route__"),
        Type.list(),
        context,
      );

      const routeText = Bitstring.toText(route);

      const routeParamNames = routeText
        .split("/")
        .filter((segment) => segment.startsWith(":"))
        .map((segment) => segment.slice(1));

      const raiseMissingParam = (key, suffix) => {
        const msg = `page "${Interpreter.inspect(pageModule)}" expects "${Type.atomToString(key)}" param${suffix}`;
        Interpreter.raiseArgumentError(msg);
      };

      const toText = (term) =>
        Bitstring.toText(Elixir_String_Chars["to_string/1"](term));

      // Mirrors blank?/1: only nil and "" count as not given.
      const isBlank = (value) =>
        Type.isNil(value) || (Type.isBinary(value) && toText(value) === "");

      // Mirrors ensure_param_value_type!/1.
      const ensureValueType = (value) => {
        if (
          !Type.isAtom(value) &&
          !Type.isFloat(value) &&
          !Type.isInteger(value) &&
          !Type.isBinary(value)
        ) {
          Interpreter.raiseArgumentError(
            `invalid param value type (only atom, float, integer and string types are allowed), got: ${Interpreter.inspect(value)}`,
          );
        }
      };

      // Mirrors URI.encode(value, &URI.char_unreserved?/1).
      const encode = (term) =>
        encodeURIComponent(toText(term)).replace(
          /[!'()*]/g,
          (char) => `%${char.charCodeAt(0).toString(16).toUpperCase()}`,
        );

      const isDefault = (value, opts) => {
        const default_ = Type.tupleGet(
          Erlang_Lists["keyfind/3"](
            Type.atom("default"),
            Type.integer(1),
            opts,
          ),
          1,
        );

        // Mirrors the default?/2 clause for zeros: -0.0 is the default only
        // when the default is -0.0 too.
        if (
          Type.isNumber(value) &&
          Type.isNumber(default_) &&
          Number(Type.numberValue(value)) === 0 &&
          Number(Type.numberValue(default_)) === 0
        ) {
          const isNegativeZero = (term) =>
            Type.isFloat(term) && Object.is(Type.floatToNumber(term), -0);

          return isNegativeZero(value) === isNegativeZero(default_);
        }

        return (
          Interpreter.isEqual(value, default_) ||
          ((Type.isBinary(default_) ||
            Type.isNumber(default_) ||
            Type.isAtom(default_)) &&
            toText(value) === toText(default_))
        );
      };

      let path = routeText;
      const queryParams = [];

      for (const declaredParam of Type.listItems(declaredParams)) {
        const key = Type.tupleGet(declaredParam, 0);
        const opts = Type.tupleGet(declaredParam, 2);

        const found = Erlang_Lists["keyfind/3"](key, Type.integer(1), params);
        const isGiven = !Type.isFalse(found);
        const value = isGiven ? Type.tupleGet(found, 1) : Type.nil();

        if (routeParamNames.includes(Type.atomToString(key))) {
          if (isBlank(value)) {
            raiseMissingParam(key, "");
          }

          ensureValueType(value);

          const paramSegment = `:${Type.atomToString(key)}`;
          const encodedValue = encode(value);

          path = path
            .split("/")
            .map((segment) =>
              segment === paramSegment ? encodedValue : segment,
            )
            .join("/");

          continue;
        }

        const hasDefault = !Type.isFalse(
          Erlang_Lists["keyfind/3"](
            Type.atom("default"),
            Type.integer(1),
            opts,
          ),
        );

        if (!isGiven || isBlank(value)) {
          if (hasDefault) {
            continue;
          }

          if (!isGiven) {
            raiseMissingParam(key, "");
          }

          raiseMissingParam(key, Type.isNil(value) ? ", got nil" : ', got ""');
        }

        ensureValueType(value);

        if (hasDefault && isDefault(value, opts)) {
          continue;
        }

        queryParams.push([key, `${encode(key)}=${encode(value)}`]);
      }

      const declaredNames = Array.from(
        Type.listItems(declaredParams),
        (declaredParam) => Type.atomToString(Type.tupleGet(declaredParam, 0)),
      );

      for (const param of Type.listItems(params)) {
        const keyName = Type.atomToString(Type.tupleGet(param, 0));

        if (!declaredNames.includes(keyName)) {
          const msg = `page "${Interpreter.inspect(pageModule)}" doesn't expect "${keyName}" param`;
          Interpreter.raiseArgumentError(msg);
        }
      }

      if (queryParams.length === 0) {
        return Type.bitstring(path);
      }

      const queryString = queryParams
        .sort(([key1], [key2]) => Interpreter.compareTerms(key1, key2))
        .map(([_name, pair]) => pair)
        .join("&");

      return Type.bitstring(`${path}?${queryString}`);
    },
  };
}

function defineElixirStringCharsModule() {
  return {
    "to_string/1": (term) => {
      if (Type.isAtom(term) || Type.isBinary(term) || Type.isNumber(term)) {
        return Type.bitstring(Renderer.toText(term));
      }

      return Type.bitstring("Dummy String.Chars protocol result");
    },
  };
}

// Returns a stub of a term-bearing exception module (CaseClauseError,
// BadMapError, ...) whose message/1 mirrors the server's derivation: the
// label followed by the inspected term field padded onto its own indented
// line.
function defineElixirTermErrorModule(messageLabel) {
  return {
    "message/1": (struct) => {
      const term = Type.mapGet(struct, Type.atom("term"));

      return Type.bitstring(
        `${messageLabel}\n\n    ${Interpreter.inspect(term)}\n`,
      );
    },
  };
}

function defineGlobalModule(moduleJsName, moduleObj) {
  globalThis[moduleJsName] = moduleObj;

  // Every test file defines the modules again, over the same objects, so by the
  // second one the metadata written here is an own key of the module - and left
  // in it would name itself as something the module exports.
  const exportedKeys = Object.keys(moduleObj).filter(
    (key) => key !== "__exports__",
  );

  moduleObj.__exports__ = new Set(exportedKeys);
}

export function defineRuntimeGlobals() {
  globalThis.Hologram ??= {};

  // jsdom runs a script element's code in a JavaScript realm of its own, where an object or a
  // promise the code creates is not an instance of this realm's Object or Promise, so the interop
  // layer would box it as an opaque native value. A browser has one realm, so the tests compile
  // code in this one. The real compile is tested on its own, in script_evaluator_test.mjs.
  ScriptEvaluator.compile = compileInTestRealm;

  // In the browser the runtime bundle bootstrap sets the config object before
  // any dispatch can run - mirror that invariant here. Frame tracking defaults
  // to off, matching how the suite ran before the shadow call stack existed.
  globalThis.Hologram.config ??= {
    errorOverlay: false,
    liveReload: false,
    stacktraces: false,
  };

  // The runtime bundle sets the version of the server's PCRE2.
  ERTS.pcre2Version = "10.48 2026-08-31";

  defineGlobalModule("Erlang", Erlang);
  defineGlobalModule("Erlang_Binary", Erlang_Binary);
  defineGlobalModule("Erlang_Code", Erlang_Code);
  defineGlobalModule("Erlang_Erl_Erts_Errors", Erlang_Erl_Erts_Errors);
  defineGlobalModule("Erlang_Erl_Kernel_Errors", Erlang_Erl_Kernel_Errors);
  defineGlobalModule("Erlang_Erl_Stdlib_Errors", Erlang_Erl_Stdlib_Errors);
  defineGlobalModule("Erlang_Erts_Internal", Erlang_Erts_Internal);
  defineGlobalModule("Erlang_File", Erlang_File);
  defineGlobalModule("Erlang_Filelib", Erlang_Filelib);
  defineGlobalModule("Erlang_Filename", Erlang_Filename);
  defineGlobalModule("Erlang_Init", Erlang_Init);
  defineGlobalModule("Erlang_Lists", Erlang_Lists);
  defineGlobalModule("Erlang_Maps", Erlang_Maps);
  defineGlobalModule("Erlang_Math", Erlang_Math);
  defineGlobalModule("Erlang_Os", Erlang_Os);
  defineGlobalModule("Erlang_Persistent_Term", Erlang_Persistent_Term);
  defineGlobalModule("Erlang_Rand", Erlang_Rand);
  defineGlobalModule("Erlang_Re", Erlang_Re);
  defineGlobalModule("Erlang_Sets", Erlang_Sets);
  defineGlobalModule("Erlang_Unicode", Erlang_Unicode);
  defineGlobalModule("Erlang_Uri_String", Erlang_Uri_String);
  defineGlobalModule("Erlang_Zlib", Erlang_Zlib);

  defineGlobalModule(
    "Elixir_ArithmeticError",
    defineElixirArithmeticErrorModule(),
  );

  defineGlobalModule("Elixir_BadArityError", {
    // Mirrors BadArityError.message/1.
    "message/1": (struct) =>
      Type.bitstring(
        buildBadArityErrorMsg(
          Type.mapGet(struct, Type.atom("function")),
          Type.listToArray(Type.mapGet(struct, Type.atom("args"))),
        ),
      ),
  });

  defineGlobalModule("Elixir_BadFunctionError", {
    // Mirrors BadFunctionError.message/1 (single-line, unlike the other
    // term-bearing exceptions).
    "message/1": (struct) => {
      const term = Type.mapGet(struct, Type.atom("term"));

      return Type.bitstring(
        `expected a function, got: ${Interpreter.inspect(term)}`,
      );
    },
  });

  defineGlobalModule(
    "Elixir_BadMapError",
    defineElixirTermErrorModule("expected a map, got:"),
  );

  defineGlobalModule(
    "Elixir_CaseClauseError",
    defineElixirTermErrorModule("no case clause matching:"),
  );

  defineGlobalModule("Elixir_Code", Elixir_Code);

  defineGlobalModule("Elixir_CondClauseError", {
    // Mirrors CondClauseError.message/1 (fixed text, no fields).
    "message/1": (_struct) =>
      Type.bitstring("no cond clause evaluated to a truthy value"),
  });

  defineGlobalModule("Elixir_Enum", defineElixirEnumModule());

  defineGlobalModule("Elixir_ErlangError", {
    // Mirrors ErlangError.message/1: an eager message passes through,
    // otherwise the text derives from the inspected original reason.
    "message/1": (struct) => {
      const message = Type.mapGet(struct, Type.atom("message"));

      if (message !== undefined) {
        return message;
      }

      const original = Type.mapGet(struct, Type.atom("original"));

      return Type.bitstring(`Erlang error: ${Interpreter.inspect(original)}`);
    },
  });

  defineGlobalModule("Elixir_Exception", {
    ...defineElixirExceptionModule(),
    // The real port, the way Elixir_FunctionClauseError below is the real one -
    // anything rendering a stacktrace in a test renders it as the client does.
    "format_stacktrace/1": Elixir_Exception["format_stacktrace/1"],
  });

  defineGlobalModule("Elixir_FunctionClauseError", Elixir_FunctionClauseError);

  defineGlobalModule(
    "Elixir_Hologram_Router_Helpers",
    defineElixirHologramRouterHelpersModule(),
  );

  defineGlobalModule("Elixir_Kernel", Elixir_Kernel);

  defineGlobalModule("Elixir_KeyError", {
    // Mirrors KeyError.message/1: an eager message passes through, otherwise
    // the text derives from the key and term fields.
    "message/1": (struct) => {
      const message = Type.mapGet(struct, Type.atom("message"));

      if (!Type.isNil(message)) {
        return message;
      }

      const key = Interpreter.inspect(Type.mapGet(struct, Type.atom("key")));
      const term = Type.mapGet(struct, Type.atom("term"));

      if (Type.isNil(term)) {
        return Type.bitstring(`key ${key} not found`);
      }

      const opts = Type.keywordList([
        [
          Type.atom("custom_options"),
          Type.keywordList([[Type.atom("sort_maps"), Type.boolean(true)]]),
        ],
      ]);

      return Type.bitstring(
        `key ${key} not found in:\n\n    ${Interpreter.inspect(term, opts)}\n`,
      );
    },
  });

  defineGlobalModule("Elixir_Macro", {
    // Stands in for Macro.inspect_atom/3, which the client reaches for when an
    // atom's name isn't a plain identifier. It quotes such a name in the
    // position each source format puts it, which is what the transpiled
    // function does for every name except an operator or an alias - those are
    // classified against tables this stand-in doesn't carry, so the Elixir
    // consistency tests are what pin them.
    "inspect_atom/3": (sourceFormat, atom, _opts) => {
      const quoted = `"${Type.atomToString(atom)}"`;

      switch (Type.atomToString(sourceFormat)) {
        case "key":
          return Type.bitstring(`${quoted}:`);

        case "literal":
          return Type.bitstring(`:${quoted}`);

        default:
          return Type.bitstring(quoted);
      }
    },
  });

  defineGlobalModule(
    "Elixir_MatchError",
    defineElixirTermErrorModule("no match of right hand side value:"),
  );

  defineGlobalModule("Elixir_String_Chars", defineElixirStringCharsModule());

  defineGlobalModule(
    "Elixir_TryClauseError",
    defineElixirTermErrorModule("no try clause matching:"),
  );

  defineGlobalModule("Elixir_UndefinedFunctionError", {
    // Mirrors UndefinedFunctionError.message/1: an eager message passes
    // through, otherwise the text names the missing function and states why
    // the call couldn't be made. With no stated reason, it asks whether the
    // module exports module_info/0 to tell a missing function from a missing
    // module (the :"undefined local" reason and a nil module aren't mirrored).
    "message/1": (struct) => {
      const message = Type.mapGet(struct, Type.atom("message"));

      if (message !== undefined && !Type.isNil(message)) {
        return message;
      }

      const module = Type.mapGet(struct, Type.atom("module"));
      const functionTerm = Type.mapGet(struct, Type.atom("function"));
      const arityTerm = Type.mapGet(struct, Type.atom("arity"));
      let reason = Type.mapGet(struct, Type.atom("reason"));

      if (Type.isNil(reason)) {
        if (Type.isNil(functionTerm) || Type.isNil(arityTerm)) {
          return Type.bitstring("undefined function");
        }

        const isExported = Erlang["function_exported/3"](
          module,
          Type.atom("module_info"),
          Type.integer(0),
        );

        reason = Type.atom(
          Type.isTrue(isExported)
            ? "function not exported"
            : "module could not be loaded",
        );
      }

      const moduleName = Interpreter.inspect(module);
      const functionName = Type.atomToString(functionTerm);
      const arity = Type.integerToNumber(arityTerm);
      const mfa = `${moduleName}.${functionName}/${arity}`;

      if (Type.atomToString(reason) !== "module could not be loaded") {
        return Type.bitstring(`function ${mfa} is undefined or private`);
      }

      // The alias hint is offered only for a module named by a single segment,
      // which is what an undefined alias looks like.
      const segments = moduleName.split(".");

      const hint =
        Type.isAlias(module) && segments.length === 1
          ? ". Make sure the module name is correct and has been specified in full (or that an alias has been defined)"
          : "";

      return Type.bitstring(
        `function ${mfa} is undefined (module ${moduleName} is not available)${hint}`,
      );
    },
  });

  defineGlobalModule(
    "Elixir_WithClauseError",
    defineElixirTermErrorModule("no with clause matching:"),
  );
}

// Mirrors the ErlangError.normalize(:badarg, stacktrace) clause that reports
// a non-atom module given to apply/3, picking the hint from what the module
// term turns out to be. Returns null when the raising frame is not such a
// call, leaving the message to the error_info path.
function deriveApplyErrorMessage(stacktrace) {
  if (!Type.isList(stacktrace) || Type.isEmptyList(stacktrace)) {
    return null;
  }

  const topFrame = Type.listHead(stacktrace);

  if (!Type.isTuple(topFrame) || Type.tupleSize(topFrame) !== 4) {
    return null;
  }

  const [frameModule, frameFun, frameArgs] = Type.tupleToArray(topFrame);

  if (
    !Type.isAtom(frameModule) ||
    Type.atomToString(frameModule) !== "erlang" ||
    !Type.isAtom(frameFun) ||
    Type.atomToString(frameFun) !== "apply" ||
    !Type.isList(frameArgs) ||
    Type.listLength(frameArgs) !== 3
  ) {
    return null;
  }

  const [module, functionName, args] = Type.listToArray(frameArgs);

  if (Type.isAtom(module)) {
    return null;
  }

  const applyHint =
    "If you are using Kernel.apply/3, make sure the module is an atom. ";

  const dotSyntaxHint =
    "If you are using the dot syntax, such as module.function(), make sure the left-hand side of the dot is an atom representing a module";

  if (Type.isMap(module) && Type.isAtom(functionName)) {
    const value = Type.mapGet(module, functionName);

    if (value !== undefined) {
      const name = Type.atomToString(functionName);

      const mapHint = Type.isAnonymousFunction(value)
        ? `If you are trying to invoke an anonymous function in a map/struct, add a dot between the function name and the parenthesis: map.${name}.()`
        : `If you are using the dot syntax, ensure there are no parentheses after the field name, such as map.${name}`;

      return `you attempted to apply a function named ${Interpreter.inspect(functionName)} on a map/struct. ${applyHint}${mapHint}`;
    }
  }

  if (Type.isAtom(functionName) && Type.isEmptyList(args)) {
    return `you attempted to apply a function named ${Interpreter.inspect(functionName)} on ${Interpreter.inspect(module)}. ${applyHint}${dotSyntaxHint}`;
  }

  return `you attempted to apply a function on ${Interpreter.inspect(module)}. Modules (the first argument of apply) must always be an atom`;
}

// Mirrors ErlangError.error_info/3: reads error_info from the top stacktrace
// frame, dispatches to the format module's format_error/2 (or to the function
// the error_info names instead), and renders the fragments into the message -
// the positional ones into the multi-argument listing, a general one into the
// reason-prefixed one-liner. Returns null when no message can be derived (no
// error_info, no format module, or no fragments).
function deriveErrorInfoMessage(reason, stacktrace) {
  if (!Type.isList(stacktrace) || Type.isEmptyList(stacktrace)) {
    return null;
  }

  const topFrame = Type.listHead(stacktrace);

  if (!Type.isTuple(topFrame) || Type.tupleSize(topFrame) !== 4) {
    return null;
  }

  const [frameModule, _frameFun, argsOrArity, opts] =
    Type.tupleToArray(topFrame);

  if (!Type.isList(opts)) {
    return null;
  }

  const errorInfoMap = findErrorInfoMap(opts);

  if (errorInfoMap === undefined) {
    return null;
  }

  const errorModule =
    Type.mapGet(errorInfoMap, Type.atom("module")) ?? frameModule;
  const errorModuleProxy = Interpreter.moduleProxy(errorModule);

  const errorFunAtom = Type.mapGet(errorInfoMap, Type.atom("function"));

  const errorFun =
    errorFunAtom === undefined
      ? "format_error"
      : Type.atomToString(errorFunAtom);
  const errorFunKey = `${errorFun}/2`;

  if (!errorModuleProxy || !(errorFunKey in errorModuleProxy)) {
    return null;
  }

  const fragments = errorModuleProxy[errorFunKey](reason, stacktrace);

  const arity = Type.isInteger(argsOrArity)
    ? Type.integerToNumber(argsOrArity)
    : Type.listLength(argsOrArity);

  const flattenChardata = (term) =>
    Type.isList(term)
      ? Array.from(Type.listItems(term), flattenChardata).join("")
      : Bitstring.toText(term);

  const entries = Type.mapEntries(fragments)
    .filter(
      ([key, _value]) =>
        Type.isInteger(key) && Type.integerToNumber(key) <= arity,
    )
    .map(([key, value]) => [Type.integerToNumber(key), flattenChardata(value)])
    .toSorted(([n1, _msg1], [n2, _msg2]) => n1 - n2);

  if (entries.length > 0) {
    return buildMultiArgumentErrorMsg(entries);
  }

  const general = Type.mapGet(fragments, Type.atom("general"));

  if (general === undefined) {
    return null;
  }

  const reasonFragment = Type.mapGet(fragments, Type.atom("reason"));

  const reasonText = reasonFragment
    ? flattenChardata(reasonFragment)
    : "errors were found at the given arguments";

  return `${reasonText}: ${flattenChardata(general)}`;
}

// Returns the map of the error_info option in a stacktrace frame's options, or
// undefined when there's no such option or it isn't a map.
function findErrorInfoMap(opts) {
  for (const opt of Type.listItems(opts)) {
    if (
      Type.isTuple(opt) &&
      Type.tupleSize(opt) === 2 &&
      Type.isAtom(Type.tupleGet(opt, 0)) &&
      Type.atomToString(Type.tupleGet(opt, 0)) === "error_info"
    ) {
      const value = Type.tupleGet(opt, 1);

      return Type.isMap(value) ? value : undefined;
    }
  }

  return undefined;
}

export function encodedSubscriptionReceiptKey(channel, cid) {
  return Type.encodeMapKey(Type.tuple([channel, Type.bitstring(cid)]));
}

// Mirrors Code.Identifier.extract_anonymous_fun_parent/1: the name the BEAM
// gives a function defined inside another one spells out the definition it
// belongs to.
function extractAnonymousFunParent(functionName) {
  if (!functionName.startsWith("-")) {
    return null;
  }

  const segments = functionName.slice(1).split("/");
  const trailing = segments.pop().split("-");

  if (trailing.length !== 4 || trailing[3] !== "") {
    return null;
  }

  return {name: segments.join("/"), arity: trailing[0]};
}

// Mirrors Exception.format_mfa/3, simplified: the function name is quoted
// unless it reads as a plain identifier, whereas the server also leaves the
// operator names unquoted.
function formatMfa(module, functionName, arity) {
  const parent = extractAnonymousFunParent(functionName);
  const moduleName = Interpreter.inspect(module);

  if (parent !== null) {
    return `anonymous fn/${arity} in ${moduleName}.${parent.name}/${parent.arity}`;
  }

  const inspectedName = /^[_a-zA-Z][_a-zA-Z0-9]*[?!]?$/.test(functionName)
    ? functionName
    : `"${functionName}"`;

  return `${moduleName}.${inspectedName}/${arity}`;
}

// Calls the callable with queueMicrotask holding what it is given, then runs what it was given,
// each on its own, and returns the errors they raised, whatever queued them. For code that raises
// outside the current call, which would otherwise end the test run as an uncaught error.
export function errorsRaisedLater(callable) {
  const callbacks = [];
  const queueMicrotask = globalThis.queueMicrotask;

  globalThis.queueMicrotask = (callback) => callbacks.push(callback);

  try {
    callable();
  } finally {
    globalThis.queueMicrotask = queueMicrotask;
  }

  return callbacks.flatMap((callback) => {
    try {
      callback();
      return [];
    } catch (error) {
      return [error];
    }
  });
}

// Based on deepFreeze() from: https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/Object/freeze
export function freeze(obj) {
  const props = Object.getOwnPropertyNames(obj);

  for (const prop of props) {
    const val = obj[prop];

    if (val && typeof val === "object") {
      freeze(val);
    }
  }

  return Object.freeze(obj);
}

let freshAtomCount = 0;

// An atom name no test has used, so AtomOrder numbers it when a test first uses it: after every
// atom used before, whichever files ran first. Names with different prefixes sort by prefix.
export function freshAtomName(prefix = "fresh_atom") {
  return `${prefix}_${++freshAtomCount}`;
}

export function initComponentRegistryEntry(cid, module) {
  const entry = componentRegistryEntryFixture({module});
  ComponentRegistry.putEntry(cid, entry);
}

export function inspectEx(term) {
  console.log(Interpreter.inspect(term));

  return term;
}

export function inspectJs(term) {
  console.log(Serializer.serialize(term, "client"));
  return term;
}

// The given query with the given relationship included, its sub-term narrowed by the given function
// over the plain term - a sub-term built directly, as an executor may receive one, which an include
// written in a query never builds.
export function narrowedInclude(query, name, narrow) {
  const term = Elixir_Hologram_Query_Stage["include/2"](query, Type.atom(name));

  return {
    ...term,
    include: {...term.include, [name]: narrow(term.include[name])},
  };
}

// A native record built from its own definition: nr:point{x = 1, y = 2}, exported, unless the
// arguments say otherwise.
export function nativeRecordFixture(
  values = [Type.integer(1), Type.integer(2)],
  {
    module = "nr",
    name = "point",
    isExported = true,
    fieldNames = ["x", "y"],
  } = {},
) {
  const definition = Type.nativeRecordDefinition(
    Type.atom(module),
    Type.atom(name),
    isExported,
    fieldNames.map((fieldName) => Type.atom(fieldName)),
  );

  return Type.nativeRecord(definition, values);
}

export function putAction(component, action) {
  return Erlang_Maps["put/3"](Type.atom("next_action"), action, component);
}

export function putCommand(component, command) {
  return Erlang_Maps["put/3"](Type.atom("next_command"), command, component);
}

export function putContext(component, context) {
  const oldContext = Erlang_Maps["get/2"](
    Type.atom("emitted_context"),
    component,
  );

  const newContext = Erlang_Maps["merge/2"](oldContext, context);

  return Erlang_Maps["put/3"](
    Type.atom("emitted_context"),
    newContext,
    component,
  );
}

export function putPage(component, pageModule) {
  return Erlang_Maps["put/3"](Type.atom("next_page"), pageModule, component);
}

export function putState(component, state) {
  const oldState = Erlang_Maps["get/2"](Type.atom("state"), component);
  const newState = Erlang_Maps["merge/2"](oldState, state);

  return Erlang_Maps["put/3"](Type.atom("state"), newState, component);
}

export function refuteBoxedStrictEqual(left, right) {
  if (Interpreter.isStrictlyEqual(left, right)) {
    const inspectLeft = Interpreter.inspect(left);
    const inspectRight = Interpreter.inspect(right);
    const failMessage = `expected (boxed) ${inspectLeft} to not strictly equal (boxed) ${inspectRight}`;

    assert.fail(failMessage);
  }
}

export function registerWebApis() {
  const {window} = new JSDOM("", {url: "http://localhost"});

  globalThis.window = window;
  globalThis.console = window.console;
  globalThis.document = window.document;
  globalThis.DOMParser = window.DOMParser;

  globalThis.fetch =
    window.fetch ||
    (() =>
      Promise.reject(new Error("Fetch not implemented in test environment")));

  globalThis.FormData = window.FormData;
  globalThis.history = window.history;
  globalThis.sessionStorage = window.sessionStorage;
  globalThis.WebSocket = window.WebSocket;
}

// Hands the data layer to the runtime, as the runtime entry file of an app with a data model does.
export function setDataLayer() {
  Hologram.dataLayer = DataLayer;
}

export function syncFunFixture(paramNames, body) {
  return Type.anonymousFunction(
    paramNames.length,
    [
      {
        params: (_context) =>
          paramNames.map((name) => Type.variablePattern(name)),
        guards: [],
        body,
      },
    ],
    contextFixture(),
  );
}

// Waits for asynchronous operations scheduled with setTimeout(..., 0) to complete.
// This is useful in tests when you need to wait for async actions that are scheduled
// to run on the next tick of the event loop.
export function waitForEventLoop() {
  return new Promise((resolve) => setTimeout(resolve, 0));
}
