"use strict";

// Runs the cases of a compiled OTP or Elixir test suite on the page Hologram.Test.StdlibPage
// builds. Mocha loads every file in this folder as a test file, so this one only exports.
//
// The page runs the code that ships, except for a few functions (see defineApplicationControl(),
// defineFileCompiler(), defineInternalState(), defineMemoryInfo(), definePropertyTests(),
// defineProtocolImpls(), defineRuntimeStatistics(), defineTimeZoneCommand(), defineTraceSessions() and
// the replacements in start()).

import Bitstring from "../../../assets/js/bitstring.mjs";
import DroppedFileRegistry from "../../../assets/js/dropped_file_registry.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import ElementRefRegistry from "../../../assets/js/element_ref_registry.mjs";
import ErrorPorts from "../../../assets/js/elixir/error_ports.mjs";
import FileSystem from "../../../assets/js/file_system.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";
import Inspector from "../../../assets/js/inspector.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import MemoryStorage from "../../../assets/js/memory_storage.mjs";
import PortedFunctions from "../../../assets/js/ported_functions.mjs";
import ProcessExit from "../../../assets/js/errors/process_exit.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import ScriptRegistry from "../../../assets/js/script_registry.mjs";
import Type from "../../../assets/js/type.mjs";
import Utils from "../../../assets/js/utils.mjs";
import WaitingCall from "../../../assets/js/erts/waiting_call.mjs";
import {
  callRaw,
  encodeOutcome,
  finishedResult,
  resultJson,
} from "./bytecode_runner.mjs";

// The classes a script's define function takes, the ones PageCode hands to it (see scriptDeps()).
export const deps = {
  Bitstring,
  DroppedFileRegistry,
  ERTS,
  ElementRefRegistry,
  HologramBoxedError,
  HologramInterpreterError,
  Inspector,
  Interpreter,
  MemoryStorage,
  Type,
  Utils,
  WaitingCall,
};

const AVAILABLE_INTERNAL_STATE = Type.atom("available_internal_state");
const ETS_FORCE_TRAP = Type.atom("ets_force_trap");
const REDUCTIONS_LEFT = Type.atom("reds_left");
const REGEX_YIELD_COVERAGE = Type.atom("re_yield_coverage");

// The atoms the property tests draw from in place of the BEAM's atom table. They have the kinds of names
// that are easy to get wrong: an empty one, ones with spaces, quotes or upper case, Elixir's module names,
// and ones with characters of two, three and four bytes in UTF-8. None starts with $, since ct_proper_ext
// skips those.
const PROPERTY_TEST_ATOMS = [
  "",
  " ",
  "'",
  "+",
  "0",
  "==",
  "A",
  "Elixir",
  "Elixir.Enum",
  "Elixir.Hologram.Page",
  "Elixir.String.Chars",
  "EXIT",
  "Hello World",
  "UPPER",
  "[]",
  "_",
  "a",
  "a b",
  "a\nb",
  "aa",
  "ab",
  "and",
  "atom_with_a_name_that_is_much_longer_than_the_names_of_the_other_atoms",
  "b",
  "badarg",
  "camelCase",
  "error",
  "erlang",
  "false",
  "foo",
  "foo@bar",
  "infinity",
  "lists",
  "nil",
  "node@host",
  "ok",
  "true",
  "undefined",
  "with-dash",
  "with.dot",
  'with"quote',
  "z",
  "{}",
  "é",
  "ÿ",
  "ż",
  "привет",
  "日本語",
  "한국어",
  "😀",
].map((name) => Type.atom(name));

// How many entries ExUnit's runner gives the stacktraces of the tests by default.
const EX_UNIT_BACKTRACE_DEPTH = 20;

// How many characters of what a failed case printed go in its result.
const MAX_OUTPUT_LENGTH = 10_000;

// The time zone Hologram.Test.StdlibRunner sets in the browser.
const TIME_ZONE = "Europe/Warsaw";

// What the random numbers of the property tests are seeded from (see definePropertyTests()): the case that
// runs, and how many times PropEr has started a check in it.
const propertySeed = {checks: 0, module: "", name: ""};

// The client's folder for the app's files, the only one it can write to.
const FILES_DIR = "/$hologram/files";

// The scopes and the cases of a suite share the page, and with pausable execution off its root process
// too, while on the BEAM each callback of a scope, and each case with its callbacks, runs in a new
// process. This clears what the ones before left, like tables, global names, global locks, and the
// dictionary and the mailbox of the root process. The tables are dropped without giving them to their
// heirs, since an heir can be the root process itself.
//
// With pausable execution on it ends every other process, with its tables and its names.
// The BEAM keeps the ones an init callback left running on purpose, so a case that needs such a process
// fails here. No suite that runs today has one (the benchmark group of ets_SUITE would, but OTP leaves
// it out of the suite's cases).
//
// With it off there is nothing but the dictionary, the tables, the global names and the global locks to
// clear, since the functions that would leave anything else raise without a scheduler, and the root
// process is the only one.
//
// The system flags are reset too, like the depth of stacktraces, which for an ExUnit suite goes back to
// the one ExUnit's runner sets. The BEAM keeps them for the whole node, so there a case that changes one
// changes it for the cases after it.
function clearProcessState(kind) {
  ERTS.callStack.backtraceDepth =
    kind === "elixir"
      ? EX_UNIT_BACKTRACE_DEPTH
      : ERTS.callStack.DEFAULT_BACKTRACE_DEPTH;

  ERTS.systemFlags.reset();

  if (ERTS.scheduler !== null) {
    ERTS.scheduler.reset();
    return;
  }

  ERTS.processDictionary.clear();
  ERTS.etsTables.reset();
  ERTS.globalNames.reset();
}

// A copy of the application env that later changes don't reach. The values are terms, which don't change.
function copyEnv(env) {
  return new Map(Array.from(env, ([app, entries]) => [app, new Map(entries)]));
}

// Puts the application env back to the one the setup_all callbacks of the open scope left, which their
// tests start with. On the BEAM a test also sees what the tests before it changed, but here a case that
// runs again in a new browser would then start with another env.
function restoreScopeEnv(scopeEnv) {
  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  const env = ERTS.applicationEnv.data;
  env.clear();

  for (const [app, entries] of copyEnv(scopeEnv)) {
    env.set(app, entries);
  }
}

// Puts the application env back to the one Elixir's tests start with: the client's own, the timeouts
// of ExUnit and what Elixir's test helper sets, which runs only when the suite is compiled. The env
// outlives a scope otherwise, so one that changes it would change it for the scopes after it.
function resetExUnitEnv() {
  ERTS.applicationEnv.clear();

  const entries = [
    ["elixir", "ansi_enabled", Type.boolean(true)],
    ["ex_unit", "assert_receive_timeout", Type.integer(300)],
    ["ex_unit", "refute_receive_timeout", Type.integer(100)],
  ];

  ERTS.applicationEnv.putAll(
    entries.map(([app, key, value]) => [Type.atom(app), Type.atom(key), value]),
  );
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
  replaceFunction("application", "start", 1, (app) =>
    Type.tuple([
      Type.atom("error"),
      Type.tuple([
        Type.charlist("no such file or directory"),
        Type.charlist(`${Type.atomToString(app)}.app`),
      ]),
    ]),
  );

  replaceFunction("application", "stop", 1, (app) =>
    Type.tuple([
      Type.atom("error"),
      Type.tuple([Type.atom("not_started"), app]),
    ]),
  );
}

// Replaces compile:file/1 with one that compiles nothing, since the client has neither the compiler nor
// files. The suites call it in their init callbacks for a module in their data dir, which is on the page
// already when the suite's test names it in :called (see Hologram.Test.StdlibCase). It returns what the
// real one does: the module when the page has it, and the bare error for a file it can't compile. It
// takes only a string without an extension or with .erl, as the suites give.
function defineFileCompiler() {
  replaceFunction("compile", "file", 1, (path) => {
    const module = Type.listToArray(path)
      .map((codePoint) => String.fromCodePoint(Type.integerToNumber(codePoint)))
      .join("")
      .split("/")
      .at(-1)
      .replace(/\.erl$/, "");

    return Interpreter.moduleJsName(module) in globalThis
      ? Type.tuple([Type.atom("ok"), Type.atom(module)])
      : Type.atom("error");
  });
}

// Replaces the two functions behind the BEAM's debug switch, which only OTP's tests use, so they aren't
// ported. A case turns the switch on and then sets things the client doesn't have, like the reductions
// a process has left, while what it checks can still hold. So setting succeeds and does nothing, and the
// switch always reads as on. Only forcing the functions of ets to pause answers that it isn't supported,
// as on a regular build of the BEAM, since only a debug build can do it. The reductions left always read
// as 4000, a full slice on the BEAM, since the client never pauses in the middle of a function to use
// them up. The count of the places where a regex yields always reads as undefined, as on a regular build
// of the BEAM, since only a debug build keeps it. The status of a process is the one the scheduler has,
// or undefined once the process has ended. The links and the monitors of a process are the scheduler's
// too (see linkRows() and monitorRows()), so the cases can check that none is left behind. Any other
// state raises, since the client has no answer.
function defineInternalState() {
  replaceFunction("erts_debug", "get_internal_state", 1, (item) => {
    if (Interpreter.isStrictlyEqual(item, REDUCTIONS_LEFT)) {
      return Type.integer(4000);
    }

    if (Interpreter.isStrictlyEqual(item, REGEX_YIELD_COVERAGE)) {
      return Type.atom("undefined");
    }

    if (Type.isRecordTuple(item, "process_status", 2)) {
      const pid = Type.tupleGet(item, 1);
      const process = Type.isPid(pid) ? Scheduler.lookup(pid) : null;

      return Type.atom(process === null ? "undefined" : process.status);
    }

    if (Type.isRecordTuple(item, "link_list", 2)) {
      const rows = internalStateRows(Type.tupleGet(item, 1), linkRows);

      if (rows !== null) {
        return rows;
      }
    }

    if (Type.isRecordTuple(item, "monitor_list", 2)) {
      const rows = internalStateRows(Type.tupleGet(item, 1), monitorRows);

      if (rows !== null) {
        return rows;
      }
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
  });

  replaceFunction("erts_debug", "set_internal_state", 2, (item, _value) =>
    Interpreter.isStrictlyEqual(item, ETS_FORCE_TRAP)
      ? Type.atom("notsup")
      : Type.boolean(true),
  );
}

// Replaces the function ets_SUITE reads the sizes of the BEAM's memory blocks with, which only OTP's tests
// use, so it isn't ported. It answers as a BEAM that runs without its own allocators, as the client does,
// so the cases compare only what ets:info/2 tells about the tables.
function defineMemoryInfo() {
  replaceFunction("erts_debug", "alloc_blocks_size", 1, (_allocator) =>
    Type.atom("undefined"),
  );
}

// Returns the list of the rows the function gives for the process with the PID. It's empty for a process
// that has ended, and for the client's own node, which has no connection to itself that could hold links
// or monitors. Returns null for anything else, which the BEAM raises badarg for.
function internalStateRows(item, processRows) {
  if (Type.isPid(item)) {
    const process = Scheduler.lookup(item);

    return Type.list(process === null ? [] : processRows(process));
  }

  return Interpreter.isStrictlyEqual(
    item,
    Type.atom(ERTS.nodeTable.CLIENT_NODE),
  )
    ? Type.list()
    : null;
}

// Returns the links of the process as the BEAM's {erl_link, type, pid, state, id} tuples. The id is the
// link's address in memory there, so any number that differs from the others stands for it.
function linkRows(process) {
  return [...(process.links?.values() ?? [])].map(({pid}, index) =>
    Type.tuple([
      Type.atom("erl_link"),
      Type.atom("process"),
      pid,
      Type.atom("linked"),
      Type.integer(index),
    ]),
  );
}

// Returns the seed of the next check PropEr starts, as the three integers rand:seed/2 takes.
function nextPropertySeed() {
  const {checks, module, name} = propertySeed;
  const hash = moduleProxy("erlang")["phash2/1"];

  propertySeed.checks += 1;

  return Type.tuple([
    hash(Type.atom(module)),
    hash(Type.atom(name)),
    Type.integer(checks),
  ]);
}

// Returns the atom of PROPERTY_TEST_ATOMS the binary refers to by its index in the atom table, as
// <<131, 75, Index:24>>, or null for any other term.
function tableAtom(binary) {
  if (!Type.isBinary(binary)) {
    return null;
  }

  const bytes = Bitstring.toBytes(binary);

  return bytes.length === 5 && bytes[0] === 131 && bytes[1] === 75
    ? PROPERTY_TEST_ATOMS[(bytes[2] << 16) | (bytes[3] << 8) | bytes[4]]
    : null;
}

// Returns the monitors the process made, then the ones on it, as the BEAM's
// {erl_monitor, type, direction, ref, other, name} tuples. The other is the PID on the monitor's other
// side, or the monitored item when that isn't a process, like clock_service. The name is the one the
// process was monitored by, or an empty list.
function monitorRows(process) {
  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  const row = ({item, ref, type}, direction, other) =>
    Type.tuple([
      Type.atom("erl_monitor"),
      type,
      Type.atom(direction),
      ref,
      other,
      // A process monitored by its name has the item {name, node}.
      Type.isTuple(item) ? Type.tupleGet(item, 0) : Type.list(),
    ]);

  return [
    ...[...(process.monitors?.values() ?? [])].map((monitor) =>
      row(monitor, "origin", monitor.target?.pid ?? monitor.item),
    ),
    ...[...(process.monitoredBy?.values() ?? [])].map((monitor) =>
      row(monitor, "target", monitor.owner.pid),
    ),
  ];
}

// Lets the property tests run with PropEr, on a page that has proper:quickcheck/1, which
// ct_property_test:quickcheck/2 calls by a name known only at run time (see :called in
// Hologram.Test.StdlibCase):
// - ct_property_test:init_per_suite/1 looks for the tool and compiles the property modules in files, which
//   the page has neither of. The runner has compiled the modules, so this one only names the tool.
// - PropEr seeds its random numbers from the clock at the start of each check, unless the process has a seed.
//   Here the seed comes from the suite, the case and the number of the check in the case, so that each run
//   draws the same numbers, and the checks of different cases, or of one case, different ones. A property
//   that reads the clock, like the ones of calendar_prop, can still get other values in each run, and so can
//   the ones of ets_prop, which pick a key with erlang:unique_integer/0.
// - ct_proper_ext draws atoms from the BEAM's atom table, by an index below the atom count that only the
//   BEAM's external term format can look up. Here both answer from a fixed list. Only a page with
//   ct_proper_ext gets these, so that other suites keep the real answers.
function definePropertyTests() {
  // A property module calls other functions of proper, so the module alone can be there without :called.
  if ("quickcheck/1" in moduleProxy("proper")) {
    replaceFunction("ct_property_test", "init_per_suite", 1, (config) =>
      Type.cons(
        Type.tuple([Type.atom("property_test_tool"), Type.atom("proper")]),
        config,
      ),
    );

    const restart = moduleProxy("proper_arith")["rand_restart/1"];

    replaceFunction("proper_arith", "rand_restart", 1, (_clockSeed) =>
      restart(nextPropertySeed()),
    );
  }

  if (Interpreter.moduleJsName("ct_proper_ext") in globalThis) {
    replaceSomeCalls("erlang", "system_info", 1, (item) =>
      Interpreter.isStrictlyEqual(item, Type.atom("atom_count"))
        ? Type.integer(PROPERTY_TEST_ATOMS.length)
        : null,
    );

    replaceSomeCalls("erlang", "binary_to_term", 1, tableAtom);
  }
}

// Replaces __protocol__/1 of the protocols with one that answers as if they weren't consolidated, since
// Elixir runs its own tests without consolidation. Protocol.UndefinedError lists the implementations of
// a consolidated protocol in its message, which Elixir's tests don't expect. The dispatch stays
// consolidated, as in an app. The given protocols, which the test file consolidates itself, keep their
// answers.
function defineProtocolImpls(consolidatedProtocols) {
  const keptNames = new Set(
    consolidatedProtocols.map((protocol) => Interpreter.moduleJsName(protocol)),
  );

  const consolidated = Type.atom("consolidated?");
  const impls = Type.atom("impls");

  for (const [name, proxy] of Object.entries(globalThis)) {
    // The proxy gives a function that raises for one the module doesn't have, so it's asked with in.
    if (
      !name.startsWith("Elixir_") ||
      keptNames.has(name) ||
      !("__protocol__/1" in proxy)
    ) {
      continue;
    }

    const compiled = proxy["__protocol__/1"];

    const replacement = (item) => {
      if (Interpreter.isStrictlyEqual(item, consolidated)) {
        return Type.boolean(false);
      }

      if (Interpreter.isStrictlyEqual(item, impls)) {
        return Type.atom("not_consolidated");
      }

      return compiled(item);
    };

    addEntry(replacement, 1);
    proxy["__protocol__/1"] = replacement;
  }
}

// Replaces erlang:statistics/1, which the client doesn't have yet, with one that answers only for
// runtime. pseudoknot_SUITE times itself with it and checks nothing about the time. The page's clock
// stands for the CPU time, which the browser doesn't tell. To be removed once #3337 ports the function,
// since it would hide the real one from statistics_SUITE.
function defineRuntimeStatistics() {
  let lastTime = 0;

  replaceFunction("erlang", "statistics", 1, (item) => {
    if (!Interpreter.isStrictlyEqual(item, Type.atom("runtime"))) {
      Interpreter.raiseNotYetPortedError("erlang", "statistics", 1);
    }

    const time = Math.floor(performance.now());
    const timeSinceLastCall = time - lastTime;
    lastTime = time;

    return Type.tuple([Type.integer(time), Type.integer(timeSinceLastCall)]);
  });
}

// Answers the OS command the suites ask for the time zone's name with, since the browser can't run one,
// and they check the local time only in a zone they know. The answer holds only for the zone the runner
// sets, so in any other one the command fails, like every other command. The name is the one the zone has
// in winter, and the suites take it in summer too.
function defineTimeZoneCommand() {
  const zoneCommand = Type.charlist("date '+%Z'");

  replaceSomeCalls("os", "cmd", 1, (command) =>
    Interpreter.isStrictlyEqual(command, zoneCommand) &&
    Intl.DateTimeFormat().resolvedOptions().timeZone === TIME_ZONE
      ? Type.charlist("CET\n")
      : null,
  );
}

// Calls the function, and returns its result with all the text written to the standard output devices until
// it settles. The text still goes to the console, with the line breaks handled as StandardDevices does, but
// without the styles of ANSI codes, and with warnings as errors. The reports of crashed processes aren't
// recorded, since the scheduler writes them to the console itself.
async function recordOutput(fun) {
  const {standardDevices} = ERTS;
  let heldDevice = null;
  let heldText = "";
  let heldTimeout = null;
  let output = "";

  const print = (device, text) =>
    device === "user" ? console.log("%s", text) : console.error("%s", text);

  const flush = () => {
    clearTimeout(heldTimeout);
    heldTimeout = null;

    if (heldText !== "") {
      print(heldDevice, heldText);
      heldText = "";
    }
  };

  standardDevices.terminal = {
    write(text, device) {
      output += text;

      if (heldDevice !== device) {
        flush();
        heldDevice = device;
      }

      const lines = (heldText + text).split("\n");
      heldText = lines.pop();

      if (lines.length > 0) {
        print(device, lines.join("\n"));
      }

      // Shows an unfinished line also when the case never settles.
      heldTimeout ??= setTimeout(flush, 0);
    },
  };

  try {
    const result = await fun();

    return {output, result};
  } finally {
    flush();
    standardDevices.terminal = null;
  }
}

// Returns the text, without its start when it's too long, since what a case prints last is the closest to
// its failure, like the smallest failing input PropEr finds.
function cutOutput(text) {
  if (text.length <= MAX_OUTPUT_LENGTH) {
    return text;
  }

  // The cut can split a surrogate pair, which the runner couldn't decode.
  const end = text.slice(-MAX_OUTPUT_LENGTH).toWellFormed();

  return `[the first ${text.length - MAX_OUTPUT_LENGTH} characters are cut]\n${end}`;
}

// Gives the plain function an entry block, since pausable code enters a function it takes for a pausable
// one through its entry, with the args in the registers (see Interpreter.definePausableFunction()).
function addEntry(fun, arity) {
  fun.entry = plainEntry(fun, arity);
}

// Returns an entry block that calls the plain function.
function plainEntry(fun, arity) {
  return (stack) => {
    const x = ERTS.scheduler.state.x;
    x[0] = fun(...x.slice(0, arity));

    return stack.pop();
  };
}

// Puts the function in place of the compiled one, which can be a pausable one.
function replaceFunction(module, name, arity, fun) {
  addEntry(Interpreter.defineErlangFunction(module, name, arity, fun), arity);
}

// Answers some calls of the function in place of the one on the page, which still gets the calls answer
// returns null for. A page that doesn't have the function doesn't call it.
function replaceSomeCalls(module, name, arity, answer) {
  const proxy = moduleProxy(module);
  const key = `${name}/${arity}`;

  // Asked first, since the proxy gives a function that raises for one it doesn't have.
  if (!(key in proxy)) {
    return;
  }

  const original = proxy[key];
  const replacement = (...args) => answer(...args) ?? original(...args);

  addEntry(replacement, arity);
  proxy[key] = replacement;
}

// Replaces three functions of trace_sessions, a helper module of the suites that trace, with ones that do
// nothing. The real ones list the trace sessions with trace:session_info/1 and talk to a controller
// process, which the client can't do, so a suite that calls them would run none of its cases, even the
// ones that don't trace. To be removed once the client can trace (#2329).
function defineTraceSessions() {
  replaceFunction(
    "trace_sessions",
    "init_per_suite",
    2,
    (config, _suiteModule) => config,
  );

  replaceFunction("trace_sessions", "end_per_suite", 1, (_config) =>
    Type.atom("ok"),
  );

  replaceFunction("trace_sessions", "end_per_testcase", 1, (_config) =>
    Type.boolean(true),
  );
}

// The steps of a case or a scope are written as a generator, which runSteps() runs. It yields each call
// to make as {module, name, args}, with the names as strings, and gets the call's outcome back, as
// callRaw returns it. A step can also be {promise}, which the run waits for, with the value it resolves
// to or the error it's rejected with as the outcome. What the generator returns is the result of the run.
//
// All the steps run in one process, which can wait for a message, as in Common Test and in ExUnit. A
// step {end: reason} ends it with the reason, and the next steps run in a new one. With pausable
// execution off there is no scheduler, so they run in the root process, where a step that has to wait
// fails, and which no step can end.
//
// The kind is the one of the suite (see the run's state below). For an ExUnit suite the steps have a
// caller in stacktraces (see pushRunnerFrame()).
function runSteps(steps, kind) {
  return ERTS.scheduler === null
    ? runStepsInRootProcess(steps, kind)
    : runStepsInProcess(steps, kind);
}

// For an ExUnit suite, pushes the frame of the function of ExUnit's runner that calls a test, since on the
// BEAM the test is never the outermost function. Elixir drops the outermost one from the stacktrace of an
// error in evaluated code, which would be the test itself here. A Common Test suite gets no such frame,
// so its cases have fewer callers than on the BEAM. Returns whether it pushed one.
function pushRunnerFrame(kind) {
  if (kind !== "elixir") {
    return false;
  }

  ERTS.callStack.push(
    ERTS.callStack.newFrame("Elixir.ExUnit.Runner", "exec_test", 2),
  );

  return true;
}

// Gives the generator the outcome of its last step, if any. Returns the next call it yields, or the
// result it returns when it's over.
function resumeSteps(steps, outcome) {
  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  const {done, value} = steps.next(outcome);

  return {isOver: done, yielded: value};
}

async function runStepsInRootProcess(steps, kind) {
  const hasRunnerFrame = pushRunnerFrame(kind);

  try {
    let {isOver, yielded} = resumeSteps(steps);

    while (!isOver) {
      const outcome = await runStepInRootProcess(yielded);
      ({isOver, yielded} = resumeSteps(steps, outcome));
    }

    return yielded;
  } finally {
    if (hasRunnerFrame) {
      ERTS.callStack.pop();
    }
  }
}

async function runStepInRootProcess({promise, module, name, args}) {
  if (promise === undefined) {
    return callRaw(moduleProxy(module), name, args);
  }

  return promise.then(
    (returned) => ({returned}),
    (error) => ({thrown: error}),
  );
}

// Runs the steps in a new process, and returns once it has ended. One that waits forever never ends, so
// the runner's time limit ends the run.
//
// A step can end the process too, with an exit signal or an error that blocks can't catch. The step's
// outcome is then the process's own, and a new process goes on with the next step, as Common Test runs
// end_per_testcase in a new process when the one of the case has died (but not when it was killed: the
// page runs it then too). It fails such a case even when the process ended normally, as one that
// hibernated does, so the same goes for a step here. A step {end: reason} ends the process on purpose, and
// its outcome is the process's own too.
async function runStepsInProcess(steps, kind) {
  // isOver tells whether the generator has returned or thrown. outcome is the one of the last step, or
  // of the whole run at the end.
  const run = {isOver: false, outcome: undefined, steps};

  while (!run.isOver) {
    const process = Scheduler.spawn((stack) => {
      // It goes away with the process.
      pushRunnerFrame(kind);

      return enterNextStep(stack, run);
    }, []);

    Scheduler.run();

    while (["runnable", "running", "waiting"].includes(process.status)) {
      await new Promise((resolve) => setTimeout(resolve, 1));
    }

    try {
      const returned = finishedResult(process);

      if (!run.isOver) {
        throw new ProcessExit(Type.atom("normal"));
      }

      run.outcome = {returned};
    } catch (error) {
      run.outcome = {thrown: error};
    }
  }

  if ("thrown" in run.outcome) {
    throw run.outcome.thrown;
  }

  return run.outcome.returned;
}

// Ends a block of the steps' process with the call or the wait of the next step, or with the result of
// the run when there is none. The generator runs in the process too. The run waits on the stack for the
// step's outcome, below everything a call pushes.
function enterNextStep(stack, run) {
  const x = ERTS.scheduler.state.x;

  // Set first, so that it's right when the generator throws.
  run.isOver = true;
  const {isOver, yielded} = resumeSteps(run.steps, run.outcome);
  run.isOver = isOver;

  if (isOver) {
    x[0] = yielded;
    return stack.pop();
  }

  const {end, promise, module, name, args} = yielded;

  // The loop ends the process, since nothing catches the exit.
  if (end !== undefined) {
    throw new ProcessExit(end);
  }

  // A function that catches errors is always pushed with a label. leaveStep doesn't read it.
  if (promise !== undefined) {
    stack.push(run, leaveStep, 0);
    return Scheduler.awaitTerm(promise, stack.pop());
  }

  const proxy = moduleProxy(module);
  const key = `${name}/${args.length}`;
  const fun = proxy[key];

  // Asked with in, since the proxy gives a stub with an entry for a function it doesn't have. A function
  // that can't pause has no entry, so it gets one here. The page's function stays without it, since
  // compiled code that can't pause calls it directly.
  const entry =
    (key in proxy ? fun.entry : undefined) ?? plainEntry(fun, args.length);

  args.forEach((arg, index) => {
    x[index] = arg;
  });

  stack.push(run, leaveStep, 0);

  return entry;
}

// The continuation of a step, which gets its result or the error it ended with.
function leaveStep(stack, _label, thrown) {
  const run = stack.pop();

  run.outcome =
    thrown === undefined ? {returned: ERTS.scheduler.state.x[0]} : {thrown};

  return enterNextStep(stack, run);
}

leaveStep.catches = true;

// A step that calls the function and returns its result, or throws what it throws.
function* callOrThrow(module, name, args) {
  return yield* resultOrThrow({module, name, args});
}

// Runs the step and returns its result, or throws what it ended with.
function* resultOrThrow(step) {
  const outcome = yield step;

  if ("thrown" in outcome) {
    throw outcome.thrown;
  }

  return outcome.returned;
}

// A step that waits for the promise and returns its value, or throws what it's rejected with.
function* waitFor(promise) {
  return yield* resultOrThrow({promise});
}

// Removes the file or the directory with all that is in it, when it's there.
async function removeTree(path) {
  const listing = await FileSystem.listDirectory(path);

  if (!Type.isRecordTuple(listing, "ok", 2)) {
    await FileSystem.deleteFile(path);
    return;
  }

  for (const name of Type.listToArray(Type.tupleGet(listing, 1))) {
    const codepoints = Type.listToArray(name).map(Type.integerToNumber);
    await removeTree(`${path}/${String.fromCodePoint(...codepoints)}`);
  }

  await FileSystem.deleteDirectory(path);
}

// Makes the directory anew, with the ones it's in. It has to be in FILES_DIR.
async function makeEmptyDirectory(path) {
  await removeTree(path);

  let current = FILES_DIR;
  let result;

  for (const name of path.slice(FILES_DIR.length + 1).split("/")) {
    current += `/${name}`;
    result = await FileSystem.makeDirectory(current);
  }

  if (!Type.isRecordTuple(result, "ok", 2)) {
    throw new Error(`can't make ${path}: ${Interpreter.inspect(result)}`);
  }
}

function moduleProxy(module) {
  return (
    globalThis[Interpreter.moduleJsName(module)] ??
    Interpreter.missingModule(module)
  );
}

// The tags of the {tag, reason} pairs a step can return to fail. Common Test takes only {fail, _} from
// end_per_testcase, and all three from a case and from a scope's end callback.
const END_PER_TESTCASE_FAILURE_TAGS = ["fail"];
const FAILURE_TAGS = ["EXIT", "fail", "failed"];

// Whether the step raised, or returned a pair with one of the tags or a value that isn't a term. Takes its
// outcome and its result as JSON.
function isFailure(outcome, json, failureTags) {
  // Checked first, since isRecordTuple can throw on a value that isn't a term. Read from the JSON, since
  // resultJson() gives a crash for a value JSON can't hold.
  return (
    !("ok" in JSON.parse(json)) ||
    failureTags.some((tag) => Type.isRecordTuple(outcome.returned, tag, 2))
  );
}

// Calls the end callback when the suite has it. Returns its result as JSON when it failed (see
// isFailure()), and undefined otherwise.
function* runEnd(callbacks, module, name, args, failureTags) {
  if (!callbacks.includes(`${name}/${args.length}`)) {
    return undefined;
  }

  const outcome = yield {module, name, args};
  const json = resultJson(encodeOutcome(outcome));

  return isFailure(outcome, json, failureTags) ? json : undefined;
}

// Calls the init callback, whose last arg is the config, when the suite has it. Returns the config
// to go on with, which is the given one without the callback, or the callback's result as JSON when
// it returned no config.
function* runInit(callbacks, module, name, args) {
  if (!callbacks.includes(`${name}/${args.length}`)) {
    return {config: args.at(-1)};
  }

  const outcome = yield {module, name, args};

  return "thrown" in outcome || !isConfig(outcome.returned, name)
    ? {result: resultJson(encodeOutcome(outcome))}
    : {config: outcome.returned};
}

// The context ExUnit's runner starts a module's setup_all callbacks with. The position is the one of the
// parameter set the module runs with, from 1, or null when it isn't parameterized.
function* moduleContext(module, position) {
  const testModule = yield* callOrThrow(module, "__ex_unit__", []);
  const config = yield* callOrThrow(module, "__ex_unit__", [
    Type.atom("config"),
  ]);

  const parameters =
    position === null
      ? Type.map()
      : Type.listToArray(Type.mapGet(config, Type.atom("parameterize")))[
          position - 1
        ];

  return Type.mapMerge(
    Type.mapMerge(Type.mapGet(testModule, Type.atom("tags")), parameters),
    Type.map([
      [Type.atom("async"), Type.mapGet(config, Type.atom("async?"))],
      [Type.atom("module"), Type.atom(module)],
    ]),
  );
}

// Seeds the random numbers as ExUnit's runner does before each test, with 0 as the seed of the run, as
// in mix test --seed 0, so that each run draws the same numbers. The draws in these tests then go
// through the compiled functions of :rand, not the Math.random() path an app's draws take without a
// seed. The seed is in the dictionary of the process, which the setup callbacks and the test share.
function* seedRandomNumbers(module, name) {
  const seed = Type.tuple([
    yield* callOrThrow("erlang", "phash2", [Type.atom(module)]),
    yield* callOrThrow("erlang", "phash2", [Type.atom(name)]),
    Type.integer(0),
  ]);

  yield* callOrThrow("rand", "seed", [Type.atom("exsss"), seed]);
}

// The path ExUnit gives a test for its files, in the folder of the app's files instead of the project's.
// It leaves out the hash that ExUnit adds to tell apart the names that are the same once escaped, since
// the tests run one after another and each gets an empty folder. Like Path.expand/1, it drops trailing
// slashes and resolves the dots in the tag's path.
function tmpDirPath(module, name, extraPath) {
  const names = [module.replace(/^Elixir\./, ""), name].map((part) =>
    part.replace(/[ [~#%&*{}\\:<>?/+|"\]]/g, "-"),
  );

  const parts = [];

  for (const part of ["tmp", ...names, ...extraPath.split("/")]) {
    if (part === "..") {
      parts.pop();
    } else if (part !== "" && part !== ".") {
      parts.push(part);
    }
  }

  return [FILES_DIR, ...parts].join("/");
}

// Makes the folder that the tmp_dir tag asks for and puts its path in the context, as ExUnit does.
function* withTmpDir(module, name, context) {
  const key = Type.atom("tmp_dir");
  const tag = Type.mapHas(context, key)
    ? Type.mapGet(context, key)
    : Type.boolean(false);

  if (!Type.isTrue(tag) && !Type.isBinary(tag)) {
    return context;
  }

  const extraPath = Type.isBinary(tag) ? Bitstring.toText(tag) : "";
  const path = tmpDirPath(module, name, extraPath);
  yield* waitFor(makeEmptyDirectory(path));

  return Type.mapPut(context, key, Type.bitstring(path));
}

// The context ExUnit's runner starts a test's setup callbacks with, given the one of its module. One
// thing ExUnit does is left out: capture_log has no effect, since it adds a log handler of its own,
// which a test can't do on the client yet (#3219).
function* testContext(module, name, context) {
  const testModule = yield* callOrThrow(module, "__ex_unit__", []);
  const config = yield* callOrThrow(module, "__ex_unit__", [
    Type.atom("config"),
  ]);
  const isAsync = Type.mapGet(config, Type.atom("async?"));
  const nameAtom = Type.atom(name);

  const test = Type.listToArray(
    Type.mapGet(testModule, Type.atom("tests")),
  ).find((test) =>
    Interpreter.isStrictlyEqual(Type.mapGet(test, Type.atom("name")), nameAtom),
  );

  const tags = Type.mapMerge(
    Type.mapGet(test, Type.atom("tags")),
    Type.map([
      [Type.atom("async"), isAsync],
      [Type.atom("module"), Type.atom(module)],
      [Type.atom("test"), nameAtom],
      // ExUnit ignores the group of a module that isn't async.
      [
        Type.atom("test_group"),
        Type.isTrue(isAsync)
          ? Type.mapGet(config, Type.atom("group"))
          : Type.nil(),
      ],
    ]),
  );

  const testPid = yield* callOrThrow("erlang", "self", []);

  return yield* withTmpDir(
    module,
    name,
    Type.mapPut(Type.mapMerge(context, tags), Type.atom("test_pid"), testPid),
  );
}

// Starts the processes of ExUnit that on_exit/2, start_supervised/2 and capture_io/2 need, and lets the
// running process use the first two. They aren't linked to it, so that they outlive it. Returns its PID
// for runOnExit(), or null with pausable execution off, where there are no processes, so these functions
// fail.
function* startExUnit() {
  if (ERTS.scheduler === null) {
    return null;
  }

  for (const name of ["Elixir.ExUnit.Server", "Elixir.ExUnit.CaptureServer"]) {
    yield* callOrThrow("gen_server", "start", [
      Type.tuple([Type.atom("local"), Type.atom(name)]),
      Type.atom(name),
      Type.atom("ok"),
      Type.list(),
    ]);
  }

  const pid = yield* callOrThrow("erlang", "self", []);
  yield* callOrThrow("Elixir.ExUnit.OnExitHandler", "register", [pid]);

  return pid;
}

// Ends the process of the test, waits until the processes it supervised have stopped and runs its on_exit
// callbacks, latest first, as ExUnit does. Takes what startExUnit() returned. Returns the result as JSON
// when one of them failed, and undefined otherwise. There is no time limit, since the runner has one.
function* runOnExit(pid) {
  if (pid === null) {
    return undefined;
  }

  yield {end: Type.atom("shutdown")};

  const outcome = yield {
    module: "Elixir.ExUnit.OnExitHandler",
    name: "run",
    args: [pid, Type.atom("infinity")],
  };

  return "returned" in outcome &&
    Interpreter.isStrictlyEqual(outcome.returned, Type.atom("ok"))
    ? undefined
    : resultJson(encodeOutcome(outcome));
}

// Runs the module's callbacks of the kind, setup_all or setup, with the context the generator function
// gives. Returns the context to go on with, or the result as JSON when there is none.
function* runSetup(module, kind, buildContext) {
  try {
    const context = yield* buildContext();
    const returned = yield* callOrThrow(module, "__ex_unit__", [
      Type.atom(kind),
      context,
    ]);

    // typeOf takes a value that isn't a term too, like one a broken port returns.
    return Type.typeOf(returned) === "map"
      ? {context: returned}
      : {result: resultJson(encodeOutcome({returned}))};
  } catch (error) {
    return {result: resultJson(encodeOutcome({thrown: error}))};
  }
}

// Runs the setup_all callbacks of the ExUnit module, for the parameter set at the position if it has any,
// and opens its scope with the context they returned. Without one the scope stays closed.
//
// The callbacks can call on_exit/2 and start_supervised/2, but what they give to on_exit/2 never runs, and
// the processes they start are gone in the tests, since the state is cleared before each test.
function* openExUnitScope(run, module, position) {
  const {context, result} = yield* runSetup(module, "setup_all", function* () {
    yield* startExUnit();
    return yield* moduleContext(module, position);
  });

  if (result === undefined) {
    run.configs.push(context);
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    run.scopeEnv = copyEnv(ERTS.applicationEnv.data);
  }

  return JSON.stringify({init: result});
}

// Runs the test as ExUnit does, after the setup callbacks of its module and its describe block, which
// share a process with it. Without a context from them the test doesn't run. The on_exit callbacks run
// either way, but with a failed setup their result isn't in the answer, as the setup's failure wins.
//
// The tables setup_all made are gone by now, since its process has ended and the state is cleared before
// the setup callbacks. On the BEAM they live until the module's tests are done, so a test that needs one
// fails here.
function* runExUnitCase({configs}, module, name) {
  // Stays null when ExUnit's processes don't start, which fails the setup.
  let pid = null;

  const {context, result} = yield* runSetup(module, "setup", function* () {
    pid = yield* startExUnit();
    yield* seedRandomNumbers(module, name);
    return yield* testContext(module, name, configs.at(-1));
  });

  if (result !== undefined) {
    yield* runOnExit(pid);
    return JSON.stringify({init: result});
  }

  const outcome = yield {module, name, args: [context]};
  const caseResult = resultJson(encodeOutcome(outcome));
  const end = yield* runOnExit(pid);

  return JSON.stringify({case: caseResult, end});
}

// Calls end_per_group with the config, or end_per_suite when the group is null.
function* closeCommonTestScope(callbacks, module, group, config) {
  const [name, args] =
    group === null
      ? ["end_per_suite", [config]]
      : ["end_per_group", [Type.atom(group), config]];

  const end = yield* runEnd(callbacks, module, name, args, FAILURE_TAGS);

  return JSON.stringify({end});
}

// Calls init_per_group with the config of the innermost open scope, or init_per_suite when the group
// is null, and opens the scope with the config it returned. Without one the scope stays closed.
function* openCommonTestScope({callbacks, configs}, module, group) {
  const [name, args] =
    group === null
      ? ["init_per_suite", [configs.at(-1)]]
      : ["init_per_group", [Type.atom(group), configs.at(-1)]];

  const {config, result} = yield* runInit(callbacks, module, name, args);

  if (result === undefined) {
    configs.push(config);
  }

  return JSON.stringify({init: result});
}

// Runs the case as Common Test does, between init_per_testcase, which gets the config of the
// innermost open scope, and end_per_testcase. The case and end_per_testcase get the config
// init_per_testcase returned, and don't run without one. Returns the result of each step that has
// something to tell, as JSON, and whether the runner may count the case as failed.
function* runCommonTestCase({callbacks, configs}, module, name) {
  const nameAtom = Type.atom(name);

  const {config, result} = yield* runInit(
    callbacks,
    module,
    "init_per_testcase",
    [nameAtom, configs.at(-1)],
  );

  if (result !== undefined) {
    return {init: result, hasFailed: true};
  }

  const outcome = yield {module, name, args: [config]};
  const caseResult = resultJson(encodeOutcome(outcome));

  const end = yield* runEnd(
    callbacks,
    module,
    "end_per_testcase",
    [nameAtom, config],
    END_PER_TESTCASE_FAILURE_TAGS,
  );

  return {
    case: caseResult,
    end,
    hasFailed:
      end !== undefined || isFailure(outcome, caseResult, FAILURE_TAGS),
  };
}

// The functions below take the state of the suite's run:
// - callbacks: the suite's callbacks as "name/arity". An ExUnit suite has none here.
// - configs: the config each open scope gave, innermost last, after the one the suite starts with. A
//   scope is the suite itself or one of its groups. For an ExUnit suite a scope is a module, or a
//   module with one of its parameter sets, which gives a context, and there's nothing before it.
// - kind: "elixir" for an ExUnit suite, "otp" for a Common Test one.
// - privDir: the path of the priv_dir in the config of a Common Test suite.
// - scopeEnv: the application env that the setup_all callbacks of the open scope of an ExUnit suite left.
//
// They return a JSON object with a key for each step that has something to tell, with the step's
// result as JSON in the format of Hologram.Test.BytecodeRunner:
// - init: only when the init callback didn't return a config, or the setup callbacks no context.
// - case: whenever the case ran.
// - end: only when the end callback raised, or returned a failure or a value that isn't a term. For an
//   ExUnit test only when an on_exit callback failed, with the {kind, reason, stacktrace} tuple of the
//   first one that did, or when running them raised.
//
// For a case of a Common Test suite there is also output, which is plain text: what the case and the
// callbacks around it printed, only when they printed something and one of them failed or skipped by a
// throw or an exit, or when the init callback returned no config.
//
// Each one clears the state the scope or the case before it left, once, before its first step. For an
// ExUnit suite the application env is put back too: before a scope is opened to the one the tests start
// with, and before a case to the one the scope's setup_all callbacks left.

// Calls the end callback of the innermost open scope and closes the scope. An ExUnit module has no end
// callback.
export async function closeScope(run, module, group) {
  clearProcessState(run.kind);

  const {callbacks, configs, kind} = run;
  const config = configs.pop();

  return kind === "elixir"
    ? JSON.stringify({})
    : runSteps(closeCommonTestScope(callbacks, module, group, config), kind);
}

// Calls the init callback of the scope, or the setup_all callbacks of an ExUnit module, and opens the
// scope. For a parameterized ExUnit module the group is the position of a parameter set, from 1.
export async function openScope(run, module, group) {
  clearProcessState(run.kind);

  // Common Test makes it before the suite starts.
  if (group === null && run.privDir !== undefined) {
    await makeEmptyDirectory(run.privDir);
  }

  if (run.kind === "elixir") {
    resetExUnitEnv();
    return runSteps(openExUnitScope(run, module, group), run.kind);
  }

  return runSteps(openCommonTestScope(run, module, group), run.kind);
}

// Runs the case with the callbacks around it.
export async function runCase(run, module, name) {
  clearProcessState(run.kind);

  if (run.kind === "elixir") {
    restoreScopeEnv(run.scopeEnv);
    return runSteps(runExUnitCase(run, module, name), run.kind);
  }

  Object.assign(propertySeed, {checks: 0, module, name});

  const {output, result} = await recordOutput(() =>
    runSteps(runCommonTestCase(run, module, name), run.kind),
  );

  const {hasFailed, ...steps} = result;

  return JSON.stringify({
    ...steps,
    output: hasFailed && output !== "" ? cutOutput(output) : undefined,
  });
}

// Does what the runtime script and Hologram.run() do for the functions of a page, without mounting
// one. Takes the entries of the manually ported Elixir functions, the ones of the error bundle
// included, since the page holds all the functions (see Compiler.render_ported_functions/2).
export function start(
  {config, consolidatedProtocols, pausableExecution, pcre2Version},
  portedEntries,
) {
  globalThis.Hologram.config = config;

  // Set before the functions are defined, since pausable ones read it then.
  if (pausableExecution) {
    ERTS.scheduler = Scheduler;
  }

  FileSystem.provideDeps({Bitstring, DroppedFileRegistry, ERTS, Type});
  ERTS.fileSystem = FileSystem;
  ERTS.pcre2Version = pcre2Version;

  ErrorPorts.provideDeps({
    Bitstring,
    HologramBoxedError,
    Interpreter,
    Type,
    WaitingCall,
  });

  PortedFunctions.entries = portedEntries;
  PortedFunctions.define();
  ScriptRegistry.defineLoaded(deps);

  // The last step of ct:log and ct:pal. It sends the message to Common Test's logger process, which the
  // client doesn't have. With pausable execution off it isn't compiled for the page, so this one runs and
  // drops the message. With it on it's compiled and its module calls it directly, not this one: it finds
  // no logger and prints the message.
  replaceFunction("ct_logs", "cast", 1, () => Type.atom("ok"));

  // The compiled one needs Common Test's processes, which the client doesn't have. The runner limits
  // how long a case may run (see Hologram.Test.StdlibRunner), so no timetrap is set.
  replaceFunction("ct", "timetrap", 1, () => Type.atom("infinity"));

  // The compiled one asks Common Test's processes too. The answer is the one for a time limit that isn't
  // scaled, which benchmarks check before they run.
  replaceFunction("ct", "get_timetrap_info", 0, () =>
    Type.tuple([
      Type.atom("infinity"),
      Type.tuple([Type.boolean(false), Type.integer(1)]),
    ]),
  );

  // What ct:sleep/1 scales its time by. The compiled one asks a process of Common Test's. The answer is
  // the one for a time that isn't scaled.
  replaceFunction("test_server_ctrl", "get_timetrap_parameters", 0, () =>
    Type.tuple([Type.integer(1), Type.boolean(false)]),
  );

  // The compiled one reads a table Common Test creates when it starts. The page has no config file, so
  // the answer is always the default.
  replaceFunction(
    "ct",
    "get_config",
    2,
    (_required, defaultValue) => defaultValue,
  );

  // These come last, so that they replace the compiled functions.
  defineApplicationControl();
  defineFileCompiler();
  defineInternalState();
  defineMemoryInfo();
  definePropertyTests();
  defineProtocolImpls(consolidatedProtocols);
  defineRuntimeStatistics();
  defineTimeZoneCommand();
  defineTraceSessions();
}
