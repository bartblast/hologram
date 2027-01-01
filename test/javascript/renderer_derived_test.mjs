"use strict";

import {
  DEEP_NESTING,
  assert,
  assertBoxedError,
  buildCantWaitErrorMsg,
  buildCantWaitHereErrorMsg,
  clauseFunFixture,
  contextFixture,
  deepTermFixture,
  defineFunctionFixture,
  defineRuntimeGlobals,
  nativeRecordFixture,
  setDataLayer,
  sinon,
} from "./support/helpers.mjs";

import ActionRunner from "../../assets/js/action_runner.mjs";
import Bitstring from "../../assets/js/bitstring.mjs";
import ComponentRegistry from "../../assets/js/component_registry.mjs";
import DataLayer from "../../assets/js/data_layer.mjs";
import ERTS from "../../assets/js/erts.mjs";
import * as Elixir_Hologram from "../../assets/js/elixir/hologram.mjs";
import * as Elixir_Task from "../../assets/js/elixir/task.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import LocalDatabase from "../../assets/js/local_database.mjs";
import * as ManuallyPortedElixirHologramQueryStage from "../../assets/js/elixir/hologram/query/stage.mjs";
import Model from "../../assets/js/model.mjs";
import PageRender from "../../assets/js/page_render.mjs";
import QuerySpelling from "../../assets/js/query_spelling.mjs";
import Renderer from "../../assets/js/renderer.mjs";
import Scheduler from "../../assets/js/erts/scheduler.mjs";
import SyncStream from "../../assets/js/sync_stream.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

// The containers a value is searched in for a query or a placeholder, and "mix", which goes through
// them in turn. A fun isn't searched, so it isn't one of them.
const DEEP_SHAPES = [
  "improperList",
  "list",
  "mapKey",
  "mapValue",
  "nativeRecord",
  "tuple",
  "mix",
];

// The leaf nested 50,000 levels deep in containers of the given shape, one of DEEP_SHAPES.
function deepValue(shape, leaf) {
  if (shape !== "mix") {
    return deepTermFixture(shape, {leaf});
  }

  let value = leaf;

  for (let i = 0; i < DEEP_NESTING; ++i) {
    value = deepTermFixture(DEEP_SHAPES[i % (DEEP_SHAPES.length - 1)], {
      depth: 1,
      leaf: value,
    });
  }

  return value;
}

// Mirrors test/elixir/hologram/template/renderer_derived_test.exs and the compute cases of
// test/elixir/hologram/component/derived_test.exs. What differs is where a query's rows come from:
// the client answers from its own database.
describe("Renderer derived fields", () => {
  let originalSync;

  const ROW = "Hologram.Test.Fixtures.Entity.Module2";
  const CID = Type.bitstring("my_component");

  const context = Type.map();
  const defaultTarget = Type.bitstring("my_default_target");
  const parentTagName = "div";
  const slots = Type.keywordList();

  const count = ManuallyPortedElixirHologramQueryStage["count/1"];
  const filter = ManuallyPortedElixirHologramQueryStage["filter/2"];
  const include = ManuallyPortedElixirHologramQueryStage["include/2"];
  const one = ManuallyPortedElixirHologramQueryStage["one/1"];
  const sort = ManuallyPortedElixirHologramQueryStage["sort/2"];

  // The key the page carries the count of the given query under, the server's spelling of it.
  const carriedKey = (module, name, query) =>
    `${module}/${name}/${QuerySpelling.spell(ManuallyPortedElixirHologramQueryStage["normalize/1"](query))}`;

  // What the template was rendered with, and what each module's template was rendered with.
  let renderedVars = null;
  let renderedVarsByModule = {};

  // What init was handed.
  let initStruct = null;

  // How many times a counting field's function ran.
  let computations = 0;

  // A function as transpiled app code, boxed the way a capture in __derived__/0 is.
  const fun = (arity, body) =>
    clauseFunFixture(
      arity,
      [
        {
          params: (_context) =>
            Array.from({length: arity}, (_item, index) =>
              Type.variablePattern(`$${index + 1}`),
            ),
          guards: [],
          body: (bodyContext) =>
            body(
              ...Array.from(
                {length: arity},
                (_item, index) => bodyContext.vars[`$${index + 1}`],
              ),
            ),
        },
      ],
      contextFixture(),
    );

  const derivedEntry = (name, type, args, body, readsState = false) =>
    Type.map([
      [Type.atom("args"), Type.list(args.map((arg) => Type.atom(arg)))],
      [Type.atom("function"), fun(args.length, body)],
      [Type.atom("name"), Type.atom(name)],
      [Type.atom("reads_state"), Type.boolean(readsState)],
      [Type.atom("type"), type],
    ]);

  const declaration = (name, opts = []) =>
    Type.tuple([Type.atom(name), Type.atom("any"), Type.keywordList(opts)]);

  const defineFunction = (moduleName, name, arity, body) =>
    defineFunctionFixture(moduleName, name, arity, "public", [
      {
        params: (_context) =>
          Array.from({length: arity}, (_item, index) =>
            Type.variablePattern(`$${index + 1}`),
          ),
        guards: [],
        body: (bodyContext) =>
          body(
            ...Array.from(
              {length: arity},
              (_item, index) => bodyContext.vars[`$${index + 1}`],
            ),
          ),
      },
    ]);

  const defineComponent = (
    moduleName,
    {derived = [], init = null, props = [], state = [], template = null},
  ) => {
    defineFunction(moduleName, "__derived__", 0, () => Type.list(derived));
    defineFunction(moduleName, "__props__", 0, () => Type.list(props));
    defineFunction(moduleName, "__state__", 0, () => Type.list(state));

    defineFunction(moduleName, "init", 2, (initProps, component) => {
      initStruct = component;

      return init ? init(initProps, component) : component;
    });

    defineFunctionFixture(moduleName, "template", 0, "public", [
      {
        params: (_context) => [],
        guards: [],
        body: (moduleContext) =>
          clauseFunFixture(
            1,
            [
              {
                params: (_context) => [Type.variablePattern("vars")],
                guards: [],
                body: (bodyContext) => {
                  renderedVars = bodyContext.vars.vars;
                  renderedVarsByModule[moduleName] = bodyContext.vars.vars;

                  if (template) {
                    return template(bodyContext.vars.vars);
                  }

                  return Type.list([
                    Type.tuple([Type.atom("text"), Type.bitstring("rendered")]),
                  ]);
                },
              },
            ],
            moduleContext,
          ),
      },
    ]);
  };

  const propDom = (name, value) =>
    Type.tuple([
      Type.bitstring(name),
      Type.keywordList([[Type.atom("expression"), Type.tuple([value])]]),
    ]);

  const componentNode = (moduleName, propsDom = []) =>
    Type.tuple([
      Type.atom("component"),
      Type.alias(moduleName),
      Type.list(propsDom),
      Type.list(),
    ]);

  const statefulNode = (moduleName, propsDom = []) =>
    componentNode(moduleName, [propDom("cid", CID), ...propsDom]);

  const render = (node) =>
    Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

  const fieldOf = (term, name) => Erlang_Maps["get/2"](Type.atom(name), term);

  const renderedVar = (name) => fieldOf(renderedVars, name);

  const registeredDerived = () =>
    fieldOf(ComponentRegistry.getComponentStruct(CID), "derived");

  const putState = (component, key, value) =>
    Erlang_Maps["put/3"](
      Type.atom("state"),
      Erlang_Maps["put/3"](Type.atom(key), value, fieldOf(component, "state")),
      component,
    );

  const upcase = (term) => Type.bitstring(Bitstring.toText(term).toUpperCase());

  const concat = (left, right) =>
    Type.bitstring(Bitstring.toText(left) + Bitstring.toText(right));

  const rowNamed = (id, a, c) => ({
    a,
    b: null,
    c,
    c$sort: c,
    created_at: null,
    id,
    updated_at: null,
  });

  const ripeRows = () =>
    filter(
      Type.alias(ROW),
      Type.list([Type.tuple([Type.atom("a"), Type.boolean(true)])]),
    );

  const defineRipe = (moduleName) =>
    defineComponent(moduleName, {
      derived: [
        derivedEntry("ripe", Type.list([Type.alias(ROW)]), [], ripeRows),
      ],
    });

  const names = (rows) =>
    Array.from(Type.listItems(rows), (row) =>
      Bitstring.toText(fieldOf(row, "c")),
    );

  beforeEach(() => {
    originalSync = globalThis.Hologram.sync;

    renderedVars = null;
    renderedVarsByModule = {};
    initStruct = null;
    computations = 0;
    setDataLayer();

    globalThis.Hologram.sync = {
      model: {
        [ROW]: {
          attributes: {
            a: "boolean",
            b: "integer",
            c: "string",
            created_at: "datetime",
            id: "id",
            updated_at: "datetime",
          },
          relationships: {},
          serverOnly: [],
        },
      },
    };

    ComponentRegistry.clear();
    Model.reset();
    LocalDatabase.reset();
    SyncStream.rowsChangedSinceRender = false;

    LocalDatabase.putRow(ROW, rowNamed("r1", true, "banana"));
    LocalDatabase.putRow(ROW, rowNamed("r2", false, "apple"));
    LocalDatabase.putRow(ROW, rowNamed("r3", true, "cherry"));
  });

  afterEach(() => {
    ComponentRegistry.clear();
    Hologram.dataLayer = null;
    SyncStream.rowsChangedSinceRender = false;
    sinon.restore();

    globalThis.Hologram.sync = originalSync;
  });

  const rowStruct = (id) =>
    Type.struct(ROW, [[Type.atom("id"), Type.bitstring(id)]]);

  const computedValue = (moduleName, type, value) => {
    defineComponent(moduleName, {
      derived: [derivedEntry("value", type, [], () => value)],
    });

    render(componentNode(moduleName));

    return renderedVar("value");
  };

  describe("stateless component", () => {
    it("computes the fields from its props", () => {
      defineComponent("MyApp.Stateless", {
        derived: [
          derivedEntry("upper", Type.atom("string"), ["name"], upcase),
          derivedEntry("banner", Type.atom("string"), ["upper"], (upper) =>
            concat(concat(Type.bitstring("["), upper), Type.bitstring("]")),
          ),
        ],
        props: [declaration("name")],
      });

      render(
        componentNode("MyApp.Stateless", [
          propDom("name", Type.bitstring("ada")),
        ]),
      );

      assert.deepStrictEqual(renderedVar("banner"), Type.bitstring("[ADA]"));
    });

    it("computes a field from a prop the context set", () => {
      const contextKey = Type.tuple([
        Type.alias("MyApp.Themed"),
        Type.atom("theme"),
      ]);

      defineComponent("MyApp.Themed", {
        derived: [
          derivedEntry("label", Type.atom("string"), ["theme"], upcase),
        ],
        props: [
          declaration("theme", [[Type.atom("from_context"), contextKey]]),
        ],
      });

      Renderer.renderDom(
        componentNode("MyApp.Themed"),
        Type.map([[contextKey, Type.bitstring("dark")]]),
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(renderedVar("label"), Type.bitstring("DARK"));
    });

    it("raises on a field reading state", () => {
      defineComponent("MyApp.StatelessReadingState", {
        derived: [
          derivedEntry(
            "shout",
            Type.atom("string"),
            ["suffix"],
            (suffix) => suffix,
            true,
          ),
        ],
        state: [
          declaration("suffix", [[Type.atom("default"), Type.bitstring("!")]]),
        ],
      });

      assertBoxedError(
        () => render(componentNode("MyApp.StatelessReadingState")),
        "Hologram.StateError",
        "derived field :shout in MyApp.StatelessReadingState reads state :suffix, which a component rendered without a cid doesn't have - give it a cid",
      );
    });
  });

  describe("stateful component", () => {
    it("hands init the fields reading only props", () => {
      defineComponent("MyApp.Greeting", {
        derived: [
          derivedEntry(
            "greeting",
            Type.atom("string"),
            ["first_name"],
            (firstName) => concat(Type.bitstring("Hi "), firstName),
          ),
        ],
        props: [declaration("first_name")],
      });

      render(
        statefulNode("MyApp.Greeting", [
          propDom("first_name", Type.bitstring("Ada")),
        ]),
      );

      assert.deepStrictEqual(
        fieldOf(initStruct, "derived"),
        Type.map([[Type.atom("greeting"), Type.bitstring("Hi Ada")]]),
      );
    });

    it("hands init a placeholder for a field reading state", () => {
      defineComponent("MyApp.Placeholder", {
        derived: [
          derivedEntry(
            "double",
            Type.atom("integer"),
            ["step"],
            (step) => Type.integer(Type.integerToBigInt(step) * 2n),
            true,
          ),
        ],
        state: [declaration("step", [[Type.atom("default"), Type.integer(1)]])],
      });

      render(statefulNode("MyApp.Placeholder"));

      assert.deepStrictEqual(
        fieldOf(initStruct, "derived"),
        Type.map([
          [
            Type.atom("double"),
            Type.struct("Hologram.Component.NotComputed", [
              [Type.atom("field"), Type.atom("double")],
            ]),
          ],
        ]),
      );
    });

    it("computes a field reading state from the state init returned", () => {
      defineComponent("MyApp.Shout", {
        derived: [
          derivedEntry(
            "shout",
            Type.atom("string"),
            ["suffix"],
            (suffix) => concat(Type.bitstring("Hi"), suffix),
            true,
          ),
        ],
        init: (_props, component) =>
          putState(component, "suffix", Type.bitstring("!")),
        state: [
          declaration("suffix", [[Type.atom("default"), Type.bitstring("?")]]),
        ],
      });

      render(statefulNode("MyApp.Shout"));

      assert.deepStrictEqual(renderedVar("shout"), Type.bitstring("Hi!"));
    });

    it("computes a field reading state once on the first render", () => {
      defineComponent("MyApp.Counted", {
        derived: [
          derivedEntry(
            "double",
            Type.atom("integer"),
            ["step"],
            (step) => {
              computations += 1;

              return Type.integer(Type.integerToBigInt(step) * 2n);
            },
            true,
          ),
        ],
        state: [declaration("step", [[Type.atom("default"), Type.integer(1)]])],
      });

      render(statefulNode("MyApp.Counted"));

      assert.equal(computations, 1);
    });

    it("holds the derived fields in the struct", () => {
      defineComponent("MyApp.Held", {
        derived: [
          derivedEntry(
            "double",
            Type.atom("integer"),
            ["step"],
            (step) => Type.integer(Type.integerToBigInt(step) * 2n),
            true,
          ),
        ],
        state: [declaration("step", [[Type.atom("default"), Type.integer(3)]])],
      });

      render(statefulNode("MyApp.Held"));

      assert.deepStrictEqual(
        registeredDerived(),
        Type.map([[Type.atom("double"), Type.integer(6)]]),
      );
    });

    it("computes the fields again on a later render, from the state then", () => {
      defineComponent("MyApp.Rerendered", {
        derived: [
          derivedEntry(
            "double",
            Type.atom("integer"),
            ["step"],
            (step) => Type.integer(Type.integerToBigInt(step) * 2n),
            true,
          ),
        ],
        state: [declaration("step", [[Type.atom("default"), Type.integer(1)]])],
      });

      render(statefulNode("MyApp.Rerendered"));

      ComponentRegistry.putComponentStruct(
        CID,
        putState(
          ComponentRegistry.getComponentStruct(CID),
          "step",
          Type.integer(5),
        ),
      );

      render(statefulNode("MyApp.Rerendered"));

      assert.deepStrictEqual(renderedVar("double"), Type.integer(10));
    });

    // What tells ActionRunner.execute the render reached it, so that it reads the fields as computed.
    it("marks the fields current on a render, also for a component that declares none", () => {
      defineComponent("MyApp.Plain", {});

      render(statefulNode("MyApp.Plain"));

      ComponentRegistry.putComponentStruct(
        CID,
        ComponentRegistry.getComponentStruct(CID),
      );

      render(statefulNode("MyApp.Plain"));

      assert.isTrue(ComponentRegistry.isDerivedCurrent(CID));
    });

    it("raises when init stores a derived field before it is computed", () => {
      defineComponent("MyApp.Stored", {
        derived: [
          derivedEntry(
            "double",
            Type.atom("integer"),
            ["step"],
            (step) => Type.integer(Type.integerToBigInt(step) * 2n),
            true,
          ),
        ],
        init: (_props, component) =>
          putState(
            component,
            "copy",
            fieldOf(fieldOf(component, "derived"), "double"),
          ),
        state: [
          declaration("copy"),
          declaration("step", [[Type.atom("default"), Type.integer(1)]]),
        ],
      });

      assertBoxedError(
        () => render(statefulNode("MyApp.Stored")),
        "Hologram.StateError",
        "init/2 of MyApp.Stored stored derived field :double in state :copy before it was computed - it reads state, so it's computed after init",
      );
    });

    // A component whose init stores in state what the given function builds from its two fields
    // reading state, given as [key, value] pairs.
    const defineStoring = (moduleName, store) =>
      defineComponent(moduleName, {
        derived: ["double", "triple"].map((name) =>
          derivedEntry(
            name,
            Type.atom("integer"),
            ["step"],
            (step) => step,
            true,
          ),
        ),
        init: (_props, component) => {
          const derived = fieldOf(component, "derived");

          return store(
            fieldOf(derived, "double"),
            fieldOf(derived, "triple"),
          ).reduce((acc, [key, value]) => putState(acc, key, value), component);
        },
        state: [
          declaration("copy"),
          declaration("copy_a"),
          declaration("copy_b"),
          declaration("step", [[Type.atom("default"), Type.integer(1)]]),
        ],
      });

    const storedMessage = (moduleName, field, key) =>
      `init/2 of ${moduleName} stored derived field :${field} in state :${key} before it was computed - it reads state, so it's computed after init`;

    it("raises when init stores a derived field in an improper list's tail before it is computed", () => {
      defineStoring("MyApp.StoredInTail", (double, _triple) => [
        ["copy", Type.improperList([Type.integer(1), double])],
      ]);

      assertBoxedError(
        () => render(statefulNode("MyApp.StoredInTail")),
        "Hologram.StateError",
        storedMessage("MyApp.StoredInTail", "double", "copy"),
      );
    });

    it("raises when init stores a derived field inside a list before it is computed", () => {
      defineStoring("MyApp.StoredInList", (double, _triple) => [
        ["copy", Type.list([Type.integer(1), double])],
      ]);

      assertBoxedError(
        () => render(statefulNode("MyApp.StoredInList")),
        "Hologram.StateError",
        storedMessage("MyApp.StoredInList", "double", "copy"),
      );
    });

    it("raises when init stores a derived field inside a map before it is computed", () => {
      defineStoring("MyApp.StoredInMap", (double, _triple) => [
        ["copy", Type.map([[Type.atom("summary"), double]])],
      ]);

      assertBoxedError(
        () => render(statefulNode("MyApp.StoredInMap")),
        "Hologram.StateError",
        storedMessage("MyApp.StoredInMap", "double", "copy"),
      );
    });

    it("raises when init stores a derived field inside a tuple before it is computed", () => {
      defineStoring("MyApp.StoredInTuple", (double, _triple) => [
        ["copy", Type.tuple([Type.atom("ok"), double])],
      ]);

      assertBoxedError(
        () => render(statefulNode("MyApp.StoredInTuple")),
        "Hologram.StateError",
        storedMessage("MyApp.StoredInTuple", "double", "copy"),
      );
    });

    it("raises when init stores a derived field inside a native record before it is computed", () => {
      defineStoring("MyApp.StoredInRecord", (double, _triple) => [
        ["copy", nativeRecordFixture([Type.integer(1), double])],
      ]);

      assertBoxedError(
        () => render(statefulNode("MyApp.StoredInRecord")),
        "Hologram.StateError",
        storedMessage("MyApp.StoredInRecord", "double", "copy"),
      );
    });

    it("raises when init stores two derived fields inside one entry before they are computed, naming the smallest field", () => {
      defineStoring("MyApp.StoredTwiceInOne", (double, triple) => [
        [
          "copy",
          Type.map([
            [Type.atom("a"), triple],
            [Type.atom("b"), double],
          ]),
        ],
      ]);

      assertBoxedError(
        () => render(statefulNode("MyApp.StoredTwiceInOne")),
        "Hologram.StateError",
        storedMessage("MyApp.StoredTwiceInOne", "double", "copy"),
      );
    });

    it("raises when init stores two derived fields inside entries before they are computed, naming the smallest key", () => {
      defineStoring("MyApp.StoredTwiceNested", (double, triple) => [
        ["copy_b", Type.map([[Type.atom("summary"), double]])],
        ["copy_a", Type.list([triple])],
      ]);

      assertBoxedError(
        () => render(statefulNode("MyApp.StoredTwiceNested")),
        "Hologram.StateError",
        storedMessage("MyApp.StoredTwiceNested", "triple", "copy_a"),
      );
    });

    for (const shape of DEEP_SHAPES) {
      it(`raises when init stores a derived field nested deeper than the JS stack allows, ${shape}`, () => {
        const moduleName = `MyApp.StoredDeep_${shape}`;

        defineStoring(moduleName, (double, _triple) => [
          ["copy", deepValue(shape, double)],
        ]);

        assertBoxedError(
          () => render(statefulNode(moduleName)),
          "Hologram.StateError",
          storedMessage(moduleName, "double", "copy"),
        );
      });
    }
  });

  describe("query", () => {
    it("answers a field's query from the local database", () => {
      defineRipe("MyApp.Ripe");

      render(componentNode("MyApp.Ripe"));

      assert.deepStrictEqual(names(renderedVar("ripe")), ["banana", "cherry"]);
    });

    it("answers a field's query again after a row changes", () => {
      defineRipe("MyApp.RipeLater");

      render(componentNode("MyApp.RipeLater"));

      LocalDatabase.putRow(ROW, rowNamed("r2", true, "apple"));

      render(componentNode("MyApp.RipeLater"));

      assert.deepStrictEqual(names(renderedVar("ripe")), [
        "banana",
        "apple",
        "cherry",
      ]);
    });

    it("answers a count with the count the page carried under the field's name and its query", () => {
      defineComponent("MyApp.CarriedCount", {
        derived: [
          derivedEntry("total", Type.atom("integer"), ["min_b"], (minB) =>
            count(
              filter(
                Type.alias(ROW),
                Type.list([
                  Type.tuple([
                    Type.atom("b"),
                    Type.tuple([Type.atom(">"), minB]),
                  ]),
                ]),
              ),
            ),
          ),
        ],
        props: [declaration("min_b")],
      });

      // The key the server carries the same count under (see "carries a count under the field's
      // name and the query its function built" in
      // test/elixir/hologram/template/renderer_derived_test.exs), for this module.
      LocalDatabase.syncCounts = {
        'MyApp.CarriedCount/total/{"cardinality":"count","entity":"Hologram.Test.Fixtures.Entity.Module2","filter":[["b",">",5]],"include":{},"skip":null,"sort":[],"take":null}': 42,
      };

      render(
        componentNode("MyApp.CarriedCount", [
          propDom("min_b", Type.integer(5)),
        ]),
      );

      assert.deepStrictEqual(renderedVar("total"), Type.integer(42));
    });

    it("answers an entity type as a query of every row", () => {
      defineComponent("MyApp.EveryRow", {
        derived: [
          derivedEntry("rows", Type.list([Type.alias(ROW)]), [], () =>
            Type.alias(ROW),
          ),
        ],
      });

      render(componentNode("MyApp.EveryRow"));

      assert.deepStrictEqual(names(renderedVar("rows")), [
        "banana",
        "apple",
        "cherry",
      ]);
    });

    it("answers a query of one row for a field declared as one row", () => {
      defineComponent("MyApp.FirstRow", {
        derived: [
          derivedEntry("first", Type.alias(ROW), [], () =>
            one(Type.alias(ROW)),
          ),
        ],
      });

      render(componentNode("MyApp.FirstRow"));

      assert.deepStrictEqual(
        fieldOf(renderedVar("first"), "__struct__"),
        Type.alias(ROW),
      );

      assert.deepStrictEqual(
        Bitstring.toText(fieldOf(renderedVar("first"), "c")),
        "banana",
      );
    });

    it("answers a stateful component's query again on a later render after a row changes", () => {
      defineRipe("MyApp.RipeStateful");

      render(statefulNode("MyApp.RipeStateful"));

      LocalDatabase.putRow(ROW, rowNamed("r2", true, "apple"));

      render(statefulNode("MyApp.RipeStateful"));

      assert.deepStrictEqual(names(renderedVar("ripe")), [
        "banana",
        "apple",
        "cherry",
      ]);
    });

    it("answers a query handed in as a prop value", () => {
      defineComponent("MyApp.HandedQuery", {
        derived: [
          derivedEntry(
            "ripe",
            Type.list([Type.alias(ROW)]),
            ["query"],
            (query) => query,
          ),
        ],
        props: [declaration("query")],
      });

      render(
        componentNode("MyApp.HandedQuery", [propDom("query", ripeRows())]),
      );

      assert.deepStrictEqual(names(renderedVar("ripe")), ["banana", "cherry"]);
    });

    // As a query the server built reaches the browser in state or context: the struct, boxed.
    it("answers a query the server built, handed in as a prop value", () => {
      const serverBuilt = Type.map([
        [Type.atom("__struct__"), Type.alias("Hologram.Query")],
        [Type.atom("cardinality"), Type.atom("set")],
        [Type.atom("entity"), Type.alias(ROW)],
        [
          Type.atom("filter"),
          Type.list([
            Type.tuple([Type.atom("a"), Type.atom("=="), Type.boolean(true)]),
          ]),
        ],
        [Type.atom("include"), Type.map()],
        [Type.atom("skip"), Type.nil()],
        [
          Type.atom("sort"),
          Type.list([Type.tuple([Type.atom("id"), Type.atom("asc")])]),
        ],
        [Type.atom("source"), Type.nil()],
        [Type.atom("take"), Type.nil()],
        [Type.atom("trust"), Type.boolean(false)],
      ]);

      defineComponent("MyApp.ServerBuiltQuery", {
        derived: [
          derivedEntry(
            "ripe",
            Type.list([Type.alias(ROW)]),
            ["query"],
            (query) => query,
          ),
        ],
        props: [declaration("query")],
      });

      render(
        componentNode("MyApp.ServerBuiltQuery", [
          propDom("query", serverBuilt),
        ]),
      );

      assert.deepStrictEqual(names(renderedVar("ripe")).sort(), [
        "banana",
        "cherry",
      ]);
    });

    it("answers an entity type handed in as a prop value for a field declared to hold its rows", () => {
      defineComponent("MyApp.HandedEntityType", {
        derived: [
          derivedEntry(
            "rows",
            Type.list([Type.alias(ROW)]),
            ["source"],
            (source) => source,
          ),
        ],
        props: [declaration("source")],
      });

      render(
        componentNode("MyApp.HandedEntityType", [
          propDom("source", Type.alias(ROW)),
        ]),
      );

      assert.deepStrictEqual(names(renderedVar("rows")).sort(), [
        "apple",
        "banana",
        "cherry",
      ]);
    });

    it("raises on an entity type returned by a field declared to hold one of its rows", () => {
      defineComponent("MyApp.OneRowEntityType", {
        derived: [
          derivedEntry("row", Type.alias(ROW), [], () => Type.alias(ROW)),
        ],
      });

      assertBoxedError(
        () => render(componentNode("MyApp.OneRowEntityType")),
        "Hologram.MisuseError",
        `derived field :row in MyApp.OneRowEntityType is declared ${ROW}, but its query is a set of ${ROW} rows`,
      );
    });

    it("takes an entity type of another type than the declared rows as a plain value", () => {
      const other = "Hologram.Test.Fixtures.Entity.Module1";

      globalThis.Hologram.sync.model[other] = {
        attributes: {id: "id"},
        relationships: {},
        serverOnly: [],
      };

      Model.reset();

      defineComponent("MyApp.OtherEntityType", {
        derived: [
          derivedEntry("rows", Type.list([Type.alias(other)]), [], () =>
            Type.alias(ROW),
          ),
        ],
      });

      assertBoxedError(
        () => render(componentNode("MyApp.OtherEntityType")),
        "Hologram.MisuseError",
        `derived field :rows in MyApp.OtherEntityType is declared [${other}], but computed ${ROW}`,
      );
    });

    it("takes an entity type as a plain value for a field not declared to hold its rows", () => {
      assert.deepStrictEqual(
        computedValue(
          "MyApp.EntityTypeValue",
          Type.atom("atom"),
          Type.alias(ROW),
        ),
        Type.alias(ROW),
      );
    });

    it("raises on a query reading a type sync doesn't send", () => {
      globalThis.Hologram.sync.syncedTypes = [];

      defineRipe("MyApp.UnsyncedQuery");

      assertBoxedError(
        () => render(componentNode("MyApp.UnsyncedQuery")),
        "Hologram.MisuseError",
        `derived field :ripe in MyApp.UnsyncedQuery reads ${ROW}, which browser code never names, so sync never sends its rows - name the entity type, or the relationship or derived field leading to it, as written in browser code, like include(project) or %Project{}`,
      );
    });

    it("raises on a query filtering on a server-only attribute", () => {
      globalThis.Hologram.sync.model[ROW].serverOnly = ["a"];
      Model.reset();

      defineRipe("MyApp.ServerOnlyQuery");

      assertBoxedError(
        () => render(componentNode("MyApp.ServerOnlyQuery")),
        "Hologram.MisuseError",
        "derived field :ripe in MyApp.ServerOnlyQuery filters or sorts on server_only attributes (Hologram.Test.Fixtures.Entity.Module2 :a) - the client never holds those values, so it could not evaluate the reference locally. Drop the reference, or read the rows in init/3 or a command, through the trusted backend API.",
      );
    });

    it("raises on a query of another shape than the type", () => {
      defineComponent("MyApp.WrongShape", {
        derived: [derivedEntry("total", Type.atom("integer"), [], ripeRows)],
      });

      assertBoxedError(
        () => render(componentNode("MyApp.WrongShape")),
        "Hologram.MisuseError",
        "derived field :total in MyApp.WrongShape is declared :integer, but its query is a set of Hologram.Test.Fixtures.Entity.Module2 rows",
      );
    });

    it("answers a query built from a prop the field reads", () => {
      defineComponent("MyApp.DerivedWanted", {
        derived: [
          derivedEntry(
            "rows",
            Type.list([Type.alias(ROW)]),
            ["wanted"],
            (wanted) =>
              filter(
                Type.alias(ROW),
                Type.list([Type.tuple([Type.atom("a"), wanted])]),
              ),
          ),
        ],
        props: [declaration("wanted")],
      });

      render(
        componentNode("MyApp.DerivedWanted", [
          propDom("wanted", Type.boolean(false)),
        ]),
      );

      assert.deepStrictEqual(names(renderedVar("rows")), ["apple"]);
    });

    it("computes a field over a value the template passes under its name", () => {
      defineRipe("MyApp.DerivedTemplatePassed");

      render(
        componentNode("MyApp.DerivedTemplatePassed", [
          propDom("ripe", Type.atom("from_template")),
        ]),
      );

      assert.deepStrictEqual(names(renderedVar("ripe")), ["banana", "cherry"]);
    });

    // The rows come back in the order the term names, which normalization gives a total one by
    // appending the id tiebreaker - the same order the server's executor returns.
    it("answers the rows in the order the normalized term names", () => {
      defineComponent("MyApp.DerivedSorted", {
        derived: [
          derivedEntry("rows", Type.list([Type.alias(ROW)]), [], () =>
            sort(Type.alias(ROW), Type.atom("c")),
          ),
        ],
      });

      render(componentNode("MyApp.DerivedSorted"));

      assert.deepStrictEqual(names(renderedVar("rows")), [
        "apple",
        "banana",
        "cherry",
      ]);
    });

    it("answers nil for a query of one row matching no row", () => {
      defineComponent("MyApp.DerivedNoRow", {
        derived: [
          derivedEntry("row", Type.alias(ROW), [], () =>
            one(
              filter(
                Type.alias(ROW),
                Type.list([
                  Type.tuple([
                    Type.atom("id"),
                    Type.bitstring("02wLIRxqmq3AUo6vl2OW7D"),
                  ]),
                ]),
              ),
            ),
          ),
        ],
      });

      render(componentNode("MyApp.DerivedNoRow"));

      assert.deepStrictEqual(renderedVar("row"), Type.nil());
    });

    // A count has no rows behind it, so carried rows cannot re-derive one - the number the render
    // answered with is held until this client can count for itself.
    describe("a count the page carried", () => {
      const wantedCount = (wanted) =>
        count(
          filter(
            Type.alias(ROW),
            Type.list([Type.tuple([Type.atom("a"), Type.boolean(wanted)])]),
          ),
        );

      const defineCounting = (moduleName) =>
        defineComponent(moduleName, {
          derived: [
            derivedEntry("total", Type.atom("integer"), ["wanted"], (wanted) =>
              count(
                filter(
                  Type.alias(ROW),
                  Type.list([Type.tuple([Type.atom("a"), wanted])]),
                ),
              ),
            ),
          ],
          props: [declaration("wanted")],
        });

      const renderCounting = (moduleName) =>
        render(
          componentNode(moduleName, [propDom("wanted", Type.boolean(false))]),
        );

      it("counts locally once the whole pot is complete", () => {
        defineCounting("MyApp.DerivedComplete");

        LocalDatabase.syncCounts = {
          [carriedKey("MyApp.DerivedComplete", "total", wantedCount(false))]:
            42,
        };
        LocalDatabase.markAllSynced();

        renderCounting("MyApp.DerivedComplete");

        assert.deepStrictEqual(renderedVar("total"), Type.integer(1));
      });

      // On whichever page the component is: a type's marker is a claim about the rows the client
      // holds.
      it("counts locally once every type the count reads is complete", () => {
        defineCounting("MyApp.DerivedTypesComplete");

        const key = carriedKey(
          "MyApp.DerivedTypesComplete",
          "total",
          wantedCount(false),
        );

        LocalDatabase.syncCounts = {[key]: 42};
        LocalDatabase.syncCountTypes = {[key]: [ROW]};
        LocalDatabase.markTypesSynced([ROW]);

        renderCounting("MyApp.DerivedTypesComplete");

        assert.deepStrictEqual(renderedVar("total"), Type.integer(1));
      });

      it("keeps carrying while a type the count reads is not complete", () => {
        defineCounting("MyApp.DerivedTypesFilling");

        const key = carriedKey(
          "MyApp.DerivedTypesFilling",
          "total",
          wantedCount(false),
        );

        LocalDatabase.syncCounts = {[key]: 42};
        LocalDatabase.syncCountTypes = {[key]: [ROW]};

        renderCounting("MyApp.DerivedTypesFilling");

        assert.deepStrictEqual(renderedVar("total"), Type.integer(42));
      });

      // Two instances of one component answer two counts, and the queries their fields built are
      // what tell them apart.
      it("reads the count of the instance that asked", () => {
        defineCounting("MyApp.DerivedTwoInstances");

        LocalDatabase.syncCounts = {
          [carriedKey(
            "MyApp.DerivedTwoInstances",
            "total",
            wantedCount(false),
          )]: 42,
          [carriedKey("MyApp.DerivedTwoInstances", "total", wantedCount(true))]:
            7,
        };

        renderCounting("MyApp.DerivedTwoInstances");

        assert.deepStrictEqual(renderedVar("total"), Type.integer(42));
      });

      // Nothing carried is not zero carried: a count the page never answered is one this client
      // has to work out for itself, however incomplete its answer.
      it("counts locally when the page carried nothing for it", () => {
        defineCounting("MyApp.DerivedNothingCarried");

        renderCounting("MyApp.DerivedNothingCarried");

        assert.deepStrictEqual(renderedVar("total"), Type.integer(1));
      });

      // The page counted the rows its prop wanted when that was true. A new value is a query the
      // server never counted, so the client counts its own rows rather than show that number.
      it("counts locally once a value the count's query reads changes", () => {
        defineCounting("MyApp.DerivedChangedValue");

        LocalDatabase.syncCounts = {
          [carriedKey("MyApp.DerivedChangedValue", "total", wantedCount(true))]:
            42,
        };

        renderCounting("MyApp.DerivedChangedValue");

        assert.deepStrictEqual(renderedVar("total"), Type.integer(1));
      });

      // Holds the number for the first key a count asks for, whatever that key is, and nothing for
      // any other - so what a test sees doesn't depend on how a key is spelled, only on whether a
      // second render asks for the same one.
      const carriedForFirstKey = () => {
        let firstKey = null;

        return new Proxy(
          {},
          {
            get: (_target, key) => {
              if (typeof key !== "string") {
                return undefined;
              }

              firstKey ??= key;

              return key === firstKey ? 42 : undefined;
            },
          },
        );
      };

      const ROW_ID = "02wLIRxqmq3AUo6vl2OW37";

      const rowProp = (a) =>
        Type.struct(ROW, [
          [Type.atom("__meta__"), Model.emptyMetadata()],
          [Type.atom("a"), Type.boolean(a)],
          [Type.atom("id"), Type.bitstring(ROW_ID)],
        ]);

      const defineRowCounting = (moduleName, buildQuery) =>
        defineComponent(moduleName, {
          derived: [
            derivedEntry("total", Type.atom("integer"), ["row"], buildQuery),
          ],
          props: [declaration("row")],
        });

      const renderWithRow = (moduleName, a) =>
        render(componentNode(moduleName, [propDom("row", rowProp(a))]));

      // The page counted the rows sharing the row prop's a when it was true. Its a changing makes a
      // query the server never counted, so the client counts its own rows rather than show that
      // number (#1574).
      it("counts locally once a field of a row prop the count's query reads changes", () => {
        defineRowCounting("MyApp.DerivedSameA", (row) =>
          count(
            filter(
              Type.alias(ROW),
              Type.list([Type.tuple([Type.atom("a"), fieldOf(row, "a")])]),
            ),
          ),
        );

        LocalDatabase.syncCounts = carriedForFirstKey();

        renderWithRow("MyApp.DerivedSameA", true);

        assert.deepStrictEqual(renderedVar("total"), Type.integer(42));

        renderWithRow("MyApp.DerivedSameA", false);

        assert.deepStrictEqual(renderedVar("total"), Type.integer(1));
      });

      // The query reads only the row prop's id, so its other fields changing leave it the query the
      // server counted.
      it("keeps the carried count when a field of a row prop the count's query doesn't read changes", () => {
        defineRowCounting("MyApp.DerivedOthers", (row) =>
          count(
            filter(
              Type.alias(ROW),
              Type.list([
                Type.tuple([
                  Type.atom("id"),
                  Type.tuple([Type.atom("!="), fieldOf(row, "id")]),
                ]),
              ]),
            ),
          ),
        );

        LocalDatabase.syncCounts = carriedForFirstKey();

        renderWithRow("MyApp.DerivedOthers", true);
        renderWithRow("MyApp.DerivedOthers", false);

        assert.deepStrictEqual(renderedVar("total"), Type.integer(42));
      });

      it("leaves a field holding rows alone", () => {
        defineRipe("MyApp.DerivedNotCounting");

        LocalDatabase.syncCounts = {
          [carriedKey("MyApp.DerivedNotCounting", "ripe", ripeRows())]: 42,
        };

        render(componentNode("MyApp.DerivedNotCounting"));

        assert.deepStrictEqual(names(renderedVar("ripe")), [
          "banana",
          "cherry",
        ]);
      });
    });

    describe("includes", () => {
      const PROJECT = "MyApp.DerivedProject";
      const TASK = "MyApp.DerivedTask";

      beforeEach(() => {
        globalThis.Hologram.sync.model[PROJECT] = {
          attributes: {id: "id", name: "string"},
          relationships: {tasks: {toMany: true, type: TASK}},
          serverOnly: [],
        };

        globalThis.Hologram.sync.model[TASK] = {
          attributes: {done: "boolean", id: "id", title: "string"},
          relationships: {project: {toMany: false, type: PROJECT}},
          serverOnly: [],
        };

        Model.reset();

        LocalDatabase.putRow(TASK, {
          done: false,
          id: "t1",
          project_id: null,
          title: "Buy milk",
          title$sort: "buy milk",
        });

        LocalDatabase.putRow(TASK, {
          done: true,
          id: "t2",
          project_id: null,
          title: "Call Ann",
          title$sort: "call ann",
        });

        LocalDatabase.putRow(TASK, {
          done: false,
          id: "t3",
          project_id: null,
          title: "Draft memo",
          title$sort: "draft memo",
        });
      });

      it("boxes the entities an included relationship embeds", () => {
        LocalDatabase.putRow(PROJECT, {id: "p1", name: "Board"});
        LocalDatabase.replaceFacts(PROJECT, "tasks", "p1", ["t1", "t3"]);

        defineComponent("MyApp.DerivedIncluding", {
          derived: [
            derivedEntry("projects", Type.list([Type.alias(PROJECT)]), [], () =>
              include(Type.alias(PROJECT), Type.atom("tasks")),
            ),
          ],
        });

        render(componentNode("MyApp.DerivedIncluding"));

        const tasks = fieldOf(Type.listHead(renderedVar("projects")), "tasks");

        assert.equal(Type.listLength(tasks), 2);

        assert.deepStrictEqual(
          fieldOf(Type.listHead(tasks), "__struct__"),
          Type.alias(TASK),
        );
      });

      // A relationship the query did not ask about is not one it found empty - which is what the
      // sentinel says, and what a read of it reports.
      it("leaves a relationship the query did not include unasked-for", () => {
        defineComponent("MyApp.DerivedNotIncluding", {
          derived: [
            derivedEntry("tasks", Type.list([Type.alias(TASK)]), [], () =>
              Type.alias(TASK),
            ),
          ],
        });

        render(componentNode("MyApp.DerivedNotIncluding"));

        const project = fieldOf(Type.listHead(renderedVar("tasks")), "project");

        assert.deepStrictEqual(
          fieldOf(project, "__struct__"),
          Type.alias("Hologram.Entity.NotIncluded"),
        );
      });
    });
  });

  // Mirrors "ready?/2" in test/elixir/hologram/component_test.exs, which reads the names put here.
  describe("a field reading a lazy type", () => {
    const UNREADY = "__hologram_unready__";

    const namesIn = (unready) =>
      Type.mapKeys(unready).map(Type.atomToString).toSorted();

    const unreadyNames = (vars) => namesIn(fieldOf(vars, UNREADY));

    const hasUnready = (vars) => Type.mapHas(vars, Type.atom(UNREADY));

    const structUnreadyNames = (componentStruct) =>
      namesIn(fieldOf(fieldOf(componentStruct, "__meta__"), "unready"));

    const defineRipeWithDependent = (moduleName) =>
      defineComponent(moduleName, {
        derived: [
          derivedEntry("ripe", Type.list([Type.alias(ROW)]), [], ripeRows),
          derivedEntry("ripe_count", Type.atom("integer"), ["ripe"], (ripe) =>
            Type.integer(Type.listLength(ripe)),
          ),
          derivedEntry("label", Type.atom("string"), [], () =>
            Type.bitstring("fruit"),
          ),
        ],
      });

    const carryRipe = (rootIds) =>
      LocalDatabase.carryQueries({
        [QuerySpelling.spell(
          ManuallyPortedElixirHologramQueryStage["normalize/1"](ripeRows()),
        )]: rootIds,
      });

    beforeEach(() => {
      globalThis.Hologram.sync.lazyTypes = [ROW];
    });

    it("holds an empty set until the query is ready", () => {
      defineRipe("MyApp.LazyRipe");

      render(statefulNode("MyApp.LazyRipe"));

      assert.deepStrictEqual(renderedVar("ripe"), Type.list());
    });

    describe("with an argument holding a query", () => {
      const defineNarrowed = (moduleName) =>
        defineComponent(moduleName, {
          derived: [
            derivedEntry(
              "shown",
              Type.list([Type.alias(ROW)]),
              ["base"],
              ripeRows,
            ),
          ],
          props: [declaration("base")],
        });

      const assertRefused = (moduleName, base) => {
        defineNarrowed(moduleName);

        assertBoxedError(
          () => render(statefulNode(moduleName, [propDom("base", base)])),
          "Hologram.MisuseError",
          `derived field :shown in ${moduleName} reads a lazy entity type (sync_mode: :lazy), but its argument :base holds a query, and the server can build a lazy query again only from plain values - build it in the child's field from plain values`,
        );
      };

      it("refuses a query the browser built", () => {
        assertRefused("MyApp.LazyArgBuilt", ripeRows());
      });

      it("refuses a query the server built", () => {
        assertRefused(
          "MyApp.LazyArgServer",
          Type.struct("Hologram.Query", [
            [Type.atom("entity"), Type.alias(ROW)],
          ]),
        );
      });

      it("refuses a query inside a list, a tuple, a native record or a map", () => {
        assertRefused("MyApp.LazyArgList", Type.list([ripeRows()]));
        assertRefused("MyApp.LazyArgTuple", Type.tuple([ripeRows()]));

        assertRefused(
          "MyApp.LazyArgRecord",
          nativeRecordFixture([Type.integer(1), ripeRows()]),
        );

        assertRefused(
          "MyApp.LazyArgMap",
          Type.map([[Type.atom("query"), Type.list([ripeRows()])]]),
        );

        assertRefused(
          "MyApp.LazyArgMapKey",
          Type.map([
            [
              Type.struct("Hologram.Query", [
                [Type.atom("entity"), Type.alias(ROW)],
              ]),
              Type.integer(1),
            ],
          ]),
        );
      });

      for (const shape of DEEP_SHAPES) {
        it(`refuses a query nested deeper than the JS stack allows, ${shape}`, () => {
          const query = Type.struct("Hologram.Query", [
            [Type.atom("entity"), Type.alias(ROW)],
          ]);

          assertRefused(`MyApp.LazyArgDeep_${shape}`, deepValue(shape, query));
        });
      }

      // The term after the query holds the same term through 2^24 paths, so searching it first
      // takes far longer than the timeout.
      it("finds a query before a term that holds a shared term in many places", function () {
        this.timeout(1_000);

        let shared = Type.integer(1);

        for (let i = 0; i < 24; ++i) shared = Type.tuple([shared, shared]);

        assertRefused("MyApp.LazyArgFirst", Type.tuple([ripeRows(), shared]));
      });

      it("passes plain values", () => {
        defineNarrowed("MyApp.LazyArgPlain");

        const base = Type.map([
          [Type.atom("ids"), Type.list([Type.integer(1)])],
          [Type.atom("type"), Type.alias(ROW)],
        ]);

        render(statefulNode("MyApp.LazyArgPlain", [propDom("base", base)]));

        assert.deepStrictEqual(renderedVar("shown"), Type.list());
      });

      it("passes a query for a field reading no lazy type", () => {
        globalThis.Hologram.sync.lazyTypes = ["MyApp.Other"];
        defineNarrowed("MyApp.LazyArgEager");

        render(
          statefulNode("MyApp.LazyArgEager", [propDom("base", ripeRows())]),
        );

        assert.deepStrictEqual(names(renderedVar("shown")), [
          "banana",
          "cherry",
        ]);
      });
    });

    it("names the field that isn't ready, and a field computed from it, in the vars", () => {
      defineRipeWithDependent("MyApp.LazyRipeDependent");

      render(statefulNode("MyApp.LazyRipeDependent"));

      assert.deepStrictEqual(unreadyNames(renderedVars), [
        "ripe",
        "ripe_count",
      ]);
    });

    it("names the fields that aren't ready in the struct an action reads", () => {
      defineRipeWithDependent("MyApp.LazyRipeStruct");

      render(statefulNode("MyApp.LazyRipeStruct"));

      assert.deepStrictEqual(
        structUnreadyNames(ComponentRegistry.getComponentStruct(CID)),
        ["ripe", "ripe_count"],
      );
    });

    it("names them under no key the struct doesn't declare", () => {
      defineRipeWithDependent("MyApp.LazyRipeDeclared");

      render(statefulNode("MyApp.LazyRipeDeclared"));

      const keys = [initStruct, ComponentRegistry.getComponentStruct(CID)].map(
        (componentStruct) =>
          Type.mapKeys(componentStruct).map(Type.atomToString).toSorted(),
      );

      const declaredKeys = Type.mapKeys(Type.componentStruct())
        .map(Type.atomToString)
        .toSorted();

      assert.deepStrictEqual(keys, [declaredKeys, declaredKeys]);
    });

    it("names the same in the vars and in the struct", () => {
      defineRipeWithDependent("MyApp.LazyRipeSame");

      render(statefulNode("MyApp.LazyRipeSame"));

      assert.deepStrictEqual(
        fieldOf(renderedVars, UNREADY),
        ComponentRegistry.getUnready(ComponentRegistry.getComponentStruct(CID)),
      );
    });

    it("names the fields that aren't ready in a struct saved by a build that had no metadata struct", () => {
      defineRipeWithDependent("MyApp.LazyRipeSaved");

      const putStructWithoutMeta = () =>
        ComponentRegistry.putComponentStruct(
          CID,
          Type.mapDelete(
            ComponentRegistry.getComponentStruct(CID),
            Type.atom("__meta__"),
          ),
        );

      render(statefulNode("MyApp.LazyRipeSaved"));
      putStructWithoutMeta();

      Renderer.refreshDerived(CID);

      assert.deepStrictEqual(
        structUnreadyNames(ComponentRegistry.getComponentStruct(CID)),
        ["ripe", "ripe_count"],
      );

      putStructWithoutMeta();

      render(statefulNode("MyApp.LazyRipeSaved"));

      assert.deepStrictEqual(
        structUnreadyNames(ComponentRegistry.getComponentStruct(CID)),
        ["ripe", "ripe_count"],
      );
    });

    it("names nothing in the struct of another component", () => {
      defineRipe("MyApp.LazyRipeOne");
      defineComponent("MyApp.LazyRipeOther", {});

      const otherCid = Type.bitstring("other_component");

      render(statefulNode("MyApp.LazyRipeOne"));

      ComponentRegistry.putEntry(
        otherCid,
        Type.map([
          [Type.atom("module"), Type.alias("MyApp.LazyRipeOther")],
          [Type.atom("struct"), Type.componentStruct()],
        ]),
      );

      Renderer.refreshDerived(otherCid);

      assert.deepStrictEqual(
        structUnreadyNames(ComponentRegistry.getComponentStruct(CID)),
        ["ripe"],
      );

      assert.deepStrictEqual(
        structUnreadyNames(ComponentRegistry.getComponentStruct(otherCid)),
        [],
      );
    });

    it("names nothing once the query is ready", () => {
      defineRipeWithDependent("MyApp.LazyRipeReady");

      render(statefulNode("MyApp.LazyRipeReady"));

      carryRipe(["r3", "r1"]);

      render(statefulNode("MyApp.LazyRipeReady"));

      assert.deepStrictEqual(names(renderedVar("ripe")), ["cherry", "banana"]);
      assert.deepStrictEqual(renderedVar("ripe_count"), Type.integer(2));
      assert.isFalse(hasUnready(renderedVars));
      assert.deepStrictEqual(
        structUnreadyNames(ComponentRegistry.getComponentStruct(CID)),
        [],
      );
    });

    it("names the field that isn't ready in a stateless component's vars", () => {
      defineRipe("MyApp.LazyRipeStateless");

      render(componentNode("MyApp.LazyRipeStateless"));

      assert.deepStrictEqual(renderedVar("ripe"), Type.list());
      assert.deepStrictEqual(unreadyNames(renderedVars), ["ripe"]);
    });

    it("names the fields that aren't ready in the struct init gets", () => {
      defineRipeWithDependent("MyApp.LazyRipeInit");

      render(statefulNode("MyApp.LazyRipeInit"));

      assert.deepStrictEqual(structUnreadyNames(initStruct), [
        "ripe",
        "ripe_count",
      ]);
    });

    const defineSearch = (moduleName) =>
      defineComponent(moduleName, {
        derived: [
          derivedEntry(
            "found",
            Type.list([Type.alias(ROW)]),
            ["mode"],
            (mode) =>
              Type.atomToString(mode) === "none"
                ? Type.list()
                : searchFor(mode),
          ),
        ],
        props: [declaration("mode")],
      });

    const searchFor = (mode) =>
      Type.atomToString(mode) === "ripe" ? ripeRows() : Type.alias(ROW);

    const renderSearch = (moduleName, mode) =>
      render(statefulNode(moduleName, [propDom("mode", Type.atom(mode))]));

    it("holds the last ready answer while a later query isn't ready", () => {
      defineSearch("MyApp.LazySearch");
      carryRipe(["r1"]);

      renderSearch("MyApp.LazySearch", "ripe");
      renderSearch("MyApp.LazySearch", "all");

      assert.deepStrictEqual(names(renderedVar("found")), ["banana"]);
      assert.deepStrictEqual(unreadyNames(renderedVars), ["found"]);
    });

    it("holds no answer from before a plain value", () => {
      defineSearch("MyApp.LazySearchCleared");
      carryRipe(["r1"]);

      renderSearch("MyApp.LazySearchCleared", "ripe");

      assert.deepStrictEqual(names(renderedVar("found")), ["banana"]);
      assert.isFalse(hasUnready(renderedVars));

      renderSearch("MyApp.LazySearchCleared", "none");
      renderSearch("MyApp.LazySearchCleared", "all");

      assert.deepStrictEqual(renderedVar("found"), Type.list());
    });

    it("holds no answer of an earlier component under the cid", () => {
      defineSearch("MyApp.LazySearchAgain");
      carryRipe(["r1"]);

      renderSearch("MyApp.LazySearchAgain", "ripe");

      assert.deepStrictEqual(names(renderedVar("found")), ["banana"]);
      assert.isFalse(hasUnready(renderedVars));

      ComponentRegistry.clear();
      renderSearch("MyApp.LazySearchAgain", "all");

      assert.deepStrictEqual(renderedVar("found"), Type.list());
    });

    it("holds nil for one row until the query is ready", () => {
      defineComponent("MyApp.LazyFirst", {
        derived: [
          derivedEntry("first", Type.alias(ROW), [], () =>
            one(Type.alias(ROW)),
          ),
        ],
      });

      render(statefulNode("MyApp.LazyFirst"));

      assert.deepStrictEqual(renderedVar("first"), Type.nil());
      assert.deepStrictEqual(unreadyNames(renderedVars), ["first"]);
    });

    it("holds nil for a count until the page carries it", () => {
      defineComponent("MyApp.LazyTotal", {
        derived: [
          derivedEntry("total", Type.atom("integer"), [], () =>
            count(Type.alias(ROW)),
          ),
        ],
      });

      render(statefulNode("MyApp.LazyTotal"));

      assert.deepStrictEqual(renderedVar("total"), Type.nil());
      assert.deepStrictEqual(unreadyNames(renderedVars), ["total"]);
    });

    // The records in the DOM are those Hologram.Template.PropReads makes from a template.
    describe("handed on as a prop", () => {
      const PARENT_CID = Type.bitstring("my_parent");

      const reads = (...readNames) =>
        Type.list(readNames.map((name) => Type.atom(name)));

      const recorded = (entryDom, record) =>
        Type.tuple([...Type.tupleToArray(entryDom), record]);

      const spreadDom = (value) =>
        Type.tuple([Type.atom("spread"), Type.tuple([value])]);

      const nodeWith = (moduleName, propsDom, childrenDom) =>
        Type.tuple([
          Type.atom("component"),
          Type.alias(moduleName),
          Type.list(propsDom),
          Type.list(childrenDom),
        ]);

      const elementNode = (tagName, attrsDom, childrenDom) =>
        Type.tuple([
          Type.atom("element"),
          Type.bitstring(tagName),
          Type.list(attrsDom),
          Type.list(childrenDom),
        ]);

      const slotNode = () => elementNode("slot", [], []);

      const itemsProp = (vars, name = "ripe") =>
        recorded(propDom("items", fieldOf(vars, name)), reads(name));

      const defineParent = (moduleName, template) =>
        defineComponent(moduleName, {
          derived: [
            derivedEntry("ripe", Type.list([Type.alias(ROW)]), [], ripeRows),
            derivedEntry("label", Type.atom("string"), [], () =>
              Type.bitstring("fruit"),
            ),
          ],
          template: (vars) => Type.list(template(vars)),
        });

      const defineChild = (moduleName, opts = {}) =>
        defineComponent(moduleName, {
          props: [declaration("cid"), declaration("items")],
          ...opts,
        });

      const renderParent = (moduleName) =>
        render(componentNode(moduleName, [propDom("cid", PARENT_CID)]));

      const unreadyIn = (moduleName) => {
        const vars = renderedVarsByModule[moduleName];

        return hasUnready(vars) ? unreadyNames(vars) : [];
      };

      it("makes the prop not ready, in the vars and in the structs init and an action get", () => {
        defineChild("MyApp.PropChild");
        defineParent("MyApp.PropParent", (vars) => [
          statefulNode("MyApp.PropChild", [itemsProp(vars)]),
        ]);

        renderParent("MyApp.PropParent");

        assert.deepStrictEqual(unreadyIn("MyApp.PropChild"), ["items"]);
        assert.deepStrictEqual(structUnreadyNames(initStruct), ["items"]);
        assert.deepStrictEqual(
          structUnreadyNames(ComponentRegistry.getComponentStruct(CID)),
          ["items"],
        );
      });

      it("makes the prop of a stateless component not ready", () => {
        defineChild("MyApp.PropStatelessChild");
        defineParent("MyApp.PropStatelessParent", (vars) => [
          componentNode("MyApp.PropStatelessChild", [itemsProp(vars)]),
        ]);

        renderParent("MyApp.PropStatelessParent");

        assert.deepStrictEqual(unreadyIn("MyApp.PropStatelessChild"), [
          "items",
        ]);
      });

      it("leaves a prop reading only ready fields ready", () => {
        defineChild("MyApp.PropReadyChild");
        defineParent("MyApp.PropReadyParent", (vars) => [
          statefulNode("MyApp.PropReadyChild", [itemsProp(vars, "label")]),
        ]);

        renderParent("MyApp.PropReadyParent");

        assert.deepStrictEqual(unreadyIn("MyApp.PropReadyChild"), []);
      });

      it("leaves a prop with nothing recorded ready", () => {
        defineChild("MyApp.PropPlainChild");
        defineParent("MyApp.PropPlainParent", () => [
          statefulNode("MyApp.PropPlainChild", [
            propDom("items", Type.integer(1)),
          ]),
        ]);

        renderParent("MyApp.PropPlainParent");

        assert.deepStrictEqual(unreadyIn("MyApp.PropPlainChild"), []);
      });

      it("makes a field computed from the prop not ready, before and after init", () => {
        defineChild("MyApp.PropFieldChild", {
          derived: [
            derivedEntry("size", Type.atom("integer"), ["items"], (items) =>
              Type.integer(Type.listLength(items)),
            ),
            derivedEntry(
              "steps",
              Type.atom("integer"),
              ["size", "step"],
              (size, step) =>
                Type.integer(
                  Type.integerToBigInt(size) + Type.integerToBigInt(step),
                ),
              true,
            ),
            derivedEntry("label", Type.atom("string"), [], () =>
              Type.bitstring("fruit"),
            ),
          ],
          state: [
            declaration("step", [[Type.atom("default"), Type.integer(1)]]),
          ],
        });
        defineParent("MyApp.PropFieldParent", (vars) => [
          statefulNode("MyApp.PropFieldChild", [itemsProp(vars)]),
        ]);

        renderParent("MyApp.PropFieldParent");

        assert.deepStrictEqual(structUnreadyNames(initStruct), [
          "items",
          "size",
        ]);

        assert.deepStrictEqual(unreadyIn("MyApp.PropFieldChild"), [
          "items",
          "size",
          "steps",
        ]);

        delete renderedVarsByModule["MyApp.PropFieldChild"];

        renderParent("MyApp.PropFieldParent");

        assert.deepStrictEqual(unreadyIn("MyApp.PropFieldChild"), [
          "items",
          "size",
          "steps",
        ]);
      });

      it("makes a lazy field with the prop as an argument not ready", () => {
        defineChild("MyApp.PropLazyChild", {
          derived: [
            derivedEntry("found", Type.list([Type.alias(ROW)]), ["items"], () =>
              Type.alias(ROW),
            ),
          ],
        });
        defineParent("MyApp.PropLazyParent", (vars) => [
          statefulNode("MyApp.PropLazyChild", [itemsProp(vars)]),
        ]);

        LocalDatabase.carryQueries({
          [QuerySpelling.spell(
            ManuallyPortedElixirHologramQueryStage["normalize/1"](
              Type.alias(ROW),
            ),
          )]: ["r2"],
        });

        renderParent("MyApp.PropLazyParent");

        assert.deepStrictEqual(
          names(fieldOf(renderedVarsByModule["MyApp.PropLazyChild"], "found")),
          ["apple"],
        );
        assert.deepStrictEqual(unreadyIn("MyApp.PropLazyChild"), [
          "found",
          "items",
        ]);
      });

      it("goes through a component in between", () => {
        defineChild("MyApp.PropGrandchild", {
          props: [declaration("rows")],
        });
        defineChild("MyApp.PropMiddle", {
          template: (vars) =>
            Type.list([
              componentNode("MyApp.PropGrandchild", [
                recorded(
                  propDom("rows", fieldOf(vars, "items")),
                  reads("items"),
                ),
              ]),
            ]),
        });
        defineParent("MyApp.PropGrandparent", (vars) => [
          componentNode("MyApp.PropMiddle", [itemsProp(vars)]),
        ]);

        renderParent("MyApp.PropGrandparent");

        assert.deepStrictEqual(unreadyIn("MyApp.PropGrandchild"), ["rows"]);
      });

      it("makes every prop of an expression that takes the whole vars not ready", () => {
        defineChild("MyApp.PropVarsChild");
        defineParent("MyApp.PropVarsParent", () => [
          statefulNode("MyApp.PropVarsChild", [
            recorded(propDom("items", Type.integer(1)), Type.atom("all")),
          ]),
        ]);

        renderParent("MyApp.PropVarsParent");

        assert.deepStrictEqual(unreadyIn("MyApp.PropVarsChild"), ["items"]);
      });

      it("makes no prop of an expression that takes the whole vars not ready when every field is ready", () => {
        carryRipe(["r1"]);
        defineChild("MyApp.PropVarsReadyChild");
        defineParent("MyApp.PropVarsReadyParent", () => [
          statefulNode("MyApp.PropVarsReadyChild", [
            recorded(propDom("items", Type.integer(1)), Type.atom("all")),
          ]),
        ]);

        renderParent("MyApp.PropVarsReadyParent");

        assert.deepStrictEqual(unreadyIn("MyApp.PropVarsReadyChild"), []);
      });

      it("makes the declared props a spread sets not ready", () => {
        defineChild("MyApp.PropSpreadChild", {
          props: [declaration("items"), declaration("title")],
        });
        defineParent("MyApp.PropSpreadParent", () => [
          componentNode("MyApp.PropSpreadChild", [
            propDom("title", Type.bitstring("abc")),
            recorded(
              spreadDom(
                Type.keywordList([
                  [Type.atom("items"), Type.integer(1)],
                  [Type.atom("other"), Type.integer(2)],
                ]),
              ),
              reads("ripe"),
            ),
          ]),
        ]);

        renderParent("MyApp.PropSpreadParent");

        assert.deepStrictEqual(unreadyIn("MyApp.PropSpreadChild"), ["items"]);
      });

      it("leaves a prop a spread sets ready when the spread reads only ready fields", () => {
        defineChild("MyApp.PropSpreadReadyChild");
        defineParent("MyApp.PropSpreadReadyParent", () => [
          componentNode("MyApp.PropSpreadReadyChild", [
            recorded(
              spreadDom(
                Type.keywordList([[Type.atom("items"), Type.integer(1)]]),
              ),
              reads("label"),
            ),
          ]),
        ]);

        renderParent("MyApp.PropSpreadReadyParent");

        assert.deepStrictEqual(unreadyIn("MyApp.PropSpreadReadyChild"), []);
      });

      it("goes by the last entry that sets the prop", () => {
        const unreadySpread = () =>
          recorded(
            spreadDom(
              Type.keywordList([[Type.atom("items"), Type.integer(1)]]),
            ),
            reads("ripe"),
          );
        const readyItems = () => propDom("items", Type.integer(2));

        defineChild("MyApp.PropLastReady");
        defineChild("MyApp.PropLastUnready");
        defineParent("MyApp.PropLastParent", () => [
          componentNode("MyApp.PropLastReady", [unreadySpread(), readyItems()]),
          componentNode("MyApp.PropLastUnready", [
            readyItems(),
            unreadySpread(),
          ]),
        ]);

        renderParent("MyApp.PropLastParent");

        assert.deepStrictEqual(unreadyIn("MyApp.PropLastReady"), []);
        assert.deepStrictEqual(unreadyIn("MyApp.PropLastUnready"), ["items"]);
      });

      it("reaches components inside loop items, elements and comments", () => {
        defineChild("MyApp.PropInLoop");
        defineChild("MyApp.PropInElement");
        defineChild("MyApp.PropInComment");

        defineParent("MyApp.PropNestedParent", (vars) => [
          Type.list([
            Type.tuple([
              Type.atom("loop_item"),
              Type.nil(),
              Type.list([componentNode("MyApp.PropInLoop", [itemsProp(vars)])]),
            ]),
          ]),
          elementNode(
            "div",
            [],
            [componentNode("MyApp.PropInElement", [itemsProp(vars)])],
          ),
          Type.tuple([
            Type.atom("public_comment"),
            Type.list([
              componentNode("MyApp.PropInComment", [itemsProp(vars)]),
            ]),
          ]),
        ]);

        renderParent("MyApp.PropNestedParent");

        assert.deepStrictEqual(unreadyIn("MyApp.PropInLoop"), ["items"]);
        assert.deepStrictEqual(unreadyIn("MyApp.PropInElement"), ["items"]);
        assert.deepStrictEqual(unreadyIn("MyApp.PropInComment"), ["items"]);
      });

      it("makes the prop of a component a dynamic tag renders not ready", () => {
        defineFunction(
          "MyApp.PropDynamicChild",
          "__is_hologram_component__",
          0,
          () => Type.boolean(true),
        );
        defineChild("MyApp.PropDynamicChild");
        defineParent("MyApp.PropDynamicParent", (vars) => [
          Type.tuple([
            Type.atom("dynamic_tag"),
            Type.tuple([Type.alias("MyApp.PropDynamicChild")]),
            Type.list([itemsProp(vars)]),
            Type.list(),
          ]),
        ]);

        renderParent("MyApp.PropDynamicParent");

        assert.deepStrictEqual(unreadyIn("MyApp.PropDynamicChild"), ["items"]);
      });

      it("renders an element of a dynamic tag as without a record", () => {
        const dynamicElement = (...attrsDom) =>
          Type.tuple([
            Type.atom("dynamic_tag"),
            Type.tuple([Type.bitstring("div")]),
            Type.list(attrsDom),
            Type.list(),
          ]);

        const titleAttr = propDom("title", Type.bitstring("abc"));

        const spread = spreadDom(
          Type.keywordList([[Type.atom("lang"), Type.bitstring("en")]]),
        );

        defineParent("MyApp.PropDynamicElement", () => [
          dynamicElement(
            recorded(titleAttr, reads("ripe")),
            recorded(spread, reads("ripe")),
          ),
        ]);

        assert.deepStrictEqual(
          renderParent("MyApp.PropDynamicElement"),
          render(Type.list([dynamicElement(titleAttr, spread)])),
        );
      });

      it("looks the names in slot content up in the component that supplies it", () => {
        defineChild("MyApp.PropSlotted");

        // Its own ripe is ready.
        defineComponent("MyApp.PropSlotReadyHolder", {
          derived: [
            derivedEntry("ripe", Type.atom("string"), [], () =>
              Type.bitstring("ripe"),
            ),
          ],
          template: () => Type.list([slotNode()]),
        });

        defineParent("MyApp.PropSlotParent", (vars) => [
          nodeWith(
            "MyApp.PropSlotReadyHolder",
            [],
            [componentNode("MyApp.PropSlotted", [itemsProp(vars)])],
          ),
        ]);

        renderParent("MyApp.PropSlotParent");

        assert.deepStrictEqual(unreadyIn("MyApp.PropSlotted"), ["items"]);
      });

      it("doesn't look the names in slot content up in the component that renders it", () => {
        defineChild("MyApp.PropSlottedReady");

        // Its own ripe isn't ready.
        defineParent("MyApp.PropSlotHolder", () => [
          nodeWith("MyApp.PropSlotInner", [], [slotNode()]),
        ]);

        defineComponent("MyApp.PropSlotInner", {
          template: () => Type.list([slotNode()]),
        });

        defineComponent("MyApp.PropSlotReadyParent", {
          derived: [
            derivedEntry("ripe", Type.atom("string"), [], () =>
              Type.bitstring("ripe"),
            ),
          ],
          template: (vars) =>
            Type.list([
              nodeWith(
                "MyApp.PropSlotHolder",
                [],
                [componentNode("MyApp.PropSlottedReady", [itemsProp(vars)])],
              ),
            ]),
        });

        renderParent("MyApp.PropSlotReadyParent");

        assert.deepStrictEqual(unreadyIn("MyApp.PropSlotHolder"), ["ripe"]);
        assert.deepStrictEqual(unreadyIn("MyApp.PropSlottedReady"), []);
      });

      it("makes the prop ready again once the field is", () => {
        defineChild("MyApp.PropSwapChild");
        defineParent("MyApp.PropSwapParent", (vars) => [
          statefulNode("MyApp.PropSwapChild", [itemsProp(vars)]),
        ]);

        renderParent("MyApp.PropSwapParent");
        assert.include(unreadyIn("MyApp.PropSwapChild"), "items");

        carryRipe(["r3", "r1"]);
        renderParent("MyApp.PropSwapParent");

        assert.deepStrictEqual(
          names(fieldOf(renderedVarsByModule["MyApp.PropSwapChild"], "items")),
          ["cherry", "banana"],
        );
        assert.deepStrictEqual(unreadyIn("MyApp.PropSwapChild"), []);
        assert.deepStrictEqual(
          structUnreadyNames(ComponentRegistry.getComponentStruct(CID)),
          [],
        );
      });

      it("keeps the prop not ready when the fields are computed again before an action", () => {
        defineChild("MyApp.PropActionChild", {
          derived: [
            derivedEntry("size", Type.atom("integer"), ["items"], (items) =>
              Type.integer(Type.listLength(items)),
            ),
          ],
        });
        defineParent("MyApp.PropActionParent", (vars) => [
          statefulNode("MyApp.PropActionChild", [itemsProp(vars)]),
        ]);

        renderParent("MyApp.PropActionParent");
        SyncStream.rowsChangedSinceRender = true;

        const refreshDerived = sinon.spy(Renderer, "refreshDerived");

        let actionStruct = null;

        sinon
          .stub(Interpreter, "callNamedFunction")
          .callsFake((_module, _fun, args) => {
            actionStruct = Type.listToArray(args)[2];

            return actionStruct;
          });

        sinon.stub(PageRender, "render").callsFake(() => null);

        ActionRunner.execute(
          Type.actionStruct({
            name: Type.atom("pick"),
            params: Type.map(),
            target: CID,
          }),
        );

        sinon.assert.calledOnceWithExactly(refreshDerived, CID);
        assert.deepStrictEqual(structUnreadyNames(actionStruct), [
          "items",
          "size",
        ]);
      });

      it("names the prop of the latest render when that render raised", () => {
        let raises = false;

        defineChild("MyApp.PropRaisingChild", {
          derived: [
            derivedEntry("size", Type.atom("integer"), ["items"], (items) => {
              if (raises) {
                Interpreter.raiseArgumentError("my message");
              }

              return Type.integer(Type.listLength(items));
            }),
          ],
        });

        let record = reads("label");

        defineParent("MyApp.PropRaisingParent", (vars) => [
          statefulNode("MyApp.PropRaisingChild", [
            recorded(propDom("items", fieldOf(vars, "ripe")), record),
          ]),
        ]);

        renderParent("MyApp.PropRaisingParent");
        assert.deepStrictEqual(
          structUnreadyNames(ComponentRegistry.getComponentStruct(CID)),
          [],
        );

        raises = true;
        record = reads("ripe");

        assertBoxedError(
          () => renderParent("MyApp.PropRaisingParent"),
          "ArgumentError",
          "my message",
        );

        raises = false;
        Renderer.refreshDerived(CID);

        assert.deepStrictEqual(
          structUnreadyNames(ComponentRegistry.getComponentStruct(CID)),
          ["items", "size"],
        );
      });

      it("keeps the field not ready when a later render raised before computing it", () => {
        let raises = false;

        defineChild("MyApp.PropKeptChild", {
          derived: [
            derivedEntry("size", Type.atom("integer"), ["items"], (items) => {
              if (raises) {
                Interpreter.raiseArgumentError("my message");
              }

              return Type.integer(Type.listLength(items));
            }),
          ],
        });

        let record = reads("ripe");

        defineParent("MyApp.PropKeptParent", (vars) => [
          statefulNode("MyApp.PropKeptChild", [
            recorded(propDom("items", fieldOf(vars, "ripe")), record),
          ]),
        ]);

        renderParent("MyApp.PropKeptParent");

        raises = true;
        record = reads("label");

        assertBoxedError(
          () => renderParent("MyApp.PropKeptParent"),
          "ArgumentError",
          "my message",
        );

        assert.deepStrictEqual(
          structUnreadyNames(ComponentRegistry.getComponentStruct(CID)),
          ["size"],
        );
      });

      it("takes a lazy field's own readiness anew when the fields are computed again before an action", () => {
        defineRipeWithDependent("MyApp.PropActionOwn");

        render(statefulNode("MyApp.PropActionOwn"));

        assert.deepStrictEqual(
          structUnreadyNames(ComponentRegistry.getComponentStruct(CID)),
          ["ripe", "ripe_count"],
        );

        carryRipe(["r1"]);
        Renderer.refreshDerived(CID);

        assert.deepStrictEqual(names(fieldOf(registeredDerived(), "ripe")), [
          "banana",
        ]);
        assert.deepStrictEqual(
          fieldOf(registeredDerived(), "ripe_count"),
          Type.integer(1),
        );
        assert.deepStrictEqual(
          structUnreadyNames(ComponentRegistry.getComponentStruct(CID)),
          [],
        );
      });

      it("leaves a prop from a context and one holding its default ready", () => {
        defineChild("MyApp.PropOtherSources", {
          props: [
            declaration("items"),
            declaration("shown", [
              [Type.atom("from_context"), Type.atom("shown")],
            ]),
            declaration("size", [[Type.atom("default"), Type.integer(1)]]),
          ],
        });
        defineParent("MyApp.PropOtherSourcesParent", (vars) => [
          componentNode("MyApp.PropOtherSources", [
            itemsProp(vars),
            recorded(propDom("shown", Type.integer(2)), reads("ripe")),
          ]),
        ]);

        Renderer.renderDom(
          componentNode("MyApp.PropOtherSourcesParent", [
            propDom("cid", PARENT_CID),
          ]),
          Type.map([[Type.atom("shown"), Type.integer(3)]]),
          slots,
          defaultTarget,
          parentTagName,
        );

        assert.deepStrictEqual(
          fieldOf(renderedVarsByModule["MyApp.PropOtherSources"], "shown"),
          Type.integer(3),
        );
        assert.deepStrictEqual(
          fieldOf(renderedVarsByModule["MyApp.PropOtherSources"], "size"),
          Type.integer(1),
        );
        assert.deepStrictEqual(unreadyIn("MyApp.PropOtherSources"), ["items"]);
      });

      it("takes the modifiers of an event for no record", () => {
        const eventDom = Type.tuple([
          ...Type.tupleToArray(propDom("$resize", Type.atom("pick"))),
          Type.map([[Type.atom("once"), Type.boolean(true)]]),
        ]);

        defineChild("MyApp.PropEventChild");
        defineParent("MyApp.PropEventParent", (vars) => [
          Type.tuple([
            Type.atom("dynamic_tag"),
            Type.tuple([Type.bitstring("button")]),
            Type.list([eventDom]),
            Type.list([
              componentNode("MyApp.PropEventChild", [itemsProp(vars)]),
            ]),
          ]),
        ]);

        Renderer.resizeBindings = [];
        renderParent("MyApp.PropEventParent");

        assert.isTrue(Renderer.resizeBindings[0].once);
        assert.deepStrictEqual(unreadyIn("MyApp.PropEventChild"), ["items"]);
      });

      it("makes a layout's prop holding a field of the page not ready", () => {
        defineParent("MyApp.PropPage", () => []);

        defineFunction("MyApp.PropPage", "__layout_module__", 0, () =>
          Type.alias("MyApp.PropLayout"),
        );
        defineFunction("MyApp.PropPage", "__layout_props__", 0, () =>
          Type.keywordList([[Type.atom("title"), Type.bitstring("abc")]]),
        );
        defineFunction("MyApp.PropPage", "__params__", 0, () => Type.list());

        defineComponent("MyApp.PropLayout", {
          props: [
            declaration("label"),
            declaration("ripe"),
            declaration("title"),
          ],
        });

        ComponentRegistry.putEntry(
          Type.bitstring("page"),
          Type.map([
            [Type.atom("module"), Type.alias("MyApp.PropPage")],
            [Type.atom("struct"), Type.componentStruct()],
          ]),
        );

        Renderer.renderPage(Type.alias("MyApp.PropPage"), Type.map());

        assert.deepStrictEqual(unreadyIn("MyApp.PropLayout"), ["ripe"]);

        carryRipe(["r1"]);
        Renderer.renderPage(Type.alias("MyApp.PropPage"), Type.map());

        assert.deepStrictEqual(unreadyIn("MyApp.PropLayout"), []);
      });
    });
  });

  describe("checks", () => {
    it("raises on a value of another type", () => {
      defineComponent("MyApp.WrongType", {
        derived: [
          derivedEntry("label", Type.atom("string"), [], () => Type.integer(3)),
        ],
      });

      assertBoxedError(
        () => render(componentNode("MyApp.WrongType")),
        "Hologram.MisuseError",
        "derived field :label in MyApp.WrongType is declared :string, but computed 3",
      );
    });

    it("takes nil for any type", () => {
      defineComponent("MyApp.Nil", {
        derived: [
          derivedEntry("label", Type.atom("string"), [], () => Type.nil()),
        ],
      });

      render(componentNode("MyApp.Nil"));

      assert.deepStrictEqual(renderedVar("label"), Type.nil());
    });

    it("takes an integer for a float", () => {
      defineComponent("MyApp.Ratio", {
        derived: [
          derivedEntry("ratio", Type.atom("float"), [], () => Type.integer(1)),
        ],
      });

      render(componentNode("MyApp.Ratio"));

      assert.deepStrictEqual(renderedVar("ratio"), Type.integer(1));
    });

    it("takes anything for a list type of what is no entity type", () => {
      defineComponent("MyApp.Tags", {
        derived: [
          derivedEntry("tags", Type.list([Type.atom("string")]), [], () =>
            Type.list([Type.integer(1)]),
          ),
        ],
      });

      render(componentNode("MyApp.Tags"));

      assert.deepStrictEqual(renderedVar("tags"), Type.list([Type.integer(1)]));
    });

    it("takes a value of each type with a test of its own", () => {
      assert.deepStrictEqual(
        [
          computedValue("MyApp.Atom", Type.atom("atom"), Type.atom("a")),
          computedValue(
            "MyApp.Boolean",
            Type.atom("boolean"),
            Type.boolean(true),
          ),
          computedValue(
            "MyApp.List",
            Type.atom("list"),
            Type.list([Type.integer(1)]),
          ),
          computedValue("MyApp.Map", Type.atom("map"), Type.map()),
          computedValue("MyApp.Row", Type.alias(ROW), rowStruct("a")),
          computedValue(
            "MyApp.Rows",
            Type.list([Type.alias(ROW)]),
            Type.list([rowStruct("a")]),
          ),
        ],
        [
          Type.atom("a"),
          Type.boolean(true),
          Type.list([Type.integer(1)]),
          Type.map(),
          rowStruct("a"),
          Type.list([rowStruct("a")]),
        ],
      );
    });

    it("takes anything for a module type that is no entity type", () => {
      assert.deepStrictEqual(
        computedValue(
          "MyApp.ModuleType",
          Type.alias("MyApp.Other"),
          Type.integer(1),
        ),
        Type.integer(1),
      );
    });

    it("takes anything for a type that is no atom", () => {
      assert.deepStrictEqual(
        computedValue(
          "MyApp.TupleType",
          Type.tuple([Type.atom("a")]),
          Type.integer(1),
        ),
        Type.integer(1),
      );
    });

    it("raises on a value that is no row of the entity type declared", () => {
      defineComponent("MyApp.NoRow", {
        derived: [
          derivedEntry("row", Type.alias(ROW), [], () => Type.integer(1)),
        ],
      });

      assertBoxedError(
        () => render(componentNode("MyApp.NoRow")),
        "Hologram.MisuseError",
        "derived field :row in MyApp.NoRow is declared Hologram.Test.Fixtures.Entity.Module2, but computed 1",
      );
    });

    it("raises on a set holding what is no row of the entity type declared", () => {
      defineComponent("MyApp.NoRows", {
        derived: [
          derivedEntry("rows", Type.list([Type.alias(ROW)]), [], () =>
            Type.list([Type.integer(1)]),
          ),
        ],
      });

      assertBoxedError(
        () => render(componentNode("MyApp.NoRows")),
        "Hologram.MisuseError",
        "derived field :rows in MyApp.NoRows is declared [Hologram.Test.Fixtures.Entity.Module2], but computed [1]",
      );
    });

    it("raises on a prop from a context that doesn't hold it", () => {
      const contextKey = Type.tuple([
        Type.alias("MyApp.NoTheme"),
        Type.atom("theme"),
      ]);

      defineComponent("MyApp.NoTheme", {
        derived: [
          derivedEntry(
            "label",
            Type.atom("string"),
            ["theme"],
            (theme) => theme,
          ),
        ],
        props: [
          declaration("theme", [[Type.atom("from_context"), contextKey]]),
        ],
      });

      assertBoxedError(
        () => render(componentNode("MyApp.NoTheme")),
        "Hologram.MisuseError",
        "derived field :label in MyApp.NoTheme reads :theme, which is not set - the context has no such key",
      );
    });

    it("raises when init stores two derived fields before they are computed, naming the smallest key", () => {
      defineComponent("MyApp.StoredTwice", {
        derived: [
          derivedEntry(
            "double",
            Type.atom("integer"),
            ["step"],
            (step) => step,
            true,
          ),
          derivedEntry(
            "triple",
            Type.atom("integer"),
            ["step"],
            (step) => step,
            true,
          ),
        ],
        init: (_props, component) => {
          const derived = fieldOf(component, "derived");

          return putState(
            putState(component, "copy_b", fieldOf(derived, "double")),
            "copy_a",
            fieldOf(derived, "triple"),
          );
        },
        state: [
          declaration("copy_a"),
          declaration("copy_b"),
          declaration("step", [[Type.atom("default"), Type.integer(1)]]),
        ],
      });

      assertBoxedError(
        () => render(statefulNode("MyApp.StoredTwice")),
        "Hologram.StateError",
        "init/2 of MyApp.StoredTwice stored derived field :triple in state :copy_a before it was computed - it reads state, so it's computed after init",
      );
    });

    it("raises on a prop that is not set", () => {
      defineComponent("MyApp.Unset", {
        derived: [
          derivedEntry(
            "double",
            Type.atom("integer"),
            ["count"],
            (value) => value,
          ),
        ],
        props: [declaration("count")],
      });

      assertBoxedError(
        () => render(componentNode("MyApp.Unset")),
        "Hologram.MisuseError",
        "derived field :double in MyApp.Unset reads :count, which is not set - give it a default or pass it",
      );
    });

    it("raises on a state entry that is not set", () => {
      defineComponent("MyApp.UnsetState", {
        derived: [
          derivedEntry(
            "double",
            Type.atom("integer"),
            ["step"],
            (value) => value,
            true,
          ),
        ],
        state: [declaration("step")],
      });

      assertBoxedError(
        () => render(statefulNode("MyApp.UnsetState")),
        "Hologram.MisuseError",
        "derived field :double in MyApp.UnsetState reads :step, which is not set - give it a default or set it in init/2",
      );
    });
  });

  describe("page", () => {
    const definePage = () => {
      defineComponent("MyApp.Page", {
        derived: [
          derivedEntry(
            "label",
            Type.atom("string"),
            ["name", "suffix"],
            (name, suffix) => concat(name, suffix),
            true,
          ),
        ],
        state: [
          declaration("suffix", [[Type.atom("default"), Type.bitstring("!")]]),
        ],
      });

      defineFunction("MyApp.Page", "__layout_module__", 0, () =>
        Type.alias("MyApp.Layout"),
      );
      defineFunction("MyApp.Page", "__layout_props__", 0, () => Type.list());
      defineFunction("MyApp.Page", "__params__", 0, () =>
        Type.list([declaration("name")]),
      );

      defineComponent("MyApp.Layout", {props: [declaration("label")]});

      ComponentRegistry.putEntry(
        Type.bitstring("page"),
        Type.map([
          [Type.atom("module"), Type.alias("MyApp.Page")],
          [
            Type.atom("struct"),
            Type.componentStruct({
              state: Type.map([[Type.atom("suffix"), Type.bitstring("!")]]),
            }),
          ],
        ]),
      );
    };

    it("computes the fields from its params and state", () => {
      definePage();

      Renderer.renderPage(
        Type.alias("MyApp.Page"),
        Type.map([[Type.atom("name"), Type.bitstring("ada")]]),
      );

      assert.deepStrictEqual(
        fieldOf(renderedVarsByModule["MyApp.Page"], "label"),
        Type.bitstring("ada!"),
      );
    });

    it("hands the fields to the layout as props", () => {
      definePage();

      Renderer.renderPage(
        Type.alias("MyApp.Page"),
        Type.map([[Type.atom("name"), Type.bitstring("ada")]]),
      );

      assert.deepStrictEqual(
        fieldOf(renderedVarsByModule["MyApp.Layout"], "label"),
        Type.bitstring("ada!"),
      );
    });

    it("raises on a param that is not set", () => {
      definePage();

      assertBoxedError(
        () => Renderer.renderPage(Type.alias("MyApp.Page"), Type.map()),
        "Hologram.MisuseError",
        "derived field :label in MyApp.Page reads :name, which is not set - pass it as a param of the page",
      );
    });

    it("marks the page's fields current", () => {
      definePage();

      Renderer.renderPage(
        Type.alias("MyApp.Page"),
        Type.map([[Type.atom("name"), Type.bitstring("ada")]]),
      );

      assert.isTrue(ComponentRegistry.isDerivedCurrent(Type.bitstring("page")));
    });

    it("takes the page as rendered for the user the tab holds", () => {
      definePage();

      ComponentRegistry.markForPreviousUser();

      Renderer.renderPage(
        Type.alias("MyApp.Page"),
        Type.map([[Type.atom("name"), Type.bitstring("ada")]]),
      );

      assert.isFalse(
        ComponentRegistry.isForPreviousUser(Type.bitstring("page")),
      );
    });

    it("takes a component it finished with as rendered for the user the tab holds", () => {
      defineComponent("MyApp.OnPage", {});

      render(statefulNode("MyApp.OnPage"));
      ComponentRegistry.markForPreviousUser();
      render(statefulNode("MyApp.OnPage"));

      assert.isFalse(ComponentRegistry.isForPreviousUser(CID));
    });

    it("leaves a page whose derived field raised as rendered for the previous user", () => {
      definePage();

      ComponentRegistry.putEntry(
        Type.bitstring("page"),
        Type.map([
          [Type.atom("module"), Type.alias("MyApp.Page")],
          [Type.atom("struct"), Type.componentStruct()],
        ]),
      );

      ComponentRegistry.markForPreviousUser();

      assert.throw(
        () =>
          Renderer.renderPage(
            Type.alias("MyApp.Page"),
            Type.map([[Type.atom("name"), Type.bitstring("ada")]]),
          ),
        "suffix",
      );

      assert.isTrue(
        ComponentRegistry.isForPreviousUser(Type.bitstring("page")),
      );
    });

    it("leaves a component whose derived field raised as rendered for the previous user", () => {
      let raises = false;

      defineComponent("MyApp.Raising", {
        derived: [
          derivedEntry("label", Type.atom("integer"), ["step"], (step) => {
            if (raises) {
              throw new Error("boom");
            }

            return step;
          }),
        ],
        state: [declaration("step", [[Type.atom("default"), Type.integer(1)]])],
      });

      render(statefulNode("MyApp.Raising"));
      ComponentRegistry.markForPreviousUser();
      raises = true;

      assert.throws(() => render(statefulNode("MyApp.Raising")), "boom");
      assert.isTrue(ComponentRegistry.isForPreviousUser(CID));
    });

    it("leaves a component it didn't reach as rendered for the previous user", () => {
      definePage();
      defineComponent("MyApp.OffPage", {});

      render(statefulNode("MyApp.OffPage"));
      ComponentRegistry.markForPreviousUser();

      Renderer.renderPage(
        Type.alias("MyApp.Page"),
        Type.map([[Type.atom("name"), Type.bitstring("ada")]]),
      );

      assert.isTrue(ComponentRegistry.isForPreviousUser(CID));
    });

    it("leaves a component the render didn't reach not current", () => {
      definePage();
      defineComponent("MyApp.OffPage", {});

      render(statefulNode("MyApp.OffPage"));

      Renderer.renderPage(
        Type.alias("MyApp.Page"),
        Type.map([[Type.atom("name"), Type.bitstring("ada")]]),
      );

      assert.isFalse(ComponentRegistry.isDerivedCurrent(CID));
    });

    it("holds the fields in the page struct", () => {
      definePage();

      Renderer.renderPage(
        Type.alias("MyApp.Page"),
        Type.map([[Type.atom("name"), Type.bitstring("ada")]]),
      );

      assert.deepStrictEqual(
        fieldOf(
          ComponentRegistry.getComponentStruct(Type.bitstring("page")),
          "derived",
        ),
        Type.map([[Type.atom("label"), Type.bitstring("ada!")]]),
      );
    });
  });

  // The client answers the context from its own database on every render, the way it answers a
  // derived field holding a query.
  describe("the session user context", () => {
    const USER = "MyApp.User";
    const PAGE_CID = Type.bitstring("page");
    const userKey = Type.tuple([Type.alias("Hologram"), Type.atom("user")]);

    const serverUser = Type.struct(USER, [
      [Type.atom("email"), Type.bitstring("server@example.com")],
    ]);

    const putUserRow = (email) =>
      LocalDatabase.putRow(USER, {email, email$sort: email, id: "u1"});

    const renderedUserEmail = () =>
      fieldOf(
        fieldOf(renderedVarsByModule["MyApp.UserLayout"], "current_user"),
        "email",
      );

    const renderUserPage = () =>
      Renderer.renderPage(Type.alias("MyApp.UserPage"), Type.map());

    // LocalDatabase.reset() leaves the acting user alone on purpose, so it is put back here, or it
    // reaches every suite that runs after this file.
    afterEach(() => {
      LocalDatabase.actorKey = null;
      LocalDatabase.actorEntityId = null;
    });

    beforeEach(() => {
      globalThis.Hologram.sync.model[USER] = {
        attributes: {email: "string", id: "id"},
        relationships: {},
        serverOnly: [],
      };

      globalThis.Hologram.sync.userEntity = USER;
      LocalDatabase.actorKey = "u1";
      LocalDatabase.actorEntityId = "u1";
      putUserRow("ann@example.com");

      defineComponent("MyApp.UserPage", {});

      defineFunction("MyApp.UserPage", "__layout_module__", 0, () =>
        Type.alias("MyApp.UserLayout"),
      );

      defineFunction("MyApp.UserPage", "__layout_props__", 0, () =>
        Type.list(),
      );

      defineFunction("MyApp.UserPage", "__params__", 0, () => Type.list());

      defineComponent("MyApp.UserLayout", {
        props: [
          declaration("current_user", [[Type.atom("from_context"), userKey]]),
        ],
      });

      ComponentRegistry.putEntry(
        PAGE_CID,
        Type.map([
          [Type.atom("module"), Type.alias("MyApp.UserPage")],
          [
            Type.atom("struct"),
            Type.componentStruct({
              emittedContext: Type.map([
                [userKey, serverUser],
                [Type.atom("theme"), Type.bitstring("dark")],
              ]),
            }),
          ],
        ]),
      );
    });

    // Not covered by LocalDatabase.reset(), which leaves the acting user alone on purpose, so it
    // would otherwise reach every suite that runs after this file.
    afterEach(() => {
      LocalDatabase.actorKey = null;
    });

    it("hands a from_context prop the session user's row as the database holds it", () => {
      renderUserPage();

      assert.deepStrictEqual(
        renderedUserEmail(),
        Type.bitstring("ann@example.com"),
      );
    });

    it("hands it the row as it stands at each render", () => {
      renderUserPage();
      putUserRow("ann@example.org");
      renderUserPage();

      assert.deepStrictEqual(
        renderedUserEmail(),
        Type.bitstring("ann@example.org"),
      );
    });

    it("holds the answer in the page's emitted context", () => {
      renderUserPage();

      const user = Erlang_Maps["get/2"](
        userKey,
        fieldOf(
          ComponentRegistry.getComponentStruct(PAGE_CID),
          "emitted_context",
        ),
      );

      assert.deepStrictEqual(
        fieldOf(user, "email"),
        Type.bitstring("ann@example.com"),
      );
    });

    it("leaves the page's other context values alone", () => {
      renderUserPage();

      assert.deepStrictEqual(
        Erlang_Maps["get/2"](
          Type.atom("theme"),
          fieldOf(
            ComponentRegistry.getComponentStruct(PAGE_CID),
            "emitted_context",
          ),
        ),
        Type.bitstring("dark"),
      );
    });

    // The server's value is the row as the page was rendered, and the database says it is gone.
    it("hands nil when the database holds no row of the session user", () => {
      LocalDatabase.actorKey = "u2";
      LocalDatabase.actorEntityId = "u2";

      renderUserPage();

      assert.deepStrictEqual(
        fieldOf(renderedVarsByModule["MyApp.UserLayout"], "current_user"),
        Type.nil(),
      );
    });

    it("hands nil for an anonymous session", () => {
      LocalDatabase.actorKey = null;
      LocalDatabase.actorEntityId = null;

      renderUserPage();

      assert.deepStrictEqual(
        fieldOf(renderedVarsByModule["MyApp.UserLayout"], "current_user"),
        Type.nil(),
      );
    });

    it("keeps the server's value when the build's model holds no user entity type", () => {
      globalThis.Hologram.sync.userEntity = null;

      renderUserPage();

      assert.deepStrictEqual(
        renderedUserEmail(),
        Type.bitstring("server@example.com"),
      );
    });

    it("keeps the server's value in a build with no data layer", () => {
      Hologram.dataLayer = null;

      renderUserPage();

      assert.deepStrictEqual(
        renderedUserEmail(),
        Type.bitstring("server@example.com"),
      );
    });
  });

  describe("an action", () => {
    const action = Type.actionStruct({
      name: Type.atom("pick"),
      params: Type.map(),
      target: CID,
    });

    // A page the component isn't on, so its render doesn't reach the component.
    const renderOtherPage = () => {
      defineComponent("MyApp.OtherPage", {});

      defineFunction("MyApp.OtherPage", "__layout_module__", 0, () =>
        Type.alias("MyApp.OtherLayout"),
      );
      defineFunction("MyApp.OtherPage", "__layout_props__", 0, () =>
        Type.list(),
      );
      defineFunction("MyApp.OtherPage", "__params__", 0, () => Type.list());

      defineComponent("MyApp.OtherLayout", {});

      ComponentRegistry.putEntry(
        Type.bitstring("page"),
        Type.map([
          [Type.atom("module"), Type.alias("MyApp.OtherPage")],
          [Type.atom("struct"), Type.componentStruct()],
        ]),
      );

      Renderer.renderPage(Type.alias("MyApp.OtherPage"), Type.map());
    };

    // The registry keeps a component that left the page, and a delayed action can still reach it.
    it("is handed the derived fields computed from its state when no render reached it since its last action", () => {
      defineComponent("MyApp.Doubled", {
        derived: [
          derivedEntry(
            "double",
            Type.atom("integer"),
            ["step"],
            (step) => Type.integer(Type.integerToBigInt(step) * 2n),
            true,
          ),
        ],
        state: [declaration("step", [[Type.atom("default"), Type.integer(1)]])],
      });

      render(statefulNode("MyApp.Doubled"));

      let actionStruct = null;

      sinon
        .stub(Interpreter, "callNamedFunction")
        .callsFake((_module, _fun, args) => {
          actionStruct = Type.listToArray(args)[2];

          return putState(actionStruct, "step", Type.integer(5));
        });

      sinon.stub(PageRender, "render").callsFake(() => null);

      ActionRunner.execute(action);
      ActionRunner.execute(action);

      assert.deepStrictEqual(
        fieldOf(fieldOf(actionStruct, "derived"), "double"),
        Type.integer(10),
      );
    });

    it("is handed the derived fields as the rows stand when a row changed before a render that didn't reach it", () => {
      defineRipe("MyApp.RipeOffPage");

      render(statefulNode("MyApp.RipeOffPage"));

      LocalDatabase.putRow(ROW, rowNamed("r2", true, "apple"));

      renderOtherPage();

      // The render took in the row change.
      SyncStream.rowsChangedSinceRender = false;

      let actionStruct = null;

      sinon
        .stub(Interpreter, "callNamedFunction")
        .callsFake((_module, _fun, args) => {
          actionStruct = Type.listToArray(args)[2];

          return actionStruct;
        });

      sinon.stub(PageRender, "render").callsFake(() => null);

      ActionRunner.execute(action);

      assert.deepStrictEqual(
        names(fieldOf(fieldOf(actionStruct, "derived"), "ripe")),
        ["banana", "apple", "cherry"],
      );
    });

    it("is handed the derived fields as the rows stand when a frame changed them since the last render", () => {
      defineRipe("MyApp.RipeAction");

      render(statefulNode("MyApp.RipeAction"));

      LocalDatabase.putRow(ROW, rowNamed("r2", true, "apple"));
      SyncStream.rowsChangedSinceRender = true;

      let actionStruct = null;

      sinon
        .stub(Interpreter, "callNamedFunction")
        .callsFake((_module, _fun, args) => {
          actionStruct = Type.listToArray(args)[2];

          return actionStruct;
        });

      sinon.stub(PageRender, "render").callsFake(() => null);

      ActionRunner.execute(
        Type.actionStruct({
          name: Type.atom("pick"),
          params: Type.map(),
          target: CID,
        }),
      );

      assert.deepStrictEqual(
        names(fieldOf(fieldOf(actionStruct, "derived"), "ripe")),
        ["banana", "apple", "cherry"],
      );
    });
  });

  describe("refreshDerived()", () => {
    it("computes the target's fields again from the rows as they stand", () => {
      defineComponent("MyApp.Refreshed", {
        derived: [
          derivedEntry("ripe", Type.list([Type.alias(ROW)]), [], ripeRows),
        ],
      });

      render(statefulNode("MyApp.Refreshed"));

      LocalDatabase.putRow(ROW, rowNamed("r2", true, "apple"));

      Renderer.refreshDerived(CID);

      assert.deepStrictEqual(names(fieldOf(registeredDerived(), "ripe")), [
        "banana",
        "apple",
        "cherry",
      ]);
    });
  });

  describe("refreshSessionUser()", () => {
    const USER = "MyApp.User";
    const userKey = Type.tuple([Type.alias("Hologram"), Type.atom("user")]);

    const previousUser = Type.struct(USER, [
      [Type.atom("email"), Type.bitstring("ann@example.com")],
      [Type.atom("id"), Type.bitstring("u1")],
    ]);

    // Raises for nobody, as a template reading the user does.
    const userLabel = (user) => fieldOf(user, "email");

    const registeredProps = () =>
      fieldOf(ComponentRegistry.getComponentStruct(CID), "props");

    // As the last render left a target that the render for the new user doesn't reach.
    const putTarget = (currentUserOpts, module = "MyApp.UserReader") => {
      defineComponent(module, {
        derived: [
          derivedEntry("label", Type.atom("any"), ["current_user"], userLabel),
        ],
        props: [
          declaration("current_user", currentUserOpts),
          declaration("title"),
        ],
      });

      ComponentRegistry.putEntry(
        CID,
        Type.map([
          [Type.atom("module"), Type.alias(module)],
          [Type.atom("struct"), Type.componentStruct({})],
        ]),
      );

      ComponentRegistry.putComponentProps(
        CID,
        Type.map([
          [Type.atom("cid"), CID],
          [Type.atom("current_user"), previousUser],
          [Type.atom("title"), Type.bitstring("my title")],
        ]),
      );
    };

    beforeEach(() => {
      globalThis.Hologram.sync.model[USER] = {
        attributes: {email: "string", id: "id"},
        relationships: {},
        serverOnly: [],
      };

      globalThis.Hologram.sync.userEntity = USER;
      LocalDatabase.actorKey = "u2";
      LocalDatabase.actorEntityId = "u2";

      LocalDatabase.putRow(USER, {
        email: "bob@example.com",
        email$sort: "bob@example.com",
        id: "u2",
      });
    });

    // LocalDatabase.reset() leaves the acting user alone on purpose.
    afterEach(() => {
      LocalDatabase.actorKey = null;
      LocalDatabase.actorEntityId = null;
    });

    it("is read again for a prop taken from the context", () => {
      putTarget([[Type.atom("from_context"), userKey]]);

      Renderer.refreshSessionUser(CID);

      assert.deepStrictEqual(
        fieldOf(fieldOf(registeredProps(), "current_user"), "email"),
        Type.bitstring("bob@example.com"),
      );
    });

    it("leaves the other props as ready as they were", () => {
      putTarget([[Type.atom("from_context"), userKey]]);

      const unready = Type.map([[Type.atom("title"), Type.boolean(true)]]);

      ComponentRegistry.putComponentProps(CID, registeredProps(), unready);

      Renderer.refreshSessionUser(CID);

      assert.deepStrictEqual(
        ComponentRegistry.getUnready(ComponentRegistry.getComponentStruct(CID)),
        unready,
      );
    });

    it("is nil in such a prop when nobody is signed in", () => {
      LocalDatabase.actorKey = null;
      LocalDatabase.actorEntityId = null;

      putTarget([[Type.atom("from_context"), userKey]]);

      Renderer.refreshSessionUser(CID);

      assert.deepStrictEqual(
        fieldOf(registeredProps(), "current_user"),
        Type.nil(),
      );
    });

    // As a page's module.
    it("leaves the props alone when the module declares none", () => {
      putTarget([], "MyApp.UserPropless");
      delete Interpreter.moduleProxy(Type.alias("MyApp.UserPropless"))[
        "__props__/0"
      ];

      Renderer.refreshSessionUser(CID);

      assert.strictEqual(
        fieldOf(registeredProps(), "current_user"),
        previousUser,
      );
    });

    describe("before an action that follows a user change", () => {
      let actionStruct;

      const execute = () =>
        ActionRunner.execute(
          Type.actionStruct({
            name: Type.atom("my_action"),
            params: Type.map(),
            target: CID,
          }),
        );

      beforeEach(() => {
        actionStruct = null;

        DataLayer.isRenderedForPreviousUser = true;

        sinon.stub(PageRender, "render").callsFake(() => {
          ComponentRegistry.resetCurrentDerived();
          throw new Error("boom");
        });

        sinon.stub(console, "log");
      });

      afterEach(() => {
        DataLayer.isRenderedForPreviousUser = false;
        sinon.restore();
      });

      const putActionTarget = () => {
        putTarget([[Type.atom("from_context"), userKey]], "MyApp.UserActor");

        defineFunction("MyApp.UserActor", "action", 3, (_n, _p, struct) => {
          actionStruct = struct;

          return struct;
        });

        ComponentRegistry.markForPreviousUser();
      };

      it("hands the action the new user", () => {
        putActionTarget();

        assert.throws(execute, "boom");

        assert.deepStrictEqual(
          fieldOf(
            fieldOf(fieldOf(actionStruct, "props"), "current_user"),
            "email",
          ),
          Type.bitstring("bob@example.com"),
        );
      });

      it("computes the derived fields from the new user", () => {
        putActionTarget();

        assert.throws(execute, "boom");

        assert.deepStrictEqual(
          fieldOf(fieldOf(actionStruct, "derived"), "label"),
          Type.bitstring("bob@example.com"),
        );
      });

      it("runs the action when a derived field can't be computed for the new user", () => {
        LocalDatabase.actorKey = null;
        LocalDatabase.actorEntityId = null;

        putActionTarget();

        const derived = Type.map([
          [Type.atom("label"), Type.bitstring("my label")],
        ]);
        ComponentRegistry.putComponentDerived(CID, derived);

        assert.throws(execute, "boom");

        assert.deepStrictEqual(
          fieldOf(fieldOf(actionStruct, "props"), "current_user"),
          Type.nil(),
        );

        // Not the previous user's.
        assert.deepStrictEqual(fieldOf(actionStruct, "derived"), Type.map());
      });

      // Its props are the ones that render used, say from a component that overrides the context.
      it("leaves the props alone when the render finished with the target", () => {
        putActionTarget();

        PageRender.render.callsFake(() => {
          ComponentRegistry.unmarkForPreviousUser(CID);
          ComponentRegistry.putComponentDerived(CID, Type.map());
          throw new Error("boom");
        });

        assert.throws(execute, "boom");

        assert.strictEqual(
          fieldOf(fieldOf(actionStruct, "props"), "current_user"),
          previousUser,
        );
      });

      it("leaves the props alone when the page is rendered for the user the tab holds", () => {
        DataLayer.isRenderedForPreviousUser = false;

        putActionTarget();
        ComponentRegistry.unmarkForPreviousUser(CID);

        assert.throws(execute, "boom");

        assert.strictEqual(
          fieldOf(fieldOf(actionStruct, "props"), "current_user"),
          previousUser,
        );
      });

      it("raises a derived field's error when the render finished with the target", () => {
        LocalDatabase.actorKey = null;
        LocalDatabase.actorEntityId = null;

        putActionTarget();
        Renderer.refreshSessionUser(CID);

        PageRender.render.callsFake(() => {
          DataLayer.isRenderedForPreviousUser = false;
          ComponentRegistry.unmarkForPreviousUser(CID);
        });

        assert.throws(execute);
        assert.isNull(actionStruct);
      });

      describe("when the render didn't raise, and the target left the page", () => {
        beforeEach(() => {
          PageRender.render.callsFake(() => {
            ComponentRegistry.resetCurrentDerived();
            DataLayer.isRenderedForPreviousUser = false;
          });

          putActionTarget();
        });

        it("hands the action the new user", () => {
          execute();

          assert.deepStrictEqual(
            fieldOf(
              fieldOf(fieldOf(actionStruct, "props"), "current_user"),
              "email",
            ),
            Type.bitstring("bob@example.com"),
          );
        });

        it("hands a later action the user as the row stands then", () => {
          execute();

          LocalDatabase.putRow(USER, {
            email: "bobby@example.com",
            email$sort: "bobby@example.com",
            id: "u2",
          });

          execute();

          assert.deepStrictEqual(
            fieldOf(fieldOf(actionStruct, "derived"), "label"),
            Type.bitstring("bobby@example.com"),
          );
        });

        it("runs the action when a derived field can't be computed for the new user", () => {
          LocalDatabase.actorKey = null;
          LocalDatabase.actorEntityId = null;

          execute();

          assert.deepStrictEqual(
            fieldOf(fieldOf(actionStruct, "props"), "current_user"),
            Type.nil(),
          );

          assert.deepStrictEqual(fieldOf(actionStruct, "derived"), Type.map());
        });
      });
    });

    it("leaves the other props alone", () => {
      putTarget([[Type.atom("from_context"), userKey]]);

      Renderer.refreshSessionUser(CID);

      assert.deepStrictEqual(
        fieldOf(registeredProps(), "title"),
        Type.bitstring("my title"),
      );
    });

    it("leaves a prop the parent's template set alone", () => {
      // A module of its own, since the prop declarations are cached by module.
      putTarget([], "MyApp.UserTaker");

      Renderer.refreshSessionUser(CID);

      assert.strictEqual(
        fieldOf(registeredProps(), "current_user"),
        previousUser,
      );
    });

    it("leaves the props alone when the model holds no user entity type", () => {
      globalThis.Hologram.sync.userEntity = null;

      putTarget([[Type.atom("from_context"), userKey]]);

      Renderer.refreshSessionUser(CID);

      assert.strictEqual(
        fieldOf(registeredProps(), "current_user"),
        previousUser,
      );
    });
  });

  // Client-only, with no Elixir counterpart, since the server does nothing in this function.
  describe("Hologram.dispatch_action/3", () => {
    const scheduleAction = () =>
      Elixir_Hologram["schedule_action/1"](
        Type.actionStruct({name: Type.atom("my_action"), target: CID}),
      );

    const assertRefused = (node, place) =>
      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        `can't call Hologram.dispatch_action/3 in ${place}. Call it in an action, in a process or in a callback JavaScript calls. In init/2, use put_action/3 instead.`,
      );

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
      ERTS.pageOrigin = () => ({epoch: 1, actorKeyChanges: 0});
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
      ERTS.pageOrigin = null;
    });

    it("raises in a derived field", () => {
      defineComponent("MyApp.DispatchingField", {
        derived: [derivedEntry("value", Type.atom("any"), [], scheduleAction)],
      });

      assertRefused(
        componentNode("MyApp.DispatchingField"),
        "derived field :value in MyApp.DispatchingField",
      );
    });

    it("raises in init/2", () => {
      defineComponent("MyApp.DispatchingInit", {init: scheduleAction});

      assertRefused(
        statefulNode("MyApp.DispatchingInit"),
        "MyApp.DispatchingInit.init/2",
      );
    });

    it("raises in a template", () => {
      defineComponent("MyApp.DispatchingTemplate", {template: scheduleAction});

      assertRefused(
        componentNode("MyApp.DispatchingTemplate"),
        "the template of MyApp.DispatchingTemplate",
      );
    });
  });

  // Client-only, with no Elixir counterpart - nothing on the server waits. Code here calls a
  // function that awaits a task when it returns a promise.
  describe("code that can't wait", () => {
    it("raises on a derived field whose function waits", () => {
      defineComponent("MyApp.WaitingField", {
        derived: [
          derivedEntry("value", Type.atom("any"), [], async () =>
            Type.integer(1),
          ),
        ],
      });

      assertBoxedError(
        () => render(componentNode("MyApp.WaitingField")),
        "Hologram.MisuseError",
        buildCantWaitErrorMsg(
          "derived field :value in MyApp.WaitingField",
          "a derived field can't wait for it",
        ),
      );
    });

    it("raises on a __derived__/0 that waits", () => {
      defineComponent("MyApp.WaitingDerived", {});

      // The __derived__/0 of a module with a field whose function awaits is itself a function that
      // waits, since it holds a capture of the field's function.
      defineFunction("MyApp.WaitingDerived", "__derived__", 0, async () =>
        Type.list(),
      );

      assertBoxedError(
        () => render(componentNode("MyApp.WaitingDerived")),
        "Hologram.MisuseError",
        buildCantWaitErrorMsg(
          "a derived field in MyApp.WaitingDerived",
          "a derived field can't wait for it",
        ),
      );
    });

    it("raises on an init/2 that waits", () => {
      defineComponent("MyApp.WaitingInit", {
        init: async (_props, component) => component,
      });

      assertBoxedError(
        () => render(statefulNode("MyApp.WaitingInit")),
        "Hologram.MisuseError",
        buildCantWaitErrorMsg(
          "MyApp.WaitingInit.init/2",
          "init/2 can't wait for it",
        ),
      );
    });

    it("raises on a template that waits", () => {
      defineComponent("MyApp.WaitingTemplate", {
        template: async (_vars) => Type.list(),
      });

      assertBoxedError(
        () => render(componentNode("MyApp.WaitingTemplate")),
        "Hologram.MisuseError",
        buildCantWaitErrorMsg(
          "the template of MyApp.WaitingTemplate",
          "a template can't wait for it",
        ),
      );
    });

    it("raises on a template/0 that waits", () => {
      defineComponent("MyApp.WaitingTemplateFunction", {});

      // The template/0 of a template that awaits is itself a function that waits.
      defineFunctionFixture(
        "MyApp.WaitingTemplateFunction",
        "template",
        0,
        "public",
        [
          {
            params: (_context) => [],
            guards: [],
            body: async (moduleContext) =>
              clauseFunFixture(
                1,
                [
                  {
                    params: (_context) => [Type.variablePattern("vars")],
                    guards: [],
                    body: async (_context) => Type.list(),
                  },
                ],
                moduleContext,
              ),
          },
        ],
      );

      assertBoxedError(
        () => render(componentNode("MyApp.WaitingTemplateFunction")),
        "Hologram.MisuseError",
        buildCantWaitErrorMsg(
          "the template of MyApp.WaitingTemplateFunction",
          "a template can't wait for it",
        ),
      );
    });

    describe("in compiled code", () => {
      const awaitAction = "await a task with Task.await/1";
      const messageAction = "wait for a message";

      let task;

      // What compiled code that can't pause runs for Task.await/1 and for a receive.
      const awaitTask = () => Scheduler.callEntry(Scheduler.awaitTask, [task]);

      const waitForMessage = () => Scheduler.waitForMessage(null);

      const defineDerived = (moduleName, body) =>
        defineComponent(moduleName, {
          derived: [derivedEntry("value", Type.atom("any"), [], body)],
        });

      const assertCantWaitIn = (place, node, action = awaitAction) =>
        assertBoxedError(
          () => render(node),
          "Hologram.MisuseError",
          buildCantWaitHereErrorMsg(action, place),
        );

      beforeEach(() => {
        ERTS.scheduler = Scheduler;
        globalThis.Elixir_Task = {...Elixir_Task};
        task = ERTS.registerPromise(Promise.resolve(42));
      });

      afterEach(() => {
        ERTS.promiseRegistry.clear();
        ERTS.scheduler = null;
        delete globalThis.Elixir_Task;
      });

      it("raises an error that names the derived field", () => {
        defineDerived("MyApp.AwaitingField", awaitTask);

        assertCantWaitIn(
          "derived field :value in MyApp.AwaitingField",
          componentNode("MyApp.AwaitingField"),
        );

        defineDerived("MyApp.ReceivingField", waitForMessage);

        assertCantWaitIn(
          "derived field :value in MyApp.ReceivingField",
          componentNode("MyApp.ReceivingField"),
          messageAction,
        );
      });

      it("raises an error that names init/2", () => {
        const place = "MyApp.AwaitingInit.init/2";

        defineComponent("MyApp.AwaitingInit", {init: awaitTask});
        assertCantWaitIn(place, statefulNode("MyApp.AwaitingInit"));

        defineComponent("MyApp.AwaitingInit", {init: waitForMessage});

        assertCantWaitIn(
          place,
          statefulNode("MyApp.AwaitingInit"),
          messageAction,
        );
      });

      it("raises an error that names the template", () => {
        const place = "the template of MyApp.AwaitingTemplate";

        defineComponent("MyApp.AwaitingTemplate", {template: awaitTask});
        assertCantWaitIn(place, componentNode("MyApp.AwaitingTemplate"));

        defineComponent("MyApp.AwaitingTemplate", {template: waitForMessage});

        assertCantWaitIn(
          place,
          componentNode("MyApp.AwaitingTemplate"),
          messageAction,
        );
      });

      it("keeps the task, which can still be awaited", async () => {
        defineComponent("MyApp.AwaitingTemplate", {template: awaitTask});

        assertCantWaitIn(
          "the template of MyApp.AwaitingTemplate",
          componentNode("MyApp.AwaitingTemplate"),
        );

        const awaiter = Object.assign(() => assert.fail(), {
          entry: Scheduler.awaitTask,
        });

        assert.deepStrictEqual(
          await Scheduler.start(awaiter, [task]),
          Type.integer(42),
        );
      });

      it("raises nothing for a branch that never runs", () => {
        const unless = (isWaiting, result) => () =>
          isWaiting ? awaitTask() : result;

        defineComponent("MyApp.NotAwaiting", {
          derived: [
            derivedEntry(
              "value",
              Type.atom("any"),
              [],
              unless(false, Type.integer(7)),
            ),
          ],
          init: (_props, component) => unless(false, component)(),
          template: unless(false, Type.list()),
        });

        render(statefulNode("MyApp.NotAwaiting"));

        assert.deepStrictEqual(renderedVar("value"), Type.integer(7));
      });
    });
  });
});
