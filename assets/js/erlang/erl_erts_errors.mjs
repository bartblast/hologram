"use strict";

import Bitstring from "../bitstring.mjs";
import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Erl_Erts_Errors = {
  // Mirrors OTP's private expand_error/1, returning boxed chardata. Every
  // fragment text is colocated here. A {notEncodable: type} tag expands to
  // the two-element iolist OTP builds, and fragments without an entry
  // (e.g. "not present in map") are literal texts that pass through
  // unchanged, like OTP's expand_error(Other) -> Other fallback.
  // Start _expand_error/1
  "_expand_error/1": (fragment) => {
    if (typeof fragment === "object") {
      return Type.list([
        Type.bitstring("not a textual representation of "),
        Type.bitstring(fragment.notEncodable),
      ]);
    }

    const texts = {
      bad_atomics_ref: "invalid atomics reference",
      bad_base: "not an integer in the range 2 through 36",
      bad_boolean: "not a boolean ('true' or 'false')",
      // Not a mistake: OTP's text for a wrong :counters reference says "atomics" too.
      bad_counters_ref: "invalid atomics reference",
      bad_destination: "invalid destination",
      bad_isdst: "not 'true', 'false', or 'undefined'",
      bad_localtime: "not a valid local time",
      bad_time_unit: "invalid time unit",
      bad_universaltime: "not a valid universal time",
      bad_encode_option: "not one of the atoms: latin1, utf8, or unicode",
      bad_ext_term: "invalid external representation of a term",
      bad_option: "invalid option in list",
      bad_or_unsafe_ext_term:
        "invalid or unsafe external representation of a term",
      bad_unicode: "invalid UTF8 encoding",
      beyond_end_time: "exceeds the maximum supported time value",
      dead_port: "the port identifier does not refer to an existing port",
      dead_process: "the pid does not refer to an existing process",
      non_existing_atom: "not an already existing atom",
      not_atom: "not an atom",
      not_binary: "not a binary",
      not_bitstring: "not a bitstring",
      not_cons: "not a nonempty list",
      not_device: "not a valid device type",
      not_float: "not a float",
      not_fun: "not a fun",
      not_integer: "not an integer",
      not_iodata: "not an iodata term",
      not_iolist: "not an iolist term",
      not_list: "not a list",
      not_live_node: "the node name is not part of a distributed system",
      not_local_pid: "not a local pid",
      not_local_port: "not a local port",
      not_map: "not a map",
      not_number: "not a number",
      not_pid: "not a pid",
      not_pid_or_port: "not a pid or a port",
      not_port: "not a port",
      not_proper_list: "not a proper list",
      not_ref: "not a reference",
      not_string: "not a list of characters",
      not_tuple: "not a tuple",
      range: "out of range",
      self_not_allowed: "the pid refers to the current process",
    };

    return Type.bitstring(texts[fragment] ?? fragment);
  },
  // End _expand_error/1
  // Deps: []

  // Mirrors OTP's private format_atomics_error/4. OTP raises for some calls it has no clause for, like
  // add/3 with an arity in place of the args, which Elixir turns into the plain "argument error" text -
  // the client gets the same text from the empty fragment list.
  // Start _format_atomics_error/4
  "_format_atomics_error/4": (fun, argsOrArity, reason, cause) => {
    const isAtomNamed = (term, name) =>
      Type.isAtom(term) && Type.atomToString(term) === name;

    const mustBeInt = Erlang_Erl_Erts_Errors["_must_be_int/3"];
    const mustBeList = Erlang_Erl_Erts_Errors["_must_be_list/2"];

    // Mirrors OTP's do_atomics_operation/1 and its compare_exchange clause, which check any number of
    // values the same way.
    const checkOperation = (ref, index, ...values) => {
      const array = Erlang_Atomics["_get_array/2"](ref, "atomics");

      if (array === null) {
        return [
          "bad_atomics_ref",
          mustBeInt(index, 1, Infinity),
          ...values.map((value) => mustBeInt(value, -Infinity, Infinity)),
        ];
      }

      const isSigned = array instanceof BigInt64Array;
      const min = isSigned ? -(2n ** 63n) : 0n;
      const max = 2n ** (isSigned ? 63n : 64n) - 1n;

      return [
        "",
        mustBeInt(index, 1, array.length),
        ...values.map((value) => mustBeInt(value, min, max)),
      ];
    };

    if (!Type.isAtom(fun) || !Type.isProperList(argsOrArity)) {
      return [];
    }

    const args = Type.listToArray(argsOrArity);

    switch (`${Type.atomToString(fun)}/${args.length}`) {
      case "add/3":
      case "add_get/3":
      case "compare_exchange/4":
      case "exchange/3":
      case "get/2":
      case "put/3":
      case "sub/3":
      case "sub_get/3":
        return checkOperation(...args);

      case "info/1":
        return ["bad_atomics_ref"];

      case "new/2": {
        const [size, options] = args;

        if (isAtomNamed(reason, "system_limit")) {
          return [
            "atomics array size reached a system limit",
            mustBeList(options, ""),
          ];
        }

        if (!isAtomNamed(reason, "badarg")) {
          return [];
        }

        return isAtomNamed(cause, "badopt")
          ? [mustBeInt(size, 1, Infinity), mustBeList(options, "bad_option")]
          : [mustBeInt(size, 1, Infinity)];
      }

      default:
        return [];
    }
  },
  // End _format_atomics_error/4
  // Deps: [:atomics._get_array/2, :erl_erts_errors._must_be_int/3, :erl_erts_errors._must_be_list/2]

  // Mirrors OTP's private format_counters_error/4. OTP raises for the calls it has no clause for, which
  // Elixir turns into the plain "argument error" text - the client gets the same text from the empty
  // fragment list.
  // Start _format_counters_error/4
  "_format_counters_error/4": (fun, argsOrArity, reason, cause) => {
    const isAtomNamed = (term, name) =>
      Type.isAtom(term) && Type.atomToString(term) === name;

    const mustBeInt = Erlang_Erl_Erts_Errors["_must_be_int/3"];
    const mustBeList = Erlang_Erl_Erts_Errors["_must_be_list/2"];

    // Returns the array of a {atomics, Ref} or {write_concurrency, Ref} tuple, or null when the term is
    // neither or the reference isn't one of an array of that kind.
    const getArray = (term) => {
      if (!Type.isTupleOfSize(term, 2)) {
        return null;
      }

      const [tag, ref] = Type.tupleToArray(term);

      if (isAtomNamed(tag, "atomics")) {
        return Erlang_Atomics["_get_array/2"](ref, "atomics");
      }

      return isAtomNamed(tag, "write_concurrency")
        ? Erlang_Atomics["_get_array/2"](ref, "counters")
        : null;
    };

    // Mirrors OTP's do_counters_operation/1. With a good array and index, OTP blames the value without
    // checking its range.
    const checkOperation = (ref, index, value) => {
      const array = getArray(ref);

      if (array === null) {
        return [
          "bad_counters_ref",
          mustBeInt(index, 1, Infinity),
          mustBeInt(value, -Infinity, Infinity),
        ];
      }

      const indexError = mustBeInt(index, 1, array.length);

      if (indexError !== "") {
        return ["", indexError];
      }

      return ["", "", Type.isInteger(value) ? "range" : "not_integer"];
    };

    if (!Type.isAtom(fun) || !Type.isProperList(argsOrArity)) {
      return [];
    }

    const args = Type.listToArray(argsOrArity);

    switch (`${Type.atomToString(fun)}/${args.length}`) {
      case "add/3":
      case "put/3":
      case "sub/3":
        return checkOperation(...args);

      case "get/2":
        return checkOperation(...args, Type.integer(0));

      case "info/1":
        return ["bad_counters_ref"];

      case "new/2": {
        const [size, options] = args;

        if (isAtomNamed(reason, "system_limit")) {
          return [
            "counters array size reached a system limit",
            mustBeList(options, ""),
          ];
        }

        if (!isAtomNamed(reason, "badarg")) {
          return [];
        }

        return isAtomNamed(cause, "badopt")
          ? [mustBeInt(size, 1, Infinity), mustBeList(options, "bad_option")]
          : [mustBeInt(size, 1, Infinity)];
      }

      default:
        return [];
    }
  },
  // End _format_counters_error/4
  // Deps: [:atomics._get_array/2, :erl_erts_errors._must_be_int/3, :erl_erts_errors._must_be_list/2]

  // Mirrors OTP's private format_erlang_error/3. Clauses for functions that
  // don't raise with an erl_erts_errors error_info frame on the client are
  // omitted - they fall through to the empty fragment list, like OTP's
  // catch-all clause, so their reasons derive the plain "argument error"
  // text. The ones that only some pages have can bring their own clause (see
  // ERTS.argErrors).
  // Start _format_erlang_error/3
  "_format_erlang_error/3": (fun, argsOrArity, cause) => {
    const args = Type.isList(argsOrArity)
      ? Type.listToArray(argsOrArity)
      : null;
    const funName = Type.isAtom(fun) ? Type.atomToString(fun) : null;

    const mustBeBinary = (term, error = "") =>
      Type.isBinary(term) ? error : "not_binary";

    const mustBeList = (term, error = "") => {
      if (!Type.isList(term)) {
        return "not_list";
      }

      return Type.isProperList(term) ? error : "not_proper_list";
    };

    const mustBeOptionList = (term) => mustBeList(term, "bad_option");

    // Mirrors OTP's maybe_option_list_error/2: a well-formed options list is
    // blamed only when the argument before it is fine.
    const maybeOptionListError = (term, previousError) =>
      previousError === "" ? mustBeOptionList(term) : mustBeList(term);

    const mustBeBase = (term) => {
      if (!Type.isInteger(term)) {
        return "bad_base";
      }

      const base = Type.integerToBigInt(term);

      return base >= 2n && base <= 36n ? "" : "bad_base";
    };

    // Mirrors OTP's list_to_something/2, which probes the term with
    // length/1.
    const listToSomething = (term, error) =>
      Type.isProperList(term) ? [error] : ["not_list"];

    // Mirrors OTP's is_flat_char_list/1: a proper list of encodable
    // codepoints.
    const isFlatCharList = (term) => {
      if (!Type.isProperList(term)) {
        return false;
      }

      for (const elem of Type.listItems(term)) {
        if (!Type.isInteger(elem)) {
          return false;
        }

        const codepoint = Type.integerToBigInt(elem);

        if (
          codepoint < 0n ||
          codepoint > 0x10ffffn ||
          (codepoint >= 0xd800n && codepoint <= 0xdfffn)
        ) {
          return false;
        }
      }

      return true;
    };

    const mustBeAtom = (term) => (Type.isAtom(term) ? "" : "not_atom");

    const mustBeFun = (term) =>
      Type.isAnonymousFunction(term) ? "" : "not_fun";

    const mustBeMfArgs = (module, fun, args) => [
      mustBeAtom(module),
      mustBeAtom(fun),
      mustBeList(args),
    ];

    const mustBeBoolean = (term) => (Type.isBoolean(term) ? "" : "bad_boolean");

    // OTP refuses only nonode@nohost, the name of a node without distribution. The client's own name
    // means the same here.
    const mustBeLiveNode = (term) =>
      Type.isAtom(term) &&
      ["nonode@nohost", ERTS.nodeTable.CLIENT_NODE].includes(
        Type.atomToString(term),
      )
        ? "not_live_node"
        : mustBeAtom(term);

    // The client's node name with another creation counts as another node. OTP compares only the names.
    const isLocal = (term) =>
      ERTS.nodeTable.isLocal(term.node, term.segments.at(-1));

    // localError is the error for a local PID.
    const mustBeLocalPid = (term, localError = "") => {
      if (!Type.isPid(term)) {
        return "not_pid";
      }

      return isLocal(term) ? localError : "not_local_pid";
    };

    // Mirrors OTP's must_be_local_pid/1,2, which compare only the node names. localError is the error
    // for a PID of the client's node.
    const mustBePidOfOwnNode = (term, localError = "") => {
      if (!Type.isPid(term)) {
        return "not_pid";
      }

      return term.node === ERTS.nodeTable.CLIENT_NODE
        ? localError
        : "not_local_pid";
    };

    const mustBePid = (term) => (Type.isPid(term) ? "" : "not_pid");

    const mustBeLocalPort = (term) => {
      if (Type.isPort(term)) {
        return isLocal(term) ? "" : "not_local_port";
      }

      return Type.isAtom(term) ? "" : "not_port";
    };

    // OTP probes the term with iolist_size/1 - the client uses the
    // non-raising validity check instead.
    const mustBeIodata = (term) =>
      Erlang_Erl_Stdlib_Errors["_is_iodata/1"](term) ? "" : "not_iodata";

    const mustBeInt = (term) => (Type.isInteger(term) ? "" : "not_integer");

    const mustBeNonNegInt = (term) => {
      if (!Type.isInteger(term)) {
        return "not_integer";
      }

      return Type.integerToBigInt(term) >= 0n ? "" : "range";
    };

    const mustBePosInt = (term) => {
      if (!Type.isInteger(term)) {
        return "not_integer";
      }

      return Type.integerToBigInt(term) >= 1n ? "" : "range";
    };

    const isCause = (name) =>
      Type.isAtom(cause) && Type.atomToString(cause) === name;

    // Mirrors OTP's must_be_time/2. A valid time gets an error only when it's the cause.
    const mustBeTime = (term) =>
      mustBeNonNegInt(term) || (isCause("time") ? "beyond_end_time" : "");

    // Mirrors the destination check of OTP's start_timer clause.
    const mustBeTimerDestination = (term) => {
      if (Type.isPid(term)) {
        return term.node === ERTS.nodeTable.CLIENT_NODE ? "" : "not_local_pid";
      }

      return Type.isAtom(term) ? "" : "not a pid or an atom";
    };

    const mustBeUint32 = (term) => {
      if (!Type.isInteger(term)) {
        return "not_integer";
      }

      const value = Type.integerToBigInt(term);

      return value >= 0n && value < 2n ** 32n ? "" : "range";
    };

    // Mirrors the name check of OTP's register clause.
    const mustBeRegistrableName = (term) =>
      Type.isAtom(term) && Type.atomToString(term) === "undefined"
        ? "'undefined' is not a valid name"
        : mustBeAtom(term);

    // Mirrors the process check of OTP's register clause, which compares only the node names.
    const mustBeRegistrableProcess = (term) => {
      const isPid = Type.isPid(term);

      if (!isPid && !Type.isPort(term)) {
        return "not a pid or port";
      }

      if (term.node === ERTS.nodeTable.CLIENT_NODE) {
        return "";
      }

      return isPid ? "not_local_pid" : "not_local_port";
    };

    const mustBeTuple = (term) => (Type.isTuple(term) ? "" : "not_tuple");

    // Mirrors OTP's must_be_time_unit/1, which probes the term with a
    // convert_time_unit call - the client uses the non-raising validity
    // check instead.
    const mustBeTimeUnit = (term) =>
      Erlang["_is_valid_time_unit/1"](term) ? "" : "bad_time_unit";

    const mustBeLocaltime = (term) =>
      Erlang["_parse_datetime/2"](term, 1902) === null ? "bad_localtime" : "";

    const mustBeIsdst = (term) =>
      Type.isAtom(term) &&
      ["true", "false", "undefined"].includes(Type.atomToString(term))
        ? ""
        : "bad_isdst";

    // Mirrors OTP's check_md5_context/1.
    const checkMd5Context = (term) => {
      if (!Type.isBinary(term)) {
        return "not_binary";
      }

      return Bitstring.byteCount(term) ===
        Bitstring.byteCount(Erlang["md5_init/0"]())
        ? ""
        : "invalid MD5 context";
    };

    // Mirrors OTP's element clause, shared by the delete_element,
    // insert_element, and setelement delegations.
    const elementFragments = (index, tuple) => {
      let indexError = "";

      if (!Type.isInteger(index)) {
        indexError = "not_integer";
      } else {
        const indexValue = Type.integerToBigInt(index);

        if (
          indexValue <= 0n ||
          (Type.isTuple(tuple) && indexValue > BigInt(Type.tupleSize(tuple)))
        ) {
          indexError = "range";
        }
      }

      return [indexError, mustBeTuple(tuple)];
    };

    // Mirrors OTP's do_binary_to_atom/3. The unicode validity probe checks
    // whether the binary decodes as UTF-8.
    const doBinaryToAtom = (bin, encoding, defaultError) => {
      const encodingName = Type.isAtom(encoding)
        ? Type.atomToString(encoding)
        : "invalid";

      if (encodingName === "latin1") {
        return [mustBeBinary(bin, defaultError)];
      }

      if (encodingName === "unicode" || encodingName === "utf8") {
        if (!Type.isBinary(bin)) {
          return ["not_binary"];
        }

        return Bitstring.toText(bin) !== false
          ? [defaultError]
          : ["bad_unicode"];
      }

      return [mustBeBinary(bin), "bad_encode_option"];
    };

    switch (funName) {
      case "abs":
      case "float":
      case "round":
      case "trunc":
        return ["not_number"];

      case "adler32":
      case "crc32": {
        if (args?.length === 1) {
          return ["not_iodata"];
        }

        return args?.length === 2
          ? [mustBeUint32(args[0]), mustBeIodata(args[1])]
          : [];
      }

      // A size of 2^32 or more gets no message on the BEAM either.
      case "adler32_combine":
      case "crc32_combine":
        return args?.length === 3
          ? [
              mustBeUint32(args[0]),
              mustBeUint32(args[1]),
              mustBeNonNegInt(args[2]),
            ]
          : [];

      case "alias":
        return args?.length === 1 ? [mustBeOptionList(args[0])] : [];

      case "append_element":
        return ["not_tuple"];

      case "apply": {
        if (args?.length !== 3) {
          return [];
        }

        return [mustBeAtom(args[0]), mustBeAtom(args[1]), mustBeList(args[2])];
      }

      case "atom_to_binary": {
        if (args?.length === 1) {
          return ["not_atom"];
        }

        if (args?.length !== 2) {
          return [];
        }

        const [atom, encoding] = args;

        const encodingName = Type.isAtom(encoding)
          ? Type.atomToString(encoding)
          : null;

        let atomError = "";

        if (!Type.isAtom(atom)) {
          atomError = "not_atom";
        } else if (encodingName === "latin1") {
          atomError = "contains a character not expressible in latin1";
        }

        const isKnownEncoding = ["latin1", "unicode", "utf8"].includes(
          encodingName,
        );

        return [
          atomError,
          isKnownEncoding ? "" : "is an invalid encoding option",
        ];
      }

      case "atom_to_list":
        return ["not_atom"];

      case "binary_to_atom": {
        if (args?.length === 1) {
          return doBinaryToAtom(args[0], Type.atom("utf8"), "");
        }

        if (args?.length !== 2) {
          return [];
        }

        return doBinaryToAtom(args[0], args[1], "");
      }

      case "binary_to_existing_atom": {
        if (args?.length === 1) {
          return doBinaryToAtom(
            args[0],
            Type.atom("utf8"),
            "non_existing_atom",
          );
        }

        if (args?.length !== 2) {
          return [];
        }

        return doBinaryToAtom(args[0], args[1], "non_existing_atom");
      }

      case "binary_to_float": {
        if (args?.length !== 1) {
          return [];
        }

        return [mustBeBinary(args[0], {notEncodable: "a float"})];
      }

      case "binary_to_integer": {
        if (args?.length === 1) {
          return [mustBeBinary(args[0], {notEncodable: "an integer"})];
        }

        if (args?.length !== 2) {
          return [];
        }

        const badBase = mustBeBase(args[1]);

        if (badBase === "") {
          return [mustBeBinary(args[0], {notEncodable: "an integer"})];
        }

        return [mustBeBinary(args[0]), badBase];
      }

      case "binary_part": {
        if (args?.length === 2) {
          const [bin, range] = args;

          if (
            !Type.isTuple(range) ||
            Type.tupleSize(range) !== 2 ||
            !Type.tupleToArray(range).every(Type.isInteger)
          ) {
            return [mustBeBinary(bin), "not a valid {Pos,Length} tuple"];
          }

          const errors = Erlang_Erl_Erts_Errors["_format_erlang_error/3"](
            fun,
            Type.list([bin, ...Type.tupleToArray(range)]),
            cause,
          );

          // OTP's clause matches only three fragments, so it crashes when the position is past the
          // end of the binary, and the error message has no details then.
          if (errors.length !== 3) {
            return [];
          }

          return errors[1] === "" && errors[2] === ""
            ? [errors[0]]
            : [errors[0], "range"];
        }

        if (args?.length !== 3) {
          return [];
        }

        const [bin, pos, len] = args;

        const errors = [
          mustBeBinary(bin),
          mustBeNonNegInt(pos),
          mustBeInt(len),
        ];

        if (errors.some((error) => error !== "")) {
          return errors;
        }

        if (Type.integerToBigInt(pos) > BigInt(Bitstring.byteCount(bin))) {
          return ["", "range"];
        }

        return ["", "", "range"];
      }

      case "binary_to_list": {
        if (args?.length === 1) {
          return ["not_binary"];
        }

        if (args?.length !== 3) {
          return [];
        }

        const [bin, start, stop] = args;

        const errors = [
          mustBeBinary(bin),
          mustBePosInt(start),
          mustBePosInt(stop),
        ];

        if (errors.some((error) => error !== "")) {
          return errors;
        }

        const startValue = Type.integerToBigInt(start);
        const stopValue = Type.integerToBigInt(stop);

        if (startValue > stopValue) {
          return ["", "start position greater than stop position"];
        }

        const size = BigInt(Bitstring.byteCount(bin));

        return [
          "",
          startValue > size ? "range" : "",
          stopValue > size ? "range" : "",
        ];
      }

      case "binary_to_term": {
        if (args?.length === 1) {
          return [mustBeBinary(args[0], "bad_ext_term")];
        }

        if (args?.length !== 2) {
          return [];
        }

        const [bin, options] = args;
        const binError = mustBeBinary(bin);

        if (isCause("badopt")) {
          return [binError, mustBeOptionList(options)];
        }

        if (binError !== "") {
          return [binError];
        }

        const isSafe = Type.listToArray(options).some((option) =>
          Interpreter.isStrictlyEqual(option, Type.atom("safe")),
        );

        return [isSafe ? "bad_or_unsafe_ext_term" : "bad_ext_term"];
      }

      case "bit_size":
      case "bitstring_to_list":
      case "byte_size":
        return args?.length === 1 ? ["not_bitstring"] : [];

      case "bump_reductions":
        return args?.length === 1 ? [mustBeNonNegInt(args[0])] : [];

      case "cancel_timer":
      case "demonitor":
      case "read_timer": {
        if (args?.length === 1) {
          return ["not_ref"];
        }

        if (args?.length !== 2) {
          return [];
        }

        const refError = Type.isReference(args[0]) ? "" : "not_ref";

        return [refError, maybeOptionListError(args[1], refError)];
      }

      case "ceil":
      case "floor":
        return ["not_number"];

      case "convert_time_unit": {
        if (args?.length !== 3) {
          return [];
        }

        return [
          mustBeInt(args[0]),
          mustBeTimeUnit(args[1]),
          mustBeTimeUnit(args[2]),
        ];
      }

      case "decode_packet": {
        if (args?.length !== 3) {
          return [];
        }

        const binaryError = mustBeBinary(args[1]);

        return [
          isCause("badopt") ? "invalid packet type" : "",
          binaryError,
          maybeOptionListError(args[2], binaryError),
        ];
      }

      case "delete_element":
      case "element": {
        if (args?.length !== 2) {
          return [];
        }

        return elementFragments(args[0], args[1]);
      }

      case "display_string": {
        if (args?.length === 1) {
          return ["not_string"];
        }

        if (args?.length !== 2) {
          return [];
        }

        // OTP has a text for each POSIX error here. This is the only one the client gives.
        if (Type.isAtom(cause) && Type.atomToString(cause) === "enxio") {
          return ["no such device or address (enxio)"];
        }

        return Type.isAtom(args[0]) &&
          ["stdin", "stdout", "stderr"].includes(Type.atomToString(args[0]))
          ? ["", "not_string"]
          : ["not_device"];
      }

      case "exit":
      case "exit_signal":
        if (args?.length !== 2 && args?.length !== 3) {
          return [];
        }

        return args.length === 3 && isCause("badopt")
          ? ["", "", mustBeOptionList(args[2])]
          : ["bad_destination"];

      case "fun_info": {
        if (args?.length === 1) {
          return ["not_fun"];
        }

        if (args?.length !== 2) {
          return [];
        }

        return Type.isAnonymousFunction(args[0])
          ? ["", "invalid item"]
          : ["not_fun"];
      }

      case "fun_info_mfa":
      case "fun_to_list":
        return args?.length === 1 ? ["not_fun"] : [];

      case "function_exported":
      case "make_fun": {
        if (args?.length !== 3) {
          return [];
        }

        return [
          mustBeAtom(args[0]),
          mustBeAtom(args[1]),
          mustBeNonNegInt(args[2]),
        ];
      }

      case "garbage_collect": {
        if (args?.length !== 1 && args?.length !== 2) {
          return [];
        }

        const pidError = mustBePidOfOwnNode(args[0]);

        return args.length === 2 && isCause("bad_option")
          ? [pidError, "bad_option"]
          : [pidError];
      }

      case "get_cookie":
        return args?.length === 1 ? [mustBeAtom(args[0])] : [];

      case "group_leader":
        return args?.length === 2
          ? [mustBePid(args[0]), mustBePid(args[1])]
          : [];

      case "hd":
      case "tl":
        return ["not_cons"];

      case "hibernate":
        return args?.length === 3
          ? [mustBeAtom(args[0]), mustBeAtom(args[1]), mustBeList(args[2])]
          : [];

      case "insert_element":
      case "setelement": {
        if (args?.length !== 3) {
          return [];
        }

        return elementFragments(args[0], args[1]);
      }

      case "iolist_size":
      case "iolist_to_binary":
      case "iolist_to_iovec":
        return ["not_iodata"];

      case "float_to_binary":
      case "float_to_list": {
        if (args?.length === 1) {
          return ["not_float"];
        }

        if (args?.length !== 2) {
          return [];
        }

        const floatError = Type.isFloat(args[0]) ? "" : "not_float";

        return [floatError, maybeOptionListError(args[1], floatError)];
      }

      case "integer_to_binary":
      case "integer_to_list": {
        if (args?.length === 1) {
          return ["not_integer"];
        }

        if (args?.length !== 2) {
          return [];
        }

        return [
          Type.isInteger(args[0]) ? "" : "not_integer",
          mustBeBase(args[1]),
        ];
      }

      case "is_function": {
        if (args?.length !== 2) {
          return [];
        }

        return ["", mustBeNonNegInt(args[1])];
      }

      // OTP points at argument 1 even when a bound is the bad argument.
      case "is_integer":
        return args?.length === 3 ? ["not_integer"] : [];

      case "is_map_key":
        return ["", "not_map"];

      case "is_process_alive":
        return args?.length === 1 ? [mustBeLocalPid(args[0])] : [];

      case "is_record":
        if (args?.length === 2) {
          return ["not_atom"];
        }

        if (args?.length === 3) {
          return ["", mustBeAtom(args[1]), mustBeInt(args[2])];
        }

        return [];

      case "link": {
        if (args?.length !== 1 && args?.length !== 2) {
          return [];
        }

        if (args.length === 2 && isCause("badopt")) {
          return ["", mustBeOptionList(args[1])];
        }

        if (Type.isPid(args[0])) {
          return ["dead_process"];
        }

        return Type.isPort(args[0]) ? ["dead_port"] : ["not_pid_or_port"];
      }

      case "list_to_atom": {
        if (args?.length !== 1) {
          return [];
        }

        return [mustBeList(args[0], "not_string")];
      }

      case "list_to_binary":
        return ["not_iolist"];

      case "list_to_bitstring":
        return ["not a bitstring list"];

      case "list_to_existing_atom": {
        if (args?.length !== 1) {
          return [];
        }

        return isFlatCharList(args[0])
          ? ["non_existing_atom"]
          : [mustBeList(args[0], "not_string")];
      }

      case "list_to_float": {
        if (args?.length !== 1) {
          return [];
        }

        return listToSomething(args[0], {notEncodable: "a float"});
      }

      case "list_to_integer": {
        if (args?.length === 1) {
          return listToSomething(args[0], {notEncodable: "an integer"});
        }

        if (args?.length !== 2) {
          return [];
        }

        const badBase = mustBeBase(args[1]);

        if (badBase === "") {
          return [mustBeList(args[0], {notEncodable: "an integer"})];
        }

        return [mustBeList(args[0]), badBase];
      }

      case "list_to_pid": {
        if (args?.length !== 1) {
          return [];
        }

        return listToSomething(args[0], {notEncodable: "a pid"});
      }

      case "list_to_port": {
        if (args?.length !== 1) {
          return [];
        }

        return listToSomething(args[0], {notEncodable: "a port"});
      }

      case "list_to_ref": {
        if (args?.length !== 1) {
          return [];
        }

        return listToSomething(args[0], {notEncodable: "a reference"});
      }

      case "list_to_tuple":
        return ["not_list"];

      case "localtime_to_universaltime": {
        if (args?.length === 1) {
          return [mustBeLocaltime(args[0])];
        }

        if (args?.length !== 2) {
          return [];
        }

        return [mustBeLocaltime(args[0]), mustBeIsdst(args[1])];
      }

      case "make_tuple": {
        if (args?.length === 2) {
          return ["range"];
        }

        if (args?.length !== 3) {
          return [];
        }

        const arityError = mustBeNonNegInt(args[0]);

        return [arityError, "", maybeOptionListError(args[2], arityError)];
      }

      // OTP gives no text for a bad time_offset item. For monitor/2 its formatter has no clause for it.
      case "monitor": {
        if (args?.length !== 2 && args?.length !== 3) {
          return [];
        }

        if (isCause("badtype")) {
          return ["invalid monitor type"];
        }

        const [type, item, options] = args;
        let itemError = "";

        switch (Type.isAtom(type) ? Type.atomToString(type) : null) {
          case "port":
            itemError = mustBeLocalPort(item);
            break;

          case "process":
            itemError = Type.isPid(item) ? "" : "not_pid";
            break;
        }

        return args.length === 3 && isCause("badopt")
          ? ["", itemError, mustBeOptionList(options)]
          : ["", itemError];
      }

      case "monitor_node": {
        if (args?.length !== 2 && args?.length !== 3) {
          return [];
        }

        const [node, flag, opts] = args;
        const errors = [mustBeAtom(node), mustBeBoolean(flag)];

        if (args.length === 2) {
          return errors;
        }

        const isBadOpt = isCause("badopt");

        return [
          ...errors,
          isBadOpt ? mustBeOptionList(opts) : mustBeList(opts),
        ];
      }

      case "monotonic_time":
      case "system_time":
      case "time_offset":
        return ["bad_time_unit"];

      case "node":
        return args?.length === 1 ? ["not_pid"] : [];

      case "nodes": {
        if (args?.length !== 1 && args?.length !== 2) {
          return [];
        }

        const [nodeTypes, opts] = args;

        let nodeTypesError =
          "not a valid node type or list of valid node types";

        if (Type.isAtom(nodeTypes)) {
          nodeTypesError = "not a valid node type";
        } else if (Type.isList(nodeTypes)) {
          nodeTypesError = "not a list of valid node types";
        }

        if (args.length === 1) {
          return [nodeTypesError];
        }

        const isImproper = Type.isImproperList(nodeTypes);

        const typesToCheck = isImproper
          ? Type.list(Type.listToArray(nodeTypes).slice(0, -1))
          : nodeTypes;

        if (Erlang["_select_nodes/1"](typesToCheck) !== null) {
          // OTP's formatter checks the items one by one and crashes on the tail of an improper
          // list, so there's no text for either argument then.
          if (isImproper) {
            return [];
          }

          nodeTypesError = "";
        }

        if (!Type.isMap(opts)) {
          return [nodeTypesError, "not_map"];
        }

        return [
          nodeTypesError,
          Erlang["_is_valid_node_info_opts/1"](opts)
            ? ""
            : "invalid options in map",
        ];
      }

      case "open_port": {
        if (args?.length !== 2) {
          return [];
        }

        const [name, opts] = args;

        if (isCause("badopt")) {
          return [mustBeTuple(name), "bad_option"];
        }

        // OTP's formatter crashes here, so there's no text for either argument then.
        if (!Type.isTuple(name) || !Type.isList(opts)) {
          return [];
        }

        const isTaggedWith = (term, tag) =>
          Type.isTuple(term) &&
          Type.tupleSize(term) > 0 &&
          Type.isAtom(Type.tupleGet(term, 0)) &&
          Type.atomToString(Type.tupleGet(term, 0)) === tag;

        const items = Type.listToArray(opts);
        const isProper = Type.isProperList(opts);

        const hasArgs = (isProper ? items : items.slice(0, -1)).some((opt) =>
          isTaggedWith(opt, "args"),
        );

        // OTP's search for the args option crashes on the tail of an improper list.
        if (!hasArgs && !isProper) {
          return [];
        }

        return hasArgs &&
          Type.tupleSize(name) > 0 &&
          !isTaggedWith(name, "spawn_executable")
          ? ["must be spawn_executable"]
          : ["invalid port name"];
      }

      case "phash":
      case "phash2": {
        if (args?.length !== 2) {
          return [];
        }

        if (!Type.isInteger(args[1])) {
          return ["", "not_integer"];
        }

        // A range over 2^32 gets no message on the BEAM either.
        return args[1] < 1 ? ["", "range"] : [];
      }

      case "pid_to_list":
        return ["not_pid"];

      case "port_call":
        return args?.length === 3
          ? [mustBeLocalPort(args[0]), mustBeUint32(args[1])]
          : [];

      case "port_close":
        return args?.length === 1 ? [mustBeLocalPort(args[0])] : [];

      case "port_command": {
        if (args?.length !== 2 && args?.length !== 3) {
          return [];
        }

        const errors = [mustBeLocalPort(args[0]), mustBeIodata(args[1])];

        return args.length === 3 && isCause("badopt")
          ? [...errors, mustBeOptionList(args[2])]
          : errors;
      }

      case "port_connect":
        return args?.length === 2
          ? [mustBeLocalPort(args[0]), mustBeLocalPid(args[1])]
          : [];

      case "port_control":
        return args?.length === 3
          ? [
              mustBeLocalPort(args[0]),
              mustBeUint32(args[1]),
              mustBeIodata(args[2]),
            ]
          : [];

      case "port_info": {
        if (args?.length === 1) {
          return [mustBeLocalPort(args[0])];
        }

        if (args?.length !== 2) {
          return [];
        }

        return isCause("badtype")
          ? [mustBeLocalPort(args[0])]
          : [mustBeLocalPort(args[0]), "bad_option"];
      }

      case "port_to_list":
        return ["not_port"];

      case "posixtime_to_universaltime": {
        if (args?.length !== 1) {
          return [];
        }

        return ["not_integer"];
      }

      case "processes_next":
        return args?.length === 1 ? ["invalid processes iterator"] : [];

      case "process_flag": {
        if (args?.length === 2) {
          return isCause("badopt")
            ? ["invalid process flag"]
            : ["", "invalid value for this process flag"];
        }

        if (args?.length !== 3) {
          return [];
        }

        const optionError =
          Type.isAtom(args[1]) && Type.atomToString(args[1]) === "save_calls"
            ? ""
            : "invalid process flag";

        if (isCause("badtype")) {
          return [mustBeLocalPid(args[0], "dead_process"), optionError];
        }

        const pidError = mustBeLocalPid(args[0]);

        return pidError === "" && optionError === ""
          ? ["", "", "invalid value for process flag 'save_calls'"]
          : [pidError, optionError];
      }

      case "process_info": {
        if (args?.length !== 1 && args?.length !== 2) {
          return [];
        }

        const pidError = mustBePidOfOwnNode(args[0]);

        return args.length === 2 && pidError === ""
          ? ["", "invalid item or item list"]
          : [pidError];
      }

      case "ref_to_list":
        return ["not_ref"];

      case "register": {
        if (args?.length !== 2) {
          return [];
        }

        if (isCause("registered_name")) {
          return ["", "this process or port already has a name"];
        }

        if (isCause("notalive")) {
          return ["", "dead_process"];
        }

        const errors = [
          mustBeRegistrableName(args[0]),
          mustBeRegistrableProcess(args[1]),
        ];

        return errors.every((error) => error === "")
          ? ["name is in use"]
          : errors;
      }

      case "resume_process":
        return args?.length === 1
          ? [
              mustBePidOfOwnNode(
                args[0],
                "process is not suspended or is not alive",
              ),
            ]
          : [];

      case "send":
      case "send_nosuspend":
        if (args?.length !== 2 && args?.length !== 3) {
          return [];
        }

        return args.length === 3 && isCause("badopt")
          ? ["", "", mustBeOptionList(args[2])]
          : ["bad_destination"];

      case "send_after":
      case "start_timer": {
        if (args?.length !== 3 && args?.length !== 4) {
          return [];
        }

        const errors = [mustBeTime(args[0]), mustBeTimerDestination(args[1])];

        // OTP's list has no entry for the message, so the error of the options, the 4th argument,
        // is reported for the 3rd one.
        if (args.length === 4) {
          errors.push(
            isCause("badopt") ? mustBeOptionList(args[3]) : mustBeList(args[3]),
          );
        }

        return errors;
      }

      case "set_cookie":
        if (args?.length === 1) {
          return [mustBeAtom(args[0])];
        }

        return args?.length === 2
          ? [mustBeLiveNode(args[0]), mustBeAtom(args[1])]
          : [];

      case "size":
        return args?.length === 1 ? ["not tuple or binary"] : [];

      case "spawn":
      case "spawn_link":
      case "spawn_monitor": {
        switch (args?.length) {
          case 1:
            return ["not_fun"];

          case 2:
            return [mustBeAtom(args[0]), mustBeFun(args[1])];

          case 3:
            return mustBeMfArgs(...args);

          case 4:
            return [mustBeAtom(args[0]), ...mustBeMfArgs(...args.slice(1))];

          default:
            return [];
        }
      }

      case "spawn_opt": {
        if (args === null || args.length < 2 || args.length > 5) {
          return [];
        }

        const options = args[args.length - 1];

        const optionsError = isCause("badopt")
          ? mustBeList(options, "invalid spawn option")
          : "";

        switch (args.length) {
          case 2:
            return [mustBeFun(args[0]), optionsError];

          case 3:
            return [mustBeAtom(args[0]), mustBeFun(args[1]), optionsError];

          case 4:
            return [...mustBeMfArgs(...args.slice(0, 3)), optionsError];

          default:
            return [
              mustBeAtom(args[0]),
              ...mustBeMfArgs(...args.slice(1, 4)),
              optionsError,
            ];
        }
      }

      case "spawn_request": {
        const optionError = isCause("badopt") ? "bad_option" : "";

        switch (args?.length) {
          case 1:
            return ["not_fun"];

          case 2:
            // spawn_request(Fun, Options)
            if (Type.isAnonymousFunction(args[0])) {
              return ["", optionError];
            }

            // spawn_request(Node, Fun)
            if (Type.isAnonymousFunction(args[1])) {
              return ["not_atom"];
            }

            return Type.isAtom(args[0])
              ? ["", "not_fun"]
              : ["not a fun or an atom"];

          case 3:
            // spawn_request(Node, Fun, Options)
            if (Type.isAnonymousFunction(args[1])) {
              return [
                mustBeAtom(args[0]),
                "",
                mustBeList(args[2], optionError),
              ];
            }

            // spawn_request(Module, Function, Args)
            return mustBeMfArgs(...args);

          case 4:
            // spawn_request(Node, Module, Function, Args)
            if (Type.isAtom(args[2])) {
              return [mustBeAtom(args[0]), ...mustBeMfArgs(...args.slice(1))];
            }

            // spawn_request(Module, Function, Args, Options)
            return [...mustBeMfArgs(...args.slice(0, 3)), optionError];

          case 5:
            return [
              mustBeAtom(args[0]),
              ...mustBeMfArgs(...args.slice(1, 4)),
              optionError,
            ];

          default:
            return [];
        }
      }

      case "spawn_request_abandon":
        return args?.length === 1 ? ["not_ref"] : [];

      case "split_binary": {
        if (args?.length !== 2) {
          return [];
        }

        const [bin, pos] = args;
        const errors = [mustBeBinary(bin), mustBeNonNegInt(pos)];

        if (errors.some((error) => error !== "")) {
          return errors;
        }

        return Type.integerToBigInt(pos) > BigInt(Bitstring.byteCount(bin))
          ? ["", "range"]
          : [];
      }

      case "suspend_process": {
        if (args?.length !== 1 && args?.length !== 2) {
          return [];
        }

        if (args.length === 2 && isCause("badopt")) {
          return [mustBePidOfOwnNode(args[0]), mustBeOptionList(args[1])];
        }

        return Interpreter.isStrictlyEqual(args[0], Erlang["self/0"]())
          ? ["self_not_allowed"]
          : [mustBePidOfOwnNode(args[0], "dead_process")];
      }

      case "system_flag":
        if (args?.length !== 2) {
          return [];
        }

        return isCause("badopt")
          ? ["invalid system flag"]
          : ["", "invalid value for this system flag"];

      case "system_info":
        return ["invalid system info item"];

      case "system_monitor":
        return args?.length === 1 ? ["invalid system monitor item"] : [];

      case "unique_integer": {
        if (args?.length !== 1) {
          return [];
        }

        return [mustBeList(args[0], "invalid modifier")];
      }

      case "universaltime_to_localtime":
      case "universaltime_to_posixtime": {
        if (args?.length !== 1) {
          return [];
        }

        return ["bad_universaltime"];
      }

      case "unalias":
        return args?.length === 1 ? ["not_ref"] : [];

      case "unlink":
        return args?.length === 1 ? ["not_pid"] : [];

      case "unregister":
        return args?.length === 1 ? ["not_pid"] : [];

      case "whereis":
        return args?.length === 1 ? ["not_atom"] : [];

      case "length":
        return ["not_list"];

      case "map_get": {
        if (args?.length !== 2) {
          return [];
        }

        return Type.isMap(args[1]) ? ["not present in map"] : ["", "not_map"];
      }

      case "match_spec_test": {
        if (args?.length !== 3) {
          return [];
        }

        const type = Type.isAtom(args[2]) ? Type.atomToString(args[2]) : null;

        if (type === "trace") {
          return ["not_list"];
        }

        // OTP notes that this one can't happen.
        if (type === "table") {
          return ["not_tuple"];
        }

        return ["", "", "invalid type for match spec"];
      }

      case "md5":
        return args?.length === 1 ? ["not_iodata"] : [];

      case "md5_final":
        return args?.length === 1 ? [checkMd5Context(args[0])] : [];

      case "md5_update": {
        if (args?.length !== 2) {
          return [];
        }

        return [checkMd5Context(args[0]), mustBeIodata(args[1])];
      }

      case "memory": {
        if (args?.length !== 1) {
          return [];
        }

        if (Type.isProperList(args[0])) {
          return ["bad_option"];
        }

        return Type.isAtom(args[0])
          ? ["invalid memory type option"]
          : ["not an atom or a list of atoms"];
      }

      case "external_size":
      case "term_to_binary":
      case "term_to_iovec": {
        if (args?.length !== 2) {
          return [];
        }

        return ["", mustBeOptionList(args[1])];
      }

      case "tuple_size":
      case "tuple_to_list":
        return ["not_tuple"];

      default:
        return ERTS.argErrors.get(funName)?.(args, cause) ?? [];
    }
  },
  // End _format_erlang_error/3
  // Deps: [:erl_stdlib_errors._is_iodata/1, :erlang._is_valid_node_info_opts/1, :erlang._is_valid_time_unit/1, :erlang._parse_datetime/2, :erlang._select_nodes/1, :erlang.md5_init/0, :erlang.self/0]

  // Mirrors OTP's private format_error_map/3, which the three OTP error
  // modules define identically - the client keeps the one implementation in
  // the ERTS facade and passes this module's expand_error/1 to it.
  // Start _format_error_map/3
  "_format_error_map/3": (fragments, argumentNumber, map) =>
    ERTS.formatErrorMap(
      fragments,
      argumentNumber,
      map,
      Erlang_Erl_Erts_Errors["_expand_error/1"],
    ),
  // End _format_error_map/3
  // Deps: [:erl_erts_errors._expand_error/1]

  // Mirrors OTP's private must_be_int/3. A side without a bound takes an infinity.
  // Start _must_be_int/3
  "_must_be_int/3": (term, min, max) => {
    if (!Type.isInteger(term)) {
      return "not_integer";
    }

    return term >= min && term <= max ? "" : "range";
  },
  // End _must_be_int/3
  // Deps: []

  // Mirrors OTP's private must_be_list/2.
  // Start _must_be_list/2
  "_must_be_list/2": (term, error) => {
    if (!Type.isList(term)) {
      return "not_list";
    }

    return Type.isProperList(term) ? error : "not_proper_list";
  },
  // End _must_be_list/2
  // Deps: []

  // Mirrors OTP's format_bs_fail/2 with its do_format_bs_fail helpers. The
  // frame's error_info pretty printer is applied to the offending value;
  // when absent, the client substitutes Elixir-style inspection for OTP's
  // possibly_truncated default - the client derivation path (Exception's
  // error_info handling) always injects Elixir's &inspect/1 anyway. The
  // cause shapes form a closed set produced by the BEAM's binary
  // construction instructions, so there is no function clause fallback for
  // unknown error tags.
  // Start format_bs_fail/2
  "format_bs_fail/2": (reason, stacktrace) => {
    const frame = ERTS.callStack.unboxTopFrame(stacktrace);

    if (frame === null) {
      Interpreter.raiseFunctionClauseError(
        "erl_erts_errors",
        "format_bs_fail",
        2,
        [reason, stacktrace],
      );
    }

    const errorInfoMap = frame.errorInfo;

    const cause =
      errorInfoMap === null
        ? undefined
        : Type.mapGet(errorInfoMap, Type.atom("cause"));

    if (
      cause === undefined ||
      !Type.isTuple(cause) ||
      Type.tupleSize(cause) !== 4
    ) {
      return Type.map();
    }

    const [segment, type, errorTag, value] = Type.tupleToArray(cause);

    const segmentPosition =
      Type.mapGet(errorInfoMap, Type.atom("override_segment_position")) ??
      segment;

    const prettyPrinter = Type.mapGet(
      errorInfoMap,
      Type.atom("pretty_printer"),
    );

    const prettyPrint = (term) => {
      if (prettyPrinter === undefined) {
        return Interpreter.inspect(term);
      }

      return Bitstring.toText(
        Interpreter.callAnonymousFunction(prettyPrinter, [term]),
      );
    };

    const typeName = Type.atomToString(type);
    const tag = Type.atomToString(errorTag);

    const formatDetail = () => {
      if (Type.isAtom(reason) && Type.atomToString(reason) === "system_limit") {
        if (
          typeName === "binary" &&
          tag === "binary" &&
          Type.isAtom(value) &&
          Type.atomToString(value) === "size"
        ) {
          return "the size of the binary/bitstring is too large (exceeding 2147483647 bits)";
        }

        return `the size ${Interpreter.inspect(value)} is too large`;
      }

      if (typeName === "float" && tag === "invalid") {
        return `expected one of the supported sizes 16, 32, or 64 but got: ${Interpreter.inspect(value)}`;
      }

      if (typeName === "float" && tag === "no_float") {
        return `the value ${prettyPrint(value)} is outside the range expressible as a float`;
      }

      if (typeName === "binary" && tag === "unit") {
        return `the size of the value ${prettyPrint(value)} is not a multiple of the unit for the segment`;
      }

      if (tag === "short") {
        return `the value ${prettyPrint(value)} is shorter than the size of the segment`;
      }

      if (tag === "size") {
        return `expected a non-negative integer as size but got: ${prettyPrint(value)}`;
      }

      const expected =
        {
          binary: "a binary",
          float: "a float or an integer",
          integer: "an integer",
        }[typeName] ?? `a non-negative integer encodable as ${typeName}`;

      return `expected ${expected} but got: ${prettyPrint(value)}`;
    };

    const general = `segment ${Type.integerToBigInt(segmentPosition)} of type '${typeName}': ${formatDetail()}`;

    return Type.map([
      [Type.atom("general"), Type.bitstring(general)],
      [Type.atom("reason"), Type.bitstring("construction of binary failed")],
    ]);
  },
  // End format_bs_fail/2
  // Deps: []

  // Start format_error/2
  "format_error/2": (reason, stacktrace) => {
    const frame = ERTS.callStack.unboxTopFrame(stacktrace);

    if (frame === null) {
      Interpreter.raiseFunctionClauseError(
        "erl_erts_errors",
        "format_error",
        2,
        [reason, stacktrace],
      );
    }

    // Mirrors OTP's cause lookup: the frame's error_info map may carry a
    // cause entry that refines the formatter's diagnosis, defaulting to
    // :none.
    const cause =
      (frame.errorInfo && Type.mapGet(frame.errorInfo, Type.atom("cause"))) ??
      Type.atom("none");

    const moduleName = Type.isAtom(frame.module)
      ? Type.atomToString(frame.module)
      : null;

    let fragments = [];

    // Mirrors the system_limit clause of OTP's format_erlang_error/4: the
    // reason's explanation is clear enough, so the arguments get no detailed
    // fragments.
    const isSystemLimit =
      Type.isAtom(reason) && Type.atomToString(reason) === "system_limit";

    if (!isSystemLimit && moduleName === "erlang") {
      fragments = Erlang_Erl_Erts_Errors["_format_erlang_error/3"](
        frame.function,
        frame.arityOrArgs,
        cause,
      );
    } else if (moduleName === "atomics") {
      fragments = Erlang_Erl_Erts_Errors["_format_atomics_error/4"](
        frame.function,
        frame.arityOrArgs,
        reason,
        cause,
      );
    } else if (moduleName === "counters") {
      fragments = Erlang_Erl_Erts_Errors["_format_counters_error/4"](
        frame.function,
        frame.arityOrArgs,
        reason,
        cause,
      );
    } else if (
      // Mirrors OTP's format_pt_error/2, which ignores the reason. OTP has only
      // the get/1 clause and raises on any other call, which Elixir turns into
      // the plain "argument error" text - the client gets the same text from
      // the empty fragment list.
      moduleName === "persistent_term" &&
      Type.isAtom(frame.function) &&
      Type.atomToString(frame.function) === "get" &&
      Type.isProperList(frame.arityOrArgs) &&
      Type.listLength(frame.arityOrArgs) === 1
    ) {
      fragments = ["no persistent term stored with this key"];
    }

    return Erlang_Erl_Erts_Errors["_format_error_map/3"](
      fragments,
      1,
      Type.map(),
    );
  },
  // End format_error/2
  // Deps: [:erl_erts_errors._format_atomics_error/4, :erl_erts_errors._format_counters_error/4, :erl_erts_errors._format_erlang_error/3, :erl_erts_errors._format_error_map/3]
};

export default Erlang_Erl_Erts_Errors;
