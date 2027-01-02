"use strict";

// The compiled code runner loads this file once per run, so it must not import jsdom, chai, sinon
// or helpers.mjs, which are slow to load.

import Bitstring from "../../../assets/js/bitstring.mjs";
import DroppedFileRegistry from "../../../assets/js/dropped_file_registry.mjs";
import * as Elixir_Code from "../../../assets/js/elixir/code.mjs";
import * as Elixir_ErlangError from "../../../assets/js/elixir/erlang_error.mjs";
import ErrorPorts from "../../../assets/js/elixir/error_ports.mjs";
import * as Elixir_Exception from "../../../assets/js/elixir/exception.mjs";
import * as Elixir_FunctionClauseError from "../../../assets/js/elixir/function_clause_error.mjs";
import * as Elixir_Kernel from "../../../assets/js/elixir/kernel.mjs";
import * as Elixir_Macro from "../../../assets/js/elixir/macro.mjs";
import * as Elixir_Module_ParallelChecker from "../../../assets/js/elixir/module/parallel_checker.mjs";
import * as Elixir_String_Tokenizer from "../../../assets/js/elixir/string/tokenizer.mjs";
import Erlang from "../../../assets/js/erlang/erlang.mjs";
import Erlang_Application from "../../../assets/js/erlang/application.mjs";
import Erlang_Application_Controller from "../../../assets/js/erlang/application_controller.mjs";
import Erlang_Atomics from "../../../assets/js/erlang/atomics.mjs";
import Erlang_Beam_Lib from "../../../assets/js/erlang/beam_lib.mjs";
import Erlang_Binary from "../../../assets/js/erlang/binary.mjs";
import Erlang_Code from "../../../assets/js/erlang/code.mjs";
import Erlang_Code_Server from "../../../assets/js/erlang/code_server.mjs";
import Erlang_Compile from "../../../assets/js/erlang/compile.mjs";
import Erlang_Crypto from "../../../assets/js/erlang/crypto.mjs";
import Erlang_Elixir from "../../../assets/js/erlang/elixir.mjs";
import Erlang_Elixir_Erl_Pass from "../../../assets/js/erlang/elixir_erl_pass.mjs";
import Erlang_Elixir_Errors from "../../../assets/js/erlang/elixir_errors.mjs";
import Erlang_Erl_Erts_Errors from "../../../assets/js/erlang/erl_erts_errors.mjs";
import Erlang_Erl_Kernel_Errors from "../../../assets/js/erlang/erl_kernel_errors.mjs";
import Erlang_Erl_Stdlib_Errors from "../../../assets/js/erlang/erl_stdlib_errors.mjs";
import Erlang_Error_Handler from "../../../assets/js/erlang/error_handler.mjs";
import Erlang_Erts_Code_Purger from "../../../assets/js/erlang/erts_code_purger.mjs";
import Erlang_Erts_Debug from "../../../assets/js/erlang/erts_debug.mjs";
import Erlang_Erts_Internal from "../../../assets/js/erlang/erts_internal.mjs";
import Erlang_Ets from "../../../assets/js/erlang/ets.mjs";
import Erlang_File from "../../../assets/js/erlang/file.mjs";
import Erlang_Global from "../../../assets/js/erlang/global.mjs";
import Erlang_Hologram_Logger from "../../../assets/js/erlang/hologram_logger.mjs";
import Erlang_Inet_Config from "../../../assets/js/erlang/inet_config.mjs";
import Erlang_Init from "../../../assets/js/erlang/init.mjs";
import Erlang_Io from "../../../assets/js/erlang/io.mjs";
import Erlang_Lists from "../../../assets/js/erlang/lists.mjs";
import Erlang_Logger from "../../../assets/js/erlang/logger.mjs";
import Erlang_Logger_Simple_H from "../../../assets/js/erlang/logger_simple_h.mjs";
import Erlang_Maps from "../../../assets/js/erlang/maps.mjs";
import Erlang_Math from "../../../assets/js/erlang/math.mjs";
import Erlang_Net_Kernel from "../../../assets/js/erlang/net_kernel.mjs";
import Erlang_Os from "../../../assets/js/erlang/os.mjs";
import Erlang_Persistent_Term from "../../../assets/js/erlang/persistent_term.mjs";
import Erlang_Prim_Buffer from "../../../assets/js/erlang/prim_buffer.mjs";
import Erlang_Prim_File from "../../../assets/js/erlang/prim_file.mjs";
import Erlang_Ram_File from "../../../assets/js/erlang/ram_file.mjs";
import Erlang_Rand from "../../../assets/js/erlang/rand.mjs";
import Erlang_Raw_File_Io_Compressed from "../../../assets/js/erlang/raw_file_io_compressed.mjs";
import Erlang_Raw_File_Io_Delayed from "../../../assets/js/erlang/raw_file_io_delayed.mjs";
import Erlang_Re from "../../../assets/js/erlang/re.mjs";
import Erlang_Records from "../../../assets/js/erlang/records.mjs";
import Erlang_String from "../../../assets/js/erlang/string.mjs";
import Erlang_Unicode from "../../../assets/js/erlang/unicode.mjs";
import Erlang_Unicode_Util from "../../../assets/js/erlang/unicode_util.mjs";
import Erlang_Zlib from "../../../assets/js/erlang/zlib.mjs";
import CodeLoader from "../../../assets/js/erts/code_loader.mjs";
import CodeTable from "../../../assets/js/erts/code_table.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import DroppedFileReader from "../../../assets/js/dropped_file_reader.mjs";
import FileSystem from "../../../assets/js/file_system.mjs";
import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";
import Inspector from "../../../assets/js/inspector.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import OpenFile from "../../../assets/js/open_file.mjs";
import RegexCompiler from "../../../assets/js/erts/regex/regex_compiler.mjs";
import RegexEngine from "../../../assets/js/erts/regex/regex_engine.mjs";
import Renderer from "../../../assets/js/renderer.mjs";
import ScriptEvaluator from "../../../assets/js/script_evaluator.mjs";
import Type from "../../../assets/js/type.mjs";
import Utils from "../../../assets/js/utils.mjs";
import WaitingCall from "../../../assets/js/erts/waiting_call.mjs";

import {PROPERTY_NAMES} from "./regex_property_names.mjs";
import {buildRegexUnicode} from "./regex_unicode.mjs";

const DEFAULT_ERROR_INFO_REASON = "errors were found at the given arguments";

const REGEX_UNICODE = buildRegexUnicode();

// Keep this message in sync with build_bad_arity_error_msg in Hologram.Commons.TestUtils.
export function buildBadArityErrorMsg(fun, args) {
  let count = "no arguments";

  if (args.length > 0) {
    const inspectedArgs = args
      .map((arg) => Interpreter.inspect(arg))
      .join(", ");
    const noun = args.length === 1 ? "argument" : "arguments";

    count = `${args.length} ${noun} (${inspectedArgs})`;
  }

  return `${Interpreter.inspect(fun)} with arity ${fun.arity} called with ${count}`;
}

// Builds the message for errors at multiple arguments from [index, message]
// entries. Entries with a nullish message are skipped.
// Keep this message in sync with build_multi_argument_error_msg in Hologram.Commons.TestUtils.
export function buildMultiArgumentErrorMsg(entries) {
  const bullets = entries
    .filter(([_index, message]) => message != null)
    .map(
      ([index, message]) =>
        `  * ${Utils.ordinal(index)} argument: ${message}\n`,
    )
    .join("");

  return `${DEFAULT_ERROR_INFO_REASON}:\n\n${bullets}`;
}

// Compiles code into a function the way ScriptEvaluator.compile does, in the tests' own realm.
export function compileInTestRealm(code) {
  return new Function("context", "Type", "Interpreter", code);
}

function defineElixirArithmeticErrorModule() {
  const unaryOps = ["+", "-"];
  const binaryOps = ["*", "+", "-", "/"];
  const binaryFuns = ["div", "rem"];
  const bitwiseBinaryFuns = ["band", "bor", "bsl", "bsr", "bxor"];

  // Mirrors ArithmeticError.blame/2: an :erlang frame with the failed call's
  // args at the top of the stacktrace renders the operation into the message.
  const buildOperationText = (functionName, args) => {
    const inspected = args.map((arg) => Interpreter.inspect(arg));

    if (args.length === 1 && unaryOps.includes(functionName)) {
      return `: ${functionName}(${inspected[0]})`;
    }

    if (args.length === 2 && binaryOps.includes(functionName)) {
      return `: ${inspected[0]} ${functionName} ${inspected[1]}`;
    }

    if (args.length === 2 && binaryFuns.includes(functionName)) {
      return `: ${functionName}(${inspected[0]}, ${inspected[1]})`;
    }

    if (args.length === 2 && bitwiseBinaryFuns.includes(functionName)) {
      return `: Bitwise.${functionName}(${inspected[0]}, ${inspected[1]})`;
    }

    if (args.length === 1 && functionName === "bnot") {
      return `: Bitwise.bnot(${inspected[0]})`;
    }

    return "";
  };

  return {
    "blame/2": (struct, stacktrace) => {
      const topFrame =
        Type.isList(stacktrace) && !Type.isEmptyList(stacktrace)
          ? Type.listHead(stacktrace)
          : undefined;

      let operationText = "";

      if (
        topFrame !== undefined &&
        Type.isAtom(Type.tupleGet(topFrame, 0)) &&
        Type.atomToString(Type.tupleGet(topFrame, 0)) === "erlang" &&
        Type.isList(Type.tupleGet(topFrame, 2))
      ) {
        operationText = buildOperationText(
          Type.atomToString(Type.tupleGet(topFrame, 1)),
          Type.listToArray(Type.tupleGet(topFrame, 2)),
        );
      }

      const message =
        Bitstring.toText(Type.mapGet(struct, Type.atom("message"))) +
        operationText;

      return Type.tuple([
        Type.errorStruct("ArithmeticError", message),
        stacktrace,
      ]);
    },
  };
}

function defineElixirEnumModule() {
  return {
    "reverse/1": (term) => {
      if (Type.isTuple(term)) {
        return Type.tuple(Type.tupleToArray(term).toReversed());
      }

      if (Type.isProperList(term)) {
        return Type.list(Type.listToArray(term).toReversed());
      }

      throw new HologramInterpreterError(
        `not a proper list or tuple: ${inspectEx(term)}`,
      );
    },
  };
}

function defineElixirExceptionModule() {
  const moduleObj = {
    // Mirrors Exception.blame(:error, reason, stacktrace): the reason is
    // normalized and the exception module's blame/2 callback refines the
    // result when the module defines one.
    "blame/3": (kind, reason, stacktrace) => {
      const struct = moduleObj["normalize/3"](kind, reason, stacktrace);
      const structModule = Type.mapGet(struct, Type.atom("__struct__"));
      const moduleProxy = Interpreter.moduleProxy(structModule);

      if (moduleProxy && "blame/2" in moduleProxy) {
        return moduleProxy["blame/2"](struct, stacktrace);
      }

      return Type.tuple([struct, stacktrace]);
    },

    // Mirrors Exception.format_exit/1 (only the reasons exercised by tests are
    // mirrored).
    "format_exit/1": (reason) => {
      if (
        Type.isTuple(reason) &&
        Type.tupleSize(reason) === 2 &&
        Type.isAtom(Type.tupleGet(reason, 0)) &&
        Type.atomToString(Type.tupleGet(reason, 0)) === "bad_return_value"
      ) {
        const value = Interpreter.inspect(Type.tupleGet(reason, 1));

        return Type.bitstring(`bad return value: ${value}`);
      }

      return Type.bitstring(Interpreter.inspect(reason));
    },

    // Mirrors Exception.format_mfa/3, which spells a call the way source
    // would.
    "format_mfa/3": (module, fun, arity) =>
      Type.bitstring(
        formatMfa(module, Type.atomToString(fun), Type.integerToNumber(arity)),
      ),

    // Mirrors Exception.message/1, which delegates to the exception module's
    // message/1 callback. When a test defines the exception module as a
    // global, it is dispatched to. Otherwise the default defexception
    // callback (return the :message field) is mirrored directly, with the
    // inspected struct as a fallback for exceptions without a message field
    // whose modules are not defined.
    "message/1": (struct) => {
      const structModule = Type.mapGet(struct, Type.atom("__struct__"));
      const moduleProxy = Interpreter.moduleProxy(structModule);

      if (moduleProxy && "message/1" in moduleProxy) {
        return moduleProxy["message/1"](struct);
      }

      const message = Type.mapGet(struct, Type.atom("message"));

      if (message !== undefined) {
        return message;
      }

      return Type.bitstring(Interpreter.inspect(struct));
    },

    // Mirrors Exception.normalize(:error, reason, stacktrace): an exception
    // struct passes through unchanged, any other reason goes to the port of
    // ErlangError.normalize/2.
    "normalize/3": (_kind, reason, stacktrace) =>
      Type.isStruct(reason) && Type.mapHas(reason, Type.atom("__exception__"))
        ? reason
        : Elixir_ErlangError["normalize/2"](reason, stacktrace),
  };

  return moduleObj;
}

function defineElixirHologramRouterHelpersModule() {
  return {
    "page_path/1": (arg) => {
      const page_path_2 = Elixir_Hologram_Router_Helpers["page_path/2"];

      if (Type.isTuple(arg)) {
        return page_path_2(Type.tupleGet(arg, 0), Type.tupleGet(arg, 1));
      }

      return page_path_2(arg, Type.keywordList());
    },

    // Deps: [String.Chars.to_string/1, :lists.keyfind/3]
    "page_path/2": (pageModule, params) => {
      const context = Interpreter.buildContext();

      if (Type.isMap(params)) {
        params = Type.list(
          Type.mapEntries(params).map((pair) => Type.tuple(pair)),
        );
      }

      const declaredParams = Interpreter.callNamedFunction(
        pageModule,
        Type.atom("__params__"),
        Type.list(),
        context,
      );

      const route = Interpreter.callNamedFunction(
        pageModule,
        Type.atom("__route__"),
        Type.list(),
        context,
      );

      const routeText = Bitstring.toText(route);

      const routeParamNames = routeText
        .split("/")
        .filter((segment) => segment.startsWith(":"))
        .map((segment) => segment.slice(1));

      const raiseMissingParam = (key, suffix) => {
        const msg = `page "${Interpreter.inspect(pageModule)}" expects "${Type.atomToString(key)}" param${suffix}`;
        Interpreter.raiseArgumentError(msg);
      };

      const toText = (term) =>
        Bitstring.toText(Elixir_String_Chars["to_string/1"](term));

      // Mirrors blank?/1: only nil and "" count as not given.
      const isBlank = (value) =>
        Type.isNil(value) || (Type.isBinary(value) && toText(value) === "");

      // Mirrors ensure_param_value_type!/1.
      const ensureValueType = (value) => {
        if (
          !Type.isAtom(value) &&
          !Type.isFloat(value) &&
          !Type.isInteger(value) &&
          !Type.isBinary(value)
        ) {
          Interpreter.raiseArgumentError(
            `invalid param value type (only atom, float, integer and string types are allowed), got: ${Interpreter.inspect(value)}`,
          );
        }
      };

      // Mirrors URI.encode(value, &URI.char_unreserved?/1).
      const encode = (term) =>
        encodeURIComponent(toText(term)).replace(
          /[!'()*]/g,
          (char) => `%${char.charCodeAt(0).toString(16).toUpperCase()}`,
        );

      const isDefault = (value, opts) => {
        const default_ = Type.tupleGet(
          Erlang_Lists["keyfind/3"](
            Type.atom("default"),
            Type.integer(1),
            opts,
          ),
          1,
        );

        // Mirrors the default?/2 clause for zeros: -0.0 is the default only
        // when the default is -0.0 too.
        if (
          Type.isNumber(value) &&
          Type.isNumber(default_) &&
          Number(Type.numberValue(value)) === 0 &&
          Number(Type.numberValue(default_)) === 0
        ) {
          const isNegativeZero = (term) =>
            Type.isFloat(term) && Object.is(Type.floatToNumber(term), -0);

          return isNegativeZero(value) === isNegativeZero(default_);
        }

        return (
          Interpreter.isEqual(value, default_) ||
          ((Type.isBinary(default_) ||
            Type.isNumber(default_) ||
            Type.isAtom(default_)) &&
            toText(value) === toText(default_))
        );
      };

      let path = routeText;
      const queryParams = [];

      for (const declaredParam of Type.listItems(declaredParams)) {
        const key = Type.tupleGet(declaredParam, 0);
        const opts = Type.tupleGet(declaredParam, 2);

        const found = Erlang_Lists["keyfind/3"](key, Type.integer(1), params);
        const isGiven = !Type.isFalse(found);
        const value = isGiven ? Type.tupleGet(found, 1) : Type.nil();

        if (routeParamNames.includes(Type.atomToString(key))) {
          if (isBlank(value)) {
            raiseMissingParam(key, "");
          }

          ensureValueType(value);

          const paramSegment = `:${Type.atomToString(key)}`;
          const encodedValue = encode(value);

          path = path
            .split("/")
            .map((segment) =>
              segment === paramSegment ? encodedValue : segment,
            )
            .join("/");

          continue;
        }

        const hasDefault = !Type.isFalse(
          Erlang_Lists["keyfind/3"](
            Type.atom("default"),
            Type.integer(1),
            opts,
          ),
        );

        if (!isGiven || isBlank(value)) {
          if (hasDefault) {
            continue;
          }

          if (!isGiven) {
            raiseMissingParam(key, "");
          }

          raiseMissingParam(key, Type.isNil(value) ? ", got nil" : ', got ""');
        }

        ensureValueType(value);

        if (hasDefault && isDefault(value, opts)) {
          continue;
        }

        queryParams.push([key, `${encode(key)}=${encode(value)}`]);
      }

      const declaredNames = Array.from(
        Type.listItems(declaredParams),
        (declaredParam) => Type.atomToString(Type.tupleGet(declaredParam, 0)),
      );

      for (const param of Type.listItems(params)) {
        const keyName = Type.atomToString(Type.tupleGet(param, 0));

        if (!declaredNames.includes(keyName)) {
          const msg = `page "${Interpreter.inspect(pageModule)}" doesn't expect "${keyName}" param`;
          Interpreter.raiseArgumentError(msg);
        }
      }

      if (queryParams.length === 0) {
        return Type.bitstring(path);
      }

      const queryString = queryParams
        .sort(([key1], [key2]) => Interpreter.compareTerms(key1, key2))
        .map(([_name, pair]) => pair)
        .join("&");

      return Type.bitstring(`${path}?${queryString}`);
    },
  };
}

function defineElixirStringCharsModule() {
  return {
    "to_string/1": (term) => {
      if (Type.isAtom(term) || Type.isBinary(term) || Type.isNumber(term)) {
        return Renderer.toBitstring(term);
      }

      if (Type.isList(term)) {
        return Erlang_Unicode["characters_to_binary/2"](
          term,
          Type.atom("utf8"),
        );
      }

      return Type.bitstring("Dummy String.Chars protocol result");
    },
  };
}

// Returns a stub of a term-bearing exception module (CaseClauseError,
// BadMapError, ...) whose message/1 mirrors the server's derivation: the
// label followed by the inspected term field padded onto its own indented
// line.
function defineElixirTermErrorModule(messageLabel) {
  return {
    "message/1": (struct) => {
      const term = Type.mapGet(struct, Type.atom("term"));

      return Type.bitstring(
        `${messageLabel}\n\n    ${Interpreter.inspect(term)}\n`,
      );
    },
  };
}

// The atom text of a module given by the name of its global, e.g. "erl_eval" for "Erlang_Erl_Eval".
function atomTextOfModule(moduleJsName) {
  if (moduleJsName === "Erlang") {
    return "erlang";
  }

  if (moduleJsName.startsWith("Erlang_")) {
    return moduleJsName.slice("Erlang_".length).toLowerCase();
  }

  return moduleJsName.replaceAll("_", ".");
}

function defineGlobalModule(moduleJsName, moduleObj) {
  globalThis[moduleJsName] = moduleObj;

  // Every test file defines the modules again, over the same objects, so by the
  // second one the metadata written here is an own key of the module - and left
  // in it would name itself as something the module exports.
  const exportedKeys = Object.keys(moduleObj).filter(
    (key) => key !== "__exports__",
  );

  moduleObj.__exports__ = new Set(exportedKeys);

  // Not enumerable, so that the module's own keys stay its functions.
  Object.defineProperty(moduleObj, "__exModule__", {
    configurable: true,
    value: Type.atom(atomTextOfModule(moduleJsName)),
    writable: true,
  });

  // The define functions of the interpreter, which a bundle uses, register these names as atoms.
  Type.registerAtoms([
    atomTextOfModule(moduleJsName),
    ...exportedKeys.map((key) => key.slice(0, key.lastIndexOf("/"))),
  ]);
}

export function defineRuntimeGlobals() {
  globalThis.Hologram ??= {};

  // jsdom runs a script element's code in a JavaScript realm of its own, where an object or a
  // promise the code creates is not an instance of this realm's Object or Promise, so the interop
  // layer would box it as an opaque native value. A browser has one realm, so the tests compile
  // code in this one. The real compile is tested on its own, in script_evaluator_test.mjs.
  ScriptEvaluator.compile = compileInTestRealm;

  // In the browser the runtime bundle bootstrap sets the config object before
  // any dispatch can run - mirror that invariant here. Frame tracking defaults
  // to off, matching how the suite ran before the shadow call stack existed.
  globalThis.Hologram.config ??= {
    errorOverlay: false,
    inspectLimit: 200,
    liveReload: false,
    stacktraces: false,
  };

  // The scripts of the file system and the open files do this in a browser.
  FileSystem.provideDeps({Bitstring, DroppedFileRegistry, ERTS, Type});
  ERTS.fileSystem = FileSystem;
  OpenFile.provideDeps({Bitstring, Type});
  ERTS.openFileClasses = {DroppedFileReader, OpenFile};

  // The runtime bundle sets the version of the server's PCRE2.
  ERTS.pcre2Version = "10.48 2026-08-31";

  // The scripts of the regex engine and the regex compiler do this in a browser. There each has its own
  // copy of the module that keeps the classes, here they share it.
  const regexDeps = {Bitstring, ERTS, Inspector, Interpreter, Type};
  RegexEngine.provideDeps(regexDeps);
  ERTS.regex = RegexEngine;
  RegexCompiler.provideDeps(regexDeps);
  RegexCompiler.providePropertyNames(PROPERTY_NAMES);
  ERTS.regexCompiler = RegexCompiler;

  // The script with the Unicode data comes with the compiler's.
  ERTS.regexUnicode = REGEX_UNICODE;

  CodeTable.install({ERTS, Interpreter, Type});
  CodeLoader.install({
    ERTS,
    HologramBoxedError,
    Interpreter,
    Type,
  });

  // The error bundle does this in a browser.
  ErrorPorts.provideDeps({
    Bitstring,
    HologramBoxedError,
    Interpreter,
    Type,
    WaitingCall,
  });

  defineGlobalModule("Erlang", Erlang);
  defineGlobalModule("Erlang_Application", Erlang_Application);
  defineGlobalModule(
    "Erlang_Application_Controller",
    Erlang_Application_Controller,
  );
  defineGlobalModule("Erlang_Atomics", Erlang_Atomics);
  defineGlobalModule("Erlang_Beam_Lib", Erlang_Beam_Lib);
  defineGlobalModule("Erlang_Binary", Erlang_Binary);
  defineGlobalModule("Erlang_Code", Erlang_Code);
  defineGlobalModule("Erlang_Code_Server", Erlang_Code_Server);
  defineGlobalModule("Erlang_Compile", Erlang_Compile);
  defineGlobalModule("Erlang_Crypto", Erlang_Crypto);
  defineGlobalModule("Erlang_Elixir", Erlang_Elixir);
  defineGlobalModule("Erlang_Elixir_Erl_Pass", Erlang_Elixir_Erl_Pass);
  defineGlobalModule("Erlang_Elixir_Errors", Erlang_Elixir_Errors);
  defineGlobalModule("Erlang_Erl_Erts_Errors", Erlang_Erl_Erts_Errors);
  defineGlobalModule("Erlang_Erl_Kernel_Errors", Erlang_Erl_Kernel_Errors);
  defineGlobalModule("Erlang_Erl_Stdlib_Errors", Erlang_Erl_Stdlib_Errors);
  defineGlobalModule("Erlang_Error_Handler", Erlang_Error_Handler);
  defineGlobalModule("Erlang_Erts_Code_Purger", Erlang_Erts_Code_Purger);
  defineGlobalModule("Erlang_Erts_Debug", Erlang_Erts_Debug);
  defineGlobalModule("Erlang_Erts_Internal", Erlang_Erts_Internal);
  defineGlobalModule("Erlang_Ets", Erlang_Ets);
  defineGlobalModule("Erlang_File", Erlang_File);
  defineGlobalModule("Erlang_Global", Erlang_Global);
  defineGlobalModule("Erlang_Hologram_Logger", Erlang_Hologram_Logger);
  defineGlobalModule("Erlang_Inet_Config", Erlang_Inet_Config);
  defineGlobalModule("Erlang_Init", Erlang_Init);
  defineGlobalModule("Erlang_Io", Erlang_Io);
  defineGlobalModule("Erlang_Lists", Erlang_Lists);
  defineGlobalModule("Erlang_Logger", Erlang_Logger);
  defineGlobalModule("Erlang_Logger_Simple_H", Erlang_Logger_Simple_H);
  defineGlobalModule("Erlang_Maps", Erlang_Maps);
  defineGlobalModule("Erlang_Math", Erlang_Math);
  defineGlobalModule("Erlang_Net_Kernel", Erlang_Net_Kernel);
  defineGlobalModule("Erlang_Os", Erlang_Os);
  defineGlobalModule("Erlang_Persistent_Term", Erlang_Persistent_Term);
  defineGlobalModule("Erlang_Prim_Buffer", Erlang_Prim_Buffer);
  defineGlobalModule("Erlang_Prim_File", Erlang_Prim_File);
  defineGlobalModule("Erlang_Ram_File", Erlang_Ram_File);
  defineGlobalModule("Erlang_Rand", Erlang_Rand);
  defineGlobalModule(
    "Erlang_Raw_File_Io_Compressed",
    Erlang_Raw_File_Io_Compressed,
  );
  defineGlobalModule("Erlang_Raw_File_Io_Delayed", Erlang_Raw_File_Io_Delayed);
  defineGlobalModule("Erlang_Re", Erlang_Re);
  defineGlobalModule("Erlang_Records", Erlang_Records);
  defineGlobalModule("Erlang_String", Erlang_String);
  defineGlobalModule("Erlang_Unicode", Erlang_Unicode);
  defineGlobalModule("Erlang_Unicode_Util", Erlang_Unicode_Util);
  defineGlobalModule("Erlang_Zlib", Erlang_Zlib);

  defineGlobalModule(
    "Elixir_ArithmeticError",
    defineElixirArithmeticErrorModule(),
  );

  defineGlobalModule("Elixir_BadArityError", {
    // Mirrors BadArityError.message/1.
    "message/1": (struct) =>
      Type.bitstring(
        buildBadArityErrorMsg(
          Type.mapGet(struct, Type.atom("function")),
          Type.listToArray(Type.mapGet(struct, Type.atom("args"))),
        ),
      ),
  });

  defineGlobalModule("Elixir_BadBooleanError", {
    // Mirrors BadBooleanError.message/1.
    "message/1": (struct) => {
      const operator = Type.atomToString(
        Type.mapGet(struct, Type.atom("operator")),
      );

      return defineElixirTermErrorModule(
        `expected a boolean on left-side of "${operator}", got:`,
      )["message/1"](struct);
    },
  });

  defineGlobalModule("Elixir_BadFunctionError", {
    // Mirrors BadFunctionError.message/1 (single-line, unlike the other
    // term-bearing exceptions).
    "message/1": (struct) => {
      const term = Type.mapGet(struct, Type.atom("term"));

      return Type.bitstring(
        `expected a function, got: ${Interpreter.inspect(term)}`,
      );
    },
  });

  defineGlobalModule(
    "Elixir_BadMapError",
    defineElixirTermErrorModule("expected a map, got:"),
  );

  defineGlobalModule(
    "Elixir_CaseClauseError",
    defineElixirTermErrorModule("no case clause matching:"),
  );

  defineGlobalModule("Elixir_Code", {...Elixir_Code});

  defineGlobalModule("Elixir_CondClauseError", {
    // Mirrors CondClauseError.message/1 (fixed text, no fields).
    "message/1": (_struct) =>
      Type.bitstring("no cond clause evaluated to a truthy value"),
  });

  defineGlobalModule("Elixir_Enum", defineElixirEnumModule());

  defineGlobalModule("Elixir_ErlangError", {
    // Mirrors ErlangError.message/1: an eager message passes through,
    // otherwise the text derives from the inspected original reason. The details
    // in the reason field are left out, since the Elixir twins compare rescued
    // errors, and rescue gives no details for the reasons that end up here.
    "message/1": (struct) => {
      const message = Type.mapGet(struct, Type.atom("message"));

      if (message !== undefined) {
        return message;
      }

      const original = Type.mapGet(struct, Type.atom("original"));

      return Type.bitstring(`Erlang error: ${Interpreter.inspect(original)}`);
    },

    "normalize/2": Elixir_ErlangError["normalize/2"],
  });

  defineGlobalModule("Elixir_Exception", {
    ...defineElixirExceptionModule(),
    // The real port, the way Elixir_FunctionClauseError below is the real one -
    // anything rendering a stacktrace in a test renders it as the client does.
    "format_stacktrace/1": Elixir_Exception["format_stacktrace/1"],
  });

  defineGlobalModule("Elixir_FunctionClauseError", {
    ...Elixir_FunctionClauseError,
  });

  defineGlobalModule(
    "Elixir_Hologram_Router_Helpers",
    defineElixirHologramRouterHelpersModule(),
  );

  defineGlobalModule("Elixir_IO", {
    // Mirrors IO.chardata_to_string/1, for valid chardata.
    "chardata_to_string/1": (chardata) =>
      Type.isBinary(chardata)
        ? chardata
        : Erlang_Unicode["characters_to_binary/2"](chardata, Type.atom("utf8")),
  });

  defineGlobalModule("Elixir_Kernel", {...Elixir_Kernel});

  defineGlobalModule("Elixir_KeyError", {
    // Mirrors KeyError.message/1: an eager message passes through, otherwise
    // the text derives from the key and term fields.
    "message/1": (struct) => {
      const message = Type.mapGet(struct, Type.atom("message"));

      if (!Type.isNil(message)) {
        return message;
      }

      const key = Interpreter.inspect(Type.mapGet(struct, Type.atom("key")));
      const term = Type.mapGet(struct, Type.atom("term"));

      if (Type.isNil(term)) {
        return Type.bitstring(`key ${key} not found`);
      }

      const opts = Type.keywordList([
        [
          Type.atom("custom_options"),
          Type.keywordList([[Type.atom("sort_maps"), Type.boolean(true)]]),
        ],
      ]);

      return Type.bitstring(
        `key ${key} not found in:\n\n    ${Interpreter.inspect(term, opts)}\n`,
      );
    },
  });

  defineGlobalModule("Elixir_Macro", {...Elixir_Macro});

  defineGlobalModule(
    "Elixir_MatchError",
    defineElixirTermErrorModule("no match of right hand side value:"),
  );

  defineGlobalModule("Elixir_Module_ParallelChecker", {
    ...Elixir_Module_ParallelChecker,
  });

  defineGlobalModule("Elixir_String_Chars", defineElixirStringCharsModule());

  defineGlobalModule("Elixir_String_Tokenizer", {...Elixir_String_Tokenizer});

  defineGlobalModule(
    "Elixir_TryClauseError",
    defineElixirTermErrorModule("no try clause matching:"),
  );

  defineGlobalModule("Elixir_UndefinedFunctionError", {
    // Mirrors UndefinedFunctionError.message/1: an eager message passes
    // through, otherwise the text names the missing function and states why
    // the call couldn't be made. With no stated reason, it asks whether the
    // module exports module_info/0 to tell a missing function from a missing
    // module (the :"undefined local" reason and a nil module aren't mirrored).
    "message/1": (struct) => {
      const message = Type.mapGet(struct, Type.atom("message"));

      if (message !== undefined && !Type.isNil(message)) {
        return message;
      }

      const module = Type.mapGet(struct, Type.atom("module"));
      const functionTerm = Type.mapGet(struct, Type.atom("function"));
      const arityTerm = Type.mapGet(struct, Type.atom("arity"));
      let reason = Type.mapGet(struct, Type.atom("reason"));

      if (Type.isNil(reason)) {
        if (Type.isNil(functionTerm) || Type.isNil(arityTerm)) {
          return Type.bitstring("undefined function");
        }

        const isExported = Erlang["function_exported/3"](
          module,
          Type.atom("module_info"),
          Type.integer(0),
        );

        reason = Type.atom(
          Type.isTrue(isExported)
            ? "function not exported"
            : "module could not be loaded",
        );
      }

      const moduleName = Interpreter.inspect(module);
      const functionName = Type.atomToString(functionTerm);
      const arity = Type.integerToNumber(arityTerm);
      const mfa = `${moduleName}.${functionName}/${arity}`;

      if (Type.atomToString(reason) !== "module could not be loaded") {
        return Type.bitstring(`function ${mfa} is undefined or private`);
      }

      // The alias hint is offered only for a module named by a single segment,
      // which is what an undefined alias looks like.
      const segments = moduleName.split(".");

      const hint =
        Type.isAlias(module) && segments.length === 1
          ? ". Make sure the module name is correct and has been specified in full (or that an alias has been defined)"
          : "";

      return Type.bitstring(
        `function ${mfa} is undefined (module ${moduleName} is not available)${hint}`,
      );
    },
  });

  defineGlobalModule(
    "Elixir_WithClauseError",
    defineElixirTermErrorModule("no with clause matching:"),
  );
}

// Mirrors Code.Identifier.extract_anonymous_fun_parent/1: the name the BEAM
// gives a function defined inside another one spells out the definition it
// belongs to.
function extractAnonymousFunParent(functionName) {
  if (!functionName.startsWith("-")) {
    return null;
  }

  const segments = functionName.slice(1).split("/");
  const trailing = segments.pop().split("-");

  if (trailing.length !== 4 || trailing[3] !== "") {
    return null;
  }

  return {name: segments.join("/"), arity: trailing[0]};
}

// Mirrors Exception.format_mfa/3, simplified: the function name is quoted
// unless it reads as a plain identifier, whereas the server also leaves the
// operator names unquoted.
function formatMfa(module, functionName, arity) {
  const parent = extractAnonymousFunParent(functionName);
  const moduleName = Interpreter.inspect(module);

  if (parent !== null) {
    return `anonymous fn/${arity} in ${moduleName}.${parent.name}/${parent.arity}`;
  }

  const inspectedName = /^[_a-zA-Z][_a-zA-Z0-9]*[?!]?$/.test(functionName)
    ? functionName
    : `"${functionName}"`;

  return `${moduleName}.${inspectedName}/${arity}`;
}

export function inspectEx(term) {
  console.log(Interpreter.inspect(term));

  return term;
}
