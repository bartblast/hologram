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
  // Start acos/1
  "acos/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "math", "acos", [number]);
    }

    const value = Type.isInteger(number)
      ? Interpreter.integerToDouble(Type.integerToBigInt(number))
      : Type.floatToNumber(number);

    const result = Number.isFinite(value) ? Math.acos(value) : NaN;

    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "math", "acos", [number]);
    }

    return Type.float(result);
  },
  // End acos/1
  // Deps: []

  // Start acosh/1
  "acosh/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "math", "acosh", [number]);
    }

    const value = Type.isInteger(number)
      ? Interpreter.integerToDouble(Type.integerToBigInt(number))
      : Type.floatToNumber(number);

    const result = Number.isFinite(value) ? Math.acosh(value) : NaN;

    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "math", "acosh", [number]);
    }

    return Type.float(result);
  },
  // End acosh/1
  // Deps: []

  // Start asin/1
  "asin/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "math", "asin", [number]);
    }

    const value = Type.isInteger(number)
      ? Interpreter.integerToDouble(Type.integerToBigInt(number))
      : Type.floatToNumber(number);

    const result = Number.isFinite(value) ? Math.asin(value) : NaN;

    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "math", "asin", [number]);
    }

    return Type.float(result);
  },
  // End asin/1
  // Deps: []

  // Start asinh/1
  "asinh/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "math", "asinh", [number]);
    }

    const value = Type.isInteger(number)
      ? Interpreter.integerToDouble(Type.integerToBigInt(number))
      : Type.floatToNumber(number);

    const result = Number.isFinite(value) ? Math.asinh(value) : NaN;

    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "math", "asinh", [number]);
    }

    return Type.float(result);
  },
  // End asinh/1
  // Deps: []

  // Start atan/1
  "atan/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "math", "atan", [number]);
    }

    const value = Type.isInteger(number)
      ? Interpreter.integerToDouble(Type.integerToBigInt(number))
      : Type.floatToNumber(number);

    const result = Number.isFinite(value) ? Math.atan(value) : NaN;

    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "math", "atan", [number]);
    }

    return Type.float(result);
  },
  // End atan/1
  // Deps: []

  // Start atan2/2
  "atan2/2": (y, x) => {
    if (!Type.isNumber(y)) {
      Interpreter.raiseBifError("badarg", "math", "atan2", [y, x]);
    }

    const yValue = Type.isInteger(y)
      ? Interpreter.integerToDouble(Type.integerToBigInt(y))
      : Type.floatToNumber(y);

    if (!Number.isFinite(yValue)) {
      Interpreter.raiseBifError("badarith", "math", "atan2", [y, x]);
    }

    if (!Type.isNumber(x)) {
      Interpreter.raiseBifError("badarg", "math", "atan2", [y, x]);
    }

    const xValue = Type.isInteger(x)
      ? Interpreter.integerToDouble(Type.integerToBigInt(x))
      : Type.floatToNumber(x);

    if (!Number.isFinite(xValue)) {
      Interpreter.raiseBifError("badarith", "math", "atan2", [y, x]);
    }

    const result = Math.atan2(yValue, xValue);

    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "math", "atan2", [y, x]);
    }

    return Type.float(result);
  },
  // End atan2/2
  // Deps: []

  // Start atanh/1
  "atanh/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "math", "atanh", [number]);
    }

    const value = Type.isInteger(number)
      ? Interpreter.integerToDouble(Type.integerToBigInt(number))
      : Type.floatToNumber(number);

    const result = Number.isFinite(value) ? Math.atanh(value) : NaN;

    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "math", "atanh", [number]);
    }

    return Type.float(result);
  },
  // End atanh/1
  // Deps: []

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

  // Start cos/1
  "cos/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "math", "cos", [number]);
    }

    const value = Type.isInteger(number)
      ? Interpreter.integerToDouble(Type.integerToBigInt(number))
      : Type.floatToNumber(number);

    const result = Number.isFinite(value) ? Math.cos(value) : NaN;

    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "math", "cos", [number]);
    }

    return Type.float(result);
  },
  // End cos/1
  // Deps: []

  // Start cosh/1
  "cosh/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "math", "cosh", [number]);
    }

    const value = Type.isInteger(number)
      ? Interpreter.integerToDouble(Type.integerToBigInt(number))
      : Type.floatToNumber(number);

    const result = Number.isFinite(value) ? Math.cosh(value) : NaN;

    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "math", "cosh", [number]);
    }

    return Type.float(result);
  },
  // End cosh/1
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

  // Start fmod/2
  "fmod/2": (dividend, divisor) => {
    if (!Type.isNumber(dividend)) {
      Interpreter.raiseBifError("badarg", "math", "fmod", [dividend, divisor]);
    }

    const dividendValue = Type.isInteger(dividend)
      ? Interpreter.integerToDouble(Type.integerToBigInt(dividend))
      : Type.floatToNumber(dividend);

    if (!Number.isFinite(dividendValue)) {
      Interpreter.raiseBifError("badarith", "math", "fmod", [
        dividend,
        divisor,
      ]);
    }

    if (!Type.isNumber(divisor)) {
      Interpreter.raiseBifError("badarg", "math", "fmod", [dividend, divisor]);
    }

    const divisorValue = Type.isInteger(divisor)
      ? Interpreter.integerToDouble(Type.integerToBigInt(divisor))
      : Type.floatToNumber(divisor);

    if (!Number.isFinite(divisorValue)) {
      Interpreter.raiseBifError("badarith", "math", "fmod", [
        dividend,
        divisor,
      ]);
    }

    // JavaScript's % on doubles is IEEE fmod: truncated, with the dividend's sign.
    const result = dividendValue % divisorValue;

    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "math", "fmod", [
        dividend,
        divisor,
      ]);
    }

    return Type.float(result);
  },
  // End fmod/2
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

  // Start log10/1
  "log10/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "math", "log10", [number]);
    }

    const value = Type.isInteger(number)
      ? Interpreter.integerToDouble(Type.integerToBigInt(number))
      : Type.floatToNumber(number);

    const result = Number.isFinite(value) ? Math.log10(value) : NaN;

    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "math", "log10", [number]);
    }

    return Type.float(result);
  },
  // End log10/1
  // Deps: []

  // Start log2/1
  "log2/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "math", "log2", [number]);
    }

    const value = Type.isInteger(number)
      ? Interpreter.integerToDouble(Type.integerToBigInt(number))
      : Type.floatToNumber(number);

    const result = Number.isFinite(value) ? Math.log2(value) : NaN;

    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "math", "log2", [number]);
    }

    return Type.float(result);
  },
  // End log2/1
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

  // Start sin/1
  "sin/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "math", "sin", [number]);
    }

    const value = Type.isInteger(number)
      ? Interpreter.integerToDouble(Type.integerToBigInt(number))
      : Type.floatToNumber(number);

    const result = Number.isFinite(value) ? Math.sin(value) : NaN;

    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "math", "sin", [number]);
    }

    return Type.float(result);
  },
  // End sin/1
  // Deps: []

  // Start sinh/1
  "sinh/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "math", "sinh", [number]);
    }

    const value = Type.isInteger(number)
      ? Interpreter.integerToDouble(Type.integerToBigInt(number))
      : Type.floatToNumber(number);

    const result = Number.isFinite(value) ? Math.sinh(value) : NaN;

    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "math", "sinh", [number]);
    }

    return Type.float(result);
  },
  // End sinh/1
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

  // Start tan/1
  "tan/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "math", "tan", [number]);
    }

    const value = Type.isInteger(number)
      ? Interpreter.integerToDouble(Type.integerToBigInt(number))
      : Type.floatToNumber(number);

    const result = Number.isFinite(value) ? Math.tan(value) : NaN;

    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "math", "tan", [number]);
    }

    return Type.float(result);
  },
  // End tan/1
  // Deps: []

  // Start tanh/1
  "tanh/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "math", "tanh", [number]);
    }

    const value = Type.isInteger(number)
      ? Interpreter.integerToDouble(Type.integerToBigInt(number))
      : Type.floatToNumber(number);

    const result = Number.isFinite(value) ? Math.tanh(value) : NaN;

    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "math", "tanh", [number]);
    }

    return Type.float(result);
  },
  // End tanh/1
  // Deps: []

  // Start tau/0
  "tau/0": () => {
    return Type.float(2 * Math.PI);
  },
  // End tau/0
  // Deps: []
};

export default Erlang_Math;
