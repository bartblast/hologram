"use strict";

import Interpreter from "./interpreter.mjs";

import ManuallyPortedElixirCode from "./elixir/code.mjs";
import ManuallyPortedElixirErlangError from "./elixir/erlang_error.mjs";
import ManuallyPortedElixirException from "./elixir/exception.mjs";
import ManuallyPortedElixirFunctionClauseError from "./elixir/function_clause_error.mjs";
import ManuallyPortedElixirHologramJS from "./elixir/hologram/js.mjs";
import ManuallyPortedElixirHologramRouterHelpers from "./elixir/hologram/router/helpers.mjs";
import ManuallyPortedElixirIO from "./elixir/io.mjs";
import ManuallyPortedElixirInspectAlgebra from "./elixir/inspect/algebra.mjs";
import ManuallyPortedElixirInspectAny from "./elixir/inspect/any.mjs";
import ManuallyPortedElixirInspectAtom from "./elixir/inspect/atom.mjs";
import ManuallyPortedElixirInspectBitString from "./elixir/inspect/bit_string.mjs";
import ManuallyPortedElixirInspectFloat from "./elixir/inspect/float.mjs";
import ManuallyPortedElixirInspectFunction from "./elixir/inspect/function.mjs";
import ManuallyPortedElixirInspectHologramQuery from "./elixir/inspect/hologram/query.mjs";
import ManuallyPortedElixirInspectInteger from "./elixir/inspect/integer.mjs";
import ManuallyPortedElixirInspectList from "./elixir/inspect/list.mjs";
import ManuallyPortedElixirInspectMap from "./elixir/inspect/map.mjs";
import ManuallyPortedElixirInspectPID from "./elixir/inspect/pid.mjs";
import ManuallyPortedElixirInspectPort from "./elixir/inspect/port.mjs";
import ManuallyPortedElixirInspectReference from "./elixir/inspect/reference.mjs";
import ManuallyPortedElixirInspectRegex from "./elixir/inspect/regex.mjs";
import ManuallyPortedElixirInspectTuple from "./elixir/inspect/tuple.mjs";
import ManuallyPortedElixirKernel from "./elixir/kernel.mjs";
import ManuallyPortedElixirMacro from "./elixir/macro.mjs";
import ManuallyPortedElixirModuleParallelChecker from "./elixir/module/parallel_checker.mjs";
import ManuallyPortedElixirProtocolUndefinedError from "./elixir/protocol/undefined_error.mjs";
import ManuallyPortedElixirString from "./elixir/string.mjs";
import ManuallyPortedElixirStringTokenizer from "./elixir/string/tokenizer.mjs";
import ManuallyPortedElixirStringUnicode from "./elixir/string/unicode.mjs";
import ManuallyPortedElixirTask from "./elixir/task.mjs";

// Registers the manually ported Elixir functions, except the data layer's, which are defined in
// data_layer.mjs.
export default class PortedFunctions {
  static define() {
    Interpreter.defineManuallyPortedFunction(
      "Code",
      "ensure_compiled/1",
      "public",
      ManuallyPortedElixirCode["ensure_compiled/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "ErlangError",
      "normalize/2",
      "public",
      ManuallyPortedElixirErlangError["normalize/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Exception",
      "format_stacktrace/1",
      "public",
      ManuallyPortedElixirException["format_stacktrace/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "FunctionClauseError",
      "blame/2",
      "public",
      ManuallyPortedElixirFunctionClauseError["blame/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "FunctionClauseError",
      "message/1",
      "public",
      ManuallyPortedElixirFunctionClauseError["message/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.JS",
      "call/4",
      "public",
      ManuallyPortedElixirHologramJS["call/4"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.JS",
      "delete/3",
      "public",
      ManuallyPortedElixirHologramJS["delete/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.JS",
      "dispatch_event/5",
      "public",
      ManuallyPortedElixirHologramJS["dispatch_event/5"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.JS",
      "element/1",
      "public",
      ManuallyPortedElixirHologramJS["element/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.JS",
      "eval/1",
      "public",
      ManuallyPortedElixirHologramJS["eval/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.JS",
      "exec/1",
      "public",
      ManuallyPortedElixirHologramJS["exec/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.JS",
      "get/3",
      "public",
      ManuallyPortedElixirHologramJS["get/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.JS",
      "instanceof/3",
      "public",
      ManuallyPortedElixirHologramJS["instanceof/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.JS",
      "new/3",
      "public",
      ManuallyPortedElixirHologramJS["new/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.JS",
      "set/4",
      "public",
      ManuallyPortedElixirHologramJS["set/4"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.JS",
      "typeof/2",
      "public",
      ManuallyPortedElixirHologramJS["typeof/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Router.Helpers",
      "asset_path/1",
      "public",
      ManuallyPortedElixirHologramRouterHelpers["asset_path/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "IO",
      "inspect/1",
      "public",
      ManuallyPortedElixirIO["inspect/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "IO",
      "inspect/2",
      "public",
      ManuallyPortedElixirIO["inspect/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "IO",
      "inspect/3",
      "public",
      ManuallyPortedElixirIO["inspect/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "IO",
      "warn/1",
      "public",
      ManuallyPortedElixirIO["warn/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "IO",
      "warn/2",
      "public",
      ManuallyPortedElixirIO["warn/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "IO",
      "warn_once/3",
      "public",
      ManuallyPortedElixirIO["warn_once/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Inspect.Algebra",
      "color_doc/3",
      "public",
      ManuallyPortedElixirInspectAlgebra["color_doc/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Inspect.Algebra",
      "format/2",
      "public",
      ManuallyPortedElixirInspectAlgebra["format/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Inspect.Algebra",
      "to_doc/2",
      "public",
      ManuallyPortedElixirInspectAlgebra["to_doc/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Inspect.Algebra",
      "to_doc_with_opts/2",
      "public",
      ManuallyPortedElixirInspectAlgebra["to_doc_with_opts/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Inspect.Any",
      "inspect/2",
      "public",
      ManuallyPortedElixirInspectAny["inspect/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Inspect.Atom",
      "inspect/2",
      "public",
      ManuallyPortedElixirInspectAtom["inspect/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Inspect.BitString",
      "inspect/2",
      "public",
      ManuallyPortedElixirInspectBitString["inspect/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Inspect.Float",
      "inspect/2",
      "public",
      ManuallyPortedElixirInspectFloat["inspect/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Inspect.Function",
      "inspect/2",
      "public",
      ManuallyPortedElixirInspectFunction["inspect/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Inspect.Hologram.Query",
      "inspect/2",
      "public",
      ManuallyPortedElixirInspectHologramQuery["inspect/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Inspect.Integer",
      "inspect/2",
      "public",
      ManuallyPortedElixirInspectInteger["inspect/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Inspect.List",
      "inspect/2",
      "public",
      ManuallyPortedElixirInspectList["inspect/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Inspect.Map",
      "inspect/2",
      "public",
      ManuallyPortedElixirInspectMap["inspect/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Inspect.PID",
      "inspect/2",
      "public",
      ManuallyPortedElixirInspectPID["inspect/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Inspect.Port",
      "inspect/2",
      "public",
      ManuallyPortedElixirInspectPort["inspect/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Inspect.Reference",
      "inspect/2",
      "public",
      ManuallyPortedElixirInspectReference["inspect/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Inspect.Regex",
      "inspect/2",
      "public",
      ManuallyPortedElixirInspectRegex["inspect/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Inspect.Tuple",
      "inspect/2",
      "public",
      ManuallyPortedElixirInspectTuple["inspect/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Kernel",
      "inspect/1",
      "public",
      ManuallyPortedElixirKernel["inspect/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Kernel",
      "inspect/2",
      "public",
      ManuallyPortedElixirKernel["inspect/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Macro",
      "inspect_atom/3",
      "public",
      ManuallyPortedElixirMacro["inspect_atom/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Module.ParallelChecker",
      "verify/1",
      "public",
      ManuallyPortedElixirModuleParallelChecker["verify/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Protocol.UndefinedError",
      "message/1",
      "public",
      ManuallyPortedElixirProtocolUndefinedError["message/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "String",
      "contains?/2",
      "public",
      ManuallyPortedElixirString["contains?/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "String",
      "replace/3",
      "public",
      ManuallyPortedElixirString["replace/3"],
      ManuallyPortedElixirString["replace@async/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "String",
      "trim/1",
      "public",
      ManuallyPortedElixirString["trim/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "String.Tokenizer",
      "tokenize/1",
      "public",
      ManuallyPortedElixirStringTokenizer["tokenize/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "String.Unicode",
      "case_context/1",
      "private",
      ManuallyPortedElixirStringUnicode["case_context/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "String.Unicode",
      "downcase/3",
      "public",
      ManuallyPortedElixirStringUnicode["downcase/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "String.Unicode",
      "upcase/3",
      "public",
      ManuallyPortedElixirStringUnicode["upcase/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Task",
      "await/1",
      "public",
      ManuallyPortedElixirTask["await/1"],
    );
  }
}
