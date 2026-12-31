"use strict";

import Bitstring from "../bitstring.mjs";
import CallStack from "../erts/call_stack.mjs";
import ERTS from "../erts.mjs";
import Inspector from "../inspector.mjs";
import Interpreter from "../interpreter.mjs";
import ProcessExit from "./process_exit.mjs";
import Type from "../type.mjs";

// The functions whose failed call has the map a key is missing from among its args, with the
// position of the map.
const KEY_ERROR_MAP_INDEXES = {
  "Elixir.Map": {"get_and_update!/3": 0, "update!/3": 0},
  erlang: {"map_get/2": 1},
  maps: {"get/2": 1, "update/3": 2},
};

// The parts worked out for an error of kind error, in the order they're worked out in. The type comes
// after the text, because a text that can't be derived changes the type to its raw form.
const PARTS = ["struct", "blamedStruct", "text", "type"];

// How far the derivation of each error's parts got, by error. It isn't kept in private fields, because
// ChromeDriver counts those among the error's first five properties, which must include the message
// (see the end of the file). Every boxed error is in it, which is() relies on.
const derivations = new WeakMap();

// What was raised is carried by kind, value and stacktrace. The rest is worked out from them, each
// part at its first read, and kept:
//
//   * struct - the normalized exception form of a raw reason in value, which rescue matches against
//     and gets
//   * blamedStruct - the same exception in its display form. What rescue sees and what an error
//     report shows differ, since blame/2 callbacks refine the struct against the stacktrace
//   * type and text - the two parts message is composed of: what was raised (the exception module,
//     or the kind for a throw or an exit) and what it says about itself
//   * message - the report a browser prints when the error goes uncaught
//   * cause - the JS error a Hologram.JSError was made from, which Chrome prints after the report, with
//     its own stack (other browsers weren't checked). It's set along with the message, and other errors
//     don't have it
//
// A throw or an exit has no struct and no blamedStruct.
//
// A browser takes the message of an uncaught error only from a real own property, set by the time
// the error is last thrown. So an error builds its whole report as soon as it's constructed, unless
// the deferring flag says that a catcher will see to it.
//
// Extra enumerable own properties on a thrown Error blank out the message that the browser's
// uncaught-error reporting surfaces (and that Wallaby/chromedriver capture), so all of the above are
// non-enumerable or accessors on the prototype.
export default class HologramBoxedError extends Error {
  // On while a JS frame further up the synchronous stack catches every boxed error and passes it to
  // settle() before letting it out to a place where the flag is off. While it's on, errors don't
  // build their report, as most of them are caught by code that never reads it. It must never stay
  // on across an await. A catcher is always:
  //
  //   const previous = HologramBoxedError.deferring;
  //   HologramBoxedError.deferring = true;
  //   try { ... } catch (error) { throw HologramBoxedError.settle(error, previous); }
  //   finally { HologramBoxedError.deferring = previous; }
  //
  // The flag is written directly, because a call in the finally block can overflow the JS stack and
  // leave the flag on.
  static deferring = false;

  // On while an error in its raw form works out its parts and report. Terms are then printed without
  // the default inspect_fun, as that may be what raised the error, and would raise again for its report.
  static isRawForm = false;

  // Set while an error is deriving its struct and message. Both run transpiled Elixir, which can
  // itself raise - a port that isn't in the bundle, a formatter that fails on the term it is
  // given. Deriving that inner error would run the same code and raise the same way, so an error
  // raised while a derivation is under way isn't derived: it keeps the raw form it arrived in, and
  // the outer derivation fails with it rather than the two of them looping until the JavaScript
  // stack is exhausted. Actions run sequentially, so a single flag is enough - the same reasoning
  // the shadow call stack rests on.
  static #isDeriving = false;

  // The map a key is missing from, when the raising frame's args have it, or nil. A KeyError has it
  // whether or not the code that builds error messages is there.
  static keyErrorTerm(boxedStacktrace) {
    const frame = CallStack.unboxTopFrame(boxedStacktrace);

    if (frame === null || !Type.isProperList(frame.arityOrArgs)) {
      return Type.nil();
    }

    const args = Type.listToArray(frame.arityOrArgs);
    const module = Type.atomText(frame.module);
    const functionName = Type.atomText(frame.function);
    const index =
      KEY_ERROR_MAP_INDEXES[module]?.[`${functionName}/${args.length}`];

    return index === undefined ? Type.nil() : args[index];
  }

  // The text of an exception struct without the code that builds its message: the message field when
  // it's a binary, else the inspected struct. A custom default inspect_fun that raises is left out, as
  // reading a message must not raise. Returns a JS string.
  static rawMessage(struct) {
    const message = Type.mapGet(struct, Type.atom("message"));

    if (message !== undefined && Type.isBinary(message)) {
      return Bitstring.toDisplayText(message);
    }

    try {
      return Interpreter.inspect(struct);
    } catch (error) {
      if ($.isRawForm || !$.isError(error)) {
        throw error;
      }

      $.isRawForm = true;

      try {
        return Interpreter.inspect(struct);
      } finally {
        $.isRawForm = false;
      }
    }
  }

  // The exception struct Exception.normalize/3 gives the reason, built without that function, so
  // rescue still catches the error when it can't be used. To stay small, it leaves out what the
  // function adds: the details of why a call failed, and the message about a key read from a term
  // that isn't a map.
  static rawStruct(reason, boxedStacktrace) {
    // Elixir below 1.20, which has BadStructError, wraps a struct whose __exception__ isn't true in an
    // ErlangError.
    if (
      Type.isException(reason) &&
      (Type.isTrue(Type.mapGet(reason, Type.atom("__exception__"))) ||
        !Interpreter.moduleProxy(Type.alias("BadStructError")))
    ) {
      return reason;
    }

    let struct = null;

    if (Type.isAtom(reason)) {
      struct = $.#rawStructOfAtom(Type.atomToString(reason), boxedStacktrace);
    } else if (Type.isTuple(reason) && Type.tupleSize(reason) > 0) {
      const [tag, ...terms] = Type.tupleToArray(reason);

      struct = $.#rawStructOfTaggedTuple(
        Type.atomText(tag),
        terms,
        boxedStacktrace,
      );
    }

    return (
      struct ??
      $.#exceptionStruct("ErlangError", [
        ["original", reason],
        ["reason", Type.nil()],
      ])
    );
  }

  // Builds an error that leaves building its report to rederive(), whatever the deferring flag is.
  // It's for a raise that sets the stacktrace itself, which has to call rederive() before throwing
  // the error. Otherwise the report would be built twice, running the exception's code each time.
  // It's also for an error that code most likely catches without reading its report. A catcher has to
  // pass that one to settle() before it gets out to the browser.
  static underived(value, kind = Type.atom("error")) {
    return new $(value, kind, false);
  }

  constructor(value, kind = Type.atom("error"), isReported = true) {
    // No message is given, as that would define an own property in front of the accessor.
    super();

    derivations.set(this, {
      // The text of the JS error that stopped the derivation, which the raw form names.
      fault: null,

      // The hint of an undef without a stacktrace (see hint).
      hint: null,

      // Whether the parts that aren't worked out yet take their raw form.
      isRaw: $.#isDeriving,

      // The most entries the boxed stacktrace has (see maxTraceDepth).
      maxTraceDepth: CallStack.maxTraceDepth(),

      // The parts worked out so far, by name.
      parts: {},

      // Whether the parts derive from the error's stacktrace, rather than from an empty one.
      readsStacktrace: false,

      // The boxed stacktrace the parts derive from, once one of them needed it.
      trace: null,
    });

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
    // the stack as this error propagates. Writing it doesn't change the parts
    // already worked out, only rederive() does.
    Object.defineProperty(this, "stacktrace", {
      value: CallStack.snapshot(),
      writable: true,
      configurable: true,
    });

    if (isReported && !$.deferring) {
      this.#buildReport();
    }
  }

  // Whether a thrown value is a boxed error. JS code can throw anything, and checking the class of a
  // proxy runs the app's code, which can throw. Looking the value up doesn't run any, and a proxy
  // around a boxed error isn't one.
  static is(value) {
    return derivations.has(value);
  }

  // Tells whether a thrown value is a boxed error of kind error, rather than a throw, an exit or a JS
  // error. Checking the struct instead would work it out, which most code that asks doesn't need.
  static isError(value) {
    return $.is(value) && Type.atomToString(value.kind) === "error";
  }

  // Ends the catching of an error by a catcher that turned the deferring flag on: writes the flag's
  // previous value back, and when that's off, builds the report of a boxed error, as nothing above
  // may do it. Returns the error to throw. A derivation that raises throws out of here instead.
  static settle(error, previous) {
    $.deferring = previous;

    if (!previous && $.is(error) && !Object.hasOwn(error, "message")) {
      error.#buildReport();
    }

    return error;
  }

  // Calls the function with the deferring flag off, for code that can let an error out to the
  // browser under an active catcher, like a DOM event listener. Returns the function's result. An
  // error made with underived() can leave the function without its report, so it's settled here.
  static withoutDeferring(fn) {
    const previous = $.deferring;
    $.deferring = false;

    try {
      return fn();
    } catch (error) {
      throw $.settle(error, previous);
    } finally {
      $.deferring = previous;
    }
  }

  // Like withoutDeferring(), but builds the report of an error that leaves the function also when the
  // flag was on. It's for a function whose errors go where no catcher can settle them. The error can be
  // read long after the code that called the function ran on, which changes the lines of the frames it
  // shares with the error's stacktrace. So the stacktrace gets copies of them. One given to
  // :erlang.raise/3 is boxed already and stays as it is.
  static withReport(fn) {
    const previous = $.deferring;
    $.deferring = false;

    try {
      return fn();
    } catch (error) {
      if ($.is(error) && Array.isArray(error.stacktrace)) {
        error.stacktrace = error.stacktrace.map((frame) => ({...frame}));
      }

      throw $.settle(error, false);
    } finally {
      $.deferring = previous;
    }
  }

  get blamedStruct() {
    return this.#part("blamedStruct");
  }

  // A JS string that the message of an undef adds when the error's stacktrace is empty, or null. With a
  // stacktrace, its top frame has the hint (see CallStack). The hint isn't part of the error's Erlang
  // terms, so with client stacktraces off it's lost wherever only those are passed on, for example
  // when :erlang.raise/3 raises the error again with its empty stacktrace, or in GenServer crash
  // reports.
  get hint() {
    return this.#derivation().hint;
  }

  // The parts already worked out don't change, only rederive() works them out with the hint.
  set hint(hint) {
    this.#derivation().hint = hint;
  }

  // The most entries the error's boxed stacktrace has. The BEAM cuts the trace when the error is
  // raised, so a later change of the backtrace_depth flag doesn't matter. An error that takes over
  // the stacktrace of another one has to take this over too.
  get maxTraceDepth() {
    return this.#derivation().maxTraceDepth;
  }

  set maxTraceDepth(maxTraceDepth) {
    this.#derivation().maxTraceDepth = maxTraceDepth;
  }

  get message() {
    return this.#buildReport();
  }

  // Runs only while there's no own message, as the property it defines hides the accessor.
  set message(message) {
    Object.defineProperty(this, "message", {
      value: message,
      writable: true,
      configurable: true,
    });
  }

  // Returns the JS object that a Hologram.JSError was made from, or null for any other error. It's found
  // through the struct, so an error that raises the struct again has it too. It's also null for a thrown
  // value that wasn't boxed as a native object, like a primitive or a plain object, which was copied to a
  // map, and for a struct that came from a web worker, as the object is there.
  get originalError() {
    if (
      !HologramBoxedError.isError(this) ||
      !Type.isStruct(this.value, "Hologram.JSError")
    ) {
      return null;
    }

    const nativeValue = Type.mapGet(this.value, Type.atom("value"));

    if (
      nativeValue === undefined ||
      !Type.isNativeValueStruct(nativeValue) ||
      Type.mapGet(nativeValue, Type.atom("type")) !== Type.atom("object")
    ) {
      return null;
    }

    const ref = Type.mapGet(nativeValue, Type.atom("value"));

    // App code can build the struct itself, with anything in it.
    return ref !== undefined && Type.isReference(ref)
      ? ERTS.nativeObjectRegistry.get(ref)
      : null;
  }

  get struct() {
    return this.#part("struct");
  }

  get text() {
    return this.#part("text");
  }

  get type() {
    return this.#part("type");
  }

  // Drops the parts worked out so far, for them to derive from the stacktrace
  // the error now carries. They may depend on the raising frame's args and
  // error_info, which :erlang.error/3 attaches only after construction. A throw
  // or an exit has no struct, but its message shows the stacktrace, which may
  // have been replaced since construction.
  rederive() {
    this.#derivation().fault = null;
    this.#derivation().isRaw = $.#isDeriving;
    this.#derivation().readsStacktrace = true;
    this.#derivation().trace = null;
    delete this.message;

    // The text of a throw or an exit doesn't depend on the stacktrace.
    if (Type.atomToString(this.kind) === "error") {
      this.#derivation().parts = {};
    }

    if (!$.deferring) {
      this.#buildReport();
    }
  }

  // Works out all the parts, then sets the message to the report and returns it. The parts come
  // first, because #report() replaces what a part raises with a shorter message. The cause is defined
  // after the message, also when the report is built again (see the end of the file).
  #buildReport() {
    delete this.cause;

    this.#part("text");
    this.#part("type");

    this.message = this.#guardDerivation(() => $.#report(this));

    const original = this.originalError;

    if (original !== null) {
      Object.defineProperty(this, "cause", {
        value: original,
        writable: true,
        configurable: true,
      });
    }

    return this.message;
  }

  #derivation() {
    return derivations.get(this);
  }

  // Runs a step of the derivation, and when it throws, leaves the error in its raw form before
  // throwing on. A struct already worked out stays, since rescue may have given it to the code. A
  // throw or an exit keeps its form, as its raw form would only drop a custom default inspect_fun,
  // and the next read could show data that the function hides.
  #guardDerivation(step) {
    const wasDeriving = $.#isDeriving;
    const wasRawForm = $.isRawForm;
    $.#isDeriving = true;
    $.isRawForm = this.#derivation().isRaw;

    try {
      return step();
    } catch (error) {
      const {struct} = this.#derivation().parts;
      this.#derivation().parts = struct === undefined ? {} : {struct};
      this.#derivation().isRaw ||= HologramBoxedError.isError(this);

      throw error;
    } finally {
      // Reset even when the derivation raises, so the error carrying that raise out still derives.
      $.#isDeriving = wasDeriving;
      $.isRawForm = wasRawForm;
    }
  }

  // Returns the given part, working it out first, along with the parts before it, unless it's there
  // already.
  #part(name) {
    if (Type.atomToString(this.kind) !== "error") {
      return this.#partOfThrowOrExit(name);
    }

    while (!(name in this.#derivation().parts)) {
      const nextName = PARTS.find(
        (part) => !(part in this.#derivation().parts),
      );
      const wasRaw = this.#derivation().isRaw;

      try {
        this.#derivation().parts[nextName] = this.#guardDerivation(() =>
          wasRaw ? this.#rawPart(nextName) : this.#derivedPart(nextName),
        );
      } catch (error) {
        // A boxed error means the derivation raised the way Elixir code does, and it names what is
        // wrong better than this error could, so it is carried out. An exit signal that ended the
        // process in the middle of the derivation is carried out too, since nothing may go on after
        // it. Anything else is the derivation machinery itself faulting, which must not cost the
        // caller the error they raised: they keep it in its raw form, with the fault named alongside
        // so it doesn't pass unnoticed. A fault in the raw form has nothing to fall back to.
        if (wasRaw || HologramBoxedError.is(error) || ProcessExit.is(error)) {
          throw error;
        }

        this.#derivation().fault = $.#faultText(error);
      }
    }

    return this.#derivation().parts[name];
  }

  #partOfThrowOrExit(name) {
    switch (name) {
      case "text":
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        return (this.#derivation().parts.text ??= this.#guardDerivation(() =>
          this.#rawText(),
        ));

      case "type":
        return Type.atomToString(this.kind);

      default:
        return undefined;
    }
  }

  // Works out a part by running the Elixir code that refines the error. The struct is what rescue
  // gets, so it's given the stacktrace only for the reasons rescue passes it for.
  #derivedPart(name) {
    switch (name) {
      case "struct":
        return Interpreter.normalizeError(
          this.value,
          $.#isNormalizedWithStacktrace(this.value)
            ? this.#boxedTrace()
            : Type.list(),
          this.hint,
        );

      case "blamedStruct":
        return Interpreter.blameError(
          this.value,
          this.#boxedTrace(),
          this.hint,
        );

      case "type":
        return Interpreter.getErrorType(this);

      case "text":
        return Interpreter.resolveErrorMessage(
          this.#derivation().parts.blamedStruct,
        );
    }
  }

  // Works out a part of the error without the code that refines it (see rawStruct() and
  // rawMessage()). A fault that stopped the refining is named in the text so it isn't swallowed.
  #rawPart(name) {
    switch (name) {
      case "struct":
        return $.rawStruct(this.value, this.#boxedTrace());

      // The struct can have been derived before the fault, with more details than the raw one.
      case "blamedStruct":
        return this.#derivation().parts.struct;

      case "type":
        return Interpreter.inspect(
          Type.mapGet(
            this.#derivation().parts.blamedStruct,
            Type.atom("__struct__"),
          ),
        );

      case "text":
        return this.#rawText();
    }
  }

  // The text of what was raised, thrown or exited with, which names the JS error that stopped the
  // refining or, for a throw or an exit, the printing.
  #rawText() {
    const text = this.#rawValueText();

    return this.#derivation().fault === null
      ? text
      : `${text} (message derivation failed: ${this.#derivation().fault})`;
  }

  // An Inspect implementation that throws a JS error would replace this error with its own, so the
  // structs are printed as maps then. A custom default inspect_fun, which the raw form doesn't print
  // with, isn't dropped for that, as it could show data that the function hides.
  #rawValueText() {
    const isError = HologramBoxedError.isError(this);
    const {blamedStruct} = this.#derivation().parts;

    try {
      return isError
        ? $.rawMessage(blamedStruct)
        : Interpreter.inspect(this.value);
    } catch (error) {
      if (
        HologramBoxedError.is(error) ||
        ProcessExit.is(error) ||
        Inspector.hasCustomDefaultFun()
      ) {
        throw error;
      }

      if (!isError) {
        this.#derivation().fault = $.#faultText(error);
      }

      return Interpreter.inspect(
        isError ? blamedStruct : this.value,
        Type.keywordList([[Type.atom("structs"), Type.boolean(false)]]),
      );
    }
  }

  // The boxed stacktrace the parts derive from. The frames are boxed only when a part needs them, by
  // when Interpreter.catchError() has put a copy in place of a frame that is still live.
  #boxedTrace() {
    this.#derivation().trace ??= this.#derivation().readsStacktrace
      ? $.#derivationTrace(Interpreter.boxStacktrace(this))
      : Type.list();

    return this.#derivation().trace;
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
  // affordable once rendering a stacktrace stopped being a run of transpiled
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

  // The text that names a JS error. JS code can throw anything, also a value that can't be turned into
  // a string.
  static #faultText(fault) {
    try {
      return String(fault instanceof Error ? fault.message : fault);
    } catch {
      return "unprintable JavaScript value";
    }
  }

  // Returns null for an atom that has no exception of its own. The struct types are literals in the
  // calls, as the compiler finds the ones the JS builds by them.
  static #rawStructOfAtom(name, boxedStacktrace) {
    switch (name) {
      case "badarg":
        return Type.errorStruct("ArgumentError", "argument error");

      case "badarith":
        return Type.errorStruct(
          "ArithmeticError",
          "bad argument in arithmetic expression",
        );

      case "cond_clause":
        return $.#exceptionStruct("CondClauseError", []);

      case "function_clause":
        return $.#functionClauseErrorStruct(boxedStacktrace);

      case "system_limit":
        return Type.errorStruct(
          "SystemLimitError",
          "a system limit has been reached",
        );

      case "undef":
        return $.#undefinedFunctionErrorStruct(boxedStacktrace);

      default:
        return null;
    }
  }

  // Returns null for a tuple that has no exception of its own.
  static #rawStructOfTaggedTuple(tag, terms, boxedStacktrace) {
    const [term1, term2] = terms;

    switch (`${tag}/${terms.length}`) {
      case "badarg/1":
        return Type.errorStruct(
          "ArgumentError",
          `argument error: ${Interpreter.inspect(term1)}`,
        );

      case "badarity/1":
        return Type.isTupleOfSize(term1, 2)
          ? $.#exceptionStruct("BadArityError", [
              ["args", Type.tupleGet(term1, 1)],
              ["function", Type.tupleGet(term1, 0)],
            ])
          : null;

      case "badbool/2":
        return $.#exceptionStruct("BadBooleanError", [
          ["operator", term1],
          ["term", term2],
        ]);

      case "badkey/1":
      case "badkey/2":
        return $.#exceptionStruct("KeyError", [
          ["key", term1],
          ["message", Type.nil()],
          ["term", term2 ?? $.keyErrorTerm(boxedStacktrace)],
        ]);

      // Elixir 1.20 has neither the exception nor the clause.
      case "badstruct/2":
        return Interpreter.moduleProxy(Type.alias("BadStructError"))
          ? $.#exceptionStruct("BadStructError", [
              ["struct", term1],
              ["term", term2],
            ])
          : null;

      case "badfun/1":
        return $.#exceptionStruct("BadFunctionError", [["term", term1]]);

      case "badmap/1":
        return $.#exceptionStruct("BadMapError", [["term", term1]]);

      case "badmatch/1":
        return $.#exceptionStruct("MatchError", [["term", term1]]);

      case "case_clause/1":
        return $.#exceptionStruct("CaseClauseError", [["term", term1]]);

      case "else_clause/1":
        return $.#exceptionStruct("WithClauseError", [["term", term1]]);

      case "try_clause/1":
        return $.#exceptionStruct("TryClauseError", [["term", term1]]);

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

// ChromeDriver takes the text of an uncaught error from a preview of its first five own properties,
// which are stack, kind, value, stacktrace and message. With one more before the message, the text is
// empty in the browser's log, so the name isn't an own property, and the cause is defined after the
// message. Private fields count too, and come first, so the class has none. Private methods don't
// count.
Object.defineProperty(HologramBoxedError.prototype, "name", {
  value: "HologramBoxedError",
  writable: true,
  configurable: true,
});

const $ = HologramBoxedError;
