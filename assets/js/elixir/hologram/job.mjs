"use strict";

import {
  appendWrites,
  createEntity,
  currentBatch,
  entityNotFound,
  raiseWriteError,
  refuseUnsynced,
  structField,
  structValues,
  validateId,
  writeRefusal,
} from "./db.mjs";
import Bitstring from "../../bitstring.mjs";
import * as ManuallyPortedElixirHologramEntity from "./entity.mjs";
import * as ManuallyPortedElixirHologramQueryStage from "./query/stage.mjs";
import Interpreter from "../../interpreter.mjs";
import LocalDatabase from "../../local_database.mjs";
import Model from "../../model.mjs";
import Type from "../../type.mjs";

// Enqueuing and cancelling a job, hand-written for the client the way the data verbs are.
//
// On the wire a job is an ORDINARY CREATE of one of its rows - there is no enqueue op and no
// job-shaped branch in the batch path - so this is Entity.new written through the same create
// every other verb goes through, and the server judges it by its :create rules like any other. What makes it its own
// verb is that a job's create schedules work to run after the batch commits, which is why
// DB.create refuses a job type and points here.
//
// A cancel has an op of its own, since no client can write a job's status: it asks the server to
// cancel the job if it hasn't ended, and the server judges it by the :cancel rules.
//
// Not ported: validate_creatable!/2, the server's early refusal of a job type declaring no allow
// lines under an acting user. The server's AccessDeniedError arrives as the batch's rejection
// instead, which is what 2.7 says about every policy question.
//
// TODO: every build now bakes its rules, so an empty policy here is a job type declaring no allow
// lines and nothing else - the refusal can be ported (#1420).
function applyClaim(job, claim) {
  if (claim === null) {
    return job;
  }

  // trust/1 raises on this tier: the server's authority is not a client's to claim. A job
  // enqueued from server code is where trust: true belongs.
  return ManuallyPortedElixirHologramQueryStage["trust/1"](job);
}

// The job the enqueue writes: constructed the way any entity is, and stamped with who it runs as.
// Built here rather than in each verb so the bang has the job in hand and can name the values a
// refusal objected to.
function build(jobType, values, opts) {
  const type = validateJobType(jobType, "create");

  const job = applyClaim(
    ManuallyPortedElixirHologramEntity["new/2"](jobType, values),
    parseClaim(opts),
  );

  return stampActor(job, type);
}

// The write names the job and nothing else: the server sets the status under its own clock, so there
// is no stamp and nothing it was based on. It's sent whatever status the held row shows, since that
// can be out of date and the server's is the one that counts. A job this client doesn't hold
// answers {:error, :entity_not_found}, as the data verbs do, and one of a type sync never sends is
// refused, as theirs is.
function cancelJob(type, id) {
  validateId(id);

  const jobId = Bitstring.toText(id);
  const batch = currentBatch("cancel");

  if (LocalDatabase.getRow(type, jobId) === null) {
    refuseUnsynced("cancel", type);

    return entityNotFound();
  }

  appendWrites(batch, {
    entity_id: jobId,
    entity_type: type,
    op: "cancel",
  });

  return Type.atom("ok");
}

// null for no claim, or "trust".
function parseClaim(opts) {
  if (Type.isEmptyList(opts)) {
    return null;
  }

  if (
    Type.isList(opts) &&
    Type.isKeywordList(opts) &&
    Type.listLength(opts) === 1
  ) {
    const [key, value] = Type.tupleToArray(Type.listHead(opts));

    if (Type.atomToString(key) === "trust" && Type.isTrue(value)) {
      return "trust";
    }
  }

  Interpreter.raiseMisuseError(
    `Job.create takes trust: true as its only option, got: ${Interpreter.inspect(opts)}`,
  );
}

// The stamp only shows who the job will run as. The write carries no framework field, so it isn't
// sent, and the server decides for itself.
function stampActor(job, type) {
  const {actor_id: actorId, actor_kind: actorKind} = Model.jobActor(
    type,
    LocalDatabase.actorEntityId,
  );

  return Type.mapMerge(
    job,
    Type.map([
      [Type.atom("actor_id"), Model.boxValue(actorId, "id")],
      [Type.atom("actor_kind"), Model.boxValue(actorKind, "enum")],
    ]),
  );
}

// A job type is one the build baked framework fields for - the ones only the framework sets.
// Nothing else carries them, which is the client's whole notion of Reflection.job?/1.
function validateJobType(jobType, verb) {
  const type = Type.isAlias(jobType)
    ? Type.atomToString(jobType).replace(/^Elixir\./, "")
    : null;

  if (type === null || !Model.isEntityType(type)) {
    Interpreter.raiseMisuseError(
      `${Interpreter.inspect(jobType)} is not a job type - Job.${verb} takes a module defined with use Hologram.Job`,
    );
  }

  if (Model.entry(type).frameworkFields.length === 0) {
    Interpreter.raiseMisuseError(
      `${type} is not a job type - Job.${verb} takes a module defined with use Hologram.Job`,
    );
  }

  return type;
}

// The server has no clause for anything but a struct. Here the refusal names what was expected,
// as the data verbs do.
const cancel1 = (job) => {
  if (Model.structTypeName(job) === null) {
    Interpreter.raiseMisuseError(
      `cancel takes a job struct, got: ${Interpreter.inspect(job)}`,
    );
  }

  const type = validateJobType(structField(job, "__struct__"), "cancel");

  return cancelJob(type, structField(job, "id"));
};

const cancel2 = (jobType, id) =>
  cancelJob(validateJobType(jobType, "cancel"), id);

const createBang1 = (jobType) =>
  createBang3(jobType, Type.map([]), Type.list([]));

const createBang2 = (jobType, values) =>
  createBang3(jobType, values, Type.list([]));

const createBang3 = (jobType, values, opts) => {
  const type = validateJobType(jobType, "create");
  const job = build(jobType, values, opts);
  const result = createEntity(job, type);

  const tag = Type.tupleGet(result, 0);
  const payload = Type.tupleGet(result, 1);

  if (Type.isAtom(tag) && Type.atomToString(tag) === "ok") {
    return payload;
  }

  raiseWriteError(
    `cannot create ${type}:\n` + writeRefusal(type, payload, structValues(job)),
    payload,
  );
};

const create1 = (jobType) => create3(jobType, Type.map([]), Type.list([]));

const create2 = (jobType, values) => create3(jobType, values, Type.list([]));

const create3 = (jobType, values, opts) =>
  createEntity(
    build(jobType, values, opts),
    validateJobType(jobType, "create"),
  );

// Sorted, the way every job type's are - the acting user at the enqueue and the reference to that
// user, who the job runs as, the number of the latest attempt, when the job ended, the failure
// record, the node that ran the latest attempt, when the job is next due, when the latest run
// started, and the status.
const frameworkFieldNames = () =>
  Type.list([
    Type.atom("actor"),
    Type.atom("actor_id"),
    Type.atom("actor_kind"),
    Type.atom("attempt"),
    Type.atom("ended_at"),
    Type.atom("error"),
    Type.atom("node"),
    Type.atom("scheduled_at"),
    Type.atom("started_at"),
    Type.atom("status"),
  ]);

export {
  cancel1 as "cancel/1",
  cancel2 as "cancel/2",
  createBang1 as "create!/1",
  createBang2 as "create!/2",
  createBang3 as "create!/3",
  create1 as "create/1",
  create2 as "create/2",
  create3 as "create/3",
  frameworkFieldNames as "framework_field_names/0",
};
