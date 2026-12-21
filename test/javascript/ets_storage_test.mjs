"use strict";

import {
  assert,
  clearIdentityTracker,
  defineRuntimeGlobals,
  registerWebApis,
  sinon,
} from "./support/helpers.mjs";

import Deserializer from "../../assets/js/deserializer.mjs";
import ERTS from "../../assets/js/erts.mjs";
import EtsStorage from "../../assets/js/ets_storage.mjs";
import IdentityTracker from "../../assets/js/identity_tracker.mjs";
import Serializer from "../../assets/js/serializer.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();
registerWebApis();

describe("EtsStorage", () => {
  // jsdom has no OPFS, so the tables go through session storage.
  describe("restore()", () => {
    const tables = {my_table: Type.atom("my_value")};

    const store = (record) =>
      sessionStorage.setItem(
        "hologram_ets",
        Serializer.serialize(record, "client"),
      );

    let originalIsRestored;

    beforeEach(() => {
      originalIsRestored = EtsStorage.isRestored;
      IdentityTracker.init("1.tag-1");
      ERTS.ets = {};
    });

    afterEach(() => {
      EtsStorage.isRestored = originalIsRestored;
      clearIdentityTracker();
      ERTS.ets = {};
      sessionStorage.clear();
    });

    it("takes in tables stored for the identity the document was rendered for", async () => {
      store({identityTag: "1.tag-1", tables: tables});

      await EtsStorage.restore();

      assert.deepStrictEqual(ERTS.ets, tables);
    });

    // They can hold another user's data.
    it("leaves the tables empty when they were stored for another identity", async () => {
      store({identityTag: "2.tag-2", tables: tables});

      await EtsStorage.restore();

      assert.deepStrictEqual(ERTS.ets, {});
    });

    // Stored after the identity changed under them, so they can hold what two identities put in
    // them.
    it("leaves the tables empty when they were stored with no identity tag", async () => {
      store({identityTag: null, tables: tables});

      await EtsStorage.restore();

      assert.deepStrictEqual(ERTS.ets, {});
    });

    it("leaves the tables empty when they were stored before stored tables were tagged", async () => {
      store(tables);

      await EtsStorage.restore();

      assert.deepStrictEqual(ERTS.ets, {});
    });
  });

  // jsdom has no OPFS, so the tables go through session storage.
  describe("save()", () => {
    const tables = {my_table: Type.atom("my_value")};

    const storedRecord = () =>
      Deserializer.deserialize(sessionStorage.getItem("hologram_ets"));

    let consoleErrorStub;

    beforeEach(() => {
      IdentityTracker.init("1.tag-1");
      ERTS.ets = tables;
      consoleErrorStub = sinon.stub(console, "error");
    });

    afterEach(() => {
      consoleErrorStub.restore();
      clearIdentityTracker();
      ERTS.ets = {};
      sessionStorage.clear();
    });

    it("stamps the tables with the identity the document was rendered for", async () => {
      await EtsStorage.save();

      const record = storedRecord();

      assert.equal(record.identityTag, "1.tag-1");
      assert.deepStrictEqual(record.tables, tables);
    });

    // The tables live for the whole document, so they can hold what both identities put in them.
    it("stamps the tables with no identity tag when the identity changed since the document was loaded", async () => {
      IdentityTracker.observe("2.tag-2");

      await EtsStorage.save();

      assert.isNull(storedRecord().identityTag);
    });
  });
});
