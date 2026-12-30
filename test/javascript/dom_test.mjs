"use strict";

import {
  assert,
  hideFormProperties,
  JSDOM,
  registerWebApis,
} from "./support/helpers.mjs";

import Dom from "../../assets/js/dom.mjs";

registerWebApis();

describe("Dom", () => {
  describe("wrap()", () => {
    const buildForm = (...fieldNames) => {
      const form = document.createElement("form");

      for (const name of fieldNames) {
        const field = document.createElement("input");
        field.setAttribute("name", name);
        form.appendChild(field);
      }

      hideFormProperties(form);

      return form;
    };

    it("reads a property hidden by a field's name", () => {
      const form = buildForm("tagName");

      assert.equal(form.tagName, form.firstChild);
      assert.equal(Dom.wrap(form).tagName, "FORM");
    });

    it("reads a property hidden by a field's id", () => {
      const form = document.createElement("form");
      form.innerHTML = '<input id="nodeType">';
      hideFormProperties(form);

      assert.equal(form.nodeType, form.firstChild);
      assert.equal(Dom.wrap(form).nodeType, Node.ELEMENT_NODE);
    });

    it("reads a property no field hides", () => {
      assert.equal(Dom.wrap(buildForm("my_field")).tagName, "FORM");
    });

    it("doesn't read a field", () => {
      assert.isUndefined(Dom.wrap(buildForm("my_field")).my_field);
    });

    it("calls a hidden method on the form", () => {
      const form = buildForm("appendChild");
      const child = document.createElement("p");

      Dom.wrap(form).appendChild(child);

      assert.equal(form.lastChild, child);
    });

    it("sets a hidden property on the form", () => {
      const form = buildForm("textContent");

      Dom.wrap(form).textContent = "abc";

      assert.equal(form.innerHTML, "abc");
    });

    it("returns nodes as they are", () => {
      const form = buildForm("firstChild", "parentNode");
      const outerForm = document.createElement("form");
      outerForm.appendChild(form);

      const field = form.childNodes[0];

      assert.strictEqual(Dom.wrap(form).firstChild, field);
      assert.strictEqual(Dom.wrap(form).parentNode, outerForm);
    });

    it("keeps what a customized form overrides", () => {
      const calls = [];
      const form = buildForm("id", "setAttribute");

      const customizedPrototype = Object.create(Object.getPrototypeOf(form), {
        id: {get: () => "customized"},
        setAttribute: {
          value(...args) {
            calls.push([this, ...args]);
          },
        },
      });

      Object.setPrototypeOf(form, customizedPrototype);

      const wrappedForm = Dom.wrap(form);
      wrappedForm.setAttribute("class", "a");

      assert.equal(wrappedForm.id, "customized");
      assert.equal(calls.length, 1);
      assert.strictEqual(calls[0][0], form);
      assert.deepStrictEqual(calls[0].slice(1), ["class", "a"]);
    });

    it("reads a hidden property of a form made in another window", () => {
      const {window: otherWindow} = new JSDOM(
        '<form><input name="tagName"></form>',
        {url: "http://localhost"},
      );

      const form = otherWindow.document.querySelector("form");
      hideFormProperties(form);
      document.body.appendChild(form);

      try {
        assert.equal(form.tagName, form.firstChild);
        assert.equal(Dom.wrap(form).tagName, "FORM");
      } finally {
        Dom.wrap(form).remove();
      }
    });

    it("returns anything but a form as it is", () => {
      const values = [
        document,
        document.createComment("a"),
        document.createDocumentFragment(),
        document.createElement("div"),
        document.createElement("input"),
        document.createElementNS("http://www.w3.org/2000/svg", "form"),
        document.createTextNode("a"),
        window,
        {nodeType: 1},
        null,
        undefined,
      ];

      for (const value of values) {
        assert.strictEqual(Dom.wrap(value), value);
      }
    });
  });
});
