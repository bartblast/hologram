"use strict";

import ActionLock from "./action_lock.mjs";
import Bitstring from "./bitstring.mjs";
import CallStack from "./erts/call_stack.mjs";
import createTermComparer from "./term_comparer.mjs";
import {MAX_DEPTH} from "./deep_walk.mjs";
import ERTS from "./erts.mjs";
import FlatMap from "./persistent_map/flat_map.mjs";
import HologramBoxedError from "./errors/boxed_error.mjs";
import HologramInterpreterError from "./errors/interpreter_error.mjs";
import Inspector from "./inspector.mjs";
import LiteralSet from "./literal_set.mjs";
import ProcessExit from "./errors/process_exit.mjs";
import ScriptEvaluator from "./script_evaluator.mjs";
import StringOrder from "./string_order.mjs";
import Type from "./type.mjs";

// The OTP application a module belongs to decides which formatter its BIF errors name: erts
// modules name erl_erts_errors, kernel modules name erl_kernel_errors, and the rest are stdlib
// modules naming erl_stdlib_errors. Only the modules that depart from the stdlib default are
// listed - a raise site whose module names a different formatter states it at the site.
const BIF_FORMAT_MODULES = {
  atomics: "erl_erts_errors",
  erlang: "erl_erts_errors",
  erts_internal: "erl_erts_errors",
  os: "erl_kernel_errors",
  persistent_term: "erl_erts_errors",
};

// Atoms whose names match render without asking Elixir how to - see inspectAtomAs().
const ATOM_IDENTIFIER_REGEX = /^[a-z_][a-zA-Z0-9_]*[?!]?$/;

const ATOM_FAST_PATHS = {
  key: (name) => `${name}:`,
  literal: (name) => `:${name}`,
  remote_call: (name) => name,
};

// The types whose terms can hold other terms.
const CONTAINER_TYPES = new Set([
  "anonymous_function",
  "list",
  "map",
  "native_record",
  "tuple",
]);

// The longest timeout a receive can have, in milliseconds, as on the BEAM.
const MAX_RECEIVE_TIMEOUT = 2 ** 32 - 1;

// The pairs an equality check has put off, the left and the right term of each, one after another.
// It's kept outside the class, as private static fields are slow in the es2021 bundle.
const deferredPairs = [];

// The parts of the modules that aren't on their proxies. They're kept outside the class for the same
// reason, and Interpreter.moduleMaps gives them to the code table.

// The lambdas of compiled funs, as a Map of module atom text to a Map of module version to a Map
// of index to entry (see defineCompiledLambda() and #lambdaVersion()).
const compiledLambdas = new Map();

// The clause heads of manually ported functions, by the module's name, without the Elixir prefix, and
// then by "function/arity" (see defineFunctionClauseHeads()).
const functionClauseHeads = Object.create(null);

// What builds the info of each module whose info is in a loaded bundle, by the module's atom text
// (see defineModuleInfo()).
const moduleInfos = new Map();

// The native record definitions compiled modules register, as a Map of module atom text to a Map
// of record name atom text to entry (see defineNativeRecord()). Nested rather than keyed by one
// joined string, since atom text can hold any separator.
const nativeRecords = new Map();

// A function that gives the text naming the place whose code runs now and can't wait, or null when
// there's no such place or it isn't known. Set by Interpreter.withNoWaitPlace(), and kept outside the
// class for the same reason.
let noWaitPlace = null;

// The key of the function that answers for the ones its module doesn't export, on the module's proxy.
const UNDEFINED_FUNCTION_HANDLER = "$handle_undefined_function/2";

export default class Interpreter {
  // The most arguments erlang:apply/2 and erlang:apply/3 take, as on the BEAM.
  static MAX_APPLY2_ARGS = 1022;
  static MAX_APPLY3_ARGS = 1023;

  // The most arguments erlang:hibernate/3 takes, as on the BEAM since OTP 28.
  static MAX_HIBERNATE_ARGS = 256;

  // The lambda of a compiled fun restored before its code was there. Calling the fun looks the code
  // up (see canCallFun()).
  static PENDING_LAMBDA = Symbol("pending lambda");

  // The digest of the script whose functions are being defined, null outside one (see
  // ScriptRegistry.defineLoaded()). A waiting copy remembers the script it came from.
  static definingScriptDigest = null;

  // What the code table takes out and puts back when a module is deleted or replaced (see
  // erts/code_table.mjs), which is in a script of its own. A list, since every page carries it and
  // the names of an object's keys aren't minified.
  static moduleMaps = [
    compiledLambdas,
    functionClauseHeads,
    moduleInfos,
    nativeRecords,
  ];

  // The proxies a call to a module the client doesn't have reads its functions from, by the
  // module's atom text (see missingModule()).
  static #missingModules = new Map();

  // The prototype of every module proxy, including a missing module's (see missingModule()). A
  // function that exists is the module proxy's own property, so it's read without this handler,
  // which only a missing key reaches. All modules share it, since the module proxy the key was read
  // from comes as the receiver. A missing function is given as a function that answers for it (see
  // #missingFunction()).
  static #moduleProxyPrototype = new Proxy(
    {},
    {
      get(target, functionArityStr, moduleProxy) {
        if (functionArityStr in target) {
          return target[functionArityStr];
        }

        // Tools that print or inspect a module proxy read symbols like Symbol.toStringTag from it.
        if (typeof functionArityStr === "symbol") {
          return undefined;
        }

        const separatorIndex = functionArityStr.lastIndexOf("/");

        // A waiting call names the function the way the plain call does.
        if (
          separatorIndex >= 0 &&
          /^\d+$/.test(functionArityStr.slice(separatorIndex + 1))
        ) {
          return Interpreter.#missingFunction(
            moduleProxy.__exModule__,
            functionArityStr.slice(0, separatorIndex).replace(/@async$/, ""),
            Number(functionArityStr.slice(separatorIndex + 1)),
          );
        }

        // Any other key names no function, so there are no args to carry.
        Interpreter.raiseUndefinedFunctionError(
          moduleProxy.__exModule__,
          functionArityStr,
          [],
        );
      },
    },
  );

  // For each module proxy, the digests of the scripts that defined a waiting copy of each of its
  // functions, by the copy's key, with null for a copy defined outside a script, like the
  // runtime's. A page script holds only the copies its own waiting code reaches, so another page's
  // plain definition of a function must not take the copy a page loaded earlier still calls, and
  // every script that defined a copy still holds a page that may call it, unless the script's copies
  // were let go (see #setWaitingVersion() and #releasedScripts).
  static #copyScripts = new WeakMap();

  // The digests of the scripts whose copies a plain definition replaces again, since they can be stale:
  // a live reload rebuilt or deleted their pages, or the tab's page code moved to another build (see
  // releaseScriptCopies()). A script is taken out when its copies are held again (see
  // holdScriptCopies()).
  static #releasedScripts = new Set();

  // The reflection functions, which a missing one gets a hint for in #undefinedFunctionHint().
  // Keep in sync with Hologram.Compiler.DynamicCallSites.reflection_functions/0.
  static #REFLECTION_FUNCTIONS = new Set([
    "__changeset__/0",
    "__schema__/1",
    "__schema__/2",
  ]);

  // The functions every struct type has, which a missing one gets a hint of its own for in
  // #undefinedFunctionHint().
  static #STRUCT_FUNCTIONS = new Set(["__struct__/0", "__struct__/1"]);

  // The body of asyncApply(), in a frame-tracking wrapper that names erlang:apply/3, as the
  // bundle's wrapper of the apply/3 port does, so the two give the same stack traces.
  static #asyncApplyWrapper = Interpreter.#buildFrameTrackingWrapper(
    "erlang",
    true,
    "apply",
    3,
    (module, fun, args) => {
      Interpreter.prepareApply(module, fun, args);

      // apply/3 has no waiting copy, so one called through apply/3 is applied here again, to call
      // the waiting version of the function it's given.
      if (
        Type.atomToString(module) === "erlang" &&
        Type.atomToString(fun) === "apply" &&
        Type.listLength(args) === 3
      ) {
        return Interpreter.asyncApply(...Type.listToArray(args));
      }

      const context = Interpreter.buildContext({module: Type.nil()});

      return Interpreter.asyncCallNamedFunction(module, fun, args, context);
    },
  );

  // Deps: [:lists.keyfind/3]
  static accessKeywordListElement(keywordList, key, defaultValue = null) {
    const keyfindRes = Erlang_Lists["keyfind/3"](
      key,
      Type.integer(1),
      keywordList,
    );

    return Type.isTuple(keyfindRes)
      ? Type.tupleGet(keyfindRes, 1)
      : defaultValue;
  }

  // The :erlang.apply/3 that compiled code outside waiting code calls. A function that awaits a
  // task returns a promise, which such code would carry on as a value, so it raises an error that
  // says so instead.
  static applySync(module, fun, args) {
    const mark = ActionLock.mark();
    const result = Erlang["apply/3"](module, fun, args);

    if (result instanceof Promise) {
      const functionName = Interpreter.inspectAtomAs(
        "remote_call",
        Type.atomToString(fun),
      );

      Interpreter.raiseCantWaitError(
        result,
        `${Interpreter.inspect(module)}.${functionName}/${Type.listLength(args)}`,
        "it was called from code that can't wait for it",
        mark,
      );
    }

    return result;
  }

  // The :erlang.apply/3 that waiting code calls: the same checks and frames as the apply/3 port,
  // then the function's waiting version is called, as in asyncCallNamedFunction(). The caller
  // awaits the result.
  static asyncApply(module, fun, args) {
    return Interpreter.#asyncApplyWrapper(module, fun, args);
  }

  // What :erlang.apply/3 does before calling the function, shared by the apply/3 port and
  // asyncApply(): raises for invalid args or too many of them, and leaves on the call stack the frames
  // the BEAM shows. Runs inside the frame of apply/3.
  static prepareApply(module, fun, args) {
    // The BEAM shows no frame of apply's own once it has called the function,
    // but keeps the caller's when apply fails, even after a tail call.
    const errorReason =
      !Type.isAtom(module) || !Type.isAtom(fun)
        ? "badarg"
        : Interpreter.applyArgsError(args, Interpreter.MAX_APPLY3_ARGS);

    if (errorReason !== null) {
      CallStack.revealApplyCaller(true);

      Interpreter.raiseBifError(errorReason, "erlang", "apply", [
        module,
        fun,
        args,
      ]);
    }

    // The BEAM also keeps the caller when apply/3 calls exit/1, throw/1 or
    // error/1,2,3 (apply/2 calling them as funs doesn't).
    if (Type.atomToString(module) === "erlang") {
      const name = Type.atomToString(fun);
      const arity = Type.listLength(args);

      if (
        ((name === "exit" || name === "throw") && arity === 1) ||
        (name === "error" && arity >= 1 && arity <= 3)
      ) {
        CallStack.revealApplyCaller();
      }
    }

    CallStack.hideErlangFrame("apply");
  }

  // The reason erlang:apply/2,3 fails with for the args list, "system_limit" or "badarg", or null when
  // the list is fine. The limit is the most args the function takes. The BEAM counts the args before
  // it looks at an improper list's tail, so the tail isn't one of them, unlike in hasTooManyArgs().
  // It's O(1), since it runs on every apply.
  static applyArgsError(args, limit) {
    const isProper = Type.isProperList(args);

    if (Interpreter.hasTooManyArgs(args, isProper ? limit : limit + 1)) {
      return "system_limit";
    }

    return isProper ? null : "badarg";
  }

  // The attempted clauses FunctionClauseError.blame/2 sets for the given args
  // (a JS array of terms). Returns null unless every clause head carries its
  // rendered sources. None does with client stacktraces disabled, and one
  // whose sources would spell a server-only default never does.
  static blameClauseHeads(clauseHeads, args) {
    if (
      clauseHeads.length === 0 ||
      clauseHeads.some((clauseHead) => !clauseHead.blame)
    ) {
      return null;
    }

    return Type.list(
      clauseHeads.map((clauseHead) =>
        Interpreter.#blameClauseHead(clauseHead, args),
      ),
    );
  }

  // Turns an :error reason into the exception struct in its display form,
  // mirroring Elixir's Exception.blame/3: the reason is normalized and the
  // exception module's blame/2 callback refines the struct against the
  // stacktrace (e.g. ArithmeticError appending the failed operation). Only
  // the struct is taken from the returned pair - the client keeps reporting
  // the raw trace, the way rescue clauses see it. The hint is the error's own
  // (see HologramBoxedError's hint).
  // Deps: [Exception.blame/3]
  static blameError(reason, stacktrace = Type.list(), hint = null) {
    const result = Elixir_Exception["blame/3"](
      Type.atom("error"),
      reason,
      stacktrace,
    );

    return Interpreter.#addUndefinedFunctionHint(
      reason,
      Type.tupleGet(result, 0),
      stacktrace,
      hint,
    );
  }

  // All the frames an error carries, boxed, for the reports a developer reads,
  // without a nameless one, which would read as nil.nil/0 (see CallStack).
  // Code gets the ones of boxStacktrace() instead.
  static boxFullStacktrace(error) {
    return Type.isList(error.stacktrace)
      ? error.stacktrace
      : Type.list(
          error.stacktrace
            .filter((frame) => !CallStack.isNameless(frame))
            .map(CallStack.boxFrame),
        );
  }

  // The stacktrace an error carries, boxed, as code gets it on the BEAM, which
  // limits its depth (see CallStack.boxFrames()). An error raised through
  // :erlang.raise/3 already carries a boxed and limited one, one raised any
  // other way carries the shadow call stack's own frames.
  static boxStacktrace(error) {
    return Type.isList(error.stacktrace)
      ? error.stacktrace
      : CallStack.boxFrames(error.stacktrace, error.maxTraceDepth);
  }

  // Takes the error a compiled function's catch block caught, before its handler runs. The error's
  // trace shares the call stack's frames, and the catching function's frame is still live: the
  // calls its handler makes move the frame's line, which would change the trace a rethrow,
  // build_stacktrace or __STACKTRACE__ gives, and the error's report. So that frame is replaced in
  // the trace by a copy of it as it is now.
  // A trace given to :erlang.raise/3 is already boxed and stays as it is. Returns the error.
  static catchError(error) {
    const stacktrace = error.stacktrace;

    if (Array.isArray(stacktrace)) {
      const frame = CallStack.peek();
      const index = frame === undefined ? -1 : stacktrace.indexOf(frame);

      if (index !== -1) {
        stacktrace[index] = {...frame};
      }
    }

    return error;
  }

  // The value a compiled catch expression gives for the error it caught, as
  // on the BEAM: a throw gives its value, an exit {'EXIT', Reason} and an
  // error {'EXIT', {Reason, Stacktrace}}.
  static catchValue(error) {
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const value = error.value;
    const kind = Type.atomToString(error.kind);

    if (kind === "throw") {
      return value;
    }

    const reason =
      kind === "exit"
        ? value
        : Type.tuple([value, Interpreter.boxStacktrace(error)]);

    return Type.tuple([Type.atom("EXIT"), reason]);
  }

  // Raises the given reason with the given class and the stacktrace of the
  // error a compiled handler caught, as the raw_raise instruction does. The
  // caught error itself is raised again when neither the class nor the reason
  // changed, which keeps its derived struct and message. With a class other
  // than error, exit or throw nothing is raised and badarg is returned, as
  // :erlang.raise/3 does.
  static rawRaise(kind, value, error) {
    if (
      !Type.isAtom(kind) ||
      !["error", "exit", "throw"].includes(Type.atomToString(kind))
    ) {
      return Type.atom("badarg");
    }

    if (
      Type.atomToString(kind) === Type.atomToString(error.kind) &&
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      value === error.value
    ) {
      throw error;
    }

    const newError = HologramBoxedError.underived(value, kind);
    const stacktrace = error.stacktrace;

    newError.stacktrace = Array.isArray(stacktrace)
      ? stacktrace.slice()
      : stacktrace;

    newError.maxTraceDepth = error.maxTraceDepth;

    // The struct and message may read the raising frame, and the message shows
    // the stacktrace, so they derive against the one it now carries.
    newError.rederive();

    throw newError;
  }

  // Raises the given reason again with the class and stacktrace of the error a
  // compiled handler caught, as the bif raise instruction does.
  static reraise(error, value) {
    Interpreter.rawRaise(error.kind, value, error);
  }

  static buildContext(data = {}) {
    const {module, vars} = data;
    const context = {module: null, vars: {}};

    if (module) {
      context.module = Type.isAlias(module) ? module : Type.alias(module);
    }

    if (vars) {
      context.vars = vars;
    }

    return context;
  }

  // Builds the capture of a named function, &module.functionName/arity. The module and the function
  // name are boxed atoms, the arity a number. The capture's context has no module, so a call can't
  // reach a private function.
  static buildFunctionCapture(module, functionName, arity) {
    return Type.functionCapture(
      Type.capturedModuleName(module),
      Type.atomToString(functionName),
      arity,
      Interpreter.buildContext(),
    );
  }

  // Apart from the frame tracking and compiled fun unit tests, callAnonymousFunction() has no
  // unit tests in interpreter_test.mjs, only:
  // * feature tests in test/features/test/function_calls/anonymous_function_test.exs,
  // * feature tests in test/features/test/function_calls/function_capture_test.exs,
  // * consistency tests in test/elixir/hologram/ex_js_consistency/interpreter_test.exs (call anonymous function section).
  // * consistency tests in test/elixir/hologram/ex_js_consistency/interpreter_test.exs (call function capture section).
  // Unit test maintenance in interpreter_test.mjs would be problematic because tests would need to be updated
  // each time Hologram.Compiler.Bytecode's implementation changes.
  static callAnonymousFunction(fun, argsArray) {
    if (!Interpreter.canCallFun(fun, argsArray)) {
      Interpreter.raiseFunCallError(fun, argsArray);
    }

    return Interpreter.#callCheckedFun(fun, argsArray);
  }

  // The callAnonymousFunction() waiting code makes. A compiled fun made in waiting code runs its
  // lambda's waiting copy, one made elsewhere its only lambda. A capture of a named function calls
  // that function's waiting version. The caller awaits the result.
  static asyncCallAnonymousFunction(fun, argsArray) {
    if (!Interpreter.canCallFun(fun, argsArray)) {
      Interpreter.raiseFunCallError(fun, argsArray);
    }

    return fun.lambda === null
      ? Interpreter.#callCapturedFunction(fun, argsArray, true)
      : Interpreter.#callCompiledFun(fun, argsArray, true);
  }

  // The callAnonymousFunction() code that can't wait makes: compiled code outside waiting code,
  // the sync versions of the ports and the manually ported functions that call a callback. A
  // callback that awaits a task returns a promise, which such code would carry on as a value, so
  // it raises an error that says so instead. The caller, when given, is the text that names the
  // function making the call.
  static callAnonymousFunctionSync(fun, argsArray, caller = null) {
    if (!Interpreter.canCallFun(fun, argsArray)) {
      Interpreter.raiseFunCallError(fun, argsArray);
    }

    return Interpreter.callCheckedFunSync(fun, argsArray, caller);
  }

  // The callAnonymousFunctionSync() of a fun that canCallFun() accepted with the args.
  static callCheckedFunSync(fun, argsArray, caller = null) {
    const mark = ActionLock.mark();

    const result =
      caller === null
        ? Interpreter.#callCheckedFun(fun, argsArray)
        : Interpreter.withNoWaitPlace(
            () => `a callback passed to ${caller}`,
            () => Interpreter.#callCheckedFun(fun, argsArray),
          );

    if (result instanceof Promise) {
      Interpreter.raiseCallbackCantWaitError(result, fun, caller, mark);
    }

    return result;
  }

  // The callAnonymousFunction() of a fun that canCallFun() accepted with the args.
  static #callCheckedFun(fun, argsArray) {
    return fun.lambda === null
      ? Interpreter.#callCapturedFunction(fun, argsArray)
      : Interpreter.#callCompiledFun(fun, argsArray);
  }

  // Calls the function a capture that canCallFun() accepted names, or its waiting version when
  // waiting is true. A capture pushes no frame of its own: the function's wrapper pushes the
  // frame, as on the BEAM, where such a capture is the named function. A function the client
  // doesn't have, like a server-only one, raises here, once the capture is called, unless a handler
  // answers for it (see undefinedFunctionCall()).
  static #callCapturedFunction(fun, argsArray, waiting = false) {
    const module = fun.capturedModule.startsWith(":")
      ? Type.atom(fun.capturedModule.slice(1))
      : Type.alias(fun.capturedModule);

    const functionName = Type.atom(fun.capturedFunction);
    const args = Type.list(argsArray);

    return waiting
      ? Interpreter.asyncCallNamedFunction(
          module,
          functionName,
          args,
          fun.context,
        )
      : Interpreter.callNamedFunction(module, functionName, args, fun.context);
  }

  // Calls the lambda of a compiled fun that canCallFun() accepted, or its waiting copy when waiting
  // is true and the fun has one. The lambda pushes its own frame. One still pending has no code on
  // the page, which the BEAM finds out only once the fun is called. The process's error handler can
  // answer for it (see undefinedLambdaCall()).
  static #callCompiledFun(fun, argsArray, waiting = false) {
    if (fun.lambda === Interpreter.PENDING_LAMBDA) {
      const [handler, handlerArgs] =
        Interpreter.undefinedLambdaCall(fun, argsArray) ??
        Interpreter.#raiseUndefinedFunError(fun, argsArray);

      return handler(...handlerArgs);
    }

    const lambda = waiting ? (fun.asyncLambda ?? fun.lambda) : fun.lambda;

    return lambda(...argsArray, ...fun.env);
  }

  // Calls the fun in bytecode-compiled code's call_fun and call_fun2. Compiled code can't wait,
  // and even a compiled fun can return a promise when it reaches a waiting function through
  // apply/3 or an external call, so every fun goes through callAnonymousFunctionSync(), which
  // also raises badfun for a term that isn't a fun.
  static callFun(fun, argsArray) {
    return Interpreter.callAnonymousFunctionSync(fun, argsArray);
  }

  // Calls the fun in bytecode-compiled code's tail fun call, made of call_fun or call_fun2
  // followed by deallocate and return, which the BEAM drops the caller's frame on. The fun runs
  // with that frame hidden. When the fun can't take the args, the BEAM instead keeps that frame,
  // at the call's line, and the BEAM's interpreter also keeps the frame below it, the one the
  // caller returns to. Hologram follows the interpreter, which the ARM JIT differs from here.
  static callFunLast(fun, argsArray) {
    if (!Interpreter.canCallFun(fun, argsArray)) {
      Interpreter.raiseFunCallError(fun, argsArray);
    }

    Interpreter.markTailCall();

    return Interpreter.callCheckedFunSync(fun, argsArray);
  }

  // The callFunLast() waiting code makes: the fun runs its waiting version, as in
  // asyncCallAnonymousFunction(), and the caller awaits the result.
  static asyncCallFunLast(fun, argsArray) {
    if (!Interpreter.canCallFun(fun, argsArray)) {
      Interpreter.raiseFunCallError(fun, argsArray);
    }

    Interpreter.markTailCall();

    return Interpreter.asyncCallAnonymousFunction(fun, argsArray);
  }

  // Whether the call of fun with the args (a JS array of terms) gets as far as running the fun. When
  // it doesn't, raiseFunCallError() raises its error. A pending lambda whose code is there by now is
  // set on the fun (see resolveCompiledFun()). When the page holds only other versions of the fun's
  // module, or the fun's own lambda takes another number of args, the call fails here, as on the
  // BEAM. When it holds no code for the fun at all, the call is let through and raises undef, unless
  // the process's error handler answers for it (see undefinedLambdaCall()). That
  // includes a fun of a registered version whose own lambda isn't there, which raises badfun on
  // the BEAM: a bundle can hold some lambdas of a module version and not others, so the fun's code
  // may just not be in this bundle. One build can give a module more than one version, the
  // server's and the client's own (see defineCompiledLambda()), so a server fun raises badfun when
  // the page holds only lambdas of the client's own, also when its code is just not in this bundle.
  static canCallFun(fun, argsArray) {
    if (!Type.isAnonymousFunction(fun) || argsArray.length !== fun.arity) {
      return false;
    }

    Interpreter.resolveCompiledFun(fun);

    if (fun.lambda !== Interpreter.PENDING_LAMBDA) {
      return true;
    }

    return !Interpreter.#hasNoLambdaOfFun(fun);
  }

  // Apart from the undefined function handler unit tests, callNamedFunction() has no unit tests in
  // interpreter_test.mjs, only:
  // * feature tests in test/features/test/function_calls/local_function_test.exs,
  // * feature tests in test/features/test/function_calls/remote_function_test.exs,
  // * consistency tests in test/elixir/hologram/ex_js_consistency/interpreter_test.exs (call local function section).
  // * consistency tests in test/elixir/hologram/ex_js_consistency/interpreter_test.exs (call remote function section).
  // Unit test maintenance in interpreter_test.mjs would be problematic because tests would need to be updated
  // each time Hologram.Compiler.Bytecode's implementation changes.
  static callNamedFunction(module, functionName, args, context) {
    const argsArray = Type.listToArray(args);

    const fun = Interpreter.namedFunction(
      module,
      Type.atomToString(functionName),
      argsArray,
      context,
    );

    return fun(...argsArray);
  }

  // The callNamedFunction() waiting code makes: the same checks, then the function's waiting
  // version is called - its waiting copy, an alias of the function itself, or an Erlang function's
  // async version - and the function itself when it has none, like an Erlang function that calls no
  // callbacks. The caller awaits the result.
  static asyncCallNamedFunction(module, functionName, args, context) {
    const argsArray = Type.listToArray(args);

    const fun = Interpreter.namedFunction(
      module,
      Type.atomToString(functionName),
      argsArray,
      context,
      true,
    );

    return fun(...argsArray);
  }

  // Implements structural comparison, see: https://hexdocs.pm/elixir/main/Kernel.html#module-structural-comparison
  static compareTerms(term1, term2) {
    // Numbers are what's compared most, and they don't need the comparer
    if (Type.isNumber(term1) && Type.isNumber(term2)) {
      return Interpreter.#compareNumberValues(
        Type.numberValue(term1),
        Type.numberValue(term2),
      );
    }

    return comparer.compare(term1, term2, false);
  }

  // Implements exact term order, where an integer and a float that are equal in value still differ
  // (an integer comes first), like :erts_internal.cmp_term/2 and map key order.
  static compareTermsExactly(term1, term2) {
    return comparer.compare(term1, term2, true);
  }

  // The atom text of the module a capture holds as Type.capturedModuleName() gives it: an Erlang
  // module with a leading colon, an Elixir one without its "Elixir." prefix.
  static capturedModuleAtomText(capturedModule) {
    return capturedModule.startsWith(":")
      ? capturedModule.slice(1)
      : `Elixir.${capturedModule}`;
  }

  // Where a compiled fun was defined, as Elixir's Inspect.Function writes it: the module
  // inspected as an atom (":u" for an Erlang module, "Enum" for an Elixir one), then
  // ".name/arity" of the function definition when the lambda's name follows the
  // "-name/arity-fun-N-" form (see Code.Identifier.extract_anonymous_fun_parent/1), or
  // ".name" of the lambda itself otherwise, like "a" of fun a/1.
  // Deps: [Macro.inspect_atom/3]
  static compiledFunctionPlace(fun) {
    const moduleName = Inspector.inspectAtom(fun.context.module);

    // A fun whose code the page doesn't hold has no name, as on the BEAM with its module unloaded.
    if (fun.name === null) {
      return moduleName;
    }

    if (fun.name.startsWith("-")) {
      const segments = fun.name.slice(1).split("/");
      const trailingParts = segments.at(-1).split("-");

      if (trailingParts.length === 4 && trailingParts[3] === "") {
        const parentName = segments.slice(0, -1).join("/");
        const parentArity = trailingParts[0];

        return `${moduleName}.${Interpreter.inspectAtomAs("remote_call", parentName)}/${parentArity}`;
      }
    }

    return `${moduleName}.${Interpreter.inspectAtomAs("remote_call", fun.name)}`;
  }

  // Returns the entry defineCompiledLambda() registered for the given module (atom text), index and
  // version: {module, name, totalArity, index, oldUniq, lambda, newUniq}, where module is the module
  // atom, or null when there is none. The version is the newUniq (see defineCompiledLambda()), or the
  // oldUniq when newUniq is null, which is how the BEAM finds a fun's code.
  static compiledLambda(module, index, oldUniq, newUniq = null) {
    return (
      compiledLambdas
        .get(module)
        ?.get(Interpreter.#lambdaVersion(oldUniq, newUniq))
        ?.get(index) ?? null
    );
  }

  static consOperator(head, tail) {
    return Type.cons(head, tail);
  }

  // Builds a native record as a put_record instruction without a source creates it. The module and
  // name are atom texts (JS strings), fieldNames JS strings and values terms, both in instruction
  // order. An external create fails with {badrecord, {M, N}} when the record isn't registered or
  // isn't exported. A local one always finds its entry, since a module registers its records before
  // its functions. Then it fails with {badfield, {{M, N}, F}} for the first given field the
  // definition lacks, then with {novalue, {{M, N}, F}} for the first field in declaration order with
  // neither a given value nor a default. On failure it raises the error when raise is true, else
  // returns undefined. The record shares the entry's definition.
  // Deps: [:erlang.error/1]
  static createNativeRecord(module, name, external, fieldNames, values, raise) {
    // The code loader reads external, to find the entry of the version that a local create is in.
    const entry = Interpreter.nativeRecordEntry(module, name, external);

    if (
      external &&
      (entry === undefined ||
        !Type.nativeRecordDefinitionIsExported(entry.definition))
    ) {
      if (!raise) return undefined;

      Erlang["error/1"](
        Type.tuple([
          Type.atom("badrecord"),
          Type.tuple([Type.atom(module), Type.atom(name)]),
        ]),
      );
    }

    const definition = entry.definition;
    const recordValues = [...entry.defaults];

    for (let i = 0; i < fieldNames.length; i++) {
      const index = Type.nativeRecordDefinitionFieldIndex(
        definition,
        fieldNames[i],
      );

      if (index === undefined) {
        if (!raise) return undefined;

        Interpreter.#raiseNativeRecordFieldError(
          "badfield",
          Type.atom(module),
          Type.atom(name),
          fieldNames[i],
        );
      }

      recordValues[index] = values[i];
    }

    const missingIndex = recordValues.indexOf(undefined);

    if (missingIndex >= 0) {
      if (!raise) return undefined;

      const fieldName = Type.atomToString(
        Type.nativeRecordDefinitionFieldNames(definition)[missingIndex],
      );

      Interpreter.#raiseNativeRecordFieldError(
        "novalue",
        Type.atom(module),
        Type.atom(name),
        fieldName,
      );
    }

    return Type.nativeRecord(definition, recordValues);
  }

  // The text of the place withNoWaitPlace() was given, or null when the running code is in none.
  static currentNoWaitPlace() {
    return noWaitPlace === null ? null : noWaitPlace();
  }

  // The undefinedFunctionCall() of a process without an error handler of its own: the module's
  // $handle_undefined_function/2, unless the module exports the function, here or only on the server,
  // or the handler isn't here. A private function counts as missing, as on the BEAM. It asks for own
  // keys, since a missing one would go on to the module proxy's prototype, which gives a function for
  // any "name/arity".
  static defaultUndefinedFunctionCall(module, functionName, args) {
    const moduleProxy = Interpreter.moduleProxy(module);
    const functionArityStr = `${functionName}/${args.length}`;

    return moduleProxy !== undefined &&
      Object.hasOwn(moduleProxy, "__serverExports__") &&
      !moduleProxy.__serverExports__.has(functionArityStr) &&
      !moduleProxy.__exports__.has(functionArityStr) &&
      Object.hasOwn(moduleProxy, UNDEFINED_FUNCTION_HANDLER)
      ? [
          moduleProxy[UNDEFINED_FUNCTION_HANDLER],
          [Type.atom(functionName), Type.list(args)],
        ]
      : null;
  }

  // Registers the async version of a ported Erlang function that calls
  // callbacks, which waiting code calls so that a callback awaiting a task is
  // waited for. It's keyed "<fun>@async/<arity>" next to the port, frames name
  // the port itself, and it isn't exported, so apply/3 and
  // function_exported?/3 see only the port, as on the server.
  static defineAsyncErlangFunction(
    moduleExName,
    functionName,
    arity,
    jsFunction,
  ) {
    const moduleJsName = Interpreter.moduleJsName(moduleExName);

    Interpreter.maybeInitModuleProxy(moduleExName, moduleJsName, "erlang");
    Type.atom(functionName);

    globalThis[moduleJsName][`${functionName}@async/${arity}`] =
      Interpreter.#buildFrameTrackingWrapper(
        moduleExName,
        true,
        functionName,
        arity,
        jsFunction,
      );
  }

  // Registers the function a compiled module's funs are made of, so a fun restored from its saved
  // form finds its code. The module and name are atom texts (JS strings), and totalArity counts the
  // env values in. index and oldUniq identify a lambda in one version of a module, since erlc
  // derives oldUniq from the module's code. newUniq is a binary term: the MD5 of the server's
  // module for a lambda that can run the server's funs, and the MD5 of the module as rewritten for
  // the client for any other one (see Hologram.Compiler.CompiledErlang.beam_file/2). It's null when
  // it isn't known: the lambda is then found by its oldUniq (see compiledLambda()). Defining a
  // lambda again replaces it, as every bundle holding the module registers its own copy. Returns
  // the entry, which the module's code makes its funs from (see Type.compiledFunctionOf()).
  static defineCompiledLambda(
    module,
    name,
    totalArity,
    index,
    oldUniq,
    lambda,
    newUniq = null,
  ) {
    let moduleVersions = compiledLambdas.get(module);

    if (moduleVersions === undefined) {
      moduleVersions = new Map();
      compiledLambdas.set(module, moduleVersions);
    }

    const version = Interpreter.#lambdaVersion(oldUniq, newUniq);
    let versionLambdas = moduleVersions.get(version);

    if (versionLambdas === undefined) {
      versionLambdas = new Map();
      moduleVersions.set(version, versionLambdas);
    }

    const entry = Object.freeze({
      module: Type.atom(module),
      name,
      totalArity,
      index,
      oldUniq,
      lambda,
      newUniq,
    });

    versionLambdas.set(index, entry);

    return entry;
  }

  // Keeps plain definitions from replacing the waiting copies the script with the given digest
  // defined, as before they were let go (see releaseScriptCopies()), and the ones it defines from now
  // on. Called for a script the server names for the current build, before its functions are defined
  // again or while it's still to arrive, and for one that is as if the tab never heard of it (see
  // PageCode.outdateScripts()).
  static holdScriptCopies(scriptDigest) {
    Interpreter.#releasedScripts.delete(scriptDigest);
  }

  // Lets plain definitions replace again the waiting copies the script with the given digest
  // defined, as its copies can be stale: the function may have changed or left the copy set. Called:
  //
  // - for a page a live reload rebuilt or deleted while this tab stays on another page. A page that
  //   still calls such a copy was rebuilt with it, so it is loaded afresh when visited again.
  // - for every script the tab knows when its page code moves to another build (see
  //   PageCode.outdateScripts()). The ones the new build still has are held again when a payload names
  //   them (see holdScriptCopies()).
  static releaseScriptCopies(scriptDigest) {
    Interpreter.#releasedScripts.add(scriptDigest);
  }

  // Returns the frame-tracking wrapper. Only exported functions go on the module
  // proxy: a local function (isExported false) is called through the returned
  // wrapper, so a remote call to it raises UndefinedFunctionError, as the BEAM
  // raises undef.
  static defineErlangFunction(
    moduleExName,
    functionName,
    arity,
    jsFunction,
    isExported = true,
  ) {
    const moduleJsName = Interpreter.moduleJsName(moduleExName);
    const functionArityStr = `${functionName}/${arity}`;

    Interpreter.maybeInitModuleProxy(moduleExName, moduleJsName, "erlang");
    Type.atom(functionName);

    const wrapper = Interpreter.#buildFrameTrackingWrapper(
      moduleExName,
      true,
      functionName,
      arity,
      jsFunction,
    );

    const moduleProxy = globalThis[moduleJsName];

    if (isExported) {
      moduleProxy[functionArityStr] = wrapper;
      moduleProxy.__exports__.add(functionArityStr);
    }

    Interpreter.#updateCompiledWaitingVersion(
      moduleProxy,
      moduleExName,
      functionName,
      arity,
      wrapper,
      isExported,
    );

    return wrapper;
  }

  // Registers the waiting copy of a compiled Erlang function, whose calls wait for what they call
  // (see Hologram.Compiler.CallGraph.list_async_copy_mfas/2), and returns its frame-tracking
  // wrapper. An exported copy is keyed "<fun>@async/<arity>" next to the function, where
  // waitingFunction() finds it, and isn't exported, so apply/3 and function_exported?/3 see only
  // the function, as on the server. A local copy (isExported false) is called through the
  // returned wrapper. Frames name the function itself.
  static defineErlangFunctionCopy(
    moduleExName,
    functionName,
    arity,
    jsFunction,
    isExported = true,
  ) {
    const moduleJsName = Interpreter.moduleJsName(moduleExName);

    Interpreter.maybeInitModuleProxy(moduleExName, moduleJsName, "erlang");
    Type.atom(functionName);

    const wrapper = Interpreter.#buildFrameTrackingWrapper(
      moduleExName,
      true,
      functionName,
      arity,
      jsFunction,
    );

    if (isExported) {
      Interpreter.#putCopy(
        globalThis[moduleJsName],
        functionName,
        arity,
        wrapper,
      );
    }

    return wrapper;
  }

  // Registers the clause heads a manually ported function stands in for, so its
  // raise sites can report attempted clauses. Ported functions have no encoded
  // clauses of their own - only the JavaScript implementation - so the heads
  // arrive separately, without bodies.
  static defineFunctionClauseHeads(
    moduleExName,
    functionName,
    arity,
    visibility,
    clauseHeads,
  ) {
    (functionClauseHeads[moduleExName] ??= {})[`${functionName}/${arity}`] = {
      visibility,
      clauses: clauseHeads,
    };
  }

  // The waiting version is what waiting code calls in place of the function, for a function that calls
  // callbacks, so a callback that waits is waited for (see @async_manually_ported_elixir_mfas in
  // Hologram.Compiler.CallGraph). Frames name the function itself. It isn't exported, so apply/3 and
  // function_exported?/3 see only the function, as on the server.
  static defineManuallyPortedFunction(
    moduleExName,
    functionArityStr,
    visibility,
    fun,
    waitingFun = null,
  ) {
    const moduleJsName = Interpreter.moduleJsName("Elixir." + moduleExName);

    // The arity separator is the last slash - operator function names such as
    // "..//" contain slashes of their own.
    const separatorIndex = functionArityStr.lastIndexOf("/");
    const functionName = functionArityStr.slice(0, separatorIndex);
    const arity = Number(functionArityStr.slice(separatorIndex + 1));

    Interpreter.maybeInitModuleProxy(moduleExName, moduleJsName);
    Type.atom(functionName);

    const wrap = (wrappedFun) =>
      Interpreter.#buildFrameTrackingWrapper(
        moduleExName,
        false,
        functionName,
        arity,
        wrappedFun,
      );

    const wrapper = wrap(fun);

    globalThis[moduleJsName][functionArityStr] = wrapper;

    // Waiting code calls a manually ported function without a waiting version by its plain key, but a
    // function defined here that also has a compiled version, like an entity type's __struct__/1, is
    // called by its waiting one.
    Interpreter.#setWaitingVersion(
      globalThis[moduleJsName],
      functionName,
      arity,
      waitingFun === null ? wrapper : wrap(waitingFun),
    );

    if (visibility === "public") {
      globalThis[moduleJsName].__exports__.add(functionArityStr);
    }
  }

  // Registers what erlang:get_module_info/1,2 answers for a compiled module (see moduleInfo()). The
  // module is atom text (a JS string). functions is a flat JS array with the name, the arity and 1 or
  // 0 for exported of each function, and nifs one with the name and arity of each NIF, both in the
  // module's code order. buildTerms returns the attributes, compile and md5 terms, and isn't called
  // until the info is read for the first time. The function names, which the NIFs are among, become
  // atoms as the page loads, since on the server they exist once the module is loaded. Two bundles may
  // register the same module, with the same data.
  static defineModuleInfo(module, functions, nifs, buildTerms) {
    for (let i = 0; i < functions.length; i += 3) {
      Type.atom(functions[i]);
    }

    let info = null;

    const buildInfo = () => {
      const allFunctions = [];
      const exportedFunctions = [];
      const nifFunctions = [];

      const boxFunction = (name, arity) =>
        Type.tuple([Type.atom(name), Type.integer(arity)]);

      for (let i = 0; i < functions.length; i += 3) {
        const fun = boxFunction(functions[i], functions[i + 1]);
        allFunctions.push(fun);

        if (functions[i + 2] === 1) {
          exportedFunctions.push(fun);
        }
      }

      for (let i = 0; i < nifs.length; i += 2) {
        nifFunctions.push(boxFunction(nifs[i], nifs[i + 1]));
      }

      const [attributes, compile, md5] = buildTerms();

      return {
        attributes,
        compile,
        exports: Type.list(exportedFunctions),
        functions: Type.list(allFunctions),
        md5,
        nifs: Type.list(nifFunctions),
      };
    };

    moduleInfos.set(module, () => (info ??= buildInfo()));
  }

  // Registers a native record definition of a compiled module and returns its entry:
  // {definition, defaults}, where definition is built by Type.nativeRecordDefinition() and defaults
  // has a term, or undefined for a field without one, per field in declaration order. The module and
  // name are atom texts (JS strings), fieldNames atom terms in declaration order. Defining a record
  // again replaces its entry, as a reloaded module redefines its records.
  static defineNativeRecord(module, name, isExported, fieldNames, defaults) {
    const entry = Object.freeze({
      definition: Type.nativeRecordDefinition(
        Type.atom(module),
        Type.atom(name),
        isExported,
        fieldNames,
      ),
      defaults: Object.freeze([...defaults]),
    });

    let moduleRecords = nativeRecords.get(module);

    if (moduleRecords === undefined) {
      moduleRecords = new Map();
      nativeRecords.set(module, moduleRecords);
    }

    moduleRecords.set(name, entry);

    return entry;
  }

  static defineNotImplementedErlangFunction(moduleExName, functionName, arity) {
    const moduleJsName = Interpreter.moduleJsName(moduleExName);

    Interpreter.maybeInitModuleProxy(moduleExName, moduleJsName, "erlang");
    Type.atom(functionName);

    const moduleProxy = globalThis[moduleJsName];

    const fun = () =>
      Interpreter.raiseNotYetPortedError(moduleExName, functionName, arity);

    moduleProxy[`${functionName}/${arity}`] = fun;

    // Waiting code calls an Elixir module's function as "<fun>@async/<arity>" directly. The stub is
    // on the module proxy whether the function is exported or not, so it's always registered there
    // too.
    if (Interpreter.#isElixirModuleName(moduleExName)) {
      Interpreter.#setWaitingVersion(moduleProxy, functionName, arity, fun);
    }
  }

  // Registers a compiled Erlang function that can pause, and returns it. Its code runs as blocks of
  // the scheduler loop (see erts/scheduler.mjs), which are all the one JS function given here as
  // code. catches tells whether it handles the errors of the functions it calls. Pausable code
  // calls the function by returning its entry block. JS code calls the function itself, which runs the
  // blocks to the end of the call and returns the result (see callEntry() in erts/scheduler.mjs).
  // Only an exported function goes on the module proxy, as in defineErlangFunction().
  //
  // A function defined with client stacktraces off has its bare code as the entry block, so its calls
  // don't read the setting, which would make them slower, and never have a call stack frame. One
  // defined with them on reads the setting on each call, like a plain function. So Hologram.config
  // and ERTS.scheduler have to be set before the functions are defined.
  static definePausableFunction(
    moduleExName,
    functionName,
    arity,
    code,
    isExported = true,
    catches = false,
  ) {
    const moduleJsName = Interpreter.moduleJsName(moduleExName);
    const functionArityStr = `${functionName}/${arity}`;

    Interpreter.maybeInitModuleProxy(moduleExName, moduleJsName, "erlang");
    Type.atom(functionName);

    const fun = (...args) => Interpreter.scheduler().callEntry(fun.entry, args);

    if (catches) {
      code.catches = true;
    }

    if (globalThis.Hologram.config.stacktraces) {
      const frame = {
        module: moduleExName,
        moduleIsAtom: true,
        function: functionName,
        arityOrArgs: arity,
        file: null,
        line: null,
        errorInfo: null,
        hidden: false,
        site: 0,
      };

      fun.entry = Interpreter.scheduler().tracedEntry(frame, code);
    } else {
      fun.entry = code;
    }

    const moduleProxy = globalThis[moduleJsName];

    if (isExported) {
      moduleProxy[functionArityStr] = fun;
      moduleProxy.__exports__.add(functionArityStr);
    }

    Interpreter.#updateCompiledWaitingVersion(
      moduleProxy,
      moduleExName,
      functionName,
      arity,
      fun,
      isExported,
    );

    return fun;
  }

  // Registers all the functions a module with a $handle_undefined_function/2 exports on the server, as
  // a JS array of "name/arity" strings. A bundle holds only the functions it reaches, so it's what
  // tells a function the module doesn't have, which the handler answers for, from one that just isn't
  // here (see defaultUndefinedFunctionCall()). The module is atom text. The runtime's and a page's
  // script can both register the same module.
  static defineUndefinedFunctionHandler(moduleAtomText, exports) {
    const moduleJsName = Interpreter.moduleJsName(moduleAtomText);

    Interpreter.maybeInitModuleProxy(moduleAtomText, moduleJsName, "erlang");

    globalThis[moduleJsName].__serverExports__ = new Set(exports);
  }

  // Registers a port that waits: a JS function that takes terms and returns a promise of a term. The
  // module is given by its atom text, also an Elixir one. A process that calls the port waits for the
  // promise, while the other processes go on, and an error the promise is rejected with is thrown
  // where the process waits. In code that can't wait, and in a build without pausable execution, a
  // call raises before the port runs.
  //
  // What the port does before its first await runs as a part of the calling process. After it,
  // another process can be the running one, so the port has to read what it needs of its process, and
  // raise errors that need a stacktrace, before that.
  static defineWaitingPort(moduleExName, functionName, arity, port) {
    if (ERTS.scheduler === null) {
      // Without the scheduler all the code runs in the root process.
      return Interpreter.defineErlangFunction(
        moduleExName,
        functionName,
        arity,
        () =>
          Interpreter.raisePortCantWaitError(moduleExName, functionName, arity),
      );
    }

    return Interpreter.definePausableFunction(
      moduleExName,
      functionName,
      arity,
      ERTS.scheduler.portEntry(moduleExName, functionName, arity, port),
    );
  }

  // Deps: [:maps.get/2]
  static dotOperator(left, right) {
    // if left argument is a module, treat the operator as a remote function call
    if (Interpreter.#isDotOperatorModule(left)) {
      const functionArityStr = `${Type.atomToString(right)}/0`;
      return Interpreter.#dotOperatorModuleProxy(left)[functionArityStr]();
    }

    // otherwise treat the operator as map key access
    return Erlang_Maps["get/2"](right, left);
  }

  // Runs JavaScript code given as a string, with the given context, Type and Interpreter in scope. The code
  // is compiled through a script element rather than eval() or new Function(), so it runs under a
  // Content Security Policy without 'unsafe-eval' (see ScriptEvaluator).
  static evaluateJavaScriptCode(code, context) {
    const fun = ScriptEvaluator.compile(code);

    return fun(context, Type, Interpreter);
  }

  // Renders a boxed error the way the server renders an uncaught one: the
  // banner naming the exception and what it says about itself, then the stacktrace, which
  // the ported Exception.format_stacktrace/1 renders so the frames read as
  // they do on the server, but with no limit on their number. Both trace
  // shapes an error can carry render the same. A frameless error is its banner alone, as Exception.format/3 leaves
  // the section off for an empty stacktrace.
  // Deps: [Exception.format_stacktrace/1]
  static formatBoxedError(error) {
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const errorType = error.type;
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const errorText = error.text;
    const banner = `** (${errorType}) ${errorText}`;
    const boxedStacktrace = $.boxFullStacktrace(error);

    if (Type.isEmptyList(boxedStacktrace)) {
      return banner;
    }

    const stacktraceText = Bitstring.toText(
      Elixir_Exception["format_stacktrace/1"](boxedStacktrace),
    );

    return `${banner}\n${stacktraceText}`;
  }

  // Returns the registered clause heads of the given function, or null when it
  // has none.
  static functionClauseHeads(moduleExName, functionName, arity) {
    return (
      functionClauseHeads[moduleExName]?.[`${functionName}/${arity}`] ?? null
    );
  }

  // Renders the exception struct's module the way the server renders it in
  // an error banner: inspect(exception.__struct__).
  static getErrorType(jsError) {
    const structModule = Type.mapGet(jsError.struct, Type.atom("__struct__"));

    return Interpreter.inspect(structModule);
  }

  // Returns the value of the field (a JS string) in the native record, as a get_record_field
  // instruction reads it. A null name accepts any record (an anonymous read). A null module checks
  // only the name (a local read). A given module also checks the module and that the record is
  // exported (an external read). On failure it raises {badrecord, Record} or
  // {badfield, {{M, N}, F}} when raise is true, else returns undefined.
  // Deps: [:erlang.error/1]
  static getNativeRecordField(record, module, name, fieldName, raise) {
    if (
      !Type.isNativeRecord(record) ||
      (name !== null &&
        Type.atomToString(Type.nativeRecordName(record)) !== name) ||
      (module !== null &&
        (Type.atomToString(Type.nativeRecordModule(record)) !== module ||
          !Type.nativeRecordIsExported(record)))
    ) {
      if (!raise) return undefined;

      Erlang["error/1"](Type.tuple([Type.atom("badrecord"), record]));
    }

    const value = Type.nativeRecordGet(record, fieldName);

    if (value === undefined && raise) {
      Interpreter.#raiseNativeRecordFieldError(
        "badfield",
        Type.nativeRecordModule(record),
        Type.nativeRecordName(record),
        fieldName,
      );
    }

    return value;
  }

  // See type ordering spec: https://hexdocs.pm/elixir/main/Kernel.html#module-term-ordering
  static getStructuralComparisonTypeOrder(term) {
    switch (Type.typeOf(term)) {
      case "anonymous_function":
        return 4;

      case "atom":
        return 2;

      case "bitstring":
        return 11;

      case "float":
      case "integer":
        return 1;

      case "list":
        return 10;

      case "map":
        return 9;

      case "native_record":
        return 8;

      case "pid":
        return 6;

      case "port":
        return 5;

      case "reference":
        return 3;

      case "tuple":
        return 7;
    }
  }

  // Whether the term is a list of more args than the limit. An improper list's tail counts as one.
  // It's O(1), since a list knows its length.
  static hasTooManyArgs(args, limit) {
    return Type.isList(args) && Type.listLength(args) > limit;
  }

  // Returns the JS text Kernel.inspect/2 gives for the term, see Inspector.
  static inspect(term, opts = Type.keywordList()) {
    return Inspector.inspect(term, opts);
  }

  // Renders an atom's name in one of the three formats it takes in source: as a
  // literal (:foo), as a key (foo:) or as the name of a remote call (foo).
  // A name that is a plain ASCII identifier renders as it stands, which is what
  // most atoms are - a map key, a struct field, a function name. Every other
  // name is rendered by the port of Macro.inspect_atom/3, which decides what
  // needs quoting the way the server does.
  // The fast path is verified against the server for every 1-to-3-character
  // name, the words Elixir gives meaning to, and the identifiers real
  // applications use: scripts/inspect_atom/verify_fast_path.exs.
  // Deps: [Macro.inspect_atom/3]
  static inspectAtomAs(sourceFormat, name) {
    if (ATOM_IDENTIFIER_REGEX.test(name)) {
      return ATOM_FAST_PATHS[sourceFormat](name);
    }

    return Bitstring.toText(
      Elixir_Macro["inspect_atom/3"](
        Type.atom(sourceFormat),
        Type.atom(name),
        Type.list(),
      ),
    );
  }

  // Returns whether the left term is greater than or equal to the right one in term order. A small
  // integer is a JS number and every other term isn't.
  static isAtLeast(left, right) {
    return typeof left === "number" && typeof right === "number"
      ? left >= right
      : Interpreter.compareTerms(left, right) !== -1;
  }

  static isEqual(left, right) {
    if (Type.isNumber(left)) {
      return (
        Type.isNumber(right) &&
        Type.numberValue(left) == Type.numberValue(right)
      );
    }

    return left === right || areEqual(left, right, $._isEqualStep);
  }

  // Returns whether the left term is less than the right one in term order. A small integer is a JS
  // number and every other term isn't.
  static isLess(left, right) {
    return typeof left === "number" && typeof right === "number"
      ? left < right
      : Interpreter.compareTerms(left, right) === -1;
  }

  static isMatched(left, right, context) {
    return Interpreter.matchOperator(right, left, context) !== false;
  }

  // Whether fun is a compiled fun that can be called with the args (a term), but whose code the page
  // doesn't hold (see canCallFun()).
  static isMissingLambda(fun, args) {
    return (
      Type.isProperList(args) &&
      Interpreter.canCallFun(fun, Type.listToArray(args)) &&
      fun.lambda === Interpreter.PENDING_LAMBDA
    );
  }

  // Returns whether the term is a native record that code in the given module (atom text, or null
  // for code outside the record's module) may access: an exported record, or one defined in that
  // module.
  static isNativeRecordAccessible(term, module) {
    return (
      Type.isNativeRecord(term) &&
      (Type.nativeRecordIsExported(term) ||
        (module !== null &&
          Type.atomToString(Type.nativeRecordModule(term)) === module))
    );
  }

  // Returns whether the term is a native record with the given module and name (atom texts).
  static isNativeRecordOf(term, module, name) {
    return (
      Type.isNativeRecord(term) &&
      Type.atomToString(Type.nativeRecordModule(term)) === module &&
      Type.atomToString(Type.nativeRecordName(term)) === name
    );
  }

  // Whether a thrown value is the exit signal that ends the running process, which a port that
  // catches everything has to let through. The code of a port can't name the ProcessExit class.
  static isProcessExit(error) {
    return ProcessExit.is(error);
  }

  static isStrictlyEqual(left, right) {
    return left === right || areEqual(left, right, $._isStrictlyEqualStep);
  }

  // Whether the module of the proxy doesn't export the function with the "name/arity" on the client. A
  // proxy without a list of exports counts as exporting everything.
  static isUnexported(moduleProxy, functionArityStr) {
    return (
      moduleProxy.__exports__ !== undefined &&
      !moduleProxy.__exports__.has(functionArityStr)
    );
  }

  // Based on: Keyword.delete_key/2
  // Returns the keywords without the pairs with the key. The caller is the one that
  // raiseFunctionClauseError() takes.
  static keywordDeleteKey(keywords, key, caller) {
    const result = [];
    let rest = keywords;

    while (!Type.isEmptyList(rest)) {
      const item = Type.isList(rest) ? Type.listHead(rest) : null;

      if (item === null || !Type.isTupleOfSize(item, 2)) {
        Interpreter.raiseFunctionClauseError(
          "Keyword",
          "delete_key",
          2,
          [rest, key],
          caller,
        );
      }

      if (Type.tupleGet(item, 0) !== key) result.push(item);

      rest = Type.listTail(rest);
    }

    return Type.list(result);
  }

  // Keyword.get/3 with its errors, which accessKeywordListElement() doesn't raise. The key is boxed,
  // and so is the default value, except for a null that tells a missing key from a nil value.
  // Deps: [:lists.keyfind/3]
  static keywordGet(keywords, key, defaultValue) {
    if (!Type.isList(keywords) || !Type.isAtom(key)) {
      Interpreter.raiseFunctionClauseError("Keyword", "get", 3, [
        keywords,
        key,
        defaultValue,
      ]);
    }

    const pair = Erlang_Lists["keyfind/3"](key, Type.integer(1), keywords);

    if (!Type.isTuple(pair)) return defaultValue;
    if (Type.tupleSize(pair) !== 2) Interpreter.raiseCaseClauseError(pair);

    return Type.tupleGet(pair, 1);
  }

  // A set of the literal terms the given function returns. The function runs
  // once, on the set's first lookup.
  static literalSet(build) {
    return new LiteralSet(build);
  }

  // The names of the modules whose proxies are globals, so the ones that have current code.
  static loadedModuleNames() {
    return (
      Object.keys(globalThis)
        // Reading some of the browser's own globals logs a warning.
        .filter((jsName) => /^(Elixir|Erlang)([_$]|$)/.test(jsName))
        .map((jsName) => globalThis[jsName]?.__exModule__)
        .filter((module) => module !== undefined)
        .map((module) => Type.atomToString(module))
    );
  }

  // context.vars.__matched__ keeps track of already pattern matched variables,
  // which enables to fail pattern matching if the variables with the same name
  // are being pattern matched to different values
  // and to update the var values after pattern matching is finished.
  //
  // Returns the right term, or false when it doesn't match.
  //
  // right param is before left param, because we need the right arg evaluated before left arg.
  static matchOperator(right, left, context) {
    if (!context.vars.__matched__) {
      context.vars.__matched__ = {};
    }

    if (Type.isMatchPattern(left)) {
      // The term has to hold against both sides, so a side that doesn't hold
      // fails the whole match.
      const result = Interpreter.matchOperator(right, left.right, context);

      if (result === false) {
        return false;
      }

      return Interpreter.matchOperator(right, left.left, context);
    }

    if (Type.isMatchPlaceholder(left)) {
      return right;
    }

    if (Type.isVariablePattern(left)) {
      return Interpreter.#matchVariablePattern(right, left, context);
    }

    if (Type.isConsPattern(left)) {
      return Interpreter.#matchConsPattern(right, left, context);
    }

    if (Type.isBitstringPattern(left)) {
      return Interpreter.#matchBitstringPattern(right, left, context);
    }

    if (Type.typeOf(left) !== Type.typeOf(right)) {
      return false;
    }

    if (Type.isList(left) || Type.isTuple(left)) {
      return Interpreter.#matchListOrTuple(right, left, context);
    }

    if (Type.isMap(left)) {
      return Interpreter.#matchMap(right, left, context);
    }

    if (!Interpreter.isStrictlyEqual(left, right)) {
      return false;
    }

    return right;
  }

  static maybeInitModuleProxy(
    moduleExName,
    moduleJsName,
    moduleType = "elixir",
  ) {
    if (!globalThis[moduleJsName]) {
      const moduleProxy = Object.create(Interpreter.#moduleProxyPrototype);

      globalThis[moduleJsName] = moduleProxy;

      moduleProxy.__exModule__ =
        moduleType === "erlang"
          ? Type.atom(moduleExName)
          : Type.alias(moduleExName);

      moduleProxy.__exports__ = new Set();
      moduleProxy.__jsBindings__ = new Map();
      moduleProxy.__jsName__ = moduleJsName;
    }
  }

  // Returns the proxy a call to a module the client doesn't have reads its functions from, so the
  // call raises undef with its args, as on the BEAM, or runs the process's error handler (see
  // undefinedFunctionCall()). The proxy never becomes the module's global,
  // so the module stays absent to moduleProxy() and everything that asks it, which gives the
  // "module is not available" message, and a script that defines the module later still gets a
  // real proxy from maybeInitModuleProxy().
  static missingModule(moduleAtomText) {
    let moduleProxy = Interpreter.#missingModules.get(moduleAtomText);

    if (!moduleProxy) {
      moduleProxy = Object.create(Interpreter.#moduleProxyPrototype);
      moduleProxy.__exModule__ = Type.atom(moduleAtomText);

      Interpreter.#missingModules.set(moduleAtomText, moduleProxy);
    }

    return moduleProxy;
  }

  static moduleExName(alias) {
    return Type.atomToString(alias).slice(7);
  }

  // Returns the info defineModuleInfo() registered for the given module (atom text), as an object of
  // terms by the item's name, or undefined when there is none.
  static moduleInfo(module) {
    return moduleInfos.get(module)?.();
  }

  // Based on: Hologram.Compiler.JsCode.encode_as_class_name/1
  // Gives every module a distinct name that is a valid JS identifier, the same one the server
  // computes.
  static moduleJsName(alias) {
    const name = Type.isAtom(alias) ? Type.atomToString(alias) : alias;

    if (name === "erlang") {
      return "Erlang";
    }

    if (name.startsWith("Elixir.")) {
      const rest = name.slice(7);

      if (/^[A-Z][A-Za-z0-9]*(\.[A-Z][A-Za-z0-9]*)*$/.test(rest)) {
        return "Elixir_" + rest.replaceAll(".", "_");
      }

      return "Elixir$" + Interpreter.#escapeModuleName(rest);
    }

    if (/^[a-z][a-z0-9]*(_[a-z0-9]+)*$/.test(name)) {
      const segments = name
        .split("_")
        .map((segment) => segment[0].toUpperCase() + segment.slice(1));

      return "Erlang_" + segments.join("_");
    }

    return "Erlang$" + Interpreter.#escapeModuleName(name);
  }

  static moduleProxy(alias) {
    return globalThis[Interpreter.moduleJsName(alias)];
  }

  // Returns the function callNamedFunction() would call, or asyncCallNamedFunction() when waiting is
  // true, raising as they do when there is none. The name is a string and the args are a JS array.
  static namedFunction(
    module,
    functionNameStr,
    args,
    context,
    waiting = false,
  ) {
    const moduleProxy = Interpreter.moduleProxy(module);
    const arity = args.length;
    const functionArityStr = `${functionNameStr}/${arity}`;

    // A context with no module, like a function capture's, is no module's own code, so no private
    // function is local to it.
    if (
      moduleProxy === undefined ||
      (Interpreter.isUnexported(moduleProxy, functionArityStr) &&
        (context.module === null ||
          !Interpreter.isEqual(module, context.module)))
    ) {
      if (
        Interpreter.undefinedFunctionCall(module, functionNameStr, args) ===
        null
      ) {
        Interpreter.#raiseUnansweredCallError(module, functionNameStr, args);
      }

      // The module proxy can hold a private function, so the function isn't read from it.
      return Interpreter.#missingFunction(module, functionNameStr, arity);
    }

    return waiting
      ? Interpreter.waitingFunction(moduleProxy, functionNameStr, arity)
      : moduleProxy[functionArityStr];
  }

  // Returns the entry defineNativeRecord() registered for the given module and record name (atom
  // texts), or undefined when there is none.
  static nativeRecordEntry(module, name) {
    return nativeRecords.get(module)?.get(name);
  }

  // Turns an :error reason into its exception struct, mirroring Elixir's
  // Exception.normalize/3: a struct passes through unchanged, while a bare
  // term (e.g. :badarg) becomes an ArgumentError/ErlangError/... struct. The
  // boxed stacktrace feeds error_info-based message derivation, which reads
  // the raising frame's args and error_info. An exception struct is given back
  // without a call to Exception.normalize/3, which may not be there. That's only
  // when __exception__ is true, as Elixir below 1.20 wraps any other struct in an
  // ErlangError. The hint is the error's own (see HologramBoxedError's hint).
  // Deps: [Exception.normalize/3]
  static normalizeError(reason, stacktrace = Type.list(), hint = null) {
    if (
      Type.isException(reason) &&
      Type.isTrue(Type.mapGet(reason, Type.atom("__exception__")))
    ) {
      return reason;
    }

    const struct = Elixir_Exception["normalize/3"](
      Type.atom("error"),
      reason,
      stacktrace,
    );

    return Interpreter.#addUndefinedFunctionHint(
      reason,
      struct,
      stacktrace,
      hint,
    );
  }

  static raiseArgumentError(message) {
    Interpreter.raiseError("ArgumentError", message);
  }

  // The next three raise the BEAM's raw reasons, which catch clauses match, and which normalize
  // to BadArityError, BadFunctionError and BadMapError for rescue. args is a JS array of terms.
  static raiseBadArityError(fun, args) {
    Interpreter.#raiseFromRunningFunction([
      "badarity",
      Type.tuple([fun, Type.list(args)]),
    ]);
  }

  static raiseBadFunctionError(term) {
    Interpreter.#raiseFromRunningFunction(["badfun", term]);
  }

  // Raises the reason attributed the way OTP BIFs report it: the raising
  // frame carries the given identity, the boxed args, and an error_info
  // entry naming the format module. The identity is supplied statically at
  // the raise site, so the frame is present in every environment. It stands
  // in place of the port function's own dispatch frame - the BEAM shows the
  // BIF frame, not both - which also lets it carry a different identity
  // (e.g. :ets._select_batch_ordered/3 reporting as :ets.reverse/3).
  // To keep raise sites small, the reason is given unboxed and args is a
  // plain array of boxed terms. A non-null cause is an unboxed atom or a
  // boxed term planted as the error_info map's cause entry, refining the
  // formatter's diagnosis the way OTP raise sites do (e.g. :os.set_signal/2
  // planting :badopt).
  // The format module defaults to the one the raising module's OTP
  // application defines, so a raise site states it only to depart from that.
  // A null format module omits the error_info entry entirely, for raising
  // identities whose format module isn't carried by the client runtime.
  // The caller is the one of #raiseInPlaceOfOwnFrame().
  static raiseBifError(
    reason,
    module,
    functionName,
    args,
    formatModule = BIF_FORMAT_MODULES[module] ?? "erl_stdlib_errors",
    cause = null,
    caller = null,
  ) {
    let errorInfo = null;

    if (formatModule !== null) {
      const errorInfoData = [[Type.atom("module"), Type.atom(formatModule)]];

      if (cause !== null) {
        errorInfoData.push([
          Type.atom("cause"),
          typeof cause === "string" ? Type.atom(cause) : cause,
        ]);
      }

      errorInfo = Type.map(errorInfoData);
    }

    const raisingFrame = {
      module,
      function: functionName,
      arityOrArgs: Type.list(args),
      file: null,
      line: null,
      errorInfo,
    };

    const error = HologramBoxedError.underived(
      Interpreter.#boxErrorReason(reason),
    );

    Interpreter.#raiseInPlaceOfOwnFrame(error, raisingFrame, caller);
  }

  // Raises the error, badarg unless the reason says otherwise (system_limit for a size
  // too large), attributed the way the BEAM reports a failed bitstring
  // construction: no frame of its own is added, since the construction runs
  // inline in the enclosing function's body - instead that function's frame
  // gains an error_info entry naming :erl_erts_errors.format_bs_fail/2 and
  // carrying the {segment, type, error, value} cause tuple the formatter
  // diagnoses. When frame tracking is disabled the error_info stands on a
  // frame of its own, so the message still derives. The reason is badarg
  // unless given, which only a too large size does, with system_limit.
  static raiseBitstringConstructionError(
    index,
    segmentType,
    errorTag,
    value,
    reason = "badarg",
  ) {
    const errorInfo = Type.map([
      [
        Type.atom("cause"),
        Type.tuple([
          Type.integer(index),
          Type.atom(segmentType),
          Type.atom(errorTag),
          value,
        ]),
      ],
      [Type.atom("function"), Type.atom("format_bs_fail")],
      [Type.atom("module"), Type.atom("erl_erts_errors")],
    ]);

    const error = HologramBoxedError.underived(Type.atom(reason));
    const [enclosingFrame, ...outerFrames] = error.stacktrace;

    // The captured frames are shared with the live call stack, so the
    // decoration goes onto a copy - decorating in place would leak the
    // error_info into every later trace taken through that frame.
    const raisingFrame = enclosingFrame
      ? {...enclosingFrame, errorInfo}
      : {
          module: null,
          function: null,
          arityOrArgs: 0,
          file: null,
          line: null,
          errorInfo,
        };

    error.stacktrace = [raisingFrame, ...outerFrames];
    error.rederive();

    throw error;
  }

  // The raiseCantWaitError() for the promise a callback returned to code that can't wait, see
  // callAnonymousFunctionSync().
  static raiseCallbackCantWaitError(promise, fun, caller, mark) {
    const reason =
      caller === null
        ? "it was called from code that can't wait for it"
        : `it was called from ${caller}, which can't wait for it`;

    Interpreter.raiseCantWaitError(
      promise,
      Interpreter.#describeCallback(fun),
      reason,
      mark,
    );
  }

  // Raises in place of carrying on a promise, which is what code that can't wait gets from a
  // function that awaits a task. The waiter names that function, as the sentence's subject, and
  // the reason says why the code at hand can't wait. The mark is the ActionLock.mark() taken right
  // before the function was called.
  static raiseCantWaitError(promise, waiter, reason, mark) {
    // Nothing awaits the promise from here on, so its rejection would be reported as unhandled.
    promise.catch(() => {});

    // The function given up on may have stopped at Task.await/1 on the way here. The action that
    // called it keeps the lock and its batch, and the function never resumes (see ActionLock).
    ActionLock.abandonSuspensions(mark);

    Interpreter.raiseMisuseError(
      `${waiter} awaits a task with Task.await/1, but ${reason}. ` +
        "Code can't wait in a template, init/2, a derived field, a callback JavaScript calls " +
        "or a function called in a way the compiler can't follow, like apply/3 or a function " +
        "capture passed around. Await the task in an action instead, or use a for comprehension " +
        "in place of the callback.",
    );
  }

  // Raises where code that waits runs but can't wait, like in a template. The action is what it can't do
  // there. Unlike raiseCantWaitError(), it's raised where the wait is, so there's no promise to give up.
  // Names the place when it's known, see withNoWaitPlace().
  static raiseCantWaitHereError(action) {
    const place = Interpreter.currentNoWaitPlace();

    const problem =
      place === null
        ? "here, because it was called from code that can't wait"
        : `in ${place}, because code there can't wait`;

    Interpreter.raiseMisuseError(
      `can't ${action} ${problem}. Do it in an action instead, outside any callback passed to ` +
        "JavaScript or to a function that can't wait, like DB.transaction/2.",
    );
  }

  // Raises for a call of a port that waits (see defineWaitingPort()) in code that can't wait. It names
  // the port, since in a build without client stacktraces nothing else tells which call it was.
  static raisePortCantWaitError(moduleExName, functionName, arity) {
    const module = Interpreter.inspect(Type.atom(moduleExName));
    const name = Interpreter.inspectAtomAs("remote_call", functionName);

    Interpreter.raiseCantWaitHereError(`wait for ${module}.${name}/${arity}`);
  }

  // This and raiseMatchError() raise the BEAM's raw reasons, which catch clauses match, and which
  // normalize to CaseClauseError and MatchError for rescue.
  // Deps: [:erlang.error/1]
  static raiseCaseClauseError(term) {
    Erlang["error/1"](Type.tuple([Type.atom("case_clause"), term]));
  }

  // Deps: [:erlang.error/1]
  static raiseError(aliasStr, message) {
    const errorStruct = Type.errorStruct(aliasStr, message);
    Erlang["error/1"](errorStruct);
  }

  // Raises a throw or an exit. When it comes from throw/1 or exit/1, whose name
  // is also the kind, the trace starts at their caller, since the BEAM shows no
  // frame of theirs.
  static raiseFromCaller(kind, value) {
    const error = new HologramBoxedError(value, Type.atom(kind));
    const frames = error.stacktrace;

    let callerIndex = 0;

    while (
      callerIndex < frames.length &&
      frames[callerIndex].module === "erlang" &&
      frames[callerIndex].function === kind
    ) {
      ++callerIndex;
    }

    if (callerIndex > 0) {
      error.stacktrace = frames.slice(callerIndex);
      error.rederive();
    }

    throw error;
  }

  // Raises the reason attributed to the caller: the port function's own
  // dispatch frame is dropped from the trace, mirroring the BIFs that the
  // BEAM reports without a frame of their own (e.g. maps:get/3).
  // The reason is given unboxed, as in raiseBifError.
  static raiseFramelessError(reason) {
    const error = HologramBoxedError.underived(
      Interpreter.#boxErrorReason(reason),
    );

    error.stacktrace = error.stacktrace.slice(1);
    error.rederive();

    throw error;
  }

  // Raises the error of a call of fun with the args (a JS array of terms) that canCallFun()
  // rejects: badarity for a fun of another arity, else badfun, as fun isn't a fun or comes from
  // another version of its module.
  static raiseFunCallError(fun, argsArray) {
    if (Type.isAnonymousFunction(fun) && argsArray.length !== fun.arity) {
      Interpreter.raiseBadArityError(fun, argsArray);
    } else {
      Interpreter.raiseBadFunctionError(fun);
    }
  }

  // Raises function_clause from a function compiled from BEAM bytecode, as the
  // BEAM does: the raw reason is the atom and the raising frame carries the
  // args with the file and line of the function head. That frame stands in
  // place of the function's own, which its wrapper pushed (with stacktraces off
  // there is no frame, and the trace holds only the raising one). The module is
  // the atom text the wrapper registers, like "lists" or "Elixir.Foo". The file
  // and line are left out when they aren't known or client stacktraces are off.
  static raiseFunctionClause(
    module,
    functionName,
    args,
    file = null,
    line = null,
  ) {
    const error = HologramBoxedError.underived(Type.atom("function_clause"));

    const raisingFrame = {
      module,
      moduleIsAtom: true,
      function: functionName,
      arityOrArgs: Type.list(args),
      file,
      line,
      errorInfo: null,
    };

    Interpreter.#raiseInPlaceOfOwnFrame(error, raisingFrame);
  }

  // Raises function_clause from a ported or compiled function, as the BEAM
  // does: the raw reason is the atom, which catch clauses match and which
  // normalizes to a FunctionClauseError with nil args for rescue. The raising
  // frame carries the given identity with the args (the BEAM puts the failed
  // call's args in the raising frame), or the bare arity when the server-side
  // args are not representable on the client. It stands in place of the port
  // function's own dispatch frame, which also lets it carry a different
  // identity (e.g. :lists.sort/1 reporting :lists.split_1/5). A capitalized module
  // names an Elixir module and becomes an alias, like in CallStack.boxFrame().
  // The error report gets the args and the attempted clauses back from
  // FunctionClauseError.blame/2, which reads the args from the raising frame
  // and the clause heads registered under its identity. The caller is the one
  // of #raiseInPlaceOfOwnFrame().
  static raiseFunctionClauseError(
    module,
    functionName,
    arity,
    args = null,
    caller = null,
  ) {
    const error = HologramBoxedError.underived(Type.atom("function_clause"));
    const ownFrame = error.stacktrace[0];

    // A raise from the function's own dispatch keeps its file and line - the
    // BEAM reports those for an Elixir-implemented function, and only the args
    // take the arity's place. A port reporting another identity has neither.
    const keepsLocation =
      ownFrame?.module === module && ownFrame?.function === functionName;

    const raisingFrame = {
      module,
      function: functionName,
      arityOrArgs: args === null ? arity : Type.list(args),
      file: keepsLocation ? ownFrame.file : null,
      line: keepsLocation ? ownFrame.line : null,
      errorInfo: null,
    };

    Interpreter.#raiseInPlaceOfOwnFrame(error, raisingFrame, caller);
  }

  // Raises a raw reason, see raiseCaseClauseError().
  // Deps: [:erlang.error/1]
  static raiseMatchError(term) {
    Erlang["error/1"](Type.tuple([Type.atom("badmatch"), term]));
  }

  // Raises UndefinedFunctionError with the message, for a function whose absence needs explaining.
  // Deps: [:erlang.error/1]
  static raiseMissingFunctionError(module, functionName, arity, message) {
    const struct = Type.struct("UndefinedFunctionError", [
      [Type.atom("__exception__"), Type.boolean(true)],
      [Type.atom("arity"), Type.integer(arity)],
      [Type.atom("function"), Type.atom(functionName)],
      [Type.atom("message"), Type.bitstring(message)],
      [Type.atom("module"), module],
      [Type.atom("reason"), Type.atom("function not exported")],
    ]);

    Erlang["error/1"](struct);
  }

  static raiseMisuseError(message) {
    Interpreter.raiseError("Hologram.MisuseError", message);
  }

  // Throws the error of a function the client doesn't have yet. A port that has only some
  // cases of its function gives the case it lacks, like "the :priority flag", as unportedCase.
  static raiseNotYetPortedError(
    moduleExName,
    functionName,
    arity,
    unportedCase = null,
  ) {
    // Without the default inspect_fun, which may be what called the function: it would be called again
    // for the name, without an end.
    const module = Inspector.inspectAtom(Type.atom(moduleExName));
    const forCase = unportedCase === null ? "" : ` for ${unportedCase}`;

    const message =
      `Function ${module}.${functionName}/${arity} is not yet ported${forCase}.\n` +
      `  * Check implementation status: https://hologram.page/reference/client-runtime\n` +
      `  * If the function is not marked 'in progress' and is critical for your project, you may request it here: https://github.com/bartblast/hologram/issues`;

    throw new HologramInterpreterError(message, {isUnported: true});
  }

  // For compiled receive: called when no message matches and the process would have to wait for one
  // (the wait instruction, and wait_timeout when there is time left to wait). A pausable function makes
  // its process wait instead of running a wait, so only plain code and waiting copies call it for one.
  // TODO: in #2996, remove this with the waiting copies.
  static raiseReceiveWouldWait() {
    // The next receive has to start at the first message.
    Interpreter.receiveReset();

    throw new HologramInterpreterError(
      "receive has no matching message and would have to wait, which compiled code can't do yet",
    );
  }

  // Raises in place of a call to a function that runs only on the server, which
  // no bundle defines (see Hologram.Compiler.CallGraph.server_only_mfas/1). The
  // caller is the Module.function/arity text of the function making the call,
  // named in the message because client stacktraces may be off.
  static raiseServerOnlyCallError(module, functionName, args, caller) {
    const arity = args.length;
    const callee = `${Interpreter.inspect(module)}.${functionName}/${arity}`;
    const message = `${caller} calls ${callee}, which runs only on the server, so the browser can't run it. Call it from a command or a job instead, and send the client what it needs through an action.`;

    Interpreter.raiseMissingFunctionError(module, functionName, arity, message);
  }

  // Raises undef, the BEAM's reason for a call to a function that isn't there, which catch clauses
  // match and which normalizes to UndefinedFunctionError for rescue. args is a JS array of terms.
  // The missing function never ran, so its frame, carrying the args as on the BEAM, goes in front
  // of its caller's, and a caller that tail-called it stays hidden. The struct's message/1 works
  // out why the call failed by asking whether the module exports module_info/0, which a module the
  // client has does, while one it doesn't have gives "is not available" (see
  // :erlang.function_exported/3). erlang:get_module_info/1,2 raise it for the module_info/0,1 of a
  // module whose info isn't in a loaded bundle. The hint a missing reflection, struct or module_info
  // function gets is added when the struct is derived (see #addUndefinedFunctionHint()). The one given
  // here, a JS string, takes its place.
  static raiseUndefinedFunctionError(module, functionName, args, hint = null) {
    const error = HologramBoxedError.underived(Type.atom("undef"));

    const raisingFrame = {
      module: Type.atomToString(module),
      moduleIsAtom: true,
      function: functionName,
      arityOrArgs: Type.list(args),
      file: null,
      line: null,
      errorInfo: null,
      hint,
    };

    error.stacktrace = [raisingFrame, ...error.stacktrace];

    // The UndefinedFunctionError the reason normalizes to is built from the
    // raising frame, so it's derived only now that the stacktrace has it.
    error.rederive();

    throw error;
  }

  // For compiled receive: ties the marker that receiveMarkerReserve() gave to the reference made after
  // it (the recv_marker_bind instruction).
  //
  // Unlike the other receive functions, the marker ones do nothing in a build without the scheduler,
  // since a function can make a reference there and return without reaching its receive.
  static receiveMarkerBind(marker, ref) {
    ERTS.scheduler?.bindMarker(marker, ref);
  }

  // For compiled receive: drops the marker of the reference (the recv_marker_clear instruction).
  static receiveMarkerClear(ref) {
    ERTS.scheduler?.clearMarker(ref);
  }

  // For compiled receive: marks the end of the mailbox before a reference is made (the
  // recv_marker_reserve instruction). Returns the marker, or null when there's nothing to skip.
  static receiveMarkerReserve() {
    return ERTS.scheduler?.reserveMarker() ?? null;
  }

  // For compiled receive: makes the receive skip the messages older than the reference (the
  // recv_marker_use instruction).
  static receiveMarkerUse(ref) {
    ERTS.scheduler?.useMarker(ref);
  }

  // For compiled receive: moves on to the next message (the loop_rec_end instruction).
  static receiveNext() {
    Interpreter.scheduler().nextMessage();
  }

  // For compiled receive: the message to match next, or undefined when there are no more messages
  // (the loop_rec instruction).
  static receivePeek() {
    return Interpreter.scheduler().peekMessage();
  }

  // For compiled receive: takes the message that matched out of the mailbox (the remove_message
  // instruction). The next receive starts at the first message.
  static receiveRemove() {
    Interpreter.scheduler().removeMessage();
  }

  // For compiled receive: makes the next receive start at the first message (the timeout
  // instruction).
  static receiveReset() {
    Interpreter.scheduler().resetReceive();
  }

  // For compiled receive: the timeout term of an after clause as a JS number of milliseconds, or
  // Infinity for the atom infinity. Raises timeout_value for any other term, and makes the next
  // receive start at the first message then.
  static receiveTimeout(term) {
    if (Type.isInteger(term) && term >= 0 && term <= MAX_RECEIVE_TIMEOUT) {
      return Number(term);
    }

    if (Type.isAtom(term) && Type.atomToString(term) === "infinity") {
      return Infinity;
    }

    Interpreter.receiveReset();

    throw new HologramBoxedError(Type.atom("timeout_value"));
  }

  // For compiled receive: called when no message matches and the receive has a timeout (the
  // wait_timeout instruction). With timeout 0 it returns, and the code after it, which starts with
  // the timeout instruction, runs the after clause. A pausable function makes its process wait
  // instead, so only plain code and waiting copies call it.
  // TODO: in #2996, remove this with the waiting copies.
  static receiveWaitTimeout(term) {
    if (Interpreter.receiveTimeout(term) !== 0) {
      Interpreter.raiseReceiveWouldWait();
    }
  }

  // With keepsExisting, an alias that is already bound stays as it is: a script loaded later has its
  // own copy of the JavaScript module, without the state of the one in use.
  static registerJsBindings(bindingsMap, keepsExisting = false) {
    for (const [moduleExName, bindings] of Object.entries(bindingsMap)) {
      const moduleJsName = Interpreter.moduleJsName("Elixir." + moduleExName);
      Interpreter.maybeInitModuleProxy(moduleExName, moduleJsName);

      const jsBindings = globalThis[moduleJsName].__jsBindings__;

      for (const [alias, value] of Object.entries(bindings)) {
        if (!keepsExisting || !jsBindings.has(alias)) {
          jsBindings.set(alias, value);
        }
      }
    }
  }

  // Returns the text to show for the exception's message, always a JS string. The
  // message is derived through the transpiled Exception.message/1 - the same code
  // the server runs - so exceptions with derived messages (message/1 callbacks)
  // produce identical text on both sides. Only a message that isn't valid UTF-8
  // differs: it has U+FFFD for each invalid sequence, which the server keeps.
  // Deps: [Exception.message/1]
  static resolveErrorMessage(struct) {
    return Bitstring.toDisplayText(Elixir_Exception["message/1"](struct));
  }

  // Sets the lambda and the name of a compiled fun made before its code was known, like a restored
  // or decoded one, once the page holds its code: the lambda registered for its module, index and
  // version (see compiledLambda()) that takes the fun's args and env values. Returns the entry
  // found, or null when the fun is left as it is, like any fun that isn't pending.
  static resolveCompiledFun(fun) {
    if (fun.lambda !== Interpreter.PENDING_LAMBDA) {
      return null;
    }

    const entry = Interpreter.compiledLambda(
      Type.atomToString(fun.context.module),
      fun.index,
      fun.oldUniq,
      fun.newUniq,
    );

    if (entry !== null && entry.totalArity === fun.arity + fun.env.length) {
      fun.lambda = entry.lambda;
      fun.name = entry.name;

      return entry;
    }

    return null;
  }

  // Returns the scheduler's class (see erts/scheduler.mjs), or throws in a build that doesn't ship
  // it.
  static scheduler() {
    if (ERTS.scheduler === null) {
      throw new HologramInterpreterError(
        "client processes need pausable execution, which is off",
      );
    }

    return ERTS.scheduler;
  }

  // Records where execution has reached on the current frame, so the frame
  // reports the line of the call being made. The source file is recorded too,
  // since functions compiled from BEAM bytecode are registered without a file
  // and can have lines in other files (an included header). The site tells
  // apart the calls of the function on the same line. The file and line are
  // null for a call without a line, which the BEAM shows without a location.
  static setFrameLocation(file, line, site = 0) {
    const frame = CallStack.peek();

    if (frame) {
      frame.file = file;
      frame.line = line;
      frame.site = site;
    }
  }

  // Like setFrameLocation(), before a tail call that the BEAM makes without
  // keeping the caller's frame, so the frame is also hidden from traces until
  // the function returns. The location, site included, is written only when
  // given.
  static markTailCall(file, line, site = 0) {
    const frame = CallStack.peek();

    if (frame) {
      if (line !== undefined) {
        frame.file = file;
        frame.line = line;
        frame.site = site;
      }

      frame.hidden = true;
    }
  }

  // The JavaScript boolean of a boxed boolean, which is what a short-circuit
  // operator tests an operand by. Anything else is a badarg carrying the term,
  // attributed to the function the operator sits in - the operators have no
  // frame of their own.
  static toBoolean(term) {
    if (Type.isAtom(term)) {
      const atomStr = Type.atomToString(term);

      if (atomStr === "true") return true;
      if (atomStr === "false") return false;
    }

    Interpreter.#raiseFromRunningFunction(["badarg", term]);
  }

  // Returns a copy of the native record with the given fields set, as a put_record instruction with
  // a source updates it. fieldNames are JS strings and values terms, both in instruction order. The
  // copy keeps the record's definition. A non-record fails with {badrecord, Record}, a field the
  // definition lacks with {badfield, {{M, N}, F}}, the first such field in instruction order. On
  // failure it raises the error when raise is true, else returns undefined.
  // Deps: [:erlang.error/1]
  static updateNativeRecord(record, fieldNames, values, raise) {
    if (!Type.isNativeRecord(record)) {
      if (!raise) return undefined;

      Erlang["error/1"](Type.tuple([Type.atom("badrecord"), record]));
    }

    const definition = Type.nativeRecordDefinitionOf(record);
    const recordValues = [...Type.nativeRecordValues(record)];

    for (let i = 0; i < fieldNames.length; i++) {
      const index = Type.nativeRecordDefinitionFieldIndex(
        definition,
        fieldNames[i],
      );

      if (index === undefined) {
        if (!raise) return undefined;

        Interpreter.#raiseNativeRecordFieldError(
          "badfield",
          Type.nativeRecordModule(record),
          Type.nativeRecordName(record),
          fieldNames[i],
        );
      }

      recordValues[index] = values[i];
    }

    return Type.nativeRecord(definition, recordValues);
  }

  static updateVarsToMatchedValues(context) {
    Object.assign(context.vars, context.vars.__matched__);
    delete context.vars.__matched__;

    return context;
  }

  // Returns what answers for a call of a function that the client can't give, as [function, args] with
  // JS arrays of terms, or null when the call raises undef. The module can be one the client doesn't
  // have. When the current process has an error handler of its own, that's the handler's
  // undefined_function/3, also for a function that exists on the server but isn't on the page. As on
  // the BEAM, nothing else is asked then, even when the handler has no such function.
  static undefinedFunctionCall(module, functionName, args) {
    const errorHandler = Interpreter.#errorHandler();

    return errorHandler === null
      ? Interpreter.defaultUndefinedFunctionCall(module, functionName, args)
      : Interpreter.#errorHandlerCall(errorHandler, "undefined_function/3", [
          module,
          Type.atom(functionName),
          Type.list(args),
        ]);
  }

  // The undefinedFunctionCall() of a call of a compiled fun that canCallFun() accepted, but whose code
  // the page doesn't hold. Only an error handler of the process's own answers for it, with its
  // undefined_lambda/3.
  static undefinedLambdaCall(fun, args) {
    const errorHandler = Interpreter.#errorHandler();

    return errorHandler === null
      ? null
      : Interpreter.#errorHandlerCall(errorHandler, "undefined_lambda/3", [
          fun.context.module,
          fun,
          Type.list(args),
        ]);
  }

  // Returns the function waiting code calls for an Erlang function that may have a waiting copy:
  // the copy when the module has one, else the function itself, or the function that raises
  // UndefinedFunctionError when it's called for a missing one. It asks for an own key, since a
  // missed "in" would go on to the module proxy's prototype, which is slower.
  static waitingFunction(moduleProxy, functionName, arity) {
    const copyKey = `${functionName}@async/${arity}`;

    return Object.hasOwn(moduleProxy, copyKey)
      ? moduleProxy[copyKey]
      : moduleProxy[`${functionName}/${arity}`];
  }

  // Calls callable and returns its result. The error raised when code in it tries to wait and can't
  // names the place, like "the template of MyApp.HomePage" (see raiseCantWaitHereError()). The place is
  // given as a function that builds the text, so it costs nothing until then, or as null for code that
  // isn't in such a place. A nested call names the inner place.
  static withNoWaitPlace(place, callable) {
    const outerPlace = noWaitPlace;
    noWaitPlace = place;

    try {
      return callable();
    } finally {
      noWaitPlace = outerPlace;
    }
  }

  // With exact set, numbers compare in map key order: an integer precedes
  // any float, and -0.0 precedes 0.0. Otherwise integers and floats compare
  // by value, so 1 equals 1.0 and -0.0 equals 0.0.
  // It isn't a # method, as the comparer outside the class takes it.
  static _compareStep(term1, term2, depth, exact) {
    if (term1 === term2) return 0;

    const term1TypeOrder = Interpreter.getStructuralComparisonTypeOrder(term1);
    const term2TypeOrder = Interpreter.getStructuralComparisonTypeOrder(term2);

    if (term1TypeOrder !== term2TypeOrder) {
      return term1TypeOrder < term2TypeOrder ? -1 : 1;
    }

    if (comparer.mustDefer(depth)) return comparer.defer(term1, term2, exact);

    switch (Type.typeOf(term1)) {
      case "anonymous_function":
        return Interpreter.#compareFunctions(term1, term2, depth, exact);

      case "atom":
        return StringOrder.compare(
          Type.atomToString(term1),
          Type.atomToString(term2),
        );

      case "float":
      case "integer":
        return exact
          ? Interpreter.#compareNumbersExactly(term1, term2)
          : Interpreter.#compareNumberValues(
              Type.numberValue(term1),
              Type.numberValue(term2),
            );

      case "bitstring":
        return Bitstring.compare(term1, term2);

      case "list":
        return Interpreter.#compareLists(term1, term2, depth, exact);

      case "map":
        return Interpreter.#compareMaps(term1, term2, depth, exact);

      case "native_record":
        return Interpreter.#compareNativeRecords(term1, term2, depth, exact);

      case "pid":
        return Interpreter.#comparePids(term1, term2);

      case "port":
        return Interpreter.#comparePorts(term1, term2);

      case "reference":
        return Interpreter.#compareReferences(term1, term2);

      case "tuple":
        return Interpreter.#compareTuples(term1, term2, depth, exact);
    }
  }

  // The steps of isEqual() and isStrictlyEqual() run for every nested pair.
  static _isEqualStep(left, right, depth) {
    if (left === right) return true;

    if (Type.isNumber(left)) {
      return (
        Type.isNumber(right) &&
        Type.numberValue(left) == Type.numberValue(right)
      );
    }

    const leftType = Type.typeOf(left);

    if (leftType !== Type.typeOf(right)) return false;

    if (mustDeferEquality(leftType, depth)) {
      deferredPairs.push(left, right);
      return true;
    }

    switch (leftType) {
      case "list":
        return $.#areListsEqual(left, right, depth);

      case "map":
        return $.#areMapsEqual(left, right, depth);

      case "anonymous_function":
        return $.#areFunctionsEqual(left, right, depth, false);

      case "native_record":
        return (
          $.#areNativeRecordDefinitionsEqual(left, right) &&
          $.#areCollectionsItemsEqual(
            Type.nativeRecordValues(left),
            Type.nativeRecordValues(right),
            depth,
          )
        );

      case "tuple":
        return $.#areCollectionsItemsEqual(
          Type.tupleToArray(left),
          Type.tupleToArray(right),
          depth,
        );

      default:
        return $._isStrictlyEqualStep(left, right, depth);
    }
  }

  static _isStrictlyEqualStep(left, right, depth) {
    // The same term is always equal to itself (no term is NaN), and atoms are shared, so this
    // settles every pair of equal atoms.
    if (left === right) return true;

    const leftType = Type.typeOf(left);

    if (leftType !== Type.typeOf(right)) return false;

    if (mustDeferEquality(leftType, depth)) {
      deferredPairs.push(left, right);
      return true;
    }

    // Cases ordered by expected frequency (most common first)
    switch (leftType) {
      case "atom":
        return false;

      case "map":
        return $.#areMapsStrictlyEqual(left, right, depth);

      case "bitstring":
        return $.#areBitstringsEqual(left, right);

      case "list":
        return $.#areListsStrictlyEqual(left, right, depth);

      case "integer":
        // Canonical integers make loose == exact across a number and a BigInt
        return Type.numberValue(left) == Type.numberValue(right);

      case "tuple":
        return $.#areCollectionsItemsStrictlyEqual(
          Type.tupleToArray(left),
          Type.tupleToArray(right),
          depth,
        );

      case "anonymous_function":
        return $.#areFunctionsEqual(left, right, depth, true);

      case "float":
        // Since OTP 27, 0.0 and -0.0 are different terms, while JS === treats them as one.
        return Object.is(Type.floatToNumber(left), Type.floatToNumber(right));

      case "pid":
        return $.#areIdentifiersEqual(left, right);

      case "reference":
        return $.#areReferencesEqual(left, right);

      case "port":
        return $.#areIdentifiersEqual(left, right);

      case "native_record":
        return (
          $.#areNativeRecordDefinitionsEqual(left, right) &&
          $.#areCollectionsItemsStrictlyEqual(
            Type.nativeRecordValues(left),
            Type.nativeRecordValues(right),
            depth,
          )
        );
    }
  }

  static #areBitstringsEqual(bitstring1, bitstring2) {
    // Cached text is null when the bytes weren't decoded or failed to
    // decode. Two binaries that both failed to decode are compared by their
    // bytes.
    const text1 = Bitstring.cachedText(bitstring1);
    const text2 = Bitstring.cachedText(bitstring2);

    // Cached texts are always well-formed, so different ones have different
    // bytes, and the bytes don't have to be made.
    if (text1 !== null && text2 !== null) {
      return text1 === text2;
    }

    if (
      Bitstring.leftoverBitCount(bitstring1) !==
      Bitstring.leftoverBitCount(bitstring2)
    ) {
      return false;
    }

    // Lengths first, so a long part compared with a short bitstring isn't
    // aligned (copied) just to find they differ.
    if (Bitstring.byteCount(bitstring1) !== Bitstring.byteCount(bitstring2)) {
      return false;
    }

    const bytes1 = Bitstring.toBytes(bitstring1);
    const bytes2 = Bitstring.toBytes(bitstring2);

    for (let i = 0; i < bytes1.length; i++) {
      if (bytes1[i] !== bytes2[i]) {
        return false;
      }
    }

    return true;
  }

  static #areCollectionsItemsEqual(items1, items2, depth) {
    if (items1.length !== items2.length) return false;

    for (let i = 0; i < items1.length; i++) {
      if (!$._isEqualStep(items1[i], items2[i], depth + 1)) return false;
    }

    return true;
  }

  static #areCollectionsItemsStrictlyEqual(items1, items2, depth) {
    if (items1.length !== items2.length) return false;

    for (let i = 0; i < items1.length; i++) {
      if (!$._isStrictlyEqualStep(items1[i], items2[i], depth + 1))
        return false;
    }

    return true;
  }

  // A compiled fun is identified the way the BEAM identifies a local fun: by its module, index,
  // oldUniq and arity, and its env, compared item by item with == or =:=. =:= also compares the
  // newUniqs, since == ignores the module's MD5 on the BEAM and =:= doesn't.
  // A capture is identified by the module, name and arity of the function it captures.
  static #areFunctionsEqual(function1, function2, depth, isStrict) {
    if (function1 === function2) return true;

    if (function1.lambda !== null || function2.lambda !== null) {
      return $.#areCompiledFunctionsEqual(
        function1,
        function2,
        depth,
        isStrict,
      );
    }

    return (
      function1.capturedModule === function2.capturedModule &&
      function1.capturedFunction === function2.capturedFunction &&
      function1.arity === function2.arity
    );
  }

  static #areCompiledFunctionsEqual(function1, function2, depth, isStrict) {
    if (function1.lambda === null || function2.lambda === null) return false;

    if (
      Type.atomToString(function1.context.module) !==
        Type.atomToString(function2.context.module) ||
      function1.index !== function2.index ||
      function1.oldUniq !== function2.oldUniq ||
      function1.arity !== function2.arity
    ) {
      return false;
    }

    if (isStrict && !$.#areNewUniqsEqual(function1, function2)) {
      return false;
    }

    return isStrict
      ? $.#areCollectionsItemsStrictlyEqual(function1.env, function2.env, depth)
      : $.#areCollectionsItemsEqual(function1.env, function2.env, depth);
  }

  // A fun without a newUniq (built by hand) only equals another one without it, as their map keys
  // differ too.
  static #areNewUniqsEqual(function1, function2) {
    if (function1.newUniq === null || function2.newUniq === null) {
      return function1.newUniq === function2.newUniq;
    }

    return $.#areBitstringsEqual(function1.newUniq, function2.newUniq);
  }

  static #areIdentifiersEqual(identifier1, identifier2) {
    return (
      identifier1.node === identifier2.node &&
      $.#areIntegerArraysEqual(identifier1.segments, identifier2.segments)
    );
  }

  static #areIntegerArraysEqual(array1, array2) {
    if (array1.length !== array2.length) return false;

    for (let i = 0; i < array1.length; i++) {
      if (array1[i] !== array2[i]) return false;
    }

    return true;
  }

  static #areListsEqual(list1, list2, depth) {
    if (Type.isProperList(list1) !== Type.isProperList(list2)) return false;

    const length = Type.listLength(list1);

    if (length !== Type.listLength(list2)) return false;

    const items1 = Type.listItems(list1);
    const items2 = Type.listItems(list2);

    for (let i = 0; i < length; ++i) {
      if (
        !$._isEqualStep(
          $.#nextListItem(items1),
          $.#nextListItem(items2),
          depth + 1,
        )
      ) {
        return false;
      }
    }

    return true;
  }

  static #areListsStrictlyEqual(list1, list2, depth) {
    if (Type.isProperList(list1) !== Type.isProperList(list2)) return false;

    const length = Type.listLength(list1);

    if (length !== Type.listLength(list2)) return false;

    const items1 = Type.listItems(list1);
    const items2 = Type.listItems(list2);

    for (let i = 0; i < length; ++i) {
      if (
        !$._isStrictlyEqualStep(
          $.#nextListItem(items1),
          $.#nextListItem(items2),
          depth + 1,
        )
      ) {
        return false;
      }
    }

    return true;
  }

  // Keys match by their encoded form inside the accessors, so 1 and 1.0
  // stay different keys.
  //
  // A small map can hold two equal references as keys, when it shrank from a
  // big one (see KeyHash.#feedReference). Looking up either one finds the same
  // entry, so such a map can differ from a separately built copy of itself,
  // while on the BEAM the two are equal. The same goes for
  // #areMapsStrictlyEqual. We accept that, since only references written by
  // hand as bytes or text can get there.
  static #areMapsEqual(map1, map2, depth) {
    if (Type.mapSize(map1) !== Type.mapSize(map2)) return false;

    for (const [key, value1] of Type.mapEntries(map1)) {
      const value2 = Type.mapGet(map2, key);

      if (value1 === value2) continue;

      if (value2 === undefined || !$._isEqualStep(value1, value2, depth + 1)) {
        return false;
      }
    }

    return true;
  }

  static #areMapsStrictlyEqual(map1, map2, depth) {
    if (Type.mapSize(map1) !== Type.mapSize(map2)) return false;

    for (const [key, value1] of Type.mapEntries(map1)) {
      const value2 = Type.mapGet(map2, key);

      if (value1 === value2) continue;

      if (
        value2 === undefined ||
        !$._isStrictlyEqualStep(value1, value2, depth + 1)
      ) {
        return false;
      }
    }

    return true;
  }

  // Records built from the same definition share it. Otherwise the definitions are equal when the
  // module, name, export and field names in declaration order are.
  static #areNativeRecordDefinitionsEqual(record1, record2) {
    if (
      Type.nativeRecordDefinitionOf(record1) ===
      Type.nativeRecordDefinitionOf(record2)
    ) {
      return true;
    }

    return (
      $.isStrictlyEqual(
        Type.nativeRecordModule(record1),
        Type.nativeRecordModule(record2),
      ) &&
      $.isStrictlyEqual(
        Type.nativeRecordName(record1),
        Type.nativeRecordName(record2),
      ) &&
      Type.nativeRecordIsExported(record1) ===
        Type.nativeRecordIsExported(record2) &&
      $.#areCollectionsItemsStrictlyEqual(
        Type.nativeRecordFieldNames(record1),
        Type.nativeRecordFieldNames(record2),
        0,
      )
    );
  }

  static #areReferencesEqual(ref1, ref2) {
    return (
      $.#areIntegerArraysEqual(
        Type.significantIdWords(ref1),
        Type.significantIdWords(ref2),
      ) &&
      ref1.node === ref2.node &&
      ref1.creation === ref2.creation
    );
  }

  // Recomputes against the actual arguments which parts of a clause head
  // matched - the marking the server's blame does, which no build-time
  // rendering can carry, since it depends on the call.
  static #blameClauseHead(clauseHead, args) {
    const context = Interpreter.buildContext();
    const patterns = clauseHead.params(context);

    // What a param binds is visible to the params after it and to the guards, and
    // a param that doesn't match binds nothing, as in the server's blame.
    const params = clauseHead.blame.params.map((source, index) => {
      const matchedBefore = {...context.vars.__matched__};

      const matched = Interpreter.isMatched(
        patterns[index],
        args[index],
        context,
      );

      if (!matched) {
        context.vars.__matched__ = matchedBefore;
      }

      return Interpreter.#blameNode(matched, source);
    });

    Interpreter.updateVarsToMatchedValues(context);

    const guardContext = {
      ...context,
      vars: Interpreter.#throwOnUnboundVars(context.vars),
    };

    const guards = clauseHead.blame.guards.map((guard) =>
      Interpreter.#blameGuard(guard, guardContext),
    );

    return Type.tuple([Type.list(params), Type.list(guards)]);
  }

  static #blameGuard(guard, context) {
    if (guard.source !== undefined) {
      return Interpreter.#blameNode(
        Interpreter.#evaluatesToTrue(guard.test, context),
        guard.source,
      );
    }

    // The operands of a chain stay side by side, the way they arrive, so
    // nothing built from them is nested once per operand: a or b or c is
    // {:or, [a, b, c]}.
    return Type.tuple([
      Type.atom(guard.operator),
      Type.list(
        guard.operands.map((operand) =>
          Interpreter.#blameGuard(operand, context),
        ),
      ),
    ]);
  }

  static #blameNode(match, source) {
    return Type.map([
      [Type.atom("match?"), Type.boolean(match)],
      [Type.atom("source"), Type.bitstring(source)],
    ]);
  }

  // Adds the hint a missing function gets to the UndefinedFunctionError a raw undef
  // reason normalizes or blames to, as an eager message following the text the
  // struct's message/1 callback derives. It's the one the raise gave the frame on top
  // of the boxed stacktrace, or the error when it has no frame, or else the function's
  // own (see #undefinedFunctionHint()). Any other struct is given back as it is.
  static #addUndefinedFunctionHint(reason, struct, stacktrace, errorHint) {
    if (
      !Type.isAtom(reason) ||
      Type.atomToString(reason) !== "undef" ||
      !Type.isStruct(struct, "UndefinedFunctionError")
    ) {
      return struct;
    }

    const module = Type.mapGet(struct, Type.atom("module"));
    const functionName = Type.mapGet(struct, Type.atom("function"));
    const arity = Type.mapGet(struct, Type.atom("arity"));
    const message = Type.mapGet(struct, Type.atom("message"));

    if (message !== undefined && !Type.isNil(message)) {
      return struct;
    }

    let hint = Type.isNonemptyList(stacktrace)
      ? CallStack.hintOf(Type.listToArray(stacktrace)[0])
      : errorHint;

    // A fun without code has no function name and no arity.
    if (hint === null && Type.isAtom(functionName) && Type.isInteger(arity)) {
      hint = Interpreter.#undefinedFunctionHint(
        Type.atomToString(functionName),
        Type.integerToNumber(arity),
        Type.isAtom(module) && Interpreter.moduleProxy(module) !== undefined,
      );
    }

    if (hint === null) {
      return struct;
    }

    return Type.mapPut(
      struct,
      Type.atom("message"),
      Type.bitstring(`${Interpreter.resolveErrorMessage(struct)}. ${hint}`),
    );
  }

  // Boxes the unboxed reason shorthand the raise helpers accept: a string for
  // an atom reason or a [tag, term] array for a tagged tuple reason.
  static #boxErrorReason(reason) {
    return typeof reason === "string"
      ? Type.atom(reason)
      : Type.tuple([Type.atom(reason[0]), ...reason.slice(1)]);
  }

  // Wraps a function so each invocation pushes its frame onto the shadow call
  // stack and pops it when the invocation exits, on every exit path - return,
  // raise, or async settlement. moduleIsAtom is true when module is the full
  // atom text, as for Erlang functions, and false for an Elixir module's name
  // without its prefix.
  static #buildFrameTrackingWrapper(
    module,
    moduleIsAtom,
    functionName,
    arityOrArgs,
    fn,
  ) {
    return function () {
      // Frame tracking is flag-gated: with client stacktraces off, the only
      // frame an error carries is the raising one, attached at the raise site.
      // The config object is set before any dispatch can run - by the runtime
      // bundle bootstrap in the browser and by the test helpers in tests.
      let popsFrameOnExit = globalThis.Hologram.config.stacktraces;

      if (popsFrameOnExit) {
        CallStack.push({
          module,
          moduleIsAtom,
          function: functionName,
          arityOrArgs,
          file: null,
          line: null,
          errorInfo: null,
          hidden: false,
          site: 0,
        });
      }

      try {
        const result = fn(...arguments);

        // An async function is still executing when it returns its promise,
        // so the frame pops when the promise settles instead of on return -
        // otherwise every frame below an await would be gone by the time an
        // error is raised there.
        if (popsFrameOnExit && result instanceof Promise) {
          popsFrameOnExit = false;

          // A process that waits is switched out by then, so CallStack has the
          // frames of another one. The frame is popped from its own process's.
          const frames = CallStack.frames();
          return result.finally(() => frames.pop());
        }

        return result;
      } finally {
        if (popsFrameOnExit) {
          CallStack.pop();
        }
      }
    };
  }

  // Compares two arrays of terms of the same length item by item.
  static #compareArrays(items1, items2, depth, exact) {
    for (let i = 0; i < items1.length; ++i) {
      const itemOrder = Interpreter._compareStep(
        items1[i],
        items2[i],
        depth + 1,
        exact,
      );

      if (itemOrder !== 0) {
        return itemOrder;
      }
    }

    return 0;
  }

  // Sorting all the keys of two big maps is slow, so they are ordered only as
  // far as the result needs: the smallest key that only one map has decides,
  // and with none, the values of the smallest key whose values differ.
  static #compareBigMaps(map1, map2, depth, exact) {
    if (comparer.isTooDeepToSort(depth)) {
      return comparer.deferMaps(map1, map2, depth, exact);
    }

    // [key, value] for each key only one map has.
    const unsharedEntries1 = [];
    const unsharedEntries2 = [];

    // [key, value1, value2] for each key both maps have.
    const sharedEntries = [];

    // Map keys match exactly, so -0.0 and 0.0 are two keys.
    for (const entry of Type.mapEntries(map1)) {
      const [key1, value1] = entry;
      const value2 = Type.mapGet(map2, key1);

      if (value2 !== undefined) {
        sharedEntries.push([key1, value1, value2]);
      } else {
        unsharedEntries1.push(entry);
      }
    }

    // As many keys are shared as the first loop found, so with none left over
    // in the first map, none is left over in the second
    if (unsharedEntries1.length > 0) {
      for (const entry of Type.mapEntries(map2)) {
        if (!Type.mapHas(map1, entry[0])) unsharedEntries2.push(entry);
      }

      const keyOrder = Interpreter.#compareUnsharedMapKeys(
        unsharedEntries1,
        unsharedEntries2,
        sharedEntries,
        depth,
      );

      if (keyOrder !== 0) {
        return keyOrder;
      }
    }

    for (const group of Interpreter.#groupByKeyTypeOrder(sharedEntries)) {
      Interpreter.#sortEntriesByKey(group, depth);

      for (const [, value1, value2] of group) {
        const valueOrder = Interpreter._compareStep(
          value1,
          value2,
          depth + 1,
          exact,
        );

        if (valueOrder !== 0) {
          return valueOrder;
        }
      }
    }

    return 0;
  }

  static #compareBooleans(boolean1, boolean2) {
    if (boolean1 === boolean2) return 0;

    return boolean1 ? 1 : -1;
  }

  // Compiled funs compare the BEAM's way: by module, index, oldUniq, env
  // length and then env items. Arity follows from the first three.
  static #compareCompiledFunctions(function1, function2, depth, exact) {
    return (
      StringOrder.compare(
        Type.atomToString(function1.context.module),
        Type.atomToString(function2.context.module),
      ) ||
      Interpreter.#compareNumberValues(function1.index, function2.index) ||
      Interpreter.#compareNumberValues(function1.oldUniq, function2.oldUniq) ||
      Interpreter.#compareNumberValues(
        function1.env.length,
        function2.env.length,
      ) ||
      Interpreter.#compareArrays(function1.env, function2.env, depth, exact)
    );
  }

  // Every compiled fun precedes every capture, since the BEAM puts local funs
  // before external ones. Captures order by module atom text, function name and
  // arity, then by the module as stored, so that only equal captures compare 0.
  static #compareFunctions(function1, function2, depth, exact) {
    const isCompiled1 = function1.lambda !== null;
    const isCompiled2 = function2.lambda !== null;

    if (isCompiled1 !== isCompiled2) {
      return isCompiled1 ? -1 : 1;
    }

    if (isCompiled1) {
      return Interpreter.#compareCompiledFunctions(
        function1,
        function2,
        depth,
        exact,
      );
    }

    return (
      StringOrder.compare(
        Interpreter.capturedModuleAtomText(function1.capturedModule),
        Interpreter.capturedModuleAtomText(function2.capturedModule),
      ) ||
      StringOrder.compare(
        function1.capturedFunction,
        function2.capturedFunction,
      ) ||
      Interpreter.#compareNumberValues(function1.arity, function2.arity) ||
      StringOrder.compare(function1.capturedModule, function2.capturedModule)
    );
  }

  // Compares two arrays of the same length from the last item to the first.
  static #compareIntegerArraysFromLast(array1, array2) {
    for (let i = array1.length - 1; i >= 0; --i) {
      const itemOrder = Interpreter.#compareNumberValues(array1[i], array2[i]);

      if (itemOrder !== 0) {
        return itemOrder;
      }
    }

    return 0;
  }

  // Lists compare element by element. When the shared elements are equal,
  // the tails decide: a proper list's tail is the empty list, an improper
  // list's tail is the last item Type.listItems gives for it, and elements
  // remaining in the longer list form a nonempty list tail.
  static #compareLists(list1, list2, depth, exact) {
    const isProper1 = Type.isProperList(list1);
    const isProper2 = Type.isProperList(list2);

    const elementCount1 = Type.listLength(list1) - (isProper1 ? 0 : 1);
    const elementCount2 = Type.listLength(list2) - (isProper2 ? 0 : 1);

    const sharedCount = Math.min(elementCount1, elementCount2);

    const items1 = Type.listItems(list1);
    const items2 = Type.listItems(list2);

    for (let i = 0; i < sharedCount; ++i) {
      const itemOrder = Interpreter._compareStep(
        Interpreter.#nextListItem(items1),
        Interpreter.#nextListItem(items2),
        depth + 1,
        exact,
      );

      if (itemOrder !== 0) {
        return itemOrder;
      }
    }

    const exhausted1 = elementCount1 === sharedCount;
    const exhausted2 = elementCount2 === sharedCount;

    // Past its elements, an improper list's iterator yields its tail next
    if (exhausted1 && exhausted2) {
      if (isProper1 && isProper2) return 0;

      // Neither tail is a nonempty list here
      const tail1 = isProper1 ? Type.list() : Interpreter.#nextListItem(items1);
      const tail2 = isProper2 ? Type.list() : Interpreter.#nextListItem(items2);

      return Interpreter._compareStep(tail1, tail2, depth + 1, exact);
    }

    if (exhausted1) {
      // The empty tail precedes any nonempty list remainder
      if (isProper1) return -1;

      return Interpreter._compareStep(
        Interpreter.#nextListItem(items1),
        Type.listDrop(list2, sharedCount),
        depth + 1,
        exact,
      );
    }

    if (isProper2) return 1;

    return Interpreter._compareStep(
      Type.listDrop(list1, sharedCount),
      Interpreter.#nextListItem(items2),
      depth + 1,
      exact,
    );
  }

  // Maps compare by size first, then by their keys and then by their values,
  // both walked in key order. Keys always compare exactly, so 1 precedes 1.0
  // and a map with key 1 precedes one with key 1.0. Values compare exactly
  // only when the map is itself (part of) a key.
  static #compareMaps(map1, map2, depth, exact) {
    const size1 = Type.mapSize(map1);
    const size2 = Type.mapSize(map2);

    if (size1 !== size2) {
      return size1 < size2 ? -1 : 1;
    }

    return size1 > FlatMap.MAX_SIZE
      ? Interpreter.#compareBigMaps(map1, map2, depth, exact)
      : Interpreter.#compareSmallMaps(map1, map2, depth, exact);
  }

  // Native records compare by module, then name, then export (not exported first), then field
  // count, then field names and then values, both in declaration order, the BEAM's order.
  static #compareNativeRecords(record1, record2, depth, exact) {
    const order =
      Interpreter._compareStep(
        Type.nativeRecordModule(record1),
        Type.nativeRecordModule(record2),
        depth + 1,
        exact,
      ) ||
      Interpreter._compareStep(
        Type.nativeRecordName(record1),
        Type.nativeRecordName(record2),
        depth + 1,
        exact,
      ) ||
      Interpreter.#compareBooleans(
        Type.nativeRecordIsExported(record1),
        Type.nativeRecordIsExported(record2),
      );

    if (order !== 0) {
      return order;
    }

    const fieldNames1 = Type.nativeRecordFieldNames(record1);
    const fieldNames2 = Type.nativeRecordFieldNames(record2);

    if (fieldNames1.length !== fieldNames2.length) {
      return fieldNames1.length < fieldNames2.length ? -1 : 1;
    }

    return (
      Interpreter.#compareArrays(fieldNames1, fieldNames2, depth, exact) ||
      Interpreter.#compareArrays(
        Type.nativeRecordValues(record1),
        Type.nativeRecordValues(record2),
        depth,
        exact,
      )
    );
  }

  static #compareNumberValues(value1, value2) {
    return value1 == value2 ? 0 : value1 < value2 ? -1 : 1;
  }

  static #compareNumbersExactly(number1, number2) {
    const isInteger1 = Type.isInteger(number1);

    if (isInteger1 !== Type.isInteger(number2)) {
      return isInteger1 ? -1 : 1;
    }

    const value1 = Type.numberValue(number1);
    const value2 = Type.numberValue(number2);

    const valueOrder = Interpreter.#compareNumberValues(value1, value2);

    if (valueOrder !== 0 || isInteger1) {
      return valueOrder;
    }

    const isNegativeZero1 = Object.is(value1, -0);
    const isNegativeZero2 = Object.is(value2, -0);

    if (isNegativeZero1 === isNegativeZero2) {
      return 0;
    }

    return isNegativeZero1 ? -1 : 1;
  }

  // As on the BEAM: the serial, then the id, then the node name, then the
  // creation. Segments hold [id, serial, creation].
  static #comparePids(pid1, pid2) {
    const [id1, serial1, creation1] = pid1.segments;
    const [id2, serial2, creation2] = pid2.segments;

    return (
      Interpreter.#compareNumberValues(serial1, serial2) ||
      Interpreter.#compareNumberValues(id1, id2) ||
      StringOrder.compare(pid1.node, pid2.node) ||
      Interpreter.#compareNumberValues(creation1, creation2)
    );
  }

  // As on the BEAM: the node name, then the creation, then the id. Segments
  // hold [id, creation].
  static #comparePorts(port1, port2) {
    const [id1, creation1] = port1.segments;
    const [id2, creation2] = port2.segments;

    return (
      StringOrder.compare(port1.node, port2.node) ||
      Interpreter.#compareNumberValues(creation1, creation2) ||
      Interpreter.#compareNumberValues(id1, id2)
    );
  }

  // As on the BEAM: the node name, then the creation, then the id words from
  // the most significant (the last) to the least. A missing word counts as 0,
  // so [5] and [5, 0, 0] are the same id.
  static #compareReferences(ref1, ref2) {
    const nodeOrder = StringOrder.compare(ref1.node, ref2.node);

    if (nodeOrder !== 0) {
      return nodeOrder;
    }

    const creationOrder = Interpreter.#compareNumberValues(
      ref1.creation,
      ref2.creation,
    );

    if (creationOrder !== 0) {
      return creationOrder;
    }

    const idWords1 = Type.significantIdWords(ref1);
    const idWords2 = Type.significantIdWords(ref2);

    // The last significant word isn't zero, so more of them make a greater id.
    return (
      Interpreter.#compareNumberValues(idWords1.length, idWords2.length) ||
      Interpreter.#compareIntegerArraysFromLast(idWords1, idWords2)
    );
  }

  static #compareSmallMaps(map1, map2, depth, exact) {
    const entries1 = Interpreter.#entriesInKeyOrder(map1, depth);
    const entries2 = Interpreter.#entriesInKeyOrder(map2, depth);

    if (entries1 === null || entries2 === null) {
      return comparer.deferMaps(map1, map2, depth, exact);
    }

    for (let i = 0; i < entries1.length; ++i) {
      const keyOrder = Interpreter._compareStep(
        entries1[i][0],
        entries2[i][0],
        depth + 1,
        true,
      );

      if (keyOrder !== 0) {
        return keyOrder;
      }
    }

    for (let i = 0; i < entries1.length; ++i) {
      const valueOrder = Interpreter._compareStep(
        entries1[i][1],
        entries2[i][1],
        depth + 1,
        exact,
      );

      if (valueOrder !== 0) {
        return valueOrder;
      }
    }

    return 0;
  }

  static #compareTuples(tuple1, tuple2, depth, exact) {
    const size1 = Type.tupleSize(tuple1);
    const size2 = Type.tupleSize(tuple2);

    if (size1 !== size2) {
      return size1 < size2 ? -1 : 1;
    }

    return Interpreter.#compareArrays(
      Type.tupleToArray(tuple1),
      Type.tupleToArray(tuple2),
      depth,
      exact,
    );
  }

  // Takes the [key, value] entries of the keys that only one of two maps of
  // the same size has, and gives the order of the smallest key, or 0 when every
  // key has an exactly equal one in the other map. Keys that encode differently
  // but are exactly equal pair up and go to sharedEntries as
  // [key, value1, value2].
  // Each key is compared with one key of the other map only, as comparing a
  // pair twice would double the work at every level of maps nested as keys.
  static #compareUnsharedMapKeys(entries1, entries2, sharedEntries, depth) {
    const groups1 = Interpreter.#groupByKeyTypeOrder(entries1);
    const groups2 = Interpreter.#groupByKeyTypeOrder(entries2);

    // Both maps have as many unshared keys, so while the groups before pair up, both have a next one
    for (let i = 0; i < groups1.length; ++i) {
      const group1 = groups1[i];
      const group2 = groups2[i];

      const typeOrder = Interpreter.#compareNumberValues(
        Interpreter.getStructuralComparisonTypeOrder(group1[0][0]),
        Interpreter.getStructuralComparisonTypeOrder(group2[0][0]),
      );

      if (typeOrder !== 0) {
        return typeOrder;
      }

      Interpreter.#sortEntriesByKey(group1, depth);
      Interpreter.#sortEntriesByKey(group2, depth);

      const sharedCount = Math.min(group1.length, group2.length);

      for (let j = 0; j < sharedCount; ++j) {
        const [key1, value1] = group1[j];
        const [key2, value2] = group2[j];
        const keyOrder = Interpreter._compareStep(key1, key2, depth + 1, true);

        if (keyOrder !== 0) {
          return keyOrder;
        }

        sharedEntries.push([key1, value1, value2]);
      }

      if (group1.length !== group2.length) {
        return group1.length > group2.length ? -1 : 1;
      }
    }

    return 0;
  }

  // The proxy of the module a dot operator calls a function of, which is a missing module's when
  // the client doesn't have the module (see missingModule()).
  static #dotOperatorModuleProxy(module) {
    return (
      Interpreter.moduleProxy(module) ??
      Interpreter.missingModule(Type.atomToString(module))
    );
  }

  // A compiled function's waiting copy that only released scripts defined can be stale, as the
  // function may have changed or left the copy set, so waiting code calls the function itself again
  // (see waitingFunction()). A key no script defined, like a port's async twin, stays.
  static #dropStaleCopy(moduleProxy, functionName, arity) {
    const copyKey = `${functionName}@async/${arity}`;
    const scripts = Interpreter.#copyScripts.get(moduleProxy)?.get(copyKey);

    if (scripts && !Interpreter.#isCopyHeld(scripts)) {
      scripts.clear();
      delete moduleProxy[copyKey];
    }
  }

  // Returns the map's entries sorted by key, or null when the map is nested too
  // deep to sort them. Atom keys are sorted by name with no nested comparison,
  // so a map with only such keys, like a struct, is never too deep.
  static #entriesInKeyOrder(map, depth) {
    const entries = Type.mapEntries(map);

    if (entries.length < 2) return entries;

    if (entries.every(([key]) => Type.isAtom(key))) {
      return entries.sort(([atom1], [atom2]) =>
        StringOrder.compare(Type.atomToString(atom1), Type.atomToString(atom2)),
      );
    }

    if (comparer.isTooDeepToSort(depth)) return null;

    return comparer.sortedEntries(map, entries, depth, true);
  }

  // Keeps ASCII letters, digits and underscores, and writes every other code
  // point as its lowercase hex number between two dollar signs.
  static #escapeModuleName(name) {
    let result = "";

    for (const char of name) {
      result += /^[A-Za-z0-9_]$/.test(char)
        ? char
        : "$" + char.codePointAt(0).toString(16) + "$";
    }

    return result;
  }

  // Names a callback, as the subject of a sentence.
  static #describeCallback(fun) {
    if (fun.capturedModule !== null) {
      return `the function ${Interpreter.inspect(fun)}`;
    }

    return `the anonymous function in ${Interpreter.compiledFunctionPlace(fun)}`;
  }

  static #evaluatesToTrue(test, context) {
    try {
      return Type.isTrue(test(context));
    } catch {
      // A guard that raises, or reads a variable no param bound, is a guard that
      // didn't hold, as in the server's blame.
      return false;
    }
  }

  // Groups entries whose first item is a key by the key's type, lowest type
  // first, since keys of different types order by type alone.
  static #groupByKeyTypeOrder(entries) {
    const groups = new Map();

    for (const entry of entries) {
      const typeOrder = Interpreter.getStructuralComparisonTypeOrder(entry[0]);

      if (groups.has(typeOrder)) {
        groups.get(typeOrder).push(entry);
      } else {
        groups.set(typeOrder, [entry]);
      }
    }

    return [...groups.keys()]
      .sort((typeOrder1, typeOrder2) => typeOrder1 - typeOrder2)
      .map((typeOrder) => groups.get(typeOrder));
  }

  // The error handler module that the current process set with the error_handler flag, or null when it
  // has the default one. A build without the scheduler has no flags.
  static #errorHandler() {
    const errorHandler =
      ERTS.scheduler?.current().flags?.get("error_handler") ?? null;

    return errorHandler === null ||
      Type.atomToString(errorHandler) === "error_handler"
      ? null
      : errorHandler;
  }

  // The call of the error handler's function with the "name/arity", as undefinedFunctionCall() returns
  // it, or null when the handler doesn't have the function or isn't on the page.
  static #errorHandlerCall(errorHandler, functionArityStr, args) {
    const moduleProxy = Interpreter.moduleProxy(errorHandler);

    return moduleProxy !== undefined &&
      Object.hasOwn(moduleProxy, functionArityStr)
      ? [moduleProxy[functionArityStr], args]
      : null;
  }

  // The hint of an undef raised because the current process's error handler doesn't have the function
  // with the "name/arity" that would answer for the call, or null when the process has the default
  // handler. The page can't tell a function the handler doesn't define from one that isn't bundled.
  static #errorHandlerHint(functionArityStr) {
    const errorHandler = Interpreter.#errorHandler();

    if (errorHandler === null) {
      return null;
    }

    const module = Inspector.inspectAtom(errorHandler);

    return `The process's error handler, ${module}, has no ${functionArityStr} on the page. It is bundled only when client code names the module directly in the call that sets it, such as Process.flag(:error_handler, ${module}).`;
  }

  // Whether a pending compiled fun has no lambda to run while lambdas of its module are registered:
  // none of the fun's module version (one build can give a module more than one, see
  // defineCompiledLambda()), or the fun's own one taking another number of args.
  static #hasNoLambdaOfFun(fun) {
    const moduleVersions = compiledLambdas.get(
      Type.atomToString(fun.context.module),
    );

    if (moduleVersions === undefined) {
      return false;
    }

    const versionLambdas = moduleVersions.get(
      Interpreter.#lambdaVersion(fun.oldUniq, fun.newUniq),
    );

    if (versionLambdas === undefined) {
      return true;
    }

    // The fun's lambda would have been resolved if it took the fun's args and env values.
    return versionLambdas.has(fun.index);
  }

  // Whether a script whose page may still call a waiting copy defined it, given the digests of the
  // scripts that defined the copy: one that isn't released (see releaseScriptCopies()).
  static #isCopyHeld(scripts) {
    for (const script of scripts) {
      if (!Interpreter.#releasedScripts.has(script)) {
        return true;
      }
    }

    return false;
  }

  // Whether the left side of a dot operator names a module. nil, true and false don't, so mod.fun
  // raises badmap on them, as compiled Elixir does.
  static #isDotOperatorModule(term) {
    return Type.isAtom(term) && !Type.isNil(term) && !Type.isBoolean(term);
  }

  // Tells whether the given atom text is the name of an Elixir module.
  static #isElixirModuleName(name) {
    return name.startsWith("Elixir.");
  }

  // Returns true if the own frame is of a private port, whose name starts with an underscore, and
  // the raising frame names the public port of the same module that the caller's frame is of. A
  // function that raises under its own name isn't one, whatever its name starts with.
  static #isRaisedForCaller(raisingFrame, ownFrame, callerFrame) {
    if (
      !callerFrame ||
      !ownFrame.function?.startsWith("_") ||
      ownFrame.function === raisingFrame.function ||
      ownFrame.module !== raisingFrame.module
    ) {
      return false;
    }

    const {arityOrArgs} = raisingFrame;

    const arity =
      typeof arityOrArgs === "number"
        ? arityOrArgs
        : Type.listLength(arityOrArgs);

    return (
      callerFrame.module === raisingFrame.module &&
      callerFrame.function === raisingFrame.function &&
      callerFrame.arityOrArgs === arity
    );
  }

  // The key a module version's lambdas are registered under: the newUniq's, or the oldUniq's when
  // newUniq is null (lambdas of funs built by hand). The two kinds can't clash, as a bitstring's
  // map key never starts with "o".
  static #lambdaVersion(oldUniq, newUniq) {
    return newUniq === null ? `o${oldUniq}` : Bitstring.encodeMapKey(newUniq);
  }

  static #matchBitstringPattern(right, left, context) {
    if (!Type.isBitstring(right)) {
      return false;
    }

    let chunkOffset = 0;
    const rightBitCount = Bitstring.calculateBitCount(right);

    for (let i = 0; i < left.segments.length; i++) {
      const segment = $.#resolveComputedSize(left.segments[i], context);

      if (segment === null) {
        return false;
      }

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      const segmentType = segment.type;
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      const segmentValue = segment.value;
      const isLastSegment = i === left.segments.length - 1;

      let chunkBitCount;
      let codePoint = null;

      // A utf8, utf16 or utf32 segment is as wide as the code point it matches,
      // so what it consumes is known only by reading that code point. Anything
      // that isn't one code point there is a failed match, as on the BEAM.
      if (
        segmentType === "utf8" ||
        segmentType === "utf16" ||
        segmentType === "utf32"
      ) {
        const matchContext = Bitstring.startMatch(right);
        matchContext.offset = chunkOffset;

        codePoint = $.#matchCodePoint(matchContext, segment);

        if (codePoint === null) {
          return false;
        }

        chunkBitCount = matchContext.offset - chunkOffset;
      } else if (
        // Special case: last segment with binary or bitstring type and no explicit size
        // should consume all remaining bits
        isLastSegment &&
        (segmentType === "binary" || segmentType === "bitstring") &&
        segment.size === null
      ) {
        chunkBitCount = rightBitCount - chunkOffset;

        // The rest has to be a whole number of units, like whole bytes for a binary.
        if (chunkBitCount % Bitstring.resolveSegmentUnit(segment) !== 0) {
          return false;
        }
      } else {
        chunkBitCount = Bitstring.calculateSegmentBitCount(segment);

        if (chunkBitCount === null) {
          return false;
        }
      }

      if (
        segmentType === "float" &&
        chunkBitCount !== 0 &&
        chunkBitCount !== 16 &&
        chunkBitCount !== 32 &&
        chunkBitCount !== 64
      ) {
        return false;
      }

      // A negative size, like a pinned -1, never matches, as on the BEAM.
      if (chunkBitCount < 0 || chunkOffset + chunkBitCount > rightBitCount) {
        return false;
      }

      const chunk = Bitstring.takeChunk(right, chunkOffset, chunkBitCount);

      // A float segment matches only bits that decode to a float, whatever
      // its value is: NaN and infinity bits never match, as on the BEAM.
      let decodedFloat = null;

      if (segmentType === "float") {
        decodedFloat = Bitstring.decodeSegmentChunk(segment, chunk);

        if (decodedFloat === null) {
          return false;
        }
      }

      if (Type.isVariablePattern(segmentValue)) {
        const decodedChunk =
          decodedFloat ??
          codePoint ??
          Bitstring.decodeSegmentChunk(segment, chunk);

        // An integer too big for the BEAM fails the match.
        if (decodedChunk === null) {
          return false;
        }

        // A variable already bound in this pattern fails the match when the
        // chunk gives it a different value.
        const result = Interpreter.matchOperator(
          decodedChunk,
          segmentValue,
          context,
        );

        if (result === false) {
          return false;
        }
      } else if (Type.isMatchPlaceholder(segmentValue)) {
        // Match placeholder in bitstring patterns just consumes the chunk without binding
        // This is equivalent to _ in Elixir bitstring patterns
        // An integer too big for the BEAM fails the match here too: the server evaluates the
        // patterns of the attempted clauses, which builds the integer, unlike compiled code
        if (
          segmentType === "integer" &&
          Bitstring.decodeSegmentChunk(segment, chunk) === null
        ) {
          return false;
        }
      } else if (segmentType === "float") {
        // The BEAM decodes the chunk and compares the float with =:=, so a
        // literal that doesn't fit the segment's size never matches, and -0.0
        // doesn't match 0.0. The compiler turns integer literals into floats,
        // so an integer here is a pinned one, which never matches a float.
        if (!Type.isFloat(segmentValue)) {
          return false;
        }

        if (
          !Object.is(
            Type.floatToNumber(decodedFloat),
            Type.floatToNumber(segmentValue),
          )
        ) {
          return false;
        }
      } else if (segmentType === "integer" || codePoint !== null) {
        // The BEAM decodes the chunk and compares the integer with =:=, so a literal that doesn't
        // fit the segment, or a negative one in an unsigned segment, never matches. Neither does
        // a chunk whose integer is too big for the BEAM.
        const decodedInteger =
          codePoint ?? Bitstring.decodeSegmentChunk(segment, chunk);

        if (
          decodedInteger === null ||
          !Interpreter.isStrictlyEqual(decodedInteger, segmentValue)
        ) {
          return false;
        }
      } else {
        // A pinned value the BEAM can't build into the segment, like an atom in a binary segment,
        // fails the match on the BEAM instead of raising.
        if (Bitstring.findSegmentFailure(segment) !== null) {
          return false;
        }

        const segmentBitstring = Bitstring.fromSegments([segment]);

        if (!Interpreter.isStrictlyEqual(segmentBitstring, chunk)) {
          return false;
        }
      }

      chunkOffset += chunkBitCount;
    }

    if (chunkOffset !== rightBitCount) {
      return false;
    }

    return right;
  }

  // Reads the code point of a utf8, utf16 or utf32 segment from a match context and moves past it.
  // Gives null when no valid code point starts at the context's position.
  static #matchCodePoint(matchContext, segment) {
    const isLittle = segment.endianness === "little";

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    switch (segment.type) {
      case "utf8":
        return Bitstring.matchUtf8(matchContext);

      case "utf16":
        return Bitstring.matchUtf16(matchContext, isLittle);

      case "utf32":
        return Bitstring.matchUtf32(matchContext, isLittle);
    }
  }

  // Deps: [:erlang.hd/1, :erlang.tl/1]
  static #matchConsPattern(right, left, context) {
    if (!Type.isList(right) || Type.isEmptyList(right)) {
      return false;
    }

    if (
      Type.isList(left.tail) &&
      Type.isProperList(left.tail) !== Type.isProperList(right)
    ) {
      return false;
    }

    const rightHead = Erlang["hd/1"](right);
    const rightTail = Erlang["tl/1"](right);

    if (
      !Interpreter.isMatched(left.head, rightHead, context) ||
      !Interpreter.isMatched(left.tail, rightTail, context)
    ) {
      return false;
    }

    return right;
  }

  // Left and right are both lists or both tuples (matchOperator compared their types).
  static #matchListOrTuple(right, left, context) {
    if (Type.isTuple(left)) {
      const size = Type.tupleSize(left);

      if (size !== Type.tupleSize(right)) {
        return false;
      }

      for (let i = 0; i < size; ++i) {
        if (
          !Interpreter.isMatched(
            Type.tupleGet(left, i),
            Type.tupleGet(right, i),
            context,
          )
        ) {
          return false;
        }
      }

      return right;
    }

    // The shape is checked before any item matches, so a failed shape binds nothing.
    const count = Type.listLength(left);

    if (
      count !== Type.listLength(right) ||
      Type.isProperList(left) !== Type.isProperList(right)
    ) {
      return false;
    }

    const leftItems = Type.listItems(left);
    const rightItems = Type.listItems(right);

    for (let i = 0; i < count; ++i) {
      if (
        !Interpreter.isMatched(
          Interpreter.#nextListItem(leftItems),
          Interpreter.#nextListItem(rightItems),
          context,
        )
      ) {
        return false;
      }
    }

    return right;
  }

  static #matchMap(right, left, context) {
    for (const [key, valuePattern] of Type.mapEntries(left)) {
      const rightValue = Type.mapGet(right, key);

      if (
        rightValue === undefined ||
        !Interpreter.isMatched(valuePattern, rightValue, context)
      ) {
        return false;
      }
    }

    return right;
  }

  static #matchVariablePattern(right, left, context) {
    if (Object.hasOwn(context.vars.__matched__, left.name)) {
      if (
        !Interpreter.isStrictlyEqual(context.vars.__matched__[left.name], right)
      ) {
        return false;
      }
    } else {
      context.vars.__matched__[left.name] = right;
    }

    return right;
  }

  // Returns the function that answers for a function the client can't give: it makes the call that
  // undefinedFunctionCall() gives, and raises undef when there is none. Both are decided when it's
  // called, not when it's made, so the args are evaluated before that, as on the BEAM. The function
  // itself leaves no stack trace frame when a handler runs. Pausable code enters it through its entry
  // block, with the args in the registers (see definePausableFunction()), which enters the handler the
  // same way, so the handler can pause.
  static #missingFunction(module, functionName, arity) {
    const callFor = (args) =>
      Interpreter.undefinedFunctionCall(module, functionName, args) ??
      Interpreter.#raiseUnansweredCallError(module, functionName, args);

    const fun = (...args) => {
      const [handler, handlerArgs] = callFor(args);

      return handler(...handlerArgs);
    };

    fun.entry = () => {
      const scheduler = Interpreter.scheduler();

      return scheduler.enterFunction(
        ...callFor(scheduler.state.x.slice(0, arity)),
        () =>
          `${Interpreter.inspect(module)}.${Interpreter.inspectAtomAs("remote_call", functionName)}/${arity}`,
      );
    };

    return fun;
  }

  // Lockstep list walks call it in counted loops, never for...of with break,
  // which would finish the iterator.
  static #nextListItem(items) {
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    return items.next().value;
  }

  // Puts a waiting copy on the module proxy under "<fun>@async/<arity>" and remembers the script
  // that defined it (see #copyScripts).
  static #putCopy(moduleProxy, functionName, arity, copy) {
    const key = `${functionName}@async/${arity}`;

    moduleProxy[key] = copy;

    if (!Interpreter.#copyScripts.has(moduleProxy)) {
      Interpreter.#copyScripts.set(moduleProxy, new Map());
    }

    const scriptsByKey = Interpreter.#copyScripts.get(moduleProxy);

    if (!scriptsByKey.has(key)) {
      scriptsByKey.set(key, new Set());
    }

    scriptsByKey.get(key).add(Interpreter.definingScriptDigest);
  }

  // Raises the reason from the function running, with a copy of its frame on top of the error's
  // stacktrace, the way :erlang.error/1 puts it there: the function may rescue the error and
  // carry on, recording other lines on its live frame. The copy has a site that no live frame has,
  // since a call of a term that isn't a fun fails at the call itself, while the frames of the same
  // function below wait after it, so the BEAM keeps an entry for both. The reason is given unboxed,
  // like raiseBifError()'s.
  static #raiseFromRunningFunction(reason) {
    const error = new HologramBoxedError(Interpreter.#boxErrorReason(reason));
    const [runningFrame, ...outerFrames] = error.stacktrace;

    if (runningFrame) {
      error.stacktrace = [{...runningFrame, site: -1}, ...outerFrames];
    }

    throw error;
  }

  // Raises the error with the raising frame in place of the running function's own, which is the
  // top one of the trace the error captured. A non-null caller is the {function, arityOrArgs} of the
  // function that calls the raising one on the server, where its frame is in the trace too: the
  // running function itself, or one that it tail-calls, which takes its place. It has a module too
  // when that isn't the running function's. The own frame then stays under the raising one, with
  // these fields. It can also be an array of such callers, the innermost first, when the running
  // function makes the calls of several functions itself. When the running function is a private port that raises for the public port that
  // called it, the public port's own frame goes too, as the raising frame stands for it. With frame
  // tracking disabled there is no own frame, so the raising frame stands alone.
  static #raiseInPlaceOfOwnFrame(error, raisingFrame, caller = null) {
    const [ownFrame, ...outerFrames] = error.stacktrace;

    if (caller !== null && ownFrame) {
      const callers = Array.isArray(caller) ? caller : [caller];

      outerFrames.unshift(
        ...callers.map((fields) => ({...ownFrame, ...fields})),
      );
    } else if (
      Interpreter.#isRaisedForCaller(raisingFrame, ownFrame, outerFrames[0])
    ) {
      outerFrames.shift();
    }

    error.stacktrace = [raisingFrame, ...outerFrames];

    // The struct the reason normalizes to is built from the raising frame, so
    // it's derived only now that the stacktrace has it.
    error.rederive();

    throw error;
  }

  // Raises {Tag, {{M, N}, F}}, where Tag is badfield or novalue, from the record's module and name
  // (atom terms) and the field name (atom text).
  // Deps: [:erlang.error/1]
  static #raiseNativeRecordFieldError(tag, module, name, fieldName) {
    Erlang["error/1"](
      Type.tuple([
        Type.atom(tag),
        Type.tuple([Type.tuple([module, name]), Type.atom(fieldName)]),
      ]),
    );
  }

  // Raises undef for a call that undefinedFunctionCall() gave null for.
  static #raiseUnansweredCallError(module, functionName, args) {
    Interpreter.raiseUndefinedFunctionError(
      module,
      functionName,
      args,
      Interpreter.#errorHandlerHint("undefined_function/3"),
    );
  }

  // Raises undef for a call of a compiled fun with the args (a JS array of terms) whose code the
  // page doesn't hold. As on the BEAM, the fun itself stands in the raising entry in place of a
  // module and a function, in front of the caller's frame, and a caller that tail-called it stays
  // hidden. It's the default error handler that gives the fun an entry. When the process has its own,
  // which can't answer for the call, the caller's frame is on top, also after a tail call. Like in a
  // failed tail fun call, Hologram keeps the frame below it too, which the ARM JIT drops.
  static #raiseUndefinedFunError(fun, argsArray) {
    const hint = Interpreter.#errorHandlerHint("undefined_lambda/3");

    if (hint !== null) {
      CallStack.revealApplyCaller();
    }

    const error = HologramBoxedError.underived(Type.atom("undef"));

    if (hint === null) {
      const raisingFrame = {
        fun,
        module: null,
        function: null,
        arityOrArgs: Type.list(argsArray),
        file: null,
        line: null,
        errorInfo: null,
      };

      error.stacktrace = [raisingFrame, ...error.stacktrace];
    } else if (error.stacktrace.length === 0) {
      // As with client stacktraces off. Code gets the stacktrace, so no frame is made up for the hint.
      error.hint = hint;
    } else {
      // The hint goes on a copy, as the caller's frame can raise again.
      const [callerFrame, ...frames] = error.stacktrace;
      error.stacktrace = [{...callerFrame, hint}, ...frames];
    }

    // The UndefinedFunctionError the reason normalizes to is built from the
    // raising frame, so it's derived only now that the stacktrace has it.
    error.rederive();

    throw error;
  }

  // Registers the given function as the one waiting code calls for it, keyed
  // "<fun>@async/<arity>", unless a script whose page may still call it defined a waiting copy for
  // that key: a page holds only the copies its own waiting code reaches, so a page that holds the
  // function without its copy loaded later must not take the copy away from a page loaded before,
  // whose script isn't defined again just because the page is visited again. Once every script that
  // defined a copy is released (see releaseScriptCopies()), the plain function replaces it, and a copy
  // right after it from the same script replaces the plain function as before.
  //
  // A script a page needs again is held before it's defined again (see PageCode.requestPageChunks()).
  // When it defined a copy before, its plain function leaves the copy in place, also one another
  // build's script put there since, and its own copy replaces that one right after. When it has no
  // copy, its plain function replaces the one another build's script left, since that script is
  // released.
  static #setWaitingVersion(moduleProxy, functionName, arity, fun) {
    const key = `${functionName}@async/${arity}`;
    const scripts = Interpreter.#copyScripts.get(moduleProxy)?.get(key);

    if (scripts) {
      if (Interpreter.#isCopyHeld(scripts)) {
        return;
      }

      scripts.clear();
    }

    moduleProxy[key] = fun;
  }

  // The given pattern segment with its computed size evaluated, in a copy, since the pattern isn't to
  // be changed. The size can read what the segments before it bound. Gives null when the size raises
  // or isn't a non-negative integer, which on the BEAM fails the match. A segment without a computed
  // size is given back as it is.
  static #resolveComputedSize(segment, context) {
    if (typeof segment.size !== "function") {
      return segment;
    }

    const vars = {...context.vars, ...context.vars.__matched__};

    let size;

    try {
      size = segment.size({...context, vars});
    } catch {
      return null;
    }

    if (!Type.isInteger(size) || Type.integerToBigInt(size) < 0n) {
      return null;
    }

    return {...segment, size};
  }

  // Sorts entries whose first item is a key of a map at the given depth, in place.
  static #sortEntriesByKey(entries, depth) {
    entries.sort(([key1], [key2]) =>
      comparer.orderAt(key1, key2, depth + 1, true),
    );
  }

  // The given vars, with reading a variable that isn't there throwing instead of
  // giving undefined, which a comparison could take for a term.
  static #throwOnUnboundVars(vars) {
    return new Proxy(vars, {
      get(target, name) {
        if (!Object.hasOwn(target, name)) {
          throw new HologramInterpreterError(
            `variable ${String(name)} is unbound`,
          );
        }

        return target[name];
      },
    });
  }

  // What the message of an UndefinedFunctionError adds for the given function,
  // or null for a function that gets no hint.
  // A missing reflection function gets a hint. A call that names the module
  // reaches it like any other function, but a call on a module the code does
  // not name ships it only for the types the page can see, and only when the
  // compiler detects the call (see Hologram.Compiler.DynamicCallGate), so the
  // message says what makes such a call detectable. A missing struct function
  // gets a hint of its own: it is in no bundle, and loads with its type's
  // chunks, so the message says what loads those. Every module has module_info,
  // so when the client has the module, the message says what ships it.
  static #undefinedFunctionHint(functionName, arity, isModuleOnClient) {
    const key = `${functionName}/${arity}`;

    if (Interpreter.#REFLECTION_FUNCTIONS.has(key)) {
      return "A reflection function (__changeset__/0, __schema__/1, __schema__/2) that client code calls on a module it does not name, such as mod.__changeset__(), is bundled only for the types the page can see; a call through apply/3 with a function name known only at runtime is not detected.";
    }

    if (Interpreter.#STRUCT_FUNCTIONS.has(key)) {
      return "The browser has an entity type's __struct__ functions from the data model, and loads another struct type's when a struct of the type or the type's module reaches it from the server, or when the page's client code names the type. It loads none for a module that client code builds from a string.";
    }

    if (key === "module_info/0" && isModuleOnClient) {
      return "A module's module_info/0 is bundled only when client code names the module in the call, such as MyModule.module_info().";
    }

    if (key === "module_info/1" && isModuleOnClient) {
      return "A module's module_info/1 is bundled only when client code names the module in the call, such as MyModule.module_info(:exports) or MyModule.__info__(:attributes).";
    }

    return null;
  }

  // Updates what waiting code calls for a compiled function that was just defined. Waiting code
  // calls an Elixir module's function as "<fun>@async/<arity>" directly, so an exported function of
  // an Elixir module is registered there too. Other waiting code falls back to the function itself
  // (see waitingFunction()), so for the rest only a stale copy is dropped.
  static #updateCompiledWaitingVersion(
    moduleProxy,
    moduleExName,
    functionName,
    arity,
    fun,
    isExported,
  ) {
    if (isExported && Interpreter.#isElixirModuleName(moduleExName)) {
      Interpreter.#setWaitingVersion(moduleProxy, functionName, arity, fun);
    } else {
      Interpreter.#dropStaleCopy(moduleProxy, functionName, arity);
    }
  }
}

const $ = Interpreter;

// The mode it passes to the step is whether numbers compare exactly. Only keys are sorted, always
// exactly.
const comparer = createTermComparer(Interpreter._compareStep);

// Runs an equality step on terms nested deeper than the JS stack allows. A pair that the step puts
// off counts as equal for now, and is checked here later, in walk order.
function areEqual(left, right, step) {
  try {
    if (!step(left, right, 0)) return false;

    return deferredPairs.length === 0 || areDeferredPairsEqual(step);
  } finally {
    if (deferredPairs.length > 0) deferredPairs.length = 0;
  }
}

function areDeferredPairsEqual(step) {
  // The pairs left to check, the right term before the left one, with the next pair at the end
  const pending = [];

  for (;;) {
    while (deferredPairs.length > 0) pending.push(deferredPairs.pop());
    if (pending.length === 0) return true;

    if (!step(pending.pop(), pending.pop(), 0)) return false;
  }
}

// Once a pair is put off, the containers after it are put off too. That pair may differ, and going on
// past it could take forever: terms that hold the same nested term many times have far more pairs
// than the walk up to the first difference goes through. Other terms are cheap to check right away.
function mustDeferEquality(type, depth) {
  return (
    (depth === MAX_DEPTH || deferredPairs.length > 0) &&
    CONTAINER_TYPES.has(type)
  );
}
