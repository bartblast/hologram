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

  // Optimized (mutates derived field in-place)
  //
  // The struct holds no derived fields until they are computed again, so reading one raises. The
  // names of the props that aren't ready stay, since the struct still holds those props.
  static clearComponentDerived(cid) {
    const componentStruct = ComponentRegistry.getComponentStruct(cid);
    const props = componentStruct.data["atom(props)"][1];

    const propNames = Object.entries(
      ComponentRegistry.getUnready(componentStruct).data,
    ).filter(([key]) => key in props.data);

    ComponentRegistry.putComponentDerived(
      cid,
      Type.map(),
      Type.map(propNames.map(([_key, nameAndValue]) => nameAndValue)),
    );

    ComponentRegistry.currentDerivedCids.delete(Type.encodeMapKey(cid));
  }

  // Optimized (mutates next_action, next_command and next_page fields in-place)
  static clearInitResult(cid) {
    const entry = ComponentRegistry.entries.data[Type.encodeMapKey(cid)][1];
    const componentStruct = entry.data["atom(struct)"][1];
    componentStruct.data["atom(next_action)"][1] = Type.nil();
    componentStruct.data["atom(next_command)"][1] = Type.nil();
    componentStruct.data["atom(next_page)"][1] = Type.nil();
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
    const meta = componentStruct.data["atom(__meta__)"]?.[1];

    return meta?.data["atom(unready)"][1] ?? Type.map();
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
      Object.keys(ComponentRegistry.entries.data),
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

  // Optimized (mutates derived field in-place)
  //
  // With the names of the props and fields that aren't ready, as the map
  // Hologram.Component.ready?/2 reads, empty when every prop and field is ready.
  static putComponentDerived(cid, derived, unready = Type.map()) {
    const key = Type.encodeMapKey(cid);
    const entry = ComponentRegistry.entries.data[key][1];
    const componentStruct = entry.data["atom(struct)"][1];
    componentStruct.data["atom(derived)"][1] = derived;
    ComponentRegistry.#putUnready(componentStruct, unready);
    ComponentRegistry.currentDerivedCids.add(key);
  }

  // Optimized (mutates emitted_context field in-place)
  static putComponentEmittedContext(cid, emittedContext) {
    const entry = ComponentRegistry.entries.data[Type.encodeMapKey(cid)][1];
    const componentStruct = entry.data["atom(struct)"][1];
    componentStruct.data["atom(emitted_context)"][1] = emittedContext;
  }

  // Optimized (mutates props field in-place)
  //
  // With the names of the props that aren't ready (see putComponentDerived), so that a render which
  // raises before it computes the derived fields doesn't leave the names of earlier props. The names
  // of derived fields stay, since the struct still holds their earlier values.
  static putComponentProps(cid, props, unready = Type.map()) {
    const entry = ComponentRegistry.entries.data[Type.encodeMapKey(cid)][1];
    const componentStruct = entry.data["atom(struct)"][1];
    const earlierProps = componentStruct.data["atom(props)"][1];
    const earlierUnready = ComponentRegistry.getUnready(componentStruct);

    const fieldNames = Object.entries(earlierUnready.data).filter(
      ([key]) => !(key in earlierProps.data) && !(key in props.data),
    );

    componentStruct.data["atom(props)"][1] = props;

    if (fieldNames.length === 0) {
      ComponentRegistry.#putUnready(componentStruct, unready);
    } else {
      ComponentRegistry.#putUnready(
        componentStruct,
        Type.map([
          ...fieldNames.map(([_key, nameAndValue]) => nameAndValue),
          ...Object.values(unready.data),
        ]),
      );
    }
  }

  // Optimized (mutates entries/struct field in-place)
  //
  // The struct's derived fields were computed from the state it had before, so they are no
  // longer current (see isDerivedCurrent).
  static putComponentStruct(cid, componentStruct) {
    const key = Type.encodeMapKey(cid);
    ComponentRegistry.entries.data[key][1].data["atom(struct)"][1] =
      componentStruct;

    ComponentRegistry.currentDerivedCids.delete(key);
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

  // Optimized (mutates entries field in-place)
  static putEntry(cid, entry) {
    ComponentRegistry.entries.data[Type.encodeMapKey(cid)] = [cid, entry];
  }

  // Optimized (mutates __meta__ field in-place, as the derived and props fields are, so that a copy
  // an action made of the struct holds names that agree with those fields)
  //
  // The metadata struct is replaced, never changed, since two structs can share it.
  static #putUnready(componentStruct, unready) {
    const meta = Type.componentMetadataStruct({unready});
    const pair = componentStruct.data["atom(__meta__)"];

    if (pair) {
      pair[1] = meta;
    } else {
      componentStruct.data["atom(__meta__)"] = [Type.atom("__meta__"), meta];
    }
  }
}
