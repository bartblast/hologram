"use strict";

import ApplicationEnv from "./erts/application_env.mjs";
import BinaryPatternRegistry from "./erts/binary_pattern_registry.mjs";
import CallStack from "./erts/call_stack.mjs";
import EtsTables from "./erts/ets_tables.mjs";
import GlobalNames from "./erts/global_names.mjs";
import MatchSpecRegistry from "./erts/match_spec_registry.mjs";
import NativeObjectRegistry from "./erts/native_object_registry.mjs";
import NodeTable from "./erts/node_table.mjs";
import OsEnv from "./erts/os_env.mjs";
import ProcessDictionary from "./erts/process_dictionary.mjs";
import PromiseRegistry from "./erts/promise_registry.mjs";
import RegexPatternRegistry from "./erts/regex_pattern_registry.mjs";
import StandardDevices from "./erts/standard_devices.mjs";
import SystemFlags from "./erts/system_flags.mjs";
import GraphemeUnicode from "./erts/unicode/grapheme_unicode.mjs";
import StringUnicode from "./erts/unicode/string_unicode.mjs";
import Sequence from "./common/sequence.mjs";
import ErlangTermPrinter from "./erlang_term_printer.mjs";
import HologramRuntimeError from "./errors/runtime_error.mjs";
import Type from "./type.mjs";
import Utils from "./utils.mjs";

export default class ERTS {
  // The PID of the init process (#PID<0.0.0>), which is the first process started
  // by the Erlang runtime. Here it's the PID of the page's root process, also in a web worker, whose own
  // root process has another one (see Scheduler.rootProcess()).
  // Lazy getter to avoid circular dependency with Type. The PID is made again when the page load's
  // creation was assigned after it was made (see NodeTable.clientCreation).
  static #initPid = null;
  static get INIT_PID() {
    const creation = NodeTable.clientCreation;

    if ($.#initPid?.segments[2] !== creation) {
      $.#initPid = Type.pid(NodeTable.CLIENT_NODE, [0, 0, creation]);
    }

    return $.#initPid;
  }

  // What :erl_erts_errors says about the args of the :erlang functions that the runtime doesn't name,
  // so that a page without them doesn't pay for it: functions from the args, null when only the arity
  // is known, and the cause to the fragments (see _format_erlang_error/3), by the function's name.
  // What :erl_kernel_errors says about the functions of a kernel module other than :os is here too, by
  // the module's name: a function from the function and the args or arity, as boxed terms, to
  // the fragments.
  // What brings such a function sets its entry before the function can raise.
  static argErrors = new Map();

  // A ported Erlang function in a page bundle sees ERTS but not ErlangTermPrinter, so it reaches the
  // printer through here. Lazy since the printer's imports can load ERTS before the printer.
  static get erlangTermPrinter() {
    return ErlangTermPrinter;
  }

  // Lazy for the same reason INIT_PID is - see above. This was a module-scope constant, which
  // made erts unloadable whenever a bundle's import order reached it before type.
  static #taskMfaValue = null;

  static get #TASK_MFA() {
    if (!$.#taskMfaValue) {
      $.#taskMfaValue = Type.tuple([
        Type.alias("Hologram.JS"),
        Type.atom("call"),
        Type.integer(3),
      ]);
    }

    return $.#taskMfaValue;
  }

  // Version of each OTP application whose modules the bundle carries, as the
  // boxed term its spec holds, keyed by application name - what
  // :application.get_key/2 answers :vsn from. Assigned by the runtime bundle from
  // compiler-emitted data, and empty when client stacktraces are disabled, which
  // also emits no per-module app metadata.
  static appVersions = new Map();

  static applicationEnv = ApplicationEnv;

  // Entries are released once no ref for them is in memory (see RefTable).
  static binaryPatternRegistry = BinaryPatternRegistry;

  // Shadow call stack backing Elixir stacktraces. Ported Erlang functions reach it through this
  // facade, since their bodies are extracted per-MFA into the bundle and can't carry imports.
  static callStack = CallStack;

  // The highest monotonic time that another thread had when it sent a message here, in milliseconds. This
  // thread's own time isn't below it, see monotonicTime().
  static clockFloor = 0;

  // The milliseconds between performance.now(), which counts from the start of its own page or worker,
  // and the page's one. It's always 0 in a page. A worker works it out when it starts, and again when it
  // gets its ports. From then on it only goes up, when a message from the page shows that the worker is
  // behind (see erts/threads.mjs).
  static clockOffset = 0;

  // Gives the field names of the entity type with the given name, or null for any other type. Set by
  // the data layer, and null in a build without it. See structFieldNames().
  static entityFieldNames = null;

  // Lazy getter for the same reason as regex: ets tables -> interpreter -> erts is a module cycle.
  static get etsTables() {
    return EtsTables;
  }

  // The class for the client's files (see file_system.mjs), behind the ports of the file module,
  // set by the class's own script (see Hologram.Compiler.build_file_system_js/1). Only the pages
  // and the chunks with a port that uses the class load the script, before the port can run.
  static fileSystem = null;

  // Lazy getter for the same reason as etsTables.
  static get globalNames() {
    return GlobalNames;
  }

  // Entries are released once no ref for them is in memory (see RefTable).
  static matchSpecRegistry = MatchSpecRegistry;

  // An object's entry is released once neither the object nor a ref for it is in memory, a symbol's
  // once no ref for it is (see RefTable). So an object survives page navigation as long as a term that
  // is kept, like the state of a page, holds its ref.
  static nativeObjectRegistry = NativeObjectRegistry;

  // The dictionary of the current process. Ported Erlang functions reach it through this facade for
  // the same reason as callStack.
  static processDictionary = ProcessDictionary;

  // Entries are released via takePromise() when Task.await/1 is called, or once no ref for them is in
  // memory (see RefTable), so a promise that is never awaited doesn't stay with its result.
  static promiseRegistry = PromiseRegistry;

  // The regex engine, set by the engine's own script (see Hologram.Compiler.build_regex_engine_js/1),
  // which only the pages that can need the engine load.
  static #regex = null;

  static get regex() {
    if ($.#regex === null) {
      throw new HologramRuntimeError("The regex engine is not loaded");
    }

    return $.#regex;
  }

  static set regex(engine) {
    $.#regex = engine;
  }

  // The regex compiler, which compiles patterns given as source strings. Set by the
  // compiler's own script (see Hologram.Compiler.build_regex_compiler_js/1), which only the pages
  // whose code can compile such a pattern load.
  static #regexCompiler = null;

  static get regexCompiler() {
    if ($.#regexCompiler === null) {
      throw new HologramRuntimeError("The regex compiler is not loaded");
    }

    return $.#regexCompiler;
  }

  static set regexCompiler(compiler) {
    $.#regexCompiler = compiler;
  }

  // Entries are released once no ref for them is in memory (see RefTable).
  static regexPatternRegistry = RegexPatternRegistry;

  // The RegexUnicode with the data of every property, set by a script of its own (see
  // Hologram.Compiler.build_regex_unicode_js/1), which loads wherever the regex compiler does. Null
  // without it.
  static regexUnicode = null;

  // The data the regex engine reads: of every property where it's loaded, and otherwise of the used
  // ones. Null without both.
  static get loadedRegexUnicode() {
    return $.regexUnicode ?? $.usedRegexUnicode;
  }

  // How the server joins characters into graphemes, see GraphemeUnicode. Built on the first use, since
  // the runtime bundle assigns unicodeLiterals after this class is loaded.
  static #graphemes = null;

  static get graphemes() {
    return ($.#graphemes ??= new GraphemeUnicode($.unicodeLiterals));
  }

  static graphemeSegmenter = new Intl.Segmenter(undefined, {
    granularity: "grapheme",
  });

  // The PID of the current process's group leader. Without the scheduler there is only the root process,
  // and the standard output devices keep its group leader.
  static get groupLeader() {
    return $.scheduler === null
      ? $.standardDevices.groupLeader
      : $.scheduler.current().groupLeader;
  }

  static set groupLeader(pid) {
    const owner =
      $.scheduler === null ? $.standardDevices : $.scheduler.current();

    owner.groupLeader = pid;
  }

  // The offset :erlang.time_offset/0 gives, in nanoseconds, or null before its first call. Kept because
  // the difference between the two clocks it comes from changes a bit from one reading to the next.
  static keptTimeOffset = null;

  // The last value :erlang.now/0 gave, in microseconds, or a higher one that another thread had used when
  // it sent a message here (see erts/threads.mjs). Never reset, since its values are unique for the whole
  // page load.
  static lastNowMicroseconds = 0n;

  // Ties what term_to_binary/2 writes with the local option to this page load, see
  // :erlang._local_term_hash/1.
  static localTermHashSeed = Utils.randomUint32();

  // The application that owns each module, keyed by module name, which
  // stacktrace frames render. Filled per bundle, so the runtime and each page
  // contribute their own modules, and left empty when client stacktraces are
  // disabled.
  static moduleMetadata = {};

  static nodeTable = NodeTable;

  // The client's OS environment, behind :os.getenv/1, :os.putenv/2 and the like.
  static osEnv = OsEnv;

  // Gives the origin (see erts/process.mjs) of the page that code outside the processes, like a template
  // or a client init/2, runs for at the moment. Set when the page's runtime starts, and null in a
  // worker. Not imported in the scheduler, which would put the page's code in a worker.
  static pageOrigin = null;

  // The version of the server's PCRE2 as :re.version/0 gives it, like "10.48 2026-08-31".
  // Assigned by the runtime bundle.
  static pcre2Version = null;

  // The 64-bit counter behind uniqueReference(), as two 32-bit halves, since a number can't hold it
  // and a BigInt is slower. It starts at a random value, because the creation, 32 random bits, isn't
  // enough to keep the references of different page loads apart on the server, and a worker has the
  // page's creation.
  // Made public to make tests easier
  static referenceCounter = {
    high: Utils.randomUint32(),
    low: Utils.randomUint32(),
  };

  // The scheduler's class (see erts/scheduler.mjs), set by the runtime entry file of a build with
  // pausable execution on and null otherwise. Public because the entry file sets it. Ported Erlang
  // functions reach it here through Interpreter.scheduler(). Not imported in this file, which would
  // put it in every build.
  static scheduler = null;

  // The standard output devices, user and standard_error.
  // Lazy getter for the same reason as regex: standard devices -> interpreter -> erts is a module
  // cycle.
  static get standardDevices() {
    return StandardDevices;
  }

  // The names of each struct type's fields in the order of its defstruct, which a struct's map doesn't
  // keep, keyed by Type.capturedModuleName(). Filled per bundle, by each one that defines the type's
  // __struct__/0, and by the runtime script for the types that the hand-written runtime builds. Read
  // through structFieldNames(), which knows the entity types too.
  static structFields = {};

  // The class the compiled table lookups of :unicode_util call, see StringUnicode.
  // Lazy getter for the same reason as regex: string unicode -> type -> erts is a module cycle.
  static get StringUnicode() {
    return StringUnicode;
  }

  // What :erlang.system_flag/2 changes, but for the backtrace depth, which callStack keeps.
  // Lazy getter for the same reason as regex: system flags -> type -> erts is a module cycle.
  static get systemFlags() {
    return SystemFlags;
  }

  // The class of the channels between the page and its web workers (see erts/threads.mjs), set by the
  // runtime entry file of a build with the worker pool and null otherwise. Public and not imported in
  // this file for the same reasons as workerPool.
  static threads = null;

  // The server's answers to questions about Unicode characters, which the constructors of the Unicode
  // classes (see erts/unicode/) take, as {identifiers: ..., graphemes: ...}. Assigned by the runtime
  // bundle.
  static unicodeLiterals = null;

  // The values of :erlang.unique_integer/0 in a build without the worker pool. With the pool they come
  // from Threads.uniqueInteger().
  static uniqueIntegerSequence = new Sequence();

  // The RegexUnicode with the data of only the properties the app's fixed regexes use, set by a script
  // of its own (see Hologram.Compiler.build_regex_used_unicode_js/2), which loads with the regex engine
  // where the regex compiler doesn't. Null without it.
  static usedRegexUnicode = null;

  // Keeps a leading byte order mark, which is data in a binary.
  static utf8Decoder = new TextDecoder("utf-8", {fatal: true, ignoreBOM: true});
  static utf8Encoder = new TextEncoder();

  // The class of the pool of web workers (see erts/worker_pool.mjs), set by the runtime entry file of a
  // build with the pool and null otherwise. Public because the entry file sets it. Not imported in this
  // file, which would put it in every build.
  static workerPool = null;

  // The working directory of the file module: an absolute path without ".", ".." and repeated
  // slashes. It starts at the directory of the app's files. Each tab has its own, and it isn't checked
  // again when another tab removes the directory. It's kept here because get_cwd/0 works without the
  // script with the file system's class.
  static workingDirectory = "/$hologram/files";

  // Called with the path before the file system's class changes the working directory. Null in an app
  // without web workers. See SharedState.
  static workingDirectoryChangeHook = null;

  // Builds a ref that was read from text or bytes. It can be a copy of a ref the browser made, so the
  // entry of that one, if there is any, is made to live as long as the copy too. A copy of an ETS
  // table's ref comes back as the original object (see EtsTables.canonicalReference).
  static copiedReference(node, creation, idWords) {
    const ref = $.etsTables.canonicalReference(
      Type.reference(node, creation, idWords),
    );

    // There's no entry for a node and creation not seen before, and encoding the key would give them
    // a local incarnation ID, which changes the number other refs are printed with.
    if ($.nodeTable.hasLocalIncarnationId(node, creation)) {
      const key = Type.encodeMapKey(ref);

      $.binaryPatternRegistry.link(ref, key);
      $.matchSpecRegistry.link(ref, key);
      $.nativeObjectRegistry.link(ref, key);
      $.promiseRegistry.link(ref, key);
      $.regexPatternRegistry.link(ref, key);
    }

    return ref;
  }

  // Returns the characters that have any of the given regex properties (see RegexUnicode.charSet()).
  // It's here since an error class bundled with the regex engine would be a second copy, which the
  // runtime doesn't know.
  static regexCharSet(properties) {
    const data = $.loadedRegexUnicode;
    const missing = properties.find((property) => !data?.hasProperty(property));

    if (missing !== undefined) {
      throw new HologramRuntimeError(
        `The Unicode data of \\p{${missing}} is not loaded`,
      );
    }

    return data.charSet(properties);
  }

  // Mirrors the format_error_map/3 that erl_erts_errors, erl_kernel_errors and erl_stdlib_errors
  // each define identically: fragments name argument positions in order starting at the given
  // number, an "" fragment leaves its position unnamed, and a {general: fragment} fragment names
  // the call as a whole instead of an argument. Fragments are expanded by the calling module's own
  // expand_error/1, which is the only part the three OTP copies differ in. Returns the given boxed
  // map with the entries put in.
  static formatErrorMap(fragments, argumentNumber, map, expandError) {
    let result = map;
    let currentArgumentNumber = argumentNumber;

    for (const fragment of fragments) {
      if (fragment === "") {
        ++currentArgumentNumber;
        continue;
      }

      if (typeof fragment === "object" && "general" in fragment) {
        result = Type.mapPut(
          result,
          Type.atom("general"),
          expandError(fragment.general),
        );

        continue;
      }

      result = Type.mapPut(
        result,
        Type.integer(currentArgumentNumber),
        expandError(fragment),
      );

      ++currentArgumentNumber;
    }

    return result;
  }

  // The call stack frame of the call that the init process was spawned with, as on the BEAM.
  static initCall() {
    return CallStack.newFrame("erl_init", "start", 2);
  }

  // Whether the Task struct is one that registerPromise() made for a JS promise, also when its promise
  // was taken already. Any other task was made in Elixir, like with Task.async/1, and never had one.
  static isPromiseTask(taskStruct) {
    const mfa = Type.mapGet(taskStruct, Type.atom("mfa")) ?? Type.nil();

    return Type.encodeMapKey(mfa) === Type.encodeMapKey($.#TASK_MFA);
  }

  static isRegexLoaded() {
    return $.#regex !== null;
  }

  // Whether regexCompiler can compile, for code that has an answer without the compiler. It takes the
  // engine and the data of every Unicode property too, whose scripts can come after the compiler's.
  static isRegexCompilerLoaded() {
    return (
      $.#regexCompiler !== null && $.#regex !== null && $.regexUnicode !== null
    );
  }

  // The PID registered under the name (an atom), or null when nobody has it. Without the scheduler only
  // the standard output devices have names.
  static lookupName(name) {
    return $.scheduler === null
      ? $.standardDevices.lookup(name)
      : $.scheduler.whereis(name);
  }

  // Erlang's monotonic time in milliseconds, see :erlang.monotonic_time/0. It stands still while this
  // thread's clock is behind what another thread has sent. The clock itself isn't moved up: browsers round
  // performance.now(), at different moments in each thread, so two threads that move their clocks up to
  // each other's would drive them ahead of the real time without end. Relative timers and timeouts go by
  // the clock, so the time measured across one can be too short by as long as this stood still.
  static monotonicTime() {
    return Math.max(performance.now() + $.clockOffset, $.clockFloor);
  }

  // Takes in the modules of one bundle. Each bundle registers its own, so the
  // runtime's modules and every page's modules end up in the same table.
  static registerModuleMetadata(entries) {
    Object.assign($.moduleMetadata, entries);
  }

  // Returns the ref the object already has, if any, so that native values for the same object are equal.
  static registerNativeObject(object) {
    const existingRef = $.nativeObjectRegistry.getRef(object);

    if (existingRef !== null) {
      return existingRef;
    }

    const ref = $.uniqueReference();
    $.nativeObjectRegistry.put(ref, object);

    return ref;
  }

  // Each call creates a new Task with a unique ref, even for the same Promise.
  // This is intentional: multiple Task handles can independently await the same Promise.
  static registerPromise(promise) {
    const ref = $.uniqueReference();
    $.promiseRegistry.put(ref, promise);

    // The owner is this thread's root process, whichever process made the JS call. So only the root's code
    // passes the owner checks of Elixir's Task functions. Awaiting the task in a process checks no owner.
    const owner = $.scheduler?.rootProcess().pid ?? $.INIT_PID;

    return Type.taskStruct($.#TASK_MFA, owner, ref);
  }

  // Takes in the field names of the struct types of one bundle, like registerModuleMetadata().
  static registerStructFields(entries) {
    Object.assign($.structFields, entries);
  }

  // Returns the names of the struct type's fields in the order of its defstruct, "__exception__"
  // included and "__struct__" not, or null for a type whose names the client doesn't have, like one
  // with a hand-written __struct__/0. Takes the type as a boxed atom. The array is shared, so it must
  // not be changed.
  static structFieldNames(type) {
    const name = Type.capturedModuleName(type);
    const entityFieldNames = $.entityFieldNames?.(name) ?? null;

    if (entityFieldNames !== null) {
      return entityFieldNames;
    }

    return Object.hasOwn($.structFields, name) ? $.structFields[name] : null;
  }

  static takePromise(taskStruct) {
    const ref = Type.mapGet(taskStruct, Type.atom("ref"));
    const promise = $.promiseRegistry.get(ref);

    if (promise !== null) {
      $.promiseRegistry.delete(ref);
    }

    return promise;
  }

  // The reference with the given map key (see Type.encodeMapKey()), one that uniqueReference() made on any
  // thread of this page load.
  static referenceOfKey(key) {
    const idWords = key.split(".").slice(1).reverse().map(Number);

    // The key leaves out the highest words that are zero.
    while (idWords.length < 3) {
      idWords.push(0);
    }

    return Type.reference(
      $.nodeTable.CLIENT_NODE,
      $.nodeTable.clientCreation,
      idWords,
    );
  }

  // The slot that made the reference, one of this page load (see uniqueReference()).
  static referenceSlot(ref) {
    return ref.idWords[1] & 0x3ffff;
  }

  // The ID words hold a 64-bit counter the way the BEAM's do: its low 18 bits in the first word, the
  // next 14 on top of the middle word, over a scheduler ID in the low bits, which is the acting slot
  // here (see Threads.actingSlot), and its high 32 bits in the last word. Comparison starts at the last
  // word, so a later reference of the same thread is greater.
  static uniqueReference() {
    const node = $.nodeTable.CLIENT_NODE;
    const creation = $.nodeTable.clientCreation;
    const counter = $.referenceCounter;

    counter.low = (counter.low + 1) >>> 0;

    if (counter.low === 0) {
      counter.high = (counter.high + 1) >>> 0;
    }

    const idWords = [
      counter.low & 0x3ffff,
      ((counter.low & 0xfffc0000) | ($.threads?.actingSlot ?? 0)) >>> 0,
      counter.high,
    ];

    return Type.reference(node, creation, idWords);
  }
}

const $ = ERTS;
