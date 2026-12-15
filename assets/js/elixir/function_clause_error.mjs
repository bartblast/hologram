"use strict";

import Bitstring from "../bitstring.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// Elixir renders the attempted clauses from the ASTs it reads out of BEAM debug
// info. The client has no ASTs - its clause nodes carry the source the compiler
// rendered at build time - so message/1 is ported rather than transpiled, and
// reads those sources in place of Macro.to_string/1 calls.
const Elixir_FunctionClauseError = {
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
