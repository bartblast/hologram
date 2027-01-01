"use strict";

import Bitstring from "../bitstring.mjs";
import ErlangTermPrinter from "../erlang_term_printer.mjs";
import HologramBoxedError from "../errors/boxed_error.mjs";
import HologramInterpreterError from "../errors/interpreter_error.mjs";
import Interpreter from "../interpreter.mjs";
import NodeTable from "./node_table.mjs";
import Type from "../type.mjs";

// The browser's standard output devices: user (stdout) and standard_error. They are native processes:
// each has a PID, but there is no Erlang code behind it, and request() answers what an io_request
// message asks of one, the way OTP's group.erl and standard_error.erl do without a terminal and with
// stdin closed.
//
// user prints with console.log, and standard_error with console.error. IO.warn/1,2 print with
// console.warn, through warn(). A console call adds its own line break, so a device prints
// everything up to the last "\n", without that "\n", as one call, and holds the unfinished line
// after it. A held line is printed by a timeout, or when the other device prints, which keeps the
// order of the output. So only one device holds text at a time.
//
// Not every browser's console knows ANSI escape codes, so the private port :io._style_ansi_text/2
// turns them into the console's own %c styles. It's only in the bundles of apps that use IO.ANSI
// or can color the text of inspect. Without it, the text is printed as it is, codes included. A style
// stays until a code changes it, also for the next prints and on the other device, as both print to
// one console.
//
// A page can replace a console function with JS that reaches Elixir code, and an error raised there can
// go straight to the browser. So the console is called with the deferring flag of HologramBoxedError
// off, for such an error to have its report.
//
// With a terminal set, the text goes there as it is and at once, and nothing goes to the console.
//
// A malformed request gets the reply to an unknown one, where OTP 29's user device would crash on
// several of them.
export default class StandardDevices {
  // Lazy, and made again when the page load's creation was assigned after them, for the same reasons
  // as ERTS.INIT_PID.
  static #standardErrorPid = null;
  static #userPid = null;

  // Null stands for the default, the user device.
  static #groupLeader = null;

  // The name of the device that holds an unfinished line, the line, and the timeout that prints it.
  // The device and the timeout are null, and the line empty, when nothing is held.
  static #heldDevice = null;
  static #heldText = "";
  static #heldTimeout = null;

  // The style the ANSI codes printed so far have left for the next text, as :io._style_ansi_text/2
  // gives it. It's empty for plain text.
  static #style = {};

  static #terminal = null;

  // The group leader of the root process in a build without pausable execution. With the scheduler, each
  // process has its own, and the root process only starts with this one. ERTS.groupLeader picks between
  // the two. This one never asks the scheduler, which reads it to make the root process.
  static get groupLeader() {
    return $.#groupLeader ?? $.userPid;
  }

  static set groupLeader(pid) {
    $.#groupLeader = pid;
  }

  static get standardErrorPid() {
    $.#standardErrorPid = $.#pidFor($.#standardErrorPid, 2);

    return $.#standardErrorPid;
  }

  // Null, or an object with write(text, device), where device is "user" or "standard_error".
  static get terminal() {
    return $.#terminal;
  }

  // Codes that go to a terminal style only what it shows, so the console starts with no style after it.
  static set terminal(terminal) {
    $.flush();
    $.#style = {};
    $.#terminal = terminal;
  }

  static get userPid() {
    $.#userPid = $.#pidFor($.#userPid, 1);

    return $.#userPid;
  }

  // Prints the term in Erlang syntax on the user device, for :erlang.display/1.
  static display(term) {
    $.write("user", `${ErlangTermPrinter.print(term)}\n`);
  }

  // Prints the unfinished line, if a device holds one.
  static flush() {
    if ($.#heldDevice !== null) {
      $.#printHeld(false);
    }
  }

  static isDevice(pid) {
    return $.#deviceName(pid) !== null;
  }

  // The PID of the device registered under the name (an atom), or null when no device has it.
  static lookup(name) {
    switch (Type.atomToString(name)) {
      case "standard_error":
        return $.standardErrorPid;

      case "user":
        return $.userPid;

      default:
        return null;
    }
  }

  // The names of the devices, as an array of atoms.
  static registeredNames() {
    return [Type.atom("standard_error"), Type.atom("user")];
  }

  // The reply of the device with the given PID to the request of an io_request message. isFromPid
  // tells whether the message gives its sender by a PID. When it doesn't, user knows no requests for
  // input, as on the BEAM.
  static request(pid, request, isFromPid = true) {
    const device = $.#deviceName(pid);

    if (device === null) {
      throw new HologramInterpreterError(
        `${Interpreter.inspect(pid)} is not a standard output device`,
      );
    }

    const inputTags = ["get_chars", "get_line", "get_password", "get_until"];

    if (!isFromPid && $.#isTagged(request, inputTags)) {
      return $.#error(Type.atom("request"));
    }

    return $.#handleRequest(device, request, true);
  }

  // Drops the held line without printing it.
  static reset() {
    clearTimeout($.#heldTimeout);
    $.#heldDevice = null;
    $.#heldText = "";
    $.#heldTimeout = null;

    $.#groupLeader = null;
    $.#style = {};
    $.#terminal = null;
  }

  // Prints the text (a JS string) as a warning of the console, after the unfinished line a device
  // holds. A terminal gets it as a line of standard_error.
  static warn(text) {
    if ($.#terminal !== null) {
      $.#terminal.write(`${text}\n`, "standard_error");
      return;
    }

    $.flush();

    const args = $.#toConsoleArguments(text);
    HologramBoxedError.withoutDeferring(() => console.warn(...args));
  }

  // Writes the text (a JS string) to the device, "user" or "standard_error".
  static write(device, text) {
    if (text === "") {
      return;
    }

    if ($.#terminal !== null) {
      $.#terminal.write(text, device);
      return;
    }

    if ($.#heldDevice !== device) {
      $.flush();
    }

    const lastLineEnd = text.lastIndexOf("\n");

    if (lastLineEnd === -1) {
      $.#hold(device, text);
      return;
    }

    // Held text belongs to this device here, so it starts the first line.
    $.#hold(device, text.slice(0, lastLineEnd));
    $.#printHeld(true);

    // Printing may have made the other device hold a line, when the page wraps the console with code
    // that writes to it, so the rest goes through the checks above again.
    $.write(device, text.slice(lastLineEnd + 1));
  }

  // The chardata M:F(A) gives for a put_chars request, or null when the call fails. It's called as
  // "catch apply(M, F, A)", so a thrown value counts as the result.
  static #applyForChars(module, fun, args) {
    try {
      return Interpreter.applySync(module, fun, args);
    } catch (error) {
      // A fault in the runtime itself is carried out unchanged, and so is Hologram's own misuse
      // error. The client raises it for a function that waits, which can't wait here, while on the
      // BEAM it can. A misuse error that the function raises itself isn't told apart from that one.
      if (
        !(error instanceof HologramBoxedError) ||
        (HologramBoxedError.isError(error) &&
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          Type.isStruct(error.value, "Hologram.MisuseError"))
      ) {
        throw error;
      }

      return Type.atomToString(error.kind) === "throw"
        ? // eslint-disable-next-line hologram/no-term-field-access -- not a term
          error.value
        : null;
    }
  }

  // The text of the chardata, or null when it isn't valid chardata in the encoding.
  static #chardataToText(chardata, encoding) {
    let binary;

    try {
      binary = Erlang_Unicode["characters_to_binary/2"](chardata, encoding);
    } catch (error) {
      if (error instanceof HologramBoxedError) {
        return null;
      }

      throw error;
    }

    // Chardata with an invalid part gives a tuple.
    return Type.isBinary(binary) ? Bitstring.toText(binary) : null;
  }

  // The name of the device with the given PID, or null when no device has it.
  static #deviceName(pid) {
    if (Interpreter.isStrictlyEqual(pid, $.userPid)) {
      return "user";
    }

    return Interpreter.isStrictlyEqual(pid, $.standardErrorPid)
      ? "standard_error"
      : null;
  }

  static #error(reason) {
    return Type.tuple([Type.atom("error"), reason]);
  }

  // What user answers is what it answers under Elixir, which sets binary to true.
  static #getOptions(device) {
    const no = Type.boolean(false);

    const options =
      device === "user"
        ? [
            ["expand_fun", no],
            ["echo", no],
            ["line_history", no],
            ["log", Type.atom("none")],
            ["binary", Type.boolean(true)],
            ["encoding", Type.atom("unicode")],
            ["terminal", no],
            ["stdout", no],
            ["stderr", no],
            ["stdin", no],
          ]
        : [
            ["encoding", Type.atom("unicode")],
            ["onlcr", no],
            ["log", Type.atom("none")],
            ["terminal", no],
          ];

    return Type.keywordList(
      options.map(([key, value]) => [Type.atom(key), value]),
    );
  }

  // hasReceiver tells whether the reply goes to the sender of the io_request message. It's false for
  // all but the last of a list of requests, see #putChars().
  static #handleRequest(device, request, hasReceiver) {
    let reply = null;

    if (Type.isAtom(request)) {
      if (Type.atomToString(request) === "getopts") {
        reply = $.#getOptions(device);
      }
    } else if (Type.isTuple(request) && Type.tupleSize(request) > 0) {
      const [tag, ...args] = Type.tupleToArray(request);

      if (Type.isAtom(tag)) {
        reply = $.#handleTaggedRequest(device, tag, args, hasReceiver);
      }
    }

    if (reply !== null) {
      return reply;
    }

    return device === "user"
      ? $.#error(Type.atom("request"))
      : $.#error(Type.tuple([Type.atom("request"), request]));
  }

  // The reply to a request that is a tuple, given as its tag and the rest, or null when the device
  // doesn't know the request or it's malformed.
  static #handleTaggedRequest(device, tag, args, hasReceiver) {
    const tagName = Type.atomToString(tag);

    switch (`${tagName}/${args.length}`) {
      // The forms without an encoding are from before OTP R13, and mean latin1.
      case "put_chars/1":
      case "put_chars/3":
        return $.#putChars(device, Type.atom("latin1"), args, hasReceiver);

      case "put_chars/2":
      case "put_chars/4":
        return $.#putChars(device, args[0], args.slice(1), hasReceiver);

      case "requests/1":
        return $.#runRequests(device, args[0], hasReceiver);

      case "setopts/1":
        return $.#setOptions(device, args[0]);

      case "get_geometry/1":
        return device === "user" || $.#isAtomNamed(args[0], ["columns", "rows"])
          ? $.#error(Type.atom("enotsup"))
          : null;

      case "get_password/1":
        return device === "user" ? $.#error(Type.atom("enotsup")) : null;

      case "get_line/2":
      case "get_chars/3":
      case "get_until/5":
        return device === "user" ? $.#read(args[0], args[1]) : null;

      default:
        return null;
    }
  }

  // Adds the text to the held line of the device. The other device holds nothing.
  static #hold(device, text) {
    $.#heldDevice = device;
    $.#heldText += text;
    $.#heldTimeout ??= setTimeout($.flush, 0);
  }

  static #isAtomNamed(term, names) {
    return Type.isAtom(term) && names.includes(Type.atomToString(term));
  }

  static #isEncoding(term) {
    return $.#isAtomNamed(term, ["latin1", "unicode"]);
  }

  // Whether the request is a tuple that starts with one of the atoms, given by their names.
  static #isTagged(request, names) {
    return (
      Type.isTuple(request) &&
      Type.tupleSize(request) > 0 &&
      $.#isAtomNamed(Type.tupleGet(request, 0), names)
    );
  }

  static #isValidOption(device, option) {
    const isUser = device === "user";

    if (Type.isAtom(option)) {
      return $.#isAtomNamed(
        option,
        isUser
          ? ["binary", "echo", "latin1", "list", "unicode"]
          : ["latin1", "unicode", "utf8"],
      );
    }

    if (
      !Type.isTuple(option) ||
      Type.tupleSize(option) !== 2 ||
      !Type.isAtom(Type.tupleGet(option, 0))
    ) {
      return false;
    }

    const value = Type.tupleGet(option, 1);

    switch (Type.atomToString(Type.tupleGet(option, 0))) {
      case "encoding":
        return $.#isAtomNamed(value, ["latin1", "unicode", "utf8"]);

      case "log":
        return $.#isAtomNamed(value, ["all", "input", "none", "output"]);

      case "binary":
      case "echo":
        return isUser && Type.isBoolean(value);

      // OTP turns it into the binary option, taking any value but false for true.
      case "list":
        return isUser;

      case "onlcr":
        return !isUser && Type.isBoolean(value);

      default:
        return false;
    }
  }

  // The given PID when it's a device PID of this page load, else a new one with the given number.
  static #pidFor(pid, number) {
    const creation = NodeTable.clientCreation;

    return pid?.segments[2] === creation
      ? pid
      : Type.pid(NodeTable.CLIENT_NODE, [number, 0, creation]);
  }

  // Prints the held text. A finished line is printed also when it's empty.
  static #printHeld(isLineFinished) {
    const device = $.#heldDevice;
    const args = $.#toConsoleArguments($.#heldText);

    clearTimeout($.#heldTimeout);
    $.#heldDevice = null;
    $.#heldText = "";
    $.#heldTimeout = null;

    // Text that only changes the style, like a reset after a line, leaves nothing to show.
    if (!isLineFinished && args.length === 1 && args[0] === "") {
      return;
    }

    HologramBoxedError.withoutDeferring(() => {
      if (device === "user") {
        console.log(...args);
      } else {
        console.error(...args);
      }
    });
  }

  // The source is [chars] or [module, function, args].
  static #putChars(device, encoding, source, hasReceiver) {
    if (!$.#isEncoding(encoding)) {
      return null;
    }

    const isCall = source.length === 3;
    const chars = isCall ? $.#applyForChars(...source) : source[0];
    const text = chars === null ? null : $.#chardataToText(chars, encoding);

    if (text !== null) {
      $.write(device, text);
      return Type.atom("ok");
    }

    if (device !== "user") {
      return $.#error(Type.atom("put_chars"));
    }

    const isUnicode = Type.atomToString(encoding) === "unicode";

    if (
      isCall &&
      (chars === null ||
        isUnicode ||
        !(Type.isList(chars) || Type.isBinary(chars)))
    ) {
      return $.#error(source[1]);
    }

    // On the BEAM, user passes latin1 chars on unchecked to its driver, which answers the sender
    // itself. So with no receiver, the error is lost, and the requests after this one still run.
    if (!isUnicode && !hasReceiver) {
      return Type.atom("ok");
    }

    return $.#error(Type.tuple([Type.atom("put_chars"), encoding, chars]));
  }

  // Prints the prompt and answers that the input has ended. OTP formats a prompt that is neither
  // chardata nor an atom with io_lib, which would put that module in every app, so it isn't printed.
  static #read(encoding, prompt) {
    if (!$.#isEncoding(encoding)) {
      return null;
    }

    const text = Type.isAtom(prompt)
      ? Type.atomToString(prompt)
      : $.#chardataToText(prompt, encoding);

    if (text !== null) {
      $.write("user", text);
    }

    return Type.atom("eof");
  }

  // Runs the requests in order up to the first that gives an error. In a list, user knows only the
  // requests that print. OTP 29's user crashes on any other one there.
  static #runRequests(device, requests, hasReceiver) {
    if (!Type.isProperList(requests)) {
      return null;
    }

    const lastIndex = Type.listLength(requests) - 1;
    let index = 0;
    let reply = Type.atom("ok");

    for (const request of Type.listItems(requests)) {
      if (
        device === "user" &&
        !$.#isTagged(request, ["put_chars", "requests"])
      ) {
        return $.#error(Type.atom("request"));
      }

      reply = $.#handleRequest(
        device,
        request,
        hasReceiver && index === lastIndex,
      );

      if (
        Type.isTuple(reply) &&
        Type.tupleSize(reply) === 2 &&
        $.#isAtomNamed(Type.tupleGet(reply, 0), ["error"])
      ) {
        break;
      }

      ++index;
    }

    return reply;
  }

  // Only checks the options, since none of them changes anything in a browser.
  static #setOptions(device, options) {
    if (device !== "user" && !Type.isList(options)) {
      return null;
    }

    const areValid =
      Type.isProperList(options) &&
      Type.listToArray(options).every((option) =>
        $.#isValidOption(device, option),
      );

    return areValid ? Type.atom("ok") : $.#error(Type.atom("enotsup"));
  }

  // The arguments of the console call that prints the text.
  static #toConsoleArguments(text) {
    const port = "_style_ansi_text/2";
    let args = [text];

    // Looked up for each print, since a page's bundle can bring the port after the first ones. The
    // module is undefined when no bundle has a function of :io, and a missing function reads as one
    // that raises, hence the check for an own property.
    const ioModule = globalThis.Erlang_Io ?? {};

    if (
      (text.includes("\x1b") || Object.keys($.#style).length > 0) &&
      Object.hasOwn(ioModule, port)
    ) {
      ({args, style: $.#style} = ioModule[port](text, $.#style));
    }

    // Chrome reads "%%" as an escaped "%" also in a call with one argument, where Firefox and Safari
    // don't, so the text is printed as a format string, which they all read the same way.
    return args.length === 1 && args[0].includes("%%")
      ? [`%c${args[0].replaceAll("%", "%%")}`, ""]
      : args;
  }
}

const $ = StandardDevices;
