"use strict";

import Bitstring from "../../../bitstring.mjs";
import Interpreter from "../../../interpreter.mjs";
import Model from "../../../model.mjs";
import Type from "../../../type.mjs";
import Utils from "../../../utils.mjs";
import {typeValid} from "../entity.mjs";

// The query stages, hand-written for the client the way the low-level Erlang functions are.
//
// What they build is a PLAIN term - the shape the kernel evaluates and the database is read by -
// rather than the boxed map the transpiled stages would build. A builder is ordinary app code
// piping these together, so nothing between the stages reads the term: it is constructed here,
// handed to the kernel, and never pattern-matched on the way.
//
// Validation is the reason these are ports rather than the transpiled originals. The originals
// ask the entity module for its attributes, and entity modules ship no reflection to the client -
// but the same declarations are baked into the bundle as the model, which these read instead.
// What is checked is what the server checks, in the same words: the Hologram.MisuseError messages
// are mirrored, and the unit tests of both tiers pin the same words.

const EQUALITY_OPERATORS = ["!=", "=="];

// The data form asks for an exact search with an option, and a triple holds it as an operator of
// its own, so every executor switches on one operator.
const EXACT_SEARCH_OPERATORS = {
  contains: "contains_exact",
  starts_with: "starts_with_exact",
};

const MEMBERSHIP_OPERATORS = ["in", "not_in"];
const ORDERABLE_TYPES = [
  "date",
  "datetime",
  "enum",
  "float",
  "integer",
  "string",
  "time",
];
const ORDERING_OPERATORS = ["<", "<=", ">", ">="];
const QUANTIFIERS = ["all", "any", "none"];
const SEARCH_OPERATORS = ["contains", "starts_with"];

// What a value of each type is, as the refusal of a value that doesn't fit it says.
const TYPE_VALUES = {
  boolean: "true or false",
  date: "an ISO Date from -4713-11-24 to 5874897-12-31",
  datetime:
    "an ISO DateTime from -4713-11-24T00:00:00Z to 9999-12-31T23:59:59.999999Z",
  float: "a float, or an integer that fits in 64 bits",
  id: 'an entity id, 22 base62 characters like "02wLIRxqmq3AUo6vl2OW37"',
  integer: "an integer that fits in 64 bits",
  string: "a UTF-8 string with no NUL byte",
  time: "an ISO Time",
  uuid: 'a UUID string in lowercase, like "018f0000-0000-7000-8000-000000000001"',
};

// The type pairs whose attributes compare though their types differ, compared on the wider type -
// Hologram.Query.Stage's @widenings, and the two must agree.
const WIDENINGS = [
  ["float", "integer"],
  ["integer", "float"],
];

// Whether every item of a list passes the check.
function everyItem(list, fn) {
  for (const item of Type.listItems(list)) {
    if (!fn(item)) {
      return false;
    }
  }

  return true;
}

// The first item of a list that passes the check, or undefined.
function findItem(list, fn) {
  for (const item of Type.listItems(list)) {
    if (fn(item)) {
      return item;
    }
  }

  return undefined;
}

// The names an attribute may be ordered or read by - declared and system alike, sorted, the way
// the model bakes them. Reference fields are deliberately absent, as they are on the server: a
// relationship is followed, not ordered by.
function attributeNames(entityType) {
  return Object.keys(Model.entry(entityType).attributes);
}

// The name an attribute operand reads, as a comparison or a search holds it - null for any other
// value.
function attributeOperand(value) {
  if (isAttributeOperand(value)) {
    return Type.tupleGet(value, 1);
  }

  if (
    isConstraintTuple(value) &&
    [
      ...EQUALITY_OPERATORS,
      ...ORDERING_OPERATORS,
      ...SEARCH_OPERATORS,
    ].includes(Type.atomToString(Type.tupleGet(value, 0))) &&
    isAttributeOperand(Type.tupleGet(value, 1))
  ) {
    return Type.tupleGet(Type.tupleGet(value, 1), 1);
  }

  if (
    isSearchWithOptions(value) &&
    isAttributeOperand(Type.tupleGet(value, 1))
  ) {
    return Type.tupleGet(Type.tupleGet(value, 1), 1);
  }

  return null;
}

// Another attribute as a predicate's operand, checked the way the server checks it - an ordering
// comparison needs an orderable attribute, the other one has to be filterable, and the two have to
// compare. Inside a quantifier the two can live on two rows, so each is looked up where it lives.
function attributeTriple(
  name,
  operator,
  other,
  entityType,
  scope,
  hint = null,
) {
  if (ORDERING_OPERATORS.includes(operator)) {
    validateOrderableAttribute(name, entityType, operator);
  }

  if (SEARCH_OPERATORS.includes(operator)) {
    validateSearchableAttribute(name, entityType, operator);
  }

  const otherType = nameTypeOf(scope, other);

  validateOperandName(other, otherType, hint);
  validateComparableAttributes(name, other, operator, entityType, otherType);

  // Two compared attributes share a type, so the operand is orderable or searchable when the name
  // is - unless it is a derived string, which has no stored sort key or search forms.
  if (ORDERING_OPERATORS.includes(operator)) {
    validateOrderableAttribute(other, otherType, operator);
  }

  if (SEARCH_OPERATORS.includes(operator)) {
    validateSearchableAttribute(other, otherType, operator);
  }

  return [nameValue(name), operator, {attribute: nameValue(other)}];
}

// A name matching no attribute definition is a derived field holding a value, typed as declared,
// or else a to-one reference field, which carries an entity id - the fallback both tiers make.
function attributeType(entityType, name) {
  const derived = Model.derivedField(entityType, name);
  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  const derivedType = derived?.kind === "scalar" ? derived.type : null;

  return (
    Model.own(Model.entry(entityType).attributes, name) ?? derivedType ?? "id"
  );
}

function byKey(keyOf) {
  return (left, right) => {
    const [leftKey, rightKey] = [keyOf(left), keyOf(right)];

    return leftKey < rightKey ? -1 : leftKey > rightKey ? 1 : 0;
  };
}

function clauseKey(clause) {
  if ("quantifier" in clause) {
    return [
      clause.quantifier,
      Utils.stringify([clause.source, clause.filter]),
    ].join("\u0000");
  }

  if (Array.isArray(clause)) {
    const [name, operator, operand] = clause;
    const spelledName = typeof name === "string" ? name : JSON.stringify(name);

    return [spelledName, operator, Utils.stringify(operand ?? null)].join(
      "\u0000",
    );
  }

  return ["or", Utils.stringify(clause.or)].join("\u0000");
}

// A counter is an integer attribute that always holds a number: an optional one can be nil, and
// there is nothing to add to nil.
function counterAttributeNames(entityType) {
  const constraints = Model.entry(entityType).constraints;

  return integerNames(entityType).filter(
    (name) => constraints[name]?.optional !== true,
  );
}

// The order a set relationship declares, stored or inverse - none for a name that is no set.
function declaredOrder(entityType, name) {
  const relationships = Model.relationships(entityType);
  const inverses = Model.inverses(entityType);

  if (Object.hasOwn(relationships, name)) {
    return relationships[name].sort ?? [];
  }

  return Object.hasOwn(inverses, name) ? inverses[name].sort : [];
}

// The derived field of the given name holding rows - one or a set - or null for any other name.
function derivedRows(entityType, name) {
  const derived = Model.derivedField(entityType, name);

  return derived && derived.kind !== "scalar" ? derived : null;
}

// What a derived field holds, as a message names it: one row or a set of them.
function derivedRowsSpelled(derived) {
  return derived.kind === "set" ? "a set of rows" : "one row";
}

// The element type of the derived set of the given name, refusing a derived field that holds no
// set with the given reason, null for a name that is no derived field.
function derivedSetTarget(name, entityType, reason) {
  const derived = Model.derivedField(entityType, Type.atomToString(name));

  if (!derived) {
    return null;
  }

  if (derived.kind === "set") {
    return derived.entity;
  }

  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  const declaredType = derived.type;

  const held =
    derived.kind === "one"
      ? derivedRowsSpelled(derived)
      : `a :${declaredType} value`;

  Interpreter.raiseMisuseError(
    `${Interpreter.inspect(name)} is a derived field holding ${held} in ${entityType} - ${reason}`,
  );
}

// The derived fields holding a value of an attribute type, by name, with the type each declares.
function derivedValueTypes(entityType) {
  return Object.fromEntries(
    Object.entries(Model.derived(entityType))
      .filter(([_name, derived]) => derived.kind === "scalar")
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      .map(([name, derived]) => [name, derived.type]),
  );
}

// One alternative says what its predicates say alone, and an empty one says nothing at all - it
// would make the disjunction hold for every row - so neither is a disjunction, as on the server.
function disjunctionClause(alternatives, scope, hints) {
  if (Type.listLength(alternatives) < 2) {
    Interpreter.raiseMisuseError(
      `a disjunction takes a list of at least two predicate lists, got: ${Interpreter.inspect(alternatives)}`,
    );
  }

  for (const alternative of Type.listItems(alternatives)) {
    if (!isPredicateList(alternative) || Type.isEmptyList(alternative)) {
      Interpreter.raiseMisuseError(
        `an alternative of a disjunction is a non-empty list of name and value pairs, got: ${Interpreter.inspect(alternative)}`,
      );
    }
  }

  return {
    or: Array.from(Type.listItems(alternatives), (alternative) =>
      Array.from(Type.listItems(alternative), (pair) =>
        entryClauses(pair, scope, hints),
      ).flat(),
    ),
  };
}

// The id of the entity an edge stage was handed, which is given as the entity or as its id. An id
// doesn't tell the type of what it names, but an entity does, so one of another type is refused.
// The build can leave the relationship's type out of the model, so a match doesn't ask for it there.
function edgeTargetId(target, relationshipName, entityType, stage) {
  if (Type.isBinary(target)) {
    return target;
  }

  const givenType = Model.structTypeName(target);
  const relationship =
    Model.relationships(entityType)[Type.atomToString(relationshipName)];
  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  const targetType = relationship.type;

  if (givenType === targetType) {
    const id = field(target, "id");

    if (Type.isNil(id)) {
      Interpreter.raiseMisuseError(
        `${stage} takes an entity with an id, got a ${givenType} without one`,
      );
    }

    if (Type.isBinary(id)) {
      return id;
    }
  } else if (isEntityStruct(target)) {
    Interpreter.raiseMisuseError(
      `${stage} takes a ${targetType} for ${Interpreter.inspect(relationshipName)} of ${entityType}, got a ${givenType}`,
    );
  }

  Interpreter.raiseMisuseError(
    `${stage} takes an entity or an id, got: ${Interpreter.inspect(target)}`,
  );
}

// The entity type of the struct a stage changes, or a raise in the server's words. The stage needs
// the fields the type declares, so here only a type the model has counts as an entity's.
function entityTypeOf(entity, stage) {
  const type = Model.structTypeName(entity);

  if (type !== null && Model.isEntityType(type)) {
    return type;
  }

  Interpreter.raiseMisuseError(
    `${stage} takes an entity struct, got: ${Interpreter.inspect(entity)}`,
  );
}

// The shape decides rather than the name, so or is no reserved attribute name: a list of lists is
// no value any attribute takes, and an attribute named or keeps every other spelling. The same goes
// for the quantifiers: a pair whose first element is a list or an outer tuple is no operator tuple.
//
// The scope is the type of the row the predicates are about, then the type of each row above it,
// nearest first - the queried type last.
//
// A name the query macros left a fix for, or one another row in scope declares, is refused with
// what reads it. An operand's fix comes ahead of the key - an unknown right side reading a variable
// stays unknown whichever way the two are swapped - and any other refusal in the order the triple
// makes it, an operand's row hint handed to the triple. A key's fix is about a comparison with a
// name, the only one the macros leave it for, so a membership of the same name doesn't take it.
function entryClauses(pair, scope, hints) {
  const [name, value] = Type.tupleToArray(pair);

  if (
    Type.isAtom(name) &&
    Type.atomToString(name) === "or" &&
    Type.isList(value) &&
    everyItem(value, Type.isList)
  ) {
    return [disjunctionClause(value, scope, hints)];
  }

  if (
    Type.isAtom(name) &&
    QUANTIFIERS.includes(Type.atomToString(name)) &&
    isQuantifierValue(value)
  ) {
    return [quantifierClause(scope, Type.atomToString(name), value, hints)];
  }

  const entityType = nameTypeOf(scope, name);
  const declaredName = localName(name);
  const other = attributeOperand(value);
  const keyFix = other && nameHint(hints, "key", name, scope);

  // A row out of the scope's reach is the triple's to refuse, after the key, as it always was.
  const otherType = other && reachedNameType(scope, other);
  const operandFix = otherType && nameHint(hints, "operand", other, scope);

  // The fix is about the name the operand starts at, so of a path only the first hop is checked
  // here, and the rest where the triple checks it, after the key.
  if (operandFix) {
    const otherName = localName(other);

    if (isPath(otherName)) {
      validatePathHop(Type.listHead(otherName), otherType, operandFix);
    } else {
      validateOperandName(other, otherType, operandFix);
    }
  }

  const keyHint = keyFix || rowHint(hints, "key", name, entityType, scope);

  if (isPath(declaredName)) {
    validatePath(declaredName, entityType, keyHint);
  } else {
    validateFilteredName(declaredName, entityType, keyHint);
  }

  // An operand another row declares is refused where the triple checks it, with that row's hint.
  const operandRowHint =
    otherType &&
    !operandFix &&
    rowHint(hints, "operand", other, otherType, scope);

  if (operandRowHint) {
    const operator = isAttributeOperand(value)
      ? "=="
      : Type.atomToString(Type.tupleGet(value, 0));

    return [
      attributeTriple(name, operator, other, entityType, scope, operandRowHint),
    ];
  }

  return predicateTriples(name, value, entityType, scope);
}

// The values an enum declares, in their declared order: an enum attribute's, or a derived enum's.
function enumValues(entityType, name) {
  return (
    Model.own(Model.entry(entityType).enumValues, name) ??
    Model.derivedField(entityType, name).values
  );
}

function integerNames(entityType) {
  return attributeNames(entityType).filter(
    (name) => attributeType(entityType, name) === "integer",
  );
}

// The field previews the result the way a put value does - only the recorded amount is written, so
// the row still computes its value from whatever it holds at the write.
//
// A declared integer attribute holds an integer, the server-only sentinel, or nil, and each is a
// different answer: the sentinel is not a number this client is missing but one it is not for, so
// no read produces it and the refusal must not send anyone looking.
function movedValue(entity, name, entityType, delta, stage) {
  const value = field(entity, Type.atomToString(name));

  if (Type.isInteger(value)) {
    return Type.integer(Type.integerToBigInt(value) + delta);
  }

  if (Model.structTypeName(value) === "Hologram.Entity.ServerOnly") {
    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(name)} of ${entityType} is server-only - a browser cannot write it, set it in a command or a job`,
    );
  }

  Interpreter.raiseMisuseError(
    `${Interpreter.inspect(name)} in ${entityType} holds nil - a counter always holds a number, so there is nothing for ${stage} to move - read the row first, or give the attribute a default`,
  );
}

function orderEntries(spec, entityType, hints) {
  if (Type.isAtom(spec)) {
    return [orderEntry(spec, entityType, hints)];
  }

  if (Type.isList(spec)) {
    return Array.from(Type.listItems(spec), (entry) =>
      orderEntry(entry, entityType, hints),
    );
  }

  Interpreter.raiseMisuseError(
    `sort spec must be an attribute name or a list, got: ${Interpreter.inspect(spec)}`,
  );
}

// Every attribute type is an ordering key, enums included: an enum orders by the position of its
// value in the declared list, which the kernel reads from the model.
function orderEntry(entry, entityType, hints) {
  if (Type.isAtom(entry)) {
    validateAttributeName(entry, entityType, "ordered", sortHint(hints, entry));

    return [Type.atomToString(entry), "asc"];
  }

  if (
    Type.isTuple(entry) &&
    Type.tupleSize(entry) === 2 &&
    Type.isAtom(Type.tupleGet(entry, 0))
  ) {
    const [name, direction] = Type.tupleToArray(entry);

    validateAttributeName(name, entityType, "ordered", sortHint(hints, name));

    if (
      !Type.isAtom(direction) ||
      !["asc", "desc"].includes(Type.atomToString(direction))
    ) {
      Interpreter.raiseMisuseError(
        `invalid direction ${Interpreter.inspect(direction)} for attribute ${Interpreter.inspect(name)} - use :asc or :desc`,
      );
    }

    return [Type.atomToString(name), Type.atomToString(direction)];
  }

  Interpreter.raiseMisuseError(
    `invalid sort entry ${Interpreter.inspect(entry)} - use an attribute name or an {attribute, :asc | :desc} tuple`,
  );
}

function field(struct, name) {
  return Type.mapGet(struct, Type.atom(name));
}

// The names a predicate may read: the attributes plus the reference field of every to-one
// relationship, which carries an entity id and so filters like any id attribute.
function filterableNames(entityType) {
  return [
    ...attributeNames(entityType),
    ...referenceFieldNames(entityType),
    ...Object.keys(derivedValueTypes(entityType)),
  ].sort();
}

function hintSuffix(hint) {
  return hint === null ? "" : ` - ${hint}`;
}

// Whether data-form predicates hold the actor leaf anywhere - as a value, an operand, a membership
// element, inside a disjunction or a quantifier's condition. No attribute value is a one-element
// tuple, so the leaf can't be anything else.
//
// It goes down on an explicit stack, as filter/3 runs it on whatever value it's given, and one
// nested thousands of levels deep must end in the usual error, not a stack overflow.
function holdsActorLeaf(value) {
  const stack = [value];

  while (stack.length > 0) {
    const term = stack.pop();

    if (isActorLeaf(term)) {
      return true;
    }

    if (Type.isList(term)) {
      for (const item of Type.listItems(term)) stack.push(item);
    } else if (Type.isTuple(term)) {
      for (const item of Type.tupleToArray(term)) stack.push(item);
    }
  }

  return false;
}

function includeHint(hints, name) {
  const entry = findItem(hints, (hint) => {
    if (!isHintTuple(hint)) {
      return false;
    }

    const [position, depth, hintName, fix] = Type.tupleToArray(hint);

    return (
      Type.atomToString(position) === "include" &&
      Type.integerToNumber(depth) === 0 &&
      Interpreter.isStrictlyEqual(hintName, name) &&
      Type.isBinary(fix)
    );
  });

  return entry ? Bitstring.toText(Type.tupleGet(entry, 3)) : null;
}

// A derived field holding a value is included with nothing under it, as null. Any other name is
// included as its related type's whole term, what the nested spec names included under it - a
// derived field holding rows takes nested includes only, since its definition states its rows.
function includeOne(query, name, nestedSpec, hints) {
  const term = toTerm(query);

  const {kind, target} = validateIncludedName(
    name,
    term.entity,
    includeHint(hints, name),
  );

  if (kind === "derived_value") {
    if (nestedSpec !== null) {
      Interpreter.raiseMisuseError(
        `${Interpreter.inspect(name)} is a :${target} derived field in ${term.entity} - nothing is included under it`,
      );
    }

    return {
      ...term,
      include: putIncluded(term.include, Type.atomToString(name), null),
    };
  }

  const relatedBaseTerm = toTerm(Type.alias(target));

  const subTerm =
    nestedSpec === null
      ? relatedBaseTerm
      : include2(relatedBaseTerm, nestedSpec);

  return {
    ...term,
    include: putIncluded(term.include, Type.atomToString(name), subTerm),
  };
}

// A spec entry is a relationship name or a {name, nested spec} pair. A function would narrow the
// set, which is what a derived field does - refused naming one.
function includeSpecEntry(term, entry, hints) {
  if (Type.isAtom(entry)) {
    return includeOne(term, entry, null, hints);
  }

  if (isConstraintTuple(entry)) {
    const [name, spec] = Type.tupleToArray(entry);

    if (Type.isAnonymousFunction(spec)) {
      Interpreter.raiseMisuseError(
        `invalid include spec entry ${Interpreter.inspect(entry)} - include takes names and paths - a narrowed, ordered or bounded set is a derived field: derived :open_tasks, [Task], fn tasks -> filter(tasks, ...) end`,
      );
    }

    // The macros leave hints for bare names only, so a hint of this name is another element's.
    return includeOne(term, name, spec, Type.list());
  }

  Interpreter.raiseMisuseError(
    `invalid include spec entry ${Interpreter.inspect(entry)} - use a relationship name or a {name, spec} pair`,
  );
}

// A label beginning with an uppercase letter names a module, which is the rule the model reads
// row values by - boxed back that way, the interpreter spells the list exactly as Elixir's own
// inspect spells the declared one.
function inspectEnumValues(values) {
  const atoms = values.map((label) =>
    label[0] >= "A" && label[0] <= "Z" ? Type.alias(label) : Type.atom(label),
  );

  return Interpreter.inspect(Type.list(atoms));
}

// A name as a refusal spells it: an attribute as the interpreter inspects it, a path as it is
// written.
function inspectName(name) {
  if (isOuterName(name)) {
    return inspectName(Type.tupleGet(name, 2));
  }

  return isPath(name)
    ? Array.from(Type.listItems(name), (atom) => Type.atomToString(atom)).join(
        ".",
      )
    : Interpreter.inspect(name);
}

// The {:actor} leaf user_id() lowers to in a policy condition, or the {:logged_in} one
// logged_in() lowers to.
function isActorLeaf(value) {
  return (
    Type.isTuple(value) &&
    Type.tupleSize(value) === 1 &&
    Type.isAtom(Type.tupleGet(value, 0)) &&
    (Type.atomToString(Type.tupleGet(value, 0)) === "actor" ||
      Type.atomToString(Type.tupleGet(value, 0)) === "logged_in")
  );
}

// The {:attribute, name} tuple a bare name or a path on the right side of a comparison lowers to -
// the name, inside a quantifier, possibly one of a row above.
function isAttributeOperand(value) {
  return (
    Type.isTuple(value) &&
    Type.tupleSize(value) === 2 &&
    Type.isAtom(Type.tupleGet(value, 0)) &&
    Type.atomToString(Type.tupleGet(value, 0)) === "attribute" &&
    (Type.isAtom(Type.tupleGet(value, 1)) ||
      Type.isList(Type.tupleGet(value, 1)) ||
      isOuterTuple(Type.tupleGet(value, 1)))
  );
}

// A two-element tuple led by an atom - what an operator predicate looks like, and what tells a
// list of them from a list of plain values.
function isConstraintTuple(value) {
  return (
    Type.isTuple(value) &&
    Type.tupleSize(value) === 2 &&
    Type.isAtom(Type.tupleGet(value, 0))
  );
}

// Whether a name is a derived string: a computed string has no stored sort key or folded form, so
// it is not ordered or searched.
function isDerivedString(entityType, name) {
  const declared = subject(entityType, name);
  const derived = Model.derivedField(declared.entityType, declared.name);

  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  return derived?.kind === "scalar" && derived.type === "string";
}

// Whether a value is an entity struct, of a type the model has or one the build left out of it,
// which its metadata tells.
function isEntityStruct(value) {
  const type = Model.structTypeName(value);

  if (type === null) {
    return false;
  }

  const metadata = Type.mapGet(value, Type.atom("__meta__"));

  return (
    Model.isEntityType(type) ||
    (metadata !== undefined && isStruct(metadata, "Hologram.Entity.Metadata"))
  );
}

// A hint the query macros left: a position, a depth, a name, a fix and the spellings - see the
// name_hint type on the server.
function isHintTuple(hint) {
  return (
    Type.isTuple(hint) &&
    Type.tupleSize(hint) === 5 &&
    Type.isAtom(Type.tupleGet(hint, 0)) &&
    Type.isInteger(Type.tupleGet(hint, 1))
  );
}

// {:outer, levels, name} with an integer number of levels and an attribute or a path as the name -
// a name of the row that many quantifiers out.
function isOuterName(value) {
  return (
    isOuterTuple(value) &&
    Type.isInteger(Type.tupleGet(value, 1)) &&
    (Type.isAtom(Type.tupleGet(value, 2)) || isPath(Type.tupleGet(value, 2)))
  );
}

// A three-element tuple led by :outer, whatever it holds after.
function isOuterTuple(value) {
  return (
    Type.isTuple(value) &&
    Type.tupleSize(value) === 3 &&
    Type.isAtom(Type.tupleGet(value, 0)) &&
    Type.atomToString(Type.tupleGet(value, 0)) === "outer"
  );
}

// Two or more names: the to-one relationships followed from the queried type, then an attribute of
// the row they lead to.
function isPath(name) {
  return (
    Type.isList(name) &&
    Type.listLength(name) >= 2 &&
    everyItem(name, Type.isAtom)
  );
}

function isPlainValue(value) {
  return (
    !Type.isTuple(value) && !Type.isList(value) && !isStruct(value, "Range")
  );
}

// A list pairing names - attributes, paths, or names of a row above - with predicate values, the
// data form a filter takes.
function isPredicateList(value) {
  return (
    Type.isList(value) &&
    everyItem(
      value,
      (entry) =>
        Type.isTuple(entry) &&
        Type.tupleSize(entry) === 2 &&
        (Type.isAtom(Type.tupleGet(entry, 0)) ||
          isPath(Type.tupleGet(entry, 0)) ||
          isOuterName(Type.tupleGet(entry, 0))),
    )
  );
}

// A quantifier's {source, predicates} pair - the source a list or an outer tuple.
function isQuantifierValue(value) {
  return (
    Type.isTuple(value) &&
    Type.tupleSize(value) === 2 &&
    Type.isList(Type.tupleGet(value, 1)) &&
    (Type.isList(Type.tupleGet(value, 0)) ||
      isOuterTuple(Type.tupleGet(value, 0)))
  );
}

// A stage returns the plain term this file builds, so a query handed to a stage is told from
// anything else by being one - a boxed value never carries an entity.
function isQueryTerm(value) {
  return value !== null && typeof value === "object" && "entity" in value;
}

// A search written with options, {operator, term, options} - no other operator takes any.
function isSearchWithOptions(value) {
  return (
    Type.isTuple(value) &&
    Type.tupleSize(value) === 3 &&
    Type.isAtom(Type.tupleGet(value, 0)) &&
    SEARCH_OPERATORS.includes(Type.atomToString(Type.tupleGet(value, 0)))
  );
}

function isStruct(value, name) {
  if (!Type.isMap(value)) {
    return false;
  }

  const struct = Type.mapGet(value, Type.atom("__struct__"));

  return (
    struct !== undefined && Type.isAlias(struct) && structName(value) === name
  );
}

// A list is either a membership shorthand or a conjunction of operator tuples - never a mix,
// since the two read the same at a glance and mean opposite things.
function listTriples(name, list, entityType, scope) {
  const values = Type.listToArray(list);

  if (values.length === 0) {
    Interpreter.raiseMisuseError(
      `filter list for attribute ${inspectName(name)} must not be empty`,
    );
  }

  if (
    values.every(
      (value) => isConstraintTuple(value) || isSearchWithOptions(value),
    )
  ) {
    return values.flatMap((value) =>
      predicateTriples(name, value, entityType, scope),
    );
  }

  if (values.every(isPlainValue)) {
    validateMembershipList(list, name, "in");

    return [
      [nameValue(name), "in", membershipValues(values, name, entityType)],
    ];
  }

  Interpreter.raiseMisuseError(
    `invalid filter list ${Interpreter.inspect(list)} for attribute ${inspectName(name)} - use either a membership list of plain values or a list of operator tuples`,
  );
}

// A name as the row it lives on declares it - an attribute or a path - whichever row that is.
function localName(name) {
  return isOuterTuple(name) ? Type.tupleGet(name, 2) : name;
}

function membershipValues(values, name, entityType) {
  values.forEach((value) => validateOperandValue(name, value, entityType));

  return values.map((value) => Model.unbox(value, nameType(entityType, name)));
}

// Two includes of one relationship are one include: what each includes merges, by the same rule
// all the way down.
function mergedSubTerm(included, subTerm) {
  if (included === null && subTerm === null) {
    return null;
  }

  const include = Object.entries(subTerm.include).reduce(
    (acc, [nestedName, nestedSubTerm]) =>
      putIncluded(acc, nestedName, nestedSubTerm),
    included.include,
  );

  return {...included, include};
}

// The fix the query macros left for the name written in the given position at the depth the scope
// says, if any - the depth being the quantifiers the clause is nested in. The browser builds no
// derived field's query, so no row lies outside a filter's clauses.
function nameHint(hints, position, name, scope) {
  const depth = scope.length - 1;

  const entry = findItem(hints, (hint) => {
    if (!isHintTuple(hint)) {
      return false;
    }

    const [hintPosition, hintDepth, hintName, fix] = Type.tupleToArray(hint);

    return (
      Type.atomToString(hintPosition) === position &&
      Type.integerToNumber(hintDepth) === depth &&
      Interpreter.isStrictlyEqual(hintName, name) &&
      Type.isBinary(fix)
    );
  });

  return entry ? Bitstring.toText(Type.tupleGet(entry, 3)) : null;
}

// The type of what a name reads: an attribute's, or the one a path ends at.
function nameType(entityType, name) {
  const declared = subject(entityType, name);

  return attributeType(declared.entityType, declared.name);
}

// The type a name is declared on: the row the clauses are about, or for {:outer, levels, name} the
// row that many quantifiers out, which the scope holds after it.
function nameTypeOf(scope, name) {
  if (!isOuterTuple(name)) {
    return scope[0];
  }

  const levelsTerm = Type.tupleGet(name, 1);
  const rowsAbove = scope.length - 1;

  const levels = Type.isInteger(levelsTerm)
    ? Type.integerToNumber(levelsTerm)
    : null;

  if (levels === null || levels < 1 || levels > rowsAbove) {
    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(name)} names no row above the condition it stands in, which has ${rowsSpelled(rowsAbove)} above it - {:outer, levels, name} reads the row levels quantifiers out, from 1 up to the outermost row`,
    );
  }

  return scope[levels];
}

// A name as a triple spells it: an attribute's name, a path's names in order, or a name of a row
// above with how many quantifiers out it lies.
function nameValue(name) {
  if (isOuterTuple(name)) {
    return {
      outer: Type.integerToNumber(Type.tupleGet(name, 1)),
      name: nameValue(Type.tupleGet(name, 2)),
    };
  }

  return isPath(name)
    ? Array.from(Type.listItems(name), (atom) => Type.atomToString(atom))
    : Type.atomToString(name);
}

// A to-one embeds one row, and a derived field's rows are the ones its definition states, so
// neither carries an order of its own - only what it includes is normalized.
function normalizedIncludes(term) {
  return Object.fromEntries(
    Object.entries(term.include).map(([name, subTerm]) => {
      if (subTerm === null) {
        return [name, null];
      }

      const {kind} = validateIncludedName(Type.atom(name), term.entity);
      const orderedSubTerm = withDeclaredOrder(subTerm, term.entity, name);

      return [
        name,
        kind === "to_many"
          ? normalizedTerm(orderedSubTerm)
          : {...orderedSubTerm, include: normalizedIncludes(orderedSubTerm)},
      ];
    }),
  );
}

function normalizedOrder(term) {
  if (term.cardinality === "count") {
    return [];
  }

  return term.sort.some(([name]) => name === "id")
    ? term.sort
    : [...term.sort, ["id", "asc"]];
}

function normalizedTerm(term) {
  return {
    ...term,
    filter: sortedFilter(term.filter),
    include: normalizedIncludes(term),
    sort: normalizedOrder(term),
  };
}

function operatorTriples(name, tuple, entityType, scope) {
  const [operatorAtom, operand] = Type.tupleToArray(tuple);
  const operator = Type.atomToString(operatorAtom);

  if (isStruct(operand, "Range") && operator === "in") {
    return rangeTriples(name, operand, entityType);
  }

  if (
    isAttributeOperand(operand) &&
    (EQUALITY_OPERATORS.includes(operator) ||
      ORDERING_OPERATORS.includes(operator) ||
      SEARCH_OPERATORS.includes(operator))
  ) {
    return [
      attributeTriple(
        name,
        operator,
        Type.tupleGet(operand, 1),
        entityType,
        scope,
      ),
    ];
  }

  if (EQUALITY_OPERATORS.includes(operator)) {
    validateScalarOperand(name, operator, operand);
    validateOperandValue(name, operand, entityType);

    return [
      [
        nameValue(name),
        operator,
        Model.unbox(operand, nameType(entityType, name)),
      ],
    ];
  }

  if (MEMBERSHIP_OPERATORS.includes(operator)) {
    validateMembershipList(operand, name, operator);

    return [
      [
        nameValue(name),
        operator,
        membershipValues(Type.listToArray(operand), name, entityType),
      ],
    ];
  }

  if (ORDERING_OPERATORS.includes(operator)) {
    validateOrderableAttribute(name, entityType, operator);
    validateScalarOperand(name, operator, operand, true);
    validateOperandValue(name, operand, entityType);

    return [
      [
        nameValue(name),
        operator,
        Model.unbox(operand, nameType(entityType, name)),
      ],
    ];
  }

  if (SEARCH_OPERATORS.includes(operator)) {
    return [searchTriple(name, operator, operand, entityType)];
  }

  raiseUnknownOperator(operator, name);
}

// Every shape a predicate value can take, dispatched in the order the Elixir clauses are written
// in - the shape that is a structure (a range) before the general tuple, and the general tuple
// before the plain value a bare term falls through to. A Hologram.Query.Placeholder, which the
// Elixir stages take for the build's chain check, never reaches the browser.
function predicateTriples(name, value, entityType, scope) {
  if (isStruct(value, "Range")) {
    return rangeTriples(name, value, entityType);
  }

  if (isAttributeOperand(value)) {
    return [
      attributeTriple(name, "==", Type.tupleGet(value, 1), entityType, scope),
    ];
  }

  if (isConstraintTuple(value)) {
    return operatorTriples(name, value, entityType, scope);
  }

  // An exact search is checked as the loose one, so that a refusal names the operator as it was
  // written, and only the triple holds the exact operator.
  if (isSearchWithOptions(value)) {
    const [operator, operand, opts] = Type.tupleToArray(value);
    const tripleOperator = searchOperator(
      name,
      Type.atomToString(operator),
      opts,
    );

    const [[tripleName, , tripleOperand]] = operatorTriples(
      name,
      Type.tuple([operator, operand]),
      entityType,
      scope,
    );

    return [[tripleName, tripleOperator, tripleOperand]];
  }

  if (Type.isTuple(value)) {
    Interpreter.raiseMisuseError(
      `invalid filter value ${Interpreter.inspect(value)} for attribute ${inspectName(name)}`,
    );
  }

  if (Type.isList(value)) {
    return listTriples(name, value, entityType, scope);
  }

  validateOperandValue(name, value, entityType);

  return [
    [nameValue(name), "==", Model.unbox(value, nameType(entityType, name))],
  ];
}

// The source decides the related type the predicates are about, and the rows above them stay in
// the scope, nearest first.
function quantifierClause(scope, quantifier, value, hints) {
  const [source, predicates] = Type.tupleToArray(value);
  const {entityType: sourceType, hops} = sourceStart(scope, source);
  const relatedType = validateSource(hops, sourceType);

  if (!isPredicateList(predicates)) {
    Interpreter.raiseMisuseError(
      `a quantifier's condition is a list of name and value pairs, got: ${Interpreter.inspect(predicates)}`,
    );
  }

  if (quantifier === "all" && Type.isEmptyList(predicates)) {
    Interpreter.raiseMisuseError(
      `all takes a condition - all over no condition says nothing, got: ${Interpreter.inspect(value)}`,
    );
  }

  const innerScope = [relatedType, ...scope];

  return {
    filter: Array.from(Type.listItems(predicates), (pair) =>
      entryClauses(pair, innerScope, hints),
    ).flat(),
    quantifier,
    source: sourceValue(source),
  };
}

function raiseUnknownOperator(operator, name) {
  Interpreter.raiseMisuseError(
    `unknown operator :${operator} in the filter predicate for attribute ${inspectName(name)} - supported operators: :!=, :<, :<=, :==, :>, :>=, :contains, :in, :not_in, :starts_with`,
  );
}

// The known relationships are every relationship of the type - a source takes any of them.
function raiseUnknownSourceName(name, entityType) {
  if (attributeNames(entityType).includes(Type.atomToString(name))) {
    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(name)} is an attribute in ${entityType} - a quantifier's source names relationships`,
    );
  }

  const known = relationshipNames(entityType)
    .concat(Object.keys(Model.inverses(entityType)))
    .sort()
    .map((knownName) => `:${knownName}`)
    .join(", ");

  Interpreter.raiseMisuseError(
    `unknown relationship ${Interpreter.inspect(name)} in ${entityType} - known relationships: ${known}`,
  );
}

// A range is two bounds rather than a membership set - it says the same thing about an integer
// attribute in the words the two comparisons already have.
function rangeTriples(name, range, entityType) {
  validateMembershipRange(range, name, entityType);

  return [
    [nameValue(name), ">=", Model.unbox(field(range, "first"), "integer")],
    [nameValue(name), "<=", Model.unbox(field(range, "last"), "integer")],
  ];
}

// Where a name is no field of the row it is read on, but another row in scope declares it: the
// spelling the query macros left for that row - the nearest such. Only an attribute name is looked
// for elsewhere. The browser builds no derived field's query, so it has no owning row to name.
// Sibling quantifiers can leave hints that only their spellings tell apart, so every hint of the
// name at its place and depth is looked at, and a row they spell differently, or one of them leaves
// unspelled, has no one spelling to name.
function rowHint(hints, position, name, rowType, scope) {
  const local = localName(name);

  if (
    Type.listLength(hints) === 0 ||
    !Type.isAtom(local) ||
    filterableNames(rowType).includes(Type.atomToString(local))
  ) {
    return null;
  }

  const depth = scope.length - 1;

  const spellingLists = [];

  for (const hint of Type.listItems(hints)) {
    if (
      isHintTuple(hint) &&
      Type.atomToString(Type.tupleGet(hint, 0)) === position &&
      Type.integerToNumber(Type.tupleGet(hint, 1)) === depth &&
      Interpreter.isStrictlyEqual(Type.tupleGet(hint, 2), name) &&
      Type.isList(Type.tupleGet(hint, 4)) &&
      !Type.isEmptyList(Type.tupleGet(hint, 4))
    ) {
      spellingLists.push(Type.listToArray(Type.tupleGet(hint, 4)));
    }
  }

  if (spellingLists.length === 0) {
    return null;
  }

  const ownLevel = isOuterTuple(name)
    ? Type.integerToNumber(Type.tupleGet(name, 1))
    : 0;
  const levels = Math.max(...spellingLists.map((list) => list.length));

  for (let level = 0; level < levels; level++) {
    if (
      level !== ownLevel &&
      filterableNames(scope[level]).includes(Type.atomToString(local))
    ) {
      const spellings = new Set(
        spellingLists.map((list) =>
          level < list.length ? Bitstring.toText(list[level]) : null,
        ),
      );

      if (spellings.size !== 1 || spellings.has(null)) {
        return null;
      }

      return `${scope[level]} declares ${Type.atomToString(local)}, read as ${[...spellings][0]}`;
    }
  }

  return null;
}

function rowsSpelled(count) {
  if (count === 0) {
    return "no row";
  }

  return count === 1 ? "1 row" : `${count} rows`;
}

// The names a put may set: the DECLARED attributes and every to-one relationship's reference
// field, sorted - the server's settable_names/1. A server-only attribute IS in this list, because
// server code may put one: it is the WRITE that refuses a client's, by name, rather than the stage
// pretending the attribute is not there.
function settableNames(entityType) {
  const declared = attributeNames(entityType).filter(
    (name) => !Model.systemAttributes.includes(name),
  );

  return [...declared, ...referenceFieldNames(entityType)].sort();
}

function structName(value) {
  return Type.atomToString(field(value, "__struct__")).replace(/^Elixir\./, "");
}

// nameTypeOf without the refusal - null for a row out of the scope's reach.
function reachedNameType(scope, name) {
  if (!isOuterTuple(name)) {
    return scope[0];
  }

  const levelsTerm = Type.tupleGet(name, 1);
  const levels = Type.isInteger(levelsTerm)
    ? Type.integerToNumber(levelsTerm)
    : null;

  return levels !== null && levels >= 1 && levels < scope.length
    ? scope[levels]
    : null;
}

function referenceFieldNames(entityType) {
  return toOneRelationshipNames(entityType).map((name) => `${name}_id`);
}

// Where the write an inverse reads goes instead - Hologram.Query.Stage's inverse_write_fix/3.
function inverseWriteFix(entityType, name, stage) {
  const inverse = Model.inverses(entityType)[name];
  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  const row = `the ${inverse.type} row`;

  return inverse.reference
    ? `set that reference on ${row} via put_attribute(:${inverse.forward}_id, id)`
    : `record the edge on ${row} via ${stage}(:${inverse.forward}, id)`;
}

function relationshipNames(entityType) {
  return Object.keys(Model.entry(entityType).relationships);
}

// The operator a search's triple holds, for the one option a search takes.
function searchOperator(name, operator, opts) {
  if (Interpreter.isStrictlyEqual(opts, searchOptions("exact"))) {
    return EXACT_SEARCH_OPERATORS[operator];
  }

  if (Interpreter.isStrictlyEqual(opts, searchOptions("loose"))) {
    return operator;
  }

  Interpreter.raiseMisuseError(
    `operator :${operator} on attribute ${inspectName(name)} takes one option, mode: :loose (the default) or mode: :exact, got: ${Interpreter.inspect(opts)}`,
  );
}

function searchOptions(mode) {
  return Type.keywordList([[Type.atom("mode"), Type.atom(mode)]]);
}

// A search term is matched as text, so it is a string - a nil term has no text to look for, and a
// list, a range or a tuple is another operator's operand.
function searchTriple(name, operator, operand, entityType) {
  validateSearchableAttribute(name, entityType, operator);

  if (!Type.isBinary(operand) || !Bitstring.isText(operand)) {
    Interpreter.raiseMisuseError(
      `invalid operand ${Interpreter.inspect(operand)} for operator :${operator} on attribute ${inspectName(name)} - a search term is a string`,
    );
  }

  // The database refuses a NUL in any text it's handed, so the server can't simply match nothing,
  // and the browser answers the same.
  if (Bitstring.toText(operand).includes("\u0000")) {
    Interpreter.raiseMisuseError(
      `invalid operand ${Interpreter.inspect(operand)} for operator :${operator} on attribute ${inspectName(name)} - a search term can't hold a NUL byte`,
    );
  }

  return [nameValue(name), operator, Model.unbox(operand, "string")];
}

// A cardinality marker is a terminal: a query cannot be two kinds of answer at once.
function setCardinality(query, cardinality) {
  const term = toTerm(query);

  if (term.cardinality !== "set") {
    Interpreter.raiseMisuseError(
      `cardinality is already set to :${term.cardinality}`,
    );
  }

  return {...term, cardinality: cardinality};
}

function setViewBound(query, field, value) {
  const term = toTerm(query);

  if (!Type.isInteger(value) || Type.integerToNumber(value) < 0) {
    Interpreter.raiseMisuseError(
      `${field} must be a non-negative integer, got: ${Interpreter.inspect(value)}`,
    );
  }

  return {...term, [field]: Model.unbox(value, "integer")};
}

function sortHint(hints, name) {
  const entry = findItem(hints, (hint) => {
    if (!isHintTuple(hint)) {
      return false;
    }

    const [position, depth, hintName, fix] = Type.tupleToArray(hint);

    return (
      Type.atomToString(position) === "sort" &&
      Type.integerToNumber(depth) === 0 &&
      Interpreter.isStrictlyEqual(hintName, name) &&
      Type.isBinary(fix)
    );
  });

  return entry ? Bitstring.toText(Type.tupleGet(entry, 3)) : null;
}

function sortedClause(clause) {
  if (Array.isArray(clause)) {
    return clause;
  }

  if ("quantifier" in clause) {
    return {...clause, filter: sortedFilter(clause.filter)};
  }

  return {
    or: clause.or
      .map(sortedFilter)
      .sort(byKey((alternative) => Utils.stringify(alternative))),
  };
}

// Conjunction and disjunction are commutative, so the order predicates and alternatives were
// written in carries nothing - one canonical order, all the way down, is what makes two spellings
// of the same query the same term. What that is FOR is the server's: it hashes the normalized term
// into the query's content id, and two spellings hashing apart would register, cache and scope one
// query twice. The kernel here evaluates the clauses in any order, so this side is indifferent to
// it - it is sorted because normalize is one function, mirrored.
//
// The order itself is this tier's own, and cannot be the server's: the operands are already the
// wire spellings here ("2026-08-18") where the server holds Elixir values (~D[2026-08-18]), so
// ordering them by anything orders them differently. Nothing compares the two, and nothing may:
// a hash taken of a term on this side is NOT the server's content id for that query. If one is
// ever needed here, it comes from the server.
function sortedFilter(filter) {
  return filter.map(sortedClause).sort(byKey(clauseKey));
}

// Where a source starts: the row the quantifier is about, or for {:outer, levels, hops} the row
// that many quantifiers out.
function sourceStart(scope, source) {
  const hops = isOuterTuple(source) ? Type.tupleGet(source, 2) : source;

  if (
    !Type.isList(hops) ||
    Type.isEmptyList(hops) ||
    !everyItem(hops, Type.isAtom)
  ) {
    Interpreter.raiseMisuseError(
      `a quantifier's source is a list of relationship names, or {:outer, levels, list}, got: ${Interpreter.inspect(source)}`,
    );
  }

  return {
    entityType: nameTypeOf(scope, source),
    hops: Type.listToArray(hops),
  };
}

// A source as the term spells it: its relationships in order, or those of a row above with how
// many quantifiers out it lies.
function sourceValue(source) {
  if (isOuterTuple(source)) {
    return {
      outer: Type.integerToNumber(Type.tupleGet(source, 1)),
      name: Array.from(Type.listItems(Type.tupleGet(source, 2)), (atom) =>
        Type.atomToString(atom),
      ),
    };
  }

  return Array.from(Type.listItems(source), (atom) => Type.atomToString(atom));
}

// Where a name is declared: an attribute on the queried type, a path's last name on the type its
// relationships lead to. The path is validated before anything asks.
function subject(entityType, name) {
  if (isOuterTuple(name)) {
    return subject(entityType, Type.tupleGet(name, 2));
  }

  if (!isPath(name)) {
    return {entityType, name: Type.atomToString(name)};
  }

  const names = Array.from(Type.listItems(name), (atom) =>
    Type.atomToString(atom),
  );

  return {
    entityType: Model.pathTarget(entityType, names.slice(0, -1)),
    name: names[names.length - 1],
  };
}

// A stage takes either the module a query starts from or the term a previous stage returned. A
// term is a plain object here, so it is told from a boxed module by being one.
//
// Membership in the model is what stands for the entity check: the model carries every type
// this client can hold, so a name missing from it is either not an entity type or one whose
// rows never reach a client - neither is a query this side can answer.
function systemAttributeNames(entityType) {
  return attributeNames(entityType).filter((name) =>
    Model.systemAttributes.includes(name),
  );
}

function toManyRelationshipNames(entityType) {
  return Object.entries(Model.entry(entityType).relationships)
    .filter(([_name, relationship]) => relationship.toMany)
    .map(([name]) => name);
}

function toOneRelationshipNames(entityType) {
  return Object.entries(Model.entry(entityType).relationships)
    .filter(([_name, relationship]) => !relationship.toMany)
    .map(([name]) => name);
}

// A query the server built reaches the browser as the struct it is, carried in state or context:
// plain data, not the term the stages here build. It is built again here from what it holds, through
// the same stages, so its values are read by their attributes' types and checked as any query's
// are, and what comes out normalizes to the term the server's does. Its clauses are stored as the
// stages store them - {name, operator, value} - which the stages take written as a name and an
// operator tuple, in whatever order and with whatever ordering it was built.
function termFromStruct(struct) {
  const structField = (name) => field(struct, name);

  if (!Type.isNil(structField("source"))) {
    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(struct)} reads the rows of a derived field's source, which only a derived field's definition does`,
    );
  }

  if (Type.isTrue(structField("trust"))) {
    trust(struct);
  }

  let term = toTerm(structField("entity"));

  const clauses = structField("filter");

  if (Type.listLength(clauses) > 0) {
    term = filter2(
      term,
      Type.list(Array.from(Type.listItems(clauses), structClause)),
    );
  }

  const includeSpec = structIncludeSpec(structField("include"));

  if (!Type.isEmptyList(includeSpec)) {
    term = include2(term, includeSpec);
  }

  const sort = structField("sort");

  if (Type.listLength(sort) > 0) {
    term = sort2(term, sort);
  }

  for (const bound of ["skip", "take"]) {
    if (!Type.isNil(structField(bound))) {
      term = setViewBound(term, bound, structField(bound));
    }
  }

  const cardinality = Type.atomToString(structField("cardinality"));

  return cardinality === "set" ? term : setCardinality(term, cardinality);
}

// A normalized clause as the stages take it: a disjunction of clause lists, a quantifier over a
// source with its clause list, or a triple, written as its name and an operator tuple - an exact
// search's with the option that asks for it.
function structClause(clause) {
  if (Type.tupleSize(clause) === 3) {
    const [name, operator, value] = Type.tupleToArray(clause);

    const writtenOperator = SEARCH_OPERATORS.find(
      (candidate) =>
        EXACT_SEARCH_OPERATORS[candidate] === Type.atomToString(operator),
    );

    if (writtenOperator) {
      return Type.tuple([
        name,
        Type.tuple([Type.atom(writtenOperator), value, searchOptions("exact")]),
      ]);
    }

    return Type.tuple([name, Type.tuple([operator, value])]);
  }

  const [kind, body] = Type.tupleToArray(clause);

  if (Type.atomToString(kind) === "or") {
    return Type.tuple([
      kind,
      Type.list(
        Array.from(Type.listItems(body), (alternative) =>
          Type.list(Array.from(Type.listItems(alternative), structClause)),
        ),
      ),
    ]);
  }

  const [source, innerClauses] = Type.tupleToArray(body);

  return Type.tuple([
    kind,
    Type.tuple([
      source,
      Type.list(Array.from(Type.listItems(innerClauses), structClause)),
    ]),
  ]);
}

// The include spec a struct's includes were built by: each name, with what is included under it.
// A derived field holding a value is included with nothing under it.
function structIncludeSpec(include) {
  return Type.list(
    Type.mapEntries(include).map(([name, subStruct]) => {
      if (Type.isNil(subStruct)) {
        return name;
      }

      const nested = structIncludeSpec(field(subStruct, "include"));

      return Type.isEmptyList(nested) ? name : Type.tuple([name, nested]);
    }),
  );
}

// The opposite of termFromStruct: a term the stages here built as the boxed struct the server holds a
// query in, or null for an object that holds other keys than a term's. A term holds neither a source
// nor trust, so both keep their defaults. Values keep the form the term holds them in: a float for an
// integer given for a float attribute, a datetime in UTC, a time with six fractional digits. The names
// aren't checked again, since the stages did that, but reading a value's type raises for an entity
// type the model doesn't hold.
export function structFromTerm(term) {
  if (
    Object.keys(term).sort().join(",") !==
    "cardinality,entity,filter,include,skip,sort,take"
  ) {
    return null;
  }

  const include = Object.entries(term.include).map(([name, subTerm]) => [
    Type.atom(name),
    subTerm === null ? Type.nil() : structFromTerm(subTerm),
  ]);

  if (include.some(([_name, subStruct]) => subStruct === null)) {
    return null;
  }

  const sort = term.sort.map(([name, direction]) => [
    Type.atom(name),
    Type.atom(direction),
  ]);

  return Type.struct("Hologram.Query", [
    [Type.atom("cardinality"), Type.atom(term.cardinality)],
    [Type.atom("entity"), Type.alias(term.entity)],
    [Type.atom("filter"), termClauses(term.filter, [term.entity])],
    [Type.atom("include"), Type.map(include)],
    [Type.atom("skip"), Model.boxValue(term.skip, "integer")],
    [Type.atom("sort"), Type.keywordList(sort)],
    [Type.atom("source"), Type.nil()],
    [Type.atom("take"), Model.boxValue(term.take, "integer")],
    [Type.atom("trust"), Type.boolean(false)],
  ]);
}

// A term's clause as the server's struct holds it. The scope is the entity types of the rows its
// names can read, nearest first, as when the clause was built.
function termClause(clause, scope) {
  if (Array.isArray(clause)) {
    const [plainName, operator, operand] = clause;
    const name = termName(plainName);

    return Type.tuple([
      name,
      Type.atom(operator),
      termOperand(operand, operator, name, scope),
    ]);
  }

  if ("quantifier" in clause) {
    const source = termName(clause.source);
    const {entityType, hops} = sourceStart(scope, source);
    const innerScope = [validateSource(hops, entityType), ...scope];

    return Type.tuple([
      Type.atom(clause.quantifier),
      Type.tuple([source, termClauses(clause.filter, innerScope)]),
    ]);
  }

  return Type.tuple([
    Type.atom("or"),
    Type.list(clause.or.map((alternative) => termClauses(alternative, scope))),
  ]);
}

function termClauses(clauses, scope) {
  return Type.list(clauses.map((clause) => termClause(clause, scope)));
}

// The opposite of nameValue and sourceValue.
function termName(name) {
  if (typeof name === "string") {
    return Type.atom(name);
  }

  if (Array.isArray(name)) {
    return Type.list(name.map((part) => Type.atom(part)));
  }

  return Type.tuple([
    Type.atom("outer"),
    Type.integer(name.outer),
    termName(name.name),
  ]);
}

// What a clause compares its name with: another attribute, or values of the name's own type.
function termOperand(operand, operator, name, scope) {
  if (
    operand !== null &&
    typeof operand === "object" &&
    "attribute" in operand
  ) {
    return Type.tuple([Type.atom("attribute"), termName(operand.attribute)]);
  }

  const type = nameType(nameTypeOf(scope, name), name);

  return MEMBERSHIP_OPERATORS.includes(operator)
    ? Type.list(operand.map((value) => Model.boxValue(value, type)))
    : Model.boxValue(operand, type);
}

function toTerm(query) {
  if (isQueryTerm(query)) {
    return query;
  }

  if (isStruct(query, "Hologram.Query")) {
    return termFromStruct(query);
  }

  const name = Type.isAlias(query) ? Interpreter.moduleExName(query) : null;

  if (name === null || !(name in (globalThis.Hologram.sync?.model ?? {}))) {
    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(query)} is not an entity type module or a query term - a query starts from a module with the "use Hologram.Entity" directive`,
    );
  }

  return {
    cardinality: "set",
    entity: name,
    filter: [],
    include: {},
    skip: null,
    sort: [],
    take: null,
  };
}

// The two counter stages share everything but the sign they record. A sum that reaches zero is
// dropped rather than recorded: a delta of nothing is not a change, and the wire refuses one.
function putDelta(entity, name, amount, sign, stage) {
  const entityType = entityTypeOf(entity, stage);

  validateDeltaName(name, entityType, stage);
  validateAmount(amount, stage);

  const metadata = field(entity, "__meta__");
  const ops = field(metadata, "attribute_ops");
  const recorded = Type.mapGet(ops, name) ?? null;
  const moved = BigInt(sign) * Type.integerToBigInt(amount);

  // Stages apply in order: a move after a put folds into the value, so the attribute keeps one op.
  if (
    recorded !== null &&
    Type.atomToString(Type.tupleGet(recorded, 0)) === "put"
  ) {
    const value = Type.tupleGet(recorded, 1);

    if (!Type.isInteger(value)) {
      Interpreter.raiseMisuseError(
        `${Interpreter.inspect(name)} in ${entityType} carries a put value that is not an integer (${Interpreter.inspect(value)}) - ${stage} cannot move it`,
      );
    }

    return putAttribute3(
      entity,
      name,
      Type.integer(Type.integerToBigInt(value) + moved),
    );
  }

  const delta =
    (recorded === null
      ? 0n
      : Type.integerToBigInt(Type.tupleGet(recorded, 1))) + moved;
  const updatedOps =
    delta === 0n
      ? Type.mapDelete(ops, name)
      : Type.mapPut(
          ops,
          name,
          Type.tuple([Type.atom("increment"), Type.integer(delta)]),
        );

  const moved_entity = putField(
    entity,
    name,
    movedValue(entity, name, entityType, moved, stage),
  );

  return putField(
    moved_entity,
    Type.atom("__meta__"),
    putField(metadata, Type.atom("attribute_ops"), updatedOps),
  );
}

function putIncluded(include, name, subTerm) {
  return {
    ...include,
    [name]: Object.hasOwn(include, name)
      ? mergedSubTerm(include[name], subTerm)
      : subTerm,
  };
}

// The two edge stages share everything but the operation they record. The op is recorded under the
// target's id, so an entity and its id name one edge. The relationship's own field is left alone:
// an edge is recorded, not applied, and what the field holds is whatever the read put there.
function putRelationshipOp(entity, relationshipName, target, op, stage) {
  const entityType = entityTypeOf(entity, stage);

  validateEdgeRelationshipName(relationshipName, entityType, stage);

  const targetId = edgeTargetId(target, relationshipName, entityType, stage);

  const metadata = field(entity, "__meta__");
  const key = Type.tuple([relationshipName, targetId]);

  const ops = Type.mapPut(
    field(metadata, "relationship_ops"),
    key,
    Type.atom(op),
  );

  return putField(
    entity,
    Type.atom("__meta__"),
    putField(metadata, Type.atom("relationship_ops"), ops),
  );
}

// Records one op per attribute, the later put replacing whatever the attribute carried - an
// earlier put or an increment alike, since stages apply in order.
function putAttributes(entity, pairs) {
  const metadata = field(entity, "__meta__");
  let ops = field(metadata, "attribute_ops");
  let updated = entity;

  for (const [name, value] of pairs) {
    ops = Type.mapPut(ops, name, Type.tuple([Type.atom("put"), value]));

    updated = putField(updated, name, value);
  }

  return putField(
    updated,
    Type.atom("__meta__"),
    putField(metadata, Type.atom("attribute_ops"), ops),
  );
}

function putField(struct, key, value) {
  return Type.mapPut(struct, key, value);
}

// The pairs a put was given, a keyword list and a map alike. A name repeated in one list is left
// as the two pairs it arrived as rather than folded: applying them in order sets the later value
// and records the later op, which is exactly what Map.new/1 leaves the server with.
function putPairs(values, stage) {
  const entries = Type.isList(values)
    ? Type.isKeywordList(values) &&
      Array.from(Type.listItems(values), (pair) => Type.tupleToArray(pair))
    : Type.isMap(values) && Type.mapEntries(values);

  if (!entries) {
    Interpreter.raiseMisuseError(
      `${stage} takes a keyword list or a map of attribute values, got: ${Interpreter.inspect(values)}`,
    );
  }

  return entries;
}

function validateAttributeName(name, entityType, usage, hint) {
  const orderableDerivedNames = Object.entries(derivedValueTypes(entityType))
    .filter(([_name, type]) => type !== "string")
    .map(([derivedName]) => derivedName);

  const names = [
    ...attributeNames(entityType),
    ...orderableDerivedNames,
  ].sort();

  if (isDerivedString(entityType, name)) {
    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(name)} is a derived string in ${entityType} - a string is ${usage} by the sort key stored with it, which a computed string has none of`,
    );
  }

  if (names.includes(Type.atomToString(name))) {
    return;
  }

  if (relationshipNames(entityType).includes(Type.atomToString(name))) {
    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(name)} is a relationship in ${entityType} - only attributes can be ${usage}${hintSuffix(hint)}`,
    );
  }

  const derived = derivedRows(entityType, Type.atomToString(name));

  if (derived) {
    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(name)} is a derived field holding ${derivedRowsSpelled(derived)} in ${entityType} - only attributes can be ${usage}`,
    );
  }

  const known = names.map((known) => `:${known}`).join(", ");

  Interpreter.raiseMisuseError(
    `unknown attribute ${Interpreter.inspect(name)} in ${entityType} - known attributes: ${known}${hintSuffix(hint)}`,
  );
}

// Two attributes compare on one order and one notion of equality, so their types have to agree -
// the same type, or a widening - and two enums have to declare the same values in the same order,
// since a comparison reads positions. An attribute compared with itself says nothing anyone means.
//
// The two names may live on two rows - inside a quantifier, the related row and one above it - so
// each is typed on its own row, and the same name on two rows is two attributes.
function validateComparableAttributes(
  name,
  other,
  operator,
  entityType,
  otherEntityType,
) {
  if (JSON.stringify(nameValue(name)) === JSON.stringify(nameValue(other))) {
    Interpreter.raiseMisuseError(
      `operator :${operator} compares attribute ${inspectName(name)} in ${entityType} with itself`,
    );
  }

  const type = nameType(entityType, name);
  const otherType = nameType(otherEntityType, other);

  const compared =
    entityType === otherEntityType
      ? `attribute ${inspectName(name)} with attribute ${inspectName(other)} in ${entityType}`
      : `attribute ${inspectName(name)} in ${entityType} with attribute ${inspectName(other)} in ${otherEntityType}`;

  const widens = WIDENINGS.some(
    ([from, to]) => from === type && to === otherType,
  );

  if (type !== otherType && !widens) {
    Interpreter.raiseMisuseError(
      `operator :${operator} compares ${compared}, which have different types (:${type} and :${otherType}) - two attributes compare when they have the same type, or when one widens to the other (:integer to :float)`,
    );
  }

  if (type !== "enum") {
    return;
  }

  const declared = subject(entityType, name);
  const otherDeclared = subject(otherEntityType, other);
  const values = enumValues(declared.entityType, declared.name);
  const otherValues = enumValues(otherDeclared.entityType, otherDeclared.name);

  const sameValues =
    values.length === otherValues.length &&
    values.every((value, index) => value === otherValues[index]);

  if (!sameValues) {
    Interpreter.raiseMisuseError(
      `operator :${operator} compares ${compared}, which declare different values (${inspectEnumValues(values)} and ${inspectEnumValues(otherValues)}) - two enum attributes compare only when they declare the same values in the same order`,
    );
  }
}

// A hint is added where the name is no attribute at all - unknown, or a relationship's.
function validateFilteredName(name, entityType, hint = null) {
  const names = filterableNames(entityType);
  const nameString = Type.atomToString(name);

  if (names.includes(nameString)) {
    return;
  }

  const relationship = Model.own(
    Model.entry(entityType).relationships,
    nameString,
  );

  if (relationship && !relationship.toMany) {
    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(name)} is a relationship in ${entityType} - only attributes can be filtered - filter its reference via :${nameString}_id${hintSuffix(hint)}`,
    );
  }

  if (relationship || Object.hasOwn(Model.inverses(entityType), nameString)) {
    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(name)} is a relationship in ${entityType} - only attributes can be filtered${hintSuffix(hint)}`,
    );
  }

  const derived = derivedRows(entityType, nameString);

  if (derived) {
    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(name)} is a derived field holding ${derivedRowsSpelled(derived)} in ${entityType} - only attributes can be filtered`,
    );
  }

  const known = names.map((known) => `:${known}`).join(", ");

  Interpreter.raiseMisuseError(
    `unknown attribute ${Interpreter.inspect(name)} in ${entityType} - known attributes: ${known}${hintSuffix(hint)}`,
  );
}

// A stored relationship or an inverse - a set of either is included as a to-many, a single
// inverse as a to-one - or a derived field: one holding rows is included as its rows' type, one
// holding a value as its type.
function validateIncludedName(name, entityType, hint = null) {
  const nameString = Type.atomToString(name);
  const entry = Model.entry(entityType);

  const relationship = Object.hasOwn(entry.relationships, nameString)
    ? entry.relationships[nameString]
    : Object.hasOwn(entry.inverses, nameString)
      ? entry.inverses[nameString]
      : null;

  if (relationship) {
    return {
      kind: relationship.toMany ? "to_many" : "to_one",
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      target: relationship.type,
    };
  }

  const derived = Model.derivedField(entityType, nameString);

  if (derived) {
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const declaredType = derived.type;

    return derived.kind === "scalar"
      ? {kind: "derived_value", target: declaredType}
      : {kind: "derived_rows", target: derived.entity};
  }

  if (attributeNames(entityType).includes(nameString)) {
    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(name)} is an attribute in ${entityType} - only relationships and derived fields can be included${hintSuffix(hint)}`,
    );
  }

  const known = relationshipNames(entityType)
    .concat(Object.keys(entry.inverses), Object.keys(entry.derived))
    .sort()
    .map((loadableName) => `:${loadableName}`)
    .join(", ");

  Interpreter.raiseMisuseError(
    `unknown relationship ${Interpreter.inspect(name)} in ${entityType} - known relationships and derived fields: ${known}${hintSuffix(hint)}`,
  );
}

function validateMembershipList(operand, name, operator) {
  if (!Type.isList(operand)) {
    Interpreter.raiseMisuseError(
      `operator :${operator} on attribute ${inspectName(name)} requires a list operand, got: ${Interpreter.inspect(operand)}`,
    );
  }

  if (Type.isEmptyList(operand)) {
    Interpreter.raiseMisuseError(
      `membership list for attribute ${inspectName(name)} must not be empty`,
    );
  }

  for (const value of Type.listItems(operand)) {
    if (Type.isList(value) || Type.isTuple(value) || isStruct(value, "Range")) {
      Interpreter.raiseMisuseError(
        `invalid membership list element ${Interpreter.inspect(value)} for attribute ${inspectName(name)} - membership lists hold plain values`,
      );
    }
  }
}

function validateMembershipRange(range, name, entityType) {
  const type = nameType(entityType, name);

  if (type !== "integer") {
    Interpreter.raiseMisuseError(
      `range ${Interpreter.inspect(range)} requires an integer attribute - attribute ${inspectName(name)} in ${entityType} has type :${type}`,
    );
  }

  if (Type.integerToBigInt(field(range, "step")) !== 1n) {
    Interpreter.raiseMisuseError(
      `stepped range ${Interpreter.inspect(range)} for attribute ${inspectName(name)} is not supported - membership ranges use step 1`,
    );
  }

  if (
    Type.integerToBigInt(field(range, "last")) <
    Type.integerToBigInt(field(range, "first"))
  ) {
    Interpreter.raiseMisuseError(
      `range ${Interpreter.inspect(range)} for attribute ${inspectName(name)} is empty - it would match nothing`,
    );
  }

  validateOperandValue(name, field(range, "first"), entityType);
  validateOperandValue(name, field(range, "last"), entityType);
}

// A derived field holds no reference, so no relationship goes through it - a related row it holds
// is read through the relationships its definition reads.
function validateNotDerivedHop(hop, entityType, reason) {
  if (Object.hasOwn(Model.derived(entityType), Type.atomToString(hop))) {
    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(hop)} is a derived field in ${entityType} - ${reason}`,
    );
  }
}

// What an attribute operand names - another attribute of the row, or a path to one - refused in the
// words a predicate's own name is, quoted as written, a row above's wrapper included.
function validateOperandName(operandName, entityType, hint = null) {
  const name = localName(operandName);

  if (Type.isAtom(name)) {
    validateFilteredName(name, entityType, hint);

    return;
  }

  if (!isPath(name)) {
    Interpreter.raiseMisuseError(
      `invalid attribute operand ${Interpreter.inspect(Type.tuple([Type.atom("attribute"), operandName]))} - an attribute is named by an atom, and a path by a list of two or more atoms`,
    );
  }

  validatePath(name, entityType, hint);
}

// A value compared with a name fits the type of what the name reads, refused where it is written
// rather than where it is run, as on the server: the browser would otherwise unbox it into a value
// that compares as something else, like "yes" against a boolean matching the false rows. An enum's
// value is one of the values it declares, which the refusal lists. Nil is judged by the operator
// taking it. A float takes an integer too, the same number when compared.
function validateOperandValue(name, value, entityType) {
  if (Type.isNil(value)) {
    return;
  }

  const type = nameType(entityType, name);

  if (type === "enum") {
    const declared = subject(entityType, name);
    const values = enumValues(declared.entityType, declared.name);

    // Compared as atoms, as on the server: a label unboxes the module Status.Done and the plain
    // atom :"Status.Done" alike.
    const declaredValue =
      Type.isAtom(value) &&
      values.some(
        (label) =>
          Type.atomToString(Model.boxEnumValue(label)) ===
          Type.atomToString(value),
      );

    if (!declaredValue) {
      Interpreter.raiseMisuseError(
        `${Interpreter.inspect(value)} is not a value of attribute ${inspectName(name)} in ${entityType} - the values are ${inspectEnumValues(values)}`,
      );
    }

    return;
  }

  const fits =
    type === "float"
      ? typeValid(value, "float") || typeValid(value, "integer")
      : typeValid(value, type);

  if (!fits) {
    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(value)} is not a value of attribute ${inspectName(name)} in ${entityType} - the attribute has type :${type}, which takes ${TYPE_VALUES[type]}`,
    );
  }
}

// The types an ordering line can be drawn through: every type but boolean, id and uuid has an order
// to compare by. An enum's is the list it declares, on every tier. A string's is the same derived
// key its ordering uses, which the kernel reads off the row.
function validateOrderableAttribute(name, entityType, operator) {
  if (isDerivedString(entityType, name)) {
    Interpreter.raiseMisuseError(
      `operator :${operator} requires an orderable attribute - ${inspectName(name)} in ${entityType} is a derived string, and a string compares by the sort key stored with it, which a computed string has none of`,
    );
  }

  const type = nameType(entityType, name);

  if (!ORDERABLE_TYPES.includes(type)) {
    Interpreter.raiseMisuseError(
      `operator :${operator} requires an orderable attribute - attribute ${inspectName(name)} in ${entityType} has type :${type}, and boolean, id and uuid attributes have no order to compare by`,
    );
  }
}

// A path is followed hop by hop from the queried type, each hop a to-one relationship of the type
// the hops before it lead to, and its last name is filterable on the type it ends at - so every
// refusal names the type it was asked of, as on the server. A hint is about the name the path
// starts at, so only its first hop takes it.
function validatePath(path, entityType, hint = null) {
  const names = Type.listToArray(path);

  const endType = names
    .slice(0, -1)
    .reduce(
      (type, hop, index) =>
        validatePathHop(hop, type, index === 0 ? hint : null),
      entityType,
    );

  validateFilteredName(names[names.length - 1], endType);
}

// A hint - a forgotten pin the hop's name could also be - follows whichever refusal the hop meets.
function validatePathHop(hop, entityType, hint = null) {
  if (Object.hasOwn(Model.inverses(entityType), Type.atomToString(hop))) {
    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(hop)} is an inverse relationship in ${entityType} - a path in a condition goes through to-one relationships that hold their reference${hintSuffix(hint)}`,
    );
  }

  const relationship = Model.own(
    Model.entry(entityType).relationships,
    Type.atomToString(hop),
  );

  if (relationship && relationship.toMany) {
    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(hop)} is a to-many relationship in ${entityType} - a path in a condition goes through to-one relationships only${hintSuffix(hint)}`,
    );
  }

  if (relationship) {
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    return relationship.type;
  }

  if (attributeNames(entityType).includes(Type.atomToString(hop))) {
    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(hop)} is an attribute in ${entityType} - a path goes through relationships, and only its last name is an attribute${hintSuffix(hint)}`,
    );
  }

  validateNotDerivedHop(
    hop,
    entityType,
    `a path in a condition goes through to-one relationships that hold their reference${hintSuffix(hint)}`,
  );

  const known = relationshipNames(entityType)
    .map((relationshipName) => `:${relationshipName}`)
    .join(", ");

  Interpreter.raiseMisuseError(
    `unknown relationship ${Interpreter.inspect(hop)} in ${entityType} - known relationships: ${known}${hintSuffix(hint)}`,
  );
}

function validateScalarOperand(name, operator, operand, refuseNil = false) {
  const invalid =
    Type.isList(operand) ||
    Type.isTuple(operand) ||
    isStruct(operand, "Range") ||
    (refuseNil && Type.isNil(operand));

  if (invalid) {
    Interpreter.raiseMisuseError(
      `invalid operand ${Interpreter.inspect(operand)} for operator :${operator} on attribute ${inspectName(name)}`,
    );
  }
}

// A search matches text, so it reads a string attribute - its value, or its folded form for a
// loose match.
function validateSearchableAttribute(name, entityType, operator) {
  if (isDerivedString(entityType, name)) {
    Interpreter.raiseMisuseError(
      `operator :${operator} requires a stored string - ${inspectName(name)} in ${entityType} is a derived string, and a search reads the forms stored with a string`,
    );
  }

  const type = nameType(entityType, name);

  if (type !== "string") {
    Interpreter.raiseMisuseError(
      `operator :${operator} requires a string attribute - attribute ${inspectName(name)} in ${entityType} has type :${type}`,
    );
  }
}

// A source follows any relationships and ends at a set - a to-many, an inverse set or a derived
// set - whose type its predicates are about.
function validateSource(hops, entityType) {
  const ownerType = hops
    .slice(0, -1)
    .reduce((type, hop) => validateSourceHop(hop, type), entityType);

  return validateSourceSet(hops[hops.length - 1], ownerType);
}

// A source follows any relationship to its set - a to-one, a to-many or an inverse of either kind.
// A set before the last link reads as the rows every path reaches.
function validateSourceHop(hop, entityType) {
  const hopString = Type.atomToString(hop);
  const inverses = Model.inverses(entityType);
  const relationships = Model.relationships(entityType);

  if (Object.hasOwn(inverses, hopString)) {
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    return inverses[hopString].type;
  }

  if (Object.hasOwn(relationships, hopString)) {
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    return relationships[hopString].type;
  }

  validateNotDerivedHop(
    hop,
    entityType,
    "a quantifier's source goes through relationships, with a derived set only at its end",
  );

  raiseUnknownSourceName(hop, entityType);
}

function validateSourceSet(name, entityType) {
  const nameString = Type.atomToString(name);
  const inverses = Model.inverses(entityType);

  if (Object.hasOwn(inverses, nameString)) {
    if (inverses[nameString].toMany) {
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      return inverses[nameString].type;
    }

    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(name)} is an inverse relationship holding one row in ${entityType} - any, none and all ask about the rows of a to-many relationship`,
    );
  }

  const relationship = Model.own(Model.relationships(entityType), nameString);

  if (relationship && relationship.toMany) {
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    return relationship.type;
  }

  if (relationship) {
    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(name)} is a to-one relationship in ${entityType} - any, none and all ask about the rows of a to-many relationship - compare the related row through a path: ${nameString}.<attribute>`,
    );
  }

  const derivedTarget = derivedSetTarget(
    name,
    entityType,
    "any, none and all ask about the rows of a set",
  );

  if (derivedTarget) {
    return derivedTarget;
  }

  raiseUnknownSourceName(name, entityType);
}

function validateAmount(amount, stage) {
  if (
    Type.isInteger(amount) &&
    (stage === "increment" || Type.integerToNumber(amount) > 0)
  ) {
    return;
  }

  Interpreter.raiseMisuseError(
    stage === "increment"
      ? `increment takes an integer amount, got: ${Interpreter.inspect(amount)}`
      : `decrement takes a positive integer amount, got: ${Interpreter.inspect(amount)}`,
  );
}

function validateDeltaName(name, entityType, stage) {
  const counters = counterAttributeNames(entityType);
  const named = Type.isAtom(name) ? Type.atomToString(name) : null;

  if (named !== null && counters.includes(named)) {
    return;
  }

  const spelled = Interpreter.inspect(name);

  if (named !== null && integerNames(entityType).includes(named)) {
    Interpreter.raiseMisuseError(
      `${spelled} in ${entityType} is optional and can hold nil - ${stage} moves attributes that always hold a number - declare it without optional: true, with a default`,
    );
  }

  if (named !== null && systemAttributeNames(entityType).includes(named)) {
    Interpreter.raiseMisuseError(
      `${spelled} is a system attribute of ${entityType} - it is managed automatically and can't be moved`,
    );
  }

  if (named !== null && attributeNames(entityType).includes(named)) {
    Interpreter.raiseMisuseError(
      `${spelled} is a :${attributeType(entityType, named)} attribute of ${entityType} - ${stage} moves integer attributes only`,
    );
  }

  if (named !== null && relationshipNames(entityType).includes(named)) {
    Interpreter.raiseMisuseError(
      `${spelled} is a relationship in ${entityType} - ${stage} moves integer attributes only`,
    );
  }

  if (named !== null && Object.hasOwn(Model.derived(entityType), named)) {
    Interpreter.raiseMisuseError(
      Model.derivedReadOnlyMessage(entityType, named),
    );
  }

  const known = counters.map((counter) => `:${counter}`).join(", ");

  Interpreter.raiseMisuseError(
    `unknown attribute ${spelled} in ${entityType} - known counters: ${known}`,
  );
}

function validateEdgeRelationshipName(name, entityType, stage) {
  const toManyNames = toManyRelationshipNames(entityType);
  const named = Type.isAtom(name) ? Type.atomToString(name) : null;

  if (named !== null && toManyNames.includes(named)) {
    return;
  }

  const spelled = Interpreter.inspect(name);

  if (named !== null && Object.hasOwn(Model.inverses(entityType), named)) {
    Interpreter.raiseMisuseError(
      `${spelled} is an inverse relationship in ${entityType} - it reads ${Model.describeInverse(entityType, named)}, so ${inverseWriteFix(entityType, named, stage)}`,
    );
  }

  // Before the relationships, so that one the framework sets isn't answered with advice to set its
  // reference, which the update refuses too.
  if (
    named !== null &&
    Model.entry(entityType).frameworkFields.includes(named)
  ) {
    Interpreter.raiseMisuseError(
      Model.frameworkFieldUpdateMessage(entityType, named),
    );
  }

  if (named !== null && toOneRelationshipNames(entityType).includes(named)) {
    Interpreter.raiseMisuseError(
      `${spelled} is a to-one relationship in ${entityType} - only to-many relationships hold edges - set its reference via put_attribute(:${named}_id, id)`,
    );
  }

  if (named !== null && attributeNames(entityType).includes(named)) {
    Interpreter.raiseMisuseError(
      `${spelled} is an attribute in ${entityType} - only to-many relationships hold edges - put it via put_attribute`,
    );
  }

  if (named !== null && Object.hasOwn(Model.derived(entityType), named)) {
    Interpreter.raiseMisuseError(
      Model.derivedReadOnlyMessage(entityType, named),
    );
  }

  const known = toManyNames.map((toMany) => `:${toMany}`).join(", ");

  Interpreter.raiseMisuseError(
    `unknown relationship ${spelled} in ${entityType} - known to-many relationships: ${known}`,
  );
}

function validatePutName(name, entityType) {
  const settable = settableNames(entityType);
  const named = Type.isAtom(name) ? Type.atomToString(name) : null;

  if (named !== null && settable.includes(named)) {
    return;
  }

  const spelled = Interpreter.inspect(name);

  // Before the relationships, so that one the framework sets isn't answered with advice to set its
  // reference, which the update refuses too.
  if (
    named !== null &&
    Model.entry(entityType).frameworkFields.includes(named)
  ) {
    Interpreter.raiseMisuseError(
      Model.frameworkFieldUpdateMessage(entityType, named),
    );
  }

  if (named !== null && toOneRelationshipNames(entityType).includes(named)) {
    Interpreter.raiseMisuseError(
      `${spelled} is a relationship in ${entityType} - only attributes can be put - set its reference via :${named}_id`,
    );
  }

  if (named !== null && Object.hasOwn(Model.inverses(entityType), named)) {
    Interpreter.raiseMisuseError(
      `${spelled} is an inverse relationship in ${entityType} - only attributes can be put - it reads ${Model.describeInverse(entityType, named)}, so write that instead`,
    );
  }

  if (named !== null && relationshipNames(entityType).includes(named)) {
    Interpreter.raiseMisuseError(
      `${spelled} is a relationship in ${entityType} - only attributes can be put - add its edges via add_relationship`,
    );
  }

  if (named !== null && systemAttributeNames(entityType).includes(named)) {
    Interpreter.raiseMisuseError(
      `${spelled} is a system attribute of ${entityType} - it is managed automatically and can't be put`,
    );
  }

  if (named !== null && Object.hasOwn(Model.derived(entityType), named)) {
    Interpreter.raiseMisuseError(
      Model.derivedReadOnlyMessage(entityType, named),
    );
  }

  const known = settable.map((settableName) => `:${settableName}`).join(", ");

  Interpreter.raiseMisuseError(
    `unknown attribute ${spelled} in ${entityType} - known attributes: ${known}`,
  );
}

// A set, stored or inverse, is read in the order its declaration names when the include sets none,
// as the server normalizes it. The build bakes that order already spelled the way a term spells
// one, on every to-many and every inverse.
function withDeclaredOrder(subTerm, entityType, name) {
  if (subTerm.sort.length > 0) {
    return subTerm;
  }

  const declared = declaredOrder(entityType, name);

  return declared.length > 0 ? {...subTerm, sort: declared} : subTerm;
}

// Every set-returning shape gets a total order, since two rows the ordering does not tell apart
// would otherwise come back in whatever order the rows happen to sit in. A count is order-blind,
// and a to-one embeds a single entity, so neither takes one.

const addRelationship = (entity, relationshipName, target) =>
  putRelationshipOp(
    entity,
    relationshipName,
    target,
    "add",
    "add_relationship",
  );

const count = (query) => setCardinality(query, "count");

const decrement = (entity, name, amount) =>
  putDelta(entity, name, amount, -1, "decrement");

const deleteRelationship = (entity, relationshipName, target) =>
  putRelationshipOp(
    entity,
    relationshipName,
    target,
    "delete",
    "delete_relationship",
  );

const filter2 = (query, predicates) => filter3(query, predicates, Type.list());

// The hints say what the query macros saw where the predicates were written, which a refusal of
// a name can name instead. They never reach the term.
const filter3 = (query, predicates, hints) => {
  const term = toTerm(query);

  if (!isPredicateList(predicates)) {
    Interpreter.raiseMisuseError(
      `filter predicates must be a list of name and value pairs - a name being an attribute or a path - got: ${Interpreter.inspect(predicates)}`,
    );
  }

  // A filter means the same rows whoever asks, and the read policy is what narrows them to each
  // user, so the actor leaf is refused wherever it sits, before anything judges what it is
  // compared with.
  if (holdsActorLeaf(predicates)) {
    Interpreter.raiseMisuseError(
      `a filter can't name the acting user - only a policy condition can, got: ${Interpreter.inspect(predicates)} - to filter by a user's id, pin a variable holding it: ^user_id`,
    );
  }

  const clauses = Array.from(Type.listItems(predicates), (pair) =>
    entryClauses(pair, [term.entity], hints),
  ).flat();

  return {...term, filter: [...term.filter, ...clauses]};
};

const include2 = (query, spec) => include3(query, spec, Type.list());

// The hints are filter/3's, about the names the spec was written with - only its own, since a
// nested spec is pinned whole or built from paths, neither of which the macros leave hints for.
const include3 = (query, spec, hints) => {
  if (Type.isAtom(spec)) {
    return includeOne(query, spec, null, hints);
  }

  if (Type.isList(spec)) {
    if (Type.isEmptyList(spec)) {
      Interpreter.raiseMisuseError("include spec must not be empty");
    }

    let term = toTerm(query);

    for (const entry of Type.listItems(spec)) {
      term = includeSpecEntry(term, entry, hints);
    }

    return term;
  }

  Interpreter.raiseMisuseError(
    `include spec must be a relationship name or a shape list, got: ${Interpreter.inspect(spec)}`,
  );
};

const increment = (entity, name, amount) =>
  putDelta(entity, name, amount, 1, "increment");

// The canonical form of a query - what the kernel runs literally.
const normalize = (query) => normalizedTerm(toTerm(query));

const one = (query) => setCardinality(query, "one");

// A pinned value is only ever a value, never a tuple the stages read as notation of their own.
const pinnedValue = (value) => {
  if (Type.isTuple(value)) {
    Interpreter.raiseMisuseError(
      `a pinned value can't be a tuple, got: ${Interpreter.inspect(value)} - to compare with another attribute, write its name without the pin`,
    );
  }

  return value;
};

const putAttribute2 = (entity, values) => {
  const entityType = entityTypeOf(entity, "put_attribute");
  const pairs = putPairs(values, "put_attribute");

  for (const [name] of pairs) {
    validatePutName(name, entityType);
  }

  return putAttributes(entity, pairs);
};

const putAttribute3 = (entity, name, value) =>
  putAttribute2(entity, Type.list([Type.tuple([name, value])]));

const skip = (query, value) => setViewBound(query, "skip", value);

const sort2 = (query, spec) => sort3(query, spec, Type.list());

// The hints are filter/3's, about the names the spec was written with.
const sort3 = (query, spec, hints) => {
  const term = toTerm(query);

  return {...term, sort: orderEntries(spec, term.entity, hints)};
};

const take = (query, value) => setViewBound(query, "take", value);

// Both forms the server accepts - an entity struct and a query - are refused here, in the wire's
// own words. Trust is the SERVER's authority: a batch carries no claim at all, and a read
// claiming it would be asking this client's copy of the data to answer past the policies that
// decided what it holds. A helper reaching for it learns at its own line that it is server code.
const trust = (_subject) => {
  Interpreter.raiseMisuseError(
    "trust is the server's authority - a client cannot claim it",
  );
};

export {
  addRelationship as "add_relationship/3",
  count as "count/1",
  decrement as "decrement/3",
  deleteRelationship as "delete_relationship/3",
  filter2 as "filter/2",
  filter3 as "filter/3",
  include2 as "include/2",
  include3 as "include/3",
  increment as "increment/3",
  normalize as "normalize/1",
  one as "one/1",
  pinnedValue as "pinned_value/1",
  putAttribute2 as "put_attribute/2",
  putAttribute3 as "put_attribute/3",
  skip as "skip/2",
  sort2 as "sort/2",
  sort3 as "sort/3",
  take as "take/2",
  trust as "trust/1",
};
