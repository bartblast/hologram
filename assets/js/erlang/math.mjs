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

  // Start erf/1
  "erf/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "math", "erf", [number]);
    }

    const value = Type.isInteger(number)
      ? Interpreter.integerToDouble(Type.integerToBigInt(number))
      : Type.floatToNumber(number);

    // Ported line by line from FreeBSD msun lib/msun/src/s_erf.c (Sun's fdlibm), which carries this notice:
    //
    // ====================================================
    // Copyright (C) 1993 by Sun Microsystems, Inc. All rights reserved.
    //
    // Developed at SunPro, a Sun Microsystems, Inc. business.
    // Permission to use, copy, modify, and distribute this
    // software is freely granted, provided that this notice
    // is preserved.
    // ====================================================
    //
    // The NaN and infinity branch is left out, since only finite values reach it.
    const erf = (x) => {
      const tiny = 1e-300;
      const one = 1;
      const erx = 8.45062911510467529297e-1;
      const efx = 1.28379167095512586316e-1;
      const efx8 = 1.02703333676410069053;
      const pp0 = 1.28379167095512558561e-1;
      const pp1 = -3.2504210724700149937e-1;
      const pp2 = -2.84817495755985104766e-2;
      const pp3 = -5.77027029648944159157e-3;
      const pp4 = -2.37630166566501626084e-5;
      const qq1 = 3.97917223959155352819e-1;
      const qq2 = 6.50222499887672944485e-2;
      const qq3 = 5.08130628187576562776e-3;
      const qq4 = 1.32494738004321644526e-4;
      const qq5 = -3.9602282787753681232e-6;
      const pa0 = -2.36211856075265944077e-3;
      const pa1 = 4.14856118683748331666e-1;
      const pa2 = -3.72207876035701323847e-1;
      const pa3 = 3.18346619901161753674e-1;
      const pa4 = -1.10894694282396677476e-1;
      const pa5 = 3.54783043256182359371e-2;
      const pa6 = -2.166375594868790843e-3;
      const qa1 = 1.06420880400844228286e-1;
      const qa2 = 5.40397917702171048937e-1;
      const qa3 = 7.18286544141962662868e-2;
      const qa4 = 1.26171219808761642112e-1;
      const qa5 = 1.36370839120290507362e-2;
      const qa6 = 1.1984499846799107417e-2;
      const ra0 = -9.86494403484714822705e-3;
      const ra1 = -6.93858572707181764372e-1;
      const ra2 = -1.05586262253232909814e1;
      const ra3 = -6.23753324503260060396e1;
      const ra4 = -1.62396669462573470355e2;
      const ra5 = -1.84605092906711035994e2;
      const ra6 = -8.12874355063065934246e1;
      const ra7 = -9.81432934416914548592;
      const sa1 = 1.96512716674392571292e1;
      const sa2 = 1.376577541435190426e2;
      const sa3 = 4.34565877475229228821e2;
      const sa4 = 6.45387271733267880336e2;
      const sa5 = 4.29008140027567833386e2;
      const sa6 = 1.08635005541779435134e2;
      const sa7 = 6.57024977031928170135;
      const sa8 = -6.04244152148580987438e-2;
      const rb0 = -9.86494292470009928597e-3;
      const rb1 = -7.99283237680523006574e-1;
      const rb2 = -1.77579549177547519889e1;
      const rb3 = -1.60636384855821916062e2;
      const rb4 = -6.37566443368389627722e2;
      const rb5 = -1.02509513161107724954e3;
      const rb6 = -4.83519191608651397019e2;
      const sb1 = 3.03380607434824582924e1;
      const sb2 = 3.25792512996573918826e2;
      const sb3 = 1.53672958608443695994e3;
      const sb4 = 3.19985821950859553908e3;
      const sb5 = 2.55305040643316442583e3;
      const sb6 = 4.74528541206955367215e2;
      const sb7 = -2.24409524465858183362e1;

      // Word access: the high word is at index 1 on little-endian platforms.
      const buffer = new ArrayBuffer(8);
      const doubleView = new Float64Array(buffer);
      const wordView = new Int32Array(buffer);

      doubleView[0] = x;
      const hx = wordView[1];
      const ix = hx & 0x7fffffff;

      if (ix < 0x3feb0000) {
        // |x| < 0.84375
        if (ix < 0x3e300000) {
          // |x| < 2**-28
          if (ix < 0x00800000) {
            // avoid spurious underflow
            return (8 * x + efx8 * x) / 8;
          }

          return x + efx * x;
        }

        const z = x * x;
        const r = pp0 + z * (pp1 + z * (pp2 + z * (pp3 + z * pp4)));
        const s = one + z * (qq1 + z * (qq2 + z * (qq3 + z * (qq4 + z * qq5))));
        const y = r / s;

        return x + x * y;
      }

      if (ix < 0x3ff40000) {
        // 0.84375 <= |x| < 1.25
        const s = Math.abs(x) - one;

        const P =
          pa0 +
          s * (pa1 + s * (pa2 + s * (pa3 + s * (pa4 + s * (pa5 + s * pa6)))));

        const Q =
          one +
          s * (qa1 + s * (qa2 + s * (qa3 + s * (qa4 + s * (qa5 + s * qa6)))));

        return hx >= 0 ? erx + P / Q : -erx - P / Q;
      }

      if (ix >= 0x40180000) {
        // inf > |x| >= 6
        return hx >= 0 ? one - tiny : tiny - one;
      }

      x = Math.abs(x);
      const s = one / (x * x);
      let R, S;

      if (ix < 0x4006db6e) {
        // |x| < 1/0.35
        R =
          ra0 +
          s *
            (ra1 +
              s *
                (ra2 +
                  s * (ra3 + s * (ra4 + s * (ra5 + s * (ra6 + s * ra7))))));

        S =
          one +
          s *
            (sa1 +
              s *
                (sa2 +
                  s *
                    (sa3 +
                      s *
                        (sa4 + s * (sa5 + s * (sa6 + s * (sa7 + s * sa8)))))));
      } else {
        // |x| >= 1/0.35
        R =
          rb0 +
          s * (rb1 + s * (rb2 + s * (rb3 + s * (rb4 + s * (rb5 + s * rb6)))));

        S =
          one +
          s *
            (sb1 +
              s *
                (sb2 +
                  s * (sb3 + s * (sb4 + s * (sb5 + s * (sb6 + s * sb7))))));
      }

      // SET_LOW_WORD(z, 0)
      doubleView[0] = x;
      wordView[0] = 0;
      const z = doubleView[0];

      const r = Math.exp(-z * z - 0.5625) * Math.exp((z - x) * (z + x) + R / S);

      return hx >= 0 ? one - r / x : r / x - one;
    };

    const result = Number.isFinite(value) ? erf(value) : NaN;

    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "math", "erf", [number]);
    }

    return Type.float(result);
  },
  // End erf/1
  // Deps: []

  // Start erfc/1
  "erfc/1": (number) => {
    if (!Type.isNumber(number)) {
      Interpreter.raiseBifError("badarg", "math", "erfc", [number]);
    }

    const value = Type.isInteger(number)
      ? Interpreter.integerToDouble(Type.integerToBigInt(number))
      : Type.floatToNumber(number);

    // Ported line by line from FreeBSD msun lib/msun/src/s_erf.c (Sun's fdlibm), which carries this notice:
    //
    // ====================================================
    // Copyright (C) 1993 by Sun Microsystems, Inc. All rights reserved.
    //
    // Developed at SunPro, a Sun Microsystems, Inc. business.
    // Permission to use, copy, modify, and distribute this
    // software is freely granted, provided that this notice
    // is preserved.
    // ====================================================
    //
    // The NaN and infinity branch is left out, since only finite values reach it.
    const erfc = (x) => {
      const tiny = 1e-300;
      const half = 0.5;
      const one = 1;
      const two = 2;
      const erx = 8.45062911510467529297e-1;
      const pp0 = 1.28379167095512558561e-1;
      const pp1 = -3.2504210724700149937e-1;
      const pp2 = -2.84817495755985104766e-2;
      const pp3 = -5.77027029648944159157e-3;
      const pp4 = -2.37630166566501626084e-5;
      const qq1 = 3.97917223959155352819e-1;
      const qq2 = 6.50222499887672944485e-2;
      const qq3 = 5.08130628187576562776e-3;
      const qq4 = 1.32494738004321644526e-4;
      const qq5 = -3.9602282787753681232e-6;
      const pa0 = -2.36211856075265944077e-3;
      const pa1 = 4.14856118683748331666e-1;
      const pa2 = -3.72207876035701323847e-1;
      const pa3 = 3.18346619901161753674e-1;
      const pa4 = -1.10894694282396677476e-1;
      const pa5 = 3.54783043256182359371e-2;
      const pa6 = -2.166375594868790843e-3;
      const qa1 = 1.06420880400844228286e-1;
      const qa2 = 5.40397917702171048937e-1;
      const qa3 = 7.18286544141962662868e-2;
      const qa4 = 1.26171219808761642112e-1;
      const qa5 = 1.36370839120290507362e-2;
      const qa6 = 1.1984499846799107417e-2;
      const ra0 = -9.86494403484714822705e-3;
      const ra1 = -6.93858572707181764372e-1;
      const ra2 = -1.05586262253232909814e1;
      const ra3 = -6.23753324503260060396e1;
      const ra4 = -1.62396669462573470355e2;
      const ra5 = -1.84605092906711035994e2;
      const ra6 = -8.12874355063065934246e1;
      const ra7 = -9.81432934416914548592;
      const sa1 = 1.96512716674392571292e1;
      const sa2 = 1.376577541435190426e2;
      const sa3 = 4.34565877475229228821e2;
      const sa4 = 6.45387271733267880336e2;
      const sa5 = 4.29008140027567833386e2;
      const sa6 = 1.08635005541779435134e2;
      const sa7 = 6.57024977031928170135;
      const sa8 = -6.04244152148580987438e-2;
      const rb0 = -9.86494292470009928597e-3;
      const rb1 = -7.99283237680523006574e-1;
      const rb2 = -1.77579549177547519889e1;
      const rb3 = -1.60636384855821916062e2;
      const rb4 = -6.37566443368389627722e2;
      const rb5 = -1.02509513161107724954e3;
      const rb6 = -4.83519191608651397019e2;
      const sb1 = 3.03380607434824582924e1;
      const sb2 = 3.25792512996573918826e2;
      const sb3 = 1.53672958608443695994e3;
      const sb4 = 3.19985821950859553908e3;
      const sb5 = 2.55305040643316442583e3;
      const sb6 = 4.74528541206955367215e2;
      const sb7 = -2.24409524465858183362e1;

      // Word access: the high word is at index 1 on little-endian platforms.
      const buffer = new ArrayBuffer(8);
      const doubleView = new Float64Array(buffer);
      const wordView = new Int32Array(buffer);

      doubleView[0] = x;
      const hx = wordView[1];
      const ix = hx & 0x7fffffff;

      if (ix < 0x3feb0000) {
        // |x| < 0.84375
        if (ix < 0x3c700000) {
          // |x| < 2**-56
          return one - x;
        }

        const z = x * x;
        let r = pp0 + z * (pp1 + z * (pp2 + z * (pp3 + z * pp4)));
        const s = one + z * (qq1 + z * (qq2 + z * (qq3 + z * (qq4 + z * qq5))));
        const y = r / s;

        if (hx < 0x3fd00000) {
          // x < 1/4
          return one - (x + x * y);
        }

        r = x * y;
        r += x - half;

        return half - r;
      }

      if (ix < 0x3ff40000) {
        // 0.84375 <= |x| < 1.25
        const s = Math.abs(x) - one;
        const P =
          pa0 +
          s * (pa1 + s * (pa2 + s * (pa3 + s * (pa4 + s * (pa5 + s * pa6)))));
        const Q =
          one +
          s * (qa1 + s * (qa2 + s * (qa3 + s * (qa4 + s * (qa5 + s * qa6)))));

        if (hx >= 0) {
          const z = one - erx;
          return z - P / Q;
        }

        const z = erx + P / Q;
        return one + z;
      }

      if (ix < 0x403c0000) {
        // |x| < 28
        x = Math.abs(x);
        const s = one / (x * x);
        let R, S;

        if (ix < 0x4006db6d) {
          // |x| < 1/.35 ~ 2.857143
          R =
            ra0 +
            s *
              (ra1 +
                s *
                  (ra2 +
                    s * (ra3 + s * (ra4 + s * (ra5 + s * (ra6 + s * ra7))))));
          S =
            one +
            s *
              (sa1 +
                s *
                  (sa2 +
                    s *
                      (sa3 +
                        s *
                          (sa4 +
                            s * (sa5 + s * (sa6 + s * (sa7 + s * sa8)))))));
        } else {
          // |x| >= 1/.35 ~ 2.857143
          if (hx < 0 && ix >= 0x40180000) {
            // x < -6
            return two - tiny;
          }

          R =
            rb0 +
            s * (rb1 + s * (rb2 + s * (rb3 + s * (rb4 + s * (rb5 + s * rb6)))));
          S =
            one +
            s *
              (sb1 +
                s *
                  (sb2 +
                    s * (sb3 + s * (sb4 + s * (sb5 + s * (sb6 + s * sb7))))));
        }

        // SET_LOW_WORD(z, 0)
        doubleView[0] = x;
        wordView[0] = 0;
        const z = doubleView[0];

        const r =
          Math.exp(-z * z - 0.5625) * Math.exp((z - x) * (z + x) + R / S);

        return hx > 0 ? r / x : two - r / x;
      }

      return hx > 0 ? tiny * tiny : two - tiny;
    };

    const result = Number.isFinite(value) ? erfc(value) : NaN;

    if (!Number.isFinite(result)) {
      Interpreter.raiseBifError("badarith", "math", "erfc", [number]);
    }

    return Type.float(result);
  },
  // End erfc/1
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
