"use strict";

import Bitstring from "../bitstring.mjs";
import Erlang from "./erlang.mjs";
import Erlang_Binary from "../erlang/binary.mjs";
import Erlang_Maps from "../erlang/maps.mjs";
import Erlang_Unicode from "../erlang/unicode.mjs";
import ERTS from "../erts.mjs";
import HologramBoxedError from "../errors/boxed_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Erl_Stdlib_Errors = {
  // Mirrors erl_lint:check_format_string/2 when it's not strict. Returns {types}, the types of the
  // arguments the format string takes ("float", "fun", "int", "string" or "term"), or {error} with
  // the text that says what is wrong with it. The error is null for a control sequence that ends in
  // an integer that is no character, for which OTP raises or gives a text that is no valid chardata,
  // and for such an integer after a "~" with combining characters, for which OTP raises.
  // Start _check_format_string/1
  "_check_format_string/1": (format) => {
    let chars;

    if (Type.isAtom(format)) {
      chars = Array.from(Type.atomToString(format), (char) =>
        char.codePointAt(0),
      );
    } else if (Type.isBinary(format)) {
      // OTP reads the bytes of a binary as characters, also when it's UTF-8 text.
      chars = Array.from(Bitstring.toBytes(format));
    } else {
      chars = Type.listToArray(format).map((char) =>
        Number(Type.integerToBigInt(char)),
      );
    }

    // The character at the index as text, "" for one that is not ASCII and null after the end.
    const at = (index) => {
      if (index >= chars.length) {
        return null;
      }

      return chars[index] >= 0 && chars[index] < 128
        ? String.fromCharCode(chars[index])
        : "";
    };

    const isDigit = (char) => char !== null && char >= "0" && char <= "9";

    // No character below U+0300 combines with the one before it.
    const isJoinedToTilde = (char) =>
      char >= 0x300 &&
      char <= 0x10ffff &&
      Array.from(
        ERTS.graphemeSegmenter.segment(`~${String.fromCodePoint(char)}`),
      ).length === 1;

    const typesByControl = {
      "~": [],
      n: [],
      c: ["int"],
      f: ["float"],
      e: ["float"],
      g: ["float"],
      s: ["string"],
      w: ["term"],
      p: ["term"],
      W: ["term", "int"],
      P: ["term", "int"],
      b: ["int"],
      B: ["int"],
      x: ["int", "string"],
      X: ["int", "string"],
      "+": ["term"],
      "#": ["term"],
      i: ["term"],
    };

    const types = [];
    let index = 0;

    const skipDigits = () => {
      while (isDigit(at(index))) {
        ++index;
      }
    };

    while (index < chars.length) {
      if (at(index++) !== "~") {
        continue;
      }

      // OTP looks for "~" as a whole grapheme cluster, so one with combining characters after it starts
      // no control sequence. It reads one integer past the cluster, and raises if that is no character.
      if (isJoinedToTilde(chars[index])) {
        while (isJoinedToTilde(chars[index])) {
          ++index;
        }

        if (chars[index] < 0 || chars[index] > 0x10ffff) {
          return {error: null};
        }

        continue;
      }

      // The field width. A "-" that nothing follows is left for the control character.
      const widthIndex = at(index) === "-" ? index + 1 : index;

      if (at(widthIndex) === "*") {
        types.push("int");
        index = widthIndex + 1;
      } else if (isDigit(at(widthIndex))) {
        index = widthIndex;
        skipDigits();
      }

      // The precision, then the padding character, which can be any character.
      let hasPrecision = false;

      if (at(index) === ".") {
        hasPrecision = true;
        ++index;

        if (at(index) === "*") {
          types.push("int");
          ++index;
        } else {
          skipDigits();
        }
      }

      if (hasPrecision && at(index) === "." && at(index + 1) !== null) {
        if (at(index + 1) === "*") {
          types.push("int");
        }

        index += 2;
      }

      while (["K", "k", "l", "t"].includes(at(index))) {
        if (at(index) === "K") {
          types.push("fun");
        }

        ++index;
      }

      if (index >= chars.length) {
        return {error: "truncated"};
      }

      const control = at(index);

      if (!Object.hasOwn(typesByControl, control)) {
        const char = chars[index];

        const isCharacter =
          char >= 0 && char <= 0x10ffff && !(char >= 0xd800 && char <= 0xdfff);

        return {
          error: isCharacter
            ? `invalid control ~${String.fromCodePoint(char)}`
            : null,
        };
      }

      types.push(...typesByControl[control]);
      ++index;
    }

    return {types};
  },
  // End _check_format_string/1
  // Deps: []

  // Mirrors OTP's private check_io_arguments/2, which says which of the arguments don't have the types
  // that _check_format_string/1 gives for them. Returns the fragments that follow the device's.
  // Start _check_io_arguments/2
  "_check_io_arguments/2": (types, args) => {
    const isOfType = (term, type) => {
      switch (type) {
        case "float":
          return Type.isFloat(term);

        case "fun":
          return (
            (Type.isAtom(term) &&
              ["ordered", "reversed", "undefined"].includes(
                Type.atomToString(term),
              )) ||
            Erlang_Erl_Stdlib_Errors["_must_be_fun/2"](term, 2) === ""
          );

        case "int":
          return Type.isInteger(term);

        // OTP rejects only a list for which unicode:characters_to_binary/1 raises, not one for which
        // it returns an error tuple.
        case "string":
          return (
            Type.isAtom(term) ||
            Type.isBinary(term) ||
            (Type.isList(term) && Erlang_Unicode["_utf8_need/1"](term))
          );

        default:
          return true;
      }
    };

    const errors = [];
    let index = 0;
    let rest = args;

    while (
      index < types.length &&
      Type.isList(rest) &&
      !Type.isEmptyList(rest)
    ) {
      const type = types[index];
      ++index;

      if (!isOfType(Type.listHead(rest), type)) {
        const expected =
          type === "fun"
            ? "'undefined', 'ordered', 'reversed', or a fun that takes two arguments"
            : `of type ${type === "int" ? "integer" : type}`;

        errors.push(`element ${index} must be ${expected}`);
      }

      rest = Type.listTail(rest);
    }

    // Only an improper list leaves something here, as the caller has compared the lengths.
    if (index < types.length || !Type.isEmptyList(rest)) {
      Interpreter.raiseFunctionClauseError(
        "erl_stdlib_errors",
        "check_io_arguments",
        3,
        [
          Type.list(types.slice(index).map((type) => Type.atom(type))),
          rest,
          Type.integer(index + 1),
        ],
      );
    }

    return errors.length === 0 ? [] : ["", errors.join("\n")];
  },
  // End _check_io_arguments/2
  // Deps: [:erl_stdlib_errors._must_be_fun/2, :unicode._utf8_need/1]

  // Mirrors OTP's private check_io_format/2 and the part of format_io_error_cause/4 that calls it.
  // Takes the arguments or the arity from the frame, the reason the device gave, and whether the
  // arguments start with the device. It ships only in apps that reach a function of :io that takes a
  // format, so its texts are here and not in _expand_error/1, which ships in every app.
  // Start _check_io_format/3
  "_check_io_format/3": (argsOrArity, reason, hasDevice) => {
    const isFormat = (term) =>
      Type.isAtom(term) ||
      Type.isBinary(term) ||
      (Type.isProperList(term) &&
        Type.listToArray(term).every((item) => Type.isInteger(item)));

    const frameArgs = Type.isProperList(argsOrArity)
      ? Type.listToArray(argsOrArity)
      : [];

    const formatArgs = hasDevice ? frameArgs.slice(1) : frameArgs;

    if (formatArgs.length !== 1 && formatArgs.length !== 2) {
      Interpreter.raiseFunctionClauseError(
        "erl_stdlib_errors",
        "check_io_format",
        2,
        [argsOrArity, reason],
      );
    }

    const [format, args = Type.list()] = formatArgs;
    const deviceFragments = hasDevice ? [""] : [];
    const listError = Erlang_Erl_Stdlib_Errors["_must_be_list/1"](args);

    if (!isFormat(format)) {
      const fragments = [
        ...deviceFragments,
        "not a valid format string",
        listError,
      ];

      // With a PID first, the call looks like io:format(Device, "text").
      return Type.isPid(format) && isFormat(args)
        ? [...fragments, {general: "possibly missing argument list"}]
        : fragments;
    }

    if (listError === "not_list") {
      return [...deviceFragments, "", listError];
    }

    const {error, types} =
      Erlang_Erl_Stdlib_Errors["_check_format_string/1"](format);

    // The server has no message to match for this error, and no fragments give the bare "argument
    // error".
    if (error === null) {
      return [];
    }

    if (error !== undefined) {
      return [...deviceFragments, `format string invalid (${error})`];
    }

    // OTP doesn't count the arguments in an improper list.
    if (listError === "" && types.length !== Type.listLength(args)) {
      const fragments = [...deviceFragments, "wrong number of arguments"];

      // With an atom first, the call looks like io:format(user, "text").
      return Type.isAtom(format)
        ? [...fragments, {general: "possibly missing argument list"}]
        : fragments;
    }

    const argumentFragments = Erlang_Erl_Stdlib_Errors["_check_io_arguments/2"](
      types,
      args,
    );

    if (argumentFragments.length > 0) {
      return [...deviceFragments, ...argumentFragments];
    }

    const formatFailed = [...deviceFragments, "failed to format string"];

    if (Type.atomToString(reason) === "format") {
      return formatFailed;
    }

    // Another reason doesn't say whether formatting failed or the device can't print the text, so the
    // format runs once more, like in OTP. The functions of :io that take a format ship
    // io_lib:format/2 already, so it's no dependency here.
    try {
      Interpreter.applySync(
        Type.atom("io_lib"),
        Type.atom("format"),
        Type.list([format, args]),
      );
    } catch (error) {
      // A JavaScript failure is passed on
      if (!(error instanceof HologramBoxedError)) {
        throw error;
      }

      // Hologram's own misuse error doesn't say that formatting failed. The client raises it for a
      // function that waits, which can't wait here, while on the BEAM it can. A misuse error that the
      // function raises itself isn't told apart from that one.
      if (
        !HologramBoxedError.isError(error) ||
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        !Type.isStruct(error.value, "Hologram.MisuseError")
      ) {
        return formatFailed;
      }
    }

    return [
      ...deviceFragments,
      {general: `unknown error: ${ERTS.erlangTermPrinter.printAtom(reason)}`},
    ];
  },
  // End _check_io_format/3
  // Deps: [:erl_stdlib_errors._check_format_string/1, :erl_stdlib_errors._check_io_arguments/2, :erl_stdlib_errors._must_be_list/1]

  // Mirrors OTP's private expand_error/1, returning boxed chardata. Every
  // fragment text is colocated here, except the ones of _check_io_format/3
  // and _check_io_arguments/2, which don't ship in every app. The formatter
  // clauses and must_be_* helpers return tags, and fragments without an entry
  // (e.g. "not present in map") are literal texts that pass through unchanged,
  // like OTP's expand_error(Other) -> Other fallback. So do boxed binaries,
  // which carry the texts built from an argument's bytes.
  // Start _expand_error/1
  "_expand_error/1": (fragment) => {
    if (typeof fragment === "object") {
      if (!("badRegexp" in fragment)) {
        return fragment;
      }

      // Mirrors OTP's expand_error({bad_regexp, {Reason, Column}}) clause.
      const {message, position} = fragment.badRegexp;

      return Type.bitstring(
        `could not parse regular expression\n${message} on character ${position}`,
      );
    }

    const texts = {
      already_owner: "the process is already the owner of the table",
      bad_binary_list: "not a flat list of binaries",
      bad_binary_pattern: "not a valid pattern",
      bad_boolean: "not a boolean value",
      bad_char: "not a valid character",
      bad_char_data: "not valid character data (an iodata term)",
      bad_continuation: "invalid continuation",
      bad_encoding: "not a valid encoding",
      bad_endianness: "must be 'big' or 'little'",
      bad_hex_case: "not 'uppercase' or 'lowercase'",
      bad_info_item: "not a valid info item",
      bad_iterator: "not a valid iterator",
      bad_key: "not a key that exists in the table",
      bad_matchspec: "not a valid match specification",
      bad_options: "invalid options",
      bad_replacement: "not a valid replacement",
      bad_table_name: "invalid table name (must be an atom)",
      bad_update_op: "not a valid update operation",
      bitstring: "is a bitstring (expected a binary)",
      calling_self: "the device is not allowed to be the current process",
      counter_not_integer:
        "the value in the given position, in the object, is not an integer",
      dead_process: "the pid refers to a terminated process",
      device_arguments: "the device does not exist",
      device_terminated: "the device has terminated",
      domain_error: "is outside the domain for this function",
      empty_binary: "a zero-sized binary is not allowed",
      empty_tuple: "is an empty tuple",
      name_already_exists: "table name already exists",
      not_atom: "not an atom",
      not_binary: "not a binary",
      not_compiled_regexp: "not a compiled regular expression",
      not_fun_1: "not a fun that takes one argument",
      not_fun_2: "not a fun that takes two arguments",
      not_fun_3: "not a fun that takes three arguments",
      not_integer: "not an integer",
      not_iodata: "not an iodata term",
      not_list: "not a list",
      not_map: "not a map",
      not_map_iterator_order:
        "not 'undefined', 'ordered', 'reversed', or a fun that takes two arguments",
      not_map_or_iterator: "not a map or an iterator",
      not_number: "not a number",
      not_owner: "the current process is not the owner",
      not_pid: "not a pid",
      not_proper_list: "not a proper list",
      not_regexp: "neither an iodata term nor a compiled regular expression",
      not_tuple: "not a tuple",
      not_tuple_or_list: "not a non-empty tuple or a list of non-empty tuples",
      range: "out of range",
      same_as_keypos: "the position is the same as the key position",
      update_op_range: "the position in the update operation is out of range",
    };

    return Type.bitstring(texts[fragment] ?? fragment);
  },
  // End _expand_error/1
  // Deps: []

  // Mirrors OTP's private format_binary_error/3. The cause is the boxed
  // atom from the frame's error_info map (:none when absent) - only the
  // replace/4 clause consults it. The matches clauses delegate to the match
  // clauses and bin_to_list with a range to the part clauses, like OTP's do.
  // Start _format_binary_error/3
  "_format_binary_error/3": (fun, argsOrArity, cause) => {
    const mustBeBinary = Erlang_Erl_Stdlib_Errors["_must_be_binary/1"];
    const mustBeEndianness = Erlang_Erl_Stdlib_Errors["_must_be_endianness/1"];
    const mustBeHexCase = Erlang_Erl_Stdlib_Errors["_must_be_hex_case/1"];
    const mustBeInteger = Erlang_Erl_Stdlib_Errors["_must_be_integer/1"];
    const mustBeList = Erlang_Erl_Stdlib_Errors["_must_be_list/1"];
    const mustBePattern = Erlang_Erl_Stdlib_Errors["_must_be_pattern/1"];
    const mustBePosition = Erlang_Erl_Stdlib_Errors["_must_be_position/1"];

    const mustBeNonNegInteger =
      Erlang_Erl_Stdlib_Errors["_must_be_non_neg_integer/1"];

    const mustBeReplacement =
      Erlang_Erl_Stdlib_Errors["_must_be_binary_replacement/1"];

    const args = Type.isList(argsOrArity)
      ? Type.listToArray(argsOrArity)
      : null;
    const funName = Type.isAtom(fun) ? Type.atomToString(fun) : null;

    if (funName === "matches") {
      return Erlang_Erl_Stdlib_Errors["_format_binary_error/3"](
        Type.atom("match"),
        argsOrArity,
        cause,
      );
    }

    // Mirrors OTP's clause head [{scope, {Start, Len}}] with integer
    // Start and Len, which turns a syntactically valid scope option into
    // the part-not-inside-binary diagnosis.
    const isSingleScopeOption = (options) => {
      if (!Type.isList(options) || Type.listLength(options) !== 1) {
        return false;
      }

      const option = Type.listHead(options);

      if (
        !Type.isTuple(option) ||
        Type.tupleSize(option) !== 2 ||
        !Type.isAtom(Type.tupleGet(option, 0)) ||
        Type.atomToString(Type.tupleGet(option, 0)) !== "scope"
      ) {
        return false;
      }

      const scope = Type.tupleGet(option, 1);

      return (
        Type.isTuple(scope) &&
        Type.tupleSize(scope) === 2 &&
        Type.isInteger(Type.tupleGet(scope, 0)) &&
        Type.isInteger(Type.tupleGet(scope, 1))
      );
    };

    const isEmptyBinary = (term) => {
      if (!Type.isBinary(term)) {
        return false;
      }

      return Bitstring.isEmpty(term);
    };

    switch (funName) {
      case "at":
        if (args?.length === 2) {
          return [mustBeBinary(args[0]), mustBePosition(args[1])];
        }
        break;

      case "bin_to_list":
        if (args?.length === 1) {
          return [mustBeBinary(args[0])];
        }

        return Erlang_Erl_Stdlib_Errors["_format_binary_error/3"](
          Type.atom("part"),
          argsOrArity,
          cause,
        );

      case "compile_pattern":
        if (args?.length === 1) {
          return ["not a valid pattern"];
        }
        break;

      case "copy":
        if (args?.length === 1) {
          return [mustBeBinary(args[0])];
        }

        if (args?.length === 2) {
          return [mustBeBinary(args[0]), mustBeNonNegInteger(args[1])];
        }
        break;

      case "decode_hex":
        if (args?.length === 1) {
          if (!Type.isBinary(args[0])) {
            return [mustBeBinary(args[0])];
          }

          return Bitstring.byteCount(args[0]) % 2 === 1
            ? ["must contain an even number of bytes"]
            : ["must only contain hex digits 0-9, A-F, and a-f"];
        }
        break;

      case "decode_unsigned":
        if (args?.length === 1) {
          return [mustBeBinary(args[0])];
        }

        if (args?.length === 2) {
          return [mustBeBinary(args[0]), mustBeEndianness(args[1])];
        }
        break;

      case "encode_hex":
        if (args?.length === 1) {
          return [mustBeBinary(args[0])];
        }

        if (args?.length === 2) {
          return [mustBeBinary(args[0]), mustBeHexCase(args[1])];
        }
        break;

      case "encode_unsigned":
        if (args?.length === 1) {
          return [mustBeNonNegInteger(args[0])];
        }

        if (args?.length === 2) {
          return [mustBeNonNegInteger(args[0]), mustBeEndianness(args[1])];
        }
        break;

      case "first":
      case "last":
        if (args?.length === 1) {
          return [
            isEmptyBinary(args[0]) ? "empty_binary" : mustBeBinary(args[0]),
          ];
        }
        break;

      case "join":
        if (args?.length === 2) {
          const separatorError = mustBeBinary(args[1]);

          if (separatorError !== "") {
            return ["", separatorError];
          }

          const listError = mustBeList(args[0]);

          return [listError === "" ? "not a list of binaries" : listError, ""];
        }
        break;

      case "list_to_bin":
        if (args?.length === 1) {
          return ["not_iodata"];
        }
        break;

      case "longest_common_prefix":
      case "longest_common_suffix":
        if (args?.length === 1) {
          return ["bad_binary_list"];
        }
        break;

      case "match":
        if (args?.length === 2) {
          return [mustBeBinary(args[0]), mustBePattern(args[1])];
        }

        if (args?.length === 3) {
          const errors = [mustBeBinary(args[0]), mustBePattern(args[1])];

          if (errors[0] !== "" || errors[1] !== "") {
            return errors;
          }

          return [
            "",
            "",
            isSingleScopeOption(args[2])
              ? "specified part is not wholly inside binary"
              : "bad_options",
          ];
        }
        break;

      case "part":
        if (args?.length === 2) {
          const [subject, posLen] = args;

          if (
            !Type.isTuple(posLen) ||
            Type.tupleSize(posLen) !== 2 ||
            !Type.isInteger(Type.tupleGet(posLen, 0)) ||
            !Type.isInteger(Type.tupleGet(posLen, 1))
          ) {
            return [mustBeBinary(subject), "not a valid {Pos,Length} tuple"];
          }

          const errors = Erlang_Erl_Stdlib_Errors["_format_binary_error/3"](
            fun,
            Type.list([subject, ...Type.tupleToArray(posLen)]),
            cause,
          );

          // A position past the end makes OTP's part/3 clause return two
          // fragments, which its part/2 clause doesn't match, so OTP's
          // formatter crashes with a case clause error. Elixir rescues
          // that into the bare "argument error", which no fragments give.
          if (errors.length === 2) {
            return [];
          }

          return errors[1] === "" && errors[2] === ""
            ? [errors[0]]
            : [errors[0], "range"];
        }

        if (args?.length === 3) {
          const [subject, pos, len] = args;

          const errors = [
            mustBeBinary(subject),
            mustBePosition(pos),
            mustBeInteger(len),
          ];

          if (errors.some((error) => error !== "")) {
            return errors;
          }

          return Type.integerToBigInt(pos) >
            BigInt(Bitstring.byteCount(subject))
            ? ["", "range"]
            : ["", "", "range"];
        }
        break;

      case "referenced_byte_size":
        if (args?.length === 1) {
          return [mustBeBinary(args[0])];
        }
        break;

      case "replace":
        if (args?.length === 3) {
          return [
            mustBeBinary(args[0]),
            mustBePattern(args[1]),
            mustBeReplacement(args[2]),
          ];
        }

        if (args?.length === 4) {
          const errors = [
            mustBeBinary(args[0]),
            mustBePattern(args[1]),
            mustBeReplacement(args[2]),
          ];

          if (Type.isAtom(cause) && Type.atomToString(cause) === "badopt") {
            return [...errors, "bad_options"];
          }

          // Options are syntactically correct, but not semantically
          // (e.g. referencing outside the subject).
          if (errors.every((error) => error === "")) {
            return ["", "", "", "bad_options"];
          }

          return errors;
        }
        break;

      case "split":
        if (args?.length === 2) {
          return [mustBeBinary(args[0]), mustBePattern(args[1])];
        }

        if (args?.length === 3) {
          const errors = [mustBeBinary(args[0]), mustBePattern(args[1])];

          if (errors[0] !== "" || errors[1] !== "") {
            return errors;
          }

          return ["", "", "bad_options"];
        }
        break;

      case "unhex":
        if (args?.length === 1) {
          // OTP's formatter crashes while it builds the text from a term that
          // isn't a binary. Elixir rescues that into the bare "argument
          // error", which no fragments give.
          if (!Type.isBinary(args[0])) {
            return [];
          }

          return [
            Bitstring.concat([args[0], Type.bitstring(" is not a valid hex")]),
          ];
        }
        break;
    }

    Interpreter.raiseFunctionClauseError(
      "erl_stdlib_errors",
      "format_binary_error",
      3,
      [fun, argsOrArity, cause],
    );
  },
  // End _format_binary_error/3
  // Deps: [:erl_stdlib_errors._must_be_binary/1, :erl_stdlib_errors._must_be_binary_replacement/1, :erl_stdlib_errors._must_be_endianness/1, :erl_stdlib_errors._must_be_hex_case/1, :erl_stdlib_errors._must_be_integer/1, :erl_stdlib_errors._must_be_list/1, :erl_stdlib_errors._must_be_non_neg_integer/1, :erl_stdlib_errors._must_be_pattern/1, :erl_stdlib_errors._must_be_position/1]

  // Mirrors OTP's private format_error_map/3, which the three OTP error
  // modules define identically - the client keeps the one implementation in
  // the ERTS facade and passes this module's expand_error/1 to it. Composite
  // fragments other than {general: text} (e.g. the badRegexp one) consume an
  // argument position like plain tags do.
  // Start _format_error_map/3
  "_format_error_map/3": (fragments, argumentNumber, map) =>
    ERTS.formatErrorMap(
      fragments,
      argumentNumber,
      map,
      Erlang_Erl_Stdlib_Errors["_expand_error/1"],
    ),
  // End _format_error_map/3
  // Deps: [:erl_stdlib_errors._expand_error/1]

  // Mirrors OTP's private format_ets_error/3 and its format_cause/2,
  // format_default_tuple/2, format_non_negative_integer/1, format_object/2,
  // format_objects/2, format_tuple/1, format_update_op/1, is_element_spec_top/1
  // and is_update_op_top/1 helpers.
  // The cause is the boxed atom from the frame's error_info map (:none when
  // absent). A function without a clause of its own here is formatted by its
  // cause alone, like in OTP's catch-all clause. The clauses for functions
  // with no client port are omitted, so those functions get there too.
  // Start _format_ets_error/3
  "_format_ets_error/3": (fun, argsOrArity, cause) => {
    const mustBeList = Erlang_Erl_Stdlib_Errors["_must_be_list/1"];

    const args = Type.isList(argsOrArity)
      ? Type.listToArray(argsOrArity)
      : null;
    const causeName = Type.isAtom(cause) ? Type.atomToString(cause) : null;
    const funName = Type.isAtom(fun) ? Type.atomToString(fun) : null;

    const formatCause = () => {
      switch (causeName) {
        case "access":
          return "the table identifier refers to an ETS table with insufficient access rights";

        case "id":
          return "the table identifier does not refer to an existing ETS table";

        case "table_type":
          return "the table identifier refers to an ETS table of a type not supported by this operation";

        case "type":
          return args?.length > 0 && Type.isReference(args[0])
            ? "not a valid table identifier"
            : "not an atom or a table identifier";

        // These causes are about arguments other than the table.
        case "badkey":
        case "default":
        case "keypos":
        case "none":
        case "not_owner":
        case "owner":
        case "position":
          return "";

        default:
          Interpreter.raiseCaseClauseError(cause);
      }
    };

    const isNonEmptyTuple = (term) =>
      Type.isTuple(term) && Type.tupleSize(term) > 0;

    // Mirrors OTP's format_tuple/1, but returns the only element of its list.
    const formatTuple = (term) => {
      if (isNonEmptyTuple(term)) {
        return "";
      }

      return Type.isTuple(term) ? "empty_tuple" : "not_tuple";
    };

    // Mirrors OTP's format_default_tuple/2, but returns the only element of its list.
    const formatDefaultTuple = (term) =>
      causeName === "default" && Type.isTuple(term)
        ? "default tuple too small"
        : formatTuple(term);

    // Mirrors OTP's format_objects/2 after its clause head.
    const formatObjects = (objects) => {
      if (Type.isList(objects)) {
        return Type.isProperList(objects) &&
          Type.listToArray(objects).every(isNonEmptyTuple)
          ? ""
          : "not_tuple_or_list";
      }

      return formatTuple(objects);
    };

    // Mirrors OTP's format_non_negative_integer/1, which takes no 0 despite its name.
    const formatPositiveInteger = (term) => {
      if (!Type.isInteger(term)) {
        return "not_integer";
      }

      return Type.integerToBigInt(term) < 1n ? "range" : "";
    };

    // Mirrors OTP's is_match_spec/1, but gives null for a spec past the system limit, for which OTP
    // raises.
    const isMatchSpec = (term) => {
      if (Type.isReference(term)) {
        return ERTS.matchSpecRegistry.get(term) !== null;
      }

      // The compiler ships only with the functions that take a match spec, so it's no dependency
      // here, which would put it in every app. A page that can raise an error about a spec has it.
      // Looked up for each error, since a page's bundle can bring the module later. A missing
      // function reads as one that raises, hence the check for an own property.
      const etsModule = globalThis.Erlang_Ets ?? {};

      if (!Object.hasOwn(etsModule, "_ms_compile/1")) {
        return true;
      }

      const {errors, reason} = etsModule["_ms_compile/1"](term);

      if (reason === "system_limit") {
        return null;
      }

      return !errors;
    };

    const isElementSpec = (term) =>
      Type.isTuple(term) &&
      Type.tupleSize(term) === 2 &&
      Type.isInteger(Type.tupleGet(term, 0)) &&
      Type.tupleGet(term, 0) > 0;

    // Mirrors lists:all/2, which OTP checks a list of element specs or update operations with. It
    // raises for an improper list when all of the items before the tail pass. The error has no args,
    // because one of them is OTP's own fun, which has no term here.
    const isEvery = (list, predicate) => {
      const items = Type.listToArray(list);

      if (Type.isProperList(list)) {
        return items.every(predicate);
      }

      if (items.slice(0, -1).every(predicate)) {
        Interpreter.raiseFunctionClauseError("lists", "all_1", 2);
      }

      return false;
    };

    const isUpdateOp = (term) => {
      if (!Type.isTuple(term)) {
        return Type.isInteger(term);
      }

      const size = Type.tupleSize(term);

      return (
        (size === 2 || size === 4) &&
        Type.tupleToArray(term).every((element) => Type.isInteger(element))
      );
    };

    // Mirrors OTP's format_update_op/1.
    const formatUpdateOp = (term) => {
      const isValid = Type.isList(term)
        ? isEvery(term, isUpdateOp)
        : isUpdateOp(term);

      return isValid ? "" : "bad_update_op";
    };

    // Raises unless the args match [_, Term | _], the clause head of OTP's format_object/2 and
    // format_objects/2.
    const requireSecondArg = (helperName) => {
      // The last of the args of an improper list is its tail.
      const minLength = Type.isProperList(argsOrArity) ? 2 : 3;

      if (args === null || args.length < minLength) {
        Interpreter.raiseFunctionClauseError(
          "erl_stdlib_errors",
          helperName,
          2,
          [argsOrArity, cause],
        );
      }
    };

    if (funName === "delete_object") {
      requireSecondArg("format_object");

      return [formatCause(), formatTuple(args[1])];
    }

    if (
      funName === "give_away" &&
      args?.length === 3 &&
      Type.isProperList(argsOrArity)
    ) {
      const tableError = formatCause();

      if (causeName === "owner") {
        return [tableError, "already_owner"];
      }

      if (causeName === "not_owner") {
        return [tableError, "not_owner"];
      }

      if (!Type.isPid(args[1])) {
        return [tableError, "not_pid"];
      }

      return [tableError, tableError === "" ? "dead_process" : ""];
    }

    if (funName === "info") {
      const tableError = formatCause();

      return tableError === "" ? ["", "bad_info_item"] : [tableError];
    }

    if (funName === "insert" || funName === "insert_new") {
      requireSecondArg("format_objects");

      return [formatCause(), formatObjects(args[1])];
    }

    if (["internal_select_delete", "select_replace"].includes(funName)) {
      const tableError = formatCause();

      return tableError === "" ? ["", "bad_matchspec"] : [tableError];
    }

    // With 4 args the last one is the default, which OTP leaves out.
    if (
      funName === "lookup_element" &&
      (args?.length === 3 || args?.length === 4) &&
      Type.isProperList(argsOrArity)
    ) {
      const tableError = formatCause();
      const positionError = formatPositiveInteger(args[2]);

      if (causeName === "badkey") {
        return [tableError, "bad_key", positionError];
      }

      return tableError === "" && positionError === ""
        ? ["", "", "position is greater than the size of the object"]
        : [tableError, "", positionError];
    }

    if (
      ["match", "match_object", "select", "select_reverse"].includes(funName) &&
      args?.length === 1 &&
      Type.isProperList(argsOrArity)
    ) {
      return ["bad_continuation"];
    }

    if (
      ["match", "match_object"].includes(funName) &&
      args?.length === 3 &&
      Type.isProperList(argsOrArity)
    ) {
      return [formatCause(), "", formatPositiveInteger(args[2])];
    }

    if (
      funName === "match_spec_compile" &&
      args?.length === 1 &&
      Type.isProperList(argsOrArity)
    ) {
      return ["bad_matchspec"];
    }

    if (
      funName === "new" &&
      args?.length === 2 &&
      Type.isProperList(argsOrArity)
    ) {
      const nameError = Type.isAtom(args[0]) ? "" : "not_atom";
      const optsError = mustBeList(args[1]);

      if (nameError !== "" || optsError !== "") {
        return [nameError, optsError];
      }

      return causeName === "already_exists"
        ? ["name_already_exists", ""]
        : ["", "bad_options"];
    }

    if (["next", "next_lookup", "prev", "prev_lookup"].includes(funName)) {
      const tableError = formatCause();

      return tableError === "" ? ["", "bad_key"] : [tableError];
    }

    if (
      funName === "rename" &&
      args?.length === 2 &&
      Type.isProperList(argsOrArity)
    ) {
      const tableError = formatCause();
      const nameError = Type.isAtom(args[1]) ? "" : "bad_table_name";

      return tableError === "" && nameError === ""
        ? ["", "name_already_exists"]
        : [tableError, nameError];
    }

    if (funName === "safe_fixtable") {
      const tableError = formatCause();

      return tableError === "" ? ["", "bad_boolean"] : [tableError];
    }

    if (
      ["select", "select_count", "select_reverse"].includes(funName) &&
      args?.length === 2 &&
      Type.isProperList(argsOrArity)
    ) {
      const tableError = formatCause();

      return tableError === "" ? ["", "bad_matchspec"] : [tableError];
    }

    if (
      ["select", "select_reverse"].includes(funName) &&
      args?.length === 3 &&
      Type.isProperList(argsOrArity)
    ) {
      const tableError = formatCause();
      const limitError = formatPositiveInteger(args[2]);
      const isValidSpec = isMatchSpec(args[1]);

      // OTP's formatter crashes here. Elixir rescues that into the bare "argument error", which no
      // fragments give.
      if (isValidSpec === null) {
        return [];
      }

      return [tableError, isValidSpec ? "" : "bad_matchspec", limitError];
    }

    if (funName === "setopts") {
      const tableError = formatCause();

      return tableError === "" ? ["", "bad_options"] : [tableError];
    }

    if (funName === "slot") {
      const tableError = formatCause();

      return tableError === "" ? ["", "range"] : [tableError];
    }

    if (
      funName === "update_counter" &&
      (args?.length === 3 || args?.length === 4) &&
      Type.isProperList(argsOrArity)
    ) {
      const tableError = formatCause();

      // With 4 args OTP looks at the other ones only when the table is fine.
      if (args.length === 4 && tableError !== "") {
        return [tableError];
      }

      // OTP leaves the default out when the position is out of range.
      if (causeName === "position") {
        return [tableError, "", "update_op_range"];
      }

      const defaultErrors =
        args.length === 4 ? [formatDefaultTuple(args[3])] : [];

      if (causeName === "keypos") {
        return [tableError, "", "same_as_keypos", ...defaultErrors];
      }

      const updateOpError = formatUpdateOp(args[2]);

      if (causeName === "badkey") {
        return [tableError, "bad_key", updateOpError, ...defaultErrors];
      }

      const hasOtherError = [tableError, updateOpError, ...defaultErrors].some(
        (error) => error !== "",
      );

      // The counter is to blame when nothing else is. With 3 args OTP also wants no cause for that.
      return !hasOtherError && (args.length === 4 || causeName === "none")
        ? ["", "", "counter_not_integer"]
        : [tableError, "", updateOpError, ...defaultErrors];
    }

    if (
      funName === "update_element" &&
      (args?.length === 3 || args?.length === 4) &&
      Type.isProperList(argsOrArity)
    ) {
      const tableError = formatCause();

      if (causeName === "keypos") {
        return [tableError, "", "same_as_keypos"];
      }

      if (causeName === "position") {
        return [tableError, "", "update_op_range"];
      }

      const isValidSpec = Type.isList(args[2])
        ? isEvery(args[2], isElementSpec)
        : isElementSpec(args[2]);

      const defaultError = args.length === 4 ? formatDefaultTuple(args[3]) : "";

      if (defaultError !== "") {
        return [tableError, "", "", defaultError];
      }

      if (!isValidSpec) {
        return [tableError, "", "is not a valid element specification"];
      }

      // With 3 args OTP blames the position only when the table is fine.
      return tableError === "" || args.length === 4
        ? [tableError, "", "range"]
        : [tableError, ""];
    }

    if (funName === "whereis") {
      return ["bad_table_name"];
    }

    return [formatCause()];
  },
  // End _format_ets_error/3
  // Deps: [:erl_stdlib_errors._must_be_list/1]

  // Mirrors OTP's private format_io_error/3 and its format_io_error/4, format_io_error_cause/4 and
  // maybe_posix_message/2 helpers. The cause is {io, Reason} when the io module found the error
  // itself, and {device, Reason} when it's the device's reply.
  //
  // The text of a POSIX error comes from OTP's erl_posix_msg. A build with pausable execution has it
  // for this function (see Hologram.Compiler.CallGraph.add_non_discoverable_edges/1), since only a
  // device process the app wrote answers with such an error. In other builds only a page whose code
  // reaches it has it, like one that can raise a file error, through file:format_error/1. It's no dep
  // of this function, because every app's error bundle has this function.
  // Start _format_io_error/3
  "_format_io_error/3": (fun, argsOrArity, cause) => {
    const args = Type.isProperList(argsOrArity)
      ? Type.listToArray(argsOrArity)
      : null;
    const funName = Type.isAtom(fun) ? Type.atomToString(fun) : null;

    const [origin, reason] =
      Type.isTuple(cause) && Type.tupleSize(cause) === 2
        ? Type.tupleToArray(cause)
        : [null, null];

    const originName =
      origin !== null && Type.isAtom(origin) ? Type.atomToString(origin) : null;
    const reasonName =
      reason !== null && Type.isAtom(reason) ? Type.atomToString(reason) : null;

    // The numbers of arguments with which the function takes the device first.
    const aritiesWithDevice = {
      format: [3],
      fwrite: [3],
      nl: [1],
      put_chars: [2, 3],
      write: [2],
    };

    const hasDevice =
      Object.hasOwn(aritiesWithDevice, funName) &&
      aritiesWithDevice[funName].includes(args?.length);

    const raiseFunctionClause = () => {
      Interpreter.raiseFunctionClauseError(
        "erl_stdlib_errors",
        "format_io_error",
        4,
        [
          funName === "fwrite" ? Type.atom("format") : fun,
          argsOrArity,
          cause,
          Type.boolean(hasDevice),
        ],
      );
    };

    if (originName === "io") {
      const fragments = {
        arguments: "device_arguments",
        calling_self: "calling_self",
        terminated: "device_terminated",
      };

      if (!Object.hasOwn(fragments, reasonName)) {
        raiseFunctionClause();
      }

      const fragment = fragments[reasonName];

      return hasDevice ? [fragment] : [{general: fragment}];
    }

    if (originName !== "device") {
      raiseFunctionClause();
    }

    if (
      Type.isTuple(reason) &&
      Type.tupleSize(reason) === 3 &&
      Interpreter.isStrictlyEqual(
        Type.tupleGet(reason, 0),
        Type.atom("no_translation"),
      )
    ) {
      const [from, to] = Type.tupleToArray(reason).slice(1);

      let fragment = "device failed to transcode string from ";
      fragment += ERTS.erlangTermPrinter.printAfter(fragment, from);
      fragment += " to ";
      fragment += ERTS.erlangTermPrinter.printAfter(fragment, to);

      return hasDevice ? [fragment] : [{general: fragment}];
    }

    // OTP's formatter crashes when the reason isn't an atom, like the {put_chars, unicode, Chars}
    // of the user device, or when the arguments are missing. Elixir rescues that into the bare
    // "argument error", which no fragments give.
    if (reasonName === null) {
      return [];
    }

    // The fragments with the text of the reason's POSIX error, or null when it's no such error. The
    // text is chardata of the same shape as OTP's.
    const maybePosixFragments = () => {
      // Looked up for each error, since a page's bundle can bring the module later. A missing
      // function reads as one that raises, hence the check for an own property.
      const posixModule = globalThis.Erlang_Erl_Posix_Msg ?? {};

      if (!Object.hasOwn(posixModule, "message/1")) {
        return null;
      }

      const message = posixModule["message/1"](reason);

      const text = Type.listToArray(message)
        .map((char) => String.fromCodePoint(Number(Type.integerToBigInt(char))))
        .join("");

      if (text.startsWith("unknown POSIX error")) {
        return null;
      }

      const fragment = Type.list([
        message,
        Type.integer(32),
        Type.integer(40),
        Type.charlist(reasonName),
        Type.integer(41),
      ]);

      return hasDevice ? [fragment] : [{general: fragment}];
    };

    const unknownErrorFragment = () => ({
      general: `unknown error: ${ERTS.erlangTermPrinter.printAtom(reason)}`,
    });

    switch (funName) {
      // The checker ships only with the functions of :io that take a format, so it's no dependency
      // here, which would put it in every app. A missing function reads as one that raises, hence
      // the check for an own property.
      case "format":
      case "fwrite": {
        const posixFragments = maybePosixFragments();

        if (posixFragments !== null) {
          return posixFragments;
        }

        return Object.hasOwn(Erlang_Erl_Stdlib_Errors, "_check_io_format/3")
          ? Erlang_Erl_Stdlib_Errors["_check_io_format/3"](
              argsOrArity,
              reason,
              hasDevice,
            )
          : [];
      }

      case "nl":
      case "write":
        return maybePosixFragments() ?? [unknownErrorFragment()];

      case "put_chars": {
        if (!Type.isList(argsOrArity) || Type.isEmptyList(argsOrArity)) {
          return [];
        }

        // With an encoding given, OTP checks it in place of the characters.
        const charsError = Erlang_Erl_Stdlib_Errors["_unicode_char_data/1"](
          hasDevice ? args[1] : Type.listHead(argsOrArity),
        );

        const posixFragments = maybePosixFragments();

        if (posixFragments !== null) {
          return [...posixFragments, charsError];
        }

        const fragment =
          charsError === "" ? unknownErrorFragment() : charsError;

        return hasDevice ? ["", fragment] : [fragment];
      }

      default:
        return [];
    }
  },
  // End _format_io_error/3
  // Deps: [:erl_stdlib_errors._unicode_char_data/1]

  // Mirrors OTP's private format_json_error/4. Like OTP's, it only reads the reason and the cause, a
  // map with the position of the byte.
  // Start _format_json_error/4
  "_format_json_error/4": (_fun, _argsOrArity, reason, cause) => {
    const position = Type.isMap(cause)
      ? Type.mapGet(cause, Type.atom("position"))
      : undefined;

    if (
      !Type.isRecordTuple(reason, "invalid_byte", 2) ||
      position === undefined
    ) {
      return [""];
    }

    const byte = Type.integerToNumber(Type.tupleGet(reason, 1));
    const hex = byte.toString(16).toUpperCase().padStart(2, "0");

    const char =
      byte >= 32 && byte < 127 ? ` '${String.fromCharCode(byte)}'` : "";

    return [
      {
        general: `invalid byte 16#${hex}${char} at byte position ${Type.integerToBigInt(position)}`,
      },
    ];
  },
  // End _format_json_error/4
  // Deps: []

  // Mirrors OTP's private format_lists_error/2. The keymember and keysearch
  // clauses delegate to the keyfind clause, like OTP's do. The increment
  // fragments are literal texts, like OTP's binaries. All other lists
  // functions raise without a lists error_info frame, so - like any unknown
  // function - they fall through to the function clause error, which on the
  // server only unknown functions reach.
  // Start _format_lists_error/2
  "_format_lists_error/2": (fun, argsOrArity) => {
    const raiseFunctionClause = () => {
      Interpreter.raiseFunctionClauseError(
        "erl_stdlib_errors",
        "format_lists_error",
        2,
        [fun, argsOrArity],
      );
    };

    const mustBeInteger = (term) => (Type.isInteger(term) ? "" : "not_integer");
    const mustBeList = Erlang_Erl_Stdlib_Errors["_must_be_list/1"];

    const args = Type.isList(argsOrArity)
      ? Type.listToArray(argsOrArity)
      : null;
    const funName = Type.isAtom(fun) ? Type.atomToString(fun) : null;

    switch (funName) {
      case "keyfind":
      case "keymember":
      case "keysearch": {
        if (args?.length !== 3) {
          raiseFunctionClause();
        }

        const pos = args[1];

        let posError = "";

        if (Type.isInteger(pos)) {
          if (Type.integerToBigInt(pos) < 1n) {
            posError = "range";
          }
        } else {
          posError = "not_integer";
        }

        return ["", posError, mustBeList(args[2])];
      }

      case "member": {
        if (args?.length !== 2) {
          raiseFunctionClause();
        }

        return ["", mustBeList(args[1])];
      }

      case "reverse": {
        if (args?.length !== 2) {
          raiseFunctionClause();
        }

        return [mustBeList(args[0])];
      }

      case "seq": {
        if (args?.length !== 3) {
          raiseFunctionClause();
        }

        const [first, last, inc] = args;

        const intErrors = [
          mustBeInteger(first),
          mustBeInteger(last),
          mustBeInteger(inc),
        ];

        if (intErrors.some((error) => error !== "")) {
          return intErrors;
        }

        const firstValue = Type.integerToBigInt(first);
        const lastValue = Type.integerToBigInt(last);
        const incValue = Type.integerToBigInt(inc);

        const incError =
          incValue <= 0n && firstValue - incValue <= lastValue
            ? "not a positive increment"
            : "not a negative increment";

        return ["", "", incError];
      }

      default:
        raiseFunctionClause();
    }
  },
  // End _format_lists_error/2
  // Deps: [:erl_stdlib_errors._must_be_list/1]

  // Mirrors OTP's private format_maps_error/2 as a spec table, one entry
  // per OTP clause. An array spec lists per-argument fragments: a validator
  // function is applied to the argument at its position, a constant is emitted as
  // given ("" skips the position). A function spec carries the clause's own
  // conditional logic, or picks the fragments by the number of arguments. The
  // filter, filtermap and foreach clauses delegate to the map clause, like
  // OTP's do.
  // Start _format_maps_error/2
  "_format_maps_error/2": (fun, argsOrArity) => {
    const raiseFunctionClause = () => {
      Interpreter.raiseFunctionClauseError(
        "erl_stdlib_errors",
        "format_maps_error",
        2,
        [fun, argsOrArity],
      );
    };

    const mustBeFun = (arity) => (term) =>
      Erlang_Erl_Stdlib_Errors["_must_be_fun/2"](term, arity);

    const mustBeList = Erlang_Erl_Stdlib_Errors["_must_be_list/1"];
    const mustBeMap = Erlang_Erl_Stdlib_Errors["_must_be_map/1"];
    const mustBeMapOrIter = Erlang_Erl_Stdlib_Errors["_must_be_map_or_iter/1"];

    const mustBeMapIteratorOrder =
      Erlang_Erl_Stdlib_Errors["_must_be_map_iterator_order/1"];

    const delegateToMap = () =>
      Erlang_Erl_Stdlib_Errors["_format_maps_error/2"](
        Type.atom("map"),
        argsOrArity,
      );

    const specs = {
      filter: delegateToMap,
      filtermap: delegateToMap,
      find: ["", "not_map"],
      fold: [mustBeFun(3), "", mustBeMapOrIter],
      foreach: delegateToMap,
      from_keys: [mustBeList, ""],
      from_list: [mustBeList],
      get: (args) => {
        if (args?.length === 2) {
          return Type.isMap(args[1]) ? ["not present in map"] : ["", "not_map"];
        }

        if (args?.length === 3) {
          return ["", "not_map"];
        }

        raiseFunctionClause();
      },
      groups_from_list: (args) => {
        if (args?.length === 2) {
          return [mustBeFun(1)(args[0]), mustBeList(args[1])];
        }

        if (args?.length === 3) {
          return [
            mustBeFun(1)(args[0]),
            mustBeFun(1)(args[1]),
            mustBeList(args[2]),
          ];
        }

        raiseFunctionClause();
      },
      intersect: [mustBeMap, mustBeMap],
      intersect_with: [mustBeFun(3), mustBeMap, mustBeMap],
      is_key: ["", "not_map"],
      iterator: (args) => {
        if (args?.length === 1) {
          return [mustBeMap(args[0])];
        }

        if (args?.length === 2) {
          return [mustBeMap(args[0]), mustBeMapIteratorOrder(args[1])];
        }

        raiseFunctionClause();
      },
      keys: ["not_map"],
      map: [mustBeFun(2), mustBeMapOrIter],
      merge: [mustBeMap, mustBeMap],
      merge_with: [mustBeFun(3), mustBeMap, mustBeMap],
      next: ["bad_iterator"],
      put: ["", "", "not_map"],
      remove: ["", "not_map"],
      size: ["not_map"],
      take: ["", "not_map"],
      to_list: ["not_map_or_iterator"],
      update: (args) =>
        args?.length === 3 && Type.isMap(args[2])
          ? ["not present in map", "", ""]
          : ["", "", "not_map"],
      update_with: (args) => {
        if (args?.length === 3) {
          return ["", mustBeFun(1)(args[1]), mustBeMap(args[2])];
        }

        if (args?.length === 4) {
          return ["", mustBeFun(1)(args[1]), "", mustBeMap(args[3])];
        }

        raiseFunctionClause();
      },
      values: ["not_map"],
      with: [mustBeList, mustBeMap],
      without: [mustBeList, mustBeMap],
    };

    const args = Type.isList(argsOrArity)
      ? Type.listToArray(argsOrArity)
      : null;
    const funName = Type.isAtom(fun) ? Type.atomToString(fun) : null;

    // Own keys only, so a function named like an Object.prototype member
    // (constructor, toString) matches no clause, like in OTP.
    const spec = Object.hasOwn(specs, funName) ? specs[funName] : undefined;

    if (spec === undefined) {
      raiseFunctionClause();
    }

    if (typeof spec === "function") {
      return spec(args);
    }

    // A spec with validators destructures the args like the OTP clause head
    // does - an arity or a wrong-length args list matches no clause.
    const hasValidators = spec.some((entry) => typeof entry === "function");

    if (hasValidators && args?.length !== spec.length) {
      raiseFunctionClause();
    }

    return spec.map((entry, index) =>
      typeof entry === "function" ? entry(args[index]) : entry,
    );
  },
  // End _format_maps_error/2
  // Deps: [:erl_stdlib_errors._must_be_fun/2, :erl_stdlib_errors._must_be_list/1, :erl_stdlib_errors._must_be_map/1, :erl_stdlib_errors._must_be_map_iterator_order/1, :erl_stdlib_errors._must_be_map_or_iter/1]

  // Mirrors OTP's private format_math_error/2 and its maybe_domain_error/1
  // helper. The domain-error set lists the functions whose clauses report a
  // number outside the function's domain; every other math function falls to
  // the catch-all clauses keyed by argument count, so unknown functions never
  // reach a function clause error here. The fmod clause comes before the
  // catch-all clauses, so fmod with any other argument count falls to them.
  // Start _format_math_error/2
  "_format_math_error/2": (fun, argsOrArity) => {
    const mustBeNumber = Erlang_Erl_Stdlib_Errors["_must_be_number/1"];

    const args = Type.isList(argsOrArity)
      ? Type.listToArray(argsOrArity)
      : null;
    const funName = Type.isAtom(fun) ? Type.atomToString(fun) : null;

    const domainErrorFuns = [
      "acos",
      "acosh",
      "asin",
      "atanh",
      "log",
      "log2",
      "log10",
      "sqrt",
    ];

    if (funName === "fmod" && args?.length === 2) {
      const fragments = [mustBeNumber(args[0]), mustBeNumber(args[1])];

      if (fragments[0] !== "" || fragments[1] !== "") {
        return fragments;
      }

      // Erlang's Arg2 == 0 is true for 0, 0.0 and -0.0.
      const isZeroDivisor = Type.isInteger(args[1])
        ? Type.integerToBigInt(args[1]) === 0n
        : Type.floatToNumber(args[1]) === 0;

      return isZeroDivisor ? ["", "domain_error"] : [];
    }

    if (domainErrorFuns.includes(funName)) {
      if (args?.length !== 1) {
        Interpreter.raiseFunctionClauseError(
          "erl_stdlib_errors",
          "maybe_domain_error",
          1,
          [argsOrArity],
        );
      }

      const fragment = mustBeNumber(args[0]);

      return [fragment === "" ? "domain_error" : fragment];
    }

    if (args?.length === 1) {
      return [mustBeNumber(args[0])];
    }

    if (args?.length === 2) {
      return [mustBeNumber(args[0]), mustBeNumber(args[1])];
    }

    Interpreter.raiseFunctionClauseError(
      "erl_stdlib_errors",
      "format_math_error",
      2,
      [fun, argsOrArity],
    );
  },
  // End _format_math_error/2
  // Deps: [:erl_stdlib_errors._must_be_number/1]

  // Mirrors OTP's private format_re_error/3. The cause is the boxed atom
  // from the frame's error_info map (:none when absent) - the compile/2,
  // replace/4, run/3 and split/3 clauses consult it.
  // Start _format_re_error/3
  "_format_re_error/3": (fun, argsOrArity, cause) => {
    const mustBeIodata = Erlang_Erl_Stdlib_Errors["_must_be_iodata/1"];
    const mustBeRegexp = Erlang_Erl_Stdlib_Errors["_must_be_regexp/1"];

    const mustBeReReplacement =
      Erlang_Erl_Stdlib_Errors["_must_be_re_replacement/1"];

    const reCompileError = Erlang_Erl_Stdlib_Errors["_re_compile_error/1"];

    const args = Type.isList(argsOrArity)
      ? Type.listToArray(argsOrArity)
      : null;
    const funName = Type.isAtom(fun) ? Type.atomToString(fun) : null;
    const isBadOpt =
      Type.isAtom(cause) && Type.atomToString(cause) === "badopt";

    switch (funName) {
      case "compile":
        if (args?.length === 1) {
          return ["not_iodata"];
        }

        if (args?.length === 2) {
          const reError = reCompileError(args[0]);

          return isBadOpt ? [reError, "bad_options"] : [reError];
        }
        break;

      case "import":
        if (args?.length === 1) {
          return ["not an exported regular expression"];
        }
        break;

      case "inspect": {
        if (args?.length !== 2) {
          break;
        }

        // Mirrors OTP's re:inspect/2 probing, which treats a raise as a
        // non-compiled regular expression. The registry lookup is used
        // instead of the raising port - this runs inside message
        // derivation, so a raise here would derive its own message and
        // recurse. It doesn't build the pattern, which can raise too.
        const reError =
          ERTS.regexPatternRegistry.peekByTerm(args[0]) === null
            ? "not_compiled_regexp"
            : "";

        if (reError === "" || !Type.isAtom(args[1])) {
          return [reError, "not a valid item"];
        }

        return [reError];
      }

      case "replace":
        if (args?.length === 3 || args?.length === 4) {
          const errors = [
            mustBeIodata(args[0]),
            mustBeRegexp(args[1]),
            mustBeReReplacement(args[2]),
          ];

          return args.length === 4 && isBadOpt
            ? [...errors, "bad_options"]
            : errors;
        }
        break;

      case "run":
      case "split":
        if (args?.length === 2) {
          return [mustBeIodata(args[0]), mustBeRegexp(args[1])];
        }

        if (args?.length === 3) {
          const errors = [mustBeIodata(args[0]), mustBeRegexp(args[1])];

          return isBadOpt ? [...errors, "bad_options"] : errors;
        }
        break;
    }

    Interpreter.raiseFunctionClauseError(
      "erl_stdlib_errors",
      "format_re_error",
      3,
      [fun, argsOrArity, cause],
    );
  },
  // End _format_re_error/3
  // Deps: [:erl_stdlib_errors._must_be_iodata/1, :erl_stdlib_errors._must_be_re_replacement/1, :erl_stdlib_errors._must_be_regexp/1, :erl_stdlib_errors._re_compile_error/1]

  // Mirrors OTP's private format_unicode_error/2. The characters_to_list
  // clause delegates to the characters_to_binary clauses, like OTP's does.
  // Start _format_unicode_error/2
  "_format_unicode_error/2": (fun, argsOrArity) => {
    const unicodeCharData = Erlang_Erl_Stdlib_Errors["_unicode_char_data/1"];
    const unicodeEncoding = Erlang_Erl_Stdlib_Errors["_unicode_encoding/1"];

    const badCharDataFuns = [
      "characters_to_nfc_binary",
      "characters_to_nfc_list",
      "characters_to_nfd_binary",
      "characters_to_nfd_list",
      "characters_to_nfkc_binary",
      "characters_to_nfkc_list",
      "characters_to_nfkd_binary",
      "characters_to_nfkd_list",
    ];

    const badCharFuns = [
      "category",
      "is_id_continue",
      "is_id_start",
      "is_whitespace",
    ];

    const args = Type.isList(argsOrArity)
      ? Type.listToArray(argsOrArity)
      : null;
    const funName = Type.isAtom(fun) ? Type.atomToString(fun) : null;

    if (funName === "characters_to_list") {
      return Erlang_Erl_Stdlib_Errors["_format_unicode_error/2"](
        Type.atom("characters_to_binary"),
        argsOrArity,
      );
    }

    if (funName === "characters_to_binary") {
      if (args?.length === 1) {
        return ["bad_char_data"];
      }

      if (args?.length === 2) {
        return [unicodeCharData(args[0]), unicodeEncoding(args[1])];
      }

      if (args?.length === 3) {
        return [
          unicodeCharData(args[0]),
          unicodeEncoding(args[1]),
          unicodeEncoding(args[2]),
        ];
      }
    }

    if (badCharDataFuns.includes(funName) && args?.length === 1) {
      return ["bad_char_data"];
    }

    if (badCharFuns.includes(funName) && args?.length === 1) {
      return ["bad_char"];
    }

    Interpreter.raiseFunctionClauseError(
      "erl_stdlib_errors",
      "format_unicode_error",
      2,
      [fun, argsOrArity],
    );
  },
  // End _format_unicode_error/2
  // Deps: [:erl_stdlib_errors._unicode_char_data/1, :erl_stdlib_errors._unicode_encoding/1]

  // Mirrors OTP's private is_iodata/1, which probes a list by attempting
  // iolist_size on it and treats a raise as invalid iodata. The non-raising
  // structural check is used instead of a raising probe - this runs inside
  // message derivation, so a raise here would derive its own message.
  // Start _is_iodata/1
  "_is_iodata/1": (term) => {
    if (Type.isBinary(term)) {
      return true;
    }

    if (!Type.isList(term)) {
      return false;
    }

    // What's left of the lists that are still open, the innermost last. The walk
    // doesn't recurse, as an iolist can nest deeper than the JS stack allows.
    const pending = [term];

    while (pending.length > 0) {
      let rest = pending.pop();

      while (Type.isList(rest) && !Type.isEmptyList(rest)) {
        const item = Type.listHead(rest);
        rest = Type.listTail(rest);

        if (Type.isInteger(item)) {
          const byte = Type.integerToBigInt(item);

          if (byte < 0n || byte > 255n) {
            return false;
          }
        } else if (Type.isList(item)) {
          pending.push(rest);
          rest = item;
        } else if (!Type.isBinary(item)) {
          return false;
        }
      }

      // An improper list's tail is never a list, so only a binary is allowed there.
      if (!Type.isList(rest) && !Type.isBinary(rest)) {
        return false;
      }
    }

    return true;
  },
  // End _is_iodata/1
  // Deps: []

  // Mirrors OTP's private must_be_binary/1.
  // Start _must_be_binary/1
  "_must_be_binary/1": (term) => {
    if (Type.isBinary(term)) {
      return "";
    }

    return Type.isBitstring(term) ? "bitstring" : "not_binary";
  },
  // End _must_be_binary/1
  // Deps: []

  // Mirrors OTP's private must_be_binary_replacement/1.
  // Start _must_be_binary_replacement/1
  "_must_be_binary_replacement/1": (term) => {
    if (Type.isBinary(term)) {
      return "";
    }

    return Type.isAnonymousFunction(term) && term.arity === 1
      ? ""
      : "bad_replacement";
  },
  // End _must_be_binary_replacement/1
  // Deps: []

  // Mirrors OTP's private must_be_endianness/1.
  // Start _must_be_endianness/1
  "_must_be_endianness/1": (term) =>
    Type.isAtom(term) && ["big", "little"].includes(Type.atomToString(term))
      ? ""
      : "bad_endianness",
  // End _must_be_endianness/1
  // Deps: []

  // Mirrors OTP's private must_be_fun/2.
  // Start _must_be_fun/2
  "_must_be_fun/2": (term, arity) =>
    Type.isAnonymousFunction(term) && term.arity === arity
      ? ""
      : `not_fun_${arity}`,
  // End _must_be_fun/2
  // Deps: []

  // Mirrors OTP's private must_be_hex_case/1.
  // Start _must_be_hex_case/1
  "_must_be_hex_case/1": (term) =>
    Type.isAtom(term) &&
    ["lowercase", "uppercase"].includes(Type.atomToString(term))
      ? ""
      : "bad_hex_case",
  // End _must_be_hex_case/1
  // Deps: []

  // Mirrors OTP's private must_be_integer/1.
  // Start _must_be_integer/1
  "_must_be_integer/1": (term) => (Type.isInteger(term) ? "" : "not_integer"),
  // End _must_be_integer/1
  // Deps: []

  // Mirrors OTP's private must_be_iodata/1.
  // Start _must_be_iodata/1
  "_must_be_iodata/1": (term) =>
    Erlang_Erl_Stdlib_Errors["_is_iodata/1"](term) ? "" : "not_iodata",
  // End _must_be_iodata/1
  // Deps: [:erl_stdlib_errors._is_iodata/1]

  // Mirrors OTP's private must_be_list/1.
  // Start _must_be_list/1
  "_must_be_list/1": (term) => {
    if (!Type.isList(term)) {
      return "not_list";
    }

    return Type.isProperList(term) ? "" : "not_proper_list";
  },
  // End _must_be_list/1
  // Deps: []

  // Mirrors OTP's private must_be_map/1.
  // Start _must_be_map/1
  "_must_be_map/1": (term) => (Type.isMap(term) ? "" : "not_map"),
  // End _must_be_map/1
  // Deps: []

  // Mirrors OTP's private must_be_map_iterator_order/1, which rejects the
  // reversed order even though maps:iterator/2 accepts it.
  // Start _must_be_map_iterator_order/1
  "_must_be_map_iterator_order/1": (term) => {
    if (Type.isAtom(term)) {
      return ["ordered", "undefined"].includes(Type.atomToString(term))
        ? ""
        : "not_map_iterator_order";
    }

    return Type.isAnonymousFunction(term) && term.arity === 2
      ? ""
      : "not_map_iterator_order";
  },
  // End _must_be_map_iterator_order/1
  // Deps: []

  // Mirrors OTP's private must_be_map_or_iter/1.
  // Start _must_be_map_or_iter/1
  "_must_be_map_or_iter/1": (term) =>
    Type.isMap(term) || Erlang_Maps["_iterator_entries/1"](term).isValid
      ? ""
      : "not_map_or_iterator",
  // End _must_be_map_or_iter/1
  // Deps: [:maps._iterator_entries/1]

  // Mirrors OTP's private must_be_non_neg_integer/1, which resolves to
  // must_be_integer/3 with a range of 0 to infinity.
  // Start _must_be_non_neg_integer/1
  "_must_be_non_neg_integer/1": (term) => {
    if (!Type.isInteger(term)) {
      return "not_integer";
    }

    return Type.integerToBigInt(term) >= 0n ? "" : "range";
  },
  // End _must_be_non_neg_integer/1
  // Deps: []

  // Mirrors OTP's private must_be_number/1.
  // Start _must_be_number/1
  "_must_be_number/1": (term) => (Type.isNumber(term) ? "" : "not_number"),
  // End _must_be_number/1
  // Deps: []

  // Mirrors OTP's private must_be_pattern/1, which probes the term by
  // attempting a binary:match/2 call with it and treats a badarg raise as
  // an invalid pattern. The non-raising validity check is used instead of
  // the raising port - this runs inside message derivation, so a raise here
  // would derive its own message and recurse.
  // Start _must_be_pattern/1
  "_must_be_pattern/1": (term) =>
    Erlang_Binary["_is_valid_pattern/1"](term) ? "" : "bad_binary_pattern",
  // End _must_be_pattern/1
  // Deps: [:binary._is_valid_pattern/1]

  // Mirrors OTP's private must_be_position/1.
  // Start _must_be_position/1
  "_must_be_position/1": (term) => {
    if (!Type.isInteger(term)) {
      return "not_integer";
    }

    return Type.integerToBigInt(term) >= 0n ? "" : "range";
  },
  // End _must_be_position/1
  // Deps: []

  // Mirrors OTP's private must_be_re_replacement/1.
  // Start _must_be_re_replacement/1
  "_must_be_re_replacement/1": (term) => {
    if (Type.isAnonymousFunction(term) && term.arity === 1) {
      return "";
    }

    return Erlang_Erl_Stdlib_Errors["_is_iodata/1"](term)
      ? ""
      : "bad_replacement";
  },
  // End _must_be_re_replacement/1
  // Deps: [:erl_stdlib_errors._is_iodata/1]

  // Mirrors OTP's private must_be_regexp/1, which first probes the term
  // with re:compile/1 and falls back to a re:run/2 probe that accepts
  // compiled regular expressions. The registry lookup covers the compiled
  // case instead of the raising run probe - this runs inside message
  // derivation, so a raise here would derive its own message and recurse.
  // It doesn't build the pattern, which can raise too.
  // Start _must_be_regexp/1
  "_must_be_regexp/1": (term) => {
    if (ERTS.regexPatternRegistry.peekByTerm(term) !== null) {
      return "";
    }

    const reError = Erlang_Erl_Stdlib_Errors["_re_compile_error/1"](term);

    return reError === "not_iodata" ? "not_regexp" : reError;
  },
  // End _must_be_regexp/1
  // Deps: [:erl_stdlib_errors._re_compile_error/1]

  // Mirrors the re:compile/1 probing shared by OTP's format_re_error/3 and
  // must_be_regexp/1: compiles the pattern in default byte mode and returns
  // the empty fragment on success, the badRegexp composite on a parse
  // error, and the not_iodata tag when the pattern is not an iodata term.
  // The non-raising RegexCompiler is used instead of the raising port -
  // this runs inside message derivation, so a raise here would derive its
  // own message and recurse. For the same reason a pattern that can't be
  // compiled because the regex compiler, the engine or the Unicode data isn't
  // loaded gives no fragment.
  // Start _re_compile_error/1
  "_re_compile_error/1": (pattern) => {
    if (!Erlang_Erl_Stdlib_Errors["_is_iodata/1"](pattern)) {
      return "not_iodata";
    }

    if (!ERTS.isRegexCompilerLoaded()) {
      return "";
    }

    const binary = Erlang["iolist_to_binary/1"](pattern);

    const result = ERTS.regexCompiler.compileBinary(binary, {});

    return result.error ? {badRegexp: result.error} : "";
  },
  // End _re_compile_error/1
  // Deps: [:erl_stdlib_errors._is_iodata/1, :erlang.iolist_to_binary/1]

  // Mirrors OTP's private unicode_char_data/1, which probes the term by
  // attempting a characters_to_binary conversion and treats an error or
  // incomplete result (or a raise) as bad chardata. The non-raising
  // conversion core is used instead of the raising port - this runs inside
  // message derivation, so a raise here would derive its own message and
  // recurse.
  // Start _unicode_char_data/1
  "_unicode_char_data/1": (chars) => {
    const isValid =
      Erlang_Unicode["_utf8_need/1"](chars) &&
      Erlang_Unicode["_build_utf8/2"](chars, false).reason === null;

    return isValid ? "" : "bad_char_data";
  },
  // End _unicode_char_data/1
  // Deps: [:unicode._build_utf8/2, :unicode._utf8_need/1]

  // Mirrors OTP's private unicode_encoding/1, which probes the term by
  // attempting a conversion with it as the encoding. The client checks
  // membership in the encoding set that OTP's characters_to_binary/2
  // accepts instead: latin1, unicode, utf8, utf16, utf32, and the
  // {utf16 | utf32, big | little} tuples.
  // Start _unicode_encoding/1
  "_unicode_encoding/1": (encoding) => {
    if (
      Type.isAtom(encoding) &&
      ["latin1", "unicode", "utf8", "utf16", "utf32"].includes(
        Type.atomToString(encoding),
      )
    ) {
      return "";
    }

    if (!Type.isTuple(encoding) || Type.tupleSize(encoding) !== 2) {
      return "bad_encoding";
    }

    const [unit, endianness] = Type.tupleToArray(encoding);

    const isEndiannessTuple =
      Type.isAtom(unit) &&
      ["utf16", "utf32"].includes(Type.atomToString(unit)) &&
      Type.isAtom(endianness) &&
      ["big", "little"].includes(Type.atomToString(endianness));

    return isEndiannessTuple ? "" : "bad_encoding";
  },
  // End _unicode_encoding/1
  // Deps: []

  // Start format_error/2
  "format_error/2": (reason, stacktrace) => {
    const frame = ERTS.callStack.unboxTopFrame(stacktrace);

    if (frame === null) {
      Interpreter.raiseFunctionClauseError(
        "erl_stdlib_errors",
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

    let fragments;

    switch (moduleName) {
      case "binary":
        fragments = Erlang_Erl_Stdlib_Errors["_format_binary_error/3"](
          frame.function,
          frame.arityOrArgs,
          cause,
        );
        break;

      case "ets":
        fragments = Erlang_Erl_Stdlib_Errors["_format_ets_error/3"](
          frame.function,
          frame.arityOrArgs,
          cause,
        );
        break;

      case "io":
        fragments = Erlang_Erl_Stdlib_Errors["_format_io_error/3"](
          frame.function,
          frame.arityOrArgs,
          cause,
        );
        break;

      case "json":
        fragments = Erlang_Erl_Stdlib_Errors["_format_json_error/4"](
          frame.function,
          frame.arityOrArgs,
          reason,
          cause,
        );
        break;

      case "lists":
        fragments = Erlang_Erl_Stdlib_Errors["_format_lists_error/2"](
          frame.function,
          frame.arityOrArgs,
        );
        break;

      case "maps":
        fragments = Erlang_Erl_Stdlib_Errors["_format_maps_error/2"](
          frame.function,
          frame.arityOrArgs,
        );
        break;

      case "math":
        fragments = Erlang_Erl_Stdlib_Errors["_format_math_error/2"](
          frame.function,
          frame.arityOrArgs,
        );
        break;

      case "re":
        fragments = Erlang_Erl_Stdlib_Errors["_format_re_error/3"](
          frame.function,
          frame.arityOrArgs,
          cause,
        );
        break;

      case "unicode":
        fragments = Erlang_Erl_Stdlib_Errors["_format_unicode_error/2"](
          frame.function,
          frame.arityOrArgs,
        );
        break;

      default:
        fragments = [];
    }

    return Erlang_Erl_Stdlib_Errors["_format_error_map/3"](
      fragments,
      1,
      Type.map(),
    );
  },
  // End format_error/2
  // Deps: [:erl_stdlib_errors._format_binary_error/3, :erl_stdlib_errors._format_error_map/3, :erl_stdlib_errors._format_ets_error/3, :erl_stdlib_errors._format_io_error/3, :erl_stdlib_errors._format_json_error/4, :erl_stdlib_errors._format_lists_error/2, :erl_stdlib_errors._format_maps_error/2, :erl_stdlib_errors._format_math_error/2, :erl_stdlib_errors._format_re_error/3, :erl_stdlib_errors._format_unicode_error/2]
};

export default Erlang_Erl_Stdlib_Errors;
