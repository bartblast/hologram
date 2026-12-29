"use strict";

// The names \p{...} takes in the tests, a part of the ones the server hands over.
export const PROPERTY_NAMES = {
  names:
    "C Cc Cf Cn Co Cs L LC/L& Ll Lm Lo Lt Lu M Mc Me Mn N Nd Nl No P Pc Pd Pe Pf Pi Po Ps S Sc Sk Sm So Z Zl Zp Zs " +
    "Any Xan Xps Xsp Xuc Xwd bidiAL bidiL AHex/ASCII_Hex_Digit Alpha/Alphabetic Bidi_C/Bidi_Control " +
    "Bidi_M/Bidi_Mirrored space/White_Space/WSpace",
  prefixes: {
    bc: "bidi",
    bidiclass: "bidi",
    sc: "sc=",
    script: "sc=",
    scriptextensions: "scx=",
    scx: "scx=",
  },
  scripts:
    "Beng/Bengali Deva/Devanagari Grek/Greek Latn/Latin Zinh/Inherited/Qaai Zyyy/Common",
};
