"use strict";

import Bitstring from "../bitstring.mjs";
import Erlang from "./erlang.mjs";
import Erlang_Hologram_Logger from "./hologram_logger.mjs";
import Erlang_Unicode from "./unicode.mjs";
import HologramBoxedError from "../errors/boxed_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Logger = {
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
      return Erlang_Hologram_Logger["_format_gen_server_terminate/1"](message);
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
  // Deps: [:hologram_logger._format_gen_server_terminate/1, :io_lib.format/2, :unicode.characters_to_binary/2]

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
