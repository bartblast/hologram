"use strict";

import Type from "../type.mjs";

// Shadow call stack of Elixir-level frames. Native JS stacks cannot yield Elixir-shaped frames -
// function names are minified, line numbers point into generated code, and frames are truncated
// across awaits - so the interpreter maintains its own stack, pushing a frame when it dispatches a
// function and popping it in a finally block so raises unwind the stack correctly. A function that
// runs as scheduler blocks has its frame pushed and popped by the scheduler instead.
//
// Frames are cheap plain objects
// {module, moduleIsAtom, function, arityOrArgs, file, line, errorInfo, hidden, site}, converted to
// boxed Erlang terms only when a trace is captured or formatted, never on the hot path.
// moduleIsAtom says the module is named by its full atom text, like "lists", "Foo" or "Elixir.Foo"
// for the frames of Erlang functions, rather than by an Elixir module's name without its prefix,
// like "Foo".
// A hidden frame stays on the stack until its function returns but is left out of every trace, as
// the BEAM shows no frame for it: a function that made a tail call, or apply/2,3 once it has called
// its target.
// The site is a number that tells apart the calls and raises of one function on the same line, as the
// BEAM does by their addresses. It never shows in a trace. A frame can lack it, which stands for 0.
// The raising frame of a call of a fun without code also has a fun, which stands in place of the
// module and the function. Such a frame is only ever in an error's trace, never on the stack.
// The top frame of an undef's trace can have a hint, a JS string that the error's message adds. It
// stays out of the boxed entry, which code sees, but hintOf() gives it for the entry, so it also
// follows an entry that :erlang.raise/3 raises again. An undef with an empty trace has the hint itself
// (see HologramBoxedError's hint).
// An error the runtime raises with no function running has a nameless raising frame, with a null
// module and function and no fun. It's there for its args and errorInfo, which the error's struct
// and message are worked out from, so the reports a developer reads leave it out.
//
// Each process has its own stack. The functions here work on the current one, which the scheduler
// (erts/scheduler.mjs) installs with swap() when it switches a process in and out. Outside the
// scheduler loop it is the root process's stack.
export default class CallStack {
  static DEFAULT_BACKTRACE_DEPTH = 8;

  // The BEAM's backtrace_depth system flag, which :erlang.system_flag/2 sets for the whole page.
  static backtraceDepth = CallStack.DEFAULT_BACKTRACE_DEPTH;

  static #frames = [];

  // The hints of the boxed stacktrace entries whose frames have one, by entry.
  static #hints = new WeakMap();

  // Converts a frame to the boxed Erlang stacktrace entry tuple
  // {module, function, arity_or_args, location}. The location is a keyword list with :file,
  // :line and :error_info entries - each present only when the frame carries the datum, in that
  // order, matching the BEAM. A frame with a fun gives {fun, arity_or_args, location}. Transpiled
  // Elixir exception machinery consumes the result unmodified.
  static boxFrame(frame) {
    let moduleTerm;

    // Without moduleIsAtom, a capitalized name is an Elixir module named
    // without its prefix.
    if (frame.module === null) {
      moduleTerm = Type.nil();
    } else if (frame.moduleIsAtom) {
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

    const entry = frame.fun
      ? Type.tuple([frame.fun, arityOrArgsTerm, Type.list(location)])
      : Type.tuple([
          moduleTerm,
          functionTerm,
          arityOrArgsTerm,
          Type.list(location),
        ]);

    if (frame.hint) {
      $.#hints.set(entry, frame.hint);
    }

    return entry;
  }

  // Boxes frames, given innermost first, to the stacktrace the BEAM gives code: at most maxDepth
  // entries, and one entry for the frames in a row that the same recursive call made. Different calls
  // on one line keep an entry each, as they have different sites. Only the frames that get an entry
  // are boxed. The default maxDepth is for the current stacktrace of a process. An error's trace has
  // its own (see HologramBoxedError's maxTraceDepth).
  static boxFrames(frames, maxDepth = $.backtraceDepth) {
    const entries = [];

    for (let i = 0; i < frames.length && entries.length < maxDepth; ++i) {
      if (i > 0 && $.#isSameFrame(frames[i], frames[i - 1])) {
        continue;
      }

      entries.push($.boxFrame(frames[i]));
    }

    return Type.list(entries);
  }

  // Returns the boxed stacktrace without the entries of nameless frames, for a report of an error
  // whose frames are boxed already.
  static dropNamelessEntries(boxedStacktrace) {
    return Type.list(
      Type.listToArray(boxedStacktrace).filter(
        (entry) =>
          !Type.isTupleOfSize(entry, 4) ||
          !Type.isNil(Type.tupleGet(entry, 0)) ||
          !Type.isNil(Type.tupleGet(entry, 1)),
      ),
    );
  }

  // Returns the array of the current frames itself, innermost last, not a copy.
  static frames() {
    return $.#frames;
  }

  // Hides the innermost frame when it is erlang:<functionName>'s own, which the
  // BEAM never shows, like the frame of apply/2,3 once it has called its target.
  static hideErlangFrame(functionName) {
    const frame = $.peek();

    if (frame !== undefined && $.#isErlangFrame(frame, functionName)) {
      frame.hidden = true;
    }
  }

  // Returns the hint of the frame that the boxed stacktrace entry was made from, or null when it had
  // none.
  static hintOf(entry) {
    return $.#hints.get(entry) ?? null;
  }

  // Whether the frame names nothing that was running (see the header).
  static isNameless(frame) {
    return frame.module === null && frame.function === null && !frame.fun;
  }

  // Returns the most entries the stacktrace of an error raised now has. As on the BEAM, it keeps its
  // first entry with the flag at 0, unlike the current stacktrace of a process.
  static maxTraceDepth() {
    return Math.max($.backtraceDepth, 1);
  }

  // Returns the innermost frame without removing it, or undefined when the stack is empty.
  static peek() {
    return $.#frames.at(-1);
  }

  // Returns a frame of the function with the given arity, whose names are atom texts, with no location.
  static newFrame(module, functionName, arity) {
    return {
      module,
      moduleIsAtom: true,
      function: functionName,
      arityOrArgs: arity,
      file: null,
      line: null,
      errorInfo: null,
      hidden: false,
      site: 0,
    };
  }

  // Removes the innermost frame and returns it, or undefined when the stack is empty.
  static pop() {
    return $.#frames.pop();
  }

  // Adds a frame as the new innermost one.
  static push(frame) {
    $.#frames.push(frame);
  }

  // Unhides the frame below the innermost erlang:apply frames, the one that
  // called apply. A tail call hid it, but the BEAM keeps it, at the line of the
  // call, when apply/3 calls exit/1, throw/1 or error/1,2,3, or when apply
  // itself fails. In the latter case the frame gets a site that no waiting frame
  // has, since the BEAM has it at the call, and the frames of the same function
  // below after it. The next location compiled code sets replaces it. The BEAM
  // also keeps the frame that called a fun without code, by apply or not, when
  // the process's own error handler can't answer for the call.
  static revealApplyCaller(applyFailed = false) {
    let index = $.#frames.length - 1;

    while (index >= 0 && $.#isErlangFrame($.#frames[index], "apply")) {
      --index;
    }

    if (index >= 0) {
      $.#frames[index].hidden = false;

      if (applyFailed) {
        $.#frames[index].site = -1;
      }
    }
  }

  // Clears the stack.
  static reset() {
    $.#frames = [];
  }

  // Installs frames as the current stack and returns the previous one. The array is used as is, not
  // copied.
  static swap(frames) {
    const previous = $.#frames;
    $.#frames = frames;

    return previous;
  }

  // Returns the frames that aren't hidden, of the current stack or the given one, innermost first,
  // matching Erlang stacktrace order. The array is a copy, so later pushes and pops leave it
  // untouched. Frames are shared by reference rather than cloned, so a later change to a live
  // frame's file or line shows in the copy, while a later change to whether it is hidden doesn't.
  static snapshot(frames = $.#frames) {
    return frames.filter((frame) => !frame.hidden).reverse();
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

  // Whether two frames stand at the same place of the same function, so they box to the same entry.
  // Terms are compared by identity, as only a raising frame carries any.
  static #isSameFrame(frame1, frame2) {
    return (
      frame1.line === frame2.line &&
      (frame1.site ?? 0) === (frame2.site ?? 0) &&
      frame1.function === frame2.function &&
      frame1.module === frame2.module &&
      Boolean(frame1.moduleIsAtom) === Boolean(frame2.moduleIsAtom) &&
      frame1.arityOrArgs === frame2.arityOrArgs &&
      frame1.file === frame2.file &&
      frame1.errorInfo === frame2.errorInfo &&
      frame1.fun === frame2.fun
    );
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
