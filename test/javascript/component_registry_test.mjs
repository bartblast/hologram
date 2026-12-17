"use strict";

import {
  assert,
  defineRuntimeGlobals,
  initComponentRegistryEntry,
} from "./support/helpers.mjs";

import ComponentRegistry from "../../assets/js/component_registry.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

const cid1 = Type.bitstring("my_component_1");
const cid2 = Type.bitstring("my_component_2");
const cid3 = Type.bitstring("my_component_3");
const cid4 = Type.bitstring("my_component_4");

const module1 = Type.alias("MyModule1");
const module2 = Type.alias("MyModule2");
const module3 = Type.alias("MyModule3");

const emittedContext1 = Type.map([
  [Type.atom("context_1a"), Type.integer(11)],
  [Type.atom("context_1b"), Type.integer(12)],
]);

const emittedContext2 = Type.map([
  [Type.atom("context_2a"), Type.integer(21)],
  [Type.atom("context_2b"), Type.integer(22)],
]);

const emittedContext3 = Type.map([
  [Type.atom("context_3a"), Type.integer(31)],
  [Type.atom("context_3b"), Type.integer(32)],
]);

const state1 = Type.map([
  [Type.atom("state_1a"), Type.integer(101)],
  [Type.atom("state_1b"), Type.integer(102)],
]);

const state2 = Type.map([
  [Type.atom("state_2a"), Type.integer(201)],
  [Type.atom("state_2b"), Type.integer(202)],
]);

const state3 = Type.map([
  [Type.atom("state_3a"), Type.integer(301)],
  [Type.atom("state_3b"), Type.integer(302)],
]);

const struct1 = Type.componentStruct({
  emittedContext: emittedContext1,
  state: state1,
});

const struct2 = Type.componentStruct({
  emittedContext: emittedContext2,
  state: state2,
});

const struct3 = Type.componentStruct({
  emittedContext: emittedContext3,
  state: state3,
});

const entry1 = Type.map([
  [Type.atom("module"), module1],
  [Type.atom("struct"), struct1],
]);

const entry2 = Type.map([
  [Type.atom("module"), module2],
  [Type.atom("struct"), struct2],
]);

const entry3 = Type.map([
  [Type.atom("module"), module3],
  [Type.atom("struct"), struct3],
]);

describe("ComponentRegistry", () => {
  beforeEach(() => {
    ComponentRegistry.clear();

    ComponentRegistry.entries = Type.map([
      [cid1, entry1],
      [cid2, entry2],
    ]);
  });

  it("clear()", () => {
    assert.deepStrictEqual(
      ComponentRegistry.entries,
      Type.map([
        [cid1, entry1],
        [cid2, entry2],
      ]),
    );

    ComponentRegistry.clear();

    assert.deepStrictEqual(ComponentRegistry.entries, Type.map());
  });

  it("clear() drops the current derived fields marks", () => {
    initComponentRegistryEntry(cid4);
    ComponentRegistry.putComponentDerived(cid4, Type.map());
    ComponentRegistry.clear();

    assert.isFalse(ComponentRegistry.isDerivedCurrent(cid4));
  });

  describe("clearComponentDerived()", () => {
    beforeEach(() => {
      initComponentRegistryEntry(cid4);

      ComponentRegistry.putComponentDerived(
        cid4,
        Type.map([[Type.atom("double"), Type.integer(2)]]),
      );

      ComponentRegistry.clearComponentDerived(cid4);
    });

    it("leaves the struct with no derived fields", () => {
      assert.deepStrictEqual(
        Erlang_Maps["get/2"](
          Type.atom("derived"),
          ComponentRegistry.getComponentStruct(cid4),
        ),
        Type.map(),
      );
    });

    it("leaves the derived fields not current", () => {
      assert.isFalse(ComponentRegistry.isDerivedCurrent(cid4));
    });

    it("keeps the names of the props that aren't ready, and drops those of the fields", () => {
      const propNames = Type.map([[Type.atom("items"), Type.boolean(true)]]);

      ComponentRegistry.putComponentProps(
        cid4,
        Type.map([[Type.atom("items"), Type.list()]]),
        propNames,
      );

      ComponentRegistry.putComponentDerived(
        cid4,
        Type.map([[Type.atom("double"), Type.integer(2)]]),
        Type.map([
          [Type.atom("items"), Type.boolean(true)],
          [Type.atom("double"), Type.boolean(true)],
        ]),
      );

      ComponentRegistry.clearComponentDerived(cid4);

      assert.deepStrictEqual(
        ComponentRegistry.getUnready(
          ComponentRegistry.getComponentStruct(cid4),
        ),
        propNames,
      );
    });
  });

  describe("clearNextAction()", () => {
    it("clears next_action from the component struct in the registry", () => {
      const action = Type.actionStruct({
        name: Type.atom("my_action"),
        params: Type.map(),
        target: Type.bitstring("my_target"),
      });

      const struct = Type.componentStruct({nextAction: action});

      const entry = Type.map([
        [Type.atom("module"), Type.alias("MyModule")],
        [Type.atom("struct"), struct],
      ]);

      ComponentRegistry.entries = Type.map([[cid3, entry]]);

      ComponentRegistry.clearNextAction(cid3);

      const updatedStruct = ComponentRegistry.getComponentStruct(cid3);

      assert.deepStrictEqual(
        Erlang_Maps["get/2"](Type.atom("next_action"), updatedStruct),
        Type.nil(),
      );
    });

    it("leaves a struct taken from the registry before with its old fields", () => {
      const action = Type.actionStruct({
        name: Type.atom("my_action"),
        params: Type.map(),
        target: Type.bitstring("my_target"),
      });

      const struct = Type.componentStruct({nextAction: action});

      ComponentRegistry.entries = Type.map([
        [
          cid3,
          Type.map([
            [Type.atom("module"), module3],
            [Type.atom("struct"), struct],
          ]),
        ],
      ]);

      ComponentRegistry.clearNextAction(cid3);

      assert.strictEqual(Type.mapGet(struct, Type.atom("next_action")), action);
    });
  });

  describe("getComponentEmittedContext()", () => {
    it("entry exists", () => {
      const result = ComponentRegistry.getComponentEmittedContext(cid2);
      assert.deepStrictEqual(result, emittedContext2);
    });

    it("entry doesn't exist", () => {
      const result = ComponentRegistry.getComponentEmittedContext(cid3);
      assert.isNull(result);
    });
  });

  describe("getComponentModule()", () => {
    it("entry exists", () => {
      const result = ComponentRegistry.getComponentModule(cid2);
      assert.equal(result, module2);
    });

    it("entry doesn't exist", () => {
      const result = ComponentRegistry.getComponentModule(cid3);
      assert.isNull(result);
    });
  });

  describe("getComponentState()", () => {
    it("entry exists", () => {
      const result = ComponentRegistry.getComponentState(cid2);
      assert.deepStrictEqual(result, state2);
    });

    it("entry doesn't exist", () => {
      const result = ComponentRegistry.getComponentState(cid3);
      assert.isNull(result);
    });
  });

  describe("getComponentStruct()", () => {
    it("entry exists", () => {
      const result = ComponentRegistry.getComponentStruct(cid2);
      assert.equal(result, struct2);
    });

    it("entry doesn't exist", () => {
      const result = ComponentRegistry.getComponentStruct(cid3);
      assert.isNull(result);
    });
  });

  describe("getEntry()", () => {
    it("entry exists", () => {
      const result = ComponentRegistry.getEntry(cid2);
      assert.equal(result, entry2);
    });

    it("entry doesn't exist", () => {
      const result = ComponentRegistry.getEntry(cid3);
      assert.isNull(result);
    });
  });

  describe("getUnready()", () => {
    it("gets the map of the names that aren't ready", () => {
      const unready = Type.map([[Type.atom("a"), Type.boolean(true)]]);

      const componentStruct = Type.componentStruct({
        meta: Type.componentMetadataStruct({unready}),
      });

      assert.deepStrictEqual(
        ComponentRegistry.getUnready(componentStruct),
        unready,
      );
    });

    it("gets an empty map for a struct saved by a build that had no metadata struct", () => {
      const componentStruct = Type.mapDelete(
        Type.componentStruct(),
        Type.atom("__meta__"),
      );

      assert.deepStrictEqual(
        ComponentRegistry.getUnready(componentStruct),
        Type.map(),
      );
    });
  });

  describe("isCidRegistered()", () => {
    it("is registered", () => {
      assert.isTrue(ComponentRegistry.isCidRegistered(cid2));
    });

    it("is not registered", () => {
      assert.isFalse(ComponentRegistry.isCidRegistered(cid3));
    });
  });

  describe("isDerivedCurrent()", () => {
    // A fresh entry rather than a module-level one, since the tests put structs under the cid.
    beforeEach(() => {
      initComponentRegistryEntry(cid4);
    });

    it("is not current for an entry nothing computed the fields of", () => {
      assert.isFalse(ComponentRegistry.isDerivedCurrent(cid4));
    });

    it("is current once derived fields were put", () => {
      ComponentRegistry.putComponentDerived(cid4, Type.map());

      assert.isTrue(ComponentRegistry.isDerivedCurrent(cid4));
    });

    it("is not current once a struct was put after the derived fields", () => {
      ComponentRegistry.putComponentDerived(cid4, Type.map());
      ComponentRegistry.putComponentStruct(cid4, Type.componentStruct());

      assert.isFalse(ComponentRegistry.isDerivedCurrent(cid4));
    });

    it("leaves other cids alone", () => {
      ComponentRegistry.putComponentDerived(cid4, Type.map());

      assert.isFalse(ComponentRegistry.isDerivedCurrent(cid1));
    });
  });

  describe("isForPreviousUser()", () => {
    beforeEach(() => {
      initComponentRegistryEntry(cid4);
    });

    it("is false until the tab moves to another user", () => {
      assert.isFalse(ComponentRegistry.isForPreviousUser(cid4));
    });

    it("is true for every entry once the tab moved to another user", () => {
      initComponentRegistryEntry(cid1);

      ComponentRegistry.markForPreviousUser();

      assert.isTrue(ComponentRegistry.isForPreviousUser(cid1));
      assert.isTrue(ComponentRegistry.isForPreviousUser(cid4));
    });

    it("is false for an entry put after the move", () => {
      const newCid = Type.bitstring("my_component_5");

      ComponentRegistry.markForPreviousUser();
      initComponentRegistryEntry(newCid);

      assert.isFalse(ComponentRegistry.isForPreviousUser(newCid));
    });

    it("is false once the entry is unmarked, leaving the others alone", () => {
      initComponentRegistryEntry(cid1);

      ComponentRegistry.markForPreviousUser();
      ComponentRegistry.unmarkForPreviousUser(cid4);

      assert.isFalse(ComponentRegistry.isForPreviousUser(cid4));
      assert.isTrue(ComponentRegistry.isForPreviousUser(cid1));
    });

    it("is false once the registry is cleared", () => {
      ComponentRegistry.markForPreviousUser();
      ComponentRegistry.clear();

      assert.isFalse(ComponentRegistry.isForPreviousUser(cid4));
    });

    it("is false once the registry is populated", () => {
      ComponentRegistry.markForPreviousUser();
      ComponentRegistry.populate(ComponentRegistry.entries);

      assert.isFalse(ComponentRegistry.isForPreviousUser(cid4));
    });
  });

  it("populate()", () => {
    ComponentRegistry.populate("dummyentries");
    assert.equal(ComponentRegistry.entries, "dummyentries");
  });

  it("populate() drops the current derived fields marks", () => {
    initComponentRegistryEntry(cid4);
    ComponentRegistry.putComponentDerived(cid4, Type.map());
    ComponentRegistry.populate(ComponentRegistry.entries);

    assert.isFalse(ComponentRegistry.isDerivedCurrent(cid4));
  });

  it("putEntry()", () => {
    ComponentRegistry.putEntry(cid3, entry3);

    assert.deepStrictEqual(
      ComponentRegistry.entries,
      Type.map([
        [cid1, entry1],
        [cid2, entry2],
        [cid3, entry3],
      ]),
    );
  });

  describe("putComponentDerived()", () => {
    const newDerived = Type.map([[Type.atom("double"), Type.integer(2)]]);

    it("overwrites the derived fields, leaving the struct's other fields alone", () => {
      ComponentRegistry.entries = Type.map([
        [
          cid3,
          Type.map([
            [Type.atom("module"), module3],
            [
              Type.atom("struct"),
              Type.componentStruct({
                emittedContext: emittedContext3,
                state: state3,
              }),
            ],
          ]),
        ],
      ]);

      ComponentRegistry.putComponentDerived(cid3, newDerived);

      assert.deepStrictEqual(
        ComponentRegistry.entries,
        Type.map([
          [
            cid3,
            Type.map([
              [Type.atom("module"), module3],
              [
                Type.atom("struct"),
                Type.componentStruct({
                  derived: newDerived,
                  emittedContext: emittedContext3,
                  state: state3,
                }),
              ],
            ]),
          ],
        ]),
      );
    });

    it("puts the map of the fields that aren't ready, and drops it once all are ready", () => {
      const unready = Type.map([[Type.atom("double"), Type.boolean(true)]]);

      ComponentRegistry.entries = Type.map([
        [
          cid3,
          Type.map([
            [Type.atom("module"), module3],
            [Type.atom("struct"), Type.componentStruct({state: state3})],
          ]),
        ],
      ]);

      ComponentRegistry.putComponentDerived(cid3, newDerived, unready);

      assert.deepStrictEqual(
        ComponentRegistry.getUnready(
          ComponentRegistry.getComponentStruct(cid3),
        ),
        unready,
      );

      ComponentRegistry.putComponentDerived(cid3, newDerived);

      assert.deepStrictEqual(
        ComponentRegistry.getUnready(
          ComponentRegistry.getComponentStruct(cid3),
        ),
        Type.map(),
      );
    });

    it("leaves the fields of another component sharing the metadata struct ready", () => {
      const meta = Type.componentMetadataStruct();
      const struct1 = Type.componentStruct({meta, state: state3});
      const struct2 = Type.componentStruct({meta, state: state3});

      const entries = [
        [cid3, struct1],
        [cid4, struct2],
      ].map(([cid, struct]) => [
        cid,
        Type.map([
          [Type.atom("module"), module3],
          [Type.atom("struct"), struct],
        ]),
      ]);

      ComponentRegistry.entries = Type.map(entries);

      ComponentRegistry.putComponentDerived(
        cid3,
        newDerived,
        Type.map([[Type.atom("double"), Type.boolean(true)]]),
      );

      assert.deepStrictEqual(
        ComponentRegistry.getUnready(
          ComponentRegistry.getComponentStruct(cid4),
        ),
        Type.map(),
      );

      assert.deepStrictEqual(meta, Type.componentMetadataStruct());
    });

    it("leaves a struct taken from the registry before with its old fields", () => {
      const unready = Type.map([[Type.atom("double"), Type.boolean(true)]]);
      const componentStruct = Type.componentStruct({state: state3});

      ComponentRegistry.entries = Type.map([
        [
          cid3,
          Type.map([
            [Type.atom("module"), module3],
            [Type.atom("struct"), componentStruct],
          ]),
        ],
      ]);

      ComponentRegistry.putComponentDerived(cid3, newDerived, unready);

      assert.deepStrictEqual(
        componentStruct,
        Type.componentStruct({state: state3}),
      );
    });

    it("puts the metadata struct in a struct saved by a build that had none", () => {
      const unready = Type.map([[Type.atom("double"), Type.boolean(true)]]);
      const componentStruct = Type.mapDelete(
        Type.componentStruct({state: state3}),
        Type.atom("__meta__"),
      );

      ComponentRegistry.entries = Type.map([
        [
          cid3,
          Type.map([
            [Type.atom("module"), module3],
            [Type.atom("struct"), componentStruct],
          ]),
        ],
      ]);

      ComponentRegistry.putComponentDerived(cid3, newDerived, unready);

      assert.deepStrictEqual(
        ComponentRegistry.getComponentStruct(cid3),
        Type.componentStruct({
          derived: newDerived,
          meta: Type.componentMetadataStruct({unready}),
          state: state3,
        }),
      );
    });
  });

  describe("putComponentEmittedContext()", () => {
    const newEmittedContext = Type.map([
      [Type.atom("context_b"), Type.integer(2)],
    ]);

    function buildEntry(module, emittedContext, state) {
      return Type.map([
        [Type.atom("module"), module],
        [
          Type.atom("struct"),
          Type.componentStruct({emittedContext: emittedContext, state: state}),
        ],
      ]);
    }

    it("overwrites the emitted context, leaving the struct's other fields alone", () => {
      ComponentRegistry.entries = Type.map([
        [cid3, buildEntry(module3, emittedContext3, state3)],
      ]);

      ComponentRegistry.putComponentEmittedContext(cid3, newEmittedContext);

      assert.deepStrictEqual(
        ComponentRegistry.getEntry(cid3),
        buildEntry(module3, newEmittedContext, state3),
      );
    });

    it("leaves the other components alone", () => {
      ComponentRegistry.entries = Type.map([
        [cid3, buildEntry(module3, emittedContext3, state3)],
        [cid4, buildEntry(module1, emittedContext1, state1)],
      ]);

      ComponentRegistry.putComponentEmittedContext(cid3, newEmittedContext);

      assert.deepStrictEqual(
        ComponentRegistry.getEntry(cid4),
        buildEntry(module1, emittedContext1, state1),
      );
    });

    it("leaves a struct taken from the registry before with its old fields", () => {
      ComponentRegistry.entries = Type.map([
        [cid3, buildEntry(module3, emittedContext3, state3)],
      ]);

      const componentStruct = ComponentRegistry.getComponentStruct(cid3);

      ComponentRegistry.putComponentEmittedContext(cid3, newEmittedContext);

      assert.strictEqual(
        Type.mapGet(componentStruct, Type.atom("emitted_context")),
        emittedContext3,
      );
    });
  });

  describe("putComponentProps()", () => {
    const oldProps = Type.map([[Type.atom("prop_a"), Type.integer(1)]]);
    const newProps = Type.map([[Type.atom("prop_b"), Type.integer(2)]]);

    function buildEntry(module, emittedContext, state) {
      return Type.map([
        [Type.atom("module"), module],
        [
          Type.atom("struct"),
          Type.componentStruct({
            emittedContext: emittedContext,
            props: oldProps,
            state: state,
          }),
        ],
      ]);
    }

    it("overwrites the props, leaving the struct's other fields alone", () => {
      ComponentRegistry.entries = Type.map([
        [cid3, buildEntry(module3, emittedContext3, state3)],
      ]);

      ComponentRegistry.putComponentProps(cid3, newProps);

      assert.deepStrictEqual(
        ComponentRegistry.entries,
        Type.map([
          [
            cid3,
            Type.map([
              [Type.atom("module"), module3],
              [
                Type.atom("struct"),
                Type.componentStruct({
                  emittedContext: emittedContext3,
                  props: newProps,
                  state: state3,
                }),
              ],
            ]),
          ],
        ]),
      );
    });

    it("puts the map of the props that aren't ready in place of the earlier one", () => {
      const unready = Type.map([[Type.atom("prop_b"), Type.boolean(true)]]);

      ComponentRegistry.entries = Type.map([
        [cid3, buildEntry(module3, emittedContext3, state3)],
      ]);

      ComponentRegistry.putComponentProps(cid3, newProps, unready);

      assert.deepStrictEqual(
        ComponentRegistry.getUnready(
          ComponentRegistry.getComponentStruct(cid3),
        ),
        unready,
      );

      ComponentRegistry.putComponentProps(cid3, newProps);

      assert.deepStrictEqual(
        ComponentRegistry.getUnready(
          ComponentRegistry.getComponentStruct(cid3),
        ),
        Type.map(),
      );
    });

    it("puts the metadata struct in a struct saved by a build that had none", () => {
      const builtEntry = buildEntry(module3, emittedContext3, state3);

      const entry = Type.mapPut(
        builtEntry,
        Type.atom("struct"),
        Type.mapDelete(
          Type.mapGet(builtEntry, Type.atom("struct")),
          Type.atom("__meta__"),
        ),
      );

      ComponentRegistry.entries = Type.map([[cid3, entry]]);
      ComponentRegistry.putComponentProps(cid3, newProps);

      assert.deepStrictEqual(
        ComponentRegistry.getComponentStruct(cid3),
        Type.componentStruct({
          emittedContext: emittedContext3,
          props: newProps,
          state: state3,
        }),
      );
    });

    it("keeps the names of derived fields that aren't ready, not those of earlier props", () => {
      ComponentRegistry.entries = Type.map([
        [cid3, buildEntry(module3, emittedContext3, state3)],
      ]);

      ComponentRegistry.putComponentDerived(
        cid3,
        Type.map(),
        Type.map([
          [Type.atom("prop_a"), Type.boolean(true)],
          [Type.atom("field_a"), Type.boolean(true)],
        ]),
      );

      ComponentRegistry.putComponentProps(
        cid3,
        newProps,
        Type.map([[Type.atom("prop_b"), Type.boolean(true)]]),
      );

      assert.deepStrictEqual(
        ComponentRegistry.getUnready(
          ComponentRegistry.getComponentStruct(cid3),
        ),
        Type.map([
          [Type.atom("field_a"), Type.boolean(true)],
          [Type.atom("prop_b"), Type.boolean(true)],
        ]),
      );

      ComponentRegistry.putComponentProps(cid3, newProps);

      assert.deepStrictEqual(
        ComponentRegistry.getUnready(
          ComponentRegistry.getComponentStruct(cid3),
        ),
        Type.map([[Type.atom("field_a"), Type.boolean(true)]]),
      );
    });

    it("leaves the other components alone", () => {
      ComponentRegistry.entries = Type.map([
        [cid3, buildEntry(module3, emittedContext3, state3)],
        [cid4, buildEntry(module1, emittedContext1, state1)],
      ]);

      ComponentRegistry.putComponentProps(cid3, newProps);

      assert.deepStrictEqual(
        ComponentRegistry.getEntry(cid4),
        buildEntry(module1, emittedContext1, state1),
      );
    });

    it("leaves a struct taken from the registry before with its old fields", () => {
      ComponentRegistry.entries = Type.map([
        [cid3, buildEntry(module3, emittedContext3, state3)],
      ]);

      const componentStruct = ComponentRegistry.getComponentStruct(cid3);

      ComponentRegistry.putComponentProps(
        cid3,
        newProps,
        Type.map([[Type.atom("prop_b"), Type.boolean(true)]]),
      );

      assert.deepStrictEqual(
        componentStruct,
        Type.componentStruct({
          emittedContext: emittedContext3,
          props: oldProps,
          state: state3,
        }),
      );
    });
  });

  it("resetCurrentDerived()", () => {
    initComponentRegistryEntry(cid4);
    ComponentRegistry.putComponentDerived(cid4, Type.map());
    ComponentRegistry.resetCurrentDerived();

    assert.isFalse(ComponentRegistry.isDerivedCurrent(cid4));
  });

  describe("putComponentStruct()", () => {
    beforeEach(() => {
      initComponentRegistryEntry(cid4);
    });

    it("puts the given struct itself", () => {
      const componentStruct = Type.componentStruct();
      ComponentRegistry.putComponentStruct(cid4, componentStruct);

      assert.equal(ComponentRegistry.getComponentStruct(cid4), componentStruct);
    });

    it("puts the given struct itself when the registry still holds the struct the action started with", () => {
      const started = ComponentRegistry.getComponentStruct(cid4);
      const componentStruct = Type.componentStruct({state: state3});

      ComponentRegistry.putComponentStruct(cid4, componentStruct, started);

      assert.equal(ComponentRegistry.getComponentStruct(cid4), componentStruct);
    });

    it("puts only the fields the action changed when the registry's struct changed since it started", () => {
      const started = ComponentRegistry.getComponentStruct(cid4);

      const result = Erlang_Maps["put/3"](Type.atom("state"), state3, started);

      const newProps = Type.map([[Type.atom("prop_a"), Type.integer(1)]]);
      const newDerived = Type.map([[Type.atom("double"), Type.integer(2)]]);

      ComponentRegistry.putComponentProps(cid4, newProps);
      ComponentRegistry.putComponentDerived(cid4, newDerived);
      ComponentRegistry.putComponentStruct(cid4, result, started);

      const componentStruct = ComponentRegistry.getComponentStruct(cid4);

      assert.strictEqual(
        Type.mapGet(componentStruct, Type.atom("state")),
        state3,
      );

      assert.strictEqual(
        Type.mapGet(componentStruct, Type.atom("props")),
        newProps,
      );

      assert.strictEqual(
        Type.mapGet(componentStruct, Type.atom("derived")),
        newDerived,
      );
    });

    it("removes the fields the action removed when the registry's struct changed since it started", () => {
      const started = ComponentRegistry.getComponentStruct(cid4);

      const result = Erlang_Maps["remove/2"](
        Type.atom("emitted_context"),
        started,
      );

      const newProps = Type.map([[Type.atom("prop_a"), Type.integer(1)]]);

      ComponentRegistry.putComponentProps(cid4, newProps);
      ComponentRegistry.putComponentStruct(cid4, result, started);

      const componentStruct = ComponentRegistry.getComponentStruct(cid4);

      assert.isFalse(
        Type.mapHas(componentStruct, Type.atom("emitted_context")),
      );

      assert.strictEqual(
        Type.mapGet(componentStruct, Type.atom("props")),
        newProps,
      );
    });

    it("doesn't count a field set again to an equal atom as changed", () => {
      const started = ComponentRegistry.getComponentStruct(cid4);
      const nextAction = Type.atom("my_action");

      const result = Erlang_Maps["put/3"](
        Type.atom("next_action"),
        Type.atom("nil"),
        Erlang_Maps["put/3"](Type.atom("state"), state3, started),
      );

      ComponentRegistry.putComponentStruct(
        cid4,
        Erlang_Maps["put/3"](Type.atom("next_action"), nextAction, started),
      );

      ComponentRegistry.putComponentStruct(cid4, result, started);

      const componentStruct = ComponentRegistry.getComponentStruct(cid4);

      assert.strictEqual(
        Type.mapGet(componentStruct, Type.atom("next_action")),
        nextAction,
      );

      assert.strictEqual(
        Type.mapGet(componentStruct, Type.atom("state")),
        state3,
      );
    });
  });
});
