"use strict";

import Bitstring from "../bitstring.mjs";
import ERTS from "../erts.mjs";
import HologramBoxedError from "../errors/boxed_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// The functions of the client's log handler that need JS. The rest of the module is compiled from
// lib/hologram/logger.ex.
const Erlang_Hologram_Logger = {
  // The text (a JS string) Elixir's Logger gives for the report of a gen_server, a gen_statem or a
  // gen_event handler that ended, when the primary level is the given one. Mirrors the functions of
  // Logger.Translator for the three reports: only the debug level shows the state and whether the
  // client is alive. A value that can't be inspected leaves the rest of the report as it is.
  // Start _format_terminate/2
  "_format_terminate/2": (report, primaryLevel) => {
    const get = (key) => Type.mapGet(report, Type.atom(key));
    const inspect = (key) => HologramBoxedError.safeInspect(get(key));

    const isAtomNamed = (term, name) =>
      Type.isAtom(term) && Type.atomToString(term) === name;

    const isDebug = isAtomNamed(primaryLevel, "debug");
    const label = Type.tupleToArray(get("label"));

    let reason = get("reason");
    let canLackStacktrace = true;
    let title, details, debugDetails;

    switch (Type.atomToString(label[0])) {
      case "gen_event": {
        title = `:gen_event handler ${inspect("handler")} installed in ${inspect("name")}`;

        // A handler that failed has {'EXIT', Reason}, and one that returned a wrong value has the value.
        const [tag, exitReason] =
          Type.isTuple(reason) && Type.tupleSize(reason) === 2
            ? Type.tupleToArray(reason)
            : [];

        if (tag !== undefined && isAtomNamed(tag, "EXIT")) {
          reason = exitReason;
        } else {
          canLackStacktrace = false;
        }

        details = [`Last message: ${inspect("last_message")}`];
        debugDetails = [];
        break;
      }

      case "gen_statem": {
        title = `:gen_statem ${inspect("name")}`;

        const [kind, value, stacktrace] = Type.tupleToArray(reason);

        reason = Type.tuple([
          isAtomNamed(kind, "throw")
            ? Type.tuple([Type.atom("nocatch"), value])
            : value,
          stacktrace,
        ]);

        details = [
          `Queue: ${inspect("queue")}`,
          `Postponed: ${inspect("postponed")}`,
        ];

        const {status} = Erlang_Hologram_Logger["_format_terminate_client/2"](
          get("client_info"),
          isDebug,
        );

        debugDetails = [
          `Callback mode: ${inspect("callback_mode")}, state_enter: ${inspect("state_enter")}`,
          ...status,
        ];

        break;
      }

      default: {
        title = `GenServer ${inspect("name")}`;

        const {sender, status} = Erlang_Hologram_Logger[
          "_format_terminate_client/2"
        ](get("client_info"), isDebug);

        details = [`Last message${sender}: ${inspect("last_message")}`];
        debugDetails = status;
      }
    }

    const lines = [
      `${title} terminating`,
      Erlang_Hologram_Logger["_format_terminate_reason/2"](
        reason,
        canLackStacktrace,
      ),
    ];

    const processLabel = get("process_label");

    if (processLabel !== undefined && !isAtomNamed(processLabel, "undefined")) {
      lines.push(`Process Label: ${inspect("process_label")}`);
    }

    lines.push(...details);

    if (isDebug) {
      lines.push(`State: ${inspect("state")}`, ...debugDetails);
    }

    return lines.join("\n");
  },
  // End _format_terminate/2
  // Deps: [:hologram_logger._format_terminate_client/2, :hologram_logger._format_terminate_reason/2]

  // The texts (JS strings) about the client in the report of a server that ended: the sender of the last
  // message, and the lines that say whether the client is alive. A client's stacktrace is worked out
  // only when withStacktrace is true, and left out when it can't be formatted.
  // Start _format_terminate_client/2
  "_format_terminate_client/2": (client, withStacktrace) => {
    // The client is {Pid, {Name, Stacktrace}} or {Pid, dead}, or undefined when the last message
    // wasn't a call. It's never on another node.
    if (!Type.isTuple(client)) {
      return {sender: "", status: []};
    }

    const [pid, info] = Type.tupleToArray(client);

    if (!Type.isTuple(info)) {
      const inspectedPid = HologramBoxedError.safeInspect(pid);

      return {
        sender: ` (from ${inspectedPid})`,
        status: [`Client ${inspectedPid} is dead`],
      };
    }

    const [name, stacktrace] = Type.tupleToArray(info);
    const inspectedName = HologramBoxedError.safeInspect(name);
    let line = `Client ${inspectedName} is alive`;

    if (withStacktrace && !Type.isEmptyList(stacktrace)) {
      try {
        const stacktraceText = Bitstring.toText(
          Elixir_Exception["format_stacktrace/1"](stacktrace),
        );

        line += `\n\n${stacktraceText.slice(0, -1)}`;
      } catch (error) {
        if (Interpreter.isProcessExit(error)) throw error;
      }
    }

    return {sender: ` (from ${inspectedName})`, status: [line]};
  },
  // End _format_terminate_client/2
  // Deps: [Exception.format_stacktrace/1]

  // The text (a JS string) Elixir's Logger gives for the reason in the report of a server that ended: a
  // term, or {Reason, Stacktrace} for a crash. The message of an undefined function can have
  // the hint the client adds to it (see Interpreter.normalizeError()). When the text can't be worked
  // out, the reason is printed in its raw form, which names the failure. An empty stacktrace is the one
  // of a crash with client stacktraces off, unless canLackStacktrace is false.
  // Start _format_terminate_reason/2
  "_format_terminate_reason/2": (reason, canLackStacktrace) => {
    const formatExit = (term) => {
      try {
        return Bitstring.toDisplayText(Elixir_Exception["format_exit/1"](term));
      } catch (error) {
        if (Interpreter.isProcessExit(error)) throw error;

        return HologramBoxedError.safeInspect(term, {error});
      }
    };

    const isException = (term) => {
      if (
        !Type.isMap(term) ||
        Type.mapGet(term, Type.atom("__struct__")) === undefined
      ) {
        return false;
      }

      const marker = Type.mapGet(term, Type.atom("__exception__"));

      return marker !== undefined && Type.isTrue(marker);
    };

    const isArity = (term) => Type.isInteger(term) || Type.isProperList(term);

    const isFrame = (term) => {
      if (!Type.isTuple(term)) {
        return false;
      }

      const elems = Type.tupleToArray(term);

      return (
        (elems.length === 4 &&
          Type.isAtom(elems[0]) &&
          Type.isAtom(elems[1]) &&
          isArity(elems[2]) &&
          Type.isList(elems[3])) ||
        (elems.length === 3 &&
          Type.isAnonymousFunction(elems[0]) &&
          isArity(elems[1]) &&
          Type.isList(elems[2]))
      );
    };

    if (!Type.isTuple(reason) || Type.tupleSize(reason) !== 2) {
      return `** (stop) ${formatExit(reason)}`;
    }

    const [value, stacktrace] = Type.tupleToArray(reason);

    if (
      !Type.isProperList(stacktrace) ||
      !Type.listToArray(stacktrace).every(isFrame) ||
      (Type.isEmptyList(stacktrace) && !canLackStacktrace)
    ) {
      return `** (stop) ${formatExit(reason)}`;
    }

    // A reason that stands for no exception is one the server stopped or exited with.
    const isStop = (errorType) =>
      errorType === "ErlangError" && !isException(value);

    let type, text;

    try {
      const struct = Interpreter.normalizeError(value, stacktrace);
      type = Interpreter.getErrorType({struct});
      text = isStop(type) ? null : Interpreter.resolveErrorMessage(struct);
    } catch (error) {
      if (Interpreter.isProcessExit(error)) throw error;

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      ({type, text} = HologramBoxedError.rawParts(value, stacktrace, {error}));
    }

    // The text of a stop doesn't come from the struct, so a failure to build one isn't named there.
    if (isStop(type)) {
      type = "stop";
      text = formatExit(value);
    }

    try {
      // Code gets a nameless frame too, but the report leaves it out, like the one of any error.
      const shownStacktrace = ERTS.callStack.dropNamelessEntries(stacktrace);

      // With client stacktraces off the stacktrace is empty, and is left out. So is the empty list of
      // a stop reason that really is {Reason, []}, which can't be told apart.
      const report = Interpreter.formatBoxedError({
        type,
        text,
        stacktrace: shownStacktrace,
      });

      // The stacktrace ends with a newline.
      return Type.isEmptyList(shownStacktrace) ? report : report.slice(0, -1);
    } catch (error) {
      if (Interpreter.isProcessExit(error)) throw error;

      // The args in a frame can resist formatting too.
      return `** (${type}) ${text}`;
    }
  },
  // End _format_terminate_reason/2
  // Deps: [Exception.format_exit/1]

  // Without the scheduler spawn/3 throws an error that compiled code can't catch.
  // Start can_spawn/0
  "can_spawn/0": () => Type.boolean(ERTS.scheduler !== null),
  // End can_spawn/0
  // Deps: []

  // The text of the report of a gen_server, a gen_statem or a gen_event handler that ended, as a binary.
  // Start format_terminate/2
  "format_terminate/2": (report, primaryLevel) => {
    const previous = HologramBoxedError.deferring;

    // Nobody reads the report of an error raised while the text is worked out, and only a ProcessExit,
    // which has none, gets out of here.
    HologramBoxedError.deferring = true;

    try {
      return Type.bitstring(
        Erlang_Hologram_Logger["_format_terminate/2"](report, primaryLevel),
      );
    } catch (error) {
      if (Interpreter.isProcessExit(error)) throw error;

      // An app can log a report with the same label, and values that OTP never puts in it.
      return Type.bitstring(HologramBoxedError.safeInspect(report));
    } finally {
      HologramBoxedError.deferring = previous;
    }
  },
  // End format_terminate/2
  // Deps: [:hologram_logger._format_terminate/2]

  // Prints the text, a binary with valid UTF-8, with the console method for the level.
  // Start print/2
  "print/2": (level, text) => {
    const consoleMethods = {
      emergency: "error",
      alert: "error",
      critical: "error",
      error: "error",
      warning: "warn",
      notice: "info",
      info: "info",
      debug: "debug",
    };

    const method = consoleMethods[Type.atomToString(level)];

    try {
      // A page can replace the console function with JS that reaches Elixir code, and an error raised
      // there can go straight to the browser, so it must have its report.
      HologramBoxedError.withoutDeferring(() =>
        console[method](Bitstring.toText(text)),
      );
    } catch (error) {
      // Nothing may go on in a process that has ended. For any other error there is nowhere left to
      // report the message.
      if (Interpreter.isProcessExit(error)) throw error;
    }

    return Type.atom("ok");
  },
  // End print/2
  // Deps: []
};

export default Erlang_Hologram_Logger;
