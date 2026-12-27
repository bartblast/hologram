"use strict";

import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// OTP writes the rest of the module in Erlang, so its functions are compiled from bytecode. Only list_to_float/1 is
// written in C.

const Erlang_String = {
  // Start list_to_float/1
  "list_to_float/1": (list) => {
    if (!Type.isList(list)) {
      return Type.tuple([Type.atom("error"), Type.atom("not_a_list")]);
    }

    const noFloat = Type.tuple([Type.atom("error"), Type.atom("no_float")]);

    // Nothing after the float is read, since a caller can parse a long list float by float.
    let cell = list;

    // Reads the next character if it's one of the given ones, and gives an empty string otherwise.
    const readChar = (chars) => {
      const code = Type.isNonemptyList(cell) ? Type.listHead(cell) : null;

      if (!Number.isInteger(code) || code < 0 || code > 127) {
        return "";
      }

      const char = String.fromCharCode(code);

      if (!chars.includes(char)) {
        return "";
      }

      cell = Type.listTail(cell);

      return char;
    };

    const readDigits = () => {
      let digits = "";
      let digit = readChar("0123456789");

      while (digit !== "") {
        digits += digit;
        digit = readChar("0123456789");
      }

      return digits;
    };

    const sign = readChar("+-");
    const integerPart = readDigits();

    if (integerPart === "" || readChar(".,") === "") {
      return noFloat;
    }

    const fraction = readDigits();

    if (fraction === "") {
      return noFloat;
    }

    let text = `${sign}${integerPart}.${fraction}`;
    let rest = cell;

    // An exponent marker without digits after it belongs to the rest.
    if (readChar("eE") !== "") {
      const exponentSign = readChar("+-");
      const exponent = readDigits();

      if (exponent !== "") {
        text += `e${exponentSign}${exponent}`;
        rest = cell;
      }
    }

    const value = Number(text);

    if (!Number.isFinite(value)) {
      return noFloat;
    }

    return Type.tuple([Type.float(value), rest]);
  },
  // End list_to_float/1
  // Deps: []
};

export default Erlang_String;
