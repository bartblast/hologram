"use strict";

import Erlang from "./erlang.mjs";
import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Io = {
  // The CSS of a style _apply_ansi_codes/2 gives, for a "%c" of the browser's console. It uses only
  // properties that the consoles let through, which leaves out opacity.
  // Start _ansi_style_to_css/1
  "_ansi_style_to_css/1": (style) => {
    let {background = null, foreground = null} = style;
    const declarations = [];

    if (style.isReversed) {
      // The system colors stand for the console's own ones.
      [background, foreground] = [
        foreground ?? "CanvasText",
        background ?? "Canvas",
      ];
    }

    if (style.isConcealed) {
      foreground = "transparent";
    } else if (style.isFaint) {
      // A browser without color-mix() skips its declaration and shows the color as it is.
      if (foreground !== null) {
        declarations.push(`color: ${foreground}`);
      }

      foreground = `color-mix(in srgb, ${foreground ?? "currentcolor"} 60%, transparent)`;
    }

    if (foreground !== null) {
      declarations.push(`color: ${foreground}`);
    }

    if (background !== null) {
      declarations.push(`background-color: ${background}`);
    }

    if (style.isBold) {
      declarations.push("font-weight: bold");
    }

    if (style.isItalic) {
      declarations.push("font-style: italic");
    }

    const lines = [
      style.underline && "underline",
      style.isOverlined && "overline",
      style.isStruck && "line-through",
    ].filter(Boolean);

    // Not the text-decoration shorthand, since older Safari versions take only the lines in it.
    if (lines.length > 0) {
      declarations.push(`text-decoration-line: ${lines.join(" ")}`);
    }

    if (style.underline === "double") {
      declarations.push("text-decoration-style: double");
    }

    return declarations.join("; ");
  },
  // End _ansi_style_to_css/1
  // Deps: []

  // The style after the codes of a "select graphic rendition" sequence, given as the text between
  // "ESC [" and "m". A style is a JS object that holds only what differs from plain text. Its colors
  // are CSS colors, and its underline is "single" or "double". Unknown codes change nothing, and
  // neither do the ones for blinking (5, 6, 25), since a console style can't do it.
  // Start _apply_ansi_codes/2
  "_apply_ansi_codes/2": (style, codesText) => {
    // The colors 0-15. Red to cyan (1-6) are in tones that can be read on a light and on a dark
    // console.
    const BASIC_COLORS = [
      "#000000",
      "#cd3131",
      "#0a9a5c",
      "#a87b00",
      "#2472c8",
      "#bc3fbc",
      "#1191b0",
      "#aaaaaa",
      "#666666",
      "#f14c4c",
      "#1fb87a",
      "#c9a000",
      "#3b8eea",
      "#d670d6",
      "#1fa8cc",
      "#ffffff",
    ];

    // What a code sets, with null for what it ends.
    const CHANGES = {
      1: {isBold: true},
      2: {isFaint: true},
      3: {isItalic: true},
      4: {underline: "single"},
      7: {isReversed: true},
      8: {isConcealed: true},
      9: {isStruck: true},
      21: {underline: "double"},
      22: {isBold: null, isFaint: null},
      23: {isItalic: null},
      24: {underline: null},
      27: {isReversed: null},
      28: {isConcealed: null},
      29: {isStruck: null},
      39: {foreground: null},
      49: {background: null},
      53: {isOverlined: true},
      55: {isOverlined: null},
    };

    const isByte = (code) => code >= 0 && code <= 255;
    const rgb = (components) => `rgb(${components.join(", ")})`;

    // The 256 color palette: the 16 basic colors, a cube with 6 levels of red, green and blue, and
    // 24 grays.
    const indexedColor = (index) => {
      if (index < 16) {
        return BASIC_COLORS[index];
      }

      if (index >= 232) {
        const level = 8 + (index - 232) * 10;
        return rgb([level, level, level]);
      }

      const cubeIndex = index - 16;

      const levels = [
        Math.floor(cubeIndex / 36),
        Math.floor(cubeIndex / 6) % 6,
        cubeIndex % 6,
      ];

      return rgb(levels.map((level) => (level === 0 ? 0 : 55 + level * 40)));
    };

    // The color of the codes after a 38 or 48, "5;index" or "2;red;green;blue", which start at the
    // given index. Null when they don't make a color.
    const extendedColor = (codes, index) => {
      if (codes[index] === 5) {
        const color = codes[index + 1];
        return isByte(color) ? indexedColor(color) : null;
      }

      const components = codes.slice(index + 1, index + 4);

      return codes[index] === 2 &&
        components.length === 3 &&
        components.every(isByte)
        ? rgb(components)
        : null;
    };

    const basicColorChange = (code) => {
      const color = code % 10;

      if (color <= 7) {
        switch (code - color) {
          case 30:
            return {foreground: BASIC_COLORS[color]};

          case 40:
            return {background: BASIC_COLORS[color]};

          case 90:
            return {foreground: BASIC_COLORS[color + 8]};

          case 100:
            return {background: BASIC_COLORS[color + 8]};
        }
      }

      return {};
    };

    // A missing code means 0, and that's what Number() gives for an empty text.
    const codes = codesText.split(";").map(Number);
    let newStyle = {...style};

    for (let i = 0; i < codes.length; ++i) {
      const code = codes[i];

      if (code === 0) {
        newStyle = {};
      } else if (code === 38 || code === 48) {
        const color = extendedColor(codes, i + 1);

        if (color !== null) {
          newStyle[code === 38 ? "foreground" : "background"] = color;
        }

        // Skips the color's codes: the kind of color, and the index or the three components.
        i += codes[i + 1] === 2 ? 4 : 2;
      } else {
        Object.assign(newStyle, CHANGES[code] ?? basicColorChange(code));
      }
    }

    return Object.fromEntries(
      Object.entries(newStyle).filter(([_key, setting]) => setting !== null),
    );
  },
  // End _apply_ansi_codes/2
  // Deps: []

  // The text IO.ANSI.format_fragment/2 gives with escape codes turned on, as a binary: the escape
  // sequence of each atom in the ANSI data, and the rest as it is.
  //
  // The colors of inspect use it instead of the compiled function, which calls the app's String.Chars,
  // Enumerable and Collectable implementations. One of them can await a task, and inspect can't wait.
  // It ships only in bundles with code that can pass syntax_colors (see Hologram.Compiler.FixedOptions).
  // Start _format_ansi_fragment/1
  "_format_ansi_fragment/1": (ansidata) => {
    const colors = [
      "black",
      "red",
      "green",
      "yellow",
      "blue",
      "magenta",
      "cyan",
      "white",
    ];

    const sequences = new Map([
      ["blink_off", "25m"],
      ["blink_rapid", "6m"],
      ["blink_slow", "5m"],
      ["bright", "1m"],
      ["clear", "2J"],
      ["clear_line", "2K"],
      ["conceal", "8m"],
      ["crossed_out", "9m"],
      ["default_background", "49m"],
      ["default_color", "39m"],
      ["encircled", "52m"],
      ["faint", "2m"],
      ["font_1", "11m"],
      ["font_2", "12m"],
      ["font_3", "13m"],
      ["font_4", "14m"],
      ["font_5", "15m"],
      ["font_6", "16m"],
      ["font_7", "17m"],
      ["font_8", "18m"],
      ["font_9", "19m"],
      ["framed", "51m"],
      ["home", "H"],
      ["inverse", "7m"],
      ["inverse_off", "27m"],
      ["italic", "3m"],
      ["no_underline", "24m"],
      ["normal", "22m"],
      ["not_crossed_out", "29m"],
      ["not_framed_encircled", "54m"],
      ["not_italic", "23m"],
      ["not_overlined", "55m"],
      ["overlined", "53m"],
      ["primary_font", "10m"],
      ["reset", "0m"],
      ["reveal", "28m"],
      ["reverse", "7m"],
      ["reverse_off", "27m"],
      ["underline", "4m"],
    ]);

    colors.forEach((color, index) => {
      sequences.set(color, `${30 + index}m`);
      sequences.set(`${color}_background`, `${40 + index}m`);
      sequences.set(`light_${color}`, `${90 + index}m`);
      sequences.set(`light_${color}_background`, `${100 + index}m`);
    });

    const pending = [ansidata];

    // Nested the way IO.ANSI nests it, since the error for a term that isn't chardata has it.
    let result = Type.list();

    while (pending.length > 0) {
      const term = pending.pop();

      if (Type.isList(term)) {
        // The tail of an improper list counts as a term.
        if (Type.listLength(term) > 0) {
          pending.push(Type.listTail(term), Type.listHead(term));
        }
      } else if (Type.isAtom(term)) {
        const sequence = sequences.get(Type.atomToString(term));

        if (sequence === undefined) {
          Interpreter.raiseArgumentError(
            `invalid ANSI sequence specification: ${Interpreter.inspect(term)}`,
          );
        }

        result = Type.cons(result, Type.bitstring(`\x1b[${sequence}`));
      } else {
        result = Type.list([result, term]);
      }
    }

    return Erlang["iolist_to_binary/1"](result);
  },
  // End _format_ansi_fragment/1
  // Deps: [:erlang.iolist_to_binary/1]

  // Reads the escape sequence that starts at the given index of the text (a JS string). Gives the
  // index after it, and its codes when it sets the style, else null. An unfinished sequence ends
  // before the first character that can't be in it.
  // Start _read_ansi_sequence/2
  "_read_ansi_sequence/2": (text, start) => {
    const isInRange = (index, first, last) =>
      text[index] >= first && text[index] <= last;

    // The index of the first character, from the given index on, that isn't in the range.
    const skipChars = (index, first, last) => {
      while (isInRange(index, first, last)) {
        ++index;
      }

      return index;
    };

    // The index after the character that ends a sequence, when it's there.
    const skipFinalChar = (index, first) =>
      isInRange(index, first, "~") ? index + 1 : index;

    const introducer = text[start + 1];

    if (introducer === "[") {
      const codesStart = start + 2;
      const codesEnd = skipChars(codesStart, "0", "?");
      const finalIndex = skipChars(codesEnd, " ", "/");

      // Sequences private to a terminal start with one of "<=>?".
      const setsStyle =
        text[finalIndex] === "m" &&
        finalIndex === codesEnd &&
        !isInRange(codesStart, "<", "?");

      return {
        codesText: setsStyle ? text.slice(codesStart, codesEnd) : null,
        end: skipFinalChar(finalIndex, "@"),
      };
    }

    // These carry a text, like a window title or a link, up to a BEL or "ESC \". When it has no end,
    // only the start of the sequence is dropped, not to lose what follows.
    if (["]", "P", "X", "^", "_"].includes(introducer)) {
      const contentEnd = skipChars(start + 2, " ", "\uffff");
      let end = start + 2;

      if (text[contentEnd] === "\x07") {
        end = contentEnd + 1;
      } else if (text.startsWith("\x1b\\", contentEnd)) {
        end = contentEnd + 2;
      }

      return {codesText: null, end};
    }

    return {
      codesText: null,
      end: skipFinalChar(skipChars(start + 1, " ", "/"), "0"),
    };
  },
  // End _read_ansi_sequence/2
  // Deps: []

  // Turns the ANSI codes in a text (a JS string) into styles of the browser's console. Takes the
  // style the text starts in, and gives the arguments of the console call and the style it ends in
  // (see _apply_ansi_codes/2). The arguments are the text alone when it's printed with no styles, else a
  // format string with a "%c" for each change of style, and the CSS of each. Escape sequences that
  // don't set the style are dropped.
  //
  // Only StandardDevices calls it, and only when it's in a bundle. The call graph has an edge to it
  // from each function of IO.ANSI that returns escape codes and from _format_ansi_fragment/1, so it
  // ships only in apps that use them.
  // Start _style_ansi_text/2
  "_style_ansi_text/2": (text, initialStyle) => {
    const parts = [];
    let style = initialStyle;
    let index = 0;

    while (index < text.length) {
      const escapeIndex = text.indexOf("\x1b", index);
      const contentEnd = escapeIndex === -1 ? text.length : escapeIndex;

      if (contentEnd > index) {
        parts.push({
          content: text.slice(index, contentEnd),
          css: Erlang_Io["_ansi_style_to_css/1"](style),
        });
      }

      if (escapeIndex === -1) {
        break;
      }

      const {codesText, end} = Erlang_Io["_read_ansi_sequence/2"](
        text,
        escapeIndex,
      );

      if (codesText !== null) {
        style = Erlang_Io["_apply_ansi_codes/2"](style, codesText);
      }

      index = end;
    }

    // Each part takes an argument of the console call, and a browser throws when a call has too many
    // (from about 65,000 on), so a text with a huge number of parts is printed with no styles.
    if (parts.length > 10_000 || parts.every(({css}) => css === "")) {
      return {args: [parts.map(({content}) => content).join("")], style};
    }

    let format = "";
    const styles = [];

    for (const {content, css} of parts) {
      // Text before the first style needs none.
      if (css !== "" || styles.length > 0) {
        format += "%c";
        styles.push(css);
      }

      format += content.replaceAll("%", "%%");
    }

    return {args: [format, ...styles], style};
  },
  // End _style_ansi_text/2
  // Deps: [:io._ansi_style_to_css/1, :io._apply_ansi_codes/2, :io._read_ansi_sequence/2]

  // A local function of io.erl, which sends the request to the device and waits for the reply. Used
  // only in a build without pausable execution, where code can't wait and no process but the root one
  // lives, so a PID is a device, the caller itself or dead. The devices are native, so they are asked
  // directly. With pausable execution on, OTP's function is compiled instead (see
  // Hologram.Compiler.CompiledErlang.hand_ported_functions/2).
  //
  // The first element of the request pair tells whether to convert a binary reply of a device that
  // doesn't know Unicode. It's never read, since it's true only for a PID of another node, which gives
  // no reply.
  // TODO: in #2305, remove this port once pausable execution is always on.
  // Start execute_request/3
  "execute_request/3": (pid, requestPair, errorTag) => {
    if (Interpreter.isStrictlyEqual(pid, ERTS.INIT_PID)) {
      return Type.tuple([errorTag, Type.atom("calling_self")]);
    }

    if (ERTS.standardDevices.isDevice(pid)) {
      return ERTS.standardDevices.request(pid, Type.tupleGet(requestPair, 1));
    }

    return Type.tuple([errorTag, Type.atom("terminated")]);
  },
  // End execute_request/3
  // Deps: []

  // The BEAM answers :unicode only when started with +pc unicode, which the
  // client has no way to be.
  // Start printable_range/0
  "printable_range/0": () => Type.atom("latin1"),
  // End printable_range/0
  // Deps: []
};

export default Erlang_Io;
