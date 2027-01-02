"use strict";

import {setTimeout as delay} from "node:timers/promises";
import v8 from "node:v8";
import vm from "node:vm";

import {assert} from "../../../assets/node_modules/chai/index.js";

import Batches from "../../../assets/js/batches.mjs";
import Bitstring from "../../../assets/js/bitstring.mjs";
import CallStack from "../../../assets/js/erts/call_stack.mjs";
import CodeLoader from "../../../assets/js/erts/code_loader.mjs";
import ComponentProcesses from "../../../assets/js/component_processes.mjs";
import ComponentRegistry from "../../../assets/js/component_registry.mjs";
import Config from "../../../assets/js/config.mjs";
import DataLayer from "../../../assets/js/data_layer.mjs";
import DevTools from "../../../assets/js/dev_tools.mjs";
import * as Elixir_Inspect_Any from "../../../assets/js/elixir/inspect/any.mjs";
import * as Elixir_Inspect_Atom from "../../../assets/js/elixir/inspect/atom.mjs";
import * as Elixir_Inspect_BitString from "../../../assets/js/elixir/inspect/bit_string.mjs";
import * as Elixir_Inspect_Integer from "../../../assets/js/elixir/inspect/integer.mjs";
import * as Elixir_Inspect_List from "../../../assets/js/elixir/inspect/list.mjs";
import * as Elixir_Inspect_Map from "../../../assets/js/elixir/inspect/map.mjs";
import * as Elixir_Inspect_Tuple from "../../../assets/js/elixir/inspect/tuple.mjs";
import * as Elixir_Hologram_Query_Stage from "../../../assets/js/elixir/hologram/query/stage.mjs";
import Erlang_Maps from "../../../assets/js/erlang/maps.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import FileLocks from "../../../assets/js/file_locks.mjs";
import Hologram from "../../../assets/js/hologram.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import IdentityTracker from "../../../assets/js/identity_tracker.mjs";
import Inspector from "../../../assets/js/inspector.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import NodeTable from "../../../assets/js/erts/node_table.mjs";
import PageSnapshots from "../../../assets/js/page_snapshots.mjs";
import RegexParseError from "../../../assets/js/erts/regex/regex_parse_error.mjs";
import RegexParser from "../../../assets/js/erts/regex/regex_parser.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import ScriptEvaluator from "../../../assets/js/script_evaluator.mjs";
import Serializer from "../../../assets/js/serializer.mjs";
import Type from "../../../assets/js/type.mjs";

import {buildMultiArgumentErrorMsg} from "./runtime_globals.mjs";

export {
  buildBadArityErrorMsg,
  buildMultiArgumentErrorMsg,
  compileInTestRealm,
  defineRuntimeGlobals,
  inspectEx,
} from "./runtime_globals.mjs";

export {installOpfs} from "./opfs.mjs";

export {assert} from "../../../assets/node_modules/chai/index.js";

import {JSDOM} from "../../../assets/node_modules/jsdom/lib/api.js";
export {JSDOM};

import * as sinon from "../../../assets/node_modules/sinon/pkg/sinon-esm.js";
export {sinon};
export {h as vnode} from "../../../assets/js/vendor/snabbdom/build/index.js";

// Node defines gc() only in contexts created after the flag is set.
v8.setFlagsFromString("--expose-gc");
const runGarbageCollector = vm.runInNewContext("gc");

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

// Asserts that the call raises the error that waiting gives in a fun built by waitingFunFixture(),
// called from the given caller, or from code that names none.
export function assertCallbackCantWaitError(callable, caller = null) {
  assertBoxedError(
    callable,
    "Hologram.MisuseError",
    buildCantWaitHereErrorMsg(
      "wait for a message",
      caller === null ? null : `a callback passed to ${caller}`,
    ),
  );
}

// Asserts that an error raised in the JS a page replaced a console function with has its report, also
// when the call that prints runs under a catcher that puts reports off. The stub is the one of the
// console function.
export function assertConsoleErrorReported(consoleStub, callable) {
  const errors = [];

  consoleStub.callsFake(() => {
    try {
      Interpreter.raiseArgumentError("my message");
    } catch (error) {
      errors.push(error);
    }
  });

  HologramBoxedError.deferring = true;

  try {
    callable();
    assert.isTrue(HologramBoxedError.deferring);
  } finally {
    HologramBoxedError.deferring = false;
  }

  assert.lengthOf(errors, 1);
  assert.isTrue(Object.hasOwn(errors[0], "message"));
  assert.include(errors[0].message, "(ArgumentError) my message");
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

// Calls the public port of the module with the args from my_module:my_fun/1, with frames tracked for
// it and for the private port that raises for it, and checks that the trace names the public port
// once, above its caller.
export function assertPortOnceInTrace(
  module,
  ports,
  functionName,
  args,
  privateName,
  privateArity,
) {
  // The port wrapped the way a bundle registers it, so it pushes a frame of its own.
  const wrapPort = (name, arity) =>
    Interpreter.defineErlangFunction(
      module,
      name,
      arity,
      ports[`${name}/${arity}`],
      false,
    );

  const privateKey = `${privateName}/${privateArity}`;
  const privatePort = ports[privateKey];

  const callerFrame = {
    module: "my_module",
    function: "my_fun",
    arityOrArgs: 1,
    file: null,
    line: null,
    errorInfo: null,
    hidden: false,
  };

  ports[privateKey] = wrapPort(privateName, privateArity);

  let error;

  try {
    error = raiseWithFrames(() => {
      CallStack.push(callerFrame);
      wrapPort(functionName, args.length)(...args);
    });
  } finally {
    ports[privateKey] = privatePort;
  }

  assert.deepStrictEqual(
    error.stacktrace.map((frame) => frame.function),
    [functionName, "my_fun"],
  );

  assert.deepStrictEqual(error.stacktrace[0].arityOrArgs, Type.list(args));
  assert.equal(error.stacktrace[1], callerFrame);
}

// Calls a function of an Inspect implementation or of Inspect.Algebra, inspect/2 by default, with a term
// or options it refuses from my_module:my_fun/1, and checks the error and the top two frames of its trace,
// each [module, function, args or arity]. The frame of my_fun/1 is ["my_module", "my_fun", 1].
export function assertTermRefused(
  moduleName,
  callable,
  args,
  {errorType, message, frames, functionName = "inspect"},
) {
  assertBoxedError(() => callable(...args), errorType, message);

  const frame = {file: null, line: null, errorInfo: null, hidden: false};

  const error = raiseWithFrames(() => {
    CallStack.push({
      ...frame,
      module: "my_module",
      function: "my_fun",
      arityOrArgs: 1,
    });

    CallStack.push({
      ...frame,
      module: moduleName,
      function: functionName,
      arityOrArgs: args.length,
    });

    callable(...args);
  });

  const boxFrames = (rows) =>
    Type.list(
      rows.map(([module, name, arityOrArgs]) =>
        Type.tuple([
          Type.bitstring(module),
          Type.bitstring(name),
          Array.isArray(arityOrArgs)
            ? Type.list(arityOrArgs)
            : typeof arityOrArgs === "number"
              ? Type.integer(arityOrArgs)
              : arityOrArgs,
        ]),
      ),
    );

  const topFrames = error.stacktrace
    .slice(0, 2)
    .map((entry) => [entry.module, entry.function, entry.arityOrArgs]);

  assertBoxedStrictEqual(boxFrames(topFrames), boxFrames(frames));
}

// Asserts that what the callable queued with queueMicrotask raises one error, of the given class
// and with the given message (see errorsRaisedLater).
export function assertRaisedLater(callable, errorClass, message) {
  const errors = errorsRaisedLater(callable);

  assert.equal(errors.length, 1);
  assert.instanceOf(errors[0], errorClass);
  assert.equal(errors[0].message, message);
}

// Asserts that the call raises the raw reason, the term a catch clause matches. assertBoxedError()
// compares the struct made from the reason, so it can't tell the two apart.
export function assertRaisedReason(callable, expectedReason) {
  let error;

  try {
    callable();
  } catch (e) {
    error = e;
  }

  assert.instanceOf(error, HologramBoxedError);

  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  assert.deepStrictEqual(error.value, expectedReason);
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

// Asserts that the write, which names itself verb in its errors, is refused in a spawned process and
// adds nothing to the open batch, that the same write goes to that batch in the root process, and
// that a process is refused the same way with no batch open.
export function assertWriteRefusedInProcess(callable, verb) {
  const message = `${verb} was called in a spawned process - only an action's own code can write, not a process it spawned`;

  const assertRefused = () =>
    assertBoxedError(
      () => runInProcess(callable),
      "Hologram.MisuseError",
      message,
    );

  const {writes} = Batches.current();
  const before = [...writes];

  assertRefused();
  assert.deepStrictEqual(writes, before);

  callable();
  assert.isAbove(writes.length, before.length);

  Batches.reset();
  assertRefused();
}

export function buildArgumentErrorMsg(argumentIndex, message) {
  return buildMultiArgumentErrorMsg([[argumentIndex, message]]);
}

// Keep this message in sync with build_bad_function_error_msg in Hologram.Commons.TestUtils.
export function buildBadFunctionErrorMsg(term) {
  return "expected a function, got: " + Interpreter.inspect(term);
}

// Keep this message in sync with build_bad_map_error_msg in Hologram.Commons.TestUtils.
export function buildBadMapErrorMsg(arg) {
  return "expected a map, got:\n\n    " + Interpreter.inspect(arg) + "\n";
}

// Keep this message in sync with Interpreter.raiseCantWaitHereError().
export function buildCantWaitHereErrorMsg(action, place = null) {
  const problem =
    place === null
      ? "here, because it was called from code that can't wait"
      : `in ${place}, because code there can't wait`;

  return (
    `can't ${action} ${problem}. Do it in an action instead, outside any callback passed to ` +
    "JavaScript or to a function that can't wait, like DB.transaction/2."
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

// Calls the function as another tab would, and gives its result. Another tab has the same files and the same
// Web Locks, but knows nothing of the file changes that this one has under way. Only what the function
// calls before its first await counts as the other tab's.
export function callFromAnotherTab(callable) {
  const {pending} = FileLocks;
  FileLocks.pending = new Set();

  try {
    return callable();
  } finally {
    FileLocks.pending = pending;
  }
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

// Each fun clauseFunFixture() makes gets an index of its own, so no two of them are equal.
let clauseFunCount = 0;

// Builds an anonymous function that runs the first of the given clauses whose params and guards
// match the args. The clauses get a copy of the given context for each call. The name is what the
// compiler gives the fun, like "-my_fun/0-fun-0-".
export function clauseFunFixture(arity, clauses, context, name = null) {
  const lambda = (...args) => {
    const match = matchClause(clauses, args, () =>
      Interpreter.buildContext({...context, vars: {...context.vars}}),
    );

    if (match !== null) {
      return match.clause.body(match.context);
    }

    Interpreter.raiseFunctionClauseError(
      Interpreter.moduleExName(context.module),
      name,
      arity,
      args,
    );
  };

  return Type.compiledFunction(
    context.module,
    name,
    arity,
    clauseFunCount++,
    0,
    [],
    lambda,
  );
}

// Undoes IdentityTracker.init(), so that a test that started the tracker leaves no period behind
// for the next one.
export function clearIdentityTracker() {
  IdentityTracker.documentPeriod = null;
  IdentityTracker.period = null;
  IdentityTracker.periods = new Set();
  IdentityTracker.tag = null;
}

// Collects garbage and waits until the FinalizationRegistry callbacks for it have run. Values that
// should be collected must be created in a function of their own, so no local variable holds them.
export async function collectGarbage() {
  // The target of a WeakRef can't be collected until the job that created or read it ends.
  await delay(1);

  // V8 runs the callbacks of registries in the order in which their targets were collected, which
  // the JavaScript spec doesn't promise. So when the second round's callback has run, all the
  // callbacks for the first round's garbage have too.
  await collectSentinel();
  await collectSentinel();
}

async function collectSentinel() {
  let isCollected = false;

  const registry = new FinalizationRegistry(() => {
    isCollected = true;
  });

  (() => registry.register({}, null))();

  runGarbageCollector();

  for (let i = 0; i < 1000 && !isCollected; i++) {
    await delay(1);
  }

  // Reading the registry here also keeps it alive, a collected one wouldn't run its callback.
  assert.isTrue(isCollected, `${registry} didn't run its callback after a GC`);
}

// The real ScriptEvaluator.compile, which defineRuntimeGlobals replaces with compileInTestRealm.
export const compileInScriptElement = ScriptEvaluator.compile;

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
  let {module, vars} = data;

  if (typeof module === "undefined") {
    module = "MyModule";
  }

  if (typeof vars === "undefined") {
    vars = {};
  }

  return Interpreter.buildContext({
    module: module,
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

// Defines a function of an Elixir module that runs the first of the given clauses whose params and
// guards match the args. The visibility is "public" or "private".
export function defineFunctionFixture(
  moduleExName,
  functionName,
  arity,
  visibility,
  clauses,
) {
  const fun = (...args) => {
    const match = matchClause(clauses, args, () =>
      Interpreter.buildContext({module: moduleExName}),
    );

    if (match !== null) {
      return match.clause.body(match.context);
    }

    Interpreter.raiseFunctionClauseError(
      moduleExName,
      functionName,
      arity,
      args,
    );
  };

  Interpreter.defineManuallyPortedFunction(
    moduleExName,
    `${functionName}/${arity}`,
    visibility,
    fun,
  );
}

export function encodedSubscriptionReceiptKey(channel, cid) {
  return Type.encodeMapKey(Type.tuple([channel, Type.bitstring(cid)]));
}

// Takes all the messages out of the process's mailbox, and returns them.
export function drainMailbox({mailbox}) {
  const messages = mailbox.toArray();

  while (mailbox.length > 0) {
    mailbox.remove();
  }

  return messages;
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

// Hides the form's own properties behind its fields, as browsers do and jsdom doesn't: each field's
// name and id becomes a property of the form that holds the field. Fields added later need another
// call.
export function hideFormProperties(form) {
  // Read from the form's prototype, since a field can already hide form.elements.
  const fields = Reflect.get(Object.getPrototypeOf(form), "elements", form);

  for (const field of fields) {
    for (const name of [field.id, field.getAttribute("name")]) {
      if (name) {
        // A Proxy can't return another value for a property that isn't configurable.
        Object.defineProperty(form, name, {configurable: true, value: field});
      }
    }
  }
}

// A pid, a port and a reference of the client.
// Keep these terms in sync with identifier_fixtures/0 in test/elixir/support/helpers.ex.
export function identifierFixtures() {
  const {CLIENT_NODE, clientCreation} = NodeTable;

  return {
    pid: Type.pid(CLIENT_NODE, [11, 222, clientCreation]),
    port: Type.port(CLIENT_NODE, [11, clientCreation]),
    // The second ID word is the scheduler's number, and the server takes only the numbers it has.
    reference: Type.reference(CLIENT_NODE, clientCreation, [3, 1, 1]),
  };
}

export function initComponentRegistryEntry(cid, module) {
  const entry = componentRegistryEntryFixture({module});
  ComponentRegistry.putEntry(cid, entry);
}

// Stands in for the compiled Inspect.Error.exception/1.
function buildInspectError(arguments_) {
  const arg = (name) =>
    Interpreter.accessKeywordListElement(arguments_, Type.atom(name));

  const exception = arg("exception");
  const message = Elixir_Exception["message/1"](exception);

  return Type.struct("Inspect.Error", [
    [Type.atom("__exception__"), Type.boolean(true)],
    [
      Type.atom("exception_message"),
      Type.bitstring(Bitstring.toText(message).replace(/\n+$/, "")),
    ],
    [
      Type.atom("exception_module"),
      Type.mapGet(exception, Type.atom("__struct__")),
    ],
    [Type.atom("inspected_struct"), arg("inspected_struct")],
    [Type.atom("stacktrace"), arg("stacktrace")],
  ]);
}

// Defines the functions of Inspect and the implementations of the given types, and gives the types
// their field names, as the compiled code of a build does. Returns a function that undoes it. The
// implementations are JS functions by the type's module, with null for one the client doesn't have. A
// type that isn't among them falls back to Inspect.Any. Of the built-in types, atoms, bitstrings,
// integers, lists, maps and tuples have theirs, which a custom inspect_fun can call. Ranges and
// Inspect.Error always have their names and their implementation. The compiled implementations are
// compared with Elixir's in test/elixir/hologram/compiler/bytecode/differential/inspect_test.exs.
export function defineInspectFixture({
  implementations = {},
  structFields = {},
} = {}) {
  const implementationsByType = {
    "Inspect.Error": inspectInspectError,
    Range: inspectRange,
    ...implementations,
  };

  const builtInImplementations = {
    atom: "Atom",
    bitstring: "BitString",
    integer: "Integer",
    list: "List",
    map: "Map",
    tuple: "Tuple",
  };

  const implFor = (term) => {
    if (!Type.isStruct(term)) {
      return Type.alias(`Inspect.${builtInImplementations[Type.typeOf(term)]}`);
    }

    const type = Type.capturedModuleName(
      Type.mapGet(term, Type.atom("__struct__")),
    );

    return Type.alias(
      `Inspect.${Object.hasOwn(implementationsByType, type) ? type : "Any"}`,
    );
  };

  const modules = {
    Elixir_Inspect: {
      "impl_for/1": implFor,
      "inspect/2": (term, opts) =>
        Interpreter.applySync(
          implFor(term),
          Type.atom("inspect"),
          Type.list([term, opts]),
        ),
    },
    Elixir_Inspect_Any: {...Elixir_Inspect_Any},
    Elixir_Inspect_Atom: {...Elixir_Inspect_Atom},
    Elixir_Inspect_BitString: {...Elixir_Inspect_BitString},
    Elixir_Inspect_Error: {"exception/1": buildInspectError},
    Elixir_Inspect_Integer: {...Elixir_Inspect_Integer},
    Elixir_Inspect_List: {...Elixir_Inspect_List},
    Elixir_Inspect_Map: {
      ...Elixir_Inspect_Map,
      "inspect_as_struct/4": inspectAsStruct,
    },
    Elixir_Inspect_Tuple: {...Elixir_Inspect_Tuple},
  };

  for (const [type, implementation] of Object.entries(implementationsByType)) {
    if (implementation !== null) {
      const name = Interpreter.moduleJsName(`Elixir.Inspect.${type}`);
      modules[name] = {"inspect/2": implementation};
    }
  }

  const originalStructFields = ERTS.structFields;

  const originalModules = Object.keys(modules).map((name) => [
    name,
    Object.getOwnPropertyDescriptor(globalThis, name),
  ]);

  ERTS.structFields = {};

  ERTS.registerStructFields({
    "Inspect.Error": [
      "__exception__",
      "exception_message",
      "exception_module",
      "inspected_struct",
      "stacktrace",
    ],
    Range: ["first", "last", "step"],
    ...structFields,
  });

  Object.assign(globalThis, modules);

  return () => {
    for (const [name, descriptor] of originalModules) {
      if (descriptor === undefined) {
        delete globalThis[name];
      } else {
        Object.defineProperty(globalThis, name, descriptor);
      }
    }

    ERTS.structFields = originalStructFields;
  };
}

// Stands in for the compiled Inspect.Map.inspect_as_struct/4. The document of a struct is the one of
// a keyword list with the same pairs, except for the texts around the pairs.
function inspectAsStruct(struct, name, infos, opts) {
  const pairs = Type.listToArray(infos).map((info) => {
    const field = Type.mapGet(info, Type.atom("field"));

    return Type.tuple([field, Type.mapGet(struct, field)]);
  });

  const result = Elixir_Inspect_List["inspect/2"](Type.list(pairs), opts);

  const doc = replaceEdgeText(
    replaceEdgeText(
      Type.tupleGet(result, 0),
      "head",
      `%${Bitstring.toText(name)}{`,
    ),
    "tail",
    "}",
  );

  return Type.tuple([doc, Type.tupleGet(result, 1)]);
}

// Stands in for the compiled Inspect.Inspect.Error.inspect/2 on an error without a stacktrace.
function inspectInspectError(error) {
  const field = (name) => Type.mapGet(error, Type.atom(name));

  // Based on Inspect.Error.pad/2
  const pad = (text, length) =>
    text.replace(/^(?=.)/gm, " ".repeat(length)).trimEnd();

  const messageText = pad(Bitstring.toText(field("exception_message")), 4);
  const structText = pad(Bitstring.toText(field("inspected_struct")), 4);
  const moduleText = Interpreter.inspect(field("exception_module"));

  const text = `got ${moduleText} with message:\n\n    """\n${messageText}\n    """\n\nwhile inspecting:\n\n${structText}\n`;

  return Type.bitstring(`#Inspect.Error<\n  ${pad(text, 2)}\n>`);
}

// Stands in for the compiled Inspect.Range.inspect/2.
function inspectRange(term, opts) {
  const [first, last, step] = ["first", "last", "step"].map((name) =>
    Type.mapGet(term, Type.atom(name)),
  );

  const fieldDoc = (value) => Inspector.toDocWithOpts(value, opts).doc;
  const docs = [fieldDoc(first), Type.bitstring(".."), fieldDoc(last)];

  if (
    !Interpreter.isStrictlyEqual(step, Type.integer(1)) ||
    !Interpreter.isAtLeast(last, first)
  ) {
    docs.push(Type.bitstring("//"), fieldDoc(step));
  }

  return docs.reduceRight((right, left) => Type.cons(left, right));
}

// Replaces the first text of the document when the side is "head", or the last one when it's
// "tail".
function replaceEdgeText(doc, side, text) {
  if (Type.isBitstring(doc)) return Type.bitstring(text);

  if (Type.isTuple(doc)) {
    const [tag, innerDoc, ...rest] = Type.tupleToArray(doc);

    return Type.tuple([tag, replaceEdgeText(innerDoc, side, text), ...rest]);
  }

  const head = Type.listHead(doc);
  const tail = Type.listTail(doc);

  return side === "head"
    ? Type.cons(replaceEdgeText(head, side, text), tail)
    : Type.cons(head, replaceEdgeText(tail, side, text));
}

// A boxed %Inspect.Opts{} with the given fields in place of the defaults.
export function inspectOptsFixture(fields = {}) {
  const values = {
    base: Type.atom("decimal"),
    binaries: Type.atom("infer"),
    char_lists: Type.atom("infer"),
    charlists: Type.atom("infer"),
    custom_options: Type.list(),
    inspect_fun: Interpreter.buildFunctionCapture(
      Type.alias("Inspect"),
      Type.atom("inspect"),
      2,
    ),
    limit: Type.integer(200),
    pretty: Type.boolean(false),
    printable_limit: Type.integer(4096),
    safe: Type.boolean(true),
    structs: Type.boolean(true),
    syntax_colors: Type.list(),
    width: Type.integer(80),
    ...fields,
  };

  return Type.struct(
    "Inspect.Opts",
    Object.entries(values).map(([name, value]) => [Type.atom(name), value]),
  );
}

export function inspectJs(term) {
  console.log(Serializer.serialize(term, "client"));
  return term;
}

// jsdom has no FileSystemFileEntry. The one of a dropped file.
export function droppedFile(file) {
  return {
    file: (resolve) => resolve(file),
    isDirectory: false,
    isFile: true,
    name: file.name,
  };
}

// jsdom has no FileSystemDirectoryEntry. The one of a dropped folder with the given entries, each a File
// or another folder. Its reader gives two entries at a time, as the browser gives them in batches, and
// it refuses to look up a name with a backslash, as the Entries API allows.
export function droppedFolder(name, content) {
  const entries = content.map((entry) =>
    entry.isDirectory ? entry : droppedFile(entry),
  );

  const get = (isDirectory) => (entryName, _opts, resolve, reject) => {
    const entry = entries.find((entry) => entry.name === entryName);

    if (entryName.includes("\\")) {
      reject(new DOMException("Invalid name", "TypeMismatchError"));
    } else if (!entry) {
      reject(new DOMException("Entry not found", "NotFoundError"));
    } else if (entry.isDirectory !== isDirectory) {
      reject(new DOMException("Wrong type of entry", "TypeMismatchError"));
    } else {
      resolve(entry);
    }
  };

  return {
    createReader: () => {
      let position = 0;

      return {
        readEntries: (resolve) => {
          resolve(entries.slice(position, position + 2));
          position += 2;
        },
      };
    },
    getDirectory: get(true),
    getFile: get(false),
    isDirectory: true,
    isFile: false,
    name: name,
  };
}

// Returns the first of the given clauses whose params and guards match the args, with the context
// they bound the variables in, or null when none matches. Each clause gets a context of its own.
function matchClause(clauses, args, buildContext) {
  for (const clause of clauses) {
    const context = buildContext();
    const pattern = Type.list(clause.params(context));

    if (Interpreter.isMatched(pattern, Type.list(args), context)) {
      Interpreter.updateVarsToMatchedValues(context);

      if (
        clause.guards.length === 0 ||
        clause.guards.some((guard) => Type.isTrue(guard(context)))
      ) {
        return {clause, context};
      }
    }
  }

  return null;
}

// Makes the version of the given module that the given function defines the current one, as if it was
// loaded from a BEAM file. The function is given the interpreter to define it with.
export function loadVersion(name, define) {
  assert.isNull(CodeLoader.finishLoading([{name, define, onLoad: null}]));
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

// The path and query string the address bar shows.
export function ownUrl() {
  return `${window.location.pathname}${window.location.search}`;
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

// Runs the function from an empty call stack with frame tracking on, and
// returns what it raised.
export function raiseWithFrames(fun) {
  globalThis.Hologram.config.stacktraces = true;

  try {
    fun();
  } catch (error) {
    return error;
  } finally {
    globalThis.Hologram.config.stacktraces = false;
    CallStack.reset();
  }

  assert.fail("nothing was raised");
}

// The registries are cleared too, since the keys of their entries hold IDs that the node table gave.
export function resetNodeTable() {
  ERTS.nodeTable.reset();

  ERTS.binaryPatternRegistry.clear();
  ERTS.matchSpecRegistry.clear();
  ERTS.nativeObjectRegistry.clear();
  ERTS.promiseRegistry.clear();
  ERTS.regexPatternRegistry.clear();
}

// Calls the function in a spawned process, and returns what it returned or throws what it threw.
export function runInProcess(callable) {
  let outcome = null;

  ComponentProcesses.reset();
  Scheduler.reset();

  try {
    Scheduler.spawn((stack) => {
      try {
        outcome = {result: callable()};
      } catch (error) {
        outcome = {error};
      }

      return stack.pop();
    }, []);

    Scheduler.run();
  } finally {
    ComponentProcesses.reset();
    Scheduler.reset();
  }

  if ("error" in outcome) {
    throw outcome.error;
  }

  return outcome.result;
}

// Starts a turn of the resident process that waits for a message and then returns :finished. Returns
// the promise of its result.
export function runWaitingTurn(process) {
  const entry = () =>
    Scheduler.waitForMessage((stack) => {
      Scheduler.removeMessage();
      Scheduler.state.x[0] = Type.atom("finished");

      return stack.pop();
    });

  const fun = () => Scheduler.callEntry(entry, []);
  fun.entry = entry;

  return Scheduler.runIn(process, fun, []);
}

// Hands the data layer to the runtime, as the runtime entry file of an app with a data model does.
export function setDataLayer() {
  Hologram.dataLayer = DataLayer;
}

// Hands the dev tools to the runtime, as the runtime entry file of a build that ships them does.
export function setDevTools() {
  Hologram.devTools = DevTools;
}

// What the snapshot of the given entry is kept under when its page is under the address bar's URL.
export function snapshotKeyOf(historyId) {
  return PageSnapshots.key(historyId, ownUrl());
}

// Stubs the action/3 function of every component with the given body, and returns the stub, which gets
// the action's name, params and component struct. The functions looked up for anything else are the real
// ones. A promise the body returns is what starting a process that waits gives. The caller restores
// Interpreter.namedFunction.
export function stubActionFunction(body) {
  const actionStub = sinon.stub().callsFake(body);

  const namedFunctionStub = sinon
    .stub(Interpreter, "namedFunction")
    .callsFake((module, functionNameStr, args, context) =>
      functionNameStr === "action"
        ? actionStub
        : namedFunctionStub.wrappedMethod(
            module,
            functionNameStr,
            args,
            context,
          ),
    );

  return actionStub;
}

export function syncFunFixture(paramNames, body) {
  return clauseFunFixture(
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

// Builds an anonymous function that waits for a message, which code called from JS can't do.
export function waitingFunFixture(paramNames) {
  return syncFunFixture(paramNames, () =>
    Scheduler.callEntry(() => Scheduler.waitForMessage(null), []),
  );
}

// Calls the function with a query term and the struct it stands for, while Inspector converts the term
// to that struct, as the data layer makes it do, and any other object to null.
export function withQueryTermFixture(callable) {
  const originalStructFromQueryTerm = Inspector.structFromQueryTerm;
  const term = {cardinality: "set", entity: "MyApp.Task"};

  const struct = Type.struct("Hologram.Query", [
    [Type.atom("cardinality"), Type.atom("set")],
    [Type.atom("entity"), Type.alias("MyApp.Task")],
  ]);

  Inspector.structFromQueryTerm = (value) => (value === term ? struct : null);

  try {
    return callable({struct, term});
  } finally {
    Inspector.structFromQueryTerm = originalStructFromQueryTerm;
  }
}
