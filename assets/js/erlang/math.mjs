"use strict";

import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// NOTE: Math methods and BigInt incompatibility
// Hologram integers use BigInt internally, but JavaScript's Math methods cannot work with BigInt values.
// Integer arguments are converted to doubles with Interpreter.integerToDouble/1, which rounds the way the BEAM does,
// and an integer too big for a double raises badarith, as on the BEAM.

const Erlang_Math = {
  // Start ceil/1
  "ceil/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "math", "ceil", [number]);
    }

    if (Type.isFloat(number)) {
      return Type.float(Math.ceil(Type.floatToNumber(number)));
    }

    const value = Interpreter.integerToDouble(Type.integerToBigInt(number));

    if (!Number.isFinite(value)) {
      Interpreter.raiseBifError("badarith", "math", "ceil", [number]);
    }

    return Type.float(value);
  },
  // End ceil/1
  // Deps: []

  // Start exp/1
  "exp/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "math", "exp", [number]);
    }

    const value = Type.isInteger(number)
      ? Interpreter.integerToDouble(Type.integerToBigInt(number))
      : Type.floatToNumber(number);

    if (!Number.isFinite(value)) {
      Interpreter.raiseBifError("badarith", "math", "exp", [number]);
    }

    const result = Math.exp(value);

    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "math", "exp", [number]);
    }

    return Type.float(result);
  },
  // End exp/1
  // Deps: []

  // Start floor/1
  "floor/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "math", "floor", [number]);
    }

    if (Type.isFloat(number)) {
      return Type.float(Math.floor(Type.floatToNumber(number)));
    }

    const value = Interpreter.integerToDouble(Type.integerToBigInt(number));

    if (!Number.isFinite(value)) {
      Interpreter.raiseBifError("badarith", "math", "floor", [number]);
    }

    return Type.float(value);
  },
  // End floor/1
  // Deps: []

  // Start log/1
  "log/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "math", "log", [number]);
    }

    const value = Type.isInteger(number)
      ? Interpreter.integerToDouble(Type.integerToBigInt(number))
      : Type.floatToNumber(number);

    if (!Number.isFinite(value) || value <= 0) {
      Interpreter.raiseBifError("badarith", "math", "log", [number]);
    }

    return Type.float(Math.log(value));
  },
  // End log/1
  // Deps: []

  // Start pi/0
  "pi/0": () => {
    return Type.float(Math.PI);
  },
  // End pi/0
  // Deps: []

  // Start pow/2
  "pow/2": (base, exponent) => {
    if (!Type.isNumber(base)) {
      Interpreter.raiseBifError("badarg", "math", "pow", [base, exponent]);
    }

    const baseValue = Type.isInteger(base)
      ? Interpreter.integerToDouble(Type.integerToBigInt(base))
      : Type.floatToNumber(base);

    if (!Number.isFinite(baseValue)) {
      Interpreter.raiseBifError("badarith", "math", "pow", [base, exponent]);
    }

    if (!Type.isNumber(exponent)) {
      Interpreter.raiseBifError("badarg", "math", "pow", [base, exponent]);
    }

    const exponentValue = Type.isInteger(exponent)
      ? Interpreter.integerToDouble(Type.integerToBigInt(exponent))
      : Type.floatToNumber(exponent);

    if (!Number.isFinite(exponentValue)) {
      Interpreter.raiseBifError("badarith", "math", "pow", [base, exponent]);
    }

    const result = Math.pow(baseValue, exponentValue);

    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "math", "pow", [base, exponent]);
    }

    return Type.float(result);
  },
  // End pow/2
  // Deps: []

  // Start sqrt/1
  "sqrt/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "math", "sqrt", [number]);
    }

    const value = Type.isInteger(number)
      ? Interpreter.integerToDouble(Type.integerToBigInt(number))
      : Type.floatToNumber(number);

    const result = Number.isFinite(value) ? Math.sqrt(value) : NaN;

    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "math", "sqrt", [number]);
    }

    return Type.float(result);
  },
  // End sqrt/1
  // Deps: []

  // Start tau/0
  "tau/0": () => {
    return Type.float(2 * Math.PI);
  },
  // End tau/0
  // Deps: []
};

export default Erlang_Math;
