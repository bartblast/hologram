"use strict";

import Bitstring from "../bitstring.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// Elixir renders the attempted clauses from the ASTs it reads out of BEAM debug
// info. The client has no ASTs - its clause nodes carry the source the compiler
// rendered at build time - so message/1 is ported rather than transpiled, and
// reads those sources in place of Macro.to_string/1 calls.
const Elixir_FunctionClauseError = {
  // Exception.blame_mfa/3 reads the clauses from the module's bytecode. The
  // client reads them from the clause heads registered under the raising
  // identity instead (see Interpreter.raiseFunctionClauseError()).
  "blame/2": (struct, stacktrace) => {
    // The one clause matches a map with these keys, whatever their values.
    if (
      !Type.isMap(struct) ||
      ["module", "function", "arity"].some(
        (key) => Type.mapGet(struct, Type.atom(key)) === undefined,
      )
    ) {
      Interpreter.raiseFunctionClauseError("FunctionClauseError", "blame", 2, [
        struct,
        stacktrace,
      ]);
    }

    const unchanged = Type.tuple([struct, stacktrace]);

    if (!Type.isList(stacktrace) || Type.isEmptyList(stacktrace)) {
      return unchanged;
    }

    const topFrame = Type.listHead(stacktrace);

    if (!Type.isTuple(topFrame) || Type.tupleSize(topFrame) !== 4) {
      return unchanged;
    }

    const [frameModule, frameFunction, args, location] =
      Type.tupleToArray(topFrame);

    const module = Type.mapGet(struct, Type.atom("module"));
    const functionTerm = Type.mapGet(struct, Type.atom("function"));
    const arity = Type.mapGet(struct, Type.atom("arity"));

    if (
      !Type.isAtom(module) ||
      !Type.isAtom(functionTerm) ||
      !Interpreter.isStrictlyEqual(frameModule, module) ||
      !Interpreter.isStrictlyEqual(frameFunction, functionTerm) ||
      !Type.isProperList(args) ||
      !Type.isInteger(arity) ||
      BigInt(Type.listLength(args)) !== Type.integerToBigInt(arity)
    ) {
      return unchanged;
    }

    let blamed = Type.mapPut(struct, Type.atom("args"), args);

    const heads = Interpreter.functionClauseHeads(
      Type.atomToString(module).replace(/^Elixir\./, ""),
      Type.atomToString(functionTerm),
      Type.integerToNumber(arity),
    );

    const clauses = heads
      ? Interpreter.blameClauseHeads(heads.clauses, Type.listToArray(args))
      : null;

    if (clauses !== null) {
      const kind = heads.visibility === "private" ? "defp" : "def";

      blamed = Type.mapPut(blamed, Type.atom("clauses"), clauses);
      blamed = Type.mapPut(blamed, Type.atom("kind"), Type.atom(kind));
    }

    // Like the server, the returned trace reports the arity in place of the
    // args, which the struct now carries.
    const blamedStacktrace = Type.cons(
      Type.tuple([module, functionTerm, arity, location]),
      Type.listTail(stacktrace),
    );

    return Type.tuple([blamed, blamedStacktrace]);
  },

  // Deps: [Exception.format_mfa/3]
  "message/1": (struct) => {
    // TODO: drop once no raise site builds an eager message.
    const message = Type.mapGet(struct, Type.atom("message"));

    if (message !== undefined) {
      return message;
    }

    const functionTerm = Type.mapGet(struct, Type.atom("function"));

    if (Type.isNil(functionTerm)) {
      return Type.bitstring("no function clause matches");
    }

    const module = Type.mapGet(struct, Type.atom("module"));
    const arity = Type.mapGet(struct, Type.atom("arity"));

    const mfa = Bitstring.toText(
      Elixir_Exception["format_mfa/3"](module, functionTerm, arity),
    );

    const args = Type.mapGet(struct, Type.atom("args"));

    if (Type.isNil(args)) {
      return Type.bitstring(`no function clause matching in ${mfa}`);
    }

    const functionName = Type.atomToString(functionTerm);
    const kind = Type.mapGet(struct, Type.atom("kind"));
    const clauses = Type.mapGet(struct, Type.atom("clauses"));

    let argsText = `\n\nThe following arguments were given to ${mfa}:\n`;
    let argNumber = 0;

    for (const arg of Type.listItems(args)) {
      argNumber += 1;
      argsText += `\n    # ${argNumber}\n    ${indent(Interpreter.inspect(arg))}\n`;
    }

    const clausesText = renderClauses(clauses, kind, functionName);

    return Type.bitstring(
      `no function clause matching in ${mfa}${argsText}${clausesText}`,
    );
  },
};

// Elixir shows at most this many attempted clauses, counting the rest out.
const CLAUSE_LIMIT = 10;

// Kernel's and/or precedences, which decide where the rendering parenthesizes.
const PRECEDENCES = {and: 130, or: 120};

// Mirrors the padding Elixir applies to each listed argument. Nothing inspect
// renders holds a newline of its own - every one it could show is escaped - so
// this only takes effect if inspect ever breaks a wide term across lines.
function indent(text) {
  return text.replaceAll("\n", "\n    ");
}

function renderClause(clause, kind, functionName) {
  const [params, guards] = Type.tupleToArray(clause);
  const paramsText = Array.from(Type.listItems(params), renderNode).join(", ");

  let guardsText = "";

  for (const guard of Type.listItems(guards)) {
    guardsText += ` when ${renderGuard(guard, 0)}`;
  }

  return `    ${Type.atomToString(kind)} ${functionName}(${paramsText})${guardsText}\n`;
}

function renderClauses(clauses, kind, functionName) {
  if (Type.isNil(clauses)) {
    return "";
  }

  const clauseArray = Type.listToArray(clauses);

  if (clauseArray.length === 0) {
    return "";
  }

  const shownClauses = clauseArray.slice(0, CLAUSE_LIMIT);

  const header = `\nAttempted function clauses (showing ${shownClauses.length} out of ${clauseArray.length}):\n\n`;

  const clausesText = shownClauses
    .map((clause) => renderClause(clause, kind, functionName))
    .join("");

  const hiddenCount = clauseArray.length - CLAUSE_LIMIT;

  const hiddenText =
    hiddenCount > 0
      ? `    ...\n    (${hiddenCount} ${hiddenCount === 1 ? "clause" : "clauses"} not shown)\n`
      : "";

  return `${header}${clausesText}${hiddenText}`;
}

// A guard is a leaf or an operator with its operands side by side. The operands
// all sit at the operator's own precedence, so joining them reads the same as
// rendering them one nested in the other, whatever their number.
function renderGuard(guard, parentPrecedence) {
  if (!Type.isTuple(guard)) {
    return renderNode(guard);
  }

  const [operator, operands] = Type.tupleToArray(guard);
  const operatorText = Type.atomToString(operator);
  const precedence = PRECEDENCES[operatorText];

  const text = Array.from(Type.listItems(operands), (operand) =>
    renderGuard(operand, precedence),
  ).join(` ${operatorText} `);

  return parentPrecedence > precedence ? `(${text})` : text;
}

// The parts that didn't match are wrapped in dashes, the way the server marks
// them.
function renderNode(node) {
  const source = Bitstring.toText(Type.mapGet(node, Type.atom("source")));

  return Type.isTrue(Type.mapGet(node, Type.atom("match?")))
    ? source
    : `-${source}-`;
}

export default Elixir_FunctionClauseError;
