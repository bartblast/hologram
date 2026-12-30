/* eslint-disable hologram/no-term-field-access -- Snabbdom vnodes and DOM nodes, not terms */
"use strict";

import {
  assert,
  defineRuntimeGlobals,
  hideFormProperties,
  registerWebApis,
  sinon,
  vnode,
} from "./support/helpers.mjs";

import App from "../../assets/js/app.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import TrustedTypes from "../../assets/js/trusted_types.mjs";
import Vdom, {TRUSTED_HTML_SEL} from "../../assets/js/vdom.mjs";

import {init} from "../../assets/js/vendor/snabbdom/build/index.js";

defineRuntimeGlobals();
registerWebApis();

describe("Vdom", () => {
  describe("dedupeKeys()", () => {
    it("distinct marker keys", () => {
      const children = [
        vnode("!", {key: "[h:1a2b3c:0:o]"}, "[h:1a2b3c:0:o]"),
        vnode("!", {key: "[h:1a2b3c:0:c]"}, "[h:1a2b3c:0:c]"),
      ];

      Vdom.dedupeKeys(children);

      assert.deepStrictEqual(
        children.map((child) => child.key),
        ["[h:1a2b3c:0:o]", "[h:1a2b3c:0:c]"],
      );
    });

    it("repeated marker keys", () => {
      const children = [
        vnode("!", {key: "[h:1a2b3c:0:o]"}, "[h:1a2b3c:0:o]"),
        vnode("!", {key: "[h:1a2b3c:0:o]"}, "[h:1a2b3c:0:o]"),
        vnode("!", {key: "[h:1a2b3c:0:o]"}, "[h:1a2b3c:0:o]"),
      ];

      Vdom.dedupeKeys(children);

      assert.deepStrictEqual(
        children.map((child) => child.key),
        ["[h:1a2b3c:0:o]", "[h:1a2b3c:0:o]:1", "[h:1a2b3c:0:o]:2"],
      );
    });

    it("renumbers the vnode key without touching the comment text", () => {
      const children = [
        vnode("!", {key: "[h:1a2b3c:0:o]"}, "[h:1a2b3c:0:o]"),
        vnode("!", {key: "[h:1a2b3c:0:o]"}, "[h:1a2b3c:0:o]"),
      ];

      Vdom.dedupeKeys(children);

      assert.deepStrictEqual(
        children.map((child) => child.text),
        ["[h:1a2b3c:0:o]", "[h:1a2b3c:0:o]"],
      );

      assert.equal(children[1].data.key, "[h:1a2b3c:0:o]:1");
    });

    it("ordinary comments and elements", () => {
      const children = [
        vnode("!", "my comment"),
        vnode("!", "my comment"),
        vnode("div", {attrs: {}}, []),
        vnode("div", {attrs: {}}, []),
      ];

      Vdom.dedupeKeys(children);

      assert.deepStrictEqual(
        children.map((child) => child.key),
        [undefined, undefined, undefined, undefined],
      );
    });

    it("repeated element keys", () => {
      // What a loop renders: one place in the template, once per iteration.
      const children = [
        vnode("li", {attrs: {}, key: "1a2b3c:0"}, []),
        vnode("li", {attrs: {}, key: "1a2b3c:0"}, []),
        vnode("li", {attrs: {}, key: "1a2b3c:0"}, []),
      ];

      Vdom.dedupeKeys(children);

      assert.deepStrictEqual(
        children.map((child) => child.key),
        ["1a2b3c:0", "1a2b3c:0:1", "1a2b3c:0:2"],
      );
    });

    it("renumbers the vnode key and the data it was read from", () => {
      const children = [
        vnode("li", {attrs: {}, key: "1a2b3c:0"}, []),
        vnode("li", {attrs: {}, key: "1a2b3c:0"}, []),
      ];

      Vdom.dedupeKeys(children);

      assert.equal(children[1].data.key, "1a2b3c:0:1");
    });

    it("each key is counted on its own", () => {
      const children = [
        vnode("!", {key: "[h:1a2b3c:0:o]"}, "[h:1a2b3c:0:o]"),
        vnode("li", {attrs: {}, key: "1a2b3c:1"}, []),
        vnode("li", {attrs: {}, key: "1a2b3c:2"}, []),
        vnode("!", {key: "[h:1a2b3c:0:o]"}, "[h:1a2b3c:0:o]"),
        vnode("li", {attrs: {}, key: "1a2b3c:1"}, []),
        vnode("li", {attrs: {}, key: "1a2b3c:2"}, []),
      ];

      Vdom.dedupeKeys(children);

      assert.deepStrictEqual(
        children.map((child) => child.key),
        [
          "[h:1a2b3c:0:o]",
          "1a2b3c:1",
          "1a2b3c:2",
          "[h:1a2b3c:0:o]:1",
          "1a2b3c:1:1",
          "1a2b3c:2:1",
        ],
      );
    });

    it("repeated resource keys", () => {
      // The same stylesheet named twice in one list still has to name two nodes.
      const children = [
        vnode("link", {attrs: {}, key: "__hologramLink__:/my.css"}, []),
        vnode("link", {attrs: {}, key: "__hologramLink__:/my.css"}, []),
      ];

      Vdom.dedupeKeys(children);

      assert.deepStrictEqual(
        children.map((child) => child.key),
        ["__hologramLink__:/my.css", "__hologramLink__:/my.css:1"],
      );
    });

    it("a single child is left alone", () => {
      const children = [vnode("li", {attrs: {}, key: "1a2b3c:0"}, [])];

      Vdom.dedupeKeys(children);

      assert.deepStrictEqual(
        children.map((child) => child.key),
        ["1a2b3c:0"],
      );
    });

    it("skips a number a later sibling's key holds", () => {
      const children = [
        vnode("li", {attrs: {}, key: "K"}, []),
        vnode("li", {attrs: {}, key: "K"}, []),
        vnode("li", {attrs: {}, key: "K:1"}, []),
      ];

      Vdom.dedupeKeys(children);

      assert.deepStrictEqual(
        children.map((child) => child.key),
        ["K", "K:2", "K:1"],
      );
    });

    it("skips a number an earlier sibling's key holds", () => {
      const children = [
        vnode("li", {attrs: {}, key: "K"}, []),
        vnode("li", {attrs: {}, key: "K:1"}, []),
        vnode("li", {attrs: {}, key: "K"}, []),
        vnode("li", {attrs: {}, key: "K"}, []),
      ];

      Vdom.dedupeKeys(children);

      assert.deepStrictEqual(
        children.map((child) => child.key),
        ["K", "K:1", "K:2", "K:3"],
      );
    });

    describe("duplicate key warning", () => {
      let warnStub;

      beforeEach(() => {
        warnStub = sinon.stub(console, "warn");
      });

      afterEach(() => {
        warnStub.restore();
      });

      const scoped = (key, scope) =>
        vnode("li", {attrs: {}, key, hologramKeyScope: scope}, []);

      it("a key repeated across two item scopes is logged", () => {
        Vdom.dedupeKeys([
          scoped("vdom_warn_1#i1", {level: "#i1", outer: ""}),
          scoped("vdom_warn_1#i1", {level: "#i1", outer: ""}),
        ]);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          'Hologram: sibling elements share the key "vdom_warn_1#i1", so they\'re matched by position. Give each loop item a unique :id or $key.',
        );
      });

      it("is logged once per key", () => {
        const render = () =>
          Vdom.dedupeKeys([
            scoped("vdom_warn_2#i1", {level: "#i1", outer: ""}),
            scoped("vdom_warn_2#i1", {level: "#i1", outer: ""}),
            scoped("vdom_warn_2#i1", {level: "#i1", outer: ""}),
          ]);

        render();
        render();

        sinon.assert.calledOnce(warnStub);
      });

      it("a key repeated within one item scope isn't logged", () => {
        const scope = {level: "#i1", outer: ""};

        Vdom.dedupeKeys([
          scoped("vdom_warn_3#i1", scope),
          scoped("vdom_warn_3#i1", scope),
        ]);

        sinon.assert.notCalled(warnStub);
      });

      it("a key repeated across the scopes of two loops isn't logged", () => {
        Vdom.dedupeKeys([
          scoped("vdom_warn_5#i1", {level: "#i1", outer: "", loop: {}}),
          scoped("vdom_warn_5#i1", {level: "#i1", outer: "", loop: {}}),
        ]);

        sinon.assert.notCalled(warnStub);
      });

      it("a key repeated without scopes isn't logged", () => {
        Vdom.dedupeKeys([
          vnode("li", {attrs: {}, key: "vdom_warn_4"}, []),
          vnode("li", {attrs: {}, key: "vdom_warn_4"}, []),
        ]);

        sinon.assert.notCalled(warnStub);
      });
    });
  });

  describe("finalizeChildren()", () => {
    it("a loop leaves every sibling it renders with its own key", () => {
      // The shape issue #1019 was reported for: every iteration renders the same two places of
      // the same template, so nothing in the list is unique until it is numbered.
      const iteration = () => [
        vnode("li", {attrs: {}, key: "1a2b3c:0"}, []),
        vnode("p", {attrs: {}, key: "1a2b3c:1"}, []),
      ];

      const result = Vdom.finalizeChildren([
        ...iteration(),
        ...iteration(),
        ...iteration(),
      ]);

      const keys = result.map((child) => child.key);

      assert.deepStrictEqual(keys, [
        "1a2b3c:0",
        "1a2b3c:1",
        "1a2b3c:0:1",
        "1a2b3c:1:1",
        "1a2b3c:0:2",
        "1a2b3c:1:2",
      ]);

      assert.equal(new Set(keys).size, keys.length);
    });
  });

  describe("mirror()", () => {
    // The same patch production builds, so these stand for the boot patch rather than a
    // differently configured one.
    const patch = init(Vdom.patchModules, Vdom.domApi);

    const mount = (html) => {
      const container = document.createElement("div");
      container.innerHTML = html;
      document.body.appendChild(container);

      return container;
    };

    // Mirror against the container, then run the boot patch the way PageRender.render() will:
    // the mirrored tree as the old side, the rendered tree as the new one.
    const adopt = (renderedChildren, html) => {
      const container = mount(html);
      const rendered = vnode("div", {attrs: {}}, renderedChildren);
      const mirrored = Vdom.mirror(rendered, container);

      return {container, mirrored, patched: () => patch(mirrored, rendered)};
    };

    it("adopts a matching tree, copying sel and key from the rendered side", () => {
      const container = mount('<div id="app"><p>hello</p></div>');

      const rendered = vnode("div", {attrs: {id: "app"}, key: "my_key"}, [
        vnode("p", {attrs: {}}, ["hello"]),
      ]);

      const mirrored = Vdom.mirror(rendered, container.firstChild);

      assert.equal(mirrored.sel, "div");
      assert.equal(mirrored.key, "my_key");
      assert.deepStrictEqual(mirrored.data.attrs, {id: "app"});
      assert.equal(mirrored.elm, container.firstChild);

      const [p] = mirrored.children;
      assert.equal(p.sel, "p");
      assert.equal(p.elm, container.firstChild.firstChild);
      assert.equal(p.children[0].text, "hello");
      assert.equal(p.children[0].elm, p.elm.firstChild);
    });

    it("keeps the server's nodes through the boot patch and attaches listeners", () => {
      let clicks = 0;

      const {container, patched} = adopt(
        [vnode("button", {attrs: {}, on: {click: () => clicks++}}, ["go"])],
        "<button>go</button>",
      );

      const serverButton = container.querySelector("button");
      patched();

      assert.equal(container.querySelector("button"), serverButton);

      serverButton.dispatchEvent(new window.Event("click"));
      assert.equal(clicks, 1);
    });

    it("syncs attributes to the rendered side without replacing the node", () => {
      const {container, patched} = adopt(
        [vnode("p", {attrs: {class: "fresh"}}, [])],
        '<p class="stale" data-junk="1"></p>',
      );

      const serverP = container.querySelector("p");
      patched();

      assert.equal(container.querySelector("p"), serverP);
      assert.equal(serverP.getAttribute("class"), "fresh");
      assert.isFalse(serverP.hasAttribute("data-junk"));
    });

    it("adopts a text node whose content differs and patches it in place", () => {
      const {container, patched} = adopt(
        [vnode("p", {attrs: {}}, ["fresh"])],
        "<p>stale</p>",
      );

      const serverText = container.querySelector("p").firstChild;
      patched();

      assert.equal(container.querySelector("p").firstChild, serverText);
      assert.equal(serverText.textContent, "fresh");
    });

    it("replaces a subtree whose tag diverges", () => {
      const {container, patched} = adopt(
        [vnode("div", {attrs: {}}, [])],
        "<span>old</span>",
      );

      const serverSpan = container.querySelector("span");
      patched();

      assert.isNull(container.querySelector("span"));
      assert.notEqual(container.querySelector("div"), serverSpan);
      assert.equal(container.firstChild.tagName, "DIV");
    });

    it("removes DOM nodes the rendered side doesn't know about", () => {
      const {container, patched} = adopt(
        [vnode("p", {attrs: {}}, [])],
        "<p></p><i>injected</i>",
      );

      patched();

      assert.isNull(container.querySelector("i"));
      assert.equal(container.childNodes.length, 1);
    });

    it("creates rendered nodes with no DOM counterpart", () => {
      const {container, patched} = adopt(
        [vnode("p", {attrs: {}}, []), vnode("em", {attrs: {}}, [])],
        "<p></p>",
      );

      const serverP = container.querySelector("p");
      patched();

      assert.equal(container.querySelector("p"), serverP);
      assert.equal(container.querySelector("em").tagName, "EM");
    });

    // The render is not always a node-for-node prefix of the page, and a stylesheet after nodes the
    // render doesn't have still has to be adopted rather than re-fetched.
    it("passes over nodes the render omits and adopts what follows", () => {
      const {container, patched} = adopt(
        [
          vnode("meta", {attrs: {charset: "utf-8"}}, []),
          vnode(
            "link",
            {
              key: "__hologramLink__:/app.css",
              attrs: {rel: "stylesheet", href: "/app.css"},
            },
            [],
          ),
          vnode("style", {attrs: {}}, ["body { color: red; }"]),
        ],
        '<meta charset="utf-8">' +
          "<script>globalThis.Hologram = {}</script>" +
          '<script src="/hologram/runtime.js"></script>' +
          '<link rel="stylesheet" href="/app.css">' +
          "<style>body { color: red; }</style>",
      );

      const serverMeta = container.querySelector("meta");
      const serverLink = container.querySelector("link");
      const serverStyle = container.querySelector("style");

      patched();

      assert.equal(container.querySelector("meta"), serverMeta);
      assert.equal(container.querySelector("link"), serverLink);
      assert.equal(container.querySelector("style"), serverStyle);
      assert.equal(container.querySelectorAll("script").length, 0);

      // A node mirrored as itself has to report its children truthfully, or the patch appends
      // content it already holds.
      assert.equal(serverStyle.textContent, "body { color: red; }");
    });

    // The shape the root has on every page: the parser puts the whitespace between </head> and
    // <body> inside <html>, so the rendered text that comes before an element finds a text node
    // only after it. A text node stands for any other, so a text vnode allowed to look ahead would
    // take that one and pass over the element in between - the whole head, in the real document.
    it("does not let a text node take one further along", () => {
      // The element carries the key of its place, the way every rendered element does. A node
      // mirrored as itself carries none, so the two no longer match and the patch rebuilds it.
      const {container, patched} = adopt(
        [" ", vnode("p", {attrs: {}, key: "my_key"}, ["hello"])],
        "<p>hello</p> ",
      );

      const serverP = container.querySelector("p");
      patched();

      assert.equal(container.querySelector("p"), serverP);
    });

    // Inside <svg> a tag name keeps its case, and the parser corrects the markup's spelling to the
    // one the spec gives, so the DOM reads back "linearGradient" however it was written.
    it("adopts an element whose tag name carries case", () => {
      // The element carries the key of its place, the way every rendered element does. A node
      // mirrored as itself carries none, so a failed match rebuilds it rather than keeping it.
      const {container, patched} = adopt(
        [
          vnode("svg", {attrs: {}}, [
            vnode("defs", {attrs: {}}, [
              vnode("linearGradient", {attrs: {id: "grad"}, key: "my_key"}, []),
            ]),
          ]),
        ],
        '<svg><defs><linearGradient id="grad"></linearGradient></defs></svg>',
      );

      const serverGradient = container.querySelector("#grad");
      patched();

      assert.equal(container.querySelector("#grad"), serverGradient);
    });

    // A node the render has no counterpart for is written down as it really is, and inside <svg>
    // that means keeping the case. There is no element called "lineargradient".
    it("names a mirrored-as-itself element the way its namespace spells it", () => {
      const {mirrored} = adopt(
        [],
        '<p>hello</p><svg><defs><linearGradient id="grad"></linearGradient></defs></svg>',
      );

      const [paragraph, svg] = mirrored.children;

      assert.equal(paragraph.sel, "p");
      assert.equal(svg.sel, "svg");
      assert.equal(svg.children[0].sel, "defs");
      assert.equal(svg.children[0].children[0].sel, "linearGradient");
    });

    it("does not adopt a script element for a different source", () => {
      const {container, patched} = adopt(
        [
          vnode(
            "script",
            {
              key: "__hologramScript__:/fresh.js",
              attrs: {},
              hologramScript: {code: null, src: "/fresh.js"},
            },
            [],
          ),
        ],
        '<script src="/stale.js"></script>',
      );

      const serverScript = container.querySelector("script");
      patched();

      // Adopting would have left the stale code running, since changing src on a script that has
      // already executed does not run the new one.
      assert.notEqual(container.querySelector("script"), serverScript);
      assert.equal(
        container.querySelector("script").getAttribute("src"),
        "/fresh.js",
      );
    });

    it("keeps a script whose rendered key matches, so it is not re-executed", () => {
      const rendered = vnode(
        "script",
        {
          key: "__hologramScript__:my_src",
          attrs: {},
          hologramScript: {code: null, src: "my_src"},
        },
        [],
      );

      const {container, patched} = adopt(
        [rendered],
        '<script src="my_src"></script>',
      );

      const serverScript = container.querySelector("script");
      patched();

      assert.equal(container.querySelector("script"), serverScript);
      assert.equal(serverScript.getAttribute("src"), "my_src");
    });

    // The script carries its code in data.hologramScript on both sides, so the patch leaves the
    // text the server sent where it is.
    it("keeps the code of an inline script the server sent", () => {
      const rendered = vnode(
        "script",
        {
          key: "__hologramScript__:go();",
          attrs: {type: "text/javascript"},
          hologramScript: {code: "go();", src: null},
        },
        [],
      );

      const {container, mirrored, patched} = adopt(
        [rendered],
        '<script type="text/javascript">go();</script>',
      );

      const serverScript = container.querySelector("script");

      assert.deepStrictEqual(mirrored.children[0].data.hologramScript, {
        code: "go();",
        src: null,
      });

      patched();

      assert.equal(container.querySelector("script"), serverScript);
      assert.equal(serverScript.textContent, "go();");
      assert.equal(serverScript.getAttribute("type"), "text/javascript");
    });

    it("adopts each of two identical scripts, though the render numbers the repeat's key", () => {
      const scriptVnode = () =>
        vnode(
          "script",
          {
            attrs: {},
            hologramScript: {code: null, src: "/my.js"},
            key: "__hologramScript__:/my.js",
          },
          [],
        );

      const {container, patched} = adopt(
        Vdom.dedupeKeys([scriptVnode(), scriptVnode()]),
        '<script src="/my.js"></script><script src="/my.js"></script>',
      );

      const scripts = Array.from(container.children);

      patched();

      assert.deepStrictEqual(Array.from(container.children), scripts);
    });

    it("adopts an inline script whose rendered code holds carriage returns", () => {
      const {container, patched} = adopt(
        [
          vnode(
            "script",
            {
              attrs: {},
              hologramScript: {code: "a();\r\nb();", src: null},
              key: "__hologramScript__:a();\r\nb();",
            },
            [],
          ),
        ],
        "<script>a();\r\nb();</script>",
      );

      const serverScript = container.querySelector("script");

      patched();

      assert.equal(container.querySelector("script"), serverScript);
    });

    // The server encodes a carriage return in an SVG script, so the DOM keeps it.
    it("adopts each of two SVG scripts whose code differs only in line endings", () => {
      const scriptVnode = (code) =>
        vnode(
          "script",
          {
            attrs: {},
            hologramScript: {code: code, src: null},
            key: `__hologramScript__:${code}`,
          },
          [],
        );

      const {container, patched} = adopt(
        [
          vnode("svg", {attrs: {}}, [
            scriptVnode("a();\r\nb();"),
            scriptVnode("a();\nb();"),
          ]),
        ],
        "<svg><script>a();&#13;\nb();</script><script>a();\nb();</script></svg>",
      );

      const scripts = Array.from(container.querySelectorAll("script"));

      assert.equal(scripts[0].textContent, "a();\r\nb();");

      patched();

      assert.deepStrictEqual(
        Array.from(container.querySelectorAll("script")),
        scripts,
      );
    });

    it("adopts each of two identical links, though the render numbers the repeat's key", () => {
      const linkVnode = () =>
        vnode(
          "link",
          {
            attrs: {href: "/my.css", rel: "stylesheet"},
            key: "__hologramLink__:/my.css",
          },
          [],
        );

      const {container, patched} = adopt(
        Vdom.dedupeKeys([linkVnode(), linkVnode()]),
        '<link href="/my.css" rel="stylesheet"><link href="/my.css" rel="stylesheet">',
      );

      const links = Array.from(container.children);

      patched();

      assert.deepStrictEqual(Array.from(container.children), links);
    });

    it("leaves the nonce of a server-rendered element in place", () => {
      const {container, mirrored, patched} = adopt(
        [vnode("style", {attrs: {}}, ["a {}"])],
        '<style nonce="my_nonce">a {}</style>',
      );

      assert.deepStrictEqual(mirrored.children[0].data.attrs, {});

      patched();

      assert.equal(container.querySelector("style").nonce, "my_nonce");
    });

    describe("trusted HTML range", () => {
      let warnStub;

      beforeEach(() => {
        warnStub = sinon.stub(console, "warn");
      });

      afterEach(() => {
        warnStub.restore();
      });

      it("adopts the server's nodes and keeps them through the boot patch", () => {
        const {container, patched} = adopt(
          [
            vnode("p", {attrs: {}}, ["a"]),
            Vdom.trustedHtmlVnode("<b>b</b>", null),
            vnode("p", {attrs: {}}, ["c"]),
          ],
          "<p>a</p><!--hologram-html--><b>b</b><!--/hologram-html--><p>c</p>",
        );

        const bold = container.querySelector("b");
        const lastParagraph = container.lastChild;

        patched();

        assert.equal(
          container.innerHTML,
          "<p>a</p><!--hologram-html--><b>b</b><!--/hologram-html--><p>c</p>",
        );

        assert.strictEqual(container.querySelector("b"), bold);
        assert.strictEqual(container.lastChild, lastParagraph);
        sinon.assert.notCalled(warnStub);
      });

      it("rewrites an adopted range when its HTML changes later", () => {
        const {container, patched} = adopt(
          [Vdom.trustedHtmlVnode("<b>b</b>", null)],
          "<!--hologram-html--><b>b</b><!--/hologram-html-->",
        );

        const booted = patched();

        patch(
          booted,
          vnode("div", {attrs: {}}, [Vdom.trustedHtmlVnode("<i>c</i>", null)]),
        );

        sinon.assert.notCalled(warnStub);

        assert.equal(
          container.innerHTML,
          "<!--hologram-html--><i>c</i><!--/hologram-html-->",
        );
      });

      it("adopts the range after nodes the render omits", () => {
        const {container, patched} = adopt(
          [Vdom.trustedHtmlVnode("<b>b</b>", null)],
          "<span>x</span><!--hologram-html--><b>b</b><!--/hologram-html-->",
        );

        const bold = container.querySelector("b");

        patched();

        assert.equal(
          container.innerHTML,
          "<!--hologram-html--><b>b</b><!--/hologram-html-->",
        );

        assert.strictEqual(container.querySelector("b"), bold);
      });

      it("adopts two ranges side by side", () => {
        const {container, patched} = adopt(
          [
            Vdom.trustedHtmlVnode("<b>a</b>", null),
            Vdom.trustedHtmlVnode("<i>b</i>", null),
          ],
          "<!--hologram-html--><b>a</b><!--/hologram-html--><!--hologram-html--><i>b</i><!--/hologram-html-->",
        );

        const bold = container.querySelector("b");
        const italic = container.querySelector("i");

        patched();

        assert.strictEqual(container.querySelector("b"), bold);
        assert.strictEqual(container.querySelector("i"), italic);
        sinon.assert.notCalled(warnStub);

        assert.equal(
          container.innerHTML,
          "<!--hologram-html--><b>a</b><!--/hologram-html--><!--hologram-html--><i>b</i><!--/hologram-html-->",
        );
      });

      it("creates a range the page doesn't hold", () => {
        const {container, patched} = adopt(
          [
            vnode("p", {attrs: {}}, ["a"]),
            Vdom.trustedHtmlVnode("<b>b</b>", null),
          ],
          "<p>a</p>",
        );

        patched();

        assert.equal(
          container.innerHTML,
          "<p>a</p><!--hologram-html--><b>b</b><!--/hologram-html-->",
        );
      });

      it("keeps content that differs from what the HTML parses to, and warns", () => {
        const {container, patched} = adopt(
          [Vdom.trustedHtmlVnode("<b>b</b>", "MyModule")],
          "<!--hologram-html--><font>b</font><!--/hologram-html-->",
        );

        patched();

        assert.equal(
          container.innerHTML,
          "<!--hologram-html--><font>b</font><!--/hologram-html-->",
        );

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: the page's nodes for trusted HTML rendered in MyModule differ from what its HTML parses to, so they're kept as they are until the HTML changes. The browser's HTML parser may have changed them because the HTML isn't valid where it's placed, or something like a browser extension changed the page - see https://hologram.page/docs/template-syntax",
        );
      });

      it("warns when the page holds fewer nodes than the HTML parses to", () => {
        const {patched} = adopt(
          [Vdom.trustedHtmlVnode("<b>a</b><b>b</b>", null)],
          "<!--hologram-html--><b>a</b><!--/hologram-html-->",
        );

        patched();

        sinon.assert.calledOnce(warnStub);
      });

      it("raises when the browser's parser split the range", () => {
        // A <div> closes the <p>, so the range's end lands after it, outside the <p>.
        const container = mount(
          "<p><!--hologram-html--><div>b</div><!--/hologram-html--></p>",
        );

        const rendered = vnode("div", {attrs: {}}, [
          vnode("p", {attrs: {}}, [
            Vdom.trustedHtmlVnode("<div>b</div>", "MyModule"),
          ]),
        ]);

        assert.throws(
          () => Vdom.mirror(rendered, container),
          HologramRuntimeError,
          "trusted HTML rendered in MyModule was moved by the browser's HTML parser, because it isn't valid HTML where it's placed, like a <div> inside a <p> - see https://hologram.page/docs/template-syntax",
        );
      });

      it("raises when the browser's parser moved all of the content out of the range", () => {
        // A table can't hold a <div>, so the parser moves it before the table.
        const container = mount(
          "<table><!--hologram-html--><div>x</div><!--/hologram-html--></table>",
        );

        const rendered = vnode("div", {attrs: {}}, [
          vnode("table", {attrs: {}}, [
            Vdom.trustedHtmlVnode("<div>x</div>", "MyModule"),
          ]),
        ]);

        assert.throws(
          () => Vdom.mirror(rendered, container),
          HologramRuntimeError,
          "trusted HTML rendered in MyModule was moved by the browser's HTML parser, because it isn't valid HTML where it's placed, like a <div> inside a <p> - see https://hologram.page/docs/template-syntax",
        );
      });

      it("adopts an empty range for empty HTML", () => {
        const {container, patched} = adopt(
          [Vdom.trustedHtmlVnode("", null)],
          "<!--hologram-html--><!--/hologram-html-->",
        );

        patched();

        assert.equal(
          container.innerHTML,
          "<!--hologram-html--><!--/hologram-html-->",
        );
        sinon.assert.notCalled(warnStub);
      });

      it("raises when the next range starts before the range ends", () => {
        const container = mount(
          "<!--hologram-html--><b>a</b><!--hologram-html--><i>b</i><!--/hologram-html-->",
        );

        const rendered = vnode("div", {attrs: {}}, [
          Vdom.trustedHtmlVnode("<b>a</b>", null),
          Vdom.trustedHtmlVnode("<i>b</i>", null),
        ]);

        assert.throws(
          () => Vdom.mirror(rendered, container),
          HologramRuntimeError,
          "trusted HTML was moved by the browser's HTML parser",
        );
      });

      it("adopts table rows under a tbody parent without a warning", () => {
        const container = mount(
          "<table><tbody><!--hologram-html--><tr><td>1</td></tr><!--/hologram-html--></tbody></table>",
        );

        const rendered = vnode("div", {attrs: {}}, [
          vnode("table", {attrs: {}}, [
            vnode("tbody", {attrs: {}}, [
              Vdom.trustedHtmlVnode("<tr><td>1</td></tr>", null),
            ]),
          ]),
        ]);

        const cell = container.querySelector("td");

        patch(Vdom.mirror(rendered, container), rendered);

        assert.strictEqual(container.querySelector("td"), cell);
        sinon.assert.notCalled(warnStub);
      });

      it("adopts SVG content under an SVG parent without a warning", () => {
        const container = mount(
          '<svg><!--hologram-html--><path d="a"/><path d="b"/><!--/hologram-html--></svg>',
        );

        const rendered = vnode("div", {attrs: {}}, [
          vnode("svg", {attrs: {}}, [
            Vdom.trustedHtmlVnode('<path d="a"/><path d="b"/>', null),
          ]),
        ]);

        const path = container.querySelector("path");

        patch(Vdom.mirror(rendered, container), rendered);

        assert.strictEqual(container.querySelector("path"), path);
        sinon.assert.notCalled(warnStub);
      });

      it("creates a range whose start comment is gone, removing what's left of the old one", () => {
        const {container, patched} = adopt(
          [Vdom.trustedHtmlVnode("<b>b</b>", null)],
          "<b>b</b><!--/hologram-html-->",
        );

        patched();

        assert.equal(
          container.innerHTML,
          "<!--hologram-html--><b>b</b><!--/hologram-html-->",
        );
      });
    });

    describe("in head and body", () => {
      // Mirror against the head or body of a document of its own, then run the boot patch the way
      // PageRender.render() will.
      const adoptIn = (tagName, renderedChildren, html) => {
        const element = document.implementation.createHTMLDocument("")[tagName];

        element.innerHTML = html;

        const rendered = vnode(tagName, {attrs: {}}, renderedChildren);
        const mirrored = Vdom.mirror(rendered, element);

        return {element, mirrored, patched: () => patch(mirrored, rendered)};
      };

      it("leaves foreign elements at the start, middle and end of the head alone", () => {
        const html =
          '<meta name="x-tool:first">' +
          '<meta charset="utf-8">' +
          '<meta name="x-tool:middle" content="1">' +
          "<title>App</title>" +
          "<script>tool();</script>";

        const {element, patched} = adoptIn(
          "head",
          [
            vnode("meta", {attrs: {charset: "utf-8"}, key: "k1"}, []),
            vnode("title", {attrs: {}, key: "k2"}, ["App"]),
          ],
          html,
        );

        const nodes = Array.from(element.childNodes);

        patched();

        assert.equal(element.innerHTML, html);
        assert.deepStrictEqual(Array.from(element.childNodes), nodes);
      });

      it("doesn't adopt a foreign meta placed before the layout's for it", () => {
        const {element, patched} = adoptIn(
          "head",
          [
            vnode(
              "meta",
              {attrs: {name: "description", content: "my_content"}, key: "k1"},
              [],
            ),
          ],
          '<meta name="x-tool"><meta name="description" content="my_content">',
        );

        const [foreignMeta, layoutMeta] = element.children;

        patched();

        assert.deepStrictEqual(Array.from(element.children), [
          foreignMeta,
          layoutMeta,
        ]);

        assert.equal(foreignMeta.getAttribute("name"), "x-tool");
        assert.isFalse(foreignMeta.hasAttribute("content"));
      });

      it("leaves the text of a foreign style placed before the layout's alone", () => {
        const {element, patched} = adoptIn(
          "head",
          [vnode("style", {attrs: {}, key: "k1"}, ["body { color: red; }"])],
          "<style>.x-tool {}</style><style>body { color: red; }</style>",
        );

        const [foreignStyle, layoutStyle] = element.children;

        patched();

        assert.deepStrictEqual(Array.from(element.children), [
          foreignStyle,
          layoutStyle,
        ]);

        assert.equal(foreignStyle.textContent, ".x-tool {}");
        assert.equal(layoutStyle.textContent, "body { color: red; }");
      });

      it("adopts a layout style that gained attributes over a foreign style placed after it", () => {
        const {element, patched} = adoptIn(
          "head",
          [vnode("style", {attrs: {}, key: "k1"}, ["a {}"])],
          '<style data-x-tool="1" media="all">a {}</style><style>.x-tool {}</style>',
        );

        const [layoutStyle, foreignStyle] = element.children;

        const booted = patched();

        assert.equal(booted.children[0].elm, layoutStyle);
        assert.equal(layoutStyle.textContent, "a {}");
        assert.equal(foreignStyle.textContent, ".x-tool {}");
      });

      // The layout styles before it are gone and other tools' styles follow it, each with
      // attributes and text of its own.
      it("adopts a layout style that gained attributes over foreign styles placed after it when the layout styles before it are gone", () => {
        const {element, patched} = adoptIn(
          "head",
          [
            vnode("style", {attrs: {}, key: "k1"}, ["a {}"]),
            vnode("style", {attrs: {}, key: "k2"}, ["b {}"]),
            vnode("style", {attrs: {}, key: "k3"}, ["c {}"]),
          ],
          '<style data-x-tool="1">c {}</style><style data-x-first="1">.x-first {}</style><style data-x-second="1">.x-second {}</style>',
        );

        const [layoutStyle, firstForeignStyle, secondForeignStyle] =
          element.children;

        const booted = patched();

        assert.equal(booted.children[2].elm, layoutStyle);
        assert.equal(layoutStyle.textContent, "c {}");
        assert.equal(firstForeignStyle.textContent, ".x-first {}");
        assert.equal(secondForeignStyle.textContent, ".x-second {}");
      });

      it("adopts a layout element carrying a nonce", () => {
        const {element, patched} = adoptIn(
          "head",
          [vnode("style", {attrs: {}, key: "k1"}, ["a {}"])],
          '<style>.x-tool {}</style><style nonce="my_nonce">a {}</style>',
        );

        const [foreignStyle, layoutStyle] = element.children;

        const booted = patched();

        assert.deepStrictEqual(Array.from(element.children), [
          foreignStyle,
          layoutStyle,
        ]);

        assert.equal(booted.children[0].elm, layoutStyle);
        assert.equal(foreignStyle.textContent, ".x-tool {}");
      });

      it("adopts an element carrying a nonce the render keeps", () => {
        const {element, patched} = adoptIn(
          "body",
          [vnode("div", {attrs: {nonce: "my_nonce"}, key: "k1"}, [])],
          '<div id="x-tool"></div><div nonce="my_nonce"></div>',
        );

        const divs = Array.from(element.children);

        patched();

        assert.deepStrictEqual(Array.from(element.children), divs);
      });

      it("adopts controlled form inputs directly in the body", () => {
        const {element, patched} = adoptIn(
          "body",
          [
            vnode(
              "input",
              {
                attrs: {type: "text"},
                hologramFormInputValue: "my_value",
                key: "k1",
              },
              [],
            ),
            vnode(
              "input",
              {
                attrs: {type: "checkbox"},
                hologramFormInputChecked: true,
                key: "k2",
              },
              [],
            ),
          ],
          '<input type="hidden" name="x-tool">' +
            '<input type="text" value="my_value">' +
            '<input type="checkbox" checked>' +
            '<input type="checkbox" name="x-tool">',
        );

        const inputs = Array.from(element.children);
        const booted = patched();

        assert.deepStrictEqual(Array.from(element.children), inputs);
        assert.equal(inputs[0].getAttribute("type"), "hidden");
        assert.equal(booted.children[0].elm, inputs[1]);
        assert.equal(booted.children[1].elm, inputs[2]);
        assert.equal(inputs[3].getAttribute("name"), "x-tool");
      });

      it("leaves foreign elements at the start and end of the body alone", () => {
        const html =
          '<div id="x-tool-start"></div><div id="app"></div><div id="x-tool-end"></div>';

        const {element, patched} = adoptIn(
          "body",
          [vnode("div", {attrs: {id: "app"}, key: "k1"}, [])],
          html,
        );

        const nodes = Array.from(element.childNodes);

        patched();

        assert.equal(element.innerHTML, html);
        assert.deepStrictEqual(Array.from(element.childNodes), nodes);
      });

      it("doesn't let a rendered element that claimed nothing take another's claim", () => {
        const {element, patched} = adoptIn(
          "head",
          [
            vnode("meta", {attrs: {name: "a"}, key: "k1"}, []),
            vnode("meta", {attrs: {name: "b"}, key: "k2"}, []),
          ],
          '<meta name="b">',
        );

        const serverMeta = element.firstChild;

        patched();

        assert.equal(element.children.length, 2);
        assert.equal(element.children[0].getAttribute("name"), "a");
        assert.equal(element.children[1], serverMeta);
        assert.equal(serverMeta.getAttribute("name"), "b");
      });

      it("adopts a stylesheet whose attributes changed before boot by its key", () => {
        const {element, patched} = adoptIn(
          "head",
          [
            vnode(
              "link",
              {
                attrs: {rel: "stylesheet", href: "/app.css", media: "print"},
                key: "__hologramLink__:/app.css",
              },
              [],
            ),
          ],
          '<link rel="stylesheet" href="/app.css" media="all"><meta name="x-tool">',
        );

        const nodes = Array.from(element.children);

        patched();

        assert.deepStrictEqual(Array.from(element.children), nodes);
        assert.equal(nodes[0].getAttribute("media"), "print");
      });

      it("claims as many identical elements as the render has and leaves a surplus one alone", () => {
        const {element, patched} = adoptIn(
          "body",
          [vnode("div", {attrs: {}}, []), vnode("div", {attrs: {}}, [])],
          "<div></div><div></div><div></div>",
        );

        const divs = Array.from(element.children);

        const booted = patched();

        assert.deepStrictEqual(Array.from(element.children), divs);

        assert.deepStrictEqual(
          booted.children.map((child) => child.elm),
          [divs[0], divs[1]],
        );
      });

      it("adopts a trusted HTML range with its content, and not that content for the element after the range", () => {
        const html =
          '<!--hologram-html--><b>x</b><!--/hologram-html--><b>x</b><div id="x-tool"></div>';

        const {element, patched} = adoptIn(
          "body",
          [
            Vdom.trustedHtmlVnode("<b>x</b>", null),
            vnode("b", {attrs: {}, key: "k1"}, ["x"]),
          ],
          html,
        );

        const nodes = Array.from(element.childNodes);

        patched();

        assert.equal(element.innerHTML, html);
        assert.deepStrictEqual(Array.from(element.childNodes), nodes);
      });

      // Another tool put an element in place of the comment before the range.
      it("adopts a trusted HTML range whose rendered comment before it is missing", () => {
        const {element, patched} = adoptIn(
          "body",
          [vnode("!", "my comment"), Vdom.trustedHtmlVnode("<b>x</b>", null)],
          '<div id="x-tool"></div><!--hologram-html--><b>x</b><!--/hologram-html-->',
        );

        const rangeNodes = Array.from(element.childNodes).slice(1);

        patched();

        assert.deepStrictEqual(
          Array.from(element.childNodes).slice(-3),
          rangeNodes,
        );

        assert.equal(
          element.innerHTML,
          '<div id="x-tool"></div><!--my comment--><!--hologram-html--><b>x</b><!--/hologram-html-->',
        );
      });

      it("adopts an element whose rendered attribute value holds carriage returns", () => {
        const {element, patched} = adoptIn(
          "head",
          [
            vnode(
              "meta",
              {attrs: {name: "description", content: "a\r\nb\rc"}, key: "k1"},
              [],
            ),
          ],
          '<meta name="description" content="other"><meta name="description" content="a\r\nb\rc">',
        );

        const metas = Array.from(element.children);

        assert.equal(metas[1].getAttribute("content"), "a\nb\nc");

        const booted = patched();

        assert.deepStrictEqual(Array.from(element.children), metas);
        assert.equal(booted.children[0].elm, metas[1]);
        assert.equal(metas[0].getAttribute("content"), "other");
      });

      it("adopts a script with an empty source", () => {
        const {element, patched} = adoptIn(
          "head",
          [
            vnode(
              "script",
              {attrs: {}, hologramScript: {code: null, src: ""}, key: "k1"},
              [],
            ),
          ],
          '<script src=""></script><meta name="x-tool">',
        );

        const nodes = Array.from(element.children);

        patched();

        assert.deepStrictEqual(Array.from(element.children), nodes);
      });

      it("adopts each of two identical scripts, though the render numbers the repeat's key", () => {
        const scriptVnode = () =>
          vnode(
            "script",
            {
              attrs: {},
              hologramScript: {code: null, src: "/my.js"},
              key: "__hologramScript__:/my.js",
            },
            [],
          );

        const renderedChildren = Vdom.dedupeKeys([
          scriptVnode(),
          scriptVnode(),
        ]);

        const {element, patched} = adoptIn(
          "head",
          renderedChildren,
          '<script src="/my.js"></script><script src="/my.js"></script>',
        );

        const scripts = Array.from(element.children);

        patched();

        assert.deepStrictEqual(Array.from(element.children), scripts);
      });

      it("adopts an inline script whose rendered code holds carriage returns", () => {
        const {element, patched} = adoptIn(
          "head",
          [
            vnode(
              "script",
              {
                attrs: {},
                hologramScript: {code: "a();\r\nb();", src: null},
                key: "__hologramScript__:a();\r\nb();",
              },
              [],
            ),
          ],
          "<script>a();\r\nb();</script>",
        );

        const scripts = Array.from(element.children);

        patched();

        assert.deepStrictEqual(Array.from(element.children), scripts);
      });

      it("adopts an inline script whose rendered code is empty", () => {
        const {element, patched} = adoptIn(
          "head",
          [
            vnode(
              "script",
              {attrs: {}, hologramScript: {code: "", src: null}, key: "k1"},
              [],
            ),
          ],
          "<script></script>",
        );

        const scripts = Array.from(element.children);

        patched();

        assert.deepStrictEqual(Array.from(element.children), scripts);
      });

      it("removes Hologram's own nodes the render no longer has", () => {
        const layoutMetaA = vnode("meta", {attrs: {name: "a"}, key: "k1"}, []);
        const layoutMetaB = vnode("meta", {attrs: {name: "b"}, key: "k2"}, []);

        const {element, patched} = adoptIn(
          "head",
          [layoutMetaA, layoutMetaB],
          '<!--my_comment--><meta name="a"><meta name="b"><meta name="x-tool">',
        );

        const [serverMetaA, serverMetaB, foreignMeta] = element.children;

        const booted = patched();

        // The comment the render passed over is Hologram's, so the boot patch removes it.
        assert.equal(
          element.innerHTML,
          '<meta name="a"><meta name="b"><meta name="x-tool">',
        );

        patch(booted, vnode("head", {attrs: {}}, [layoutMetaB]));

        assert.deepStrictEqual(Array.from(element.children), [
          serverMetaB,
          foreignMeta,
        ]);

        assert.isNull(serverMetaA.parentNode);
      });

      it("leaves foreign elements alone through a later patch that adds a node", () => {
        const layoutMeta = vnode("meta", {attrs: {name: "a"}, key: "k1"}, []);

        const {element, patched} = adoptIn(
          "head",
          [layoutMeta],
          '<meta name="x-tool:first"><meta name="a"><meta name="x-tool:last">',
        );

        const [firstForeignMeta, , lastForeignMeta] = element.children;

        const booted = patched();

        patch(
          booted,
          vnode("head", {attrs: {}}, [
            layoutMeta,
            vnode("meta", {attrs: {name: "b"}, key: "k2"}, []),
          ]),
        );

        assert.equal(element.children.length, 4);
        assert.include(Array.from(element.children), firstForeignMeta);
        assert.include(Array.from(element.children), lastForeignMeta);
        assert.isNotNull(element.querySelector('meta[name="b"]'));
      });

      it("removes a foreign element inside a layout element in the body", () => {
        const {element, patched} = adoptIn(
          "body",
          [
            vnode("div", {attrs: {id: "app"}, key: "k1"}, [
              vnode("p", {attrs: {}, key: "k2"}, []),
            ]),
          ],
          '<div id="app"><p></p><span id="x-tool"></span></div>',
        );

        patched();

        assert.equal(element.innerHTML, '<div id="app"><p></p></div>');
      });

      it("adopts and fixes a layout element whose attributes changed before boot", () => {
        const {element, patched} = adoptIn(
          "body",
          [vnode("div", {attrs: {class: "root"}, key: "k1"}, [])],
          '<div id="x-tool-start"></div>' +
            '<div class="root" style="color: red;"></div>' +
            '<div id="x-tool-end"></div>',
        );

        const divs = Array.from(element.children);

        patched();

        assert.deepStrictEqual(Array.from(element.children), divs);

        assert.equal(
          element.innerHTML,
          '<div id="x-tool-start"></div><div class="root"></div><div id="x-tool-end"></div>',
        );
      });

      it("adopts a details element closed before boot and opens it again", () => {
        const {element, patched} = adoptIn(
          "body",
          [vnode("details", {attrs: {open: true}, key: "k1"}, [])],
          '<div id="x-tool"></div><details></details>',
        );

        const nodes = Array.from(element.children);

        patched();

        assert.deepStrictEqual(Array.from(element.children), nodes);
        assert.isTrue(nodes[1].hasAttribute("open"));
      });

      it("adopts each of two identical layout elements when another tool changed the first", () => {
        const {element, patched} = adoptIn(
          "body",
          [
            vnode("div", {attrs: {}, key: "k1"}, []),
            vnode("div", {attrs: {}, key: "k2"}, []),
          ],
          "<div data-x-tool></div><div></div>",
        );

        const divs = Array.from(element.children);

        patched();

        assert.deepStrictEqual(Array.from(element.children), divs);
        assert.equal(element.innerHTML, "<div></div><div></div>");
      });

      it("adopts its own node for a bare layout element after a foreign one when a layout tag changed", () => {
        const {element, patched} = adoptIn(
          "body",
          [
            vnode("div", {attrs: {}, key: "k1"}, []),
            vnode("details", {attrs: {open: true}, key: "k2"}, []),
          ],
          '<div id="x-tool"></div><div></div><details></details>',
        );

        const nodes = Array.from(element.children);

        patched();

        assert.deepStrictEqual(Array.from(element.children), nodes);

        assert.equal(
          element.innerHTML,
          '<div id="x-tool"></div><div></div><details open=""></details>',
        );
      });

      it("adopts the element sharing more attributes when the differences tie", () => {
        const {element, patched} = adoptIn(
          "body",
          [vnode("div", {attrs: {class: "root"}, key: "k1"}, [])],
          '<div class="x-tool"></div><div class="root" style="color: red;"></div>',
        );

        const divs = Array.from(element.children);

        patched();

        assert.deepStrictEqual(Array.from(element.children), divs);

        assert.equal(
          element.innerHTML,
          '<div class="x-tool"></div><div class="root"></div>',
        );
      });

      it("doesn't pair a script without a resource key with a script loading something else", () => {
        const {element, patched} = adoptIn(
          "head",
          [
            vnode(
              "script",
              {attrs: {}, hologramScript: {code: "", src: null}, key: "k1"},
              [],
            ),
          ],
          '<script src="/x-tool.js"></script><script></script>',
        );

        const nodes = Array.from(element.children);
        const booted = patched();

        assert.deepStrictEqual(Array.from(element.children), nodes);
        assert.equal(booted.children[0].elm, nodes[1]);
      });

      it("doesn't pair a script without a resource key with a script running other code", () => {
        const {element, patched} = adoptIn(
          "head",
          [
            vnode(
              "script",
              {attrs: {}, hologramScript: {code: "", src: null}, key: "k1"},
              [],
            ),
          ],
          "<script>xTool();</script><script></script>",
        );

        const nodes = Array.from(element.children);
        const booted = patched();

        assert.deepStrictEqual(Array.from(element.children), nodes);
        assert.equal(booted.children[0].elm, nodes[1]);
      });

      it("doesn't pair an inline script with the only script on the page, whose code is another tool's", () => {
        const {element, patched} = adoptIn(
          "head",
          [
            vnode(
              "script",
              {attrs: {}, hologramScript: {code: "", src: null}, key: "k1"},
              [],
            ),
          ],
          "<script>xTool();</script>",
        );

        const [foreignScript] = element.children;
        const booted = patched();

        assert.equal(element.children.length, 2);
        assert.equal(element.children[0], foreignScript);
        assert.equal(foreignScript.textContent, "xTool();");
        assert.notEqual(booted.children[0].elm, foreignScript);
        assert.equal(booted.children[0].elm.textContent, "");
      });

      it("doesn't pair a script without a resource key with the only script on the page, which loads something else", () => {
        const {element, patched} = adoptIn(
          "head",
          [
            vnode(
              "script",
              {attrs: {}, hologramScript: {code: "", src: null}, key: "k1"},
              [],
            ),
          ],
          '<script src="/x-tool.js"></script>',
        );

        const [foreignScript] = element.children;
        const booted = patched();

        assert.equal(element.children.length, 2);
        assert.equal(element.children[0], foreignScript);
        assert.equal(foreignScript.getAttribute("src"), "/x-tool.js");
        assert.notEqual(booted.children[0].elm, foreignScript);
      });

      it("pairs with the fewest differences before the most shared attributes", () => {
        const {element, patched} = adoptIn(
          "body",
          [
            vnode("div", {attrs: {class: "a"}, key: "k1"}, []),
            vnode("details", {attrs: {open: true}, key: "k2"}, []),
          ],
          '<div class="other"></div><div class="a" data-x data-y></div><details></details>',
        );

        const nodes = Array.from(element.children);
        const booted = patched();

        assert.deepStrictEqual(Array.from(element.children), nodes);
        assert.equal(booted.children[0].elm, nodes[0]);
      });

      it("pairs a stylesheet with its own link rather than a link another tool added to preload the same file", () => {
        const {element, patched} = adoptIn(
          "head",
          [
            vnode(
              "link",
              {
                attrs: {rel: "stylesheet", href: "/app.css"},
                key: "__hologramLink__:/app.css",
              },
              [],
            ),
          ],
          '<link rel="preload" href="/app.css" as="style"><link rel="stylesheet" href="/app.css">',
        );

        const [preload, stylesheet] = element.children;
        const booted = patched();

        assert.deepStrictEqual(Array.from(element.children), [
          preload,
          stylesheet,
        ]);

        assert.equal(booted.children[0].elm, stylesheet);
        assert.equal(preload.getAttribute("rel"), "preload");
      });

      it("pairs a stylesheet with its own link rather than a link another tool added before it to load the same file for print", () => {
        const {element, patched} = adoptIn(
          "head",
          [
            vnode(
              "link",
              {
                attrs: {rel: "stylesheet", href: "/app.css"},
                key: "__hologramLink__:/app.css",
              },
              [],
            ),
          ],
          '<link rel="stylesheet" href="/app.css" media="print"><link rel="stylesheet" href="/app.css">',
        );

        const [printLink, ownLink] = element.children;
        const booted = patched();

        assert.deepStrictEqual(Array.from(element.children), [
          printLink,
          ownLink,
        ]);

        assert.equal(booted.children[0].elm, ownLink);
        assert.equal(printLink.getAttribute("media"), "print");
      });

      it("pairs a stylesheet that gained attributes with its own link rather than a link another tool added after it to preload the same file", () => {
        const {element, patched} = adoptIn(
          "head",
          [
            vnode(
              "link",
              {
                attrs: {rel: "stylesheet", href: "/app.css"},
                key: "__hologramLink__:/app.css",
              },
              [],
            ),
          ],
          '<link rel="stylesheet" href="/app.css" data-x-a="1" data-x-b="1" data-x-c="1"><link rel="preload" href="/app.css" as="style">',
        );

        const [stylesheet, preload] = element.children;
        const booted = patched();

        assert.deepStrictEqual(Array.from(element.children), [
          stylesheet,
          preload,
        ]);

        assert.equal(booted.children[0].elm, stylesheet);
        assert.equal(preload.getAttribute("rel"), "preload");
        assert.equal(preload.getAttribute("as"), "style");
      });

      it("pairs a stylesheet whose attributes changed with its own link rather than a preload link for the same file whose attributes match it more closely", () => {
        const {element, patched} = adoptIn(
          "head",
          [
            vnode(
              "link",
              {
                attrs: {
                  rel: "stylesheet",
                  href: "/app.css",
                  media: "print",
                  title: "app",
                },
                key: "__hologramLink__:/app.css",
              },
              [],
            ),
          ],
          '<link rel="stylesheet" href="/app.css" media="all"><link rel="preload" href="/app.css" as="style" media="print" title="app">',
        );

        const [stylesheet, preload] = element.children;
        const booted = patched();

        assert.deepStrictEqual(Array.from(element.children), [
          stylesheet,
          preload,
        ]);

        assert.equal(booted.children[0].elm, stylesheet);
        assert.equal(preload.getAttribute("rel"), "preload");
      });

      it("pairs a preload link with the stylesheet it turned into", () => {
        const {element, patched} = adoptIn(
          "head",
          [
            vnode(
              "link",
              {
                attrs: {rel: "preload", href: "/app.css", as: "style"},
                key: "__hologramLink__:/app.css",
              },
              [],
            ),
          ],
          '<link rel="stylesheet" href="/app.css" as="style">',
        );

        const [stylesheet] = element.children;
        const booted = patched();

        assert.deepStrictEqual(Array.from(element.children), [stylesheet]);
        assert.equal(booted.children[0].elm, stylesheet);
      });

      it("pairs a stylesheet whose attributes changed before boot rather than a changed element of another type it can't pair along with", () => {
        const {element, patched} = adoptIn(
          "head",
          [
            vnode("meta", {attrs: {name: "a"}, key: "k1"}, []),
            vnode(
              "link",
              {
                attrs: {rel: "stylesheet", href: "/app.css", media: "print"},
                key: "__hologramLink__:/app.css",
              },
              [],
            ),
          ],
          '<link rel="stylesheet" href="/app.css" media="all"><meta name="b">',
        );

        const [stylesheet, meta] = element.children;
        const booted = patched();

        assert.equal(booted.children[1].elm, stylesheet);
        assert.notEqual(booted.children[0].elm, meta);
        assert.equal(meta.getAttribute("name"), "b");
      });

      it("pairs a layout element with the earliest of two elements it matches equally well", () => {
        const {element, patched} = adoptIn(
          "body",
          [
            vnode("p", {attrs: {}, key: "k1"}, []),
            vnode("div", {attrs: {class: "a"}, key: "k2"}, []),
          ],
          '<div class="a"></div><div class="a"></div>',
        );

        const [firstDiv, secondDiv] = element.children;
        const booted = patched();

        assert.equal(
          element.innerHTML,
          '<p></p><div class="a"></div><div class="a"></div>',
        );

        assert.equal(booted.children[1].elm, firstDiv);
        assert.equal(element.children[2], secondDiv);
      });

      it("pairs the earlier of two layout elements that match an element equally well with it", () => {
        const {element, mirrored} = adoptIn(
          "body",
          [
            vnode("div", {attrs: {class: "a"}, key: "k1"}, []),
            vnode("div", {attrs: {class: "a"}, key: "k2"}, []),
          ],
          '<span></span><div class="a"></div>',
        );

        assert.deepStrictEqual(
          mirrored.children.map((child) => [child.key, child.elm]),
          [["k1", element.children[1]]],
        );
      });

      it("keeps an exact match rather than pairing a missing layout element with a foreign one", () => {
        const {element, patched} = adoptIn(
          "body",
          [
            vnode("div", {attrs: {class: "a"}, key: "k1"}, []),
            vnode("div", {attrs: {class: "b"}, key: "k2"}, []),
          ],
          '<div id="ext-root"><p>x-tool</p></div><div class="a"></div>',
        );

        const [foreignDiv, layoutDiv] = element.children;

        patched();

        assert.equal(
          element.innerHTML,
          '<div id="ext-root"><p>x-tool</p></div><div class="a"></div><div class="b"></div>',
        );

        assert.equal(element.children[0], foreignDiv);
        assert.equal(element.children[1], layoutDiv);
      });

      it("keeps an exact match rather than pairing a missing layout element with a foreign one after it", () => {
        const {element, patched} = adoptIn(
          "body",
          [
            vnode("div", {attrs: {class: "b"}, key: "k1"}, []),
            vnode("div", {attrs: {class: "a"}, key: "k2"}, []),
          ],
          '<div class="a"></div><div id="ext-root"><p>x-tool</p></div>',
        );

        const [layoutDiv, foreignDiv] = element.children;

        patched();

        assert.equal(
          element.innerHTML,
          '<div class="b"></div><div class="a"></div><div id="ext-root"><p>x-tool</p></div>',
        );

        assert.equal(element.children[1], layoutDiv);
        assert.equal(element.children[2], foreignDiv);
      });

      it("doesn't pair the last layout element with a foreign one of the same type after it", () => {
        const {element, patched} = adoptIn(
          "body",
          [
            vnode("div", {attrs: {id: "main"}, key: "k1"}, ["Main"]),
            vnode("div", {attrs: {}, key: "k2"}, ["App"]),
          ],
          '<div id="main" data-x-tool>Main</div><div>App</div><div>Toolbar</div>',
        );

        const nodes = Array.from(element.children);

        patched();

        assert.equal(
          element.innerHTML,
          '<div id="main">Main</div><div>App</div><div>Toolbar</div>',
        );

        assert.deepStrictEqual(Array.from(element.children), nodes);
      });

      // Known limit: nothing tells a missing layout element apart from one whose attributes all
      // changed, so the foreign element in its place is taken for it and rewritten.
      it("pairs a missing layout element with a foreign one in its place when no exact match is at stake", () => {
        const {element, patched} = adoptIn(
          "body",
          [
            vnode("div", {attrs: {class: "a"}, key: "k1"}, []),
            vnode("div", {attrs: {class: "b"}, key: "k2"}, []),
          ],
          '<div class="a"></div><div id="ext-root"><p>x-tool</p></div>',
        );

        const nodes = Array.from(element.children);

        patched();

        assert.deepStrictEqual(Array.from(element.children), nodes);

        assert.equal(
          element.innerHTML,
          '<div class="a"></div><div class="b"></div>',
        );
      });

      it("raises on a range that lost its end comment and has a layout element after it", () => {
        // The render has the <div> before the range, so the <div> must not be claimed past the
        // range's start comment, which would leave the range nothing to pair with.
        assert.throws(
          () =>
            adoptIn(
              "body",
              [
                vnode("div", {attrs: {}, key: "k1"}, []),
                Vdom.trustedHtmlVnode("<b>a</b>", null),
              ],
              "<!--hologram-html--><b>a</b><div></div>",
            ),
          HologramRuntimeError,
          "trusted HTML was moved by the browser's HTML parser",
        );
      });

      it("doesn't pair a layout element with a foreign element of the same tag in another namespace", () => {
        const element = document.implementation.createHTMLDocument("").body;

        element.innerHTML = '<a href="/help" data-x-tool></a>';

        const svgLink = element.ownerDocument.createElementNS(
          "http://www.w3.org/2000/svg",
          "a",
        );

        svgLink.setAttribute("href", "/help");
        element.append(svgLink);

        const [layoutLink] = element.children;

        const rendered = vnode("body", {attrs: {}}, [
          vnode("a", {attrs: {href: "/help"}, key: "k1"}, []),
        ]);

        const booted = patch(Vdom.mirror(rendered, element), rendered);

        assert.equal(booted.children[0].elm, layoutLink);
        assert.deepStrictEqual(Array.from(element.children), [
          layoutLink,
          svgLink,
        ]);
      });

      it("adopts layout svg and math elements", () => {
        const {element, patched} = adoptIn(
          "body",
          [
            vnode("svg", {attrs: {id: "s"}, key: "k1"}, []),
            vnode("math", {attrs: {id: "m"}, key: "k2"}, []),
          ],
          '<div id="x-tool"></div><svg id="s"></svg><math id="m"></math>',
        );

        const nodes = Array.from(element.children);

        const booted = patched();

        assert.deepStrictEqual(Array.from(element.children), nodes);
        assert.equal(booted.children[0].elm, nodes[1]);
        assert.equal(booted.children[1].elm, nodes[2]);
      });

      it("pairs layout elements far from where the page has them", () => {
        const renderedChildren = Array.from({length: 25}, (_item, index) =>
          vnode("div", {attrs: {id: `a${index}`}, key: `k${index}`}, []),
        );

        const toolHtml = '<div class="x-tool"></div>'.repeat(15);

        const layoutHtml = Array.from({length: 10}, (_item, index) =>
          index === 5
            ? '<div id="a5" data-x-tool></div>'
            : `<div id="a${index}"></div>`,
        ).join("");

        const {element, mirrored} = adoptIn(
          "body",
          renderedChildren,
          toolHtml + layoutHtml,
        );
        const nodes = Array.from(element.children);

        const claims = mirrored.children.map((child) => [
          child.key,
          nodes.indexOf(child.elm),
        ]);
        const expected = Array.from({length: 10}, (_item, index) => [
          `k${index}`,
          index + 15,
        ]);

        assert.deepStrictEqual(claims, expected);
      });

      describe("pairing on random pages", () => {
        // A seeded generator, so a failure names a page that can be run again.
        const randomGenerator = (seed) => {
          let state = seed;

          return () => {
            state = (state + 0x6d2b79f5) | 0;
            let value = Math.imul(state ^ (state >>> 15), 1 | state);
            value ^= value + Math.imul(value ^ (value >>> 7), 61 | value);
            return ((value ^ (value >>> 14)) >>> 0) / 4294967296;
          };
        };

        const attrsChoices = [
          {},
          {class: "a"},
          {class: "b"},
          {id: "x"},
          {class: "a", id: "x"},
          {"data-x-tool": true},
        ];

        const randomItem = (random) => {
          const pick = (list) => list[Math.floor(random() * list.length)];
          const kind = random();

          if (kind < 0.15) {
            return {
              attrs: {href: pick(["/a.css", "/b.css"]), rel: "stylesheet"},
              tag: "link",
            };
          }

          if (kind < 0.25) {
            return {attrs: {name: "q", value: pick(["1", "2"])}, tag: "input"};
          }

          if (kind < 0.35) {
            return {attrs: {}, tag: "style", text: pick(["p {}", "a {}"])};
          }

          return {
            attrs: {...pick(attrsChoices)},
            tag: pick(["div", "p"]),
            text: "",
          };
        };

        const changedItem = (random, item) => {
          const attrs = {...item.attrs};
          const change = random();

          if (change < 0.4) {
            attrs["data-x-tool"] = true;
          } else if (change < 0.7) {
            attrs.class = ["a", "b", "c"][Math.floor(random() * 3)];
          } else {
            delete attrs.id;
          }

          return {...item, attrs};
        };

        const itemHtml = (item) => {
          const attrs = Object.entries(item.attrs)
            .map(([name, value]) =>
              value === true ? ` ${name}` : ` ${name}="${value}"`,
            )
            .join("");

          return item.tag === "link" || item.tag === "input"
            ? `<${item.tag}${attrs}>`
            : `<${item.tag}${attrs}>${item.text}</${item.tag}>`;
        };

        const itemVnode = (item, index) => {
          if (item.tag === "link") {
            return vnode(
              "link",
              {
                attrs: {...item.attrs},
                key: `__hologramLink__:${item.attrs.href}`,
              },
              [],
            );
          }

          if (item.tag === "input") {
            const {value, ...attrs} = item.attrs;

            return vnode(
              "input",
              {attrs, hologramFormInputValue: value, key: `k${index}`},
              [],
            );
          }

          return vnode(
            item.tag,
            {attrs: {...item.attrs}, key: `k${index}`},
            item.text ? [item.text] : [],
          );
        };

        // How a rendered element and a page element pair, worked out from what generated them: the
        // attributes that differ, plus one for a <style> whose text differs. A link pairs only with
        // a link of its URL, and always as an exact pair, a <style> pairs exactly with one of its
        // text, and an input's value isn't compared.
        const itemScore = (renderedItem, pageItem) => {
          if (
            renderedItem.tag !== pageItem.tag ||
            (renderedItem.tag === "link" &&
              renderedItem.attrs.href !== pageItem.attrs.href)
          ) {
            return null;
          }

          const comparable = (attrs) =>
            Object.entries(attrs).filter(
              ([name]) => !(renderedItem.tag === "input" && name === "value"),
            );

          const pageAttrs = new Map(comparable(pageItem.attrs));
          const renderedAttrs = new Map(comparable(renderedItem.attrs));
          let differences = 0;
          let shared = 0;

          for (const [name, value] of renderedAttrs) {
            pageAttrs.get(name) === value ? (shared += 1) : (differences += 1);
          }

          // A link counts no attribute only the page element has, as another tool can add those,
          // except a media attribute, which decides when the stylesheet applies.
          if (renderedItem.tag === "link") {
            if (pageAttrs.has("media") && !renderedAttrs.has("media")) {
              differences += 1;
            }

            return {differences, exact: true, shared};
          }

          for (const name of pageAttrs.keys()) {
            differences += renderedAttrs.has(name) ? 0 : 1;
          }

          if (renderedItem.tag === "style") {
            return renderedItem.text === pageItem.text
              ? {differences, exact: true, shared}
              : {differences: differences + 1, exact: false, shared};
          }

          return {differences, exact: differences === 0, shared};
        };

        const isExact = (renderedItem, pageItem) =>
          itemScore(renderedItem, pageItem)?.differences === 0;

        // The page element each rendered element is paired with, or -1, by a search of every
        // pairing: the first page element after the last one that matches exactly when every
        // rendered element has one, otherwise the leading exact matches in place, then the most
        // exact pairs, the most pairs, the fewest differences and the most shared attributes, a
        // rendered element taking the earliest page element it can among pairings that tie.
        const expectedIndexes = (renderedItems, pageItems, caseLabel) => {
          const firstExact = [];
          let searchIndex = 0;

          for (const renderedItem of renderedItems) {
            while (
              searchIndex < pageItems.length &&
              !isExact(renderedItem, pageItems[searchIndex])
            ) {
              searchIndex += 1;
            }

            if (searchIndex === pageItems.length) {
              break;
            }

            firstExact.push(searchIndex);
            searchIndex += 1;
          }

          if (firstExact.length === renderedItems.length) {
            return firstExact;
          }

          const indexes = renderedItems.map(() => -1);
          let leadCount = 0;

          while (
            leadCount < Math.min(renderedItems.length, pageItems.length) &&
            isExact(renderedItems[leadCount], pageItems[leadCount])
          ) {
            indexes[leadCount] = leadCount;
            leadCount += 1;
          }

          const compare = (left, right) =>
            left.exactPairs - right.exactPairs ||
            left.pairs - right.pairs ||
            right.differences - left.differences ||
            left.shared - right.shared;

          const memo = new Map();

          const best = (i, j) => {
            if (i === renderedItems.length || j === pageItems.length) {
              return {
                differences: 0,
                exactPairs: 0,
                pairs: 0,
                pairsRendered: false,
                shared: 0,
                step: null,
              };
            }

            const memoKey = `${i},${j}`;

            if (memo.has(memoKey)) {
              return memo.get(memoKey);
            }

            const skippedPage = best(i, j + 1);
            const skippedRendered = best(i + 1, j);

            // Of pairings that score the same, rendered element i takes the earliest page element
            // it can, so skipping page element j wins a tie when rendered element i still takes
            // one after it.
            const order = compare(skippedPage, skippedRendered);

            let result =
              order > 0 || (order === 0 && skippedPage.pairsRendered)
                ? {...skippedPage, step: "page"}
                : {...skippedRendered, pairsRendered: false, step: "rendered"};

            const score = itemScore(renderedItems[i], pageItems[j]);

            if (score !== null) {
              const next = best(i + 1, j + 1);

              const paired = {
                differences: next.differences + score.differences,
                exactPairs: next.exactPairs + (score.exact ? 1 : 0),
                pairs: next.pairs + 1,
                pairsRendered: true,
                shared: next.shared + score.shared,
                step: "pair",
              };

              if (compare(paired, result) >= 0) {
                result = paired;
              }
            }

            memo.set(memoKey, result);

            return result;
          };

          // The best pairing of the rendered elements with the page elements, both from the given
          // index on, found by listing every pairing in turn: every rendered element is either left
          // out or paired with a page element after the one the element before it took. Returned as
          // the page index each rendered element takes, -1 for none. Of pairings that score the
          // same, it keeps the one whose first rendered element takes the earliest page element,
          // then the second, and so on, a rendered element left out coming after any it can take,
          // as the pairing's own rule says, so a tie the search and the reference both settle
          // another way is caught.
          const listedBest = (fromIndex) => {
            const isEarlier = (left, right) => {
              for (let index = 0; index < left.length; index += 1) {
                const leftIndex = left[index] === -1 ? Infinity : left[index];
                const rightIndex =
                  right[index] === -1 ? Infinity : right[index];

                if (leftIndex !== rightIndex) {
                  return leftIndex < rightIndex;
                }
              }

              return false;
            };

            let bestScore = null;
            let bestIndexes = null;
            const taken = [];

            const visit = (i, j, score) => {
              if (i === renderedItems.length || j === pageItems.length) {
                const listedIndexes = [
                  ...taken,
                  ...Array(renderedItems.length - i).fill(-1),
                ];

                const order =
                  bestScore === null ? 1 : compare(score, bestScore);

                if (
                  order > 0 ||
                  (order === 0 && isEarlier(listedIndexes, bestIndexes))
                ) {
                  bestScore = score;
                  bestIndexes = listedIndexes;
                }

                return;
              }

              for (let k = j; k < pageItems.length; k += 1) {
                const pairScore = itemScore(renderedItems[i], pageItems[k]);

                if (pairScore !== null) {
                  taken.push(k);

                  visit(i + 1, k + 1, {
                    differences: score.differences + pairScore.differences,
                    exactPairs: score.exactPairs + (pairScore.exact ? 1 : 0),
                    pairs: score.pairs + 1,
                    shared: score.shared + pairScore.shared,
                  });

                  taken.pop();
                }
              }

              taken.push(-1);
              visit(i + 1, j, score);
              taken.pop();
            };

            visit(fromIndex, fromIndex, {
              differences: 0,
              exactPairs: 0,
              pairs: 0,
              shared: 0,
            });

            return bestIndexes;
          };

          let i = leadCount;
          let j = leadCount;

          while (i < renderedItems.length && j < pageItems.length) {
            const {step} = best(i, j);

            if (step === "pair") {
              indexes[i] = j;
              i += 1;
              j += 1;
            } else if (step === "page") {
              j += 1;
            } else {
              i += 1;
            }
          }

          // On small pages, the pairing the search found is checked against the one listing every
          // pairing finds.
          if (
            renderedItems.length - leadCount <= 6 &&
            pageItems.length - leadCount <= 12
          ) {
            assert.deepStrictEqual(
              indexes.slice(leadCount),
              listedBest(leadCount),
              caseLabel,
            );
          }

          return indexes;
        };

        // Rendered elements with a page made from them: some left out, some changed, some twice,
        // with other tools' elements in between.
        const randomCase = (random, maxCount) => {
          const renderedItems = Array.from(
            {length: Math.floor(random() * (maxCount + 1))},
            () => randomItem(random),
          );

          const pageItems = random() < 0.3 ? [randomItem(random)] : [];

          for (const item of renderedItems) {
            const roll = random();

            if (roll >= 0.15) {
              pageItems.push(roll < 0.35 ? changedItem(random, item) : item);
            }

            if (random() < 0.15) {
              pageItems.push(item);
            }

            if (random() < 0.2) {
              pageItems.push(randomItem(random));
            }
          }

          return {pageItems, renderedItems};
        };

        const checkCases = (seed, caseCount, maxCount) => {
          const random = randomGenerator(seed);

          for (let index = 0; index < caseCount; index += 1) {
            const {pageItems, renderedItems} = randomCase(random, maxCount);
            const html = pageItems.map(itemHtml).join("");
            // As the renderer hands them over, with a repeated link's key numbered.
            const renderedChildren = Vdom.finalizeChildren(
              renderedItems.map(itemVnode),
            );
            const {element, mirrored} = adoptIn("body", renderedChildren, html);
            const nodes = Array.from(element.childNodes);
            const caseLabel = `seed ${seed}, case ${index}: ${html}`;

            const claims = mirrored.children.map((child) => [
              child.key,
              nodes.indexOf(child.elm),
            ]);

            const expectedClaims = expectedIndexes(
              renderedItems,
              pageItems,
              caseLabel,
            )
              .map((pageIndex, renderedIndex) => [
                renderedChildren[renderedIndex].key,
                pageIndex,
              ])
              .filter(([_key, pageIndex]) => pageIndex !== -1);

            assert.deepStrictEqual(claims, expectedClaims, caseLabel);
          }
        };

        it("pairs as a search of every pairing does on small pages", () => {
          checkCases(1, 300, 8);
        });

        it("pairs as a search of every pairing does on bigger pages", () => {
          checkCases(2, 60, 30);
        });
      });

      // Known limit: nothing tells the two apart, so the content shows twice. The changed details
      // element has the pairing run.
      it("takes a foreign element identical to the layout's and placed before it for the layout's", () => {
        const {element, patched} = adoptIn(
          "body",
          [
            vnode("div", {attrs: {}, key: "k1"}, ["my_content"]),
            vnode("details", {attrs: {open: true}, key: "k2"}, []),
          ],
          "<div></div><div>my_content</div><details></details>",
        );

        const [foreignDiv, layoutDiv, details] = element.children;

        patched();

        assert.deepStrictEqual(Array.from(element.children), [
          foreignDiv,
          layoutDiv,
          details,
        ]);

        assert.equal(foreignDiv.textContent, "my_content");
        assert.equal(layoutDiv.textContent, "my_content");
      });

      it("doesn't pair a layout element with an element on the other side of a trusted HTML range", () => {
        const html =
          '<div class="root" style="color: red;"></div>' +
          "<!--hologram-html--><b>x</b><!--/hologram-html-->" +
          '<div class="root" style="color: blue;"></div>';

        const {element, patched} = adoptIn(
          "body",
          [
            Vdom.trustedHtmlVnode("<b>x</b>", null),
            vnode("div", {attrs: {class: "root"}, key: "k1"}, []),
          ],
          html,
        );

        const nodes = Array.from(element.childNodes);

        patched();

        assert.deepStrictEqual(Array.from(element.childNodes), nodes);

        assert.equal(
          element.innerHTML,
          '<div class="root" style="color: red;"></div>' +
            "<!--hologram-html--><b>x</b><!--/hologram-html-->" +
            '<div class="root"></div>',
        );
      });

      // Another tool removed the first trusted HTML range, so the page's only range is the
      // render's second one.
      it("adopts an element before a trusted HTML range when the page lacks a range before it", () => {
        const {element, patched} = adoptIn(
          "body",
          [
            Vdom.trustedHtmlVnode("<b>a</b>", null),
            vnode("input", {attrs: {name: "q"}, key: "k1"}, []),
            Vdom.trustedHtmlVnode("<i>b</i>", null),
          ],
          '<input name="q"><!--hologram-html--><i>b</i><!--/hologram-html-->',
        );

        const input = element.querySelector("input");

        patched();

        const inputs = element.querySelectorAll("input");

        assert.equal(inputs.length, 1);
        assert.strictEqual(inputs[0], input);
      });

      // Another tool removed the first trusted HTML range, so the page's only range is the
      // render's second one.
      it("shows each trusted HTML range's own content when the page lacks a range before it", () => {
        const {element, patched} = adoptIn(
          "body",
          [
            Vdom.trustedHtmlVnode("<b>a</b>", null),
            Vdom.trustedHtmlVnode("<i>b</i>", null),
          ],
          "<!--hologram-html--><i>b</i><!--/hologram-html-->",
        );

        patched();

        assert.equal(
          element.innerHTML,
          "<!--hologram-html--><b>a</b><!--/hologram-html-->" +
            "<!--hologram-html--><i>b</i><!--/hologram-html-->",
        );
      });

      // The browser's parser moved a range's end out, and another tool removed the other range.
      it("raises when the browser's parser split a range and the page lacks another range", () => {
        assert.throws(
          () =>
            adoptIn(
              "body",
              [
                Vdom.trustedHtmlVnode("<b>a</b>", null),
                Vdom.trustedHtmlVnode("<i>b</i>", null),
              ],
              "<!--hologram-html--><b>a</b>",
            ),
          HologramRuntimeError,
          "trusted HTML was moved by the browser's HTML parser, because it isn't valid HTML where it's placed, like a <div> inside a <p> - see https://hologram.page/docs/template-syntax",
        );
      });

      // The browser's parser moved a range's content out, and another tool removed the other range.
      it("raises when the browser's parser emptied a range and the page lacks another range", () => {
        assert.throws(
          () =>
            adoptIn(
              "body",
              [
                Vdom.trustedHtmlVnode("<b>a</b>", null),
                Vdom.trustedHtmlVnode("<i>b</i>", null),
              ],
              "<!--hologram-html--><!--/hologram-html-->",
            ),
          HologramRuntimeError,
          "trusted HTML was moved by the browser's HTML parser, because it isn't valid HTML where it's placed, like a <div> inside a <p> - see https://hologram.page/docs/template-syntax",
        );
      });

      it("adopts an empty trusted HTML range when the page lacks another range", () => {
        const {element, patched} = adoptIn(
          "body",
          [
            Vdom.trustedHtmlVnode("", null),
            Vdom.trustedHtmlVnode("<i>b</i>", null),
          ],
          "<!--hologram-html--><!--/hologram-html-->",
        );

        patched();

        assert.equal(
          element.innerHTML,
          "<!--hologram-html--><!--/hologram-html-->" +
            "<!--hologram-html--><i>b</i><!--/hologram-html-->",
        );
      });
    });

    describe("attributes of html, head and body", () => {
      const renderDocument = (htmlAttrs, headAttrs, bodyAttrs) =>
        vnode("html", {attrs: htmlAttrs}, [
          vnode("head", {attrs: headAttrs}, []),
          vnode("body", {attrs: bodyAttrs}, []),
        ]);

      // Mirror against a document of its own, then run the boot patch the way
      // PageRender.render() does.
      const bootDocument = (doc, rendered) => {
        const mirrored = Vdom.mirror(rendered, doc.documentElement);

        return Vdom.patchVirtualDocument(mirrored, rendered);
      };

      const attrsOf = (element) =>
        Object.fromEntries(
          Array.from(element.attributes).map((attr) => [attr.name, attr.value]),
        );

      it("leaves foreign attributes alone through the boot patch and a later one", () => {
        const doc = document.implementation.createHTMLDocument();

        doc.documentElement.setAttribute("class", "dark");
        doc.documentElement.setAttribute("lang", "a");
        doc.head.setAttribute("data-x-tool", "1");
        doc.head.setAttribute("id", "a");
        doc.body.setAttribute("data-gr-ext-installed", "");
        doc.body.setAttribute("class", "a");

        const booted = bootDocument(
          doc,
          renderDocument({lang: "a"}, {id: "a"}, {class: "a"}),
        );

        const expectedAttrs = (value) => [
          {class: "dark", lang: value},
          {"data-x-tool": "1", id: value},
          {"data-gr-ext-installed": "", class: value},
        ];

        const actualAttrs = () =>
          [doc.documentElement, doc.head, doc.body].map(attrsOf);

        assert.deepStrictEqual(actualAttrs(), expectedAttrs("a"));

        Vdom.patchVirtualDocument(
          booted,
          renderDocument({lang: "b"}, {id: "b"}, {class: "b"}),
        );

        assert.deepStrictEqual(actualAttrs(), expectedAttrs("b"));
      });

      it("corrects a rendered attribute whose value differs on the page", () => {
        const doc = document.implementation.createHTMLDocument();

        doc.documentElement.setAttribute("lang", "de");
        doc.head.setAttribute("id", "x");
        doc.body.setAttribute("class", "x");

        const rendered = renderDocument({lang: "en"}, {id: "a"}, {class: "a"});

        bootDocument(doc, rendered);

        assert.deepStrictEqual(attrsOf(doc.documentElement), {lang: "en"});
        assert.deepStrictEqual(attrsOf(doc.head), {id: "a"});
        assert.deepStrictEqual(attrsOf(doc.body), {class: "a"});
      });

      it("removes a rendered attribute a later render drops", () => {
        const doc = document.implementation.createHTMLDocument();

        doc.documentElement.setAttribute("lang", "en");
        doc.head.setAttribute("id", "a");
        doc.body.setAttribute("class", "a");

        const rendered = renderDocument({lang: "en"}, {id: "a"}, {class: "a"});
        const booted = bootDocument(doc, rendered);

        Vdom.patchVirtualDocument(booted, renderDocument({}, {}, {}));

        assert.deepStrictEqual(attrsOf(doc.documentElement), {});
        assert.deepStrictEqual(attrsOf(doc.head), {});
        assert.deepStrictEqual(attrsOf(doc.body), {});
      });
    });
  });

  describe("patchModules", () => {
    const patch = init(Vdom.patchModules, Vdom.domApi);

    const create = (sel) => {
      const container = document.createElement("div");
      document.body.appendChild(container);

      const rendered = vnode("div", {attrs: {}}, [vnode(sel, {attrs: {}}, [])]);
      patch(container, rendered);

      return container.firstChild;
    };

    afterEach(() => {
      App.cspNonce = null;
    });

    it("sets the document's nonce on a created script element", () => {
      App.cspNonce = "my_nonce";

      assert.equal(create("script").nonce, "my_nonce");
    });

    it("sets the document's nonce on a created style element", () => {
      App.cspNonce = "my_nonce";

      assert.equal(create("style").nonce, "my_nonce");
    });

    it("sets the document's nonce on a created link element", () => {
      App.cspNonce = "my_nonce";

      assert.equal(create("link").nonce, "my_nonce");
    });

    it("sets no nonce on a created element of another kind", () => {
      App.cspNonce = "my_nonce";

      assert.equal(create("img").nonce, "");
    });

    it("sets no nonce when the document has none", () => {
      assert.equal(create("script").nonce, "");
    });

    describe("attributes", () => {
      const render = (attrs) =>
        vnode("div", {attrs: {}}, [vnode("p", {attrs: attrs}, [])]);

      const mount = (attrs) => {
        const container = document.createElement("div");
        document.body.appendChild(container);

        const current = patch(container, render(attrs));

        return {current, element: container.firstChild};
      };

      it("are set, changed and removed", () => {
        const {current, element} = mount({
          class: "a",
          hidden: true,
          id: false,
          title: "b",
        });

        assert.equal(
          element.outerHTML,
          '<p class="a" hidden="" title="b"></p>',
        );

        patch(current, render({class: "c", hidden: false, id: "d"}));
        assert.equal(element.outerHTML, '<p class="c" id="d"></p>');
      });

      it("that didn't change aren't set again", () => {
        const {current, element} = mount({class: "a", id: "b"});
        const setSpy = sinon.spy(element, "setAttribute");

        patch(current, render({class: "a", id: "c"}));

        sinon.assert.calledOnceWithExactly(setSpy, "id", "c");
      });

      it("get the namespace their name asks for", () => {
        const {element} = mount({
          "x-data": "a",
          "xlink:href": "b",
          "xml:lang": "c",
          "xmlns:xlink": "http://www.w3.org/1999/xlink",
        });

        assert.deepStrictEqual(
          Array.from(element.attributes).map(({name, namespaceURI}) => [
            name,
            namespaceURI,
          ]),
          [
            ["x-data", null],
            ["xlink:href", "http://www.w3.org/1999/xlink"],
            ["xml:lang", "http://www.w3.org/XML/1998/namespace"],
            ["xmlns:xlink", "http://www.w3.org/2000/xmlns/"],
          ],
        );
      });
    });

    describe("event listeners", () => {
      const render = (on) =>
        vnode("div", {attrs: {}}, [vnode("p", {attrs: {}, on: on}, [])]);

      const mount = (on) => {
        const container = document.createElement("div");
        document.body.appendChild(container);

        const current = patch(container, render(on));

        return {current, element: container.firstChild};
      };

      it("call the handler with the event and the vnode", () => {
        const handler = sinon.spy();
        const {current, element} = mount({click: handler});
        const event = new window.Event("click");

        element.dispatchEvent(event);

        sinon.assert.calledOnceWithExactly(handler, event, current.children[0]);
        sinon.assert.calledOn(handler, current.children[0]);
      });

      it("call each handler of a list", () => {
        const handlers = [sinon.spy(), sinon.spy()];
        const {element} = mount({click: handlers});

        element.dispatchEvent(new window.Event("click"));

        sinon.assert.calledOnce(handlers[0]);
        sinon.assert.calledOnce(handlers[1]);
      });

      it("call the latest handler without being added again", () => {
        const handler = sinon.spy();
        const nextHandler = sinon.spy();
        const {current, element} = mount({click: handler});
        const addSpy = sinon.spy(element, "addEventListener");

        patch(current, render({click: nextHandler}));
        element.dispatchEvent(new window.Event("click"));

        sinon.assert.notCalled(addSpy);
        sinon.assert.notCalled(handler);
        sinon.assert.calledOnce(nextHandler);
      });

      it("are added and removed one by one", () => {
        const handler = sinon.spy();
        const {current, element} = mount({click: handler, focus: handler});
        const addSpy = sinon.spy(element, "addEventListener");
        const removeSpy = sinon.spy(element, "removeEventListener");

        patch(current, render({blur: handler, click: handler}));

        sinon.assert.calledOnceWithMatch(addSpy, "blur");
        sinon.assert.calledOnceWithMatch(removeSpy, "focus");
      });

      it("are removed with their element", () => {
        const handler = sinon.spy();
        const {current, element} = mount({click: handler});

        patch(current, vnode("div", {attrs: {}}, []));
        element.dispatchEvent(new window.Event("click"));

        sinon.assert.notCalled(handler);
      });
    });

    describe("a created script", () => {
      const createScript = (hologramScript) => {
        const container = document.createElement("div");
        document.body.appendChild(container);

        const rendered = vnode("div", {attrs: {}}, [
          vnode("script", {attrs: {}, hologramScript}, []),
        ]);

        patch(container, rendered);

        return container.firstChild;
      };

      afterEach(() => {
        delete globalThis.trustedTypes;
        TrustedTypes.cachedPolicy = undefined;
      });

      it("gets its URL", () => {
        const script = createScript({code: null, src: "/app.js"});

        assert.equal(script.getAttribute("src"), "/app.js");
        assert.equal(script.textContent, "");
      });

      it("gets its code", () => {
        const script = createScript({code: "go();", src: null});

        assert.isFalse(script.hasAttribute("src"));
        assert.equal(script.textContent, "go();");
      });

      it("gets its code inside an SVG, whose script element has no text property", () => {
        const container = document.createElement("div");
        document.body.appendChild(container);

        const svgNs = "http://www.w3.org/2000/svg";

        const rendered = vnode("div", {attrs: {}}, [
          vnode("svg", {attrs: {}, ns: svgNs}, [
            vnode(
              "script",
              {
                attrs: {},
                hologramScript: {code: "go();", src: null},
                ns: svgNs,
              },
              [],
            ),
          ]),
        ]);

        patch(container, rendered);

        const script = container.querySelector("script");

        assert.equal(script.namespaceURI, svgNs);
        assert.equal(script.textContent, "go();");
      });

      it("gets its URL and code through the Trusted Types policy", () => {
        const assigned = [];

        TrustedTypes.cachedPolicy = undefined;

        globalThis.trustedTypes = {
          createPolicy: (_name, rules) => ({
            createScript: (code) => {
              assigned.push(["script", code]);
              return rules.createScript(code);
            },
            createScriptURL: (url) => {
              assigned.push(["scriptUrl", url]);
              return rules.createScriptURL(url);
            },
          }),
        };

        createScript({code: "go();", src: "/app.js"});

        assert.deepStrictEqual(assigned, [
          ["scriptUrl", "/app.js"],
          ["script", "go();"],
        ]);
      });
    });
  });

  describe("forms whose fields hide their properties", () => {
    const patch = init(Vdom.patchModules, Vdom.domApi);

    const fieldVnode = (name) =>
      vnode("input", {attrs: {name: name}, key: name}, []);

    const formVnode = (children) => vnode("form", {attrs: {}}, children);

    const fieldsHtml = (names) =>
      names.map((name) => `<input name="${name}">`).join("");

    // Puts the given HTML in a div in the page, with the properties of each form in it hidden.
    const mount = (html) => {
      const container = document.createElement("div");
      container.innerHTML = html;
      document.body.appendChild(container);

      container.querySelectorAll("form").forEach(hideFormProperties);

      return container;
    };

    // Takes over the given HTML with the given children, as the first render of a page does, and
    // returns the div they're in, with a function patching the next children in.
    const boot = (children, html) => {
      const container = mount(html);
      const rendered = vnode("div", {attrs: {}}, children);
      let current = patch(Vdom.mirror(rendered, container), rendered);

      const update = (nextChildren) => {
        current = patch(current, vnode("div", {attrs: {}}, nextChildren));
      };

      return {container, update};
    };

    describe("taking over the page", () => {
      for (const name of ["attributes", "childNodes", "nodeType", "tagName"]) {
        it(`keeps a form with a field named ${name}, and the field`, () => {
          const html = `<form><input name="${name}"></form>`;
          const container = mount(html);
          const form = container.firstChild;
          const field = form.firstChild;

          const rendered = vnode("div", {attrs: {}}, [
            formVnode([fieldVnode(name)]),
          ]);

          patch(Vdom.mirror(rendered, container), rendered);

          assert.equal(container.innerHTML, html);
          assert.strictEqual(container.firstChild, form);
          assert.strictEqual(container.firstChild.firstChild, field);
        });
      }

      it("removes a form the render doesn't have", () => {
        const names = ["attributes", "childNodes", "localName", "nodeType"];

        const {container} = boot(
          [vnode("p", {attrs: {}}, [])],
          `<form>${fieldsHtml(names)}</form><p></p>`,
        );

        assert.equal(container.innerHTML, "<p></p>");
      });

      it("keeps a form directly in the body", () => {
        const names = [
          "attributes",
          "localName",
          "namespaceURI",
          "nodeType",
          "tagName",
          "textContent",
        ];

        const doc = document.implementation.createHTMLDocument();
        doc.body.innerHTML = `<form>${fieldsHtml(names)}</form>`;

        const form = doc.body.firstChild;
        hideFormProperties(form);

        const rendered = vnode("html", {attrs: {}}, [
          vnode("head", {attrs: {}}, []),
          vnode("body", {attrs: {}}, [formVnode(names.map(fieldVnode))]),
        ]);

        Vdom.patchVirtualDocument(
          Vdom.mirror(rendered, doc.documentElement),
          rendered,
        );

        assert.equal(doc.body.childNodes.length, 1);
        assert.strictEqual(doc.body.firstChild, form);
      });

      it("leaves a form another tool put directly in the body", () => {
        const doc = document.implementation.createHTMLDocument();
        doc.body.innerHTML = `<p></p><form>${fieldsHtml(["nodeType"])}</form>`;

        const form = doc.body.lastChild;
        hideFormProperties(form);

        const rendered = vnode("html", {attrs: {}}, [
          vnode("head", {attrs: {}}, []),
          vnode("body", {attrs: {}}, [vnode("p", {attrs: {}}, [])]),
        ]);

        Vdom.patchVirtualDocument(
          Vdom.mirror(rendered, doc.documentElement),
          rendered,
        );

        assert.equal(doc.body.childNodes.length, 2);
        assert.strictEqual(doc.body.lastChild, form);
      });
    });

    describe("later patches", () => {
      const names = [
        "appendChild",
        "insertBefore",
        "nextSibling",
        "parentNode",
        "removeChild",
      ];

      const fields = () => names.map(fieldVnode);

      it("add children", () => {
        const {container, update} = boot(
          [formVnode(fields())],
          `<form>${fieldsHtml(names)}</form>`,
        );

        const form = container.firstChild;

        update([
          formVnode([
            vnode("b", {attrs: {}, key: "b"}, []),
            ...fields(),
            vnode("i", {attrs: {}, key: "i"}, []),
          ]),
        ]);

        assert.equal(
          container.innerHTML,
          `<form><b></b>${fieldsHtml(names)}<i></i></form>`,
        );

        assert.strictEqual(container.firstChild, form);
      });

      it("move children", () => {
        const {container, update} = boot(
          [formVnode(fields())],
          `<form>${fieldsHtml(names)}</form>`,
        );

        const nodes = Array.from(container.querySelectorAll("input"));

        update([formVnode(fields().reverse())]);

        assert.deepStrictEqual(
          Array.from(container.querySelectorAll("input")),
          nodes.reverse(),
        );
      });

      it("remove children", () => {
        const {container, update} = boot(
          [formVnode([...fields(), vnode("p", {attrs: {}, key: "p"}, ["a"])])],
          `<form>${fieldsHtml(names)}<p>a</p></form>`,
        );

        update([formVnode(fields())]);

        assert.equal(container.innerHTML, `<form>${fieldsHtml(names)}</form>`);
      });

      it("move a sibling past the form", () => {
        const form = () => vnode("form", {attrs: {}, key: "form"}, fields());
        const paragraph = () => vnode("p", {attrs: {}, key: "p"}, []);
        const formHtml = `<form>${fieldsHtml(names)}</form>`;

        const {container, update} = boot(
          [paragraph(), form()],
          `<p></p>${formHtml}`,
        );

        const formNode = container.lastChild;

        update([form(), paragraph()]);

        assert.equal(container.innerHTML, `${formHtml}<p></p>`);
        assert.strictEqual(container.firstChild, formNode);
      });

      it("remove the form", () => {
        const {container, update} = boot(
          [formVnode(fields())],
          `<form>${fieldsHtml(names)}</form>`,
        );

        update([]);

        assert.equal(container.innerHTML, "");
      });

      it("change, add and remove attributes", () => {
        const names = ["removeAttribute", "setAttribute", "setAttributeNS"];

        const form = (attrs) =>
          vnode("form", {attrs: attrs}, names.map(fieldVnode));

        const {container, update} = boot(
          [form({class: "a", hidden: true, title: "b"})],
          `<form class="a" hidden="" title="b">${fieldsHtml(names)}</form>`,
        );

        const formNode = container.firstChild;

        update([
          form({class: "c", hidden: false, id: "d", "xlink:title": "e"}),
        ]);

        assert.strictEqual(container.firstChild, formNode);

        assert.equal(
          container.innerHTML,
          `<form class="c" id="d" xlink:title="e">${fieldsHtml(names)}</form>`,
        );

        update([form({"xlink:title": "f"})]);

        assert.equal(
          container.innerHTML,
          `<form xlink:title="f">${fieldsHtml(names)}</form>`,
        );

        update([form({})]);
        assert.equal(container.innerHTML, `<form>${fieldsHtml(names)}</form>`);
      });

      it("add, change and remove listeners", () => {
        const names = ["addEventListener", "removeEventListener"];

        const form = (on) =>
          vnode("form", {attrs: {}, on: on}, names.map(fieldVnode));

        const {container, update} = boot(
          [form({})],
          `<form>${fieldsHtml(names)}</form>`,
        );

        const formNode = container.firstChild;
        const handler = sinon.spy();
        const nextHandler = sinon.spy();

        update([form({submit: handler})]);
        formNode.dispatchEvent(new window.Event("submit"));
        sinon.assert.calledOnce(handler);

        update([form({submit: nextHandler})]);
        formNode.dispatchEvent(new window.Event("submit"));
        sinon.assert.calledOnce(handler);
        sinon.assert.calledOnce(nextHandler);

        const removeSpy = sinon.spy(
          window.EventTarget.prototype,
          "removeEventListener",
        );

        try {
          update([form({})]);
          sinon.assert.calledOnceWithMatch(removeSpy, "submit");
          assert.strictEqual(removeSpy.firstCall.thisValue, formNode);
        } finally {
          removeSpy.restore();
        }

        formNode.dispatchEvent(new window.Event("submit"));
        sinon.assert.calledOnce(nextHandler);
      });

      it("remove a form with a listener", () => {
        const handler = sinon.spy();

        const {container, update} = boot(
          [
            vnode("form", {attrs: {}, on: {submit: handler}}, [
              fieldVnode("removeEventListener"),
            ]),
          ],
          `<form>${fieldsHtml(["removeEventListener"])}</form>`,
        );

        const formNode = container.firstChild;

        update([]);
        assert.equal(container.innerHTML, "");

        formNode.dispatchEvent(new window.Event("submit"));
        sinon.assert.notCalled(handler);
      });

      it("move and remove a form with a field named hologramRangeEnd", () => {
        const form = () =>
          vnode("form", {attrs: {}, key: "form"}, [
            fieldVnode("hologramRangeEnd"),
          ]);

        const paragraph = () => vnode("p", {attrs: {}, key: "p"}, []);
        const formHtml = '<form><input name="hologramRangeEnd"></form>';

        const {container, update} = boot(
          [form(), paragraph()],
          `${formHtml}<p></p>`,
        );

        update([paragraph(), form()]);
        assert.equal(container.innerHTML, `<p></p>${formHtml}`);

        update([paragraph()]);
        assert.equal(container.innerHTML, "<p></p>");
      });
    });

    describe("trusted HTML inside a form", () => {
      const names = [
        "append",
        "attributes",
        "childNodes",
        "insertBefore",
        "localName",
        "namespaceURI",
        "nodeType",
        "removeChild",
      ];

      const rangeHtml = (html) =>
        `<!--hologram-html-->${html}<!--/hologram-html-->`;

      const formHtml = (html) => `<form>${fieldsHtml(names)}${html}</form>`;

      const form = (...children) =>
        formVnode([...names.map(fieldVnode), ...children]);

      it("is taken over and rewritten", () => {
        const {container, update} = boot(
          [form(Vdom.trustedHtmlVnode("<b>a</b>", null))],
          formHtml(rangeHtml("<b>a</b>")),
        );

        assert.equal(container.innerHTML, formHtml(rangeHtml("<b>a</b>")));

        update([form(Vdom.trustedHtmlVnode("<i>b</i>", null))]);
        assert.equal(container.innerHTML, formHtml(rangeHtml("<i>b</i>")));
      });

      it("is added and removed", () => {
        const {container, update} = boot([form()], formHtml(""));

        update([form(Vdom.trustedHtmlVnode("<b>a</b>", null))]);
        assert.equal(container.innerHTML, formHtml(rangeHtml("<b>a</b>")));

        update([form()]);
        assert.equal(container.innerHTML, formHtml(""));
      });

      // The parser drops a form tag inside a form, but keeps it inside a div.
      it("is parsed as a form's content", () => {
        const formNode = mount(formHtml("")).firstChild;

        const nodes = Vdom.parseTrustedHtml("<form><b>a</b></form>", formNode);

        assert.deepStrictEqual(
          nodes.map((node) => node.outerHTML),
          ["<b>a</b>"],
        );
      });

      it("is appended", () => {
        const formNode = mount(formHtml("")).firstChild;
        const range = Vdom.domApi.createElement(TRUSTED_HTML_SEL);

        Vdom.domApi.appendChild(formNode, range);

        assert.equal(formNode.outerHTML, formHtml(rangeHtml("")));
      });
    });

    describe("trusted HTML holding a form", () => {
      let innerHtml;

      // The HTML is parsed out of the test's reach, so the forms it holds get their properties
      // hidden as it's set, the form it's set on included.
      beforeEach(() => {
        Vdom.trustedHtmlParseCache.clear();

        innerHtml = Object.getOwnPropertyDescriptor(
          window.Element.prototype,
          "innerHTML",
        );

        Object.defineProperty(window.Element.prototype, "innerHTML", {
          ...innerHtml,
          set(html) {
            innerHtml.set.call(this, html);

            this.querySelectorAll("form").forEach(hideFormProperties);

            if (this instanceof window.HTMLFormElement) {
              hideFormProperties(this);
            }
          },
        });
      });

      afterEach(() => {
        Object.defineProperty(window.Element.prototype, "innerHTML", innerHtml);

        Vdom.trustedHtmlParseCache.clear();
      });

      it("is taken over, then rewritten", () => {
        const warnStub = sinon.stub(console, "warn");

        const names = ["isEqualNode", "nextSibling", "nodeType", "remove"];

        const html = `<form>${fieldsHtml(names)}</form><p>a</p>`;

        try {
          const {container, update} = boot(
            [Vdom.trustedHtmlVnode(html, null)],
            `<!--hologram-html-->${html}<!--/hologram-html-->`,
          );

          sinon.assert.notCalled(warnStub);

          update([Vdom.trustedHtmlVnode("<b>b</b>", null)]);

          assert.equal(
            container.innerHTML,
            "<!--hologram-html--><b>b</b><!--/hologram-html-->",
          );
        } finally {
          warnStub.restore();
        }
      });

      it("replaces other trusted HTML", () => {
        const html = `<form>${fieldsHtml(["cloneNode"])}</form>`;

        const {container, update} = boot(
          [Vdom.trustedHtmlVnode("<b>a</b>", null)],
          "<!--hologram-html--><b>a</b><!--/hologram-html-->",
        );

        update([Vdom.trustedHtmlVnode(html, null)]);

        assert.equal(
          container.innerHTML,
          `<!--hologram-html-->${html}<!--/hologram-html-->`,
        );
      });

      it("moves and is removed", () => {
        const html = `<form>${fieldsHtml(["nextSibling"])}</form>`;
        const range = () => Vdom.trustedHtmlVnode(html, null);
        const rangeHtml = `<!--hologram-html-->${html}<!--/hologram-html-->`;
        const paragraph = () => vnode("p", {attrs: {}, key: "p"}, []);

        const {container, update} = boot(
          [range(), paragraph()],
          `${rangeHtml}<p></p>`,
        );

        update([paragraph(), range()]);
        assert.equal(container.innerHTML, `<p></p>${rangeHtml}`);

        update([paragraph()]);
        assert.equal(container.innerHTML, "<p></p>");
      });

      it("is parsed for a form whose fields come from the HTML", () => {
        const names = [
          "childNodes",
          "localName",
          "namespaceURI",
          "normalize",
          "querySelectorAll",
        ];

        const nodes = Vdom.parseTrustedHtml(
          `${fieldsHtml(names)}a<script>1</script>b`,
          document.createElement("form"),
        );

        assert.deepStrictEqual(
          nodes.map((node) => node.name ?? node.data),
          [...names, "ab"],
        );
      });
    });

    describe("domApi", () => {
      let form;

      beforeEach(() => {
        form = mount(
          `<form>${fieldsHtml(["nodeType", "tagName", "textContent"])}</form>`,
        ).firstChild;
      });

      it("reads the form's kind and tag name", () => {
        assert.isTrue(Vdom.domApi.isElement(form));
        assert.isFalse(Vdom.domApi.isComment(form));
        assert.isFalse(Vdom.domApi.isDocumentFragment(form));
        assert.isFalse(Vdom.domApi.isText(form));
        assert.equal(Vdom.domApi.tagName(form), "FORM");
      });

      it("reads and sets the form's text", () => {
        assert.equal(Vdom.domApi.getTextContent(form), "");

        Vdom.domApi.setTextContent(form, "a");

        assert.equal(form.innerHTML, "a");
      });
    });
  });

  describe("trusted HTML ranges", () => {
    const patch = init(Vdom.patchModules, Vdom.domApi);

    // Patches the given children into a fresh div in the document and returns the div, with a
    // function patching the next children in.
    const mount = (children, sel = "div") => {
      const container = document.createElement("div");
      document.body.appendChild(container);

      let current = patch(container, vnode(sel, {}, children));

      const update = (nextChildren) => {
        current = patch(current, vnode(sel, {}, nextChildren));
      };

      return {element: current.elm, update};
    };

    it("puts the HTML's nodes between the range comments", () => {
      const {element} = mount([
        vnode("p", {}, ["a"]),
        Vdom.trustedHtmlVnode("<b>b</b>"),
        vnode("p", {}, ["c"]),
      ]);

      assert.equal(
        element.innerHTML,
        "<p>a</p><!--hologram-html--><b>b</b><!--/hologram-html--><p>c</p>",
      );
    });

    it("rewrites the content when the HTML changes", () => {
      const {element, update} = mount([Vdom.trustedHtmlVnode("<b>a</b>")]);

      update([Vdom.trustedHtmlVnode("<i>b</i>")]);

      assert.equal(
        element.innerHTML,
        "<!--hologram-html--><i>b</i><!--/hologram-html-->",
      );
    });

    it("keeps the content's nodes when the HTML is the same", () => {
      const {element, update} = mount([Vdom.trustedHtmlVnode("<b>a</b>")]);
      const bold = element.querySelector("b");

      update([Vdom.trustedHtmlVnode("<b>a</b>")]);

      assert.strictEqual(element.querySelector("b"), bold);
    });

    it("moves the whole range when its place among keyed siblings changes", () => {
      const {element, update} = mount([
        Vdom.trustedHtmlVnode("<b>a</b><i>b</i>"),
        vnode("p", {key: "k"}, ["c"]),
      ]);

      update([
        vnode("p", {key: "k"}, ["c"]),
        Vdom.trustedHtmlVnode("<b>a</b><i>b</i>"),
      ]);

      assert.equal(
        element.innerHTML,
        "<p>c</p><!--hologram-html--><b>a</b><i>b</i><!--/hologram-html-->",
      );
    });

    it("moves a node to right after a range that ends the old children", () => {
      const {element, update} = mount([
        vnode("p", {key: "k"}, ["a"]),
        Vdom.trustedHtmlVnode("<b>b</b><i>c</i>"),
      ]);

      update([
        Vdom.trustedHtmlVnode("<b>b</b><i>c</i>"),
        vnode("p", {key: "k"}, ["a"]),
      ]);

      assert.equal(
        element.innerHTML,
        "<!--hologram-html--><b>b</b><i>c</i><!--/hologram-html--><p>a</p>",
      );
    });

    it("creates a keyed node right after a range", () => {
      const {element, update} = mount([
        vnode("p", {key: "a"}, ["a"]),
        Vdom.trustedHtmlVnode("<b>b</b><i>c</i>"),
        vnode("p", {key: "x"}, ["x"]),
      ]);

      update([
        vnode("p", {key: "x"}, ["x"]),
        Vdom.trustedHtmlVnode("<b>b</b><i>c</i>"),
        vnode("p", {key: "c"}, ["c"]),
      ]);

      assert.equal(
        element.innerHTML,
        "<p>x</p><!--hologram-html--><b>b</b><i>c</i><!--/hologram-html--><p>c</p>",
      );
    });

    it("moves the whole range left past a keyed sibling", () => {
      const {element, update} = mount([
        vnode("p", {key: "a"}, ["a"]),
        vnode("p", {key: "b"}, ["b"]),
        Vdom.trustedHtmlVnode("<b>c</b><i>d</i>"),
      ]);

      update([
        Vdom.trustedHtmlVnode("<b>c</b><i>d</i>"),
        vnode("p", {key: "b"}, ["b"]),
        vnode("p", {key: "a"}, ["a"]),
      ]);

      assert.equal(
        element.innerHTML,
        "<!--hologram-html--><b>c</b><i>d</i><!--/hologram-html--><p>b</p><p>a</p>",
      );
    });

    it("rewrites only the range when the HTML changes between siblings", () => {
      const {element, update} = mount([
        vnode("p", {}, ["a"]),
        Vdom.trustedHtmlVnode("<b>b</b>"),
        vnode("p", {}, ["c"]),
      ]);

      const [first, last] = element.querySelectorAll("p");

      update([
        vnode("p", {}, ["a"]),
        Vdom.trustedHtmlVnode("<i>x</i><i>y</i>"),
        vnode("p", {}, ["c"]),
      ]);

      assert.equal(
        element.innerHTML,
        "<p>a</p><!--hologram-html--><i>x</i><i>y</i><!--/hologram-html--><p>c</p>",
      );

      assert.strictEqual(element.querySelectorAll("p")[0], first);
      assert.strictEqual(element.querySelectorAll("p")[1], last);
    });

    it("rewrites table rows in the tbody context", () => {
      const {element, update} = mount(
        [vnode("tbody", {}, [Vdom.trustedHtmlVnode("<tr><td>a</td></tr>")])],
        "table",
      );

      update([
        vnode("tbody", {}, [Vdom.trustedHtmlVnode("<tr><td>b</td></tr>")]),
      ]);

      assert.equal(
        element.innerHTML,
        "<tbody><!--hologram-html--><tr><td>b</td></tr><!--/hologram-html--></tbody>",
      );
    });

    it("raises when a range lost its end comment", () => {
      const {element, update} = mount([Vdom.trustedHtmlVnode("<b>a</b>")]);

      element.lastChild.remove();

      assert.throws(
        () => update([]),
        HologramRuntimeError,
        "a trusted HTML range lost the comment it ends with, so something outside Hologram changed the page",
      );
    });

    it("removes the whole range", () => {
      const {element, update} = mount([
        vnode("p", {}, ["a"]),
        Vdom.trustedHtmlVnode("<b>b</b><i>c</i>"),
      ]);

      update([vnode("p", {}, ["a"])]);

      assert.equal(element.innerHTML, "<p>a</p>");
    });

    it("inserts a node before a range", () => {
      const {element, update} = mount([Vdom.trustedHtmlVnode("<b>b</b>")]);

      update([vnode("p", {}, ["a"]), Vdom.trustedHtmlVnode("<b>b</b>")]);

      assert.equal(
        element.innerHTML,
        "<p>a</p><!--hologram-html--><b>b</b><!--/hologram-html-->",
      );
    });

    it("inserts a node after a range", () => {
      const {element, update} = mount([Vdom.trustedHtmlVnode("<b>b</b>")]);

      update([Vdom.trustedHtmlVnode("<b>b</b>"), vnode("p", {}, ["c"])]);

      assert.equal(
        element.innerHTML,
        "<!--hologram-html--><b>b</b><!--/hologram-html--><p>c</p>",
      );
    });

    it("parses SVG content under an SVG parent", () => {
      const {element} = mount(
        [Vdom.trustedHtmlVnode('<path d="a"/><path d="b"/>')],
        "svg",
      );

      const paths = element.querySelectorAll("path");

      assert.equal(paths.length, 2);
      assert.strictEqual(paths[0].parentNode, element);
      assert.equal(paths[1].namespaceURI, "http://www.w3.org/2000/svg");
    });

    it("parses table rows under a tbody parent", () => {
      const {element} = mount(
        [vnode("tbody", {}, [Vdom.trustedHtmlVnode("<tr><td>a</td></tr>")])],
        "table",
      );

      assert.equal(
        element.innerHTML,
        "<tbody><!--hologram-html--><tr><td>a</td></tr><!--/hologram-html--></tbody>",
      );
    });

    it("adds the tbody the browser adds to rows under a table parent", () => {
      const {element} = mount(
        [Vdom.trustedHtmlVnode("<tr><td>a</td></tr>")],
        "table",
      );

      assert.equal(
        element.innerHTML,
        "<!--hologram-html--><tbody><tr><td>a</td></tr></tbody><!--/hologram-html-->",
      );
    });
  });

  describe("parseTrustedHtml()", () => {
    const parse = (html, parent = document.createElement("div")) =>
      Vdom.parseTrustedHtml(html, parent);

    const serialize = (nodes) => {
      const container = document.createElement("div");
      container.append(...nodes);

      return container.innerHTML;
    };

    it("closes unclosed elements", () => {
      assert.equal(serialize(parse("<div><b>bold")), "<div><b>bold</b></div>");
    });

    it("removes script, plaintext and noscript elements at any depth", () => {
      const html =
        "<p>a<script>1</script></p><noscript>b</noscript><div><plaintext>c</div>";

      assert.equal(serialize(parse(html)), "<p>a</p><div></div>");
    });

    it("removes SVG script elements", () => {
      assert.equal(
        serialize(parse("<svg><script>1</script><circle></circle></svg>")),
        "<svg><circle></circle></svg>",
      );
    });

    it("removes comments carrying a range marker and keeps other comments", () => {
      const html =
        "a<!--hologram-html-->b<!--/hologram-html-->c<!-- keep --><p><!--hologram-html--></p>";

      assert.equal(serialize(parse(html)), "abc<!-- keep --><p></p>");
    });

    it("merges the text a removed node separated", () => {
      const nodes = parse("a<script>1</script>b");

      assert.equal(nodes.length, 1);
      assert.equal(nodes[0].data, "ab");
    });

    it("removes the shadowroot attributes of template elements", () => {
      const html =
        '<template id="t" shadowrootmode="open" shadowrootdelegatesfocus><p>a</p></template>';

      const [template] = parse(html);

      assert.deepStrictEqual(template.getAttributeNames(), ["id"]);
    });

    it("removes what the server removes in a template nested in template contents", () => {
      const [outer] = parse(
        '<template><template shadowrootmode="open"><script>1</script>a</template></template>',
      );

      const inner = outer.content.firstChild;

      assert.deepStrictEqual(inner.getAttributeNames(), []);
      assert.equal(inner.content.textContent, "a");
      assert.equal(inner.content.childNodes.length, 1);
    });

    it("parses through the Trusted Types policy", () => {
      const created = [];

      globalThis.trustedTypes = {
        createPolicy: (_name, rules) => ({
          createHTML: (html) => {
            created.push(html);
            return rules.createHTML(html);
          },
          createScript: rules.createScript,
          createScriptURL: rules.createScriptURL,
        }),
      };

      TrustedTypes.cachedPolicy = undefined;
      Vdom.trustedHtmlParseCache.clear();

      try {
        parse("<b>a</b>");
      } finally {
        delete globalThis.trustedTypes;
        TrustedTypes.cachedPolicy = undefined;
      }

      assert.deepStrictEqual(created, ["<b>a</b>"]);
    });

    it("removes what the server removes inside template contents", () => {
      const nodes = parse(
        "<template><script>1</script>a<!--hologram-html-->b</template>",
      );
      const content = nodes[0].content;

      assert.equal(content.childNodes.length, 1);
      assert.equal(content.textContent, "ab");
    });

    it("leaves an SVG element named template alone", () => {
      assert.equal(
        serialize(parse("<svg><template><circle></circle></template></svg>")),
        "<svg><template><circle></circle></template></svg>",
      );
    });

    it("parses in the context of a template parent", () => {
      const nodes = parse(
        "<tr><td>a</td></tr>",
        document.createElement("template"),
      );

      assert.equal(serialize(nodes), "<tr><td>a</td></tr>");
    });

    it("parses in the context of a parent with no element", () => {
      assert.equal(serialize(parse("<p>a</p>", null)), "<p>a</p>");
    });

    it("keeps the encoding of an annotation-xml parent", () => {
      const parent = document.createElementNS(
        "http://www.w3.org/1998/Math/MathML",
        "annotation-xml",
      );

      parent.setAttribute("encoding", "text/html");

      const [style] = parse("<style>a>b</style>", parent);

      assert.equal(style.namespaceURI, "http://www.w3.org/1999/xhtml");
    });

    it("finds the encoding of an annotation-xml parent without regard to the case of its name", () => {
      const parent = document.createElementNS(
        "http://www.w3.org/1998/Math/MathML",
        "annotation-xml",
      );

      parent.setAttribute("ENCODING", "text/html");

      const [link] = parse("<a>b</a>", parent);

      assert.equal(link.namespaceURI, "http://www.w3.org/1999/xhtml");
    });

    it("takes the first of two encodings of an annotation-xml parent", () => {
      const parent = document.createElementNS(
        "http://www.w3.org/1998/Math/MathML",
        "annotation-xml",
      );

      parent.setAttribute("Encoding", "text/plain");
      parent.setAttribute("encoding", "text/html");

      const [link] = parse("<a>b</a>", parent);

      assert.equal(link.namespaceURI, "http://www.w3.org/1998/Math/MathML");
    });

    it("parses in MathML context under an annotation-xml parent without an HTML encoding", () => {
      const parent = document.createElementNS(
        "http://www.w3.org/1998/Math/MathML",
        "annotation-xml",
      );

      const [mi] = parse("<mi>x</mi>", parent);

      assert.equal(mi.namespaceURI, "http://www.w3.org/1998/Math/MathML");
    });
  });

  describe("parsedTrustedHtmlForAncestor()", () => {
    const ancestor = (tag, namespace, context) => ({
      tag,
      namespace,
      context,
      module: null,
    });

    beforeEach(() => {
      Vdom.trustedHtmlParseCache.clear();
    });

    it("parses in the context of the ancestor's element", () => {
      const nodes = Vdom.parsedTrustedHtmlForAncestor(
        "<tr><td>a</td></tr>",
        ancestor("table", "html", "html"),
      );

      assert.deepStrictEqual(
        nodes.map((node) => node.outerHTML),
        ["<tbody><tr><td>a</td></tr></tbody>"],
      );
    });

    it("parses in the context of an SVG ancestor", () => {
      const nodes = Vdom.parsedTrustedHtmlForAncestor(
        "<g></g><p>a</p>",
        ancestor("svg", "svg", "svg"),
      );

      assert.deepStrictEqual(
        nodes.map((node) => [node.localName, node.namespaceURI]),
        [
          ["g", "http://www.w3.org/2000/svg"],
          ["p", "http://www.w3.org/1999/xhtml"],
        ],
      );
    });

    it("parses HTML content in an annotation-xml ancestor whose content is HTML", () => {
      const [node] = Vdom.parsedTrustedHtmlForAncestor(
        "<p>a</p>",
        ancestor("annotation-xml", "math", "html"),
      );

      assert.equal(node.namespaceURI, "http://www.w3.org/1999/xhtml");
    });

    it("removes what the server removes", () => {
      const nodes = Vdom.parsedTrustedHtmlForAncestor(
        "a<script>1</script>b",
        ancestor("div", "html", "html"),
      );

      assert.equal(nodes.length, 1);
      assert.equal(nodes[0].data, "ab");
    });
  });

  describe("trustedHtmlParseCache", () => {
    const parent = (tagName) => document.createElement(tagName);

    beforeEach(() => {
      Vdom.trustedHtmlParseCache.clear();
    });

    it("parses the same HTML on a parent of the same kind once", () => {
      const html = "<b>a</b>";

      Vdom.parsedTrustedHtmlForAncestor(html, {
        tag: "div",
        namespace: "html",
        context: "html",
        module: null,
      });

      Vdom.parseTrustedHtml(html, parent("div"));

      assert.equal(Vdom.trustedHtmlParseCache.size, 1);
    });

    it("parses the same HTML on parents of different kinds separately", () => {
      Vdom.parseTrustedHtml("<b>a</b>", parent("div"));
      Vdom.parseTrustedHtml("<b>a</b>", parent("p"));

      assert.equal(Vdom.trustedHtmlParseCache.size, 2);
    });

    it("gives copies of the parsed nodes", () => {
      const first = Vdom.parseTrustedHtml("<b>a</b>", parent("div"));
      first[0].textContent = "changed";

      const second = Vdom.parseTrustedHtml("<b>a</b>", parent("div"));

      assert.notStrictEqual(first[0], second[0]);
      assert.equal(second[0].outerHTML, "<b>a</b>");
    });

    it("gives copies of template contents", () => {
      const [first] = Vdom.parseTrustedHtml(
        "<template>a</template>",
        parent("div"),
      );

      first.content.textContent = "changed";

      const [second] = Vdom.parseTrustedHtml(
        "<template>a</template>",
        parent("div"),
      );

      assert.equal(second.content.textContent, "a");
    });

    it("keeps the latest 32 parses, dropping the least recently used", () => {
      for (let index = 0; index < 32; index++) {
        Vdom.parseTrustedHtml(`${index}`, parent("div"));
      }

      // Uses the first parse, so the second is now the least recently used.
      Vdom.parseTrustedHtml("0", parent("div"));
      Vdom.parseTrustedHtml("32", parent("div"));

      const htmls = Array.from(Vdom.trustedHtmlParseCache.keys()).map(
        (key) => key.split("\n")[1],
      );

      assert.equal(htmls.length, 32);
      assert.include(htmls, "0");
      assert.notInclude(htmls, "1");
      assert.include(htmls, "32");
    });
  });
});
