"use strict";

import Bitstring from "../bitstring.mjs";
import Erlang from "./erlang.mjs";
import Erlang_Unicode from "./unicode.mjs";
import ERTS from "../erts.mjs";
import HologramBoxedError from "../errors/boxed_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Logger = {
  // The text (a JS string) Elixir's Logger gives for the reason in the report of a gen_server that
  // ended: a term, or {Reason, Stacktrace} for a crash. The message of an undefined function can have
  // the hint the client adds to it (see Interpreter.normalizeError()). When the text can't be worked
  // out, the reason is printed in its raw form, which names the failure.
  // Start _format_gen_server_reason/1
  "_format_gen_server_reason/1": (reason) => {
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
      !Type.listToArray(stacktrace).every(isFrame)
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
  // End _format_gen_server_reason/1
  // Deps: [Exception.format_exit/1]

  // The text (a JS string) Elixir's Logger gives, at the debug level, for the report of a gen_server
  // that ended. Mirrors report_gen_server_terminate/2 in Logger.Translator. A value that can't be
  // inspected leaves the rest of the report as it is, and a client's stacktrace that can't be formatted
  // is left out.
  // Start _format_gen_server_terminate/1
  "_format_gen_server_terminate/1": (report) => {
    const get = (key) => Type.mapGet(report, Type.atom(key));

    const isAtomNamed = (term, name) =>
      Type.isAtom(term) && Type.atomToString(term) === name;

    const lines = [
      `GenServer ${HologramBoxedError.safeInspect(get("name"))} terminating`,
      Erlang_Logger["_format_gen_server_reason/1"](get("reason")),
    ];

    const processLabel = get("process_label");

    if (processLabel !== undefined && !isAtomNamed(processLabel, "undefined")) {
      lines.push(
        `Process Label: ${HologramBoxedError.safeInspect(processLabel)}`,
      );
    }

    const client = get("client_info");
    let clientLine = null;
    let sender = "";

    // The client is {Pid, {Name, Stacktrace}} or {Pid, dead}, or undefined when the last message
    // wasn't a call. It's never on another node.
    if (Type.isTuple(client)) {
      const [pid, status] = Type.tupleToArray(client);

      if (Type.isTuple(status)) {
        const [name, stacktrace] = Type.tupleToArray(status);
        const inspectedName = HologramBoxedError.safeInspect(name);

        sender = ` (from ${inspectedName})`;
        clientLine = `Client ${inspectedName} is alive`;

        if (!Type.isEmptyList(stacktrace)) {
          try {
            const stacktraceText = Bitstring.toText(
              Elixir_Exception["format_stacktrace/1"](stacktrace),
            );

            clientLine += `\n\n${stacktraceText.slice(0, -1)}`;
          } catch (error) {
            if (Interpreter.isProcessExit(error)) throw error;
          }
        }
      } else {
        const inspectedPid = HologramBoxedError.safeInspect(pid);

        sender = ` (from ${inspectedPid})`;
        clientLine = `Client ${inspectedPid} is dead`;
      }
    }

    lines.push(
      `Last message${sender}: ${HologramBoxedError.safeInspect(get("last_message"))}`,
      `State: ${HologramBoxedError.safeInspect(get("state"))}`,
    );

    if (clientLine !== null) {
      lines.push(clientLine);
    }

    return lines.join("\n");
  },
  // End _format_gen_server_terminate/1
  // Deps: [:logger._format_gen_server_reason/1, Exception.format_stacktrace/1]

  // The text (a JS string) of a message in one of the forms logger takes: {Format, Args}, a report or
  // a string. Raises when the message has another form or can't be formatted.
  // Start _format_message/2
  "_format_message/2": (message, metadata) => {
    const toText = (chardata) => {
      const binary = Erlang_Unicode["characters_to_binary/2"](
        chardata,
        Type.atom("utf8"),
      );

      if (!Type.isBinary(binary)) {
        Interpreter.raiseArgumentError("invalid character data");
      }

      return Bitstring.toText(binary);
    };

    const formatArgs = (formatAndArgs) =>
      toText(
        Interpreter.moduleProxy(Type.atom("io_lib"))["format/2"](
          ...Type.tupleToArray(formatAndArgs),
        ),
      );

    if (Type.isTuple(message)) {
      return formatArgs(message);
    }

    const isReport =
      Type.isMap(message) ||
      (Type.isList(message) &&
        !Type.isEmptyList(message) &&
        Type.isTuple(Type.listHead(message)));

    if (!isReport) {
      return toText(message);
    }

    const label = Type.isMap(message)
      ? Type.mapGet(message, Type.atom("label"))
      : undefined;

    if (
      label !== undefined &&
      Interpreter.isStrictlyEqual(
        label,
        Type.tuple([Type.atom("gen_server"), Type.atom("terminate")]),
      )
    ) {
      return Erlang_Logger["_format_gen_server_terminate/1"](message);
    }

    const callback = Type.mapGet(metadata, Type.atom("report_cb"));

    if (callback !== undefined && Type.isAnonymousFunction(callback)) {
      if (callback.arity === 1) {
        return formatArgs(
          Interpreter.callAnonymousFunctionSync(
            callback,
            [message],
            "the logger",
          ),
        );
      }

      const config = Type.map([
        [Type.atom("chars_limit"), Type.atom("unlimited")],
        [Type.atom("depth"), Type.atom("unlimited")],
        [Type.atom("single_line"), Type.boolean(false)],
      ]);

      return toText(
        Interpreter.callAnonymousFunctionSync(
          callback,
          [message, config],
          "the logger",
        ),
      );
    }

    // Elixir's Logger gives a map report as a keyword list.
    return HologramBoxedError.safeInspect(
      Type.isMap(message)
        ? Type.list(Type.mapEntries(message).map((entry) => Type.tuple(entry)))
        : message,
    );
  },
  // End _format_message/2
  // Deps: [:io_lib.format/2, :logger._format_gen_server_terminate/1, :unicode.characters_to_binary/2]

  // Every call of logger, error_logger and Elixir's Logger that passes the level check ends up here.
  // The client has none of the processes, handlers and settings of the server's logger, so this
  // prints to the browser console what Elixir's Logger shows by default. It also prints the other
  // reports of OTP that have a label, like the one for a message a gen_server doesn't handle, which
  // Elixir's Logger drops. The funs in a message or its metadata run as calls from JS, so they can't
  // wait. Only an exit signal that ends the process while they run gets out of here.
  // Start log_allowed/4
  "log_allowed/4": (location, level, message, metadata) => {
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

    const isAtomNamed = (term, name) =>
      Type.isAtom(term) && Type.atomToString(term) === name;

    // The supervisor and crash reports, which Elixir's Logger leaves out by default.
    const isSaslReport = (meta) => {
      const domain = Type.mapGet(meta, Type.atom("domain"));

      if (domain === undefined || !Type.isProperList(domain)) {
        return false;
      }

      const [first, second] = Type.listToArray(domain);

      return (
        first !== undefined &&
        (isAtomNamed(first, "supervisor_report") ||
          (isAtomNamed(first, "otp") &&
            second !== undefined &&
            isAtomNamed(second, "sasl")))
      );
    };

    const isLazy = (term) =>
      Type.isTuple(term) &&
      Type.tupleSize(term) === 2 &&
      Type.isAnonymousFunction(Type.tupleGet(term, 0));

    // Read only once the fun of a message has run, as on the server, since the fun can change the
    // metadata of the process.
    const callMetadata = () => {
      const processMetadata = Erlang["get/1"](Type.atom("$logger_metadata$"));

      return Type.mapMerge(
        Type.isMap(processMetadata)
          ? Type.mapMerge(location, processMetadata)
          : location,
        metadata,
      );
    };

    // The metadata with what the fun of the message gave, once it's known.
    let resolvedMetadata = null;

    // Returns null for a message that isn't printed.
    const formatText = () => {
      let resolvedMessage = message;
      let funMetadata = Type.map();

      if (isLazy(message)) {
        const [fun, arg] = Type.tupleToArray(message);

        resolvedMessage = Interpreter.callAnonymousFunctionSync(
          fun,
          [arg],
          "the logger",
        );

        // The fun can give metadata too.
        if (
          Type.isTuple(resolvedMessage) &&
          Type.tupleSize(resolvedMessage) === 2 &&
          Type.isMap(Type.tupleGet(resolvedMessage, 1))
        ) {
          funMetadata = Type.tupleGet(resolvedMessage, 1);
          resolvedMessage = Type.tupleGet(resolvedMessage, 0);
        }

        if (isAtomNamed(resolvedMessage, "ignore")) {
          return null;
        }
      }

      resolvedMetadata = Type.mapMerge(callMetadata(), funMetadata);

      return isSaslReport(resolvedMetadata)
        ? null
        : Erlang_Logger["_format_message/2"](resolvedMessage, resolvedMetadata);
    };

    const levelName = Type.atomToString(level);
    const previous = HologramBoxedError.deferring;

    // Nobody reads the report of an error raised while the text is worked out, and only a ProcessExit,
    // which has none, gets out of here.
    HologramBoxedError.deferring = true;

    try {
      let text;

      try {
        text = formatText();
      } catch (error) {
        if (Interpreter.isProcessExit(error)) {
          throw error;
        }

        text = isSaslReport(resolvedMetadata ?? callMetadata())
          ? null
          : HologramBoxedError.safeInspect(message);
      }

      if (text !== null) {
        // A page can replace the console function with JS that reaches Elixir code, and an error
        // raised there can go straight to the browser, so it must have its report.
        HologramBoxedError.withoutDeferring(() =>
          console[consoleMethods[levelName]](`[${levelName}] ${text}`),
        );
      }
    } catch (error) {
      // Nothing may go on in a process that has ended. For any other error there is nowhere left to
      // report the message.
      if (Interpreter.isProcessExit(error)) {
        throw error;
      }
    } finally {
      HologramBoxedError.deferring = previous;
    }

    return Type.atom("ok");
  },
  // End log_allowed/4
  // Deps: [:erlang.get/1, :logger._format_message/2]
};

export default Erlang_Logger;
