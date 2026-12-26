"use strict";

// Runs the cases of a compiled OTP or Elixir test suite on the page Hologram.Test.StdlibPage
// builds. Mocha loads every file in this folder as a test file, so this one only exports.
//
// The page runs the code that ships, except for a few functions (see defineApplicationControl(),
// defineInternalState(), defineRuntimeStatistics() and defineTimetrapScaleFactor()).

import Bitstring from "../../../assets/js/bitstring.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import ElementRefRegistry from "../../../assets/js/element_ref_registry.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import MemoryStorage from "../../../assets/js/memory_storage.mjs";
import PortedFunctions from "../../../assets/js/ported_functions.mjs";
import ScriptRegistry from "../../../assets/js/script_registry.mjs";
import Type from "../../../assets/js/type.mjs";
import Utils from "../../../assets/js/utils.mjs";
import {
  callRaw,
  callResult,
  encodeOutcome,
  resultJson,
} from "./bytecode_runner.mjs";

// The classes a script's define function takes, the ones PageCode hands to it (see PageCode.#deps).
export const deps = {
  Bitstring,
  ERTS,
  ElementRefRegistry,
  HologramBoxedError,
  HologramInterpreterError,
  Interpreter,
  MemoryStorage,
  Type,
  Utils,
};

const AVAILABLE_INTERNAL_STATE = Type.atom("available_internal_state");
const REDUCTIONS_LEFT = Type.atom("reds_left");

// The scopes and the cases of a suite share the page and its root process, while on the BEAM each
// callback of a scope, and each case with its callbacks, runs in a new process. This clears only the
// dictionary and the tables that process would leave. The tables are dropped without giving them to
// their heirs, since an heir can be the root process itself.
//
// Nothing else can be left while pausable execution is off, since the functions that would leave it
// raise without a scheduler, and the root process is the only one. With it on (#2304) this isn't
// enough: the mailbox, timers, monitors, links and registered names stay behind, and the tables of
// other live processes are dropped, which the BEAM keeps.
function clearProcessState() {
  ERTS.processDictionary.clear();
  ERTS.etsTables.reset();
}

// Whether the init callback returned a config, by Common Test's rules: a proper list of any terms for
// init_per_group, of tuples for init_per_testcase and of pairs for init_per_suite. typeOf comes first,
// since it takes a value that isn't a term too, like one a broken port returns.
function isConfig(value, callbackName) {
  if (Type.typeOf(value) !== "list" || !Type.isProperList(value)) {
    return false;
  }

  if (callbackName === "init_per_group") {
    return true;
  }

  return Type.listToArray(value).every(
    (item) =>
      Type.isTuple(item) &&
      (callbackName !== "init_per_suite" ||
        Type.tupleToArray(item).length === 2),
  );
}

// Replaces application:start/1 and application:stop/1 with ones that answer as the BEAM does for an app
// it can't find and for one that isn't started. The compiled ones call the application controller, which
// the client doesn't have, so a suite that starts sasl or os_mon in init_per_suite would exit there and
// run none of its cases. With these answers it goes on without them. To be removed once the client has
// an application controller.
function defineApplicationControl() {
  Interpreter.defineErlangFunction("application", "start", 1, (app) =>
    Type.tuple([
      Type.atom("error"),
      Type.tuple([
        Type.charlist("no such file or directory"),
        Type.charlist(`${Type.atomToString(app)}.app`),
      ]),
    ]),
  );

  Interpreter.defineErlangFunction("application", "stop", 1, (app) =>
    Type.tuple([
      Type.atom("error"),
      Type.tuple([Type.atom("not_started"), app]),
    ]),
  );
}

// Replaces the two functions behind the BEAM's debug switch, which only OTP's tests use, so they aren't
// ported. A case turns the switch on and then sets things the client doesn't have, like the reductions
// a process has left, while what it checks can still hold. So setting always succeeds and does
// nothing, and the switch always reads as on. The reductions left always read as 4000, a full slice on
// the BEAM, since the client never pauses in the middle of a function to use them up. Any other state
// raises, since the client has no answer.
function defineInternalState() {
  Interpreter.defineErlangFunction(
    "erts_debug",
    "get_internal_state",
    1,
    (item) => {
      if (Interpreter.isStrictlyEqual(item, REDUCTIONS_LEFT)) {
        return Type.integer(4000);
      }

      if (!Interpreter.isStrictlyEqual(item, AVAILABLE_INTERNAL_STATE)) {
        Interpreter.raiseBifError(
          "badarg",
          "erts_debug",
          "get_internal_state",
          [item],
          null,
        );
      }

      return Type.boolean(true);
    },
  );

  Interpreter.defineErlangFunction(
    "erts_debug",
    "set_internal_state",
    2,
    (_item, _value) => Type.boolean(true),
  );
}

// Replaces erlang:statistics/1, which the client doesn't have yet, with one that answers only for
// runtime. pseudoknot_SUITE times itself with it and checks nothing about the time. The page's clock
// stands for the CPU time, which the browser doesn't tell. To be removed once #2312 ports the function.
function defineRuntimeStatistics() {
  let lastTime = 0;

  Interpreter.defineErlangFunction("erlang", "statistics", 1, (item) => {
    if (!Interpreter.isStrictlyEqual(item, Type.atom("runtime"))) {
      Interpreter.raiseNotYetPortedError("erlang", "statistics", 1);
    }

    const time = Math.floor(performance.now());
    const timeSinceLastCall = time - lastTime;
    lastTime = time;

    return Type.tuple([Type.integer(time), Type.integer(timeSinceLastCall)]);
  });
}

// Replaces test_server:timetrap_scale_factor/0 with one that answers as on a regular build of the BEAM.
// The compiled one asks the VM whether it's a debug build or runs under a tool that slows it down, which
// the client can't answer. The cases use the factor only to scale their work or their time limits.
function defineTimetrapScaleFactor() {
  Interpreter.defineErlangFunction(
    "test_server",
    "timetrap_scale_factor",
    0,
    () => Type.integer(1),
  );
}

function moduleProxy(module) {
  return (
    globalThis[Interpreter.moduleJsName(module)] ??
    Interpreter.missingModule(module)
  );
}

// The tags of the {tag, reason} pairs an end callback can return to fail. Common Test takes only
// {fail, _} from end_per_testcase, and all three from a scope's end callback.
const CASE_FAILURE_TAGS = ["fail"];
const SCOPE_FAILURE_TAGS = ["EXIT", "fail", "failed"];

// Calls the end callback when the suite has it. Returns its result as JSON when it raised, or
// returned a pair with one of the tags or a value that isn't a term, and undefined otherwise.
async function runEnd(callbacks, module, name, args, failureTags) {
  if (!callbacks.includes(`${name}/${args.length}`)) {
    return undefined;
  }

  const outcome = await callRaw(moduleProxy(module), name, args, true);
  const result = encodeOutcome(outcome);

  // Checked first, since isRecordTuple can throw on a value that isn't a term.
  const isFailure =
    !("ok" in result) ||
    failureTags.some((tag) => Type.isRecordTuple(outcome.returned, tag, 2));

  return isFailure ? resultJson(result) : undefined;
}

// Calls the init callback, whose last arg is the config, when the suite has it. Returns the config
// to go on with, which is the given one without the callback, or the callback's result as JSON when
// it returned no config.
async function runInit(callbacks, module, name, args) {
  if (!callbacks.includes(`${name}/${args.length}`)) {
    return {config: args.at(-1)};
  }

  const outcome = await callRaw(moduleProxy(module), name, args, true);

  return "thrown" in outcome || !isConfig(outcome.returned, name)
    ? {result: resultJson(encodeOutcome(outcome))}
    : {config: outcome.returned};
}

// The functions below take the state of the suite's run:
// - callbacks: the suite's callbacks as "name/arity".
// - configs: the config each open scope gave, innermost last, after the one the suite starts with. A
//   scope is the suite itself or one of its groups.
//
// They return a JSON object with a key for each step that has something to tell, with the step's
// result as JSON in the format of Hologram.Test.BytecodeRunner:
// - init: only when the init callback didn't return a config.
// - case: whenever the case ran.
// - end: only when the end callback raised, or returned a failure or a value that isn't a term.
//
// The steps are awaited, since they can be compiled as async.

// Calls end_per_group with the config of the innermost open scope, or end_per_suite when the group
// is null, and closes the scope.
export async function closeScope({callbacks, configs}, module, group) {
  clearProcessState();

  const config = configs.pop();

  const [name, args] =
    group === null
      ? ["end_per_suite", [config]]
      : ["end_per_group", [Type.atom(group), config]];

  const end = await runEnd(callbacks, module, name, args, SCOPE_FAILURE_TAGS);

  return JSON.stringify({end});
}

// Calls init_per_group with the config of the innermost open scope, or init_per_suite when the group
// is null, and opens the scope with the config it returned. Without one the scope stays closed.
export async function openScope({callbacks, configs}, module, group) {
  clearProcessState();

  const [name, args] =
    group === null
      ? ["init_per_suite", [configs.at(-1)]]
      : ["init_per_group", [Type.atom(group), configs.at(-1)]];

  const {config, result} = await runInit(callbacks, module, name, args);

  if (result === undefined) {
    configs.push(config);
  }

  return JSON.stringify({init: result});
}

// Runs the case as Common Test does, between init_per_testcase, which gets the config of the
// innermost open scope, and end_per_testcase. The case and end_per_testcase get the config
// init_per_testcase returned, and don't run without one.
export async function runCase({callbacks, configs}, module, name) {
  clearProcessState();

  const nameAtom = Type.atom(name);

  const {config, result} = await runInit(
    callbacks,
    module,
    "init_per_testcase",
    [nameAtom, configs.at(-1)],
  );

  if (result !== undefined) {
    return JSON.stringify({init: result});
  }

  const caseResult = resultJson(
    await callResult(moduleProxy(module), name, [config], true),
  );

  const end = await runEnd(
    callbacks,
    module,
    "end_per_testcase",
    [nameAtom, config],
    CASE_FAILURE_TAGS,
  );

  return JSON.stringify({case: caseResult, end});
}

// Does what the runtime script and Hologram.run() do for the functions of a page, without mounting
// one.
export function start({appVersions, config, pcre2Version}) {
  globalThis.Hologram.config = config;
  ERTS.appVersions = appVersions;
  ERTS.pcre2Version = pcre2Version;

  PortedFunctions.define();
  ScriptRegistry.defineLoaded(deps);

  // The last step of ct:log and ct:pal. It isn't compiled for the page, and it sends the message to
  // Common Test's logger process, which the client doesn't have. So the message is dropped.
  moduleProxy("ct_logs")["cast/1"] = () => Type.atom("ok");

  // These come last, so that they replace the compiled functions.
  defineApplicationControl();
  defineInternalState();
  defineRuntimeStatistics();
  defineTimetrapScaleFactor();
}
