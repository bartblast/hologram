"use strict";

import Type from "../type.mjs";

// Shadow call stack of Elixir-level frames. Native JS stacks cannot yield Elixir-shaped frames -
// function names are minified, line numbers point into generated code, and frames are truncated
// across awaits - so the interpreter maintains its own stack, pushing a frame when it dispatches a
// function and popping it in a finally block so raises unwind the stack correctly.
//
// Frames are cheap plain objects {module, function, arityOrArgs, file, line, errorInfo, hidden},
// converted to boxed Erlang terms only when a trace is captured or formatted, never on the hot path.
// A hidden frame stays on the stack until its function returns but is left out of every trace, as
// the BEAM shows no frame for it: a function that made a tail call, or apply/2,3 once it has called
// its target.
//
// Actions execute sequentially, so a single global stack is sufficient. When the BEAM process model
// moves to web workers, this becomes per-process state.
export default class CallStack {
  static #frames = [];

  // Converts a frame to the boxed Erlang stacktrace entry tuple
  // {module, function, arity_or_args, location}. The location is a keyword list with :file,
  // :line and :error_info entries - each present only when the frame carries the datum, in that
  // order, matching the BEAM. Transpiled Elixir exception machinery consumes the result unmodified.
  static boxFrame(frame) {
    let moduleTerm;

    // A module named by its full atom text, like "Elixir.Foo" for the frames of
    // code compiled from BEAM bytecode, is an atom as it stands. Any other
    // capitalized name is an Elixir module named without its prefix.
    if (frame.module === null) {
      moduleTerm = Type.nil();
    } else if (frame.module.startsWith("Elixir.")) {
      moduleTerm = Type.atom(frame.module);
    } else if (/^[A-Z]/.test(frame.module)) {
      moduleTerm = Type.alias(frame.module);
    } else {
      moduleTerm = Type.atom(frame.module);
    }

    const functionTerm =
      frame.function === null ? Type.nil() : Type.atom(frame.function);

    let arityOrArgsTerm;

    if (frame.arityOrArgs === null) {
      arityOrArgsTerm = Type.nil();
    } else if (typeof frame.arityOrArgs === "number") {
      arityOrArgsTerm = Type.integer(frame.arityOrArgs);
    } else {
      arityOrArgsTerm = frame.arityOrArgs;
    }

    const location = [];

    if (frame.file !== null) {
      location.push(Type.tuple([Type.atom("file"), Type.charlist(frame.file)]));
    }

    if (frame.line !== null) {
      location.push(Type.tuple([Type.atom("line"), Type.integer(frame.line)]));
    }

    if (frame.errorInfo !== null) {
      location.push(Type.tuple([Type.atom("error_info"), frame.errorInfo]));
    }

    return Type.tuple([
      moduleTerm,
      functionTerm,
      arityOrArgsTerm,
      Type.list(location),
    ]);
  }

  // Hides the innermost frame when it is erlang:<functionName>'s own, which the
  // BEAM never shows, like the frame of apply/2,3 once it has called its target.
  static hideErlangFrame(functionName) {
    const frame = $.peek();

    if (frame !== undefined && $.#isErlangFrame(frame, functionName)) {
      frame.hidden = true;
    }
  }

  // Returns the innermost frame without removing it, or undefined when the stack is empty.
  static peek() {
    return $.#frames.at(-1);
  }

  // Removes the innermost frame and returns it, or undefined when the stack is empty.
  static pop() {
    return $.#frames.pop();
  }

  // Adds a frame as the new innermost one.
  static push(frame) {
    $.#frames.push(frame);
  }

  // Unhides the frame that called erlang:<functionName> when it is hidden,
  // looking past the innermost frames of that function and the hidden
  // erlang:apply frames below them. A tail call hid it, but the BEAM keeps it,
  // at the line of the call, when it reached exit/1, throw/1 or error/1,2,3
  // through apply, or when apply itself fails.
  static revealCaller(functionName) {
    let index = $.#frames.length - 1;

    while (index >= 0 && $.#isErlangFrame($.#frames[index], functionName)) {
      --index;
    }

    while (
      index >= 0 &&
      $.#frames[index].hidden &&
      $.#isErlangFrame($.#frames[index], "apply")
    ) {
      --index;
    }

    if (index >= 0) {
      $.#frames[index].hidden = false;
    }
  }

  // Clears the stack.
  static reset() {
    $.#frames = [];
  }

  // Returns the current frames that aren't hidden, innermost first, matching Erlang stacktrace
  // order. The array is a copy, so later pushes and pops leave it untouched. Frames are shared by
  // reference rather than cloned, so a later change to a live frame's file or line shows in the
  // copy, while a later change to whether it is hidden doesn't.
  static snapshot() {
    return $.#frames.filter((frame) => !frame.hidden).reverse();
  }

  // Reads the innermost entry of a boxed Erlang stacktrace, returning the identity that raised,
  // its boxed args (or bare arity), and its location's error_info map, which is null when the
  // location names none. A location holding more than one error_info entry resolves to the first,
  // the way a keyword list lookup does. Returns null when the stacktrace has no innermost entry
  // in the {module, function, arity_or_args, location} shape - the OTP error formatters that
  // consume one accept nothing else.
  static unboxTopFrame(stacktrace) {
    if (!Type.isList(stacktrace) || Type.isEmptyList(stacktrace)) {
      return null;
    }

    const head = Type.listHead(stacktrace);

    if (!Type.isTuple(head) || Type.tupleSize(head) !== 4) {
      return null;
    }

    const [module, functionName, arityOrArgs, location] =
      Type.tupleToArray(head);

    return {
      arityOrArgs,
      errorInfo: Type.isList(location) ? $.#findErrorInfo(location) : null,
      function: functionName,
      module,
    };
  }

  static #isErlangFrame(frame, functionName) {
    return frame.module === "erlang" && frame.function === functionName;
  }

  // Returns the map of the first {:error_info, map} entry in a location list, or null when there
  // is none.
  static #findErrorInfo(location) {
    for (const entry of Type.listItems(location)) {
      if (
        Type.isTuple(entry) &&
        Type.tupleSize(entry) === 2 &&
        Type.isAtom(Type.tupleGet(entry, 0)) &&
        Type.atomToString(Type.tupleGet(entry, 0)) === "error_info" &&
        Type.isMap(Type.tupleGet(entry, 1))
      ) {
        return Type.tupleGet(entry, 1);
      }
    }

    return null;
  }
}

const $ = CallStack;
