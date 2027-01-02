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
  // The text (a JS string) Elixir's Logger gives for the report of a gen_server, a gen_statem, a
  // gen_event handler or a Task that ended, when the primary level is the given one. Mirrors the
  // functions of Logger.Translator for the four reports: only the debug level shows the state and
  // whether the client is alive. The names, a gen_event handler and a task's starter are inspected without
  // the given options, as there. A value that can't be inspected leaves the rest of the report as it is.
  // The text of the reason is the one _terminate_reason/1 gives.
  // Start _format_terminate/4
  "_format_terminate/4": (report, reasonText, primaryLevel, inspectOpts) => {
    const label = Type.tupleToArray(Type.mapGet(report, Type.atom("label")));
    const source = Type.atomToString(label[0]);

    // A Task keeps its values in a map of their own.
    const values =
      source === "Elixir.Task.Supervisor"
        ? Type.mapGet(report, Type.atom("report"))
        : report;

    const get = (key) => Type.mapGet(values, Type.atom(key));
    const inspect = (key) => HologramBoxedError.safeInspect(get(key));

    const inspectWithOpts = (key) =>
      HologramBoxedError.safeInspect(get(key), null, inspectOpts);

    const isAtomNamed = (term, name) =>
      Type.isAtom(term) && Type.atomToString(term) === name;

    const isDebug = isAtomNamed(primaryLevel, "debug");

    let title, details, debugDetails;

    switch (source) {
      case "gen_event":
        title = `:gen_event handler ${inspect("handler")} installed in ${inspect("name")}`;
        details = [`Last message: ${inspectWithOpts("last_message")}`];
        debugDetails = [];
        break;

      case "Elixir.Task.Supervisor":
        title = `Task ${inspect("name")} started from ${inspect("starter")}`;

        details = [
          `Function: ${inspectWithOpts("function")}`,
          `    Args: ${inspectWithOpts("args")}`,
        ];

        debugDetails = null;
        break;

      case "gen_statem": {
        title = `:gen_statem ${inspect("name")}`;

        details = [
          `Queue: ${inspectWithOpts("queue")}`,
          `Postponed: ${inspectWithOpts("postponed")}`,
        ];

        const {status} = Erlang_Hologram_Logger["_format_terminate_client/2"](
          get("client_info"),
          isDebug,
        );

        debugDetails = [
          `Callback mode: ${inspectWithOpts("callback_mode")}, state_enter: ${inspect("state_enter")}`,
          ...status,
        ];

        break;
      }

      default: {
        title = `GenServer ${inspect("name")}`;

        const {sender, status} = Erlang_Hologram_Logger[
          "_format_terminate_client/2"
        ](get("client_info"), isDebug);

        details = [`Last message${sender}: ${inspectWithOpts("last_message")}`];
        debugDetails = status;
      }
    }

    const lines = [`${title} terminating`, reasonText];

    const processLabel = get("process_label");

    if (processLabel !== undefined && !isAtomNamed(processLabel, "undefined")) {
      lines.push(`Process Label: ${inspectWithOpts("process_label")}`);
    }

    lines.push(...details);

    if (isDebug && debugDetails !== null) {
      lines.push(`State: ${inspectWithOpts("state")}`, ...debugDetails);
    }

    return lines.join("\n");
  },
  // End _format_terminate/4
  // Deps: [:hologram_logger._format_terminate_client/2]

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

  // What Elixir's Logger makes of the reason in the report of a server or a task that ended: its text (a
  // JS string), and the crash reason (a boxed term) that it puts in the metadata. A reason is either a
  // crash, {Reason, Stacktrace}, or any other term, which the server stopped with. Both parts come from
  // one decision on that, so they can't disagree. Mirrors format_reason/1, maybe_normalize/2, format_undef/5
  // and exit_reason/3 of Logger.Translator, and its clause for a gen_event handler.
  //
  // The crash reason has the exception that the text is made from, so it runs no code of its own, and a
  // message, frame or value that can't be printed doesn't change it. The server instead takes a crash whose
  // frames can't be printed for a stop. Only the text has the hint the client adds to the message of an
  // undefined function (see Interpreter.normalizeError()). When the text can't be worked out, the reason is
  // printed in its raw form, which names the failure. Nothing but a ProcessExit is thrown.
  //
  // With client stacktraces off, an empty stacktrace is the one of a crash, except for a gen_event handler
  // that returned a wrong value. With them on it makes the reason a stop, as on the server.
  // Start _terminate_reason/1
  "_terminate_reason/1": (report) => {
    const isAtomNamed = (term, name) =>
      Type.isAtom(term) && Type.atomToString(term) === name;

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
          Type.isProperList(elems[3])) ||
        (elems.length === 3 &&
          Type.isAnonymousFunction(elems[0]) &&
          isArity(elems[1]) &&
          Type.isProperList(elems[2]))
      );
    };

    const label = Type.tupleToArray(Type.mapGet(report, Type.atom("label")));
    const source = Type.atomToString(label[0]);

    const values =
      source === "Elixir.Task.Supervisor"
        ? Type.mapGet(report, Type.atom("report"))
        : report;

    let reason = Type.mapGet(values, Type.atom("reason"));
    let canLackStacktrace = !globalThis.Hologram.config.stacktraces;

    if (source === "gen_event") {
      // A handler that failed has {'EXIT', Reason}, and one that returned a wrong value has the value.
      if (
        Type.isTuple(reason) &&
        Type.tupleSize(reason) === 2 &&
        isAtomNamed(Type.tupleGet(reason, 0), "EXIT")
      ) {
        reason = Type.tupleGet(reason, 1);
      } else {
        canLackStacktrace = false;
      }
    } else if (source === "gen_statem") {
      const [kind, value, stacktrace] = Type.tupleToArray(reason);

      reason = Type.tuple([
        isAtomNamed(kind, "throw")
          ? Type.tuple([Type.atom("nocatch"), value])
          : value,
        stacktrace,
      ]);
    }

    const [value, stacktrace] =
      Type.isTuple(reason) && Type.tupleSize(reason) === 2
        ? Type.tupleToArray(reason)
        : [reason, null];

    if (
      stacktrace === null ||
      !Type.isProperList(stacktrace) ||
      !Type.listToArray(stacktrace).every(isFrame) ||
      (Type.isEmptyList(stacktrace) && !canLackStacktrace)
    ) {
      return {
        crashReason: Type.tuple([reason, Type.list()]),
        reasonText: `** (stop) ${formatExit(reason)}`,
      };
    }

    // The UndefinedFunctionError for the function in the top frame, without a message.
    const undefinedFunctionError = () =>
      HologramBoxedError.rawStruct(Type.atom("undef"), stacktrace);

    // The reasons OTP's servers have for undef once they looked up what is missing. A frame of a fun has
    // no function to name.
    const isDetailedUndef =
      (isAtomNamed(value, "module could not be loaded") ||
        isAtomNamed(value, "function not exported")) &&
      !Type.isEmptyList(stacktrace) &&
      Type.tupleSize(Type.listToArray(stacktrace)[0]) === 4;

    // A reason that stands for no exception is one the server stopped or exited with. The printed type
    // can't tell, since an app's default inspect_fun can change it.
    const isStop = () =>
      Type.isStruct(struct, "ErlangError") && !isException(value);

    let struct = null;
    let type, text;

    try {
      struct = isDetailedUndef
        ? Type.mapPut(undefinedFunctionError(), Type.atom("reason"), value)
        : Interpreter.normalizeError(value, stacktrace);

      if (!isStop()) {
        type = Interpreter.getErrorType({struct});
        text = Interpreter.resolveErrorMessage(struct);
      }
    } catch (error) {
      if (Interpreter.isProcessExit(error)) throw error;

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      ({struct, type, text} = HologramBoxedError.rawParts(
        struct ?? value,
        stacktrace,
        {error},
      ));
    }

    let crashValue = struct;

    if (isStop()) {
      // The text of a stop doesn't come from the struct, so a failure to build one isn't named there.
      type = "stop";
      text = formatExit(value);
      crashValue = value;
    } else if (isAtomNamed(value, "undef")) {
      // The struct can have the hint.
      crashValue = undefinedFunctionError();
    }

    const crashReason = Type.tuple([crashValue, stacktrace]);

    try {
      // Code gets a nameless frame too, but the report leaves it out, like the one of any error.
      const shownStacktrace = ERTS.callStack.dropNamelessEntries(stacktrace);

      // With client stacktraces off the stacktrace is empty, and is left out. So is the empty list of
      // a stop reason that really is {Reason, []}, which can't be told apart.
      const errorReport = Interpreter.formatBoxedError({
        type,
        text,
        stacktrace: shownStacktrace,
      });

      // The stacktrace ends with a newline.
      return {
        crashReason,
        reasonText: Type.isEmptyList(shownStacktrace)
          ? errorReport
          : errorReport.slice(0, -1),
      };
    } catch (error) {
      if (Interpreter.isProcessExit(error)) throw error;

      // The args in a frame can resist formatting too.
      return {crashReason, reasonText: `** (${type}) ${text}`};
    }
  },
  // End _terminate_reason/1
  // Deps: [Exception.format_exit/1]

  // Without the scheduler spawn/3 throws an error that compiled code can't catch.
  // Start can_spawn/0
  "can_spawn/0": () => Type.boolean(ERTS.scheduler !== null),
  // End can_spawn/0
  // Deps: []

  // Start can_wait/0
  "can_wait/0": () =>
    Type.boolean(ERTS.scheduler !== null && ERTS.scheduler.canWait()),
  // End can_wait/0
  // Deps: []

  // The text of the report of a gen_server, a gen_statem, a gen_event handler or a Task that ended, as a
  // binary, and the crash reason for the metadata, in a tuple.
  // Start format_terminate/3
  "format_terminate/3": (report, primaryLevel, inspectOpts) => {
    const previous = HologramBoxedError.deferring;

    // Nobody reads the report of an error raised while the text is worked out, and only a ProcessExit,
    // which has none, gets out of here.
    HologramBoxedError.deferring = true;

    try {
      const {crashReason, reasonText} =
        Erlang_Hologram_Logger["_terminate_reason/1"](report);

      let text;

      try {
        text = Erlang_Hologram_Logger["_format_terminate/4"](
          report,
          reasonText,
          primaryLevel,
          inspectOpts,
        );
      } catch (error) {
        if (Interpreter.isProcessExit(error)) throw error;

        // An app can log a report with the same label, and values that OTP never puts in it.
        text = HologramBoxedError.safeInspect(report, null, inspectOpts);
      }

      return Type.tuple([Type.bitstring(text), crashReason]);
    } finally {
      HologramBoxedError.deferring = previous;
    }
  },
  // End format_terminate/3
  // Deps: [:hologram_logger._format_terminate/4, :hologram_logger._terminate_reason/1]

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
