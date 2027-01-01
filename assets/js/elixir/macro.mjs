"use strict";

import Inspector from "../inspector.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";
import WaitingCall from "../erts/waiting_call.mjs";

// The operators and special forms the server quotes only as the name of a remote call.
const NOT_CALLABLE_NAMES = new Set("% %{} {} <<>> ... .. . ..// ->".split(" "));

// The operators the server doesn't quote. The ones that are words, like "and", are left out, since
// the tokenizer finds them to be identifiers, which are written the same way.
const OPERATORS = new Set(
  "& ! ^ + - @ <- \\\\ | = || ||| && &&& == != =~ === !== < <= >= > |> <<< >>> <~ ~> <<~ ~>> <~> ++ -- <> +++ --- * / **".split(
    " ",
  ),
);

// The operators the server quotes everywhere but as the name of a remote call.
const QUOTED_OPERATORS = new Set(":: ^^^ ~~~ <|>".split(" "));

const SOURCE_FORMATS = ["key", "literal", "remote_call"];

// Based on: Macro.inner_classify/1. An operator that is never quoted counts as an identifier.
// Deps: [String.Tokenizer.tokenize/1]
const classify = (name) => {
  if (NOT_CALLABLE_NAMES.has(name)) return "not_callable";
  if (QUOTED_OPERATORS.has(name)) return "quoted_operator";
  if (OPERATORS.has(name)) return "identifier";
  if (Inspector.isAliasName(name)) return "alias";

  const result = Elixir_String_Tokenizer["tokenize/1"](Type.charlist(name));

  // An error, or a name with characters left after the identifier
  if (
    !Type.isTupleOfSize(result, 6) ||
    !Type.isEmptyList(Type.tupleGet(result, 2))
  ) {
    return "other";
  }

  const kind = Type.atomToString(Type.tupleGet(result, 0));

  const special = Type.listToArray(Type.tupleGet(result, 5)).map((term) =>
    Type.atomToString(term),
  );

  if (kind !== "identifier" || special.includes("at")) return "not_callable";

  return special.includes("nfkc") ? "other" : "identifier";
};

const isUnquoted = (kind, sourceFormat) => {
  switch (kind) {
    case "identifier":
      return true;

    case "not_callable":
      return sourceFormat !== "remote_call";

    case "quoted_operator":
      return sourceFormat === "remote_call";

    default:
      return false;
  }
};

// Hand-ported, not compiled: with the functions only it needs, the compiled form would add about
// 2.3 KB (Brotli) to every page.
// The scheduler's entry block of this function gives it one more argument, canWait. When it's true, it
// returns a WaitingCall (erts/waiting_call.mjs) in place of the result when it has to call the given
// escape function, which can wait. Without it, it makes a plain call.
const Elixir_Macro = {
  // Deps: [:erlang.iolist_to_binary/1, :lists.keyfind/3, String.Tokenizer.tokenize/1]
  "inspect_atom/3": (format, atom, opts, canWait) => {
    const sourceFormat = Type.isAtom(format) ? Type.atomToString(format) : null;

    if (!SOURCE_FORMATS.includes(sourceFormat) || !Type.isAtom(atom)) {
      Interpreter.raiseFunctionClauseError("Macro", "inspect_atom", 3, [
        format,
        atom,
        opts,
      ]);
    }

    const name = Type.atomToString(atom);
    const isLiteral = sourceFormat === "literal";

    if (isLiteral && (Type.isNil(atom) || Type.isBoolean(atom))) {
      return Type.bitstring(name);
    }

    const kind = classify(name);

    if (isLiteral && kind === "alias") {
      return Type.bitstring(Inspector.inspectAtom(atom));
    }

    const prefix = isLiteral ? ":" : "";
    const suffix = sourceFormat === "key" ? ":" : "";

    if (isUnquoted(kind, sourceFormat)) {
      return Type.bitstring(`${prefix}${name}${suffix}`);
    }

    // Such names have nothing to escape, and the server doesn't call the given function for them.
    if (kind === "alias" || kind === "not_callable") {
      return Type.bitstring(`"${name}"${suffix}`);
    }

    const escape = Interpreter.accessKeywordListElement(
      opts,
      Type.atom("escape"),
      Type.nil(),
    );

    if (Type.isFalsy(escape)) {
      return Type.bitstring(
        `${prefix}"${Inspector.escapeText(name)}"${suffix}`,
      );
    }

    const escapeArgs = [Type.bitstring(name), Type.integer(34)];

    const quote = (escaped) =>
      Erlang["iolist_to_binary/1"](
        Type.list([
          Type.bitstring(`${prefix}"`),
          escaped,
          Type.bitstring(`"${suffix}`),
        ]),
      );

    if (canWait) {
      return new WaitingCall(
        (scheduler) => scheduler.callFun(escape, escapeArgs),
        quote,
      );
    }

    return quote(
      Interpreter.callAnonymousFunctionSync(
        escape,
        escapeArgs,
        "Macro.inspect_atom/3",
      ),
    );
  },
};

export default Elixir_Macro;
