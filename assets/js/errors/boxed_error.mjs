"use strict";

import CallStack from "../erts/call_stack.mjs";
import Interpreter from "../interpreter.mjs";
import ProcessExit from "./process_exit.mjs";
import Type from "../type.mjs";

export default class HologramBoxedError extends Error {
  // Set while an error is deriving its struct and message. Both run transpiled Elixir, which can
  // itself raise - a port that isn't in the bundle, a formatter that fails on the term it is
  // given. Deriving that inner error would run the same code and raise the same way, so
  // derivation is skipped while it is already under way: the inner error keeps the raw form it
  // arrived in, and the outer derivation fails with it rather than the two of them looping until
  // the JavaScript stack is exhausted. Actions run sequentially, so a single flag is enough - the
  // same reasoning the shadow call stack rests on.
  static #isDeriving = false;

  // Builds an error whose struct, message and the parts of it are left out for the kind error, as
  // deriving them runs transpiled Elixir. It's for a raise that sets the stacktrace itself, which
  // has to call rederive() with it before throwing the error. A throw or an exit is built in full.
  static underived(value, kind = Type.atom("error")) {
    return new $(value, kind, false);
  }

  constructor(value, kind = Type.atom("error"), isDerived = true) {
    super("");

    this.name = "HologramBoxedError";

    // kind, value, stacktrace and struct are internal carriers read by the
    // try/rescue/catch machinery. They are defined as non-enumerable because
    // extra enumerable own-properties on a thrown Error blank out the message
    // that the browser's uncaught-error reporting surfaces (and that
    // Wallaby/chromedriver capture).
    Object.defineProperty(this, "kind", {
      value: kind,
      writable: true,
      configurable: true,
    });
    Object.defineProperty(this, "value", {
      value: value,
      writable: true,
      configurable: true,
    });

    // Snapshotted at construction time, while the raising frame is still on
    // the call stack - the finally-popping in the dispatch wrappers unwinds
    // the stack as this error propagates.
    Object.defineProperty(this, "stacktrace", {
      value: CallStack.snapshot(),
      writable: true,
      configurable: true,
    });

    // The two parts message is composed of: what was raised (the exception
    // module, or the kind for a throw or an exit) and what it says about
    // itself. Both are kept so a reporter can name the error without deriving
    // it a second time - a derivation that could fault where the first one
    // didn't, since it would run outside the guards below.
    Object.defineProperty(this, "type", {
      value: null,
      writable: true,
      configurable: true,
    });
    Object.defineProperty(this, "text", {
      value: null,
      writable: true,
      configurable: true,
    });

    if (Type.atomToString(kind) === "error") {
      // value carries the raw reason; struct carries its normalized exception
      // form. Normalizing here means rescue always matches against a real
      // exception struct, even when the reason is a bare term like :badarg.
      Object.defineProperty(this, "struct", {
        value: null,
        writable: true,
        configurable: true,
      });

      // blamedStruct carries the same exception in its display form - what
      // rescue sees and what an error report shows differ, since blame/2
      // callbacks refine the struct against the stacktrace.
      Object.defineProperty(this, "blamedStruct", {
        value: null,
        writable: true,
        configurable: true,
      });

      if (isDerived) {
        this.rederive(Type.list());
      }
    } else {
      this.type = Type.atomToString(kind);
      this.text = Interpreter.inspect(value);
      this.message = $.#report(this);
    }
  }

  // Derives, or derives again, the normalized struct, its blamed counterpart and the display
  // message using the given boxed stacktrace. Both derivations may depend on
  // the raising frame's args and error_info, which :erlang.error/3 attaches
  // only after construction. The struct is what rescue gets, so it's given the
  // stacktrace only for the reasons rescue passes it for. A throw or an exit has
  // no struct, but its message shows the stacktrace, which may have been
  // replaced since construction.
  rederive(boxedStacktrace) {
    if (Type.atomToString(this.kind) !== "error") {
      this.message = $.#report(this);
      return;
    }

    const derivationTrace = $.#derivationTrace(boxedStacktrace);

    if (HologramBoxedError.#isDeriving) {
      this.#takeRawForm(derivationTrace);
      return;
    }

    HologramBoxedError.#isDeriving = true;

    try {
      this.struct = Interpreter.normalizeError(
        this.value,
        $.#isNormalizedWithStacktrace(this.value)
          ? derivationTrace
          : Type.list(),
      );

      this.blamedStruct = Interpreter.blameError(this.value, derivationTrace);

      this.type = Interpreter.getErrorType(this);
      this.text = Interpreter.resolveErrorMessage(this.blamedStruct);

      this.message = $.#report(this);
    } catch (error) {
      // A boxed error means the derivation raised the way Elixir code does, and it names what is
      // wrong better than this error could - it is carried out, having already taken its raw form
      // above. Anything else is the derivation machinery itself faulting, which must not cost the
      // caller the error they raised: they keep it in its raw form, with the fault named alongside
      // so it doesn't pass unnoticed. An exit signal that ended the process in the middle of the
      // derivation is carried out too, since nothing may go on after it.
      if (error instanceof HologramBoxedError || ProcessExit.is(error)) {
        throw error;
      }

      this.#takeRawForm(derivationTrace, error);
    } finally {
      // Reset even when the derivation raises, so the error carrying that raise out still derives.
      HologramBoxedError.#isDeriving = false;
    }
  }

  // The stacktrace the derivations read. They take the length of the top frame's args, which an
  // improper list doesn't have, so there the frame gets arity 0 in place of the args. The error's
  // own stacktrace keeps the args as given.
  static #derivationTrace(boxedStacktrace) {
    const topFrame = CallStack.unboxTopFrame(boxedStacktrace);

    if (topFrame === null || !Type.isImproperList(topFrame.arityOrArgs)) {
      return boxedStacktrace;
    }

    const [boxedTopFrame, ...boxedCallerFrames] =
      Type.listItems(boxedStacktrace);

    const [module, functionName, , location] = Type.tupleToArray(boxedTopFrame);

    return Type.list([
      Type.tuple([module, functionName, Type.integer(0), location]),
      ...boxedCallerFrames,
    ]);
  }

  // What a browser prints when the error goes uncaught: the report the server
  // would print for it, padded so the name the browser labels it with stands on
  // its own line and the frames the browser adds below stand apart from the
  // Elixir ones above them.
  //
  // Carried as the message rather than written when the error is reported,
  // because a browser can read the message when the error is thrown - WebKit
  // does - which is before any handler of ours runs. That only became
  // affordable once rendering a stacktrace stopped being a run of interpreted
  // Elixir: it is a few string joins over frames already in hand.
  static #report(error) {
    try {
      return `\n\n${Interpreter.formatBoxedError(error)}\nJavaScript stacktrace:`;
    } catch (renderingError) {
      // An exit signal ended the process in the middle of the rendering, so nothing may go on.
      if (ProcessExit.is(renderingError)) {
        throw renderingError;
      }

      // Rendering runs the ported Exception and inspects each frame's terms,
      // either of which can fault on a term that resists it. Naming what was
      // raised is worth more than saying nothing at all.
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      return `(${error.type}) ${error.text}`;
    }
  }

  // Tells whether rescue normalizes the reason with the stacktrace. Elixir's compiler passes it only
  // for these reasons (dynamic_normalize/3 in elixir_erl_try.erl), so a rescued exception lacks the
  // details that the raising frame's error_info would add for any other reason. A clause naming only
  // KeyError also passes it for {:badkey, key, map}, which normalizes the same either way.
  static #isNormalizedWithStacktrace(reason) {
    if (Type.isAtom(reason)) {
      return ["badarg", "function_clause", "system_limit", "undef"].includes(
        Type.atomToString(reason),
      );
    }

    if (!Type.isTuple(reason) || Type.tupleSize(reason) !== 2) {
      return false;
    }

    const tag = Type.tupleGet(reason, 0);

    return (
      Type.isAtom(tag) && ["badarg", "badkey"].includes(Type.atomToString(tag))
    );
  }

  // The error as it arrived, with no Elixir run to refine it: an exception struct stands as its
  // own normalized and blamed form, a bare reason has neither, and the message states what was
  // raised instead of what the exception would have said about itself. A derivation error is the
  // fault that stopped the refining, named so it isn't swallowed.
  #takeRawForm(boxedStacktrace, derivationError = null) {
    this.struct = Type.isStruct(this.value)
      ? this.value
      : $.#structOfRawReason(this.value, boxedStacktrace);
    this.blamedStruct = this.struct;

    this.type =
      this.struct === null
        ? "error"
        : Interpreter.inspect(
            Type.mapGet(this.struct, Type.atom("__struct__")),
          );

    const fault =
      derivationError === null
        ? ""
        : ` (message derivation failed: ${derivationError.message})`;

    this.text = `${Interpreter.inspect(this.value)}${fault}`;
    this.message = $.#report(this);
  }

  // The exception struct Exception.normalize/3 gives the raw reasons the runtime raises in place
  // of a struct, built here without running Elixir, so rescue still catches them while a message
  // is being derived, as it did when they were raised as structs. Any other reason gives null.
  static #structOfRawReason(reason, boxedStacktrace) {
    if (Type.isAtom(reason)) {
      switch (Type.atomToString(reason)) {
        case "function_clause":
          return $.#functionClauseErrorStruct(boxedStacktrace);

        case "undef":
          return $.#undefinedFunctionErrorStruct(boxedStacktrace);

        default:
          return null;
      }
    }

    if (
      !Type.isTuple(reason) ||
      Type.tupleSize(reason) !== 2 ||
      !Type.isAtom(Type.tupleGet(reason, 0))
    ) {
      return null;
    }

    const term = Type.tupleGet(reason, 1);

    switch (Type.atomToString(Type.tupleGet(reason, 0))) {
      case "badarity":
        if (!Type.isTuple(term) || Type.tupleSize(term) !== 2) {
          return null;
        }

        return $.#exceptionStruct("BadArityError", [
          ["args", Type.tupleGet(term, 1)],
          ["function", Type.tupleGet(term, 0)],
        ]);

      case "badfun":
        return $.#exceptionStruct("BadFunctionError", [["term", term]]);

      case "badmap":
        return $.#exceptionStruct("BadMapError", [["term", term]]);

      default:
        return null;
    }
  }

  // The FunctionClauseError Exception.normalize/3 gives function_clause: the function that no
  // clause matched is read from the raising frame. The args, clauses and kind stay nil, as only
  // blame/2 fills them in.
  static #functionClauseErrorStruct(boxedStacktrace) {
    const [module, functionName, arity] = $.#topFrameMfa(boxedStacktrace);
    const nil = Type.nil();

    return $.#exceptionStruct("FunctionClauseError", [
      ["args", nil],
      ["arity", arity],
      ["clauses", nil],
      ["function", functionName],
      ["kind", nil],
      ["module", module],
    ]);
  }

  // The module, function and arity of the raising frame, as Exception.normalize/3 reads them: all
  // nil without a frame in the {module, function, arity_or_args, location} shape.
  static #topFrameMfa(boxedStacktrace) {
    const topFrame = CallStack.unboxTopFrame(boxedStacktrace);

    if (topFrame === null) {
      return [Type.nil(), Type.nil(), Type.nil()];
    }

    const arity = Type.isList(topFrame.arityOrArgs)
      ? Type.integer(Type.listLength(topFrame.arityOrArgs))
      : topFrame.arityOrArgs;

    return [topFrame.module, topFrame.function, arity];
  }

  // The UndefinedFunctionError Exception.normalize/3 gives undef: the missing function is read
  // from the raising frame. The reason and message stay nil for message/1 to work out.
  static #undefinedFunctionErrorStruct(boxedStacktrace) {
    const [module, functionName, arity] = $.#topFrameMfa(boxedStacktrace);
    const nil = Type.nil();

    return $.#exceptionStruct("UndefinedFunctionError", [
      ["arity", arity],
      ["function", functionName],
      ["message", nil],
      ["module", module],
      ["reason", nil],
    ]);
  }

  static #exceptionStruct(aliasStr, fields) {
    return Type.struct(aliasStr, [
      [Type.atom("__exception__"), Type.boolean(true)],
      ...fields.map(([name, value]) => [Type.atom(name), value]),
    ]);
  }
}

const $ = HologramBoxedError;
