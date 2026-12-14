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
        Elixir_Kernel: "readonly",
        Elixir_Macro: "readonly",
        Elixir_Map: "readonly",
        Elixir_String_Chars: "readonly",
        Erlang: "readonly",
        Erlang_Binary: "readonly",
        Erlang_Code: "readonly",
        Erlang_Elixir_Aliases: "readonly",
        Erlang_Elixir_Locals: "readonly",
        Erlang_Filename: "readonly",
        Erlang_Lists: "readonly",
        Erlang_Maps: "readonly",
        Erlang_Math: "readonly",
        Erlang_Os: "readonly",
        Erlang_Persistent_Term: "readonly",
        Erlang_Rand: "readonly",
        Erlang_Re: "readonly",
        Erlang_Sets: "readonly",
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

      // Skip list
      // #2251 and #2252 renderer
      "assets/js/renderer.mjs",
      // #2253 interpreter
      "assets/js/interpreter.mjs",
      // #2254 runtime
      "assets/js/batches.mjs",
      "assets/js/client.mjs",
      "assets/js/component_registry.mjs",
      "assets/js/connection.mjs",
      "assets/js/data_layer.mjs",
      "assets/js/database_notice.mjs",
      "assets/js/deserializer.mjs",
      "assets/js/dispatch.mjs",
      "assets/js/durability.mjs",
      "assets/js/element_ref_registry.mjs",
      "assets/js/error_overlay.mjs",
      "assets/js/erts.mjs",
      "assets/js/hologram.mjs",
      "assets/js/identifier.mjs",
      "assets/js/identity_broadcast.mjs",
      "assets/js/lazy_queries.mjs",
      "assets/js/literal_set.mjs",
      "assets/js/live_reload.mjs",
      "assets/js/local_database.mjs",
      "assets/js/memory_storage.mjs",
      "assets/js/model.mjs",
      "assets/js/overlay.mjs",
      "assets/js/query_check.mjs",
      "assets/js/query_kernel.mjs",
      "assets/js/reload_notice.mjs",
      "assets/js/sequence.mjs",
      "assets/js/serializer.mjs",
      "assets/js/sse.mjs",
      "assets/js/stacktrace.mjs",
      "assets/js/subscription_receipt_registry.mjs",
      "assets/js/sync_stream.mjs",
      "assets/js/tabs.mjs",
      "assets/js/uncaught_error_overlay.mjs",
      "assets/js/vdom.mjs",
      "assets/js/writes.mjs",
      // #2255 erts, events and errors
      "assets/js/errors/boxed_error.mjs",
      "assets/js/erts/application_env.mjs",
      "assets/js/erts/call_stack.mjs",
      "assets/js/erts/node_table.mjs",
      "assets/js/erts/regex/regex_engine.mjs",
      "assets/js/erts/regex_pattern_registry.mjs",
      "assets/js/events/change_event.mjs",
      "assets/js/events/drag_event.mjs",
      "assets/js/events/input_event.mjs",
      "assets/js/events/keyboard_event.mjs",
      "assets/js/events/select_event.mjs",
      "assets/js/events/submit_event.mjs",
      // #2256 query stage
      "assets/js/elixir/hologram/query/stage.mjs",
      // #2257 data layer
      "assets/js/elixir/hologram/auth.mjs",
      "assets/js/elixir/hologram/db.mjs",
      "assets/js/elixir/hologram/entity.mjs",
      "assets/js/elixir/hologram/job.mjs",
      "assets/js/elixir/hologram/js.mjs",
      // #2258 erlang
      "assets/js/erlang/erlang.mjs",
      // #2259 erlang modules
      "assets/js/erlang/binary.mjs",
      "assets/js/erlang/maps.mjs",
      "assets/js/erlang/math.mjs",
      "assets/js/erlang/re.mjs",
      // #2260 erlang modules
      "assets/js/erlang/application.mjs",
      "assets/js/erlang/elixir_aliases.mjs",
      "assets/js/erlang/elixir_locals.mjs",
      "assets/js/erlang/elixir_utils.mjs",
      "assets/js/erlang/erl_erts_errors.mjs",
      "assets/js/erlang/erl_kernel_errors.mjs",
      "assets/js/erlang/erl_stdlib_errors.mjs",
      "assets/js/erlang/filelib.mjs",
      "assets/js/erlang/filename.mjs",
      "assets/js/erlang/init.mjs",
      "assets/js/erlang/lists.mjs",
      "assets/js/erlang/rand.mjs",
      "assets/js/erlang/sets.mjs",
      "assets/js/erlang/string.mjs",
      "assets/js/erlang/unicode.mjs",
      "assets/js/erlang/unicode_util.mjs",
      "assets/js/erlang/uri_string.mjs",
      // #2261 and #2262 tests
      "test/javascript/client_test.mjs",
      "test/javascript/common/sequence_test.mjs",
      "test/javascript/component_registry_test.mjs",
      "test/javascript/data_layer_test.mjs",
      "test/javascript/deserializer_test.mjs",
      "test/javascript/durability_test.mjs",
      "test/javascript/elixir/hologram/auth_test.mjs",
      "test/javascript/elixir/hologram/db_test.mjs",
      "test/javascript/elixir/hologram/entity_test.mjs",
      "test/javascript/elixir/hologram/job_test.mjs",
      "test/javascript/elixir/hologram/js_test.mjs",
      "test/javascript/elixir/hologram/query/stage_test.mjs",
      "test/javascript/elixir/string/tokenizer_test.mjs",
      "test/javascript/elixir/uri_test.mjs",
      "test/javascript/erlang/binary_test.mjs",
      "test/javascript/erlang/erl_erts_errors_test.mjs",
      "test/javascript/erlang/erl_stdlib_errors_test.mjs",
      "test/javascript/erlang/erlang_test.mjs",
      "test/javascript/erlang/filename_test.mjs",
      "test/javascript/erlang/lists_test.mjs",
      "test/javascript/erlang/maps_test.mjs",
      "test/javascript/erlang/os_test.mjs",
      "test/javascript/erlang/persistent_term_test.mjs",
      "test/javascript/erlang/rand_test.mjs",
      "test/javascript/erlang/re_test.mjs",
      "test/javascript/erlang/unicode_util_test.mjs",
      "test/javascript/errors/boxed_error_test.mjs",
      "test/javascript/erts/application_env_test.mjs",
      "test/javascript/erts/call_stack_test.mjs",
      "test/javascript/erts/node_table_test.mjs",
      "test/javascript/erts/regex/regex_analyzer_test.mjs",
      "test/javascript/erts_test.mjs",
      "test/javascript/events/drag_event_test.mjs",
      "test/javascript/hologram_test.mjs",
      "test/javascript/interpreter_test.mjs",
      "test/javascript/job_actor_test.mjs",
      "test/javascript/js_interop_test.mjs",
      "test/javascript/literal_set_test.mjs",
      "test/javascript/memory_storage_test.mjs",
      "test/javascript/model_test.mjs",
      "test/javascript/old_databases_test.mjs",
      "test/javascript/persistent_map/key_hash_test.mjs",
      "test/javascript/reload_notice_test.mjs",
      "test/javascript/renderer_derived_test.mjs",
      "test/javascript/renderer_test.mjs",
      "test/javascript/sequence_test.mjs",
      "test/javascript/subscription_receipt_registry_test.mjs",
      "test/javascript/support/helpers.mjs",
      "test/javascript/tabs_test.mjs",
      "test/javascript/vdom_test.mjs",
      "test/javascript/writes_test.mjs",
      // #2263 elixir
      "assets/js/elixir/exception.mjs",
      "assets/js/elixir/function_clause_error.mjs",
      "assets/js/elixir/io.mjs",
      "assets/js/elixir/string.mjs",
      "assets/js/elixir/string/tokenizer.mjs",
      "assets/js/elixir/uri.mjs",
      // No issue yet: persistent map
      "assets/js/persistent_map/hash_map.mjs",
      "assets/js/persistent_map/key_hash.mjs",
      "assets/js/persistent_map/key_order.mjs",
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
