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

// The most nested derivations in which a value is still printed with the app's code. The second one is
// for JS code in a callback that catches an error and reads its message.
const MAX_INSPECTING_DERIVATIONS = 2;

// What stands for a value in a text when nothing else can be shown of it.
const UNINSPECTABLE_TEXT = "a value that can't be inspected";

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
//     or the kind for a throw or an exit) and what it says about itself, with the notes added to it
//     (see addNote())
//   * message - the report a browser prints when the error goes uncaught
//   * cause - the JS error a Hologram.JSError was made from, which Chrome prints after the report, with
//     its own stack (other browsers weren't checked). It's set along with the message, and other errors
//     don't have it
//
// A throw or an exit has no struct and no blamedStruct.
//
// Working the parts out runs the app's code, like message/1, blame/2 and Inspect implementations. When
// that code fails, whether it raises, throws, exits or faults with a JS error, the error stays the one
// that was raised: its parts take their raw form, and the text names the failure. Two things are still
// thrown to the code that reads a part: a ProcessExit, and what normalizing raises when the struct
// itself is read, as rescue does.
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
  // An error that nobody gets, like the one a spawned process fails with, isn't passed to settle().
  //
  // The flag is written directly, because a call in the finally block can overflow the JS stack and
  // leave the flag on.
  static deferring = false;

  // How many derivations are running, each inside the one before it. Steps of the same error's
  // derivation count once. An Inspect implementation can call JS whose callback raises an error with
  // the same struct, and that error's text runs the implementation again. Without a limit, that goes
  // on until the JavaScript stack is exhausted (see #inspectedText()).
  static #derivationDepth = 0;

  // The derivation of the error whose struct and message are being worked out, or null. Both run
  // transpiled Elixir, which can itself raise - a port that isn't in the bundle, a formatter that
  // fails on the term it is given. Deriving that inner error would run the same code and raise the
  // same way, so an error raised while a derivation is under way isn't derived: it keeps the raw
  // form it arrived in, and the outer error names it as what its derivation failed with, rather than
  // the two of them looping until the JavaScript stack is exhausted. Actions run
  // sequentially, so a single field is enough - the same reasoning the shadow call stack rests on.
  static #runningDerivation = null;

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

  // Whether an error of the app's code leaves the stubs of the error bundle, as it leaves the functions
  // they stand for: a throw, an exit or an exit signal that ended the process. The stubs name any other
  // error in the text they give.
  static leavesStub(error) {
    return ProcessExit.is(error) || ($.is(error) && !$.isError(error));
  }

  // The text of an exception struct for the stubs of the error bundle, without the code that builds its
  // message: the message field when it's a binary, else the inspected struct (see #inspectedText()).
  // When the exception's own message/1 was called and failed, messageFailure tells how: {error} has
  // what it threw, and {returned} what it returned in place of a string. The text names that failure,
  // or else the one of the inspecting. A throw or an exit from the inspecting leaves the stub, also when
  // message/1 failed. Returns a JS string.
  static rawMessage(struct, messageFailure = null) {
    const fault =
      messageFailure === null ? null : $.#messageFaultText(messageFailure);

    return $.#textWithFault(
      $.#ownMessage(struct) ?? $.#inspectedText(struct, null, fault),
      fault,
    );
  }

  // The exception struct of an error with the reason, and its type and text (JS strings), in their raw
  // form, for code that failed to work them out. It passes {error} with what was thrown, and the text names that failure.
  // Only a ProcessExit is thrown on.
  static rawParts(reason, boxedStacktrace, failure) {
    const fault = $.#messageFaultText(failure);
    const derivation = {catchesExit: false, fault};
    const struct = $.rawStruct(reason, boxedStacktrace, derivation);

    return {
      struct,
      text: $.#textWithFault(
        $.#ownMessage(struct) ?? $.#inspectedText(struct, derivation),
        fault,
      ),
      type: $.#moduleText(struct),
    };
  }

  // The exception struct Exception.normalize/3 gives the reason, built without that function, so
  // rescue still catches the error when it can't be used. To stay small, it leaves out what the
  // function adds: the details of why a call failed, and the message about a key read from a term
  // that isn't a map. A message with a value that can't be inspected names the failure. The derivation
  // is the one of the error the struct is for, or null for the stubs of the error bundle, and tells
  // which failures are thrown on instead (see #inspectedText()).
  static rawStruct(reason, boxedStacktrace, derivation = null) {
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
        derivation,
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
      // Whether a ProcessExit counts as a fault (see settleEnding()).
      catchesExit: false,

      // The text of what stopped the derivation, which the raw form names.
      fault: null,

      // The hint of an undef without a stacktrace (see hint).
      hint: null,

      // Whether the parts that aren't worked out yet take their raw form.
      isRaw: $.#runningDerivation !== null,

      // The most entries the boxed stacktrace has (see maxTraceDepth).
      maxTraceDepth: CallStack.maxTraceDepth(),

      // The notes the text ends with (see addNote()).
      notes: [],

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

  // Returns the text (a JS string) of the inspected value, for a report that must be printed whatever
  // the app's code does. When inspecting fails, the text has the structs as maps, or doesn't show the
  // value at all, and names the failure (see #inspectedText()). Code that failed to give the value a
  // better text passes {error} with what was thrown, and the text names that failure instead. Only a
  // ProcessExit is thrown on. The options are the ones of Kernel.inspect/2.
  static safeInspect(value, failure = null, opts = undefined) {
    const fault = failure === null ? null : $.#messageFaultText(failure);

    return $.#textWithFault(
      $.#inspectedText(value, {catchesExit: false, fault}, null, opts),
      fault,
    );
  }

  // Ends the catching of an error by a catcher that turned the deferring flag on: writes the flag's
  // previous value back, and when that's off, builds the report of a boxed error, as nothing above
  // may do it. Returns the error to throw. When an exit signal ends the process while the report is
  // built, the ProcessExit is thrown out of here instead.
  static settle(error, previous) {
    $.deferring = previous;

    if (!previous && $.is(error) && !Object.hasOwn(error, "message")) {
      error.#buildReport();
    }

    return error;
  }

  // Like settle(), but for an error that is about to end its process. An exit signal that arrives while
  // the parts or the report are worked out doesn't replace the error then: its ProcessExit counts as a
  // fault, like any other failure. That holds for later reads of the error too.
  static settleEnding(error, previous) {
    if ($.is(error)) {
      derivations.get(error).catchesExit = true;
    }

    return $.settle(error, previous);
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

  // The error's own text, followed by the notes, each in a paragraph of its own. A text that ends with
  // a newline, like one that lists args, still ends with one after a note.
  get text() {
    return this.#derivation().notes.reduce(
      (text, note) =>
        text.endsWith("\n") ? `${text}\n${note}\n` : `${text}\n\n${note}`,
      this.#part("text"),
    );
  }

  get type() {
    return this.#part("type");
  }

  // Adds a note (a JS string) after the error's own text, for code that catches the error, knows more
  // about it and throws it on. Only what a developer reads has the note: the report and the text. It
  // isn't part of the error's Erlang terms, so the struct and Exception.message/1 don't have it, and
  // an error made from those terms loses it. Like rederive(), it builds the report again.
  addNote(note) {
    this.#derivation().notes.push(note);
    delete this.message;

    if (!$.deferring) {
      this.#buildReport();
    }
  }

  // Drops the parts worked out so far, for them to derive from the stacktrace
  // the error now carries. They may depend on the raising frame's args and
  // error_info, which :erlang.error/3 attaches only after construction. A throw
  // or an exit has no struct, but its message shows the stacktrace, which may
  // have been replaced since construction.
  rederive() {
    this.#derivation().fault = null;
    this.#derivation().isRaw = $.#runningDerivation !== null;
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
  // throwing on. A struct already worked out stays, since rescue may have given it to the code.
  #guardDerivation(step) {
    try {
      return $.#runDerivation(this.#derivation(), step);
    } catch (error) {
      const {struct} = this.#derivation().parts;
      this.#derivation().parts = struct === undefined ? {} : {struct};
      this.#derivation().isRaw = true;

      throw error;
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
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      const derivedText = this.#derivation().parts.text;

      try {
        this.#derivation().parts[nextName] = this.#guardDerivation(() =>
          wasRaw ? this.#rawPart(nextName) : this.#derivedPart(nextName),
        );
      } catch (error) {
        // An exit signal that ended the process in the middle of the derivation is carried out, since
        // nothing may go on after it.
        if (ProcessExit.is(error) && !this.#derivation().catchesExit) {
          throw error;
        }

        // Any other failure must not cost the caller the error they raised: they keep it in its raw
        // form, with the failure named alongside so it doesn't pass unnoticed.
        this.#derivation().fault ??= $.#faultText(error, this.#derivation());

        // Code that reads the struct, like rescue, gets what normalizing raised, as on the server. A
        // failure in the raw form has nothing to fall back to.
        if (wasRaw || (name === "struct" && $.is(error))) {
          throw $.settle(error, $.deferring);
        }

        // A text that was worked out stays when only the type fails, as it can name a failure of its
        // own, which nothing else has.
        if (nextName === "type") {
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          this.#derivation().parts.text = this.#withFault(derivedText);
        }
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

  // Works out a part of the error without the code that refines it (see rawStruct()). What stopped the
  // refining is named in the text so it isn't swallowed.
  #rawPart(name) {
    switch (name) {
      case "struct":
        return $.rawStruct(this.value, this.#boxedTrace(), this.#derivation());

      // The struct can have been derived before the fault, with more details than the raw one.
      case "blamedStruct":
        return this.#derivation().parts.struct;

      case "type":
        return $.#moduleText(this.#derivation().parts.blamedStruct);

      case "text":
        return this.#rawText();
    }
  }

  // The text of what was raised, thrown or exited with, which names what stopped the refining or the
  // printing.
  #rawText() {
    const {blamedStruct} = this.#derivation().parts;

    return this.#withFault(
      (blamedStruct === undefined ? null : $.#ownMessage(blamedStruct)) ??
        $.#inspectedText(blamedStruct ?? this.value, this.#derivation()),
    );
  }

  // The text with the failure noted on the derivation, if any.
  #withFault(text) {
    return $.#textWithFault(text, this.#derivation().fault);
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
      if (
        ProcessExit.is(renderingError) &&
        !derivations.get(error).catchesExit
      ) {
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

  // The text that names what a derivation failed with, or what code that ran under no derivation did,
  // for which the derivation is null. It's worked out without the app's code, as an Inspect
  // implementation can throw the struct it's for, and printing that one would throw again. An exception
  // that was thrown or exited with is a value like any other, so only a raised one gives its message.
  static #faultText(error, derivation) {
    if ($.is(error)) {
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      const value = error.value;

      const message =
        $.isError(error) && Type.isException(value)
          ? $.#ownMessage(value)
          : null;

      // Printing an unusual atom runs transpiled code, which can raise the same error again.
      return $.#runDerivation(derivation, () =>
        message === null
          ? `** (${Type.atomToString(error.kind)}) ${$.#textWithoutStructs(value)}`
          : `** (${$.#moduleText(value)}) ${message}`,
      );
    }

    // JS code can throw anything, also a value that can't be turned into a string. The text is made
    // well-formed, as a binary makes it too, for #textWithFault() to find it in a message field.
    try {
      return String(
        error instanceof Error ? error.message : error,
      ).toWellFormed();
    } catch {
      return "unprintable JavaScript value";
    }
  }

  // Returns the text of the inspected value, or what #textWithoutStructs() gives when too many
  // derivations are running or when inspecting it fails. The text names that failure, or the one that
  // came before it: the given fault, or the one noted on the derivation.
  //
  // The derivation is the one of the error the text is for. That error stays the one that was raised, so
  // only a ProcessExit is thrown on, unless the derivation catches it. rawParts() and safeInspect(),
  // which have no error, give an object with the two fields read here. The derivation is null for the
  // stubs of the error bundle, which throw on what the functions they stand for do (see leavesStub()).
  static #inspectedText(value, derivation, fault = null, opts = undefined) {
    if ($.#derivationDepth > MAX_INSPECTING_DERIVATIONS) {
      return $.#textWithoutStructs(value, opts);
    }

    try {
      return Interpreter.inspect(value, opts);
    } catch (error) {
      const isThrownOn =
        derivation === null
          ? $.leavesStub(error)
          : ProcessExit.is(error) && !derivation.catchesExit;

      if (isThrownOn) throw error;

      return $.#textWithFault(
        $.#textWithoutStructs(value, opts),
        fault ?? derivation?.fault ?? $.#faultText(error, $.#runningDerivation),
      );
    }
  }

  // The text that names how an exception's own message/1 failed (see rawMessage()), or other code that
  // gives a value its text (see rawParts() and safeInspect()).
  static #messageFaultText(messageFailure) {
    const derivation = $.#runningDerivation;

    if ("error" in messageFailure) {
      return $.#faultText(messageFailure.error, derivation);
    }

    // It runs as a derivation step for the same reason as in #faultText().
    return $.#runDerivation(
      derivation,
      () =>
        `message/1 returned ${$.#textWithoutStructs(messageFailure.returned)}, not a string`,
    );
  }

  // The name of the struct's module, the way an error banner has it, without a custom default
  // inspect_fun. The code that quotes an unusual name may not be there.
  static #moduleText(struct) {
    const module = Type.mapGet(struct, Type.atom("__struct__"));

    try {
      return Inspector.inspectAtom(module);
    } catch {
      return Type.atomToString(module);
    }
  }

  // The message field of a struct as a JS string when it's a binary, else null.
  static #ownMessage(struct) {
    const message = Type.mapGet(struct, Type.atom("message"));

    return message !== undefined && Type.isBinary(message)
      ? Bitstring.toDisplayText(message)
      : null;
  }

  // Runs a step of the given derivation. An error raised meanwhile stays in its raw form, and its report
  // isn't built unless it passes through code that turns the deferring flag off, as building it could
  // run the code that raised the error over and over. With null for the derivation, only the report is
  // held back.
  static #runDerivation(derivation, step) {
    const outerDepth = $.#derivationDepth;
    const outerDerivation = $.#runningDerivation;
    const wasDeferring = $.deferring;
    if (derivation !== outerDerivation) $.#derivationDepth = outerDepth + 1;
    $.#runningDerivation = derivation;
    $.deferring = true;

    try {
      return step();
    } finally {
      // Reset even when the step raises, so the next error still derives.
      $.#derivationDepth = outerDepth;
      $.#runningDerivation = outerDerivation;
      $.deferring = wasDeferring;
    }
  }

  // The text with the failure named after it, if there's one that it doesn't name yet. The message field
  // of a raw struct can name the failure already, and so can the text of an inspected value.
  static #textWithFault(text, fault) {
    if (fault === null) return text;

    const suffix = `(message derivation failed: ${fault})`;

    return text.includes(suffix) ? text : `${text} ${suffix}`;
  }

  // The value printed without the app's code, with structs as maps. With a custom inspect_fun, the
  // default one or the one in the options, the value isn't shown, as that could give away data that the
  // function hides. Nor is it when the options can't be used.
  static #textWithoutStructs(value, opts = undefined) {
    const isInspectFun = (item) =>
      Type.isTupleOfSize(item, 2) &&
      Type.atomText(Type.tupleGet(item, 0)) === "inspect_fun";

    try {
      const items = opts === undefined ? [] : Type.listToArray(opts);

      if (Inspector.hasCustomDefaultFun() || items.some(isInspectFun)) {
        return UNINSPECTABLE_TEXT;
      }

      return Interpreter.inspect(
        value,
        Type.list([
          ...items,
          Type.tuple([Type.atom("structs"), Type.boolean(false)]),
        ]),
      );
    } catch {
      return UNINSPECTABLE_TEXT;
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
  static #rawStructOfTaggedTuple(tag, terms, boxedStacktrace, derivation) {
    const [term1, term2] = terms;

    switch (`${tag}/${terms.length}`) {
      case "badarg/1":
        return Type.errorStruct(
          "ArgumentError",
          `argument error: ${$.#inspectedText(term1, derivation)}`,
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
