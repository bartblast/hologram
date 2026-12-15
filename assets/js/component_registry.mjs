"use strict";

import Type from "./type.mjs";

export default class ComponentRegistry {
  static entries = Type.map();

  // The cids whose derived fields were computed after both the last render began and their
  // struct last changed, keyed by encoded cid. A render computes them again for every component it
  // reaches, but the registry keeps a component that left the page, and a render that no longer
  // reaches it leaves its derived fields older than its state after an action, or than the rows
  // they read.
  static currentDerivedCids = new Set();

  // The cids no render finished with since the tab last moved to another user, keyed by encoded cid,
  // so their props can be the previous user's. A component that left the page before the move stays
  // in.
  static previousUserCids = new Set();

  static clear() {
    ComponentRegistry.entries = Type.map();
    ComponentRegistry.currentDerivedCids = new Set();
    ComponentRegistry.previousUserCids = new Set();
  }

  // The struct holds no derived fields until they are computed again, so reading one raises. The
  // names of the props that aren't ready stay, since the struct still holds those props.
  static clearComponentDerived(cid) {
    const componentStruct = ComponentRegistry.getComponentStruct(cid);
    const props = Type.mapGet(componentStruct, Type.atom("props"));

    const propNames = Type.mapEntries(
      ComponentRegistry.getUnready(componentStruct),
    ).filter(([name]) => Type.mapHas(props, name));

    ComponentRegistry.putComponentDerived(cid, Type.map(), Type.map(propNames));

    ComponentRegistry.currentDerivedCids.delete(Type.encodeMapKey(cid));
  }

  static clearNextAction(cid) {
    ComponentRegistry.#updateStruct(cid, (componentStruct) =>
      Type.mapPut(componentStruct, Type.atom("next_action"), Type.nil()),
    );
  }

  // null instead of boxed nil is returned by default on purpose, because the function is not used by transpiled code.
  // Deps: [:maps.get/2]
  static getComponentEmittedContext(cid) {
    const componentStruct = ComponentRegistry.getComponentStruct(cid);

    return componentStruct
      ? Erlang_Maps["get/2"](Type.atom("emitted_context"), componentStruct)
      : null;
  }

  // null instead of boxed nil is returned by default on purpose, because the function is not used by transpiled code.
  // Deps: [:maps.get/3]
  static getComponentModule(cid) {
    const entry = ComponentRegistry.getEntry(cid);

    return entry
      ? Erlang_Maps["get/3"](Type.atom("module"), entry, null)
      : null;
  }

  // null instead of boxed nil is returned by default on purpose, because the function is not used by transpiled code.
  // Deps: [:maps.get/2]
  static getComponentState(cid) {
    const componentStruct = ComponentRegistry.getComponentStruct(cid);

    return componentStruct
      ? Erlang_Maps["get/2"](Type.atom("state"), componentStruct)
      : null;
  }

  // null instead of boxed nil is returned by default on purpose, because the function is not used by transpiled code.
  // Deps: [:maps.get/3]
  static getComponentStruct(cid) {
    const entry = ComponentRegistry.getEntry(cid);

    return entry
      ? Erlang_Maps["get/3"](Type.atom("struct"), entry, null)
      : null;
  }

  // null instead of boxed nil is returned by default on purpose, because the function is not used by transpiled code.
  // Deps: [:maps.get/3]
  static getEntry(cid) {
    return Erlang_Maps["get/3"](cid, ComponentRegistry.entries, null);
  }

  // The map of the names of the props and fields of the given struct that aren't ready, empty when
  // all are. A struct in a page snapshot that an earlier build saved can have no __meta__ field.
  static getUnready(componentStruct) {
    const meta = Type.mapGet(componentStruct, Type.atom("__meta__"));

    return meta === undefined
      ? Type.map()
      : Type.mapGet(meta, Type.atom("unready"));
  }

  // Deps: [:maps.is_key/2]
  static isCidRegistered(cid) {
    return Type.isTrue(Erlang_Maps["is_key/2"](cid, ComponentRegistry.entries));
  }

  static isDerivedCurrent(cid) {
    return ComponentRegistry.currentDerivedCids.has(Type.encodeMapKey(cid));
  }

  // Whether no render finished with the component since the tab last moved to another user.
  static isForPreviousUser(cid) {
    return ComponentRegistry.previousUserCids.has(Type.encodeMapKey(cid));
  }

  // Called when the tab moves to another user: every component's props can be the previous user's
  // until a render finishes with it.
  static markForPreviousUser() {
    ComponentRegistry.previousUserCids = new Set(
      Type.mapKeys(ComponentRegistry.entries).map((cid) =>
        Type.encodeMapKey(cid),
      ),
    );
  }

  // The entries come from the server or a page snapshot, so no render since they were loaded
  // computed their derived fields. Their props are taken as those of the user the tab holds, unless
  // the caller marks them again, when the tab moved and no page has rendered since.
  static populate(entries) {
    ComponentRegistry.entries = entries;
    ComponentRegistry.currentDerivedCids = new Set();
    ComponentRegistry.previousUserCids = new Set();
  }

  // With the names of the props and fields that aren't ready, as the map
  // Hologram.Component.ready?/2 reads, empty when every prop and field is ready.
  static putComponentDerived(cid, derived, unready = Type.map()) {
    ComponentRegistry.#updateStruct(cid, (componentStruct) =>
      ComponentRegistry.#putUnready(
        Type.mapPut(componentStruct, Type.atom("derived"), derived),
        unready,
      ),
    );

    ComponentRegistry.currentDerivedCids.add(Type.encodeMapKey(cid));
  }

  static putComponentEmittedContext(cid, emittedContext) {
    ComponentRegistry.#updateStruct(cid, (componentStruct) =>
      Type.mapPut(
        componentStruct,
        Type.atom("emitted_context"),
        emittedContext,
      ),
    );
  }

  // With the names of the props that aren't ready (see putComponentDerived), so that a render which
  // raises before it computes the derived fields doesn't leave the names of earlier props. The names
  // of derived fields stay, since the struct still holds their earlier values.
  static putComponentProps(cid, props, unready = Type.map()) {
    ComponentRegistry.#updateStruct(cid, (componentStruct) => {
      const earlierProps = Type.mapGet(componentStruct, Type.atom("props"));
      const earlierUnready = ComponentRegistry.getUnready(componentStruct);

      const fieldNames = Type.mapEntries(earlierUnready).filter(
        ([name]) =>
          !Type.mapHas(earlierProps, name) && !Type.mapHas(props, name),
      );

      const newUnready =
        fieldNames.length === 0
          ? unready
          : Type.map([...fieldNames, ...Type.mapEntries(unready)]);

      return ComponentRegistry.#putUnready(
        Type.mapPut(componentStruct, Type.atom("props"), props),
        newUnready,
      );
    });
  }

  // The struct's derived fields were computed from the state it had before, so they are no
  // longer current (see isDerivedCurrent).
  //
  // An action passes the struct it started with as started. When something else wrote to the
  // registry while the action ran, say a render that put new props or derived fields while an async
  // action waited, only the fields the action changed against started are put into the registry's
  // struct, and the fields it removed are removed from it, so the other writes stay. Otherwise the
  // given struct itself is stored.
  static putComponentStruct(cid, componentStruct, started = null) {
    ComponentRegistry.#updateStruct(cid, (currentStruct) => {
      if (started === null || currentStruct === started) {
        return componentStruct;
      }

      let newStruct = currentStruct;

      for (const [key, value] of Type.mapEntries(componentStruct)) {
        if (value !== Type.mapGet(started, key)) {
          newStruct = Type.mapPut(newStruct, key, value);
        }
      }

      for (const key of Type.mapKeys(started)) {
        if (!Type.mapHas(componentStruct, key)) {
          newStruct = Type.mapDelete(newStruct, key);
        }
      }

      return newStruct;
    });

    ComponentRegistry.currentDerivedCids.delete(Type.encodeMapKey(cid));
  }

  // A render computes every derived field it reaches again, from the rows as they stand when it
  // begins.
  static resetCurrentDerived() {
    ComponentRegistry.currentDerivedCids = new Set();
  }

  // Called by a render once it computed the component's derived fields.
  static unmarkForPreviousUser(cid) {
    if (ComponentRegistry.previousUserCids.size > 0) {
      ComponentRegistry.previousUserCids.delete(Type.encodeMapKey(cid));
    }
  }

  static putEntry(cid, entry) {
    ComponentRegistry.entries = Type.mapPut(
      ComponentRegistry.entries,
      cid,
      entry,
    );
  }

  // Returns the struct with a new metadata struct that holds the given names, adding the __meta__
  // field to a struct that has none (see getUnready).
  static #putUnready(componentStruct, unready) {
    return Type.mapPut(
      componentStruct,
      Type.atom("__meta__"),
      Type.componentMetadataStruct({unready}),
    );
  }

  // Builds the entry's new struct with fun, then a new entry and new entries holding it. Structs
  // taken from the registry earlier keep their fields.
  static #updateStruct(cid, fun) {
    const entry = Type.mapGet(ComponentRegistry.entries, cid);
    const componentStruct = Type.mapGet(entry, Type.atom("struct"));

    ComponentRegistry.putEntry(
      cid,
      Type.mapPut(entry, Type.atom("struct"), fun(componentStruct)),
    );
  }
}
