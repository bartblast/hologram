"use strict";

import Bitstring from "../bitstring.mjs";
import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// Hand-ported, not compiled: Elixir's versions would add about 10 KB (Brotli) to every page.
const Elixir_IO = {
  // Deps: [String.Chars.to_string/1, :unicode.characters_to_binary/2]
  "inspect/1": (term) => {
    return inspect(Type.atom("stdio"), term, Type.keywordList());
  },

  // Deps: [String.Chars.to_string/1, :unicode.characters_to_binary/2]
  "inspect/2": (term, opts) => {
    return inspect(Type.atom("stdio"), term, opts);
  },

  // The only one of the three that can be given a device of the app's own, so the callers of this one
  // ship :io.put_chars/2 (see @manually_ported_elixir_mfa_edges in Hologram.Compiler.CallGraph). The
  // other two need it only once the group leader isn't one of the browser's own devices, so
  // :erts_internal.group_leader/2 ships it for them.
  // Deps: [String.Chars.to_string/1, :io.put_chars/2, :unicode.characters_to_binary/2]
  "inspect/3": (device, term, opts) => {
    return inspect(device, term, opts);
  },

  // Deps: [IO.warn/2]
  "warn/1": (message) => {
    return Elixir_IO["warn/2"](message, Type.list());
  },

  // TODO: provide a more complete implementation.
  // Simplified temporary implementation - prints the message as a warning of the console. Once the name
  // standard_error isn't the browser's own device's, the text goes to that name instead, as on the BEAM.
  // The second argument (stacktrace options) is ignored on the client side, so that text is always the
  // one the BEAM sends for an empty stacktrace.
  // It uses :io.put_chars/2 only once standard_error has lost its name, so :erlang.unregister/1 ships
  // that function.
  // Deps: [String.Chars.to_string/1, :unicode.characters_to_binary/2]
  "warn/2": (message, _stacktraceOrOpts) => {
    const chardata = toChardata(message);

    const binary = Erlang_Unicode["characters_to_binary/2"](
      chardata,
      Type.atom("unicode"),
    );

    // Chardata with an invalid part gives a tuple.
    if (!Type.isBinary(binary)) {
      Interpreter.raiseBifError("badarg", "unicode", "characters_to_binary", [
        chardata,
      ]);
    }

    const text = Bitstring.toText(binary);
    const device = Type.atom("standard_error");
    const pid = ERTS.lookupName(device);

    if (
      pid !== null &&
      Interpreter.isStrictlyEqual(pid, ERTS.standardDevices.standardErrorPid)
    ) {
      ERTS.standardDevices.warn(text);
    } else {
      // The same nesting as on the BEAM, since an error carries it. The empty list is the stacktrace.
      putChars(
        device,
        Type.list([
          Type.bitstring(`warning: ${text}`),
          Type.list(),
          Type.integer(10),
          Type.integer(10),
        ]),
      );
    }

    return Type.atom("ok");
  },

  // TODO: provide a more complete implementation.
  // Simplified temporary implementation - evaluates the message function and delegates to warn/2.
  // Deps: [IO.warn/2]
  "warn_once/3": (_key, messageFun, _stacktraceDropLevels) => {
    return Elixir_IO["warn/2"](
      Interpreter.callAnonymousFunctionSync(messageFun, [], "IO.warn_once/3"),
      Type.list(),
    );
  },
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

function inspect(device, term, opts) {
  if ((!Type.isAtom(device) && !Type.isPid(device)) || !Type.isList(opts)) {
    Interpreter.raiseFunctionClauseError("IO", "inspect", 3, [
      device,
      term,
      opts,
    ]);
  }

  const label =
    Interpreter.accessKeywordListElement(opts, Type.atom("label")) ??
    Type.nil();

  const labelChardata = Type.isFalsy(label)
    ? Type.list()
    : Type.list([toChardata(label), Type.bitstring(": ")]);

  const text = Type.bitstring(Interpreter.inspect(term, opts));

  // Nested the way IO.puts/2 gives it to :io.put_chars/2, since an error carries it.
  const line = Type.list([labelChardata, text]);

  putChars(mapDevice(device), Type.list([line, Type.integer(10)]));

  return term;
}

// Based on: IO.map_dev/1
function mapDevice(device) {
  const name = Type.isAtom(device) ? Type.atomToString(device) : null;

  if (name === "stdio") {
    return Type.atom("standard_io");
  }

  return name === "stderr" ? Type.atom("standard_error") : device;
}

// Does what :io.put_chars/2 does. The browser's own devices are asked directly, so that the
// runtime doesn't need that function, which would add OTP's :io module to every app.
function putChars(device, chardata) {
  const pid = browserDevicePid(device);

  if (pid === null) {
    // Raises undef when the bundle doesn't have the function, which takes a call to inspect/3,
    // :erlang.unregister/1 or :erts_internal.group_leader/2 that the compiler can't see.
    const ioModule =
      Interpreter.moduleProxy("io") ?? Interpreter.missingModule("io");

    ioModule["put_chars/2"](device, chardata);
    return;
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
}

// Based on: IO.to_chardata/1
function toChardata(term) {
  return Type.isList(term) ? term : Elixir_String_Chars["to_string/1"](term);
}

export default Elixir_IO;
