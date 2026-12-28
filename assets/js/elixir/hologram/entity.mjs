"use strict";

import Bitstring from "../../bitstring.mjs";
import Calendar from "../../calendar.mjs";
import Interpreter from "../../interpreter.mjs";
import Model from "../../model.mjs";
import StringOrder from "../../string_order.mjs";
import Type from "../../type.mjs";
import Utils from "../../utils.mjs";

// Hologram.Entity's construction half, hand-written for the client for the reason the query
// stages are: the original asks the entity module for its declarations, and entity modules ship
// no reflection to the client - while the same declarations are baked into the bundle as the
// model, which this reads instead.
//
// What it answers is what the server answers, in the same words: every refusal below mirrors one
// in Hologram.Entity, and the tests are the Elixir ones case for case.
//
// Two deliberate differences:
//
// - In misuse: the original folds its values through Map.new/1, so handing it something that is
// neither a map nor a keyword list raises Protocol.UndefinedError. Rebuilding that exception here
// would say more about Enumerable than about entities, so the refusal below names what a caller may
// pass instead.
//
// - In server-only attributes: one nobody set holds the ServerOnly sentinel here, as in a row from
// the server, where the original fills in its default or nil. The model carries no default of one,
// and the sentinel stands whether or not it declares one, so a client can't tell which do. The
// server fills the default in when it makes the row. Nor does the model carry its constraints, so
// validation passes over it here, and the server alone judges its value.

// The name every entity field carrying the framework's own state is spelled with. It is settable
// like any other field, which is what struct!/2 does with it, rather than being one of the
// declarations the model describes.
const METADATA_FIELD = "__meta__";

const ROLE_GRANT = "Hologram.Auth.RoleGrant";

// The field names entityFieldNames() worked out, by the type's model entry, which new rules replace.
const FIELD_NAMES = new WeakMap();

// The fields typeValid reads of each temporal struct.
const DATE_FIELDS = ["calendar", "day", "month", "year"];

const TIME_FIELDS = ["calendar", "hour", "microsecond", "minute", "second"];

const DATETIME_FIELDS = [
  ...DATE_FIELDS,
  "hour",
  "microsecond",
  "minute",
  "second",
  "std_offset",
  "utc_offset",
];

// The keys the server's :datetime clause head and the storable check's head name together, which
// datetimeServerMayAccept mirrors.
const DATETIME_HEAD_FIELDS = [
  ...DATE_FIELDS,
  "hour",
  "microsecond",
  "minute",
  "second",
  "std_offset",
  "utc_offset",
];

function attributeValue(entry, given, name) {
  if (given.has(name)) {
    return given.get(name);
  }

  if (name === "id") {
    return Elixir_Hologram_Entity["generate_id/0"]();
  }

  if (entry.serverOnly.has(name)) {
    return Model.serverOnly(name);
  }

  return Model.own(entry.defaults, name) ?? Type.nil();
}

// The struct as Model.box builds one for a row, in the same field order, so a row constructed
// here and a row that arrived read alike: the type, the framework's own state, every declared
// and system attribute, per relationship its reference field and the sentinel saying nobody
// asked for it, and per inverse and derived field the sentinel alone.
function buildStruct(entityType, entry, pairs) {
  const given = new Map(pairs);

  const data = [
    [Type.atom("__struct__"), entityType],
    [
      Type.atom(METADATA_FIELD),
      given.get(METADATA_FIELD) ?? Model.emptyMetadata(),
    ],
  ];

  for (const name of Object.keys(entry.attributes)) {
    data.push([Type.atom(name), attributeValue(entry, given, name)]);
  }

  data.push(...Model.absentActor(entry));

  for (const [name, relationship] of Object.entries(entry.relationships)) {
    if (!relationship.toMany) {
      const referenceField = referenceFieldName(name);

      data.push([
        Type.atom(referenceField),
        given.get(referenceField) ?? Type.nil(),
      ]);
    }

    data.push([Type.atom(name), Model.notIncluded(name)]);
  }

  for (const name of [
    ...Object.keys(entry.inverses),
    ...Object.keys(entry.derived),
  ]) {
    data.push([Type.atom(name), Model.notIncluded(name)]);
  }

  return Type.map(data);
}

// A map or a keyword list folded to [name, value] pairs the way Map.new/1 folds either - a name
// written twice keeps the value written last, which is what building the map from them does.
function fieldPairs(values) {
  if (Type.isMap(values)) {
    return Type.mapEntries(values).map(([key, value]) => [
      Type.atomToString(key),
      value,
    ]);
  }

  if (Type.isProperList(values)) {
    return Array.from(Type.listItems(values), (pair) => {
      const [key, value] = Type.tupleToArray(pair);

      return [Type.atomToString(key), value];
    });
  }

  Interpreter.raiseMisuseError(
    `${Interpreter.inspect(values)} is not a map or a keyword list of entity field values`,
  );
}

function newEntity(entityType, values) {
  const pairs = fieldPairs(values);
  const type = Interpreter.moduleExName(entityType);

  // Refused before the model is asked, as the server refuses it before reading any declaration:
  // a grant is written through grant_role/revoke_role and nowhere else.
  if (type === ROLE_GRANT) {
    Interpreter.raiseMisuseError(
      "role grants are written only through grant_role/revoke_role",
    );
  }

  const entry = Model.entry(type);

  refuseDerivedAssignment(entry, type, pairs);
  refuseFrameworkField(entry, type, pairs);
  refuseRelationshipAssignment(entry, type, pairs);
  refuseUnknownField(entry, pairs, values);

  return buildStruct(entityType, entry, pairs);
}

function referenceFieldName(relationshipName) {
  return `${relationshipName}_id`;
}

// A derived field is computed from its definition, so nothing assigns one - asked about first, the
// order the server's own check runs in.
function refuseDerivedAssignment(entry, type, pairs) {
  const given = new Map(pairs);
  const name = Object.keys(entry.derived).find((each) => given.has(each));

  if (name) {
    Interpreter.raiseMisuseError(Model.derivedReadOnlyMessage(type, name));
  }
}

// A job is enqueued as queued, by whoever is acting, and what happens to it afterwards is the
// worker's to record - so the fields carrying that are refused by name. The names are walked in the
// order the model lists them, which is the order the server's own search walks, so a construction
// naming two of them is refused for the same one on both tiers. Asked about before the
// relationships, so that a relationship the framework sets isn't answered with advice to set its
// reference, which is refused too.
function refuseFrameworkField(entry, type, pairs) {
  const given = new Map(pairs);
  const name = entry.frameworkFields.find((each) => given.has(each));

  if (name) {
    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(Type.atom(name))} of ${type} is set by the framework - a job is enqueued as queued, and the worker records the rest`,
    );
  }
}

// An inverse is asked about first, the order the server's own check runs in, so a construction
// naming both kinds is refused for the same one on both tiers.
function refuseRelationshipAssignment(entry, type, pairs) {
  const given = new Map(pairs);
  const inverseName = Object.keys(entry.inverses).find((each) =>
    given.has(each),
  );

  if (inverseName) {
    Interpreter.raiseMisuseError(
      `relationship ${Interpreter.inspect(Type.atom(inverseName))} of ${type} cannot be assigned at construction - it is an inverse that reads ${Model.describeInverse(type, inverseName)}, so write that instead`,
    );
  }

  const name = Object.keys(entry.relationships).find((each) => given.has(each));

  if (name) {
    Interpreter.raiseMisuseError(
      `relationship ${Interpreter.inspect(Type.atom(name))} of ${type} cannot be assigned at construction - set a to-one reference via the :${name}_id field, to-many edges via add_relationship`,
    );
  }
}

// What struct!/2 refuses on the server, with the reason it raises: a key that is no field of the
// struct, whatever its type. The server folds the values into a map first, so of several unknown
// keys the one the map's order puts first is named, not the one written first.
// Relationship names are fields and are refused above instead, with the message that teaches the
// reference field to use.
function refuseUnknownField(entry, pairs, values) {
  const referenceFields = Object.entries(entry.relationships)
    .filter(([_name, relationship]) => !relationship.toMany)
    .map(([name]) => referenceFieldName(name));

  const settable = new Set([
    METADATA_FIELD,
    ...Object.keys(entry.attributes),
    ...referenceFields,
  ]);

  if (pairs.every(([name]) => settable.has(name))) {
    return;
  }

  const map = Type.isMap(values)
    ? values
    : Type.map(
        Array.from(Type.listItems(values), (pair) => Type.tupleToArray(pair)),
      );

  const unknown = Type.mapKeys(map).find(
    (key) => !settable.has(Type.atomText(key)),
  );

  Interpreter.raiseFramelessError(["badkey", unknown]);
}

function attributeDataErrors(entry, data, name, attributeType) {
  if (entry.serverOnly.has(name)) {
    return [];
  }

  const optional = optionalAttribute(entry, name);

  if (!data.has(name)) {
    return optional ? [] : [errorTuple(name, Type.atom("required"))];
  }

  const value = data.get(name);

  if (Type.isNil(value)) {
    return optional ? [] : [errorTuple(name, Type.atom("required"))];
  }

  return valueErrors(entry, name, value, attributeType);
}

function changeErrors(entry, name, value, attributeType) {
  if (entry.serverOnly.has(name)) {
    return [];
  }

  if (Type.isNil(value)) {
    return optionalAttribute(entry, name)
      ? []
      : [errorTuple(name, Type.atom("required"))];
  }

  return valueErrors(entry, name, value, attributeType);
}

// The attributes a type DECLARES, which is what validation judges - the system ones the model
// bakes beside them are the framework's to fill, which is what __attributes__/0 does on the server
// by simply not holding them.
function declaredAttributes(entry) {
  return Object.entries(entry.attributes).filter(
    ([name]) => !Model.systemAttributes.includes(name),
  );
}

function constraintErrors(entry, name, value, attributeType) {
  const constraints = Model.own(entry.constraints, name) ?? {};

  return [
    ...boundErrors(name, value, attributeType, constraints, "min"),
    ...boundErrors(name, value, attributeType, constraints, "max"),
    ...inErrors(name, value, constraints),
    ...lengthErrors(name, value, constraints),
    ...formatErrors(name, value, constraints),
    ...uniqueBytesErrors(name, value, attributeType, constraints),
  ];
}

// A minimum is satisfied when the bound comes no later than the value, a maximum when the value
// comes no later than the bound - one comparison read from both ends, as the server reads it.
function boundErrors(name, value, attributeType, constraints, key) {
  if (!(key in constraints)) {
    return [];
  }

  const bound = constraints[key];

  const satisfied =
    key === "min"
      ? compareValues(bound, value, attributeType) <= 0
      : compareValues(value, bound, attributeType) <= 0;

  return satisfied
    ? []
    : [errorTuple(name, Type.tuple([Type.atom(key), bound]))];
}

// A temporal struct has no single number to put in order, so each answers a list of parts
// compared left to right. A type missing from here is compared by its plain value, which for a
// struct is undefined - every comparison would then answer equal and every bound would pass.
const TEMPORAL_KEYS = {date: dateKey, datetime: datetimeKey, time: timeKey};

function compareValues(left, right, attributeType) {
  const temporalKey = TEMPORAL_KEYS[attributeType];

  if (temporalKey) {
    return compareKeys(temporalKey(left), temporalKey(right));
  }

  // Compared with the ordering operators alone, never with ===, so that a BigInt and a Number
  // compare by their value: a float attribute takes an integer bound beside a float one, so an
  // integer past 2^53 reaches here as a BigInt beside a float's Number, and 2n ** 53n === 2 ** 53
  // is false.
  const leftValue = Type.numberValue(left);
  const rightValue = Type.numberValue(right);

  if (leftValue < rightValue) {
    return -1;
  }

  return leftValue > rightValue ? 1 : 0;
}

function compareKeys(left, right) {
  for (const [index, part] of left.entries()) {
    if (part !== right[index]) {
      return part < right[index] ? -1 : 1;
    }
  }

  return 0;
}

function dateKey(value) {
  return ["year", "month", "day"].map((name) =>
    Type.integerToNumber(structField(value, name)),
  );
}

// The instant the struct names, as DateTime.compare reads it: the wall clock moved back by the
// offsets the struct carries, and the microsecond amount beside it. Built through setUTCFullYear
// rather than Date.UTC, which maps years 0 to 99 into the 1900s.
function datetimeKey(value) {
  const part = (name) => Type.integerToNumber(structField(value, name));

  const date = new Date(0);
  date.setUTCFullYear(part("year"), part("month") - 1, part("day"));
  date.setUTCHours(part("hour"), part("minute"), part("second"), 0);

  const offset = part("utc_offset") + part("std_offset");
  const microsecond = Type.integerToNumber(
    Type.tupleGet(structField(value, "microsecond"), 0),
  );

  return [date.getTime() / 1000 - offset, microsecond];
}

// The clock the struct names, as Time.compare reads it: the second of the day and the microsecond
// amount beside it. No date to fold in and no zone to move by, which is the whole difference
// between a time of day and the instant above.
function timeKey(value) {
  const part = (name) => Type.integerToNumber(structField(value, name));
  const microsecond = Type.integerToNumber(
    Type.tupleGet(structField(value, "microsecond"), 0),
  );

  return [
    part("hour") * 3600 + part("minute") * 60 + part("second"),
    microsecond,
  ];
}

// A struct's integer field as a plain number, the way the ordering keys above read one.
function fieldNumber(struct, name) {
  return Type.integerToNumber(structField(struct, name));
}

// The is_integer half of Calendar.ISO's own guards, asked of the BOXED term rather than of the
// number it converts to. Number() erases the difference: a %Date{month: 6.0} would satisfy
// Number.isInteger while the server's is_integer/1 refuses it, and the two tiers would then
// disagree about the very value this check exists for. A struct literal can hold any term, so a
// float, a string or an atom all arrive here.
function integerFields(struct, names) {
  return names.every((name) => Type.isInteger(structField(struct, name)));
}

// The two halves, each asked of whichever struct carries those field names - a Date and a DateTime
// answer the first, a Time and a DateTime the second, which is what makes an instant both. The
// range rules themselves live in calendar.mjs, shared with Model's box helpers; the type half stays
// here, because only the boxed term knows whether it is an integer.
function validDateFields(struct) {
  return (
    integerFields(struct, ["year", "month", "day"]) &&
    Calendar.validDate(
      fieldNumber(struct, "year"),
      fieldNumber(struct, "month"),
      fieldNumber(struct, "day"),
    )
  );
}

// Whether the struct's own calendar is ISO, the only one this client can read: a temporal value
// reaches the wire by its fields, so one in another calendar would be sent as a different value.
function isoCalendar(struct) {
  const calendar = structField(struct, "calendar");

  return (
    Type.isAlias(calendar) &&
    Interpreter.moduleExName(calendar) === "Calendar.ISO"
  );
}

// Only ISO dates, and only the days a date column holds. Asked after validDateFields, so every
// field is a boxed integer.
function storableDateFields(struct) {
  return (
    isoCalendar(struct) &&
    Calendar.storableDate(
      Type.integerToBigInt(structField(struct, "year")),
      Type.integerToBigInt(structField(struct, "month")),
      Type.integerToBigInt(structField(struct, "day")),
    )
  );
}

// The instant the struct names, moved by its offsets, as the server judges it. A struct literal can
// hold anything in the offsets, and one that isn't an integer names no instant. Asked after the
// date and time checks, so the other fields are boxed integers.
//
// Stricter than the server in one way: a DateTime in another calendar is refused here, where the
// server converts it, because this client would spell its fields as if they were ISO and send a
// different instant.
function storableDateTimeFields(struct) {
  const utcOffset = structField(struct, "utc_offset");
  const stdOffset = structField(struct, "std_offset");

  if (
    !isoCalendar(struct) ||
    !safeOffset(utcOffset) ||
    !safeOffset(stdOffset)
  ) {
    return false;
  }

  return Calendar.storableDateTime(
    Type.integerToBigInt(structField(struct, "year")),
    Type.integerToBigInt(structField(struct, "month")),
    Type.integerToBigInt(structField(struct, "day")),
    Type.integerToBigInt(structField(struct, "hour")),
    Type.integerToBigInt(structField(struct, "minute")),
    Type.integerToBigInt(structField(struct, "second")),
    Type.integerToBigInt(utcOffset) + Type.integerToBigInt(stdOffset),
  );
}

// An offset the wire spelling can add up exactly, which it does in Numbers. No real zone is near
// this, so only a hand-built struct is refused.
function safeOffset(term) {
  return (
    Type.isInteger(term) &&
    Type.integerToBigInt(term) >= BigInt(Number.MIN_SAFE_INTEGER) &&
    Type.integerToBigInt(term) <= BigInt(Number.MAX_SAFE_INTEGER)
  );
}

function validTimeFields(struct) {
  const microsecond = structField(struct, "microsecond");

  // The server's clause head destructures this as {amount, precision}, so a microsecond that is
  // not a pair falls through to its catch-all - the same answer this shortcut gives.
  if (!Type.isTuple(microsecond) || Type.tupleSize(microsecond) !== 2) {
    return false;
  }

  const [amount, precision] = Type.tupleToArray(microsecond);

  return (
    integerFields(struct, ["hour", "minute", "second"]) &&
    Type.isInteger(amount) &&
    Type.isInteger(precision) &&
    Calendar.validTime(
      fieldNumber(struct, "hour"),
      fieldNumber(struct, "minute"),
      fieldNumber(struct, "second"),
      Type.integerToNumber(amount),
      Type.integerToNumber(precision),
    )
  );
}

function errorTuple(name, reason) {
  return Type.tuple([Type.atom(name), reason]);
}

function formatErrors(name, value, constraints) {
  if (!("format" in constraints)) {
    return [];
  }

  const regex = constraints.format;

  const result = Interpreter.moduleProxy("re")["run/3"](
    value,
    structField(regex, "re_pattern"),
    Type.list([Type.tuple([Type.atom("capture"), Type.atom("none")])]),
  );

  return Type.isAtom(result) && Type.atomToString(result) === "match"
    ? []
    : [errorTuple(name, Type.tuple([Type.atom("format"), regex]))];
}

// Inclusive at both ends and stepped, which is what Range.member? answers: 0..100//5 admits 5 and
// refuses 7, and a range counting down runs from its first toward its last.
function inErrors(name, value, constraints) {
  if (!("in" in constraints)) {
    return [];
  }

  const range = constraints.in;
  const first = Type.integerToBigInt(structField(range, "first"));
  const last = Type.integerToBigInt(structField(range, "last"));
  const step = Type.integerToBigInt(structField(range, "step"));
  const integer = Type.integerToBigInt(value);

  const withinEnds =
    step > 0n
      ? integer >= first && integer <= last
      : integer <= first && integer >= last;

  const onStep = (integer - first) % step === 0n;

  return withinEnds && onStep
    ? []
    : [errorTuple(name, Type.tuple([Type.atom("in"), range]))];
}

// Counted in CODE POINTS, which is what String.codepoints |> length counts and what Postgres
// counts for varchar(n) - not in the UTF-16 units a JavaScript string reports as its length.
function lengthErrors(name, value, constraints) {
  const keys = ["length", "min_length", "max_length"].filter(
    (key) => key in constraints,
  );

  if (keys.length === 0) {
    return [];
  }

  const count = [...Bitstring.toText(value)].length;

  return keys.flatMap((key) =>
    lengthSatisfied(count, key, constraints[key])
      ? []
      : [
          errorTuple(
            name,
            Type.tuple([Type.atom(key), Type.integer(constraints[key])]),
          ),
        ],
  );
}

function lengthSatisfied(count, key, bound) {
  switch (key) {
    case "length":
      return count === bound;

    case "min_length":
      return count >= bound;

    default:
      return count <= bound;
  }
}

function hasField(struct, name) {
  return Type.mapHas(struct, Type.atom(name));
}

// A struct with a field dropped is no value of its type. The server's clause head doesn't match
// it and answers false, where reading the field here would throw.
function hasFields(struct, names) {
  return names.every((name) => hasField(struct, name));
}

function structField(struct, name) {
  return Type.mapGet(struct, Type.atom(name));
}

// The bound belongs to the INDEX rather than to the type, so only a string under a unique index
// carries it, and it is counted in bytes rather than in characters because that is what the index
// stores. The server works the bound out - a unique string has a whole index entry, the strings of
// a compound key share one - and bakes it into the constraints as max_bytes.
function uniqueBytesErrors(name, value, attributeType, constraints) {
  if (attributeType !== "string" || constraints.max_bytes === undefined) {
    return [];
  }

  return Bitstring.toBytes(value).length > constraints.max_bytes
    ? [
        errorTuple(
          name,
          Type.tuple([
            Type.atom("max_bytes"),
            Type.integer(constraints.max_bytes),
          ]),
        ),
      ]
    : [];
}

// The pairs a violation map is built from, sorted the way Elixir sorts the {name, reason} tuples
// they are - so an atom reason comes before a tuple one and names come in their own order,
// without this side spelling out a rule that already exists.
function groupErrors(errors) {
  if (errors.length === 0) {
    return Type.atom("ok");
  }

  const sorted = [...errors].sort(Interpreter.compareTerms);
  const grouped = new Map();

  for (const error of sorted) {
    const [nameAtom, reason] = Type.tupleToArray(error);
    const name = Type.atomToString(nameAtom);
    const reasons = grouped.get(name) ?? [];

    grouped.set(name, [...reasons, reason]);
  }

  const violations = [...grouped].map(([name, reasons]) => [
    Type.atom(name),
    Type.list(reasons),
  ]);

  return Type.tuple([Type.atom("error"), Type.map(violations)]);
}

function optionalAttribute(entry, name) {
  return entry.constraints[name]?.optional === true;
}

// A to-one relationship is followed through a reference field holding an entity id, and that
// field is judged beside the attributes. A to-many has no field on the row to judge.
function referenceDefinitions(entry) {
  return Object.entries(entry.relationships)
    .filter(([_name, relationship]) => !relationship.toMany)
    .map(([name, relationship]) => [
      referenceFieldName(name),
      relationship.optional === true,
    ]);
}

function referenceErrors(data, field, optional) {
  if (!data.has(field) || Type.isNil(data.get(field))) {
    return optional ? [] : [errorTuple(field, Type.atom("required"))];
  }

  return referenceValueErrors(field, data.get(field));
}

function referenceValueErrors(field, value) {
  return idValue(value)
    ? []
    : [errorTuple(field, Type.tuple([Type.atom("type"), Type.atom("id")]))];
}

// An entity id, 22 base62 characters, as on the server: the framework writes ids that way and
// both tiers compare them as strings, so any other spelling would match on one tier only.
function idValue(value) {
  return Type.isBinary(value) && Utils.isEntityId(Bitstring.toText(value));
}

// Only the canonical lowercase 8-4-4-4-12 spelling, as on the server, for the same reason.
function uuidValue(value) {
  if (!Type.isBinary(value)) {
    return false;
  }

  return /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(
    Bitstring.toText(value),
  );
}

function validateChanges(entityType, changes) {
  const type = Interpreter.moduleExName(entityType);
  const entry = Model.entry(type);

  const attributeTypes = new Map(declaredAttributes(entry));
  const references = new Map(referenceDefinitions(entry));

  const errors = fieldPairs(changes).flatMap(([name, value]) => {
    if (attributeTypes.has(name)) {
      return changeErrors(entry, name, value, attributeTypes.get(name));
    }

    if (references.has(name)) {
      return Type.isNil(value)
        ? references.get(name)
          ? []
          : [errorTuple(name, Type.atom("required"))]
        : referenceValueErrors(name, value);
    }

    return [errorTuple(name, Type.atom("unknown"))];
  });

  return groupErrors(errors);
}

function validateEntity(entity) {
  if (!Type.isMap(entity) || !hasField(entity, "__struct__")) {
    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(entity)} is not an entity struct`,
    );
  }

  const entityType = structField(entity, "__struct__");
  const entry = Model.entry(Interpreter.moduleExName(entityType));

  // What Map.take leaves on the server: the declared attributes and the to-one reference fields,
  // and nothing else - so a system attribute, a relationship and __meta__ are never judged, and
  // an undeclared name cannot be present to be reported.
  // A field the struct does not carry stays OUT of the data rather than being read as undefined,
  // which is what Map.take does with a key the struct lacks - and it is what lets the checks
  // report such a field as required, the way the server reports it, instead of crashing on a
  // read. A struct built by new/2 or boxed from a row carries every field, so this is the shape
  // an app arrives at by dropping one.
  const data = new Map();

  for (const [name] of declaredAttributes(entry)) {
    if (hasField(entity, name)) {
      data.set(name, structField(entity, name));
    }
  }

  for (const [field] of referenceDefinitions(entry)) {
    if (hasField(entity, field)) {
      data.set(field, structField(entity, field));
    }
  }

  const attributeErrors = declaredAttributes(entry).flatMap(([name, type]) =>
    attributeDataErrors(entry, data, name, type),
  );

  const referenceDataErrors = referenceDefinitions(entry).flatMap(
    ([field, optional]) => referenceErrors(data, field, optional),
  );

  return groupErrors([...attributeErrors, ...referenceDataErrors]);
}

function valueErrors(entry, name, value, attributeType) {
  if (attributeType === "enum") {
    return enumErrors(entry, name, value);
  }

  if (!typeValid(value, attributeType)) {
    return [
      errorTuple(
        name,
        Type.tuple([Type.atom("type"), Type.atom(attributeType)]),
      ),
    ];
  }

  return constraintErrors(entry, name, value, attributeType);
}

function enumErrors(entry, name, value) {
  const declared = entry.enumValues[name];

  if (Type.isAtom(value) && declared.includes(Model.unbox(value, "enum"))) {
    return [];
  }

  return [
    errorTuple(
      name,
      Type.tuple([
        Type.atom("values"),
        Type.list(declared.map((label) => Model.boxEnumValue(label))),
      ]),
    ),
  ];
}

// Whether the server's :datetime type check can accept the value, by what its calendar answers and
// the instant it names: the twin of the :datetime clause head of Validator.attribute_value_valid?/3
// and of the head of Codec.storable_datetime?/1, which takes integer offsets. Past both, only the
// struct's own calendar and the instant decide. The zone isn't named by either, so a struct with it
// dropped still gets this far.
export function datetimeServerMayAccept(value) {
  if (
    !Type.isStruct(value, "DateTime") ||
    !hasFields(value, DATETIME_HEAD_FIELDS)
  ) {
    return false;
  }

  const microsecond = structField(value, "microsecond");

  return (
    integerFields(value, [
      "year",
      "month",
      "day",
      "hour",
      "minute",
      "second",
      "std_offset",
      "utc_offset",
    ]) &&
    Type.isTuple(microsecond) &&
    Type.tupleSize(microsecond) === 2 &&
    Type.tupleToArray(microsecond).every((term) => Type.isInteger(term))
  );
}

export function typeValid(value, attributeType) {
  switch (attributeType) {
    case "boolean":
      return Type.isBoolean(value);

    case "date":
      return (
        Type.isStruct(value, "Date") &&
        hasFields(value, DATE_FIELDS) &&
        validDateFields(value) &&
        storableDateFields(value)
      );

    // The zone name is deliberately not read: the codec normalizes every instant to UTC through a
    // unix round trip, using the offsets, and the storable check judges the instant they give.
    case "datetime":
      return (
        Type.isStruct(value, "DateTime") &&
        hasFields(value, DATETIME_FIELDS) &&
        validDateFields(value) &&
        validTimeFields(value) &&
        storableDateTimeFields(value)
      );

    // JSON writes a non-finite number as null, so the server would store nothing in its place.
    case "float":
      return Type.isFloat(value) && Number.isFinite(Type.floatToNumber(value));

    case "id":
      return idValue(value);

    // Postgres int8 bounds, which is what an integer attribute is stored in.
    case "integer":
      return (
        Type.isInteger(value) &&
        Type.integerToBigInt(value) >= -9223372036854775808n &&
        Type.integerToBigInt(value) <= 9223372036854775807n
      );

    // A NUL is valid UTF-8, and a PostgreSQL text column can't hold it.
    case "string":
      return (
        Type.isBinary(value) &&
        Bitstring.isText(value) &&
        !Bitstring.toText(value).includes("\u0000")
      );

    case "time":
      return (
        Type.isStruct(value, "Time") &&
        hasFields(value, TIME_FIELDS) &&
        isoCalendar(value) &&
        validTimeFields(value)
      );

    default:
      return uuidValue(value);
  }
}

// The struct the type's __struct__/0 returns, as Elixir's defstruct has it: new/2 with no id minted,
// since a struct carries whatever it was built with.
function defaultStruct(type) {
  return buildStruct(Type.alias(type), Model.entry(type), [["id", Type.nil()]]);
}

// The field names of the given entity type in the order of its defstruct, which sorts them, or null
// for a type that isn't an entity type in the model. The data layer hands it to
// ERTS.structFieldNames(). Worked out from the model, since new rules can add fields to a type.
export function entityFieldNames(type) {
  if (!Model.isEntityType(type)) {
    return null;
  }

  const entry = Model.entry(type);
  let names = FIELD_NAMES.get(entry);

  if (names === undefined) {
    names = Type.mapKeys(defaultStruct(type))
      .map((key) => Type.atomToString(key))
      .filter((name) => name !== "__struct__")
      .sort(StringOrder.compare);

    FIELD_NAMES.set(entry, names);
  }

  return names;
}

// The type's __struct__/1, which Elixir generates as a reduce over any enumerable with a function
// taking {key, value}: its default struct with the given keys replaced. An unknown key raises the
// KeyError that function's map update raises, and an element of another shape the clause error.
// None of new/2's refusals apply.
// Deps: [Enum.to_list/1]
function structWith(type, values) {
  const struct = defaultStruct(type);
  const list = Elixir_Enum["to_list/1"](values);
  const isProper = Type.isProperList(list);
  const pairs = [];
  let headsLeft = Type.listLength(list) - (isProper ? 0 : 1);

  // An improper tail is reached last, so what's wrong with an element before it is what raises.
  for (const element of Type.listItems(list)) {
    if (headsLeft-- === 0) {
      break;
    }

    if (!Type.isTuple(element) || Type.tupleSize(element) !== 2) {
      Interpreter.raiseFunctionClauseError(type, "-__struct__/1-inlined-0-", 2);
    }

    const [key, value] = Type.tupleToArray(element);

    if (!Type.mapHas(struct, key)) {
      Interpreter.raiseFramelessError(["badkey", key]);
    }

    pairs.push([key, value]);
  }

  if (!isProper) {
    Interpreter.raiseFunctionClauseError(
      "Enum",
      "-reduce/3-lists^foldl/2-0-",
      3,
    );
  }

  return Type.mapMerge(struct, Type.map(pairs));
}

function defineStructFunction(type, functionArityStr, fun) {
  const module = globalThis[Interpreter.moduleJsName(`Elixir.${type}`)];

  if (!module || !(functionArityStr in module)) {
    Interpreter.defineManuallyPortedFunction(
      type,
      functionArityStr,
      "public",
      fun,
    );
  }
}

// Defines __struct__/0 and __struct__/1 of every entity type in the model, so that code holding
// only a synced row's module can build a struct of it, without every synced type's chunk loading.
// A type that has them keeps them: a chunk's own functions, or the ones an earlier call defined.
// Called again when a server hands over rules that add types to the model.
export function defineStructFunctions() {
  for (const type of Object.keys(globalThis.Hologram.sync?.model ?? {})) {
    defineStructFunction(type, "__struct__/0", () => defaultStruct(type));

    defineStructFunction(type, "__struct__/1", (values) =>
      structWith(type, values),
    );
  }
}

const Elixir_Hologram_Entity = {
  "generate_id/0": () => Type.bitstring(Utils.entityId()),

  "new/1": (entityType) => newEntity(entityType, Type.map([])),

  "new/2": (entityType, values) => newEntity(entityType, values),

  "validate/1": (entity) => validateEntity(entity),

  "validate/2": (entityType, changes) => validateChanges(entityType, changes),
};

export default Elixir_Hologram_Entity;
