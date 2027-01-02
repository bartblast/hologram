import globals from "globals";
import path from "node:path";
import {fileURLToPath} from "node:url";
import js from "@eslint/js";
import {FlatCompat} from "@eslint/eslintrc";
import noTermFieldAccess from "./eslint/no_term_field_access.mjs";

const __filename = fileURLToPath(import.meta.url);

const __dirname = path.dirname(__filename);

const compat = new FlatCompat({
  baseDirectory: __dirname,
  recommendedConfig: js.configs.recommended,
  allConfig: js.configs.all,
});

export default [
  {
    // Vendored third-party code is kept byte-identical to upstream, so it is neither ours to
    // restyle nor ours to lint. It also carries eslint-disable directives for plugins this config
    // does not load, which are themselves reported as errors.
    ignores: ["**/js/vendor/**"],
  },
  ...compat.extends("eslint:recommended"),
  {
    linterOptions: {reportUnusedDisableDirectives: "error"},
    languageOptions: {
      ecmaVersion: "latest",
      globals: {
        ...globals.browser,
        ...globals.mocha,
        ...globals.node,
        Elixir_Code: "readonly",
        Elixir_Enum: "readonly",
        Elixir_Exception: "readonly",
        Elixir_Hologram_Router_Helpers: "readonly",
        Elixir_IO: "readonly",
        Elixir_Inspect: "readonly",
        Elixir_Kernel: "readonly",
        Elixir_Macro: "readonly",
        Elixir_Map: "readonly",
        Elixir_Module_ParallelChecker: "readonly",
        Elixir_String: "readonly",
        Elixir_String_Chars: "readonly",
        Elixir_String_Tokenizer: "readonly",
        Elixir_Task: "readonly",
        Erlang: "readonly",
        Erlang_Atomics: "readonly",
        Erlang_Binary: "readonly",
        Erlang_Code: "readonly",
        Erlang_Elixir_Erl_Pass: "readonly",
        Erlang_Erl_Stdlib_Errors: "readonly",
        Erlang_Error_Handler: "readonly",
        Erlang_Erts_Internal: "readonly",
        Erlang_File: "readonly",
        Erlang_Global: "readonly",
        Erlang_Lists: "readonly",
        Erlang_Maps: "readonly",
        Erlang_Math: "readonly",
        Erlang_Os: "readonly",
        Erlang_Persistent_Term: "readonly",
        Erlang_Rand: "readonly",
        Erlang_Re: "readonly",
        Erlang_Unicode: "readonly",
      },
      sourceType: "module",
    },
    plugins: {
      hologram: {rules: {"no-term-field-access": noTermFieldAccess}},
    },
    rules: {
      "no-unused-vars": [
        "error",
        {
          argsIgnorePattern: "^_",
          varsIgnorePattern: "^_",
        },
      ],
    },
  },
  {
    // Term fields are read only through the Type and Bitstring accessors, so that term storage can
    // change in one place. The files on the skip list below still access term fields directly:
    // each conversion PR removes its files from the list in the same commit that converts them.
    // Mark a read of something that isn't a term with
    // "// eslint-disable-next-line hologram/no-term-field-access -- not a term", or, in a file whose
    // every hit is not a term, with one file-level
    // "/* eslint-disable hologram/no-term-field-access -- <what the objects are> */" at the top.
    files: [
      "assets/js/**/*.mjs",
      "benchmarks/javascript/**/*.mjs",
      "scripts/**/*.mjs",
      "test/javascript/**/*.mjs",
    ],
    ignores: [
      // The modules that own the term fields, and their storage tests
      "assets/js/bitstring.mjs",
      "assets/js/type.mjs",
      "test/javascript/bitstring_test.mjs",
      "test/javascript/type_test.mjs",
      // Measures the storage itself, so it reads a term's fields as they are
      "assets/js/memory_size.mjs",
    ],
    rules: {"hologram/no-term-field-access": "error"},
  },
  {
    files: ["**/.eslintrc.{js,cjs}"],
    languageOptions: {
      ecmaVersion: 5,
      globals: {
        ...globals.node,
      },
      sourceType: "commonjs",
    },
  },
];
