"use strict";

import ActionLock from "./action_lock.mjs";
import Bitstring from "./bitstring.mjs";
import CallStack from "./erts/call_stack.mjs";
import createTermComparer from "./term_comparer.mjs";
import DeepWalk, {MAX_DEPTH} from "./deep_walk.mjs";
import ERTS from "./erts.mjs";
import ErlangTermPrinter from "./erlang_term_printer.mjs";
import FlatMap from "./persistent_map/flat_map.mjs";
import HologramBoxedError from "./errors/boxed_error.mjs";
import HologramInterpreterError from "./errors/interpreter_error.mjs";
import LiteralSet from "./literal_set.mjs";
import NodeTable from "./erts/node_table.mjs";
import PerformanceTimer from "./performance_timer.mjs";
import ProcessExit from "./errors/process_exit.mjs";
import ScriptEvaluator from "./script_evaluator.mjs";
import StringOrder from "./string_order.mjs";
import Type from "./type.mjs";
import Utils from "./utils.mjs";

// Sentinel returned by the rescue/catch clause evaluators when no clause matched.
// A unique value (not false/null) so that a clause body returning a falsy Elixir
// term (nil/false) is never mistaken for "no clause matched".
const NO_MATCH = Symbol("NO_MATCH");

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

// Atoms whose names match render without asking Elixir how to - see #inspectAtomAs().
// ALIAS_REGEX mirrors Macro's valid_alias?/1: "Elixir" followed by dot-separated segments,
// each starting with an uppercase letter.
const ALIAS_REGEX = /^Elixir(\.[A-Z][a-zA-Z0-9_]*)*$/;
const ATOM_IDENTIFIER_REGEX = /^[a-z_][a-zA-Z0-9_]*[?!]?$/;

const ATOM_FAST_PATHS = {
  key: (name) => `${name}:`,
  literal: (name) => `:${name}`,
  remote_call: (name) => name,
};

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

export default class Interpreter {
  // The lambda of a compiled fun restored before its code was there. Calling the fun looks the code
  // up (see canCallFun()).
  static PENDING_LAMBDA = Symbol("pending lambda");

  // The digest of the script whose functions are being defined, null outside one (see
  // ScriptRegistry.defineLoaded()). A waiting copy remembers the script it came from.
  static definingScriptDigest = null;

  // The lambdas of compiled funs, as a Map of module atom text to a Map of module version to a Map
  // of index to entry (see defineCompiledLambda() and #lambdaVersion()).
  static #compiledLambdas = new Map();

  // Clause heads keyed by "Module.function/arity": those of manually ported functions, registered
  // when they are defined, and those of transpiled functions, registered when one raises
  // function_clause (see raiseFunctionClauseError()).
  static #functionClauseHeads = {};

  // The proxies a call to a module the client doesn't have reads its functions from, by the
  // module's atom text (see missingModule()).
  static #missingModules = new Map();

  // The prototype of every module proxy, including a missing module's (see missingModule()). A
  // function that exists is the module proxy's own property, so it's read without this handler,
  // which only a missing key reaches. All modules share it, since the module proxy the key was read
  // from comes as the receiver.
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

        // A missing function raises when it's called, not when it's read, so the raise carries the
        // args, which are evaluated before it, as on the BEAM. A waiting call names the function the
        // way the plain call does.
        if (
          separatorIndex >= 0 &&
          /^\d+$/.test(functionArityStr.slice(separatorIndex + 1))
        ) {
          const functionName = functionArityStr
            .slice(0, separatorIndex)
            .replace(/@async$/, "");

          const raiseUndefined = (...args) =>
            Interpreter.raiseUndefinedFunctionError(
              moduleProxy.__exModule__,
              functionName,
              args,
            );

          // Pausable code enters a function through its entry block, with the args in the registers
          // (see definePausableFunction()).
          const arity = Number(functionArityStr.slice(separatorIndex + 1));

          raiseUndefined.entry = () =>
            raiseUndefined(...Interpreter.scheduler().state.x.slice(0, arity));

          return raiseUndefined;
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

  // The native record definitions compiled modules register, as a Map of module atom text to a Map
  // of record name atom text to entry (see defineNativeRecord()). Nested rather than keyed by one
  // joined string, since atom text can hold any separator.
  static #nativeRecords = new Map();

  // For each module proxy, the digests of the scripts that defined a waiting copy of each of its
  // functions, by the copy's key, with null for a copy defined outside a script, like the
  // runtime's. A page script holds only the copies its own waiting code reaches, so another page's
  // plain definition of a function must not take the copy a page loaded earlier still calls, and
  // every script that defined a copy still holds a page that may call it (see #setWaitingVersion()).
  static #copyScripts = new WeakMap();

  // The digests of the scripts whose copies a plain definition replaces again: a live reload
  // rebuilt their pages, so their copies can be stale (see releaseScriptCopies()).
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
    null,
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
  // asyncApply(): raises badarg for invalid args, and leaves on the call stack the frames the BEAM
  // shows. Runs inside the frame of apply/3.
  static prepareApply(module, fun, args) {
    // The BEAM shows no frame of apply's own once it has called the function,
    // but keeps the caller's when apply fails, even after a tail call.
    if (!Type.isAtom(module) || !Type.isAtom(fun) || !Type.isProperList(args)) {
      CallStack.revealApplyCaller(true);

      Interpreter.raiseBifError("badarg", "erlang", "apply", [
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
  // the raw trace, the way rescue clauses see it.
  // Deps: [Exception.blame/3]
  static blameError(reason, stacktrace = Type.list()) {
    const result = Elixir_Exception["blame/3"](
      Type.atom("error"),
      reason,
      stacktrace,
    );

    return Interpreter.#addUndefinedFunctionHint(
      reason,
      Type.tupleGet(result, 0),
    );
  }

  // All the frames an error carries, boxed, for the reports a developer reads.
  // Code gets the ones of boxStacktrace() instead.
  static boxFullStacktrace(error) {
    return Type.isList(error.stacktrace)
      ? error.stacktrace
      : Type.list(error.stacktrace.map(CallStack.boxFrame));
  }

  // The stacktrace an error carries, boxed, as code gets it on the BEAM, which
  // limits its depth (see CallStack.boxFrames()). An error raised through
  // :erlang.raise/3 already carries a boxed and limited one, one raised any
  // other way carries the shadow call stack's own frames.
  static boxStacktrace(error) {
    return Type.isList(error.stacktrace)
      ? error.stacktrace
      : CallStack.boxFrames(error.stacktrace);
  }

  // Takes the error a compiled function's catch block or an interpreted try caught, before its
  // handler runs. The error's trace shares the call stack's frames, and the catching function's
  // frame is still live: the calls its handler makes move the frame's line, which would change the
  // trace a rethrow, build_stacktrace or __STACKTRACE__ gives, and the error's report. So that
  // frame is replaced in the trace by a copy of it as it is now.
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
    const {module, stacktrace, vars} = data;
    const context = {module: null, stacktrace: null, vars: {}};

    if (module) {
      context.module = Type.isAlias(module) ? module : Type.alias(module);
    }

    if (stacktrace) {
      context.stacktrace = stacktrace;
    }

    if (vars) {
      context.vars = vars;
    }

    return context;
  }

  // Builds the capture of a named function, &module.functionName/arity: one clause taking the
  // arity's worth of arguments and calling the function with them. The module and the function
  // name are boxed atoms, the arity a number.
  static buildFunctionCapture(module, functionName, arity) {
    const paramNames = Array.from(
      {length: arity},
      (_elem, index) => `$${index + 1}`,
    );

    const clauses = [
      {
        params: (_context) =>
          paramNames.map((name) => Type.variablePattern(name)),
        guards: [],
        body: (context) => {
          const args = Type.list(paramNames.map((name) => context.vars[name]));

          return Interpreter.callNamedFunction(
            module,
            functionName,
            args,
            context,
          );
        },
      },
    ];

    return Type.functionCapture(
      Type.capturedModuleName(module),
      Type.atomToString(functionName),
      arity,
      clauses,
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
  // each time Hologram.Compiler.Encoder's implementation changes.
  static callAnonymousFunction(fun, argsArray) {
    if (!Interpreter.canCallFun(fun, argsArray)) {
      Interpreter.raiseFunCallError(fun, argsArray);
    }

    return Interpreter.#callCheckedFun(fun, argsArray);
  }

  // The callAnonymousFunction() waiting code makes. A closure built in waiting code runs its
  // waiting body (asyncClauses), one built elsewhere its only body. A capture of a named function
  // calls that function's waiting version, so it needs no waiting body of its own. The caller
  // awaits the result.
  static asyncCallAnonymousFunction(fun, argsArray) {
    if (!Interpreter.canCallFun(fun, argsArray)) {
      Interpreter.raiseFunCallError(fun, argsArray);
    }

    // A compiled fun made in waiting code runs its lambda's waiting copy, one made elsewhere its
    // only lambda.
    if (fun.lambda !== null) {
      return Interpreter.#callCompiledFun(fun, argsArray, true);
    }

    // A capture of a function the client doesn't have, like a server-only one, runs its own body,
    // which raises what the capture raises outside waiting code.
    if (fun.capturedModule !== null) {
      const module = fun.capturedModule.startsWith(":")
        ? Type.atom(fun.capturedModule.slice(1))
        : Type.alias(fun.capturedModule);

      const moduleProxy = Interpreter.moduleProxy(module);

      if (
        typeof moduleProxy !== "undefined" &&
        `${fun.capturedFunction}/${fun.arity}` in moduleProxy
      ) {
        return Interpreter.asyncCallNamedFunction(
          module,
          Type.atom(fun.capturedFunction),
          Type.list(argsArray),
          fun.context,
        );
      }
    }

    return Interpreter.#callAnonymousFunctionClauses(
      fun,
      fun.asyncClauses ?? fun.clauses,
      argsArray,
    );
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
    const result = Interpreter.#callCheckedFun(fun, argsArray);

    if (result instanceof Promise) {
      Interpreter.raiseCallbackCantWaitError(result, fun, caller, mark);
    }

    return result;
  }

  // The callAnonymousFunction() of a fun that canCallFun() accepted with the args.
  static #callCheckedFun(fun, argsArray) {
    // A compiled fun's lambda pushes its own frame.
    if (fun.lambda !== null) {
      return Interpreter.#callCompiledFun(fun, argsArray);
    }

    return Interpreter.#callAnonymousFunctionClauses(
      fun,
      fun.clauses,
      argsArray,
    );
  }

  // Calls the lambda of a compiled fun that canCallFun() accepted, or its waiting copy when waiting
  // is true and the fun has one. One still pending has no code on the page, which the BEAM finds
  // out only once the fun is called.
  static #callCompiledFun(fun, argsArray, waiting = false) {
    if (fun.lambda === Interpreter.PENDING_LAMBDA) {
      Interpreter.#raiseUndefinedFunError(fun, argsArray);
    }

    const lambda = waiting ? (fun.asyncLambda ?? fun.lambda) : fun.lambda;

    return lambda(...argsArray, ...fun.env);
  }

  // Runs the first of the given clauses of the anonymous function that matches the args, which
  // callAnonymousFunction() and asyncCallAnonymousFunction() have checked the arity of.
  static #callAnonymousFunctionClauses(fun, clauses, argsArray) {
    // A capture of a named function pushes no frame of its own - the call
    // delegates to the named function, whose own dispatch wrapper pushes the
    // frame, matching the BEAM where such a capture IS the named function.
    let popsFrameOnExit =
      globalThis.Hologram.config.stacktraces && fun.capturedModule === null;

    // The BEAM merges a function called right where it's written into the
    // function around it. Its frame is only there for when no clause matches.
    const isMerged = popsFrameOnExit && fun.frameArity === null;

    let frame = null;

    if (popsFrameOnExit) {
      frame = Interpreter.#buildAnonymousFunctionFrame(
        fun.context,
        fun.name,
        fun.frameArity ?? fun.arity,
        null,
      );

      CallStack.push(frame);
    }

    try {
      const args = Type.list(argsArray);

      for (const clause of clauses) {
        const contextClone = Interpreter.cloneContext(fun.context);
        const pattern = Type.list(clause.params(contextClone));

        if (Interpreter.isMatched(pattern, args, contextClone)) {
          Interpreter.updateVarsToMatchedValues(contextClone);

          if (Interpreter.#evaluateGuards(clause.guards, contextClone)) {
            if (isMerged) {
              CallStack.pop();
              popsFrameOnExit = false;

              return Interpreter.#runMergedBody(clause, contextClone);
            }

            // The frame is pushed before clause dispatch, so which line it
            // points at is known only now, once a clause has matched.
            if (frame) {
              frame.line = clause.line ?? null;
            }

            const result = clause.body(contextClone);

            // An async body is still executing when it returns its promise,
            // so the frame pops when the promise settles instead of on
            // return - otherwise every frame below an await would be gone by
            // the time an error is raised there.
            if (popsFrameOnExit && result instanceof Promise) {
              popsFrameOnExit = false;
              return result.finally(() => CallStack.pop());
            }

            return result;
          }
        }
      }

      // No clause matched, so the loop above never recorded a line. The BEAM
      // reports the first clause, which is where the function starts.
      if (frame) {
        frame.line = clauses[0]?.line ?? null;
      }

      Interpreter.raiseFunctionClauseError(
        fun.context.module
          ? Interpreter.moduleExName(fun.context.module)
          : null,
        fun.name,
        fun.arity,
        argsArray,
      );
    } finally {
      if (popsFrameOnExit) {
        CallStack.pop();
      }
    }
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
  // BEAM. When it holds no code for the fun at all, the call is let through and raises undef. That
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

  // callNamedFunction() has no unit tests in interpreter_test.mjs, only:
  // * feature tests in test/features/test/function_calls/local_function_test.exs,
  // * feature tests in test/features/test/function_calls/remote_function_test.exs,
  // * consistency tests in test/elixir/hologram/ex_js_consistency/interpreter_test.exs (call local function section).
  // * consistency tests in test/elixir/hologram/ex_js_consistency/interpreter_test.exs (call remote function section).
  // Unit test maintenance in interpreter_test.mjs would be problematic because tests would need to be updated
  // each time Hologram.Compiler.Encoder's implementation changes.
  static callNamedFunction(module, functionName, args, context) {
    const functionNameStr = Type.atomToString(functionName);
    const argsArray = Type.listToArray(args);
    const arity = argsArray.length;
    const functionArityStr = `${functionNameStr}/${arity}`;

    const moduleProxy = Interpreter.#namedFunctionModuleProxy(
      module,
      functionNameStr,
      argsArray,
      functionArityStr,
      context,
    );

    return moduleProxy[functionArityStr](...argsArray);
  }

  // The callNamedFunction() waiting code makes: the same checks, then the function's waiting
  // version is called - its waiting copy, an alias of the function itself, or an Erlang function's
  // async version - and the function itself when it has none, like a manually ported function or
  // an Erlang function that calls no callbacks. The caller awaits the result.
  static asyncCallNamedFunction(module, functionName, args, context) {
    const functionNameStr = Type.atomToString(functionName);
    const argsArray = Type.listToArray(args);
    const arity = argsArray.length;
    const functionArityStr = `${functionNameStr}/${arity}`;

    const moduleProxy = Interpreter.#namedFunctionModuleProxy(
      module,
      functionNameStr,
      argsArray,
      functionArityStr,
      context,
    );

    const asyncFunctionArityStr = `${functionNameStr}@async/${arity}`;

    return Object.hasOwn(moduleProxy, asyncFunctionArityStr)
      ? moduleProxy[asyncFunctionArityStr](...argsArray)
      : moduleProxy[functionArityStr](...argsArray);
  }

  // SYNC/ASYNC PAIR: When modifying this function, also update asyncCase().
  // case() has no unit tests in interpreter_test.mjs, only feature tests in test/features/test/control_flow/case_test.exs
  // Unit test maintenance in interpreter_test.mjs would be problematic because tests would need to be updated
  // each time Hologram.Compiler.Encoder's implementation changes.
  static case(condition, clauses, context) {
    return Interpreter.#evaluateMatchingClause(
      condition,
      clauses,
      context,
      Interpreter.raiseCaseClauseError,
    );
  }

  // SYNC/ASYNC PAIR: When modifying this function, also update case().
  static async asyncCase(condition, clauses, context) {
    return await Interpreter.#asyncEvaluateMatchingClause(
      condition,
      clauses,
      context,
      Interpreter.raiseCaseClauseError,
    );
  }

  static cloneContext(context) {
    // Use {...obj} instead of Object.assign({}, obj) for shallow copying,
    // see benchmarks here: https://thecodebarbarian.com/object-assign-vs-object-spread.html
    return {
      module: context.module,
      stacktrace: context.stacktrace,
      vars: {...context.vars},
    };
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

  // Returns the entry defineCompiledLambda() registered for the given module (atom text), index and
  // version: {module, name, totalArity, index, oldUniq, lambda, newUniq}, where module is the module
  // atom, or null when there is none. The version is the newUniq (see defineCompiledLambda()), or the
  // oldUniq when newUniq is null, which is how the BEAM finds a fun's code.
  static compiledLambda(module, index, oldUniq, newUniq = null) {
    return (
      Interpreter.#compiledLambdas
        .get(module)
        ?.get(Interpreter.#lambdaVersion(oldUniq, newUniq))
        ?.get(index) ?? null
    );
  }

  // The name is the one the functions that the BEAM makes of the generators have in stacktraces.
  // The compiler gives it only with client stacktraces on, and without it they have no frames.
  // SYNC/ASYNC PAIR: When modifying this function, also update asyncComprehension().
  // Deps: [Enum.into/2, Enum.to_list/1]
  static comprehension(
    qualifiers,
    collectable,
    unique,
    mapper,
    context,
    name = null,
  ) {
    let items = [];

    Interpreter.#walkComprehension(
      qualifiers,
      0,
      Interpreter.#comprehensionContext(context),
      (leafContext) => items.push(mapper(leafContext)),
      name,
    );

    if (unique) {
      items = Utils.uniqWith(items, Interpreter.isStrictlyEqual);
    }

    return Elixir_Enum["into/2"](Type.list(items), collectable);
  }

  // SYNC/ASYNC PAIR: When modifying this function, also update comprehension().
  // Deps: [Enum.into/2, Enum.to_list/1]
  static async asyncComprehension(
    qualifiers,
    collectable,
    unique,
    mapper,
    context,
    name = null,
  ) {
    let items = [];

    await Interpreter.#asyncWalkComprehension(
      qualifiers,
      0,
      Interpreter.#comprehensionContext(context),
      async (leafContext) => items.push(await mapper(leafContext)),
      name,
    );

    if (unique) {
      items = Utils.uniqWith(items, Interpreter.isStrictlyEqual);
    }

    return Elixir_Enum["into/2"](Type.list(items), collectable);
  }

  // SYNC/ASYNC PAIR: When modifying this function, also update asyncComprehensionReduce().
  // Deps: [Enum.to_list/1]
  static comprehensionReduce(
    qualifiers,
    initialValue,
    clauses,
    context,
    name = null,
  ) {
    let acc = initialValue;

    Interpreter.#walkComprehension(
      qualifiers,
      0,
      Interpreter.#comprehensionContext(context),
      (leafContext) => {
        acc = Interpreter.#evaluateMatchingClause(
          acc,
          clauses,
          leafContext,
          Interpreter.raiseCaseClauseError,
        );
      },
      name,
    );

    return acc;
  }

  // SYNC/ASYNC PAIR: When modifying this function, also update comprehensionReduce().
  // Deps: [Enum.to_list/1]
  static async asyncComprehensionReduce(
    qualifiers,
    initialValue,
    clauses,
    context,
    name = null,
  ) {
    let acc = initialValue;

    await Interpreter.#asyncWalkComprehension(
      qualifiers,
      0,
      Interpreter.#comprehensionContext(context),
      async (leafContext) => {
        acc = await Interpreter.#asyncEvaluateMatchingClause(
          acc,
          clauses,
          leafContext,
          Interpreter.raiseCaseClauseError,
        );
      },
      name,
    );

    return acc;
  }

  // SYNC/ASYNC PAIR: When modifying this function, also update asyncCond().
  // cond() has no unit tests in interpreter_test.mjs, only feature tests in test/features/test/control_flow/cond_test.exs
  // Unit test maintenance in interpreter_test.mjs would be problematic because tests would need to be updated
  // each time Hologram.Compiler.Encoder's implementation changes.
  static cond(clauses, context) {
    for (const clause of clauses) {
      const contextClone = Interpreter.cloneContext(context);

      if (Type.isTruthy(clause.condition(contextClone))) {
        Interpreter.updateVarsToMatchedValues(contextClone);
        return clause.body(contextClone);
      }
    }

    Interpreter.#raiseCondClauseError();
  }

  // SYNC/ASYNC PAIR: When modifying this function, also update cond().
  static async asyncCond(clauses, context) {
    for (const clause of clauses) {
      const contextClone = Interpreter.cloneContext(context);

      if (Type.isTruthy(await clause.condition(contextClone))) {
        Interpreter.updateVarsToMatchedValues(contextClone);
        return await clause.body(contextClone);
      }
    }

    Interpreter.#raiseCondClauseError();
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
    const entry = Interpreter.nativeRecordEntry(module, name);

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

    if (missingIndex !== -1) {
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
        null,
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
    let moduleVersions = Interpreter.#compiledLambdas.get(module);

    if (moduleVersions === undefined) {
      moduleVersions = new Map();
      Interpreter.#compiledLambdas.set(module, moduleVersions);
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

  static defineElixirFunction(
    moduleExName,
    functionName,
    arity,
    visibility,
    clauses,
  ) {
    const moduleJsName = Interpreter.moduleJsName("Elixir." + moduleExName);

    Interpreter.maybeInitModuleProxy(moduleExName, moduleJsName);
    Type.atom(functionName);

    const moduleProxy = globalThis[moduleJsName];

    const fun = Interpreter.#buildElixirFunction(
      moduleExName,
      functionName,
      arity,
      visibility,
      clauses,
      ERTS.moduleMetadata[moduleExName]?.file ?? null,
    );

    moduleProxy[`${functionName}/${arity}`] = fun;

    // Waiting code calls every Elixir function but the manually ported ones through
    // "<fun>@async/<arity>", so the function is registered there too. A function in the copy set
    // has its waiting copy defined right after it, which replaces this alias.
    Interpreter.#setWaitingVersion(moduleProxy, functionName, arity, fun);

    if (visibility === "public") {
      moduleProxy.__exports__.add(`${functionName}/${arity}`);
    }
  }

  // Registers the waiting copy of an Elixir function, the one waiting code calls, whose calls
  // wait for what they call (see Hologram.Compiler.CallGraph.list_async_copy_mfas/2). It's keyed
  // "<fun>@async/<arity>" next to the function, frames and errors name the function itself, and
  // it isn't exported, so apply/3 and function_exported?/3 see only the function, as on the
  // server.
  static defineElixirFunctionCopy(
    moduleExName,
    functionName,
    arity,
    visibility,
    clauses,
  ) {
    const moduleJsName = Interpreter.moduleJsName("Elixir." + moduleExName);

    Interpreter.maybeInitModuleProxy(moduleExName, moduleJsName);
    Type.atom(functionName);

    const copy = Interpreter.#buildElixirFunction(
      moduleExName,
      functionName,
      arity,
      visibility,
      clauses,
      ERTS.moduleMetadata[moduleExName]?.file ?? null,
    );

    Interpreter.#putCopy(globalThis[moduleJsName], functionName, arity, copy);
  }

  // Lets plain definitions replace again the waiting copies the script with the given digest
  // defined. Called for a page a live reload rebuilt while this tab stays on another page: its
  // copies can be stale, as the function may have changed or left the copy set, and a page that
  // still calls one was rebuilt with it, so it is loaded afresh when visited again.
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
      null,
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
      null,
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
    const key = `${moduleExName}.${functionName}/${arity}`;

    Interpreter.#functionClauseHeads[key] = {visibility, clauses: clauseHeads};
  }

  static defineManuallyPortedFunction(
    moduleExName,
    functionArityStr,
    visibility,
    fun,
  ) {
    const moduleJsName = Interpreter.moduleJsName("Elixir." + moduleExName);

    // The arity separator is the last slash - operator function names such as
    // "..//" contain slashes of their own.
    const separatorIndex = functionArityStr.lastIndexOf("/");
    const functionName = functionArityStr.slice(0, separatorIndex);
    const arity = Number(functionArityStr.slice(separatorIndex + 1));

    Interpreter.maybeInitModuleProxy(moduleExName, moduleJsName);
    Type.atom(functionName);

    const wrapper = Interpreter.#buildFrameTrackingWrapper(
      moduleExName,
      false,
      functionName,
      arity,
      null,
      fun,
    );

    globalThis[moduleJsName][functionArityStr] = wrapper;

    // Waiting code calls a manually ported function by its plain key, but a function defined here
    // that the compiler also encodes, like an entity type's __struct__/1, is called by its waiting
    // one.
    Interpreter.#setWaitingVersion(
      globalThis[moduleJsName],
      functionName,
      arity,
      wrapper,
    );

    if (visibility === "public") {
      globalThis[moduleJsName].__exports__.add(functionArityStr);
    }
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

    let moduleRecords = Interpreter.#nativeRecords.get(module);

    if (moduleRecords === undefined) {
      moduleRecords = new Map();
      Interpreter.#nativeRecords.set(module, moduleRecords);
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

    // Waiting code made from Elixir source calls "<fun>@async/<arity>" directly. The stub is on the
    // module proxy whether the function is exported or not, so it's always registered there too.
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
  // Client stacktraces are read here, once, and not on each call, which would make calls slower. So
  // Hologram.config and ERTS.scheduler have to be set before the functions are defined.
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

  // The dotOperator() waiting code makes: a module's function is called through its waiting
  // version when it has one. The caller awaits the result.
  // Deps: [:maps.get/2]
  static asyncDotOperator(left, right) {
    if (Interpreter.#isDotOperatorModule(left)) {
      const moduleProxy = Interpreter.#dotOperatorModuleProxy(left);
      const functionNameStr = Type.atomToString(right);
      const asyncFunctionArityStr = `${functionNameStr}@async/0`;

      return Object.hasOwn(moduleProxy, asyncFunctionArityStr)
        ? moduleProxy[asyncFunctionArityStr]()
        : moduleProxy[`${functionNameStr}/0`]();
    }

    return Erlang_Maps["get/2"](right, left);
  }

  // Runs JavaScript code given as a string, with context, Type and Interpreter in scope. The code
  // is compiled through a script element rather than eval() or new Function(), so it runs under a
  // Content Security Policy without 'unsafe-eval' (see ScriptEvaluator).
  static evaluateJavaScriptCode(code) {
    const context = Interpreter.buildContext();
    const fun = ScriptEvaluator.compile(code);

    return fun(context, Type, Interpreter);
  }

  static evaluateJavaScriptExpression(expr) {
    return Interpreter.evaluateJavaScriptCode(`return (${expr});`);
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
    const key = `${moduleExName}.${functionName}/${arity}`;

    return Interpreter.#functionClauseHeads[key] ?? null;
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

  // TODO: use String.Chars (to_string/1) protocol for structs
  // TODO: implement opts param
  static inspect(term, opts = Type.keywordList()) {
    switch (Type.typeOf(term)) {
      case "list":
      case "map":
      case "tuple":
        return DeepWalk.fold(
          term,
          (nested, depth, results) =>
            Interpreter._inspectStep(nested, depth, results, opts),
          Interpreter.#inspectedChildrenOf,
        );

      // The other terms have nothing to walk, so they're spared its cost
      default:
        return Interpreter._inspectStep(term, 0, null, opts);
    }
  }

  // Renders an atom's name in one of the three formats it takes in source: as a
  // literal (:foo), as a key (foo:) or as the name of a remote call (foo).
  // A name that is a plain ASCII identifier renders as it stands, which is what
  // most atoms are - a map key, a struct field, a function name. Every other
  // name is rendered by Macro.inspect_atom/3, the code the server renders atoms
  // with, so what needs quoting is decided there rather than guessed at here.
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
    return Interpreter.matchOperator(right, left, context, false) !== false;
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

  // A set of the literal terms the given function returns. The function runs
  // once, on the set's first lookup.
  static literalSet(build) {
    return new LiteralSet(build);
  }

  // Updates keys the map already has, which is what %{map | key: value} does,
  // and %Struct{struct | key: value} too, since the BEAM checks no struct
  // there (as of Elixir 1.20). pairs is an array of [key, value] pairs in
  // source order - all of them evaluated already, as the BEAM does before
  // checking the map. The errors carry the BEAM's raw reasons, {:badmap, term}
  // and {:badkey, key}, which catch clauses match and which normalize to
  // BadMapError and KeyError. A missing key raises for the first in source
  // order, and a later duplicate key wins. The update has no frame of its own,
  // so the error is attributed to the function it sits in, on the given line.
  static mapUpdateOperator(map, pairs, line) {
    if (!Type.isMap(map)) {
      Interpreter.#raiseOnLine(line, () => {
        throw new HologramBoxedError(
          Interpreter.#boxErrorReason(["badmap", map]),
        );
      });
    }

    for (const [key, _value] of pairs) {
      if (!Type.mapHas(map, key)) {
        Interpreter.#raiseOnLine(line, () => {
          throw new HologramBoxedError(
            Interpreter.#boxErrorReason(["badkey", key]),
          );
        });
      }
    }

    return Type.mapMerge(map, Type.map(pairs));
  }

  // context.vars.__matched__ keeps track of already pattern matched variables,
  // which enables to fail pattern matching if the variables with the same name
  // are being pattern matched to different values
  // and to update the var values after pattern matching is finished.
  //
  // right param is before left param, because we need the right arg evaluated before left arg.
  static matchOperator(right, left, context, raiseMatchError = true) {
    if (!context.vars.__matched__) {
      context.vars.__matched__ = {};
    }

    if (Type.isMatchPattern(left)) {
      // The term has to hold against both sides, so a side that doesn't hold
      // fails the whole match, even where failing is answered rather than raised.
      const result = Interpreter.matchOperator(
        right,
        left.right,
        context,
        raiseMatchError,
      );

      if (result === false) {
        return false;
      }

      return Interpreter.matchOperator(
        right,
        left.left,
        context,
        raiseMatchError,
      );
    }

    if (Type.isMatchPlaceholder(left)) {
      return right;
    }

    if (Type.isVariablePattern(left)) {
      return Interpreter.#matchVariablePattern(
        right,
        left,
        context,
        raiseMatchError,
      );
    }

    if (Type.isConsPattern(left)) {
      return Interpreter.#matchConsPattern(
        right,
        left,
        context,
        raiseMatchError,
      );
    }

    if (Type.isBitstringPattern(left)) {
      return Interpreter.#matchBitstringPattern(
        right,
        left,
        context,
        raiseMatchError,
      );
    }

    if (Type.typeOf(left) !== Type.typeOf(right)) {
      return $.#handleMatchFail(right, raiseMatchError);
    }

    if (Type.isList(left) || Type.isTuple(left)) {
      return Interpreter.#matchListOrTuple(
        right,
        left,
        context,
        raiseMatchError,
      );
    }

    if (Type.isMap(left)) {
      return Interpreter.#matchMap(right, left, context, raiseMatchError);
    }

    if (!Interpreter.isStrictlyEqual(left, right)) {
      return $.#handleMatchFail(right, raiseMatchError);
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
  // call raises undef with its args, as on the BEAM. The proxy never becomes the module's global,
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

  // Based on: Hologram.Compiler.Encoder.encode_as_class_name/1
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

  // Returns the entry defineNativeRecord() registered for the given module and record name (atom
  // texts), or undefined when there is none.
  static nativeRecordEntry(module, name) {
    return Interpreter.#nativeRecords.get(module)?.get(name);
  }

  // Turns an :error reason into its exception struct, mirroring Elixir's
  // Exception.normalize/3: a struct passes through unchanged, while a bare
  // term (e.g. :badarg) becomes an ArgumentError/ErlangError/... struct. The
  // boxed stacktrace feeds error_info-based message derivation, which reads
  // the raising frame's args and error_info.
  // Deps: [Exception.normalize/3]
  static normalizeError(reason, stacktrace = Type.list()) {
    const struct = Elixir_Exception["normalize/3"](
      Type.atom("error"),
      reason,
      stacktrace,
    );

    return Interpreter.#addUndefinedFunctionHint(reason, struct);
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

  static raiseBadMapError(term) {
    Interpreter.#raiseFromRunningFunction(["badmap", term]);
  }

  // Raises the reason attributed the way OTP BIFs report it: the raising
  // frame carries the given identity, the boxed args, and an error_info
  // entry naming the format module. The identity is supplied statically at
  // the raise site, so the frame is present in every environment. It stands
  // in place of the port function's own dispatch frame - the BEAM shows the
  // BIF frame, not both - which also lets it carry a different identity
  // (e.g. :maps.get/2 reporting as :erlang.map_get/2).
  // To keep raise sites small, the reason is given unboxed and args is a
  // plain array of boxed terms. A non-null cause is an unboxed atom or a
  // boxed term planted as the error_info map's cause entry, refining the
  // formatter's diagnosis the way OTP raise sites do (e.g. :binary.replace/4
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

  static raiseCaseClauseError(term) {
    Interpreter.#raiseFieldBearingError("CaseClauseError", [
      [Type.atom("term"), term],
    ]);
  }

  static raiseCompileError(message) {
    Interpreter.raiseError("CompileError", message);
  }

  // Deps: [:erlang.error/1]
  static raiseError(aliasStr, message) {
    const errorStruct = Type.errorStruct(aliasStr, message);
    Erlang["error/1"](errorStruct);
  }

  // Raises a throw or an exit from throw/1 or exit/1, whose kind is also the
  // function's name. The BEAM shows no frame of theirs, so the trace starts at
  // their caller.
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

  // Raises function_clause from a ported or transpiled function, as the BEAM
  // does: the raw reason is the atom, which catch clauses match and which
  // normalizes to a FunctionClauseError with nil args for rescue. The raising
  // frame carries the given identity with the args (the BEAM puts the failed
  // call's args in the raising frame), or the bare arity when the server-side
  // args are not representable on the client. It stands in place of the port
  // function's own dispatch frame, which also lets it carry a different
  // identity (e.g. :lists.map/2 reporting :lists.map_1/2). A capitalized module
  // names an Elixir module and becomes an alias, like in CallStack.boxFrame().
  // The error report gets the args and the attempted clauses back from
  // FunctionClauseError.blame/2, which reads the args from the raising frame
  // and the clause heads registered under its identity. Heads given here are
  // registered under it first, so a later raise of the caught reason with its
  // stacktrace finds them too. The caller is the one of #raiseInPlaceOfOwnFrame().
  static raiseFunctionClauseError(
    module,
    functionName,
    arity,
    args = null,
    clauseHeads = null,
    caller = null,
  ) {
    if (clauseHeads !== null && args !== null) {
      const key = `${module}.${functionName}/${arity}`;
      Interpreter.#functionClauseHeads[key] = clauseHeads;
    }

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

  // For the port of erlang:hibernate/3, as a process can't sleep in code that can't pause.
  static raiseHibernateWouldWait() {
    throw new HologramInterpreterError(
      ":erlang.hibernate/3 can't make the process sleep here, because it was called from code that can't pause",
    );
  }

  static raiseMatchError(term) {
    Interpreter.#raiseFieldBearingError("MatchError", [
      [Type.atom("term"), term],
    ]);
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
    const module = Interpreter.inspect(Type.atom(moduleExName));
    const forCase = unportedCase === null ? "" : ` for ${unportedCase}`;

    const message =
      `Function ${module}.${functionName}/${arity} is not yet ported${forCase}.\n` +
      `  * Check implementation status: https://hologram.page/reference/client-runtime\n` +
      `  * If the function is not marked 'in progress' and is critical for your project, you may request it here: https://github.com/bartblast/hologram/issues`;

    throw new HologramInterpreterError(message);
  }

  // For compiled receive: called when no message matches and the process would have to wait for one
  // (the wait instruction, and wait_timeout when there is time left to wait). A pausable function makes
  // its process wait instead of running a wait, so only plain code and waiting copies call it for one.
  // TODO: in #2304, remove this with the waiting copies.
  static raiseReceiveWouldWait() {
    // The next receive has to start at the first message.
    Interpreter.receiveReset();

    throw new HologramInterpreterError(
      "receive has no matching message and would have to wait, which compiled code can't do yet",
    );
  }

  // Raises in place of a call to a function that runs only on the server, which
  // no bundle defines (see Hologram.Compiler.CallGraph.server_only_mfas/0). The
  // caller is the Module.function/arity text of the function making the call,
  // named in the message because client stacktraces may be off.
  static raiseServerOnlyCallError(module, functionName, args, caller) {
    const arity = args.length;
    const callee = `${Interpreter.inspect(module)}.${functionName}/${arity}`;
    const message = `${caller} calls ${callee}, which runs only on the server, so the browser can't run it. Call it from a command or a job instead, and send the client what it needs through an action.`;

    Interpreter.#raiseFieldBearingError("UndefinedFunctionError", [
      [Type.atom("arity"), Type.integer(arity)],
      [Type.atom("function"), Type.atom(functionName)],
      [Type.atom("message"), Type.bitstring(message)],
      [Type.atom("module"), module],
      [Type.atom("reason"), Type.atom("function not exported")],
    ]);
  }

  static raiseTryClauseError(term) {
    Interpreter.#raiseFieldBearingError("TryClauseError", [
      [Type.atom("term"), term],
    ]);
  }

  // Raises undef, the BEAM's reason for a call to a function that isn't there, which catch clauses
  // match and which normalizes to UndefinedFunctionError for rescue. args is a JS array of terms.
  // The missing function never ran, so its frame, carrying the args as on the BEAM, goes in front
  // of its caller's, and a caller that tail-called it stays hidden. The struct's message/1 works
  // out why the call failed by asking whether the module exports module_info/0, which a module the
  // client has does, while one it doesn't have gives "is not available" (see
  // :erlang.function_exported/3). The hint a missing reflection or struct function gets is added
  // when the struct is derived (see #addUndefinedFunctionHint()).
  static raiseUndefinedFunctionError(module, functionName, args) {
    const error = HologramBoxedError.underived(Type.atom("undef"));

    const raisingFrame = {
      module: Type.atomToString(module),
      moduleIsAtom: true,
      function: functionName,
      arityOrArgs: Type.list(args),
      file: null,
      line: null,
      errorInfo: null,
    };

    error.stacktrace = [raisingFrame, ...error.stacktrace];

    // The UndefinedFunctionError the reason normalizes to is built from the
    // raising frame, so it's derived only now that the stacktrace has it.
    error.rederive();

    throw error;
  }

  static raiseWithClauseError(term) {
    Interpreter.#raiseFieldBearingError("WithClauseError", [
      [Type.atom("term"), term],
    ]);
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
  // TODO: in #2304, remove this with the waiting copies.
  static receiveWaitTimeout(term) {
    if (Interpreter.receiveTimeout(term) !== 0) {
      Interpreter.raiseReceiveWouldWait();
    }
  }

  static registerJsBindings(bindingsMap) {
    for (const [moduleExName, bindings] of Object.entries(bindingsMap)) {
      const moduleJsName = Interpreter.moduleJsName("Elixir." + moduleExName);
      Interpreter.maybeInitModuleProxy(moduleExName, moduleJsName);

      const jsBindings = globalThis[moduleJsName].__jsBindings__;

      for (const [alias, value] of Object.entries(bindings)) {
        jsBindings.set(alias, value);
      }
    }
  }

  // Derives the error message through the transpiled Exception.message/1 -
  // the same code the server runs - so exceptions with derived messages
  // (message/1 callbacks) produce identical text on both sides.
  // Deps: [Exception.message/1]
  static resolveErrorMessage(struct) {
    return Bitstring.toText(Elixir_Exception["message/1"](struct));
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

  // Records where execution has reached in the function currently running, so
  // its frame reports the line of the call being made rather than the line the
  // function started at - which is how the BEAM records it. The compiler emits
  // a call to this before each call it encodes, under the stacktraces flag. It
  // also clears the site that a failed apply left on the frame.
  static setFrameLine(line) {
    const frame = CallStack.peek();

    if (frame) {
      frame.line = line;

      if (frame.site) {
        frame.site = 0;
      }
    }
  }

  // Like setFrameLine(), but also records the source file, for code compiled
  // from BEAM bytecode, whose functions are registered without a file and can
  // have lines in other files (an included header). The site tells apart the
  // calls of the function on the same line. The file and line are null for a
  // call without a line, which the BEAM shows without a location.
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
  // frame of their own. The line is the operator's, which is the line the BEAM
  // reports the error on.
  static toBoolean(term, line) {
    if (Type.isAtom(term)) {
      const atomStr = Type.atomToString(term);

      if (atomStr === "true") return true;
      if (atomStr === "false") return false;
    }

    Interpreter.#raiseOnLine(line, () => {
      throw new HologramBoxedError(
        Interpreter.#boxErrorReason(["badarg", term]),
      );
    });
  }

  // SYNC/ASYNC PAIR: When modifying this function, also update asyncTry().
  // Only this one turns the deferring flag on (see HologramBoxedError), so that an error caught here
  // doesn't build its report. asyncTry() can't, as the flag must never stay on across an await.
  static try(
    body,
    rescueClauses,
    catchClauses,
    elseClauses,
    afterBlock,
    context,
  ) {
    const previousDeferring = HologramBoxedError.deferring;
    HologramBoxedError.deferring = true;

    try {
      let isProcessEnding = false;

      try {
        let bodyResult;

        try {
          bodyResult = body(Interpreter.cloneContext(context));
        } catch (error) {
          // Only boxed Elixir failures participate in rescue/catch matching;
          // native JS errors and HologramInterpreterError re-propagate.
          if (!(error instanceof HologramBoxedError)) {
            throw error;
          }

          Interpreter.catchError(error);

          const rescued = Interpreter.#evaluateRescueClauses(
            rescueClauses,
            error,
            context,
          );

          if (rescued !== NO_MATCH) {
            return rescued;
          }

          const caught = Interpreter.#evaluateCatchClauses(
            catchClauses,
            error,
            context,
          );

          if (caught !== NO_MATCH) {
            return caught;
          }

          // No clause matched - re-propagate the original failure.
          throw error;
        }

        if (elseClauses.length === 0) {
          return bodyResult;
        }

        // The do block succeeded - match its result against the else clauses,
        // raising TryClauseError if none match. Evaluated outside the inner catch,
        // so a failure here is not re-caught by this try (but after still runs).
        return Interpreter.#evaluateMatchingClause(
          bodyResult,
          elseClauses,
          context,
          Interpreter.raiseTryClauseError,
        );
      } catch (error) {
        isProcessEnding = ProcessExit.is(error);

        // The error may come from a clause, and the after block moves the line of the live frame too.
        if (HologramBoxedError.is(error)) {
          Interpreter.catchError(error);
        }

        throw error;
      } finally {
        // The after block always runs (on success, handled failure, or
        // re-propagated failure) and never changes the return value. Only an
        // exit signal that ends the process skips it, as on the BEAM.
        if (afterBlock !== null && !isProcessEnding) {
          afterBlock(Interpreter.cloneContext(context));
        }
      }
    } catch (error) {
      throw HologramBoxedError.settle(error, previousDeferring);
    } finally {
      HologramBoxedError.deferring = previousDeferring;
    }
  }

  // SYNC/ASYNC PAIR: When modifying this function, also update try().
  // Unlike try(), this one leaves the deferring flag alone, as it must never stay on across an await.
  static async asyncTry(
    body,
    rescueClauses,
    catchClauses,
    elseClauses,
    afterBlock,
    context,
  ) {
    let isProcessEnding = false;

    try {
      let bodyResult;

      try {
        bodyResult = await body(Interpreter.cloneContext(context));
      } catch (error) {
        // Only boxed Elixir failures participate in rescue/catch matching;
        // native JS errors and HologramInterpreterError re-propagate.
        if (!(error instanceof HologramBoxedError)) {
          throw error;
        }

        Interpreter.catchError(error);

        const rescued = await Interpreter.#asyncEvaluateRescueClauses(
          rescueClauses,
          error,
          context,
        );

        if (rescued !== NO_MATCH) {
          return rescued;
        }

        const caught = await Interpreter.#asyncEvaluateCatchClauses(
          catchClauses,
          error,
          context,
        );

        if (caught !== NO_MATCH) {
          return caught;
        }

        // No clause matched - re-propagate the original failure.
        throw error;
      }

      if (elseClauses.length === 0) {
        return bodyResult;
      }

      // The do block succeeded - match its result against the else clauses,
      // raising TryClauseError if none match. Evaluated outside the inner catch,
      // so a failure here is not re-caught by this try (but after still runs).
      return await Interpreter.#asyncEvaluateMatchingClause(
        bodyResult,
        elseClauses,
        context,
        Interpreter.raiseTryClauseError,
      );
    } catch (error) {
      isProcessEnding = ProcessExit.is(error);

      // The error may come from a clause, and the after block moves the line of the live frame too.
      if (HologramBoxedError.is(error)) {
        Interpreter.catchError(error);
      }

      throw error;
    } finally {
      // The after block always runs (on success, handled failure, or
      // re-propagated failure) and never changes the return value. Only an
      // exit signal that ends the process skips it, as on the BEAM. Awaiting
      // settles an async after block before this function resolves.
      if (afterBlock !== null && !isProcessEnding) {
        await afterBlock(Interpreter.cloneContext(context));
      }
    }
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

  // The name and elseArity are the ones the function that the BEAM makes of the else clauses has in
  // stacktraces. The compiler gives them only with client stacktraces on, and without them the else
  // clauses have no frame.
  // SYNC/ASYNC PAIR: When modifying this function, also update asyncWith().
  static with(
    body,
    clauses,
    elseClauses,
    context,
    name = null,
    elseArity = null,
  ) {
    const originalContext = context;
    const line = CallStack.peek()?.line ?? null;

    // Clauses form a sequential pipeline that aborts on the first failure, so
    // (unlike case) there is no need to clone per clause: a single working copy
    // protects the caller's context, and on failure the accumulated bindings are
    // discarded in favor of the original context (else runs in the pre-with scope).
    context = Interpreter.cloneContext(context);

    for (const clause of clauses) {
      const value = clause.expression(context);

      // A bare clause (e.g. `x = 1`) has no pattern to match against: it commits its
      // own bindings and the pipeline continues to the next clause.
      if (!clause.match) {
        Interpreter.updateVarsToMatchedValues(context);
        continue;
      }

      // A match clause (`pattern <- expression`, optionally guarded) must match the
      // pattern and then satisfy its guards.
      const isPatternMatched = Interpreter.isMatched(
        clause.match,
        value,
        context,
      );

      if (isPatternMatched) {
        Interpreter.updateVarsToMatchedValues(context);
      }

      const isClausePassed =
        isPatternMatched && Interpreter.#evaluateGuards(clause.guards, context);

      // A failed clause ends the pipeline: the unmatched value is routed to the else
      // clauses, which are evaluated in the original, pre-`with` context.
      if (!isClausePassed) {
        return Interpreter.#withElse(
          value,
          elseClauses,
          Interpreter.cloneContext(originalContext),
          name,
          elseArity,
          line,
        );
      }
    }

    return body(context);
  }

  // SYNC/ASYNC PAIR: When modifying this function, also update with().
  static async asyncWith(
    body,
    clauses,
    elseClauses,
    context,
    name = null,
    elseArity = null,
  ) {
    const originalContext = context;
    const line = CallStack.peek()?.line ?? null;

    context = Interpreter.cloneContext(context);

    for (const clause of clauses) {
      const value = await clause.expression(context);

      if (!clause.match) {
        Interpreter.updateVarsToMatchedValues(context);
        continue;
      }

      const isPatternMatched = Interpreter.isMatched(
        clause.match,
        value,
        context,
      );

      if (isPatternMatched) {
        Interpreter.updateVarsToMatchedValues(context);
      }

      const isClausePassed =
        isPatternMatched && Interpreter.#evaluateGuards(clause.guards, context);

      if (!isClausePassed) {
        return await Interpreter.#asyncWithElse(
          value,
          elseClauses,
          Interpreter.cloneContext(originalContext),
          name,
          elseArity,
          line,
        );
      }
    }

    return await body(context);
  }

  // With exact set, numbers compare in map key order: an integer precedes
  // any float, and -0.0 precedes 0.0. Otherwise integers and floats compare
  // by value, so 1 equals 1.0 and -0.0 equals 0.0.
  // It isn't a # method for the same reason as the steps below.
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

  // It isn't a # method for the same reason as the steps below.
  static _inspectStep(term, depth, results, opts) {
    // Cases ordered by expected frequency (most common first)
    switch (Type.typeOf(term)) {
      case "atom":
        return Interpreter.#inspectAtom(term, opts);

      case "map":
        if (depth === MAX_DEPTH) return DeepWalk.cut(term, results);

        return Interpreter.#inspectMap(term, depth, results, opts);

      case "bitstring":
        return Interpreter.#inspectBitstring(term, opts);

      case "list":
        if (depth === MAX_DEPTH && !Type.isEmptyList(term)) {
          return DeepWalk.cut(term, results);
        }

        return Interpreter.#inspectList(term, depth, results, opts);

      case "integer":
        return Type.integerToBigInt(term).toString();

      case "tuple":
        if (depth === MAX_DEPTH) return DeepWalk.cut(term, results);

        return Interpreter.#inspectTuple(term, depth, results, opts);

      case "anonymous_function":
        return Interpreter.#inspectAnonymousFunction(term, opts);

      case "float":
        return Interpreter.#inspectFloat(term, opts);

      case "pid":
        return Interpreter.#inspectPid(term, opts);

      case "reference":
        return Interpreter.#inspectReference(term, opts);

      case "port":
        return Interpreter.#inspectPort(term, opts);

      // Elixir prints a native record in Erlang syntax, with :io_lib.format("~p", [record]).
      case "native_record":
        return ErlangTermPrinter.print(term);

      default:
        return Interpreter.#inspectUnboxed(term);
    }
  }

  // The steps of isEqual() and isStrictlyEqual() run for every nested pair. They aren't # methods, as
  // the es2021 bundle turns a call to a private static method into a checked one.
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

  // The ".name/arity" of the function definition an anonymous function was defined in, or "" for
  // one defined outside of any function definition, which carries no name. The name is rendered
  // the way a remote call's is, so one that isn't a valid identifier - a fun defined in a test,
  // say - comes out quoted.
  static #anonymousFunctionDefinition(fun) {
    if (fun.name === null) {
      return "";
    }

    const source = fun.name.replace(/^-/, "").replace(/-fun-\d+-$/, "");

    // The arity follows the last slash - what precedes it is the name, which
    // may hold slashes of its own when it needed quoting to be defined.
    const slashIndex = source.lastIndexOf("/");
    const parentName = source.slice(0, slashIndex);
    const parentArity = source.slice(slashIndex + 1);

    return `.${Interpreter.inspectAtomAs("remote_call", parentName)}/${parentArity}`;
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
  // Any other fun that isn't a capture equals only itself.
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

    if (function1.capturedModule === null) return false;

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

  // Binds the boxed form of the stacktrace captured on the error to the
  // stacktrace field of the clause's context - __STACKTRACE__ in rescue/catch
  // clause scope reads it. The field propagates through cloneContext into the
  // clause body's nested closures, while function dispatch builds fresh
  // contexts, so it never leaks into called functions.
  static #bindStacktrace(error, context) {
    context.stacktrace = $.boxStacktrace(error);
  }

  // The pattern a bitstring generator uses to step over an element its own pattern doesn't match,
  // built the way OTP's v3_core skip_segments builds it: each segment keeps its type, size and unit
  // with its value replaced by a wildcard, a float segment skips as an integer of the same size, a
  // string or binary literal skips its bit width, and a unicode string literal skips one code point
  // per character. When this pattern doesn't match either, the generator stops, as on the BEAM.
  static #bitstringGeneratorSkipPattern(segments, restSegment) {
    return Type.bitstringPattern([
      ...segments.flatMap((segment) => Interpreter.#skipSegments(segment)),
      restSegment,
    ]);
  }

  // Recomputes against the actual arguments which parts of a clause head
  // matched - the marking the server's blame does, which no build-time
  // rendering can carry, since it depends on the call.
  static #blameClauseHead(clauseHead, args) {
    const context = Interpreter.buildContext();
    const patterns = clauseHead.params(context);

    const params = clauseHead.blame.params.map((source, index) => {
      const matched = Interpreter.isMatched(
        patterns[index],
        args[index],
        context,
      );

      if (matched) {
        // What a param binds is visible to the params and guards after it,
        // the way the BEAM matches a clause head.
        Interpreter.updateVarsToMatchedValues(context);
      }

      return Interpreter.#blameNode(matched, source);
    });

    const guards = clauseHead.blame.guards.map((guard) =>
      Interpreter.#blameGuard(guard, context),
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

  // Adds the hint a missing function gets (see #undefinedFunctionHint()) to the
  // UndefinedFunctionError a raw undef reason normalizes or blames to, as an
  // eager message following the text the struct's message/1 callback derives.
  // Any other struct is given back as it is.
  static #addUndefinedFunctionHint(reason, struct) {
    if (
      !Type.isAtom(reason) ||
      Type.atomToString(reason) !== "undef" ||
      !Type.isStruct(struct, "UndefinedFunctionError")
    ) {
      return struct;
    }

    const functionName = Type.mapGet(struct, Type.atom("function"));
    const arity = Type.mapGet(struct, Type.atom("arity"));
    const message = Type.mapGet(struct, Type.atom("message"));

    if (
      (message !== undefined && !Type.isNil(message)) ||
      !Type.isAtom(functionName) ||
      !Type.isInteger(arity)
    ) {
      return struct;
    }

    const hint = Interpreter.#undefinedFunctionHint(
      Type.atomToString(functionName),
      Type.integerToNumber(arity),
    );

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

  // The frame of an anonymous function, or of a function the BEAM makes of a part of a definition,
  // like a comprehension's generator, defined in the context's module.
  static #buildAnonymousFunctionFrame(context, name, arity, line) {
    const module = context.module
      ? Interpreter.moduleExName(context.module)
      : null;

    return {
      module,
      moduleIsAtom: false,
      function: name,
      arityOrArgs: arity,
      file: ERTS.moduleMetadata[module]?.file ?? null,
      line,
      errorInfo: null,
      hidden: false,
    };
  }

  static #buildElixirFunction(
    moduleExName,
    functionName,
    arity,
    visibility,
    clauses,
    file,
  ) {
    return Interpreter.#buildFrameTrackingWrapper(
      moduleExName,
      false,
      functionName,
      arity,
      file,
      function () {
        let startTime;

        if (globalThis.Hologram.isProfilingEnabled) {
          startTime = performance.now();
        }

        const mfa = `${moduleExName}.${functionName}/${arity}`;

        // TODO: remove on release
        // Interpreter.#logFunctionCall(mfa, arguments);

        const args = Type.list([...arguments]);

        for (const clause of clauses) {
          const context = Interpreter.buildContext({module: moduleExName});
          const pattern = Type.list(clause.params(context));

          if (Interpreter.isMatched(pattern, args, context)) {
            Interpreter.updateVarsToMatchedValues(context);

            if (Interpreter.#evaluateGuards(clause.guards, context)) {
              // The frame is pushed before clause dispatch, so which line it
              // points at is known only now, once a clause has matched.
              if (globalThis.Hologram.config.stacktraces) {
                CallStack.peek().line = clause.line ?? null;
              }

              const result = clause.body(context);

              // TODO: remove on release
              // Interpreter.#logFunctionResult(mfa, result);

              if (globalThis.Hologram.isProfilingEnabled) {
                const duration = PerformanceTimer.diff(startTime);

                // A page can replace console.log with JS that reaches Elixir code, and an error
                // raised there can go straight to the browser, so it must have its report.
                HologramBoxedError.withoutDeferring(() =>
                  console.log(
                    `Hologram: function ${mfa} executed in`,
                    duration,
                  ),
                );
              }

              return result;
            }
          }
        }

        // No clause matched, so the loop above never recorded a line. The BEAM
        // reports the first clause, which is where the function starts.
        if (globalThis.Hologram.config.stacktraces) {
          CallStack.peek().line = clauses[0]?.line ?? null;
        }

        Interpreter.raiseFunctionClauseError(
          moduleExName,
          functionName,
          arity,
          [...arguments],
          {visibility, clauses},
        );
      },
    );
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
    file,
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
          file,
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
          return result.finally(() => CallStack.pop());
        }

        return result;
      } finally {
        if (popsFrameOnExit) {
          CallStack.pop();
        }
      }
    };
  }

  // The atom text of a capture's module as the encoder and the runtime store
  // it: an Erlang module with a leading colon, an Elixir one without its
  // "Elixir." prefix.
  static #capturedModuleAtomText(capturedModule) {
    return capturedModule.startsWith(":")
      ? capturedModule.slice(1)
      : `Elixir.${capturedModule}`;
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

  // Every compiled fun precedes every closure, which precedes every capture,
  // since the BEAM puts local funs before external ones. Closures order by
  // creation, and captures by module atom text, function name and arity, then
  // by the module as stored, so that only equal captures compare 0.
  static #compareFunctions(function1, function2, depth, exact) {
    const kindOrder = Interpreter.#compareNumberValues(
      Interpreter.#functionKindOrder(function1),
      Interpreter.#functionKindOrder(function2),
    );

    if (kindOrder !== 0) {
      return kindOrder;
    }

    if (function1.lambda !== null) {
      return Interpreter.#compareCompiledFunctions(
        function1,
        function2,
        depth,
        exact,
      );
    }

    if (function1.capturedModule === null) {
      return Interpreter.#compareNumberValues(function1.uniq, function2.uniq);
    }

    return (
      StringOrder.compare(
        Interpreter.#capturedModuleAtomText(function1.capturedModule),
        Interpreter.#capturedModuleAtomText(function2.capturedModule),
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

  // Where a compiled fun was defined, as Elixir's Inspect.Function writes it: the module
  // inspected as an atom (":u" for an Erlang module, "Enum" for an Elixir one), then
  // ".name/arity" of the function definition when the lambda's name follows the
  // "-name/arity-fun-N-" form (see Code.Identifier.extract_anonymous_fun_parent/1), or
  // ".name" of the lambda itself otherwise, like "a" of fun a/1.
  // Deps: [Macro.inspect_atom/3]
  static #compiledFunctionPlace(fun) {
    const moduleName = Interpreter.#inspectAtom(fun.context.module);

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

  // Gives a comprehension a copy of the caller's vars without the caller's
  // pending matches, so its per-item copies don't share them, and a match
  // inside the comprehension can't leave anything pending on the caller.
  static #comprehensionContext(context) {
    const comprehensionContext = Interpreter.cloneContext(context);
    delete comprehensionContext.vars.__matched__;

    return comprehensionContext;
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

  // SYNC/ASYNC PAIR: When modifying this function, also update #asyncEvaluateCatchClauses().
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

  // Names a callback, as the subject of a sentence.
  static #describeCallback(fun) {
    if (fun.capturedModule !== null) {
      return `the function &${fun.capturedModule}.${fun.capturedFunction}/${fun.arity}`;
    }

    if (fun.lambda !== null) {
      return `the anonymous function in ${Interpreter.#compiledFunctionPlace(fun)}`;
    }

    if (!fun.context.module) {
      return "an anonymous function";
    }

    const moduleName = Interpreter.moduleExName(fun.context.module);
    const definition = Interpreter.#anonymousFunctionDefinition(fun);

    return `the anonymous function in ${moduleName}${definition}`;
  }

  static #evaluateCatchClauses(clauses, error, context) {
    for (const clause of clauses) {
      const contextClone = Interpreter.cloneContext(context);

      if (Interpreter.#matchCatchClause(clause, error, contextClone)) {
        return clause.body(contextClone);
      }
    }

    return NO_MATCH;
  }

  // SYNC/ASYNC PAIR: When modifying this function, also update #evaluateCatchClauses().
  static async #asyncEvaluateCatchClauses(clauses, error, context) {
    for (const clause of clauses) {
      const contextClone = Interpreter.cloneContext(context);

      if (Interpreter.#matchCatchClause(clause, error, contextClone)) {
        return await clause.body(contextClone);
      }
    }

    return NO_MATCH;
  }

  static #evaluateGuards(guards, context) {
    if (guards.length === 0) {
      return true;
    }

    for (const guard of guards) {
      if (Type.isTrue(guard(context))) {
        return true;
      }
    }

    return false;
  }

  // SYNC/ASYNC PAIR: When modifying this function, also update #asyncEvaluateMatchingClause().
  // Evaluates the body of the first clause whose pattern and guards match `value`,
  // raising via `errorFun` if none do. Shared case-clause dispatch: used by case/2
  // and by with's else block (which is itself a case over the unmatched value).
  static #evaluateMatchingClause(value, clauses, context, errorFun) {
    if (typeof value === "function") {
      value = value(context);
    }

    for (const clause of clauses) {
      const contextClone = Interpreter.cloneContext(context);

      if (Interpreter.isMatched(clause.match, value, contextClone)) {
        Interpreter.updateVarsToMatchedValues(contextClone);

        if (Interpreter.#evaluateGuards(clause.guards, contextClone)) {
          return clause.body(contextClone);
        }
      }
    }

    errorFun(value);
  }

  // SYNC/ASYNC PAIR: When modifying this function, also update #evaluateMatchingClause().
  static async #asyncEvaluateMatchingClause(value, clauses, context, errorFun) {
    if (typeof value === "function") {
      value = await value(context);
    }

    for (const clause of clauses) {
      const contextClone = Interpreter.cloneContext(context);

      if (Interpreter.isMatched(clause.match, value, contextClone)) {
        Interpreter.updateVarsToMatchedValues(contextClone);

        if (Interpreter.#evaluateGuards(clause.guards, contextClone)) {
          return await clause.body(contextClone);
        }
      }
    }

    errorFun(value);
  }

  // SYNC/ASYNC PAIR: When modifying this function, also update #asyncEvaluateRescueClauses().
  static #evaluateRescueClauses(clauses, error, context) {
    for (const clause of clauses) {
      const contextClone = Interpreter.cloneContext(context);

      if (Interpreter.#matchRescueClause(clause, error, contextClone)) {
        return clause.body(contextClone);
      }
    }

    return NO_MATCH;
  }

  // SYNC/ASYNC PAIR: When modifying this function, also update #evaluateRescueClauses().
  static async #asyncEvaluateRescueClauses(clauses, error, context) {
    for (const clause of clauses) {
      const contextClone = Interpreter.cloneContext(context);

      if (Interpreter.#matchRescueClause(clause, error, contextClone)) {
        return await clause.body(contextClone);
      }
    }

    return NO_MATCH;
  }

  static #evaluatesToTrue(test, context) {
    try {
      return Type.isTrue(test(context));
    } catch {
      // A guard that raises is a guard that didn't hold, as on the BEAM.
      return false;
    }
  }

  static #handleMatchFail(right, raiseMatchError) {
    if (raiseMatchError) {
      $.raiseMatchError(right);
    }

    return false;
  }

  // A compiled fun ranks 0, a closure 1 and a capture 2.
  static #functionKindOrder(fun) {
    if (fun.lambda !== null) return 0;

    return fun.capturedModule === null ? 1 : 2;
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

  // Whether a pending compiled fun has no lambda to run while lambdas of its module are registered:
  // none of the fun's module version (one build can give a module more than one, see
  // defineCompiledLambda()), or the fun's own one taking another number of args.
  static #hasNoLambdaOfFun(fun) {
    const moduleVersions = Interpreter.#compiledLambdas.get(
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

  static #inspectAnonymousFunction(term, _opts) {
    if (term.capturedModule) {
      return `&${term.capturedModule}.${term.capturedFunction}/${term.arity}`;
    }

    if (term.lambda !== null) {
      Interpreter.resolveCompiledFun(term);

      const place = Interpreter.#compiledFunctionPlace(term);
      return `#Function<${term.index}.${term.oldUniq}/${term.arity} in ${place}>`;
    }

    const moduleName = Interpreter.moduleExName(term.context.module);

    // The two numbers are the fun's index and the uniq of the code it was
    // defined in, taken from the same source :erlang.fun_info/1 reports them.
    const id = `${term.uniq}.${term.uniq}`;

    const definition = Interpreter.#anonymousFunctionDefinition(term);

    return `#Function<${id}/${term.arity} in ${moduleName}${definition}>`;
  }

  static #inspectAtom(term, _opts) {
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

      return isElixirItself ? atomStr : $.moduleExName(term);
    }

    return Interpreter.inspectAtomAs("literal", atomStr);
  }

  static #inspectBitstring(term, _opts) {
    if (Bitstring.isPrintableText(term)) {
      return `"${Interpreter.#escapeText(Bitstring.cachedText(term))}"`;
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
        return !Type.isEmptyList(term) && Type.isKeywordList(term)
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
      text += Interpreter._inspectStep(item, depth + 1, results, opts);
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
        Interpreter.#inspectAtom(key, opts).substring(1) +
        ": " +
        Interpreter._inspectStep(value, depth + 1, results, opts);
    }

    return `[${text}]`;
  }

  static #inspectList(term, depth, results, opts) {
    if (Interpreter.#isPrintableCharlist(term)) {
      const text = Array.from(Type.listItems(term), (item) =>
        String.fromCodePoint(Type.integerToNumber(item)),
      ).join("");

      return `~c"${Interpreter.#escapeText(text)}"`;
    }

    if (!Type.isEmptyList(term) && Type.isKeywordList(term)) {
      return Interpreter.#inspectKeywordList(term, depth, results, opts);
    }

    if (Type.isProperList(term)) {
      return `[${Interpreter.#inspectItems(Type.listItems(term), depth, results, opts)}]`;
    }

    const items = Type.listToArray(term);

    const headsText = Interpreter.#inspectItems(
      items.slice(0, -1),
      depth,
      results,
      opts,
    );

    const tailText = Interpreter._inspectStep(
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
      return Interpreter.#inspectRange(term, depth, results, opts);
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

    const isAtomKeyMap = Interpreter.#isAtomKeyMapPairs(pairs);

    let itemsStr = "";

    for (const [key, value] of pairs) {
      if (itemsStr !== "") itemsStr += ", ";

      itemsStr += isAtomKeyMap
        ? Interpreter.inspectAtomAs("key", Type.atomToString(key)) + " "
        : Interpreter._inspectStep(key, depth + 1, results, opts) + " => ";

      itemsStr += Interpreter._inspectStep(value, depth + 1, results, opts);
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
      Interpreter._inspectStep(nested, depth + 1, results, opts);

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
    return `{${Interpreter.#inspectItems(Type.tupleToArray(term), depth, results, opts)}}`;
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

  // Whether the left side of a dot operator names a module. nil, true and false don't, so mod.fun
  // raises badmap on them, as compiled Elixir does.
  // Whether a script whose page may still call a waiting copy defined it, given the digests of the
  // scripts that defined the copy: one that a live reload hasn't released (see
  // releaseScriptCopies()).
  static #isCopyHeld(scripts) {
    for (const script of scripts) {
      if (!Interpreter.#releasedScripts.has(script)) {
        return true;
      }
    }

    return false;
  }

  static #isDotOperatorModule(term) {
    return Type.isAtom(term) && !Type.isNil(term) && !Type.isBoolean(term);
  }

  // Tells whether the given atom text is the name of an Elixir module.
  static #isElixirModuleName(name) {
    return name.startsWith("Elixir.");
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

  // TODO: reenable when debug mode is implemented
  // static #logFunctionCall(mfa, args) {
  //   Console.startGroup(mfa);

  //   if (args.length > 0) {
  //     Console.printHeader("args");

  //     for (let i = 0; i < args.length; ++i) {
  //       Console.printDataItem(i + 1, args[i]);
  //     }
  //   }
  // }

  // TODO: reenable when debug mode is implemented
  // static #logFunctionResult(mfa, result) {
  //   Console.printHeader("result");
  //   Console.printData(result);
  //   Console.endGroup(mfa);
  // }

  // The key a module version's lambdas are registered under: the newUniq's, or the oldUniq's when
  // newUniq is null (lambdas of funs built by hand). The two kinds can't clash, as a bitstring's
  // map key never starts with "o".
  static #lambdaVersion(oldUniq, newUniq) {
    return newUniq === null ? `o${oldUniq}` : Bitstring.encodeMapKey(newUniq);
  }

  static #matchBitstringPattern(right, left, context, raiseMatchError) {
    if (!Type.isBitstring(right)) {
      return $.#handleMatchFail(right, raiseMatchError);
    }

    let chunkOffset = 0;
    const rightBitCount = Bitstring.calculateBitCount(right);

    for (let i = 0; i < left.segments.length; i++) {
      const segment = left.segments[i];
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      const segmentType = segment.type;
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      const segmentValue = segment.value;
      const isLastSegment = i === left.segments.length - 1;

      if (segmentType === "utf16" || segmentType === "utf32") {
        const message =
          "Pattern matching on bitstring segments with utf16 and utf32 type modifiers is not yet implemented in Hologram";

        throw new HologramInterpreterError(message);
      }

      let chunkBitCount;

      // A utf8 segment is as wide as the sequence it matches, so what it
      // consumes is known only by reading that sequence. Anything that isn't
      // one code point there is a failed match, as on the BEAM.
      if (segmentType === "utf8") {
        chunkBitCount = Bitstring.utf8SegmentBitCount(right, chunkOffset);

        if (chunkBitCount === null) {
          return $.#handleMatchFail(right, raiseMatchError);
        }
      } else if (
        // Special case: last segment with binary or bitstring type and no explicit size
        // should consume all remaining bits
        isLastSegment &&
        (segmentType === "binary" || segmentType === "bitstring") &&
        segment.size === null
      ) {
        chunkBitCount = rightBitCount - chunkOffset;
      } else {
        chunkBitCount = Bitstring.calculateSegmentBitCount(segment);

        if (chunkBitCount === null) {
          return $.#handleMatchFail(right, raiseMatchError);
        }
      }

      if (
        segmentType === "float" &&
        chunkBitCount !== 0 &&
        chunkBitCount !== 16 &&
        chunkBitCount !== 32 &&
        chunkBitCount !== 64
      ) {
        return $.#handleMatchFail(right, raiseMatchError);
      }

      // A negative size, like a pinned -1, never matches, as on the BEAM.
      if (chunkBitCount < 0 || chunkOffset + chunkBitCount > rightBitCount) {
        return $.#handleMatchFail(right, raiseMatchError);
      }

      const chunk = Bitstring.takeChunk(right, chunkOffset, chunkBitCount);

      // A float segment matches only bits that decode to a float, whatever
      // its value is: NaN and infinity bits never match, as on the BEAM.
      let decodedFloat = null;

      if (segmentType === "float") {
        decodedFloat = Bitstring.decodeSegmentChunk(segment, chunk);

        if (decodedFloat === null) {
          return $.#handleMatchFail(right, raiseMatchError);
        }
      }

      if (Type.isVariablePattern(segmentValue)) {
        const decodedChunk =
          decodedFloat ?? Bitstring.decodeSegmentChunk(segment, chunk);

        // An integer too big for the BEAM fails the match.
        if (decodedChunk === null) {
          return $.#handleMatchFail(right, raiseMatchError);
        }

        // A variable already bound in this pattern fails the match when the
        // chunk gives it a different value.
        const result = Interpreter.matchOperator(
          decodedChunk,
          segmentValue,
          context,
          raiseMatchError,
        );

        if (result === false) {
          return $.#handleMatchFail(right, raiseMatchError);
        }
      } else if (Type.isMatchPlaceholder(segmentValue)) {
        // Match placeholder in bitstring patterns just consumes the chunk without binding
        // This is equivalent to _ in Elixir bitstring patterns
        // The compiler also gives it to an integer segment whose variable is never read, so an
        // integer too big for the BEAM matches there, as on the BEAM
      } else if (segmentType === "float") {
        // The BEAM decodes the chunk and compares the float with =:=, so a
        // literal that doesn't fit the segment's size never matches, and -0.0
        // doesn't match 0.0. The compiler turns integer literals into floats,
        // so an integer here is a pinned one, which never matches a float.
        if (!Type.isFloat(segmentValue)) {
          return $.#handleMatchFail(right, raiseMatchError);
        }

        if (
          !Object.is(
            Type.floatToNumber(decodedFloat),
            Type.floatToNumber(segmentValue),
          )
        ) {
          return $.#handleMatchFail(right, raiseMatchError);
        }
      } else {
        // A pinned value the BEAM can't build into the segment, like a float in an integer
        // segment, fails the match on the BEAM instead of raising.
        if (Bitstring.findSegmentFailure(segment) !== null) {
          return $.#handleMatchFail(right, raiseMatchError);
        }

        const segmentBitstring = Bitstring.fromSegments([segment]);

        if (!Interpreter.isStrictlyEqual(segmentBitstring, chunk)) {
          return $.#handleMatchFail(right, raiseMatchError);
        }
      }

      chunkOffset += chunkBitCount;
    }

    if (chunkOffset !== rightBitCount) {
      return $.#handleMatchFail(right, raiseMatchError);
    }

    return right;
  }

  static #matchCatchClause(clause, error, context) {
    // Match the kind pattern against the error's kind atom and the value pattern
    // against the error's raw value, in the same context so the bindings are
    // shared, then evaluate the guards against the committed bindings.
    if (
      Interpreter.isMatched(clause.kind, error.kind, context) &&
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      Interpreter.isMatched(clause.value, error.value, context)
    ) {
      Interpreter.updateVarsToMatchedValues(context);

      if (Interpreter.#evaluateGuards(clause.guards, context)) {
        Interpreter.#bindStacktrace(error, context);
        return true;
      }
    }

    return false;
  }

  // Deps: [:erlang.hd/1, :erlang.tl/1]
  static #matchConsPattern(right, left, context, raiseMatchError) {
    if (!Type.isList(right) || Type.isEmptyList(right)) {
      return $.#handleMatchFail(right, raiseMatchError);
    }

    if (
      Type.isList(left.tail) &&
      Type.isProperList(left.tail) !== Type.isProperList(right)
    ) {
      return $.#handleMatchFail(right, raiseMatchError);
    }

    const rightHead = Erlang["hd/1"](right);
    const rightTail = Erlang["tl/1"](right);

    if (
      !Interpreter.isMatched(left.head, rightHead, context) ||
      !Interpreter.isMatched(left.tail, rightTail, context)
    ) {
      return $.#handleMatchFail(right, raiseMatchError);
    }

    return right;
  }

  // Left and right are both lists or both tuples (matchOperator compared their types).
  static #matchListOrTuple(right, left, context, raiseMatchError) {
    if (Type.isTuple(left)) {
      const size = Type.tupleSize(left);

      if (size !== Type.tupleSize(right)) {
        return $.#handleMatchFail(right, raiseMatchError);
      }

      for (let i = 0; i < size; ++i) {
        if (
          !Interpreter.isMatched(
            Type.tupleGet(left, i),
            Type.tupleGet(right, i),
            context,
          )
        ) {
          return $.#handleMatchFail(right, raiseMatchError);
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
      return $.#handleMatchFail(right, raiseMatchError);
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
        return $.#handleMatchFail(right, raiseMatchError);
      }
    }

    return right;
  }

  static #matchMap(right, left, context, raiseMatchError) {
    for (const [key, valuePattern] of Type.mapEntries(left)) {
      const rightValue = Type.mapGet(right, key);

      if (
        rightValue === undefined ||
        !Interpreter.isMatched(valuePattern, rightValue, context)
      ) {
        return $.#handleMatchFail(right, raiseMatchError);
      }
    }

    return right;
  }

  // Deps: [:maps.get/2]
  static #matchRescueClause(clause, error, context) {
    // rescue only catches :error-kind failures. An error normally carries its
    // reason's normalized exception form - a bare reason like :badarg has
    // become an ArgumentError/ErlangError/... via Exception.normalize/3 - so
    // its __struct__ alone decides matching.
    if (Type.atomToString(error.kind) !== "error") {
      return false;
    }

    // An error that arrived while another one was deriving, or whose derivation
    // faulted, has no normalized form (see HologramBoxedError). Which exception
    // it is was never established, so no clause claims it: it keeps travelling,
    // carrying the fault named in its message, rather than being rescued into a
    // shape no clause body could read.
    if (error.struct === null) {
      return false;
    }

    // A bare `rescue e ->` (empty modules) catches any exception; otherwise the
    // exception struct's module must be one of the listed modules.
    if (clause.modules.length > 0) {
      const structModule = Erlang_Maps["get/2"](
        Type.atom("__struct__"),
        error.struct,
      );

      const isModuleMatched = clause.modules.some((module) =>
        Interpreter.isStrictlyEqual(module, structModule),
      );

      if (!isModuleMatched) {
        return false;
      }
    }

    // Bind the rescued exception struct to the clause variable, if present.
    if (clause.variable !== null) {
      Interpreter.isMatched(clause.variable, error.struct, context);
      Interpreter.updateVarsToMatchedValues(context);
    }

    Interpreter.#bindStacktrace(error, context);

    return true;
  }

  static #matchVariablePattern(right, left, context, raiseMatchError) {
    if (Object.hasOwn(context.vars.__matched__, left.name)) {
      if (
        !Interpreter.isStrictlyEqual(context.vars.__matched__[left.name], right)
      ) {
        return $.#handleMatchFail(right, raiseMatchError);
      }
    } else {
      context.vars.__matched__[left.name] = right;
    }

    return right;
  }

  // The proxy of the module a named call is made on, once the call is known to be allowed.
  static #namedFunctionModuleProxy(
    module,
    functionNameStr,
    args,
    functionArityStr,
    context,
  ) {
    const moduleProxy = Interpreter.moduleProxy(module);

    if (typeof moduleProxy === "undefined") {
      Interpreter.raiseUndefinedFunctionError(module, functionNameStr, args);
    }

    // A context with no module, like a function capture's, is no module's own code, so no private
    // function is local to it.
    if (
      moduleProxy.__exports__ &&
      !moduleProxy.__exports__.has(functionArityStr) &&
      (context.module === null || !Interpreter.isEqual(module, context.module))
    ) {
      Interpreter.raiseUndefinedFunctionError(module, functionNameStr, args);
    }

    return moduleProxy;
  }

  // Lockstep list walks call it in counted loops, never for...of with break,
  // which would finish the iterator.
  static #nextListItem(items) {
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    return items.next().value;
  }

  // Pushes the frame of a function that the BEAM makes of a part of a definition, like a
  // comprehension's generator or the else clauses of a with, at the line the function around it has
  // reached, and returns the frame. Without a name there is none.
  static #pushGeneratedFunctionFrame(context, name, arity) {
    if (name === null) {
      return null;
    }

    const frame = Interpreter.#buildAnonymousFunctionFrame(
      context,
      name,
      arity,
      CallStack.peek()?.line ?? null,
    );

    CallStack.push(frame);

    return frame;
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

  // The BEAM checks a bitstring generator's source in the function it makes of that generator.
  static #raiseBadGeneratorError(generator, source, context, name) {
    const frame = Interpreter.#pushGeneratedFunctionFrame(
      context,
      name,
      generator.arity,
    );

    try {
      Erlang["error/1"](Type.tuple([Type.atom("bad_generator"), source]));
    } finally {
      if (frame) {
        CallStack.pop();
      }
    }
  }

  static #raiseCondClauseError() {
    Interpreter.#raiseFieldBearingError("CondClauseError", []);
  }

  // Raises an exception struct carrying semantic fields and no :message -
  // the message text derives at format time through the exception module's
  // transpiled message/1 callback, the same code the server runs.
  // Deps: [:erlang.error/1]
  static #raiseFieldBearingError(aliasStr, fields) {
    const struct = Type.struct(aliasStr, [
      [Type.atom("__exception__"), Type.boolean(true)],
      ...fields,
    ]);

    Erlang["error/1"](struct);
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
  // these fields. When the running function is a private port that raises for the public port that
  // called it, the public port's own frame goes too, as the raising frame stands for it. With frame
  // tracking disabled there is no own frame, so the raising frame stands alone.
  static #raiseInPlaceOfOwnFrame(error, raisingFrame, caller = null) {
    const [ownFrame, ...outerFrames] = error.stacktrace;

    if (caller !== null && ownFrame) {
      outerFrames.unshift({...ownFrame, ...caller});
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

  // Runs the raise and puts the given line on the raising frame of the error
  // it throws, for constructs that raise from the function they sit in, on
  // their own line - which is the line the BEAM reports. The captured frames
  // are shared with the live call stack, so the line goes onto a copy - the
  // function may rescue this error and carry on, recording other lines on its
  // frame. An error with no stacktrace isn't a boxed error and is rethrown
  // untouched.
  static #raiseOnLine(line, raise) {
    try {
      raise();
    } catch (error) {
      if (!error?.stacktrace) {
        throw error;
      }

      const [enclosingFrame, ...outerFrames] = error.stacktrace;

      if (enclosingFrame) {
        const raisingFrame = {
          ...enclosingFrame,
          line: line ?? enclosingFrame.line,
        };

        error.stacktrace = [raisingFrame, ...outerFrames];
        error.rederive();
      }

      throw error;
    }
  }

  // Raises undef for a call of a compiled fun with the args (a JS array of terms) whose code the
  // page doesn't hold. As on the BEAM, the fun itself stands in the raising entry in place of a
  // module and a function, in front of the caller's frame, and a caller that tail-called it stays
  // hidden.
  static #raiseUndefinedFunError(fun, argsArray) {
    const error = HologramBoxedError.underived(Type.atom("undef"));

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

    // The UndefinedFunctionError the reason normalizes to is built from the
    // raising frame, so it's derived only now that the stacktrace has it.
    error.rederive();

    throw error;
  }

  // Runs the body of a function called right where it's written, in the frame of the function
  // around it. The body moves that frame's line, so the line is put back when the body returns,
  // for the errors the code around the call raises with its result.
  static #runMergedBody(clause, context) {
    const frame = CallStack.peek();
    const line = frame?.line;
    const result = clause.body(context);

    if (!frame) {
      return result;
    }

    if (result instanceof Promise) {
      return result.then((value) => {
        frame.line = line;
        return value;
      });
    }

    frame.line = line;

    return result;
  }

  // Registers the given function as the one waiting code calls for it, keyed
  // "<fun>@async/<arity>", unless a script whose page may still call it defined a waiting copy for
  // that key: a page holds only the copies its own waiting code reaches, so a page that holds the
  // function without its copy loaded later must not take the copy away from a page loaded before,
  // whose script is never defined again. Once a live reload released every script that defined a
  // copy, the plain function replaces it, and a copy right after it from the same script replaces
  // the plain function as before.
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

  // The skip pattern segments that step over what the given generator pattern segment matches.
  static #skipSegments(segment) {
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const segmentType = segment.type;
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const value = segment.value;
    const placeholder = Type.matchPlaceholder();
    const isUnsized = segment.size === null;

    // A string literal is a pattern node holding its text, not a term.
    const text =
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      Type.typeOf(value) === undefined && value.type === "string"
        ? // eslint-disable-next-line hologram/no-term-field-access -- not a term
          value.value
        : null;

    // A unicode string literal matches one code point per character.
    if (
      text !== null &&
      isUnsized &&
      ["utf8", "utf16", "utf32"].includes(segmentType)
    ) {
      return Array.from(text, () =>
        Type.bitstringSegment(placeholder, {type: segmentType}),
      );
    }

    if (
      (text !== null || Type.isBitstring(value)) &&
      isUnsized &&
      (segmentType === "binary" || segmentType === "bitstring")
    ) {
      // Read from the value, not built: a pinned value the segment can't build, like a binary
      // segment's non-byte bitstring, raises in fromSegments() but only fails the match on the BEAM.
      const bitCount =
        text === null
          ? Bitstring.calculateBitCount(value)
          : 8 * Bitstring.calculateTextByteCount(text);

      return [
        Type.bitstringSegment(placeholder, {
          type: "bitstring",
          size: Type.integer(bitCount),
        }),
      ];
    }

    return [
      Type.bitstringSegment(placeholder, {
        // A float segment skips as an integer of the same size.
        type: segmentType === "float" ? "integer" : segmentType,
        size:
          segmentType === "float" && isUnsized
            ? Type.integer(64)
            : segment.size,
        unit: segment.unit,
        signedness: segment.signedness,
        endianness: segment.endianness,
      }),
    ];
  }

  // Sorts entries whose first item is a key of a map at the given depth, in place.
  static #sortEntriesByKey(entries, depth) {
    entries.sort(([key1], [key2]) =>
      comparer.orderAt(key1, key2, depth + 1, true),
    );
  }

  // What the message of an UndefinedFunctionError adds for the given function,
  // or null for a function that gets no hint.
  // A missing reflection function gets a hint. A call that names the module
  // reaches it like any other function, but a call on a module the code does
  // not name ships it only for the types the page can see, and only when the
  // compiler detects the call (see Hologram.Compiler.DynamicCallGate), so the
  // message says what makes such a call detectable. A missing struct function
  // gets a hint of its own: it is in no bundle, and loads with its type's
  // chunks, so the message says what loads those.
  static #undefinedFunctionHint(functionName, arity) {
    const key = `${functionName}/${arity}`;

    if (Interpreter.#REFLECTION_FUNCTIONS.has(key)) {
      return "A reflection function (__changeset__/0, __schema__/1, __schema__/2) that client code calls on a module it does not name, such as mod.__changeset__(), is bundled only for the types the page can see; a call through apply/3 with a function name known only at runtime is not detected.";
    }

    if (Interpreter.#STRUCT_FUNCTIONS.has(key)) {
      return "The browser has an entity type's __struct__ functions from the data model, and loads another struct type's when a struct of the type or the type's module reaches it from the server, or when the page's client code names the type. It loads none for a module that client code builds from a string.";
    }

    return null;
  }

  // Updates what waiting code calls for a compiled function that was just defined. Waiting code made
  // from Elixir source calls "<fun>@async/<arity>" directly, so an exported function of an Elixir
  // module is registered there too. Other waiting code falls back to the function itself (see
  // waitingFunction()), so for the rest only a stale copy is dropped.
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

  // Each item a generator gives runs in a frame of its own when a name is given (see
  // comprehension()). outerFrame is the frame of the generator before this one, null for the first
  // generator. The BEAM shows no frame for that generator's function once this one's source is
  // evaluated.
  // SYNC/ASYNC PAIR: When modifying this function, also update #asyncWalkComprehension().
  // Deps: [Enum.to_list/1]
  static #walkComprehension(
    qualifiers,
    index,
    context,
    onLeaf,
    name,
    outerFrame = null,
  ) {
    if (index === qualifiers.length) {
      onLeaf(context);
      return;
    }

    const qualifier = qualifiers[index];
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const qualifierType = qualifier.type;

    if (qualifierType === "filter") {
      if (Type.isTruthy(qualifier.filter(context))) {
        // Commits in place: the context is the per-item clone the generator made.
        Interpreter.updateVarsToMatchedValues(context);

        Interpreter.#walkComprehension(
          qualifiers,
          index + 1,
          context,
          onLeaf,
          name,
          outerFrame,
        );
      }

      return;
    }

    if (qualifierType === "bitstring_generator") {
      // A match in the source stays pending on a throwaway copy: later qualifiers can't see it.
      const source = qualifier.body(Interpreter.cloneContext(context));

      if (outerFrame) {
        outerFrame.hidden = true;
      }

      if (!Type.isBitstring(source)) {
        Interpreter.#raiseBadGeneratorError(qualifier, source, context, name);
      }

      // Appending a rest segment makes the exact-match bitstring pattern machinery
      // match only the prefix. The $ character is illegal in Elixir identifiers,
      // so the $rest name can't collide with user variables.
      const restSegment = Type.bitstringSegment(Type.variablePattern("$rest"), {
        type: "bitstring",
      });

      const prefixPattern = Type.bitstringPattern([
        ...qualifier.match.segments,
        restSegment,
      ]);

      const skipPattern = Interpreter.#bitstringGeneratorSkipPattern(
        qualifier.match.segments,
        restSegment,
      );

      let remaining = source;

      while (true) {
        const contextClone = Interpreter.cloneContext(context);

        const frame = Interpreter.#pushGeneratedFunctionFrame(
          context,
          name,
          qualifier.arity,
        );

        try {
          if (!Interpreter.isMatched(prefixPattern, remaining, contextClone)) {
            const skipContext = Interpreter.cloneContext(context);

            if (!Interpreter.isMatched(skipPattern, remaining, skipContext)) {
              break;
            }

            remaining = skipContext.vars.__matched__["$rest"];
            continue;
          }

          remaining = contextClone.vars.__matched__["$rest"];
          delete contextClone.vars.__matched__["$rest"];

          Interpreter.updateVarsToMatchedValues(contextClone);

          Interpreter.#walkComprehension(
            qualifiers,
            index + 1,
            contextClone,
            onLeaf,
            name,
            frame,
          );
        } finally {
          if (frame) {
            CallStack.pop();
          }
        }
      }

      return;
    }

    // A match in the source stays pending on a throwaway copy: later qualifiers can't see it.
    const source = qualifier.body(Interpreter.cloneContext(context));

    if (outerFrame) {
      outerFrame.hidden = true;
    }

    const list = Elixir_Enum["to_list/1"](source);

    for (const item of Type.listItems(list)) {
      const contextClone = Interpreter.cloneContext(context);

      const frame = Interpreter.#pushGeneratedFunctionFrame(
        context,
        name,
        qualifier.arity,
      );

      try {
        if (!Interpreter.isMatched(qualifier.match, item, contextClone)) {
          continue;
        }

        Interpreter.updateVarsToMatchedValues(contextClone);

        if (!Interpreter.#evaluateGuards(qualifier.guards, contextClone)) {
          continue;
        }

        Interpreter.#walkComprehension(
          qualifiers,
          index + 1,
          contextClone,
          onLeaf,
          name,
          frame,
        );
      } finally {
        if (frame) {
          CallStack.pop();
        }
      }
    }
  }

  // SYNC/ASYNC PAIR: When modifying this function, also update #walkComprehension().
  // Deps: [Enum.to_list/1]
  static async #asyncWalkComprehension(
    qualifiers,
    index,
    context,
    onLeaf,
    name,
    outerFrame = null,
  ) {
    if (index === qualifiers.length) {
      await onLeaf(context);
      return;
    }

    const qualifier = qualifiers[index];
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const qualifierType = qualifier.type;

    if (qualifierType === "filter") {
      if (Type.isTruthy(await qualifier.filter(context))) {
        // Commits in place: the context is the per-item clone the generator made.
        Interpreter.updateVarsToMatchedValues(context);

        await Interpreter.#asyncWalkComprehension(
          qualifiers,
          index + 1,
          context,
          onLeaf,
          name,
          outerFrame,
        );
      }

      return;
    }

    if (qualifierType === "bitstring_generator") {
      // A match in the source stays pending on a throwaway copy: later qualifiers can't see it.
      const source = await qualifier.body(Interpreter.cloneContext(context));

      if (outerFrame) {
        outerFrame.hidden = true;
      }

      if (!Type.isBitstring(source)) {
        Interpreter.#raiseBadGeneratorError(qualifier, source, context, name);
      }

      // Appending a rest segment makes the exact-match bitstring pattern machinery
      // match only the prefix. The $ character is illegal in Elixir identifiers,
      // so the $rest name can't collide with user variables.
      const restSegment = Type.bitstringSegment(Type.variablePattern("$rest"), {
        type: "bitstring",
      });

      const prefixPattern = Type.bitstringPattern([
        ...qualifier.match.segments,
        restSegment,
      ]);

      const skipPattern = Interpreter.#bitstringGeneratorSkipPattern(
        qualifier.match.segments,
        restSegment,
      );

      let remaining = source;

      while (true) {
        const contextClone = Interpreter.cloneContext(context);

        const frame = Interpreter.#pushGeneratedFunctionFrame(
          context,
          name,
          qualifier.arity,
        );

        try {
          if (!Interpreter.isMatched(prefixPattern, remaining, contextClone)) {
            const skipContext = Interpreter.cloneContext(context);

            if (!Interpreter.isMatched(skipPattern, remaining, skipContext)) {
              break;
            }

            remaining = skipContext.vars.__matched__["$rest"];
            continue;
          }

          remaining = contextClone.vars.__matched__["$rest"];
          delete contextClone.vars.__matched__["$rest"];

          Interpreter.updateVarsToMatchedValues(contextClone);

          await Interpreter.#asyncWalkComprehension(
            qualifiers,
            index + 1,
            contextClone,
            onLeaf,
            name,
            frame,
          );
        } finally {
          if (frame) {
            CallStack.pop();
          }
        }
      }

      return;
    }

    // A match in the source stays pending on a throwaway copy: later qualifiers can't see it.
    const source = await qualifier.body(Interpreter.cloneContext(context));

    if (outerFrame) {
      outerFrame.hidden = true;
    }

    const list = Elixir_Enum["to_list/1"](source);

    for (const item of Type.listItems(list)) {
      const contextClone = Interpreter.cloneContext(context);

      const frame = Interpreter.#pushGeneratedFunctionFrame(
        context,
        name,
        qualifier.arity,
      );

      try {
        if (!Interpreter.isMatched(qualifier.match, item, contextClone)) {
          continue;
        }

        Interpreter.updateVarsToMatchedValues(contextClone);

        if (!Interpreter.#evaluateGuards(qualifier.guards, contextClone)) {
          continue;
        }

        await Interpreter.#asyncWalkComprehension(
          qualifiers,
          index + 1,
          contextClone,
          onLeaf,
          name,
          frame,
        );
      } finally {
        if (frame) {
          CallStack.pop();
        }
      }
    }
  }

  // The line is the one the with is on.
  // SYNC/ASYNC PAIR: When modifying this function, also update #asyncWithElse().
  static #withElse(value, elseClauses, context, name, elseArity, line) {
    // A `with` without else clauses returns the unmatched value as-is.
    if (elseClauses.length === 0) {
      return value;
    }

    // The clauses before moved the line, but the BEAM calls the function from the line of the with.
    if (name !== null) {
      Interpreter.setFrameLine(line);
    }

    const frame = Interpreter.#pushGeneratedFunctionFrame(
      context,
      name,
      elseArity,
    );

    try {
      return Interpreter.#evaluateMatchingClause(
        value,
        elseClauses,
        context,
        Interpreter.raiseWithClauseError,
      );
    } finally {
      if (frame) {
        CallStack.pop();
      }
    }
  }

  // SYNC/ASYNC PAIR: When modifying this function, also update #withElse().
  static async #asyncWithElse(
    value,
    elseClauses,
    context,
    name,
    elseArity,
    line,
  ) {
    // A `with` without else clauses returns the unmatched value as-is.
    if (elseClauses.length === 0) {
      return value;
    }

    // The clauses before moved the line, but the BEAM calls the function from the line of the with.
    if (name !== null) {
      Interpreter.setFrameLine(line);
    }

    const frame = Interpreter.#pushGeneratedFunctionFrame(
      context,
      name,
      elseArity,
    );

    try {
      return await Interpreter.#asyncEvaluateMatchingClause(
        value,
        elseClauses,
        context,
        Interpreter.raiseWithClauseError,
      );
    } finally {
      if (frame) {
        CallStack.pop();
      }
    }
  }
}

const $ = Interpreter;

// It's kept outside the class, as private static fields are slow in the es2021 bundle. The mode it
// passes to the step is whether numbers compare exactly. Only keys are sorted, always exactly.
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
