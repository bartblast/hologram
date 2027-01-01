"use strict";

import Bitstring from "../bitstring.mjs";
import ERTS from "../erts.mjs";
import Inspector from "../inspector.mjs";
import Interpreter from "../interpreter.mjs";
import Stacktrace from "../stacktrace.mjs";
import Type from "../type.mjs";
import WaitingCall from "../erts/waiting_call.mjs";

// Hand-ported, not compiled: Elixir's versions would add about 10 KB (Brotli) to every page.
// The scheduler's entry blocks of these functions give them one more argument, canWait. When it's true,
// they return a WaitingCall (erts/waiting_call.mjs) in place of the result for what they may have to
// wait for: an output device of the app's own, the String.Chars code that turns the label or the
// message into text, and the message function of warn_once/3. Without it they make a plain call.

// Deps: [String.Chars.to_string/1, :unicode.characters_to_binary/2]
const inspect1 = (term, canWait) => {
  return inspect(Type.atom("stdio"), term, Type.keywordList(), canWait);
};

// Deps: [String.Chars.to_string/1, :unicode.characters_to_binary/2]
const inspect2 = (term, opts, canWait) => {
  return inspect(Type.atom("stdio"), term, opts, canWait);
};

// The only one of the three that can be given a device of the app's own, so the callers of this one
// ship :io.put_chars/2 (see @manually_ported_elixir_mfa_edges in Hologram.Compiler.CallGraph). The
// other two need it only once the group leader isn't one of the browser's own devices, so
// :erts_internal.group_leader/2 ships it for them.
// Deps: [String.Chars.to_string/1, :io.put_chars/2, :unicode.characters_to_binary/2]
const inspect3 = (device, term, opts, canWait) => {
  return inspect(device, term, opts, canWait);
};

// Deps: [IO.warn/2]
const warn1 = (message, canWait) => {
  // The first two entries are the ones of Process.info/2 and of this function.
  const stacktrace = Type.listToArray(currentStacktrace()).slice(2);

  return warn2(message, Type.list(stacktrace), canWait);
};

// Prints the message and where it's from as a warning of the console, or collects them inside
// Code.with_diagnostics/2. Once the name standard_error isn't the browser's own device's, the text
// goes to that name instead, as on the BEAM.
// The browser can't read the source files, so the text is always the one the server prints when it
// can't read them either, without the line of the source.
// It uses :io.put_chars/2 only once standard_error has lost its name, so :erlang.unregister/1 ships
// that function.
// Only a file needs String.to_charlist/1, and warn/1 and warn_once/3 never give one, so just the
// callers of this one ship it (see @manually_ported_elixir_mfa_edges in Hologram.Compiler.CallGraph).
// Deps: [Macro.inspect_atom/3, String.Chars.to_string/1, String.to_charlist/1, :unicode.characters_to_binary/2]
const warn2 = (message, stacktraceInfo, canWait) => {
  if (isEnv(stacktraceInfo)) {
    const envValue = (key) =>
      Erlang_Maps["get/2"](Type.atom(key), stacktraceInfo);

    const line = envValue("line");

    return warnAtLocation(message, line, line, envValue, canWait);
  }

  const isListStartingWithTuple = (size) =>
    Type.isNonemptyList(stacktraceInfo) &&
    Type.isTupleOfSize(Type.listHead(stacktraceInfo), size);

  if (isListStartingWithTuple(2)) {
    const keywordValue = (key) => Stacktrace.locationValue(stacktraceInfo, key);

    if (Type.isFalsy(keywordValue("file"))) {
      return warn2(message, Type.list(), canWait);
    }

    const line = keywordValue("line");
    const column = keywordValue("column");

    const position =
      Type.isFalsy(line) || Type.isFalsy(column)
        ? line
        : Type.tuple([line, column]);

    return warnAtLocation(message, position, line, keywordValue, canWait);
  }

  if (Type.isEmptyList(stacktraceInfo) || isListStartingWithTuple(4)) {
    return withChardata(message, canWait, (chardata) =>
      emitWarning(
        Type.integer(0),
        Type.nil(),
        chardata,
        stacktraceInfo,
        canWait,
      ),
    );
  }

  Interpreter.raiseFunctionClauseError("IO", "warn", 2, [
    message,
    stacktraceInfo,
  ]);
};

// Deps: [IO.warn/2]
const warnOnce = (key, messageFun, stacktraceDropLevels, canWait) => {
  const stacktrace = dropStacktraceLevels(
    currentStacktrace(),
    stacktraceDropLevels,
  );

  if (!isFirstWarning(key, stacktrace)) {
    return Type.atom("ok");
  }

  if (canWait) {
    // The call of warn/2 is a tail call, as on the BEAM, so its errors have no frame of this function.
    // It finds warn/2 by name, which ships with this function for that (see
    // @manually_ported_elixir_mfas_called_by_name in Hologram.Compiler.CallGraph).
    return new WaitingCall(
      (scheduler) => scheduler.callFun(messageFun, []),
      (message) =>
        new WaitingCall((scheduler) =>
          scheduler.apply(
            Type.alias("IO"),
            Type.atom("warn"),
            Type.list([message, stacktrace]),
          ),
        ),
    );
  }

  const message = Interpreter.callAnonymousFunctionSync(
    messageFun,
    [],
    "IO.warn_once/3",
  );

  return warn2(message, stacktrace);
};

// The PID of the browser's own device that the device stands for, or null when it's another one.
function browserDevicePid(device) {
  let pid;

  if (Type.isPid(device)) {
    pid = device;
  } else if (Type.atomToString(device) === "standard_io") {
    pid = ERTS.groupLeader;
  } else {
    // Another process can have a device's name, once the device lost it.
    pid = ERTS.lookupName(device);
  }

  return pid !== null && ERTS.standardDevices.isDevice(pid) ? pid : null;
}

function byteStringToBytes(text) {
  return Uint8Array.from(text, (char) => char.charCodeAt(0));
}

// A string with a character for each byte, so that text functions work on bytes that aren't UTF-8.
function bytesToByteString(bytes) {
  return Array.from(bytes, (byte) => String.fromCharCode(byte)).join("");
}

// What Process.info(self(), :current_stacktrace) gives to a function of this module, or an empty list
// with client stacktraces off, since there are no frames then. The entry of Process.info/2, which the
// client doesn't call, counts towards the most entries a stacktrace has.
function currentStacktrace() {
  if (!globalThis.Hologram.config.stacktraces) {
    return Type.list();
  }

  const processInfoFrame = {
    module: "Process",
    function: "info",
    arityOrArgs: 2,
    file: null,
    line: null,
    errorInfo: null,
  };

  return ERTS.callStack.boxFrames([
    processInfoFrame,
    ...ERTS.callStack.snapshot(),
  ]);
}

// Based on: Enum.drop/2
function dropStacktraceLevels(stacktrace, levels) {
  if (!Type.isInteger(levels)) {
    Interpreter.raiseFunctionClauseError(
      "Enum",
      "drop",
      2,
      [stacktrace, levels],
      null,
      {module: "IO", function: "warn_once", arityOrArgs: 3},
    );
  }

  const count = Type.integerToNumber(levels);
  const entries = Type.listToArray(stacktrace);

  return Type.list(count < 0 ? entries.slice(0, count) : entries.slice(count));
}

// Based on: :elixir_errors.emit_diagnostic/6
// Inside Code.with_diagnostics/2, which keeps {diagnostics, log} in the process dictionary, the
// warning is added to the diagnostics, and printed only when log is true.
// The text shows the file and the line as the stacktrace has them, so the position, which can have a
// column too, is only in the diagnostic.
function emitWarning(position, file, chardata, stacktrace, canWait) {
  // Gives a tuple for chardata with an invalid part.
  const message = Erlang_Unicode["characters_to_binary/2"](
    chardata,
    Type.atom("unicode"),
  );

  const collectorKey = Type.atom("elixir_code_diagnostics");
  const collector = ERTS.processDictionary.get(collectorKey);

  if (collector === undefined) {
    return printWarning(file, message, stacktrace, canWait, () =>
      Type.atom("ok"),
    );
  }

  const [diagnostics, log] = Type.tupleToArray(collector);

  if (!Type.isBoolean(log)) {
    Interpreter.raiseCaseClauseError(collector);
  }

  const collect = () => {
    const diagnostic = Type.map([
      [Type.atom("severity"), Type.atom("warning")],
      [Type.atom("source"), file],
      [Type.atom("file"), file],
      [Type.atom("position"), position],
      [Type.atom("message"), message],
      [Type.atom("stacktrace"), stacktrace],
      [Type.atom("span"), Type.nil()],
    ]);

    ERTS.processDictionary.put(
      collectorKey,
      Type.tuple([Type.cons(diagnostic, diagnostics), log]),
    );

    return Type.atom("ok");
  };

  // A warning that can't be printed isn't kept.
  return Type.isTrue(log)
    ? printWarning(file, message, stacktrace, canWait, collect)
    : collect();
}

// Based on: String.to_charlist/1 of Path.relative_to_cwd/1
function fileToCharlist(file) {
  if (!Type.isBinary(file) && !Type.isList(file)) {
    Interpreter.raiseFunctionClauseError(
      "IO",
      "chardata_to_string",
      1,
      [file],
      null,
      {module: "IO", function: "warn", arityOrArgs: 2},
    );
  }

  // A list is turned into text or raises before the path is made relative.
  const path = Type.isList(file)
    ? Elixir_String_Chars["to_string/1"](file)
    : file;

  const text = Bitstring.toText(path);

  if (text !== false) {
    return Type.charlist(relativeToWorkingDirectory(text));
  }

  // A binary is made relative before its UTF-8 is checked, so invalid bytes can be gone by then.
  const relativePath = Bitstring.fromBytes(
    byteStringToBytes(
      relativeToWorkingDirectory(
        bytesToByteString(Bitstring.toBytes(path)),
        bytesToByteString(new TextEncoder().encode(ERTS.workingDirectory)),
      ),
    ),
  );

  const relativeText = Bitstring.toText(relativePath);

  // Invalid UTF-8 raises in the function the server calls.
  return relativeText === false
    ? Elixir_String["to_charlist/1"](relativePath)
    : Type.charlist(relativeText);
}

function inspect(device, term, opts, canWait) {
  if ((!Type.isAtom(device) && !Type.isPid(device)) || !Type.isList(opts)) {
    Interpreter.raiseFunctionClauseError("IO", "inspect", 3, [
      device,
      term,
      opts,
    ]);
  }

  // Based on: Keyword.pop/3
  // It checks the items of the options only when they have a label, even a nil one, and before the
  // label is turned into text.
  const labelKey = Type.atom("label");
  const label = Interpreter.keywordGet(opts, labelKey, null);

  const inspectOpts =
    label === null
      ? opts
      : Interpreter.keywordDeleteKey(opts, labelKey, {
          function: "inspect",
          arityOrArgs: 3,
        });

  const print = (labelChardata) => {
    const text = Type.bitstring(Inspector.inspect(term, inspectOpts, true));

    // Nested the way IO.puts/2 gives it to :io.put_chars/2, since an error carries it.
    const line = Type.list([labelChardata, text]);

    return putChars(
      mapDevice(device),
      Type.list([line, Type.integer(10)]),
      canWait,
      () => term,
    );
  };

  return label === null || Type.isFalsy(label)
    ? print(Type.list())
    : withChardata(label, canWait, (chardata) =>
        print(Type.list([chardata, Type.bitstring(": ")])),
      );
}

function isEnv(term) {
  return (
    Type.isStruct(term, "Macro.Env") &&
    Type.mapHas(term, Type.atom("line")) &&
    Type.mapHas(term, Type.atom("file"))
  );
}

// Based on: :elixir_config.warn/2
// Whether the function that the stacktrace starts at gives a warning with this key for the first time.
// The count is kept where Elixir keeps it. With no entries left Elixir doesn't count. With client
// stacktraces off there's no function to tell apart, so the key alone counts, under nil names that no
// entry has.
function isFirstWarning(key, stacktrace) {
  let mfa;

  if (!globalThis.Hologram.config.stacktraces) {
    mfa = [Type.nil(), Type.nil(), Type.integer(0)];
  } else if (Type.isEmptyList(stacktrace)) {
    return true;
  } else {
    mfa = Type.tupleToArray(Type.listHead(stacktrace)).slice(0, 3);
  }

  const tableName = Type.atom("elixir_config");
  const counterKey = Type.tuple([Type.atom("warn"), key, ...mfa]);
  const table = ERTS.etsTables.find(tableName, "write");

  // The app deleted the table, or put one that this process can't write to under its name.
  if (typeof table === "string") {
    const updateOp = Type.tuple([2, 1, 1, 1].map((n) => Type.integer(n)));
    const defaultObject = Type.tuple([counterKey, Type.integer(-1)]);

    Interpreter.raiseBifError(
      "badarg",
      "ets",
      "update_counter",
      [tableName, counterKey, updateOp, defaultObject],
      undefined,
      table,
      {function: "warn_once", arityOrArgs: 3},
    );
  }

  const isFirst = !table.has(counterKey);
  table.insert(Type.tuple([counterKey, Type.integer(isFirst ? 0 : 1)]));

  return isFirst;
}

// Based on: Macro.Env.stacktrace/1
function locationToStacktrace(module, fun, file, line) {
  let mfa;

  if (Type.isNil(module)) {
    mfa = [
      Type.atom("elixir_compiler"),
      Type.atom("__FILE__"),
      Type.integer(1),
    ];
  } else if (Type.isNil(fun)) {
    mfa = [module, Type.atom("__MODULE__"), Type.integer(0)];
  } else {
    if (!Type.isTupleOfSize(fun, 2)) {
      Interpreter.raiseMatchError(fun);
    }

    mfa = [module, ...Type.tupleToArray(fun)];
  }

  const location = Type.keywordList([
    [Type.atom("file"), fileToCharlist(file)],
    [Type.atom("line"), line],
  ]);

  return Type.list([Type.tuple([...mfa, location])]);
}

// Based on: IO.map_dev/1
function mapDevice(device) {
  const name = Type.isAtom(device) ? Type.atomToString(device) : null;

  if (name === "stdio") {
    return Type.atom("standard_io");
  }

  return name === "stderr" ? Type.atom("standard_error") : device;
}

// Based on: :elixir_errors.print_diagnostic/2
// The console marks a warning itself, so the text for it has no "warning: " and no line breaks at the
// end.
// Returns what putChars() does.
function printWarning(file, message, stacktrace, canWait, finish) {
  const locationEntry = Type.isNil(file)
    ? null
    : Stacktrace.formatEntry(Type.listHead(stacktrace));

  if (!Type.isBinary(message)) {
    raiseInvalidMessage(message, locationEntry);
  }

  const messageText = Bitstring.toText(message);

  const text =
    locationEntry === null
      ? messageText
      : `${messageText}\n└─ ${locationEntry}`;

  const entries = locationEntry === null ? stacktraceToEntries(stacktrace) : [];

  const device = Type.atom("standard_error");
  const pid = ERTS.lookupName(device);

  if (
    pid !== null &&
    Interpreter.isStrictlyEqual(pid, ERTS.standardDevices.standardErrorPid)
  ) {
    ERTS.standardDevices.warn([text, ...entries].join("\n  "));
    return finish();
  }

  // The same nesting as on the BEAM, since an error carries it.
  return putChars(
    device,
    Type.list([
      Type.bitstring(`warning: ${text}`),
      Type.list(
        entries.map((entry) =>
          Type.list([Type.bitstring("\n  "), Type.bitstring(entry)]),
        ),
      ),
      Type.integer(10),
      Type.integer(10),
    ]),
    canWait,
    finish,
  );
}

// Does what :io.put_chars/2 does. The browser's own devices are asked directly, so that the
// runtime doesn't need that function, which would add OTP's :io module to every app.
// Returns what finish() gives once the text is printed. With canWait, it returns a WaitingCall for a
// device that isn't one of the browser's own, since that one replies in a message.
function putChars(device, chardata, canWait, finish) {
  const pid = browserDevicePid(device);

  if (pid === null) {
    if (canWait) {
      return new WaitingCall(
        (scheduler) =>
          scheduler.apply(
            Type.atom("io"),
            Type.atom("put_chars"),
            Type.list([device, chardata]),
          ),
        finish,
      );
    }

    // Raises undef when the bundle doesn't have the function, which takes a call to inspect/3,
    // :erlang.unregister/1 or :erts_internal.group_leader/2 that the compiler can't see.
    const ioModule =
      Interpreter.moduleProxy("io") ?? Interpreter.missingModule("io");

    ioModule["put_chars/2"](device, chardata);

    return finish();
  }

  const reply = ERTS.standardDevices.request(
    pid,
    Type.tuple([Type.atom("put_chars"), Type.atom("unicode"), chardata]),
  );

  // {:error, reason}, for a label that isn't valid chardata.
  if (Type.isTuple(reply)) {
    Interpreter.raiseBifError(
      "badarg",
      "io",
      "put_chars",
      [device, chardata],
      "erl_stdlib_errors",
      Type.tuple([Type.atom("device"), Type.tupleGet(reply, 1)]),
      {function: "inspect", arityOrArgs: 3},
    );
  }

  return finish();
}

// The server puts the message into the text with another function when it has a location, which
// raises without an explanation.
function raiseInvalidMessage(message, locationEntry) {
  if (locationEntry === null) {
    Interpreter.raiseBifError("badarg", "unicode", "characters_to_binary", [
      Type.list([Type.bitstring("warning:"), Type.charlist(" "), message]),
    ]);
  }

  Interpreter.raiseBifError(
    "badarg",
    "io_lib",
    "format",
    [
      Type.charlist("~ts ~ts\n└─ ~ts"),
      Type.list([
        Type.bitstring("warning:"),
        message,
        Type.bitstring(locationEntry),
      ]),
    ],
    null,
  );
}

// Based on: Path.relative_to_cwd/1
// Written by hand, because the compiled one would ship the code of Path with every app that warns.
function relativeToWorkingDirectory(
  path,
  workingDirectory = ERTS.workingDirectory,
) {
  const isAbsolute = path.startsWith("/");
  const names = [];

  for (const name of path.split("/")) {
    if (name === "..") {
      if (names.length > 0 && names.at(-1) !== "..") {
        names.pop();
      } else if (!isAbsolute) {
        names.push(name);
      }
    } else if (name !== "" && name !== ".") {
      names.push(name);
    }
  }

  const expanded = names.join("/");

  if (!isAbsolute) {
    return expanded || ".";
  }

  const absolute = `/${expanded}`;

  if (absolute === workingDirectory) {
    return ".";
  }

  const prefix = workingDirectory.replace(/\/?$/, "/");

  return absolute.startsWith(prefix) ? absolute.slice(prefix.length) : absolute;
}

// The text of each entry. An improper tail raises only after the entries before it, as a list
// comprehension does.
function stacktraceToEntries(stacktrace) {
  const entries = [];
  let rest = stacktrace;

  while (Type.isNonemptyList(rest)) {
    entries.push(Stacktrace.formatEntry(Type.listHead(rest)));
    rest = Type.listTail(rest);
  }

  if (!Type.isList(rest)) {
    Erlang["error/1"](Type.tuple([Type.atom("bad_generator"), rest]));
  }

  return entries;
}

// Warns with the place that value() gives for :module, :function and :file.
function warnAtLocation(message, position, line, value, canWait) {
  const file = value("file");

  return withChardata(message, canWait, (chardata) => {
    const stacktrace = locationToStacktrace(
      value("module"),
      value("function"),
      file,
      line,
    );

    return emitWarning(position, file, chardata, stacktrace, canWait);
  });
}

// Based on: IO.to_chardata/1
// Returns what finish() gives for the chardata of the term. With canWait, it returns a WaitingCall for
// a term that isn't chardata yet, since the app's own String.Chars code can wait.
function withChardata(term, canWait, finish) {
  if (Type.isBinary(term) || Type.isList(term)) {
    return finish(term);
  }

  return canWait
    ? new WaitingCall(
        (scheduler) =>
          scheduler.apply(
            Type.alias("String.Chars"),
            Type.atom("to_string"),
            Type.list([term]),
          ),
        finish,
      )
    : finish(Elixir_String_Chars["to_string/1"](term));
}

export {
  inspect1 as "inspect/1",
  inspect2 as "inspect/2",
  inspect3 as "inspect/3",
  warn1 as "warn/1",
  warn2 as "warn/2",
  warnOnce as "warn_once/3",
};
