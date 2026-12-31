"use strict";

import Batches from "../../batches.mjs";
import Bitstring from "../../bitstring.mjs";
import Clock from "../../clock.mjs";
import Config from "../../config.mjs";
import Elixir_Hologram_Entity, {typeValid} from "./entity.mjs";
import Elixir_Hologram_Query_Stage from "./query/stage.mjs";
import ERTS from "../../erts.mjs";
// A cycle - auth.mjs takes currentBatch from here - and a safe one: neither module calls the
// other while it is being evaluated, so both bindings are in place by the time a verb runs.
import {grantEntry, grantId, refuseDeniedChange} from "./auth.mjs";
import Interpreter from "../../interpreter.mjs";
import LocalDatabase from "../../local_database.mjs";
import Model from "../../model.mjs";
import QueryAnswers from "../../query_answers.mjs";
import QueryCheck from "../../query_check.mjs";
import StringOrder from "../../string_order.mjs";
import Type from "../../type.mjs";
import Utils from "../../utils.mjs";

// The data verbs, hand-written for the client the way the query stages are.
//
// One spelling on both tiers is the point: a domain helper reading and writing through these
// moves between an action, a command and a job untouched. What differs underneath is only where
// the rows are - the server reaches Postgres, and this reaches the client's own database through
// the overlay, so a read sees the writes the action made on the line before.
//
// No policy branch, where the server has one. The server filters a read by the acting user's
// policies because its database holds every row; this database holds only rows the server already
// decided this client may see, so filtering again would be asking the same question twice with
// less information. The acting user is still carried, for the predicates that NAME them.
// Thrown by rollback/1 and caught by the transaction it names. Not a boxed error: nothing outside
// this module should ever see it, and an app rescuing exceptions must not catch it by accident.
class Rollback {
  constructor(reason) {
    this.reason = reason;
  }
}

// How many transactions are open on the batch this action is writing to - what lets rollback/1
// refuse outside one. It does NOT need to name a layer: a throw is caught by the innermost
// enclosing catch, so a nested rollback stops at its own transaction by construction, where the
// server has to carry a depth because its throw travels through Postgrex's own machinery.
let openTransactions = 0;

const ROLE_GRANT = "Hologram.Auth.RoleGrant";

// Whether a transaction function's result is {tag, _}, or the bare :ok when the tag is "ok" -
// the three shapes DB.transaction/2 takes.
function resultTagged(result, tag) {
  if (
    tag === "ok" &&
    Type.isAtom(result) &&
    Type.atomToString(result) === "ok"
  ) {
    return true;
  }

  return (
    Type.isTuple(result) &&
    Type.tupleSize(result) === 2 &&
    Type.isAtom(Type.tupleGet(result, 0)) &&
    Type.atomToString(Type.tupleGet(result, 0)) === tag
  );
}

// A module reaches a verb as an alias, not as a struct - so its name is read off the alias rather
// than through Model.structTypeName, which answers for a boxed struct.
function aliasName(value) {
  return Type.atomToString(value).replace(/^Elixir\./, "");
}

// The batch an action's writes go to, or a refusal naming why there is none. A write outside an
// action has nowhere to belong: no batch would ship it and nothing would ever answer for it.
//
// A write from a spawned process is refused even with a batch open. A batch belongs to one action
// and one user, and is undone with its action, while a process can outlive all of that. The open
// batch can also be the one of an action that has nothing to do with the process. An action runs in a
// process of its own too, made by Scheduler.start(), which doesn't count as a spawned one.
function currentBatch(verb) {
  if (ERTS.scheduler?.isSpawnedProcessRunning()) {
    Interpreter.raiseMisuseError(
      `${verb} was called in a spawned process - only an action's own code can write, not a process it spawned`,
    );
  }

  const batch = Batches.current();

  if (batch === null) {
    Interpreter.raiseMisuseError(
      `${verb} was called outside an action - a client write happens inside an action, whose writes ship together when it returns`,
    );
  }

  // The action was suspended across a change of user, so what it reads now is the new user's. A
  // write built from that would go into the previous user's batch, and be sent as theirs. Counted
  // rather than compared, since the previous user may be back by now, after the action read
  // somebody else's rows.
  if (batch.actorKeyChanges !== LocalDatabase.actorKeyChanges) {
    Interpreter.raiseMisuseError(
      `${verb} was called after the logged-in user changed while this action was suspended - writes made for the new user belong in a new action`,
    );
  }

  return batch;
}

// Adds the writes of one call to the batch, or raises having added none of them when they would take
// it over the batch limit. The action can rescue that and go on with a smaller write.
function appendWrites(batch, oneOrMany) {
  const refusedSize = batch.append(oneOrMany);

  if (refusedSize !== null) {
    Interpreter.raiseError(
      "Hologram.WriteBatchTooLargeError",
      `this action's writes are too big to send: ${refusedSize} bytes, and the limit is ${Config.batchLimit()} bytes - make them in smaller actions`,
    );
  }
}

// The entity type a verb was handed a struct of, in the server's words when it was handed
// something else. The server reaches for entity.__struct__ and lets Elixir complain; naming the
// expectation is the same divergence Entity.new already carries for a non-struct argument.
function entityTypeOf(entity, verb) {
  const type = Model.structTypeName(entity);

  if (type === null || !Model.isEntityType(type)) {
    Interpreter.raiseMisuseError(
      `${verb} takes an entity struct, got: ${Interpreter.inspect(entity)}`,
    );
  }

  return type;
}

// The revisions the client last saw for the fields this write sets - what the server compares
// against to decide whether the column moved under it. A moved counter is deliberately absent: an
// increment is never merged, so there is nothing for it to be based on.
function baseRevisions(held, changes) {
  const revisions = held["$revisions"] ?? {};

  return Object.fromEntries(
    Object.keys(changes)
      .filter((name) => Object.hasOwn(revisions, name))
      .map((name) => [name, revisions[name]]),
  );
}

// The edges recorded on an entity, each its own entry, in one order however the stages were called -
// two clients making the same two edges send the same two writes. The order is by code point,
// since a locale's order folds the letter case two ids differ in. They carry no stamp yet: the
// caller sets the one of the whole call, taken once no id is left to refuse.
function edgeEntries(entity, entityType, relationshipOps) {
  return Type.mapEntries(relationshipOps)
    .map(([key, op]) => {
      const [relationship, targetId] = Type.tupleToArray(key);

      validateId(targetId);

      return {
        entity_id: Bitstring.toText(structField(entity, "id")),
        entity_type: entityType,
        op: `${Type.atomToString(op)}_relationship`,
        relationship: Type.atomToString(relationship),
        target_id: Bitstring.toText(targetId),
      };
    })
    .sort((left, right) =>
      StringOrder.compare(
        `${left.relationship} ${left.target_id}`,
        `${right.relationship} ${right.target_id}`,
      ),
    );
}

// One field off a boxed struct - an entity's, or its metadata's, which is a struct too.
function structField(struct, name) {
  return Type.mapGet(struct, Type.atom(name));
}

// What a job records decides who it runs as, so no update may set it. The names are walked in the
// order the model lists them, as the server's own check walks them.
//
// WARNING: must match refuse_framework_fields!/2 in Hologram.DB.Writer.
function refuseFrameworkFields(entityType, names) {
  const name = Model.entry(entityType).frameworkFields.find((each) =>
    names.includes(each),
  );

  if (name !== undefined) {
    Interpreter.raiseMisuseError(
      Model.frameworkFieldUpdateMessage(entityType, name),
    );
  }
}

// A server-only attribute is refused by the WRITE rather than by validation: the value is
// perfectly valid and server code may set it, so what makes it wrong is only that a browser is
// the one asking. The wire drops the name, so sending it would be malformed rather than rejected -
// which is why this is caught here, by name, before anything is built.
function refuseServerOnlyValues(entity, entityType) {
  for (const name of Model.entry(entityType).serverOnly) {
    const value = Type.mapGet(entity, Type.atom(name));

    if (
      value !== undefined &&
      !Type.isNil(value) &&
      !isServerOnlySentinel(value)
    ) {
      refuseServerOnly(entityType, name);
    }
  }
}

// A create is refused for holding a VALUE the client was never shown; an update for NAMING one,
// which a put does outright. Same reason and same words either way.
function refuseServerOnly(entityType, name) {
  Interpreter.raiseMisuseError(
    `:${name} of ${entityType} is server-only - a browser cannot write it, set it in a command or a job`,
  );
}

function refuseServerOnlyNames(entityType, names) {
  const serverOnly = Model.entry(entityType).serverOnly;

  for (const name of names) {
    if (serverOnly.has(name)) {
      refuseServerOnly(entityType, name);
    }
  }
}

// The sentinel in any other field is refused in both places, in the same words: nothing holds it
// there by itself, and it's not a value to write.
function refuseServerOnlySentinel(entityType, values) {
  const {serverOnly} = Model.entry(entityType);

  const name = settableFieldNames(entityType).find(
    (field) =>
      !serverOnly.has(field) &&
      Object.hasOwn(values, field) &&
      isServerOnlySentinel(values[field]),
  );

  if (name !== undefined) {
    Interpreter.raiseMisuseError(
      `:${name} of ${entityType} holds %Hologram.Entity.ServerOnly{}, not a value - the browser never gets a server-only value, so write a value or leave the field out`,
    );
  }
}

// What a row the client HOLDS shows for a server-only attribute - it stands for a value this
// client was never given, so it is not a value being written.
function isServerOnlySentinel(value) {
  return Model.structTypeName(value) === "Hologram.Entity.ServerOnly";
}

// A put sets a column and a move shifts it, so the wire takes them apart the way the executor
// does - and a field named by both was already refused by the stages.
function splitAttributeOps(attributeOps) {
  const changes = {};
  const deltas = {};

  for (const [name, op] of Type.mapEntries(attributeOps)) {
    const [kind, value] = Type.tupleToArray(op);

    if (Type.atomToString(kind) === "put") {
      changes[Type.atomToString(name)] = value;
    } else {
      deltas[Type.atomToString(name)] = value;
    }
  }

  return {changes, deltas};
}

// What a write answers for a row this client doesn't hold: a client writes only the rows it holds.
//
// The server answers a delete of a row that is not there with :ok, and that answer does not carry:
// ITS absent means the row is gone, where THIS one means "I do not have it" - which on a partial
// replica is also what a row never synced looks like, and what a row this user may not see looks
// like. Answering :ok would silently drop a delete of a row that is alive on the server.
function entityNotFound() {
  return Type.tuple([Type.atom("error"), Type.atom("entity_not_found")]);
}

function isEntityNotFound(result) {
  return (
    Type.isTuple(result) &&
    Type.isAtom(Type.tupleGet(result, 1)) &&
    Type.atomToString(Type.tupleGet(result, 1)) === "entity_not_found"
  );
}

// Whether the build's model carries the type. A type it doesn't carry is one this client never
// holds rows of, so a write naming it is refused rather than answered as a missing row.
function modelCarries(entityType) {
  return Object.hasOwn(globalThis.Hologram.sync?.model ?? {}, entityType);
}

// A row this client doesn't hold, of a type the bundle lists among the ones sync sends no rows of
// (Hologram.sync.syncedTypes), is one it never will hold, so the write is refused rather than
// answered as a missing row, which it would be on every call. A bundle without the list, like one
// built before it, checks nothing.
//
// WARNING: worded like QueryCheck.unsyncedRefusal.
function refuseUnsynced(verb, entityType) {
  const synced = globalThis.Hologram.sync?.syncedTypes;

  if (Array.isArray(synced) && !synced.includes(entityType)) {
    Interpreter.raiseMisuseError(
      `cannot ${verb} ${entityType} - browser code never names it, so sync never sends its rows - name the entity type as written in browser code, or ${verb} it in a command`,
    );
  }
}

// One bulleted line per violated declaration, sorted the way the server's are - by field, then by
// reason, over the boxed pair, so the ordering follows Elixir's own term order rather than a rule
// written twice.
//
// The :unique and :not_found lines the server also formats, and the line of a taken key, are NOT
// here: none of those reasons can be produced on this tier, because they are questions about
// OTHER rows. They arrive as the batch's rejection instead.
function refusalLines(entityType, violations, values) {
  const pairs = Type.mapEntries(violations).flatMap(([name, reasons]) =>
    Array.from(Type.listItems(reasons), (reason) => Type.tuple([name, reason])),
  );

  return pairs
    .sort(Interpreter.compareTerms)
    .map((pair) => violationLine(entityType, values, pair))
    .join("\n");
}

function violationLine(entityType, values, pair) {
  const [name, reason] = Type.tupleToArray(pair);
  const fieldName = Type.atomToString(name);
  const spelled = Interpreter.inspect(name);
  const isReference = referenceFieldNames(entityType).includes(fieldName);

  if (Type.isAtom(reason) && Type.atomToString(reason) === "required") {
    return `  * ${isReference ? "reference" : "attribute"} ${spelled} is required`;
  }

  if (Type.isAtom(reason) && Type.atomToString(reason) === "unknown") {
    return `  * ${spelled} is not a declared attribute or to-one reference`;
  }

  if (isReference) {
    return `  * reference ${spelled} must be a valid entity id, got: ${Interpreter.inspect(values[fieldName] ?? Type.nil())}`;
  }

  const requirement = requirementDescription(reason);

  // A field the values do not hold has no received value to show - a move's amount is not among
  // the values.
  return fieldName in values
    ? `  * attribute ${spelled} ${requirement}, got: ${Interpreter.inspect(values[fieldName])}`
    : `  * attribute ${spelled} ${requirement}`;
}

function requirementDescription(reason) {
  const [key, value] = Type.tupleToArray(reason);
  const spelled = Interpreter.inspect(value);

  switch (Type.atomToString(key)) {
    case "format":
      return `must match ${spelled}`;

    case "in":
      return `must be in ${spelled}`;

    case "length":
      return `must be exactly ${characters(Type.integerToBigInt(value))}`;

    case "max":
      return `must be at most ${spelled}`;

    case "max_bytes":
      return `must hold at most ${Type.integerToBigInt(value)} bytes (the most its unique index can carry)`;

    case "max_length":
      return `must be at most ${characters(Type.integerToBigInt(value))}`;

    case "min":
      return `must be at least ${spelled}`;

    case "min_length":
      return `must be at least ${characters(Type.integerToBigInt(value))}`;

    case "type":
      return `must be of type ${spelled}`;

    default:
      return `must be one of ${spelled}`;
  }
}

// A length a requirement names, spelled out with its unit.
function characters(count) {
  return count === 1n ? "1 character" : `${count} characters`;
}

// A to-one relationship's reference field, which a violation describes as a reference rather than
// as an attribute.
function referenceFieldNames(entityType) {
  return Object.entries(Model.entry(entityType).relationships)
    .filter(([_name, relationship]) => !relationship.toMany)
    .map(([name]) => `${name}_id`);
}

// The values a message quotes back. A create shows the struct's own fields, an update shows only
// what it was ASKED to write - an increment has none, and its line names no received value.
function structValues(entity) {
  return Object.fromEntries(
    Type.mapEntries(entity)
      .filter(([key]) => Type.isAtom(key))
      .map(([key, value]) => [Type.atomToString(key), value]),
  );
}

function putValues(entity) {
  const ops = structField(structField(entity, "__meta__"), "attribute_ops");

  return Object.fromEntries(
    Type.mapEntries(ops)
      .filter(
        ([_name, op]) => Type.atomToString(Type.tupleGet(op, 0)) === "put",
      )
      .map(([name, op]) => [Type.atomToString(name), Type.tupleGet(op, 1)]),
  );
}

function changeValues(changes) {
  return Object.fromEntries(
    mapNewPairs(changes).map(([name, value]) => [
      Type.atomToString(name),
      value,
    ]),
  );
}

// The create every creating verb shares. Job.create reaches it directly, past DB.create/1's job
// refusal, exactly as the server's reaches Writer.create past DB.create/1's.
export function createEntity(entity, entityType) {
  if (entityType === ROLE_GRANT) {
    Interpreter.raiseMisuseError(
      "role grants are written only through grant_role/revoke_role",
    );
  }

  refuseServerOnlyValues(entity, entityType);
  refuseServerOnlySentinel(entityType, structValues(entity));

  const batch = currentBatch("create");
  const validation = Elixir_Hologram_Entity["validate/1"](entity);

  if (!Type.isAtom(validation)) {
    return validation;
  }

  // Validation doesn't judge the id, and the server can't store a row under one that isn't an id.
  validateId(structField(entity, "id"));

  const relationshipOps = structField(
    structField(entity, "__meta__"),
    "relationship_ops",
  );

  // A recorded delete changes nothing: a new row has no links to remove. It's dropped before its
  // target is read, so an invalid id on one isn't refused, as on the server.
  const addedOps = Type.map(
    Type.mapEntries(relationshipOps).filter(
      ([_key, op]) => Type.atomToString(op) === "add",
    ),
  );

  const links = edgeEntries(entity, entityType, addedOps);

  const stamp = Clock.stamp();
  const entry = writeEntry(entity, entityType, stamp);

  // The links say they came with the create, so the server judges them with it, by the create's
  // rule alone. They go before the grants, since same_call joins a write to the one before it.
  appendWrites(batch, [
    entry,
    ...links.map((link) => ({...link, same_call: true, stamp})),
    ...creatorGrantEntries(entityType, entry.entity_id),
  ]);

  return Type.tuple([Type.atom("ok"), storedEntity(entity, entityType, stamp)]);
}

// The grants a creator takes, written beside the create that earns them. The server writes the
// same rows inside the create's own transaction (entity_operations.ex), and both tiers derive a
// grant's id from the grant itself - so these and the server's are one row, which is what lets the
// browser hold its roles from the moment it makes the row rather than from when the write lands.
//
// Nothing is asked of the rules: granted_to: :creator is a declaration being copied, not a
// permission being judged, and the applier admits such a grant without a gate for the same reason.
//
// The two answers that write nothing mirror the server's own. Nobody signed in takes no roles, and
// neither does a user id no user entity can have: creator_grants/1's nil clause. A grant the client
// already holds is not written twice, which is grant_role/3's idempotency read off the same derived
// id.
function creatorGrantEntries(entityType, entityId) {
  const actorUserId = LocalDatabase.actorEntityId;

  if (actorUserId === null) {
    return [];
  }

  const roleNames =
    globalThis.Hologram.sync?.model?.[entityType]?.creatorRoles ?? [];

  return roleNames
    .filter((roleName) => {
      const id = grantId(actorUserId, entityType, entityId, roleName);

      return LocalDatabase.getRow(ROLE_GRANT, id) === null;
    })
    .map((roleName) =>
      grantEntry(actorUserId, entityType, entityId, roleName, actorUserId),
    );
}

// The lines a refused write is described by, shared with Job.create!.
export function writeRefusal(entityType, violations, values) {
  return refusalLines(entityType, violations, values);
}

export {
  appendWrites,
  currentBatch,
  entityNotFound,
  isServerOnlySentinel,
  raiseWriteError,
  refuseUnsynced,
  structField,
  structValues,
  validateChangeNames,
  validateId,
};

function raiseWriteError(message, reason) {
  Erlang["error/1"](
    Type.struct("Hologram.WriteError", [
      [Type.atom("__exception__"), Type.boolean(true)],
      [Type.atom("message"), Type.bitstring(message)],
      [Type.atom("reason"), reason],
    ]),
  );
}

// WARNING: the update message must match raise_entity_not_found!/2 in Hologram.DB. The server
// has no delete one, since its delete of a row that isn't there answers :ok.
function raiseEntityNotFound(verb, entityType, inspectedId) {
  raiseWriteError(
    `cannot ${verb} ${entityType} ${inspectedId} - no entity with that id`,
    Type.atom("entity_not_found"),
  );
}

// The pairs Map.new/1 makes of the given term, which is what the server reads an update's changes
// through: a list by :maps.from_list/1, refused as that refuses it and with the last of a repeated
// key winning, a struct or any other enumerable as the list it enumerates to, and a map as it is.
function mapNewPairs(term) {
  if (Type.isMap(term) && !Type.mapHas(term, Type.atom("__struct__"))) {
    return Type.mapEntries(term);
  }

  const list = Type.isList(term) ? term : Elixir_Enum["to_list/1"](term);

  if (!Type.isProperList(list) || !allPairs(list)) {
    Interpreter.raiseBifError("badarg", "maps", "from_list", [list]);
  }

  return [
    ...new Map(
      Array.from(Type.listItems(list), (item) => {
        const pair = Type.tupleToArray(item);

        return [Type.encodeMapKey(pair[0]), pair];
      }),
    ).values(),
  ];
}

// Whether every item of the proper list is a 2-tuple.
function allPairs(list) {
  for (const item of Type.listItems(list)) {
    if (!Type.isTuple(item) || Type.tupleSize(item) !== 2) {
      return false;
    }
  }

  return true;
}

// A key or an id as a refusal prints it, with maps sorted so the text doesn't depend on their order.
// A map key the runtime can't sort prints as it stands.
function printedKey(key) {
  const sortMaps = Type.keywordList([
    [
      Type.atom("custom_options"),
      Type.keywordList([[Type.atom("sort_maps"), Type.boolean(true)]]),
    ],
  ]);

  try {
    return Interpreter.inspect(key, sortMaps);
  } catch {
    return Interpreter.inspect(key);
  }
}

// The type-indexed form does its own name checking rather than leaning on put_attribute's,
// because the server's does too and says something different: it names EVERY offending key at
// once, in the order of their printed text, where a stage refuses the first one it meets. A system
// attribute is among them - it is not a settable column, so it is "not something that can be
// updated" rather than "managed automatically", which is what the struct form says about the same
// name.
//
// WARNING: must match validate_changes!/4 in Hologram.DB.EntityOperations.
function validateChangeNames(entityType, pairs) {
  if (pairs.length === 0) {
    Interpreter.raiseMisuseError(
      `invalid changes for ${entityType} - at least one declared attribute or to-one relationship must be changed`,
    );
  }

  const keys = pairs
    .map(([key]) => ({key, printed: printedKey(key)}))
    .sort((left, right) => StringOrder.compare(left.printed, right.printed));

  const atomNames = keys
    .filter(({key}) => Type.isAtom(key))
    .map(({key}) => Type.atomToString(key));

  // A derived field has no column - it's computed from its definition - so it is refused in the
  // words the stages refuse it, before it would be called something that can't be updated.
  const derivedName = atomNames.find((name) =>
    Object.hasOwn(Model.derived(entityType), name),
  );

  if (derivedName !== undefined) {
    Interpreter.raiseMisuseError(
      `invalid changes for ${entityType} - ${Model.derivedReadOnlyMessage(entityType, derivedName)}`,
    );
  }

  const settable = atomNames.length === 0 ? [] : settableFieldNames(entityType);

  const unknown = keys.filter(
    ({key}) => !Type.isAtom(key) || !settable.includes(Type.atomToString(key)),
  );

  if (unknown.length > 0) {
    const listed = unknown.map(({printed}) => printed).join(", ");

    Interpreter.raiseMisuseError(
      `invalid changes for ${entityType} - only declared attributes and to-one relationships can be updated: ${listed}`,
    );
  }
}

// What the mapping carries as a settable column: the declared attributes and every to-one
// relationship's reference field. Server-only is IN it, the way the server's mapping is - a
// browser writing one is refused later, by name, with a reason of its own.
function settableFieldNames(entityType) {
  const entry = Model.entry(entityType);

  const declared = Object.keys(entry.attributes).filter(
    (name) => !Model.systemAttributes.includes(name),
  );

  const references = Object.entries(entry.relationships)
    .filter(([_name, relationship]) => !relationship.toMany)
    .map(([name]) => `${name}_id`);

  return [...declared, ...references];
}

// The target each to-one reference the update sets had in the row this client holds, its earlier
// unsent writes included. It's for a deploy that turns the reference into a to-many while the write
// is queued: the write becomes edges then, and nothing else names the edge to take out. A field the
// row has no value for says nothing, since null would say it was unset.
function previousTargets(entityType, held, newData) {
  return Object.fromEntries(
    referenceFieldNames(entityType)
      .filter(
        (field) => Object.hasOwn(newData, field) && held[field] !== undefined,
      )
      .map((field) => [field, held[field]]),
  );
}

// The amounts no column can hold, each under its counter's name, to be judged beside the values a
// write puts - as the server judges them, before any move lands. It can't be handed one, and a
// batch carrying one would never leave the queue.
function refusedAmounts(deltas) {
  return Object.entries(deltas)
    .filter(([_name, amount]) => !typeValid(amount, "integer"))
    .map(([name, amount]) => [Type.atom(name), amount]);
}

// Judges where the moves would land from the value this client holds. That value can be out of
// date, so the answer is never grounds for refusing a write: only the server judges a move, on
// what its statement returns.
function validateMoves(entityType, held, deltas) {
  const moved = Object.entries(deltas).map(([name, amount]) => [
    Type.atom(name),
    Type.integer(BigInt(held[name]) + Type.integerToBigInt(amount)),
  ]);

  return moved.length === 0
    ? Type.atom("ok")
    : Elixir_Hologram_Entity["validate/2"](
        Type.alias(entityType),
        Type.map(moved),
      );
}

// The counters whose amount no column holds, or whose move lands on a value failing its declaration.
// One this client holds no value for has nowhere to land, so it says nothing here.
function unmovableCounters(entityType, held, deltas) {
  const refused = refusedAmounts(deltas).map(([name]) =>
    Type.atomToString(name),
  );

  const movable = Object.fromEntries(
    Object.entries(deltas).filter(
      ([name]) => !refused.includes(name) && (held[name] ?? null) !== null,
    ),
  );

  const validation = validateMoves(entityType, held, movable);

  return [
    ...refused,
    ...(Type.isAtom(validation)
      ? []
      : Type.mapKeys(Type.tupleGet(validation, 1)).map((name) =>
          Type.atomToString(name),
        )),
  ];
}

function validateEntityType(query) {
  if (!Type.isAlias(query) || !Model.isEntityType(aliasName(query))) {
    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(query)} is not an entity type module - a by-id read takes the entity type, a query term is read with read/1`,
    );
  }
}

// One entry for the columns an update sets and moves - the values it puts, the amounts it moves,
// the revisions it saw for what it puts, and the targets the references it puts had before.
function updateEntry(entity, entityType, id, held, newData, deltas, stamp) {
  const entry = {
    entity_id: id,
    entity_type: entityType,
    op: "update",
    stamp,
  };

  if (Object.keys(newData).length > 0) {
    entry.base_revisions = baseRevisions(held, newData);
    entry.new_data = newData;

    const oldData = previousTargets(entityType, held, newData);

    if (Object.keys(oldData).length > 0) {
      entry.old_data = oldData;
    }
  }

  if (Object.keys(deltas).length > 0) {
    entry.attribute_ops = Object.fromEntries(
      Object.entries(deltas).map(([name, amount]) => [
        name,
        {increment: Model.unbox(amount, "integer")},
      ]),
    );
  }

  return entry;
}

// The held row's revisions less those of the fields the framework sets on a job, which is none of
// them on any other type.
function deleteBaseRevisions(entityType, held) {
  const frameworkFields = Model.entry(entityType).frameworkFields;

  return Object.fromEntries(
    Object.entries(held["$revisions"] ?? {}).filter(
      ([field]) => !frameworkFields.includes(field),
    ),
  );
}

// A delete says it was based on the row's WHOLE revision map, because it touches every column -
// the server keeps it only if none of them moved since this client last saw the row. A job's
// framework fields are left out: no client can write them, so the server doesn't weigh them and
// refuses a write naming them.
function deleteRow(entityType, id) {
  if (entityType === ROLE_GRANT) {
    Interpreter.raiseMisuseError(
      "role grants are written only through grant_role/revoke_role",
    );
  }

  // WARNING: the message must match user_delete_message/1 in Hologram.Entity.Validator.
  if (entityType === globalThis.Hologram.sync?.userEntity) {
    Interpreter.raiseMisuseError(
      `cannot delete ${entityType} - deleting users is not supported yet. To close an account, overwrite its personal fields with DB.update, revoke the roles the user holds with Auth.revoke_role and log out each of their sessions with delete_user_id`,
    );
  }

  validateId(id);

  const rowId = Bitstring.toText(id);
  const batch = currentBatch("delete");
  const held = LocalDatabase.getRow(entityType, rowId);

  if (held === null) {
    // A type the build's model doesn't carry isn't an entity type at all here (#1842).
    if (!modelCarries(entityType)) {
      Interpreter.raiseMisuseError(
        `cannot delete ${entityType} - no entity with id "${rowId}"`,
      );
    }

    refuseUnsynced("delete", entityType);

    return entityNotFound();
  }

  appendWrites(batch, {
    base_revisions: deleteBaseRevisions(entityType, held),
    entity_id: rowId,
    entity_type: entityType,
    op: "delete",
    stamp: Clock.stamp(),
  });

  return Type.atom("ok");
}

// The row a create will store, as the wire spells it, beside the struct the verb answers with.
// Both timestamps come from the write's own stamp, so what the browser shows and what the server
// stores are the same instant derived from one number.
function writeEntry(entity, entityType, stamp) {
  return {
    entity_id: Bitstring.toText(structField(entity, "id")),
    entity_type: entityType,
    new_data: Model.unboxRow(entityType, entity),
    op: "create",
    stamp,
  };
}

// What the verb answers: the struct as the row now stands, carrying the revisions this write set
// and nothing of what it was asked to do. The server's own create answers the same way - the
// metadata starts over, because what the struct was holding has been spent by the write. The
// server's pair is the one difference: nil until the row reaches the server, which stamps it.
function storedEntity(entity, entityType, stamp) {
  const timestamp = Model.boxValue(Model.wireDateTime(stamp), "datetime");

  const revisions = Model.settableFields(entityType).map((name) => [
    Type.atom(name),
    Type.integer(stamp),
  ]);

  const metadata = Type.map([
    [Type.atom("__struct__"), Type.alias("Hologram.Entity.Metadata")],
    [Type.atom("attribute_ops"), Type.map([])],
    [Type.atom("claim"), Type.nil()],
    [Type.atom("relationship_ops"), Type.map([])],
    [Type.atom("revisions"), Type.map(revisions)],
    [Type.atom("stamp"), Type.nil()],
    [Type.atom("waiting"), Type.map([])],
  ]);

  return Type.mapMerge(
    entity,
    Type.map([
      [Type.atom("__meta__"), metadata],
      [Type.atom("created_at"), timestamp],
      [Type.atom("server_created_at"), Type.nil()],
      [Type.atom("server_created_seq"), Type.nil()],
      [Type.atom("server_updated_at"), Type.nil()],
      [Type.atom("server_updated_seq"), Type.nil()],
      [Type.atom("updated_at"), timestamp],
    ]),
  );
}

function validateId(id) {
  if (!Type.isBinary(id) || !Utils.isEntityId(Bitstring.toText(id))) {
    Interpreter.raiseMisuseError(
      `invalid id ${printedKey(id)} - entity ids are strings of 22 base62 characters`,
    );
  }
}

const Elixir_Hologram_DB = {
  "create!/1": (entity) => {
    const result = Elixir_Hologram_DB["create/1"](entity);

    const [tag, value] = Type.tupleToArray(result);

    if (Type.isAtom(tag) && Type.atomToString(tag) === "ok") {
      return value;
    }

    const entityType = Model.structTypeName(entity);

    raiseWriteError(
      `cannot create ${entityType}:\n` +
        refusalLines(entityType, value, structValues(entity)),
      value,
    );
  },

  "create/1": (entity) => {
    const entityType = entityTypeOf(entity, "create");

    // A job's create means more than storing a row - it schedules work to run after the batch
    // commits - so it has one spelling, the way a role grant has one.
    if (Model.entry(entityType).frameworkFields.length > 0) {
      Interpreter.raiseMisuseError(
        `${entityType} is a job type - create it through Job.create/2, which records who enqueued it so the worker can run it as them after the transaction commits`,
      );
    }

    return createEntity(entity, entityType);
  },

  // The struct is read only once delete/1 has accepted it, so anything else gets its refusal.
  "delete!/1": (entity) => {
    const result = Elixir_Hologram_DB["delete/1"](entity);

    if (isEntityNotFound(result)) {
      raiseEntityNotFound(
        "delete",
        Model.structTypeName(entity),
        Interpreter.inspect(structField(entity, "id")),
      );
    }

    return result;
  },

  "delete!/2": (entityType, id) => {
    const result = Elixir_Hologram_DB["delete/2"](entityType, id);

    if (isEntityNotFound(result)) {
      raiseEntityNotFound(
        "delete",
        aliasName(entityType),
        Interpreter.inspect(id),
      );
    }

    return result;
  },

  "delete/1": (entity) => {
    const entityType = entityTypeOf(entity, "delete");

    return deleteRow(entityType, structField(entity, "id"));
  },

  "delete/2": (entityType, id) => deleteRow(aliasName(entityType), id),

  // A delete answers :ok, or {:error, :entity_not_found} for a row this client doesn't hold. The
  // server's refusals, like a row that still references this one, are questions about rows this
  // client does not have, so they arrive as the batch's rejection.

  "read/1": (query) => {
    const term = Elixir_Hologram_Query_Stage["normalize/1"](query);

    // Read from the rows sync keeps current: a server-only attribute is one the browser never
    // holds, so a filter or sort on it would answer as if every row held nil, and a type sync
    // never sends would answer from rows that never change. A lazy type's rows are held only as
    // the derived fields loaded them, so any other read of it would answer from some of its rows. It
    // is told before a type sync never sends, since naming the type wouldn't let it be read either.
    // A query written in one piece in browser code is checked at build time too, and any other, like
    // one the server built, only here.
    //
    // WARNING: the message must match assert_no_server_only_references!/1 in Hologram.DB.
    const refusal =
      QueryCheck.refusal(term) ??
      QueryCheck.lazyRefusal(term) ??
      QueryCheck.unsyncedRefusal(term);

    if (refusal !== null) {
      Interpreter.raiseMisuseError(
        `DB.read can't answer the query: it ${refusal}`,
      );
    }

    return Model.boxResult(term, QueryAnswers.eager(term));
  },

  "read/2": (entityType, id) => {
    validateId(id);
    validateEntityType(entityType);

    const query = Elixir_Hologram_Query_Stage["one/1"](
      Elixir_Hologram_Query_Stage["filter/2"](
        entityType,
        Type.list([Type.tuple([Type.atom("id"), id])]),
      ),
    );

    return Elixir_Hologram_DB["read/1"](query);
  },

  // Aborts the innermost enclosing transaction, making it answer {:error, reason}.

  "rollback/1": (reason) => {
    if (openTransactions === 0) {
      Interpreter.raiseMisuseError(
        "cannot rollback - not inside a transaction",
      );
    }

    throw new Rollback(reason);
  },

  // The client has no database transaction to open - an action's writes already ship together -
  // so what this marks is a position in the batch. A rollback, a raise or the function answering
  // {:error, reason} truncates back to it, which IS the undo: the overlay folds the batch's
  // writes, so a write removed from that list is a write the database no longer shows.
  //
  // The opts are accepted and ignored. Their one intended use is read-set validation, which is
  // deferred past v1.

  "transaction/1": (fun) =>
    Elixir_Hologram_DB["transaction/2"](fun, Type.list([])),

  "transaction/2": (fun, _opts) => {
    const batch = currentBatch("transaction");
    const mark = batch.writes.length;
    openTransactions += 1;

    try {
      const result = Interpreter.callAnonymousFunctionSync(
        fun,
        [],
        "Hologram.DB.transaction/2",
      );

      if (resultTagged(result, "error")) {
        batch.writes.length = mark;
      } else if (!resultTagged(result, "ok")) {
        Interpreter.raiseMisuseError(
          "DB.transaction/2 takes a function that returns :ok, {:ok, value} or {:error, reason} - " +
            "{:error, reason} rolls the transaction back and the other two commit it. " +
            `The function returned ${Interpreter.inspect(result)}`,
        );
      }

      return result;
    } catch (error) {
      batch.writes.length = mark;

      if (error instanceof Rollback) {
        return Type.tuple([Type.atom("error"), error.reason]);
      }

      throw error;
    } finally {
      openTransactions -= 1;
    }
  },

  "update!/1": (entity) => {
    const result = Elixir_Hologram_DB["update/1"](entity);

    if (resultTagged(result, "ok")) {
      return Type.tupleGet(result, 1);
    }

    const entityType = Model.structTypeName(entity);
    const id = Interpreter.inspect(structField(entity, "id"));

    if (isEntityNotFound(result)) {
      raiseEntityNotFound("update", entityType, id);
    }

    raiseWriteError(
      `cannot update ${entityType} ${id}:\n` +
        refusalLines(entityType, Type.tupleGet(result, 1), putValues(entity)),
      Type.tupleGet(result, 1),
    );
  },

  "update!/3": (entityType, id, changes) => {
    const result = Elixir_Hologram_DB["update/3"](entityType, id, changes);

    if (resultTagged(result, "ok")) {
      return Type.tupleGet(result, 1);
    }

    const type = aliasName(entityType);

    if (isEntityNotFound(result)) {
      raiseEntityNotFound("update", type, Interpreter.inspect(id));
    }

    raiseWriteError(
      `cannot update ${type} ${Interpreter.inspect(id)}:\n` +
        refusalLines(type, Type.tupleGet(result, 1), changeValues(changes)),
      Type.tupleGet(result, 1),
    );
  },

  "update/1": (entity) => {
    const entityType = entityTypeOf(entity, "update");
    const metadata = structField(entity, "__meta__");
    const attributeOps = structField(metadata, "attribute_ops");
    const relationshipOps = structField(metadata, "relationship_ops");

    if (
      Type.mapSize(attributeOps) === 0 &&
      Type.mapSize(relationshipOps) === 0
    ) {
      Interpreter.raiseMisuseError(
        "update takes recorded changes - put values with put_attribute, move counters with " +
          "increment or decrement, and edges with add_relationship or delete_relationship. " +
          "A field set directly on the struct is not recorded: writing the whole struct " +
          "would overwrite concurrent changes to fields you didn't touch.",
      );
    }

    refuseFrameworkFields(
      entityType,
      Type.mapKeys(attributeOps).map((key) => Type.atomToString(key)),
    );

    validateId(structField(entity, "id"));

    const id = Bitstring.toText(structField(entity, "id"));
    const {changes, deltas} = splitAttributeOps(attributeOps);

    // Both halves: a move is as much a write of the column as a put, and a struct built with the
    // value on it rather than read back carries a real number past the stage's own refusal.
    refuseServerOnlyNames(entityType, [
      ...Object.keys(changes),
      ...Object.keys(deltas),
    ]);

    refuseServerOnlySentinel(entityType, changes);

    const batch = currentBatch("update");
    const held = LocalDatabase.getRow(entityType, id);

    // The server locks the row and answers this when there is none. This client can only answer
    // for the rows it holds - which is also what makes a move meaningful, since an increment needs
    // a value to preview against.
    if (held === null) {
      refuseUnsynced("update", entityType);

      return entityNotFound();
    }

    // Before the values are judged, as on the server: a rule reads an invalid value as the stored
    // one, and someone it refuses is told that rather than what's wrong with the value.
    refuseDeniedChange(
      entityType,
      id,
      changes,
      deltas,
      Type.mapKeys(relationshipOps).map((key) =>
        Type.atomToString(Type.tupleGet(key, 0)),
      ),
      () => unmovableCounters(entityType, held, deltas),
    );

    const boxedChanges = Object.entries(changes).map(([name, value]) => [
      Type.atom(name),
      value,
    ]);

    const validation = Elixir_Hologram_Entity["validate/2"](
      Type.alias(entityType),
      Type.map([...boxedChanges, ...refusedAmounts(deltas)]),
    );

    if (!Type.isAtom(validation)) {
      return validation;
    }

    const newData = Model.unboxChanges(entityType, changes);
    const edges = edgeEntries(entity, entityType, relationshipOps);

    // One stamp for the whole call, since it's one change made at one moment. Taken once nothing is
    // left to refuse the update.
    const stamp = Clock.stamp();
    const entries = edges.map((edge) => ({...edge, stamp}));

    if (Object.keys(changes).length > 0 || Object.keys(deltas).length > 0) {
      entries.unshift(
        updateEntry(entity, entityType, id, held, newData, deltas, stamp),
      );
    }

    // One call, several entries: the ones after the first say they came with it, so the server
    // judges them all against the row the call started from, as its own update/1 does.
    appendWrites(
      batch,
      entries.map((entry, index) =>
        index === 0 ? entry : {...entry, same_call: true},
      ),
    );

    // The row as a read would show it now: the overlay folds this batch's writes, so it carries the
    // values put and the moves previewed, with nothing recorded and no relationship loaded.
    return Type.tuple([
      Type.atom("ok"),
      Model.box(entityType, LocalDatabase.getRow(entityType, id)),
    ]);
  },

  // The type-indexed twin of update/1: no struct, so no recorded changes - the changes are given
  // outright.

  "update/3": (entityType, id, changes) => {
    const type = aliasName(entityType);

    if (type === ROLE_GRANT) {
      Interpreter.raiseMisuseError(
        "role grants are written only through grant_role/revoke_role",
      );
    }

    // The changes are judged before the row is looked up, as the server judges them. A type the
    // build carries no entry for has no names to judge them by.
    const pairs = mapNewPairs(changes);
    const carried = modelCarries(type);

    if (carried) {
      refuseFrameworkFields(
        type,
        pairs
          .filter(([key]) => Type.isAtom(key))
          .map(([key]) => Type.atomToString(key)),
      );

      validateChangeNames(type, pairs);
    }

    validateId(id);

    // Refused in the order update/1 refuses them, which it would do again with the row in hand.
    if (carried) {
      const values = Object.fromEntries(
        pairs.map(([key, value]) => [Type.atomToString(key), value]),
      );

      refuseServerOnlyNames(type, Object.keys(values));
      refuseServerOnlySentinel(type, values);
    }

    currentBatch("update");

    const rowId = Bitstring.toText(id);
    const held = LocalDatabase.getRow(type, rowId);

    // Whoever is signed in, a browser write is a client's, which the server locks the row for
    // before it judges a value - the answer Writer.update/3 gives under an acting user. A type the
    // build's model doesn't carry isn't an entity type at all here (#1842).
    if (held === null) {
      if (!carried) {
        Interpreter.raiseMisuseError(
          `cannot update ${type} - no entity with id "${rowId}"`,
        );
      }

      refuseUnsynced("update", type);

      return entityNotFound();
    }

    const entity = Elixir_Hologram_Query_Stage["put_attribute/2"](
      Model.box(type, held),
      Type.map(pairs),
    );

    return Elixir_Hologram_DB["update/1"](entity);
  },
};

export default Elixir_Hologram_DB;
