// Based on Elixir Hologram.Template.Renderer

"use strict";

import ActionLock from "./action_lock.mjs";
import ActionScheduler from "./action_scheduler.mjs";
import Bitstring from "./bitstring.mjs";
import ClickHold from "./click_hold.mjs";
import ComponentRegistry from "./component_registry.mjs";
import Debouncer from "./debouncer.mjs";
import Dispatch from "./dispatch.mjs";
import Dom from "./dom.mjs";
import ElementRefRegistry from "./element_ref_registry.mjs";
import EventListeners from "./event_listeners.mjs";
import FocusEvent from "./events/focus_event.mjs";
import Hologram from "./hologram.mjs";
import HologramBoxedError from "./errors/boxed_error.mjs";
import HologramRuntimeError from "./errors/runtime_error.mjs";
import Identifier from "./identifier.mjs";
import Interpreter from "./interpreter.mjs";
import KeyboardEvent from "./events/keyboard_event.mjs";
import Nesting from "./nesting.mjs";
import Once from "./once.mjs";
import StringOrder from "./string_order.mjs";
import Throttler from "./throttler.mjs";
import Type from "./type.mjs";
import UiEvents from "./ui_events.mjs";
import Vdom, {
  TRUSTED_HTML_RANGE_END,
  TRUSTED_HTML_RANGE_START,
  TRUSTED_HTML_SEL,
} from "./vdom.mjs";

// Not from build/index.js, which reads window when it loads (see vdom.mjs).
import {h as vnode} from "./vendor/snabbdom/build/h.js";

// The drop effects a $data_transfer drop_effect takes.
//
// WARNING: must match Hologram.Template.DataTransfer.
const DROP_EFFECTS = ["none", "copy", "move", "link"];

// The effectAllowed value for each set of effects a $data_transfer effects_allowed takes, by the
// effects in alphabetical order.
const EFFECT_ALLOWED_VALUES = {
  "": "none",
  copy: "copy",
  "copy,link": "copyLink",
  "copy,link,move": "all",
  "copy,move": "copyMove",
  link: "link",
  "link,move": "linkMove",
  move: "move",
};

// The effects a $data_transfer effects_allowed takes.
//
// WARNING: must match Hologram.Template.DataTransfer.
const EFFECTS_ALLOWED = ["copy", "move", "link"];

// An element ref and an Elixir reference are both called a ref, so a reference passed as one gets
// this hint.
//
// WARNING: must match @elixir_reference_hint in Hologram.Template.Renderer, and the copy in
// Elixir_Hologram_JS (elixir/hologram/js.mjs).
const ELIXIR_REFERENCE_HINT =
  "an element ref is an identifier, not an Elixir reference";

// WARNING: must match @ref_expectation in Hologram.Template.Renderer.
const REF_EXPECTATION =
  "$ref takes an identifier, like :search or {:message, 42}";

// The characters the text of a public comment is escaped for, as the server escapes it. Elsewhere
// text is set through the DOM, which needs no escaping, but a comment's text isn't decoded by the
// HTML parser, so the entities stay in it.
//
// WARNING: must match HtmlEntities.encode/1, which the server escapes text with.
const COMMENT_TEXT_ESCAPES = {
  "&": "&amp;",
  "<": "&lt;",
  ">": "&gt;",
  '"': "&quot;",
  "'": "&#39;",
};

// One character class over the keys above, so the replace is a single pass.
const COMMENT_TEXT_ESCAPABLE_CHARS = /[&<>"']/g;

// The options toText passes to :erlang.float_to_binary/2, built once since toText is a hot path.
// [:short] is what Float.to_string/1 uses, so a float renders as the same text on both sides.
const FLOAT_TO_BINARY_OPTS = Type.list([Type.atom("short")]);

// The characters a value cannot carry into a script element as the text of a JavaScript string
// literal, each with the escape sequence it is written as instead. Every sequence is valid inside
// all three kinds of literal - double-quoted, single-quoted and template - and reads back as the
// character it stands for, so the value arrives unchanged whichever quotes the template wrote
// around it.
//
//   \    would eat the character after it
//   "    '    `    would close the literal
//   $    would open an expression inside a template literal
//   \n   and \r are not allowed inside a literal at all
//   NUL  is rewritten to U+FFFD by the HTML parser inside script data
//   <    so that no value can hold "</script", "<script" or "<!--"
//
// A value can also go on with a "<" of the template's own text - see #writeCodeChildren.
//
// WARNING: must match @script_text_escapes in Hologram.Template.Renderer. The text the two sides
// put inside a script element has to be identical, or the boot patch rebuilds the element
// instead of adopting it, and the script runs twice.
const SCRIPT_TEXT_ESCAPES = {
  "\\": "\\\\",
  '"': '\\"',
  "'": "\\'",
  "`": "\\`",
  $: "\\$",
  "\n": "\\n",
  "\r": "\\r",
  "\0": "\\u{0}",
  "<": "\\u{3C}",
};

// One character class over the keys above, so the replace is a single pass.
const SCRIPT_TEXT_ESCAPABLE_CHARS = /[\\"'`$\n\r\0<]/g;

// The characters a value cannot carry into a style element as the text of a CSS string literal,
// each with the escape sequence it is written as instead. Every sequence is valid inside both
// kinds of literal - double-quoted and single-quoted - and reads back as the character it stands
// for, so the value arrives unchanged whichever quotes the template wrote around it.
//
//   \    would eat the character after it
//   "    '    would close the literal
//   \n   \r and \f are not allowed inside a literal at all - CSS preprocessing folds CR
//        and FF into LF before tokenizing, so a form feed breaks a string as a newline does
//   NUL  is rewritten to U+FFFD by the CSS tokenizer, so it cannot travel as itself
//   <    so that no value can hold "</style"
//
// A value can also go on with a "<" of the template's own text - see #writeCodeChildren.
//
// ">" and "&" are absent on purpose: neither can end a raw text element, and writing ">" as an
// escape would break a child combinator in an interpolated selector.
//
// A hex escape is six digits long, so a hex digit following it in the value is never absorbed
// into it, and it ends with a space of its own: the CSS tokenizer consumes one whitespace
// character after an escape, and that space is there to be the one it eats. DO NOT trim it - a
// space that was in the value would be swallowed in its place.
//
// WARNING: must match @style_text_escapes in Hologram.Template.Renderer. The text the two sides
// put inside a style element has to be identical, or the boot patch rewrites it.
const STYLE_TEXT_ESCAPES = {
  "\\": "\\\\",
  '"': '\\"',
  "'": "\\'",
  "\n": "\\00000A ",
  "\r": "\\00000D ",
  "\f": "\\00000C ",
  "\0": "\\00FFFD ",
  "<": "\\00003C ",
};

// One character class over the keys above, so the replace is a single pass.
const STYLE_TEXT_ESCAPABLE_CHARS = /[\\"'\n\r\f\0<]/g;

// The key the names of the props and derived fields that aren't ready are put under in the vars a
// template gets (see Hologram.Component.ready_in_vars?/2).
const UNREADY_KEY = "__hologram_unready__";

// The characters that end a tag's name in the HTML parser.
//
// WARNING: must match @tag_name_terminators in Hologram.Template.Renderer.
const TAG_NAME_TERMINATORS = ["\t", "\n", "\f", "\r", " ", "/", ">"];

// What no value may complete inside a script or a style element, in lowercase: what ends the element
// and, in a script, what makes the HTML parser take the script's end tag for a part of its text. A
// tag's name is whole only once one of TAG_NAME_TERMINATORS follows it, so "</script" alone ends
// nothing yet, and a value can go on with it.
//
// WARNING: must match @guarded_sequences in Hologram.Template.Renderer.
const GUARDED_SEQUENCES = {
  script: [
    "<!--",
    ...TAG_NAME_TERMINATORS.flatMap((char) => [
      `</script${char}`,
      `<script${char}`,
    ]),
  ],
  style: TAG_NAME_TERMINATORS.map((char) => `</style${char}`),
};

// What the render functions are given as the parent tag name inside a script element that holds JSON.
// A symbol, since the name of a dynamic tag can be any string.
const JSON_SCRIPT = Symbol("JSON_SCRIPT");

// What the render functions are given as the parent tag name inside an element the HTML parser reads as
// raw text.
const RAW_TEXT_PARENTS = new Set([JSON_SCRIPT, "script", "style"]);

// The types of the script elements that hold JSON, next to every type ending with "+json". Other types
// the browser doesn't run are left out on purpose: what they hold can be code another program
// runs, such as text/babel.
//
// WARNING: must match @json_script_types in Hologram.Template.Renderer.
const JSON_SCRIPT_TYPES = [
  "application/json",
  "importmap",
  "speculationrules",
  "text/json",
];

// The characters a value cannot carry into a JSON script element as the text of a JSON string, each
// with the escape sequence it is written as instead. Every sequence is valid JSON and reads back as
// the character it stands for.
//
//   \    would eat the character after it
//   "    would close the string
//   <    so that neither "</script" nor "<!--" can form in the element
//
// The rest are the control characters, none of which JSON allows inside a string. Those missing here
// are written as \u and their code - see #escapeJsonStringText.
//
// WARNING: must match @json_string_text_escapes in Hologram.Template.Renderer. The text the two sides
// put inside a script element has to be identical, or the boot patch rebuilds the element instead
// of adopting it.
const JSON_STRING_TEXT_ESCAPES = {
  "\\": "\\\\",
  '"': '\\"',
  "\n": "\\n",
  "\r": "\\r",
  "\t": "\\t",
  "<": "\\u003C",
};

// One character class over the keys above and the other control characters, so the replace is a
// single pass.
// eslint-disable-next-line no-control-regex
const JSON_STRING_TEXT_ESCAPABLE_CHARS = /[\\"<\u0000-\u001F]/g;

// The attribute names whose case the HTML parser restores on an SVG element. Everywhere else an
// attribute name has no case: the tokenizer lowercases it, and only these names are given their
// spelling back.
//
// WARNING: must match @svg_adjusted_attribute_names in Hologram.Template.Helpers.
//
// See: https://html.spec.whatwg.org/multipage/parsing.html#adjust-svg-attributes
const SVG_ADJUSTED_ATTRIBUTE_NAMES = {
  attributename: "attributeName",
  attributetype: "attributeType",
  basefrequency: "baseFrequency",
  baseprofile: "baseProfile",
  calcmode: "calcMode",
  clippathunits: "clipPathUnits",
  diffuseconstant: "diffuseConstant",
  edgemode: "edgeMode",
  filterunits: "filterUnits",
  glyphref: "glyphRef",
  gradienttransform: "gradientTransform",
  gradientunits: "gradientUnits",
  kernelmatrix: "kernelMatrix",
  kernelunitlength: "kernelUnitLength",
  keypoints: "keyPoints",
  keysplines: "keySplines",
  keytimes: "keyTimes",
  lengthadjust: "lengthAdjust",
  limitingconeangle: "limitingConeAngle",
  markerheight: "markerHeight",
  markerunits: "markerUnits",
  markerwidth: "markerWidth",
  maskcontentunits: "maskContentUnits",
  maskunits: "maskUnits",
  numoctaves: "numOctaves",
  pathlength: "pathLength",
  patterncontentunits: "patternContentUnits",
  patterntransform: "patternTransform",
  patternunits: "patternUnits",
  pointsatx: "pointsAtX",
  pointsaty: "pointsAtY",
  pointsatz: "pointsAtZ",
  preservealpha: "preserveAlpha",
  preserveaspectratio: "preserveAspectRatio",
  primitiveunits: "primitiveUnits",
  refx: "refX",
  refy: "refY",
  repeatcount: "repeatCount",
  repeatdur: "repeatDur",
  requiredextensions: "requiredExtensions",
  requiredfeatures: "requiredFeatures",
  specularconstant: "specularConstant",
  specularexponent: "specularExponent",
  spreadmethod: "spreadMethod",
  startoffset: "startOffset",
  stddeviation: "stdDeviation",
  stitchtiles: "stitchTiles",
  surfacescale: "surfaceScale",
  systemlanguage: "systemLanguage",
  tablevalues: "tableValues",
  targetx: "targetX",
  targety: "targetY",
  textlength: "textLength",
  viewbox: "viewBox",
  viewtarget: "viewTarget",
  xchannelselector: "xChannelSelector",
  ychannelselector: "yChannelSelector",
  zoomandpan: "zoomAndPan",
};

// The attribute names whose case the HTML parser restores on a MathML element.
//
// WARNING: must match @mathml_adjusted_attribute_names in Hologram.Template.Helpers.
//
// See: https://html.spec.whatwg.org/multipage/parsing.html#adjust-mathml-attributes
const MATHML_ADJUSTED_ATTRIBUTE_NAMES = {
  definitionurl: "definitionURL",
};

// The tag names whose case the HTML parser restores inside <svg>. Everywhere else a tag name has
// no case at all: the tokenizer lowercases it before anything else sees it, and only these names
// are given their spelling back.
//
// WARNING: must match @svg_adjusted_tag_names in Hologram.Template.Helpers. The two sides have to
// refuse the same spellings.
//
// See: https://html.spec.whatwg.org/multipage/parsing.html#adjust-svg-tag-name
const SVG_ADJUSTED_TAG_NAMES = {
  altglyph: "altGlyph",
  altglyphdef: "altGlyphDef",
  altglyphitem: "altGlyphItem",
  animatecolor: "animateColor",
  animatemotion: "animateMotion",
  animatetransform: "animateTransform",
  clippath: "clipPath",
  feblend: "feBlend",
  fecolormatrix: "feColorMatrix",
  fecomponenttransfer: "feComponentTransfer",
  fecomposite: "feComposite",
  feconvolvematrix: "feConvolveMatrix",
  fediffuselighting: "feDiffuseLighting",
  fedisplacementmap: "feDisplacementMap",
  fedistantlight: "feDistantLight",
  fedropshadow: "feDropShadow",
  feflood: "feFlood",
  fefunca: "feFuncA",
  fefuncb: "feFuncB",
  fefuncg: "feFuncG",
  fefuncr: "feFuncR",
  fegaussianblur: "feGaussianBlur",
  feimage: "feImage",
  femerge: "feMerge",
  femergenode: "feMergeNode",
  femorphology: "feMorphology",
  feoffset: "feOffset",
  fepointlight: "fePointLight",
  fespecularlighting: "feSpecularLighting",
  fespotlight: "feSpotLight",
  fetile: "feTile",
  feturbulence: "feTurbulence",
  foreignobject: "foreignObject",
  glyphref: "glyphRef",
  lineargradient: "linearGradient",
  radialgradient: "radialGradient",
  textpath: "textPath",
};

// The attribute names, in each of their spellings, whose spelling depends on the namespace of the
// element they're on. Any other name is spelled all in lower case everywhere.
//
// WARNING: must match @namespace_dependent_attribute_names in Hologram.Template.Helpers.
const NAMESPACE_DEPENDENT_ATTRIBUTE_NAMES = new Set(
  [SVG_ADJUSTED_ATTRIBUTE_NAMES, MATHML_ADJUSTED_ATTRIBUTE_NAMES].flatMap(
    (names) => [...Object.keys(names), ...Object.values(names)],
  ),
);

// The tag names, in each of their spellings, whose spelling depends on the namespace of the
// element. Any other name is spelled all in lower case everywhere.
//
// WARNING: must match @namespace_dependent_tag_names in Hologram.Template.Helpers.
const NAMESPACE_DEPENDENT_TAG_NAMES = new Set([
  ...Object.keys(SVG_ADJUSTED_TAG_NAMES),
  ...Object.values(SVG_ADJUSTED_TAG_NAMES),
]);

// The elements whose content loses a line feed right after the start tag when the HTML parser reads it.
//
// WARNING: must match @leading_line_feed_elems in Hologram.Template.Renderer.
const LEADING_LINE_FEED_ELEMENTS = new Set(["listing", "pre", "textarea"]);

// The elements trusted HTML can't be interpolated in: the HTML parser reads their content as text.
//
// WARNING: must match @trusted_html_refused_parents in Hologram.Template.Renderer.
const TRUSTED_HTML_REFUSED_PARENTS = new Set([
  "iframe",
  "noembed",
  "noframes",
  "noscript",
  "plaintext",
  "script",
  "style",
  "textarea",
  "title",
  "xmp",
]);

// The attributes, besides the type, that the browser reads when it turns a value written to an
// input or a textarea into the form it stores: a range clamps to its min and max and snaps to its
// step (counted from min, or from the value attribute when there's no valid min), an email input
// with multiple trims each address, and a color input serializes through its alpha and colorspace.
// The type picks the rule, and each type gets a spare element of its own (see
// #formInputValueSpares).
const VALUE_SANITIZATION_ATTRS = [
  "alpha",
  "colorspace",
  "max",
  "min",
  "multiple",
  "step",
  "value",
];

// The elements that have no children and no end tag, printed as "<tag ... />".
//
// WARNING: must match @void_elems in Hologram.Template.Renderer.
const VOID_ELEMENTS = new Set([
  "area",
  "base",
  "br",
  "col",
  "embed",
  "hr",
  "img",
  "input",
  "link",
  "meta",
  "param",
  "source",
  "track",
  "wbr",
]);

export default class Renderer {
  // Capture-phase drag listeners collected during the current render: an element's is a
  // {vnode, eventName, handler}, since its live DOM node exists only after the patch, with the
  // source function that puts its declaration on the drag for a drag source, and a
  // <window>/<document> tag's is a {target, eventName, handler, dropSlots}, where dropSlots holds the
  // slot key and once flag of each of the tag's enabled $drop bindings. They run as the event travels
  // down from the window to the element, before any event binding on its path. They are kept apart
  // from listenerBindings, whose positional slot keys must not shift when a $drop binding is enabled
  // or disabled. resolveDragBindings turns them into registry bindings after the patch, and
  // renderPage() resets this.
  static dragBindings = [];

  // Event listener bindings collected during the current render, each a {target, key, attach,
  // handler} descriptor (see EventListenerRegistry). A <window> or <document> tag pushes here (with
  // the window or document target) instead of producing a vnode. renderPage() resets this, and the
  // render loop drains it after patching to reconcile real listeners on each binding's target.
  static listenerBindings = [];

  // Deferred reach (scroll-edge) bindings collected during the current render, each a
  // {vnode, edge, handler, within}. The listener reads the container's own scroll metrics, a live
  // DOM node Snabbdom sets on the vnode only during patch, so the binding is held here until
  // resolveReachBindings turns it into a registry binding once `.elm` exists. renderPage() resets
  // this.
  static reachBindings = [];

  // The refs collected during the current render, each a {ref, module, vnode} under the ref's
  // encoded map key, where module is the one whose template wrote the element. The vnode is set
  // once the element's vnode exists, and resolveRefBindings reads its live element after the patch.
  // renderPage() resets this.
  static refBindings = new Map();

  // Deferred resize-observer bindings collected during the current render, each a {vnode, handler}.
  // An element's observer target is its live DOM node, which Snabbdom sets on the vnode only during
  // patch, so the binding is held here until resolveResizeBindings turns it into a registry binding
  // once `.elm` exists. renderPage() resets this.
  static resizeBindings = [];

  // Elements this patch asked to take focus, and elements it asked to give focus up, in hook
  // order. The hooks only collect: which element takes focus is settled once per patch by
  // settleFocus(), after it, when every candidate is in the document and the document order
  // between an inserted element and an updated one can be read. Whoever patches resets both
  // first: PageRender.render(), and the interim patch of a navigation.
  static focusCandidates = [];
  static blurCandidates = [];

  // Set around a patch that puts a page on screen: a navigation's interim patch, or the mount's
  // first render when no interim patch came before it (a history restore). A page that appears is
  // a page load however the diff reused its nodes, so every element it declares focused is a
  // candidate, not only one whose declaration changed. settleFocus() clears it.
  static isPageArrival = false;

  // Set around the render of the state the document was served with, which PageRender does only to
  // build the old side of the first patch, against a registry it drops afterwards. What an init/2
  // puts there isn't queued: the component may not be on the mounted page, and when it is, the
  // mounted state's render that follows runs its init/2 if it still has to.
  static isServedStateRender = false;

  // The dragstart events a drag source has been applied for, so the other sources on the path
  // leave them alone.
  static #appliedDragStarts = new WeakSet();

  // The elements whose $data_transfer declares what a drag starting in them carries, each with the
  // function that puts it on the drag, rebuilt by resolveDragBindings after each patch.
  static #dragSources = new WeakMap();

  // input type, or "textarea" -> a detached element of that kind, which #normalizeFormInputValue
  // writes values to, to see what the browser stores for them. One per type, made the first time a
  // type needs one: switching a spare's type makes the browser redo work on every check, while
  // changing its other attributes is cheap. Bounded by the number of input types.
  static #formInputValueSpares = new Map();

  // Based on Elixir Renderer.encode_tree/1, which it inverts clause for clause.
  //
  // The payload arrives already parsed out of the response body, so this is not a parse: it is
  // the walk that turns plain JavaScript values into the boxed terms renderDom was built to
  // consume. A node's shape says what it is - an element is the only node of length 3, a comment,
  // a doctype and trusted HTML are length 2, and text is a bare string.
  //
  // An element comes back as a tree_element, not an element: the server already rendered it, so a
  // slot, window or document in the tree is one a dynamic tag rendered as an element, and renders
  // as one, not through the branches renderDom keeps for those tags in a template.
  //
  // TODO: delete this once the vdom renderer walks plain JavaScript literals instead of boxed
  // terms. It exists only to bridge the wire form to renderDom, and renderDom then walks what it
  // builds a second time to produce vnodes - two passes and 13.6 MB of boxed terms on the largest
  // page measured, all of which a reconciler reading the payload directly would skip.
  // See: docs/navigation_payload_wire_format.md
  static decodeTree(tree) {
    return Type.list(tree.map(Renderer.#decodeNode));
  }

  // A sync frame can change rows while the render it schedules waits for an animation frame, so an
  // action running in between - a delayed action, a command's reply - would read derived fields
  // older than what a database read in the same action sees. And a component that left the page
  // stays in the registry, where a delayed action can still reach it, but no render computes its
  // derived fields again after its state or the rows they read change. This brings the target's
  // up to date without rendering.
  // Deps: [:maps.get/2]
  static refreshDerived(cid) {
    const componentStruct = ComponentRegistry.getComponentStruct(cid);
    const moduleProxy = Interpreter.moduleProxy(
      ComponentRegistry.getComponentModule(cid),
    );

    const props = Erlang_Maps["get/2"](Type.atom("props"), componentStruct);
    const unready = Renderer.#unreadyPropNames(componentStruct, props);

    const derived = Renderer.#computeDerived(
      moduleProxy,
      Renderer.#getDerivedEntries(moduleProxy),
      props,
      Erlang_Maps["get/2"](Type.atom("state"), componentStruct),
      Type.map(),
      false,
      cid,
      unready,
    );

    ComponentRegistry.putComponentDerived(
      cid,
      derived,
      Renderer.#unreadyMap(unready),
    );
  }

  // Reads the session user again for the props of the target that take it from the context, when no
  // render for a new user finished with the target: it left the page, or the render raised first. A
  // prop the parent's template set is left as it was, since only the parent's render can set it. A
  // page takes nothing from the context.
  // Deps: [:maps.get/2]
  static refreshSessionUser(cid) {
    const moduleProxy = Interpreter.moduleProxy(
      ComponentRegistry.getComponentModule(cid),
    );

    if (
      !globalThis.Hologram.sync?.userEntity ||
      !("__props__/0" in moduleProxy)
    ) {
      return;
    }

    const context = Type.map([
      [
        Type.tuple([Type.alias("Hologram"), Type.atom("user")]),
        Hologram.dataLayer.sessionUser(),
      ],
    ]);

    const componentStruct = ComponentRegistry.getComponentStruct(cid);
    const props = Erlang_Maps["get/2"](Type.atom("props"), componentStruct);

    // The props the parent's template set are as ready as they were.
    ComponentRegistry.putComponentProps(
      cid,
      Renderer.#injectPropsFromContext(props, moduleProxy, context),
      ComponentRegistry.getUnready(componentStruct),
    );
  }

  // Based on render_tree/3
  //
  // WARNING: on navigation the server ships this client the same render as an evaluated tree
  // (Renderer.render_tree/3), and the vnodes built from that tree must equal the vnodes this
  // renderer builds for the page's own render - otherwise hydration rebuilds nodes instead of
  // adopting them. Every normalization step here must therefore match render_tree/3, clause by
  // clause.
  //
  // keyScope mirrors the server's Env.key_scope: null wherever no loop item's key reaches, and
  // {level, outer} where one does - see #renderLoopItem.
  //
  // ancestors mirrors the server's Env.ancestors: the elements the nodes sit in, innermost first,
  // each {tag, checkedSpelling, namespace, context, module} with the module whose template wrote
  // it, as far as this render reaches up. checkedSpelling tells whether the build checked the names
  // of the elements the same template writes inside it, see #childrenCheckedSpelling. An empty
  // array when the parent is unknown, and null where nothing is checked: inside a public comment,
  // whose content is text, inside a <hologram-fill> marker, and in a tree the server already
  // rendered and checked.
  static renderDom(
    dom,
    context,
    slots,
    defaultTarget,
    parentTagName,
    parentModule,
    slotsParentModule,
    keyScope = null,
    ancestors = [],
  ) {
    if (Type.isList(dom)) {
      return Renderer.#renderNodes(
        dom,
        context,
        slots,
        defaultTarget,
        parentTagName,
        parentModule,
        slotsParentModule,
        keyScope,
        ancestors,
      );
    }

    const nodeType = Type.atomToString(Type.tupleGet(dom, 0));

    // Cases ordered by expected frequency (most common first)
    switch (nodeType) {
      case "text": {
        const text = Bitstring.toJoinableText(Type.tupleGet(dom, 1));

        $.#validateTextNesting(text, parentModule, ancestors);

        return text;
      }

      case "element":
        return Renderer.#renderElement(
          dom,
          context,
          slots,
          defaultTarget,
          parentTagName,
          parentModule,
          slotsParentModule,
          keyScope,
          ancestors,
        );

      case "tree_element":
        return Renderer.#renderElement(
          dom,
          context,
          slots,
          defaultTarget,
          parentTagName,
          parentModule,
          slotsParentModule,
          keyScope,
          ancestors,
          "tree",
        );

      case "component":
        return Renderer.#renderComponent(
          dom,
          context,
          slots,
          defaultTarget,
          parentTagName,
          parentModule,
          slotsParentModule,
          keyScope,
          ancestors,
        );

      case "loop_item":
        return Renderer.#renderLoopItem(
          dom,
          context,
          slots,
          defaultTarget,
          parentTagName,
          parentModule,
          slotsParentModule,
          keyScope,
          ancestors,
        );

      case "expression": {
        const value = Type.tupleGet(Type.tupleGet(dom, 1), 0);

        // WARNING: must match render_tree/3's trusted HTML and safe tuple clauses on the server,
        // which come before the script and style one, as these checks come before the value is
        // stringified. Trusted HTML inside an element whose content is text is refused by
        // #renderElement.
        if ($.#isTrustedHtml(value)) {
          $.#validateTrustedHtmlNesting(
            value,
            parentTagName,
            parentModule,
            ancestors,
          );

          return $.#trustedHtmlVnode(value, parentModule);
        }

        if ($.#isPhoenixSafeTuple(value)) {
          $.#raisePhoenixSafeTuple();
        }

        // HTML escaping is done by Snabbdom. The text is joined with the text next to it, and
        // #finalizeChildren or #renderPublicComment decodes the bytes in it that aren't valid UTF-8.
        const text = Bitstring.toJoinableText($.toBitstring(value));

        // Inside a script or a style element the value is written as the text of a string literal of
        // the language that element holds, and how depends on the text before it too. So there it
        // renders to a marker #renderElement replaces - see #writeCodeChildren and
        // #writeJsonScriptChildren.
        //
        // WARNING: must match render_tree/3's script and style clause on the server.
        if (RAW_TEXT_PARENTS.has(parentTagName)) {
          return {interpolatedValue: text};
        }

        $.#validateTextNesting(text, parentModule, ancestors);

        return text;
      }

      case "page":
        return Renderer.renderDom(
          Type.tupleGet(dom, 1),
          context,
          slots,
          Type.bitstring("page"),
          parentTagName,
          parentModule,
          slotsParentModule,
          keyScope,
          ancestors,
        );

      // Slot content passed on through a nested slot renders as written by the template that
      // supplied it, whose names the build checked with no namespace known, like any other slot
      // content.
      //
      // WARNING: must match render_tree/3's slot_content clause on the server.
      case "slot_content":
        return Renderer.renderDom(
          Type.tupleGet(dom, 2),
          context,
          slots,
          defaultTarget,
          parentTagName,
          Type.tupleGet(dom, 1),
          slotsParentModule,
          keyScope,
          $.#openSpelling(ancestors),
        );

      case "dynamic_tag":
        return Renderer.#renderDynamicTag(
          dom,
          context,
          slots,
          defaultTarget,
          parentTagName,
          parentModule,
          slotsParentModule,
          keyScope,
          ancestors,
        );

      // A script or a style element can't hold a doctype, so there it renders to a marker
      // #validateTextOnly finds.
      case "doctype":
        return RAW_TEXT_PARENTS.has(parentTagName)
          ? {isDoctype: true}
          : Type.nil();

      // A node of an evaluated tree the server shipped on navigation, holding the string trust_html/1
      // was given. The module that rendered it isn't on the wire, and nothing compares it: the diff
      // compares the HTML, and only a hydration error names the module, which a navigation never
      // raises.
      case "trusted_html":
        return Vdom.trustedHtmlVnode(
          Bitstring.toDisplayText(Type.tupleGet(dom, 1)),
          null,
        );

      case "public_comment":
        return Renderer.#renderPublicComment(
          dom,
          context,
          slots,
          defaultTarget,
          parentModule,
          slotsParentModule,
          ancestors,
        );
    }
  }

  // Based on: render_page/2
  static renderPage(pageModule, pageParams) {
    Renderer.dragBindings = [];
    Renderer.listenerBindings = [];
    Renderer.reachBindings = [];
    Renderer.refBindings = new Map();
    Renderer.resizeBindings = [];

    ComponentRegistry.resetCurrentDerived();

    const pageModuleProxy = Interpreter.moduleProxy(pageModule);

    const cid = Type.bitstring("page");

    // The session user is answered from the rows this client holds now, as a derived field holding
    // a query is, so a write to its row since the last render reaches every prop reading it. A
    // build with no data layer, or whose model holds no user entity type, keeps the value the
    // server rendered the page with.
    if (Hologram.dataLayer && globalThis.Hologram.sync?.userEntity) {
      Renderer.#putSessionUserContext(cid);
    }

    // A page's params are its props, and it is re-rendered on every action like everything else,
    // so they are rewritten here for the same reason a component's are.
    ComponentRegistry.putComponentProps(cid, pageParams);

    // Computed on every render, as a stateful component's are: the params, the state or the rows
    // they read may have changed since the last one.
    const unready = new Set();

    ComponentRegistry.putComponentDerived(
      cid,
      Renderer.#computeDerived(
        pageModuleProxy,
        Renderer.#getDerivedEntries(pageModuleProxy),
        pageParams,
        ComponentRegistry.getComponentState(cid),
        Type.map(),
        false,
        cid,
        unready,
      ),
      Renderer.#unreadyMap(unready),
    );

    ComponentRegistry.unmarkForPreviousUser(cid);

    const pageComponentStruct = ComponentRegistry.getComponentStruct(cid);

    // The document's own children, the one children list with no element to own it.
    const pageVdom = $.#finalizeChildren(
      Renderer.#renderPageInsideLayout(
        pageModuleProxy,
        pageParams,
        pageComponentStruct,
      ),
    );

    return Renderer.#pageVnodeFromChildren(pageVdom);
  }

  // Based on the tree Renderer.render_tree/3 evaluates on the server, converted to the vnodes a
  // patch works on.
  //
  // The tree is a render the server already performed, so nothing here evaluates: it holds only
  // elements, text, comments, the doctype and trusted HTML, and the clauses those reach in renderDom
  // read neither context nor slots. They are passed empty for that reason rather than as a stand-in
  // for a real render's own. Its nesting isn't checked either, since the server checked it while
  // rendering it.
  //
  // WARNING: the vnodes this returns must equal the vnodes renderPage returns for the same page,
  // or the render that follows rebuilds nodes instead of adopting the ones this put on screen.
  // Both go through renderDom and both finalize the document's children the same way, which is
  // what holds the two together.
  //
  // TODO: when the vdom renderer is rewritten, the decodeTree/renderDom pair collapses into one
  // walk. Sharing renderDom is what keeps this equal to renderPage today; a second walker would
  // have to reproduce every rule renderDom applies to a tree - the boolean attribute rule, the
  // controlled value/checked staging and its hooks, the focus hooks, the three resource-key rules,
  // $key resolving to the last one and read verbatim, since the server already composed a loop
  // item's parts into it, and finalizeChildren settling repeats - and drift in any of them shows
  // up as a silently rebuilt DOM rather than a failing test.
  // See: docs/navigation_payload_wire_format.md
  static renderTree(tree) {
    const children = $.#finalizeChildren(
      Renderer.renderDom(
        tree,
        Type.map(),
        Type.keywordList(),
        Type.bitstring("page"),
        null,
        null,
        null,
        null,
        null,
      ),
    );

    return Renderer.#pageVnodeFromChildren(children);
  }

  static resetFocusCandidates() {
    $.focusCandidates = [];
    $.blurCandidates = [];
  }

  // Resolves this render's capture-phase drag listeners into {target, key, attach, handler} registry
  // bindings, called after Snabbdom has patched so each carried vnode's `.elm` is live. A target's
  // bindings for one event share one registry listener, which reconcile keeps across renders and
  // only swaps its handlers.
  //
  // A <window>/<document> tag whose $drop bindings are all spent once bindings is no longer a drop
  // target: resolveListenerBindings drops those bindings, so nothing would prevent the drop's
  // default, and a drag the page accepts would then open the dropped file or link. An element keeps
  // its spent once binding, which goes on preventing the drop's default, so it stays a drop target.
  static resolveDragBindings() {
    $.#dragSources = new WeakMap(
      $.dragBindings
        .filter(({source}) => source !== undefined)
        .map(({vnode, source}) => [vnode.elm, source]),
    );

    return $.dragBindings
      .filter(
        ({target, dropSlots}) =>
          !dropSlots?.every(
            ({once, slotKey}) => once && Once.hasFired(target, slotKey),
          ),
      )
      .map(({vnode, target, eventName, handler}) => {
        const bindingTarget = vnode ? vnode.elm : target;

        const {key, attach} = EventListeners.domEvent(
          bindingTarget,
          eventName,
          true,
        );

        return {target: bindingTarget, key, attach, handler};
      });
  }

  // Resolves this render's <window>/<document> listener bindings, dropping any spent once binding so
  // reconcile detaches its real listener through the same path that removes a vanished binding. The
  // fired-state is keyed by the binding's target and slot, both carried on the binding. The drop is
  // gated on the binding's own once flag: a listener slot is positional across this render's listener
  // bindings, so a non-once binding can reuse a spent once binding's slot on the shared target, and
  // the gate keeps it from inheriting that permanent fired-state.
  static resolveListenerBindings() {
    return $.listenerBindings.filter(
      ({target, slotKey, once}) => !(once && Once.hasFired(target, slotKey)),
    );
  }

  // Resolves this render's deferred reach bindings into {target, key, attach, handler} registry
  // bindings, called after Snabbdom has patched so each carried vnode's `.elm` is live. The target
  // is the container itself, whose own scroll metrics the listener reads, so the registry keeps one
  // listener per container edge across renders rather than re-pointing it. Per-edge keys keep a
  // container's bindings reconciling independently. A binding whose once modifier has fired is
  // dropped, so reconcile detaches its scroll listener.
  static resolveReachBindings() {
    return $.reachBindings
      .filter(
        ({vnode, slotKey, once}) =>
          !(once && Once.hasFired(vnode.elm, slotKey)),
      )
      .map(({vnode, edge, handler, within}) => {
        const {key, attach} = EventListeners.scrollEdge(
          vnode.elm,
          edge,
          within,
        );

        return {target: vnode.elm, key, attach, handler};
      });
  }

  // Resolves this render's refs into the elements rendered under them, by the ref's encoded map
  // key, called after Snabbdom has patched so each carried vnode's `.elm` is live.
  static resolveRefBindings() {
    return new Map(
      Array.from($.refBindings, ([key, {vnode}]) => [key, vnode.elm]),
    );
  }

  // Resolves this render's deferred resize bindings into {target, key, attach, handler} registry
  // bindings, called after Snabbdom has patched so each carried vnode's `.elm` is live. The observer
  // target and its attach are built here from that element; a persistent element keeps the same
  // `.elm`, so the registry keeps its observer across renders and only swaps the handler. A binding
  // whose once modifier has fired is dropped, so reconcile disconnects its observer.
  static resolveResizeBindings() {
    return $.resizeBindings
      .filter(
        ({vnode, slotKey, once}) =>
          !(once && Once.hasFired(vnode.elm, slotKey)),
      )
      .map(({vnode, handler}) => {
        const element = vnode.elm;
        const {key, attach} = EventListeners.resizeObserver(element);

        return {target: element, key, attach, handler};
      });
  }

  // Moves focus where the patch asked, then clears the candidates.
  //
  // The boot render claims nothing: the browser already applied autofocus from the markup the server
  // sent, and the user may have moved on before the runtime started.
  //
  // A blur applies only to an element that still has focus, so a field the render stops declaring
  // focused gives focus up even when no other element takes it, and a render that blurs one element
  // and focuses another ends on the focused one in either order. Of the focus candidates, the first
  // in document order that can take focus takes it - one that is disabled, hidden or not focusable
  // at all is passed over, the way the browser passes over it for autofocus on a page load. A
  // candidate the same patch removed again is skipped.
  //
  // A page that appears is a page load, and a page load starts with nothing focused: on a page
  // arrival that no candidate claims, whatever has focus - the link the user clicked, or a field
  // of the left page the diff kept - gives it up.
  static settleFocus(isBootRender) {
    const focusCandidates = $.focusCandidates;
    const blurCandidates = $.blurCandidates;
    const isPageArrival = $.isPageArrival;

    $.resetFocusCandidates();
    $.isPageArrival = false;

    if (isBootRender) {
      return;
    }

    // Focus moved here is the state's doing, so the $focus and $blur bindings it would trigger
    // stay quiet (see FocusEvent.isRuntimeFocusChange).
    const wasRuntimeFocusChange = FocusEvent.isRuntimeFocusChange;
    FocusEvent.isRuntimeFocusChange = true;

    try {
      $.#moveFocus(focusCandidates, blurCandidates, isPageArrival);
    } finally {
      FocusEvent.isRuntimeFocusChange = wasRuntimeFocusChange;
    }
  }

  // Like toText(), but returns the binary, with the bytes of one that isn't valid UTF-8 as they are.
  // Deps: [String.Chars.to_string/1]
  static toBitstring(term) {
    if (Type.isBinary(term)) {
      return term;
    }

    return Type.isAtom(term) || Type.isNumber(term)
      ? Type.bitstring($.toText(term))
      : Elixir_String_Chars["to_string/1"](term);
  }

  // Similar to Kernel.to_string/1
  // (it is supposed to be a fast alternative to Kernel.to_string/1 for the client-side renderer only)
  // Always returns a string: a binary that isn't valid UTF-8 gives the text the browser would show.
  // Deps: [:erlang.float_to_binary/2, String.Chars.to_string/1]
  static toText(term) {
    // Cases ordered by expected frequency (most common first)
    switch (Type.typeOf(term)) {
      case "atom": {
        const text = Type.atomToString(term);

        return text === "nil" ? "" : text;
      }

      case "bitstring":
        if (Type.isBinary(term)) {
          return Bitstring.toDisplayText(term);
        }
        break;

      case "integer":
        return Type.integerToBigInt(term).toString();

      case "float":
        return Bitstring.toText(
          Erlang["float_to_binary/2"](term, FLOAT_TO_BINARY_OPTS),
        );
    }

    return Bitstring.toDisplayText(Elixir_String_Chars["to_string/1"](term));
  }

  // Based on validate_declared_state/3
  //
  // put_state/2,3 can't tell which module it runs in, so the state is checked where the struct comes
  // back from the module's own code. Of several undeclared keys the smallest in term order is named,
  // so the message doesn't depend on map order.
  //
  // WARNING: must match validate_declared_state/3 on the server.
  static validateDeclaredState(state, moduleProxy, handler) {
    const declaredNames = Renderer.#getDeclaredStateNames(moduleProxy);

    const undeclaredKeys = Type.mapKeys(state).filter(
      (key) => !declaredNames.has(Type.encodeMapKey(key)),
    );

    if (undeclaredKeys.length === 0) {
      return;
    }

    Interpreter.raiseError(
      "Hologram.StateError",
      Renderer.#undeclaredStateMessage(
        Renderer.#smallestStateKey(undeclaredKeys),
        moduleProxy,
        handler,
      ),
    );
  }

  // WARNING: must match value_dom_to_text/1 on the server: parts evaluate raw and
  // concatenate, with no escaping.
  static valueDomToBitstring(valueDom) {
    // Early exit for empty case
    if (Type.isEmptyList(valueDom)) {
      return Type.bitstring("");
    }

    const bitstringChunks = [];

    for (const part of Type.listItems(valueDom)) {
      if (Type.atomToString(Type.tupleGet(part, 0)) === "text") {
        bitstringChunks.push(Type.tupleGet(part, 1));
      } else {
        // expression
        const value = Type.tupleGet(Type.tupleGet(part, 1), 0);

        $.#refuseMarkupValue(value);

        const chunk = $.toBitstring(value);

        // Keeps the text on the value, so later renders join texts instead of decoding the bytes again.
        Bitstring.maybeSetTextFromBytes(chunk);

        bitstringChunks.push(chunk);
      }
    }

    return Bitstring.concat(bitstringChunks);
  }

  // Returns true when the modifiers map carries an allow_default modifier, which opts the binding
  // out of the framework's preventDefault.
  // Deps: [:maps.is_key/2]
  static #allowDefaultFromModifiers(modifiersDom) {
    if (!modifiersDom) {
      return false;
    }

    return Type.isTrue(
      Erlang_Maps["is_key/2"](Type.atom("allow_default"), modifiersDom),
    );
  }

  // Puts the element rendered under the drag image's ref on the drag, at its offset from the
  // pointer. What's on the page decides whether there is one, and a drag shouldn't fail over its
  // preview, so a ref with nothing under it logs an error and leaves the browser's default image.
  static #applyDragImage(store, {ref, x, y}) {
    if (ref === null) {
      return;
    }

    if (
      Type.isAtom(ref) &&
      (Type.atomToString(ref) === "window" ||
        Type.atomToString(ref) === "document")
    ) {
      const refName = Type.atomToString(ref);

      console.error(
        `Hologram: the drag image needs an element, but :${refName} names the ${refName}, so the browser's default drag image is used`,
      );

      return;
    }

    const element = ElementRefRegistry.get(ref);

    if (element === null) {
      console.error(
        `Hologram: no element is rendered under the drag image's ref ${Interpreter.inspect(ref)}${ElementRefRegistry.missingElementHint(ref, null)}, so the browser's default drag image is used`,
      );

      return;
    }

    store.setDragImage(element, x, y);
  }

  // Puts a drag source's declaration on the drag: each data type's string, a nil removing its type,
  // and the allowed effects and the drag image when declared. Other data the browser put on a link
  // or an image stays.
  static #applyDragSource(event, dataTransfer) {
    const store = event.dataTransfer;

    if (!store) {
      return;
    }

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    for (const [type, value] of dataTransfer.data) {
      if (value === null) {
        store.clearData(type);
      } else {
        store.setData(type, value);
      }
    }

    if (dataTransfer.effectsAllowed !== null) {
      store.effectAllowed = dataTransfer.effectsAllowed;
    }

    if (dataTransfer.image !== null) {
      $.#applyDragImage(store, dataTransfer.image);
    }
  }

  // The dragstart listener every drag source shares. The first to run for a drag applies the
  // nearest source on the event's path, from where the drag starts outward, and the others skip
  // the drag.
  static #applyNearestDragSource(event) {
    if ($.#appliedDragStarts.has(event)) {
      return;
    }

    $.#appliedDragStarts.add(event);

    const source = event
      .composedPath()
      .map((node) => $.#dragSources.get(node))
      .find((candidate) => candidate !== undefined);

    source?.(event);
  }

  static #asciiDowncase(text) {
    return text.replace(/[A-Z]+/g, (letters) => letters.toLowerCase());
  }

  // Based on Hologram.Template.Helpers.attribute_name_spelling/2
  //
  // How an attribute name is spelled on an element in the given namespace once the HTML parser has
  // read it. Names are lowercased in ASCII only, as the parser's tokenizer does.
  static #attributeNameSpelling(name, namespace) {
    const downcased = $.#asciiDowncase(name);

    const adjustedNames =
      namespace === "svg"
        ? SVG_ADJUSTED_ATTRIBUTE_NAMES
        : namespace === "math"
          ? MATHML_ADJUSTED_ATTRIBUTE_NAMES
          : null;

    return adjustedNames !== null && Object.hasOwn(adjustedNames, downcased)
      ? adjustedNames[downcased]
      : downcased;
  }

  // Based on attribute_spelling_check/2
  //
  // How much of an element's attribute names the render checks, see #validateNameSpellings.
  static #attributeSpellingCheck(spelling, isOpen) {
    if (spelling === "dynamic_tag" || spelling === "spread") {
      return "all";
    }

    return isOpen ? "namespace_dependent" : "none";
  }

  // The lengths of the per-render binding lists that hold a vnode or a target to resolve after the
  // patch, for #truncateBindings to cut them back to. refBindings isn't among them: the server
  // claims a ref wherever it sits, so the client keeps the claim, and a ref whose element never
  // gets a DOM node looks up as null.
  static #bindingCounts() {
    return {
      drag: $.dragBindings.length,
      listener: $.listenerBindings.length,
      reach: $.reachBindings.length,
      resize: $.resizeBindings.length,
    };
  }

  // Builds one event binding from a "$"-prefixed attribute, shared by element and window bindings.
  // Returns an {eventName, handler} descriptor (the handler runs modifier matching, dispatch, and
  // debounce/throttle), or null when the attribute is not an event binding. slotKey identifies the
  // binding for debounce/throttle windows - the attribute index for elements, the binding index for
  // window bindings, which all share the same currentTarget.
  static #buildEventBinding(
    attrDom,
    slotKey,
    tagName,
    attrsVdom,
    defaultTarget,
  ) {
    const attributeName = $.#eventAttributeName(attrDom);

    if (attributeName === null || !attributeName.startsWith("$")) {
      return null;
    }

    const originalEventName = attributeName.substring(1);

    // $key names the place an element holds in its template rather than something that happens to
    // it, so it binds nothing. Without this it would register a listener for an event called "key",
    // which no browser fires.
    if (originalEventName === "key") {
      return null;
    }

    // $data_transfer declares what a drag carries and how a drop target takes it, which the drag
    // listeners apply, so it binds nothing either. Without this it would register a listener for an
    // event called "datatransfer", which no browser fires.
    if (originalEventName === "data_transfer") {
      return null;
    }

    // $focused says whether the element should have focus rather than something that happens to it,
    // so it binds nothing either. Without this it would register a listener for an event called
    // "focused", which no browser fires.
    if (originalEventName === "focused") {
      return null;
    }

    // $ref names the element for a lookup rather than something that happens to it, so it binds
    // nothing either. Without this it would register a listener for an event called "ref", which no
    // browser fires.
    if (originalEventName === "ref") {
      return null;
    }

    // click_outside is not a per-element listener: the dismissing click lands on another element,
    // so it is collected as a document-level "click" binding in #renderElement. Returning null here
    // keeps it out of the element's "on" map.
    if (originalEventName === "click_outside") {
      return null;
    }

    // A scroll-edge reach ($reach_top/bottom/left/right) is delivered by a scroll listener reading
    // the container's own scroll metrics, not a DOM event, so it is collected as a deferred binding
    // in #renderElement. Returning null keeps it out of the element's "on" map, where the browser
    // would never fire it.
    if (originalEventName.startsWith("reach_") && tagName !== null) {
      return null;
    }

    // resize on a real element is delivered by a ResizeObserver, not a DOM event, so it is collected
    // as an observer binding in #renderElement. Returning null keeps it out of the element's "on"
    // map, where the browser would never fire it. A <window> binding (tagName null) keeps flowing
    // through here onto the native resize DOM event.
    if (originalEventName === "resize" && tagName !== null) {
      return null;
    }

    const normalizedEventName = $.#normalizeEventName(originalEventName);

    const effectiveDomEventName = $.#mapEventName(
      normalizedEventName,
      tagName,
      attrsVdom,
    );

    const handler = $.#buildEventHandler(
      attrDom,
      slotKey,
      effectiveDomEventName,
      defaultTarget,
    );

    return {eventName: effectiveDomEventName, handler};
  }

  // Builds the handler an event binding fans an event into: it matches the event against any filter
  // modifiers, dispatches through UiEvents.handle, and runs the dispatch under the binding's
  // debounce/throttle window. slotKey scopes that window within getThrottleTarget(event) - the
  // object whose timers the window lives on. A DOM event reads its currentTarget there (the default);
  // a ResizeObserverEntry has none, so the observer path passes a getter reading the entry's target,
  // and click_outside listens on the document, so it passes one reading the bound element. holdsClick
  // makes a dispatch that runs during the event, a click, hold what else the click dispatches (see
  // ClickHold.hold). Only click_outside sets it.
  static #buildEventHandler(
    attrDom,
    slotKey,
    effectiveDomEventName,
    defaultTarget,
    getThrottleTarget = (event) => event.currentTarget,
    holdsClick = false,
  ) {
    const modifiersDom = $.#modifiersDom(attrDom);
    const allowDefault = $.#allowDefaultFromModifiers(modifiersDom);
    const debounceMs = $.#debounceMsFromModifiers(modifiersDom);
    const forcePreventDefault = $.#preventDefaultFromModifiers(modifiersDom);
    const once = $.#onceFromModifiers(modifiersDom);
    const stopPropagation = $.#stopPropagationFromModifiers(modifiersDom);
    const throttleMs = $.#throttleMsFromModifiers(modifiersDom);

    return (event) => {
      if (modifiersDom && !$.#eventMatchesModifiers(modifiersDom, event)) {
        return;
      }

      // Process the event synchronously: UiEvents.handle runs preventDefault and reads the event
      // payload now, while the event is live, then returns the dispatch (or null when ignored).
      // Only the dispatch is debounced - deferring preventDefault would let the browser's native
      // default fire before it could be blocked.
      const dispatch = UiEvents.handle(
        event,
        effectiveDomEventName,
        Type.tupleGet(attrDom, 1),
        defaultTarget,
        allowDefault,
        stopPropagation,
        forcePreventDefault,
      );

      if (dispatch === null) {
        return;
      }

      // The throttle target is read synchronously here - a DOM event nulls its currentTarget after
      // dispatch. Debounce and throttle are mutually exclusive (enforced at compile time), so at
      // most one applies. It doubles as the once key: the bound element for DOM, click_outside and
      // window/document, the observed element or reach container for the observer transports.
      const throttleTarget = getThrottleTarget(event);

      // A spent once binding has already run preventDefault / stop_propagation above, so it only
      // stops re-dispatching: return before routing the dispatch.
      if (once && Once.hasFired(throttleTarget, slotKey)) {
        return;
      }

      // A click on a label comes with a second click on its input. The check comes before the
      // throttle, which would keep the second click for its trailing edge.
      if (holdsClick && ClickHold.hasDispatched(throttleTarget, slotKey)) {
        return;
      }

      // Whether the dispatch has been handed on, so that one that runs now comes from a timer or a
      // flush.
      let isRouted = false;

      const finalDispatch = () => {
        // Mark fired when the dispatch actually runs, not when the event arrives, so once is spent
        // on the real fire: a debounce coalesces the burst into one trailing fire that spends it,
        // and a throttle leading edge spends it before the next event so the trailing edge never
        // fires.
        if (once) {
          Once.markFired(throttleTarget, slotKey);
        }

        // The click hasn't reached its target yet, and the action's render can remove the target,
        // so the dispatch waits until the click is over. One that runs from a timer has no click to
        // wait for, and a hold would only delay it and what else is dispatched then. One that a
        // submit flushes waits until the form's fields are read, since the render can remove them.
        if (holdsClick && !isRouted) {
          ClickHold.hold(event, throttleTarget, slotKey);
          dispatch();
        } else if (holdsClick && ClickHold.isFlushingForm()) {
          ClickHold.dispatchPastSubmit(event, dispatch);
        } else {
          dispatch();
        }
      };

      if (debounceMs !== null) {
        Debouncer.run(throttleTarget, slotKey, debounceMs, finalDispatch);
      } else if (throttleMs !== null) {
        Throttler.run(throttleTarget, slotKey, throttleMs, finalDispatch);
      } else {
        finalDispatch();
      }

      isRouted = true;
    };
  }

  // Based on build_layout_props_dom/2
  // Deps: [:maps.from_list/1, :maps.merge/2]
  //
  // The page's values are passed by name with no template in between, so a layout prop holding a
  // field that isn't ready, by the page's unready map, is told so here.
  static #buildLayoutPropsDom(pageModuleProxy, pageValues, unreadyMap) {
    const propsFromPage = Erlang_Maps["from_list/1"](
      pageModuleProxy["__layout_props__/0"](),
    );

    const propsWithCid = Erlang_Maps["merge/2"](
      propsFromPage,
      Type.map([[Type.atom("cid"), Type.bitstring("layout")]]),
    );

    const propsWithPageValues = Erlang_Maps["merge/2"](
      propsWithCid,
      pageValues,
    );

    return Type.list(
      Type.mapEntries(propsWithPageValues).map(([name, value]) => {
        const propDom = Type.tuple([
          Type.bitstring(Type.atomToString(name)),
          Type.keywordList([[Type.atom("expression"), Type.tuple([value])]]),
        ]);

        return Type.mapHas(unreadyMap, name)
          ? Renderer.#markPropUnready(propDom)
          : propDom;
      }),
    );
  }

  // Based on cast_props/2
  //
  // Returns the props and the set of the names of those that aren't ready, which on the server there
  // are none of. The entry that gives a prop its value, the last one under its name, tells whether
  // it is ready.
  static #castProps(propsDom, moduleProxy) {
    const allowedPropDoms = Renderer.#filterAllowedProps(
      Renderer.#expandPropSpreads(propsDom),
      moduleProxy,
    );

    const propsTuples = allowedPropDoms
      .map((propDom) => Renderer.#evalutatePropValue(propDom))
      .map((propDom) => Renderer.#normalizePropName(propDom));

    const unready = new Set();

    for (const propDom of allowedPropDoms) {
      const name = Bitstring.toText(Type.tupleGet(propDom, 0));

      if (Renderer.#isPropUnready(propDom)) {
        unready.add(name);
      } else {
        unready.delete(name);
      }
    }

    return {
      props: Erlang_Maps["from_list/1"](Type.list(propsTuples)),
      unready,
    };
  }

  // Based on children_checked_spelling?/3
  //
  // Whether the build checked the names of the elements its template writes inside the element for
  // their namespace: once the element tells their namespace, and until something it doesn't write,
  // like a component or slot content, starts. An element whose start tag ends SVG or MathML content
  // is in HTML, and so tells it. A dynamic tag's content goes where the render puts it, and an
  // annotation-xml's encoding can come from an expression, so neither tells it.
  //
  // WARNING: must match children_checked_spelling?/3 on the server.
  static #childrenCheckedSpelling(tagName, spelling, checkedSpelling) {
    if (spelling === "dynamic_tag" || tagName === "annotation-xml") {
      return false;
    }

    return checkedSpelling || Nesting.isForeignBreakout(tagName, []);
  }

  // Records each $click_outside attribute on the element as a document-level "click" binding: it
  // listens on the document (the dismissing click lands on another element) and dispatches only when
  // the click target is outside the bound element's subtree, so an inside click runs no modifier
  // either, not even prevent_default. The element is read from the vnode's live `.elm` at dispatch -
  // Snabbdom sets it during patch, and the binding is only reconciled into a real listener after
  // that. The Hologram event type is the synthetic "click_outside" - the DSL name unchanged,
  // deliberately not run through #normalizeEventName, since there is no DOM event to map to.
  //
  // The handler keys its once state and its debounce/throttle window on the bound element, as
  // the event's currentTarget is the document. So a once binding re-arms when the element is
  // re-created and stays inert until then, like a DOM-element once binding.
  static #collectClickOutsideBindings(attrsDom, elementVnode, defaultTarget) {
    let nextIndex = 0;

    for (const attrDom of Type.listItems(attrsDom)) {
      const attrIndex = nextIndex++;

      if ($.#eventAttributeName(attrDom) !== "$click_outside") {
        continue;
      }

      const dispatchOutsideClick = $.#buildEventHandler(
        attrDom,
        attrIndex,
        "click_outside",
        defaultTarget,
        () => elementVnode.elm,
        true,
      );

      const handler = (event) => {
        if (!Dom.wrap(elementVnode.elm).contains(event.target)) {
          dispatchOutsideClick(event);
        }
      };

      // Capture phase: Hologram renders synchronously inside the click handler, so a bubble-phase
      // listener installed while the opening click is still bubbling would fire for that very click
      // and self-dismiss. Capture sidesteps it - that phase has already passed by install time.
      const {key, attach} = EventListeners.domEvent(document, "click", true);

      $.listenerBindings.push({
        target: document,
        key,
        attach,
        handler,
        slotKey: $.listenerBindings.length,
        // click_outside once is keyed on the bound element and torn down when that element is
        // removed (its handler drops out of the shared document listener), not proactively filtered
        // here - so resolveListenerBindings must never drop it for a reused positional slot.
        once: false,
      });
    }
  }

  // An element whose $data_transfer declares data, allowed effects or a drag image is a drag
  // source. A drag that starts in it, on it or on an element inside it that declares none, carries
  // what it declares. Nested sources would each put theirs on the same drag, so only the one
  // nearest to where the drag starts does: every source gets a capture-phase dragstart listener,
  // and the first to run, the outermost, looks up the nearest source on the event's path and
  // applies it for all of them. Running in the capture phase, it applies before any $drag_start
  // binding on the path reads the drag.
  static #collectDragSourceBinding(elementVnode, dataTransfer) {
    if (!dataTransfer?.isSource) {
      return;
    }

    $.dragBindings.push({
      vnode: elementVnode,
      eventName: "dragstart",
      handler: $.#applyNearestDragSource,
      source: (event) => $.#applyDragSource(event, dataTransfer),
    });
  }

  // An element or a <window>/<document> tag with an enabled $drop binding is a drop target. The
  // browser fires drop only on an element whose dragenter and dragover defaults were prevented, so
  // both are, by one pair of capture-phase listeners however many $drop bindings the tag has. A
  // disabled $drop leaves the drag alone. The drop's own default is the $drop binding's to prevent
  // (see DropEvent), so allow_default can let it through.
  //
  // A drop target's declared drop effect is set by the same listeners. They run from the window
  // inward, so the nearest drop target that declares one has the last word.
  static #collectDropTargetBindings(attrsDom, place, dataTransfer) {
    let hasEnabledDropBinding = false;

    for (const attrDom of Type.listItems(attrsDom)) {
      if ($.#isEnabledDropBinding(attrDom)) {
        hasEnabledDropBinding = true;
        break;
      }
    }

    if (!hasEnabledDropBinding) {
      return;
    }

    const dropEffect = dataTransfer?.dropEffect ?? null;

    const handler =
      dropEffect === null
        ? $.#preventDefault
        : (event) => {
            $.#preventDefault(event);

            if (event.dataTransfer) {
              event.dataTransfer.dropEffect = dropEffect;
            }
          };

    for (const eventName of ["dragenter", "dragover"]) {
      $.dragBindings.push({...place, eventName, handler});
    }
  }

  // Snabbdom insert hook: runs once the whole patch is in the document, where .focus() can work -
  // the create hook runs before the element is attached. An element that enters the page carrying
  // autofocus takes focus, whether $focused put it there or the template wrote it, on a mount and
  // after an action alike. That is what autofocus means when the page loads, so it means the same
  // when an element appears later.
  static #collectInsertedFocus(vnode) {
    if ($.#hasAutofocus(vnode)) {
      $.focusCandidates.push(vnode.elm);
    }
  }

  // Records a <window>/<document> tag's event bindings into the per-render accumulator, tagged with
  // the target the listener attaches to. Each binding is keyed by its position across all listener
  // bindings this render, so debounce/throttle windows stay independent even though listeners on one
  // target share a currentTarget. A bare tag (no attributes) records nothing. A listener target has
  // no element tag name, so event-name mapping is skipped (passed null).
  static #collectListenerBindings(target, attrsDom, defaultTarget) {
    const dataTransfer = $.#renderDataTransfer(
      attrsDom,
      target === window ? "window" : "document",
    );

    const dropSlots = [];

    for (const attrDom of Type.listItems(attrsDom)) {
      const slotKey = $.listenerBindings.length;

      const binding = $.#buildEventBinding(
        attrDom,
        slotKey,
        null,
        {},
        defaultTarget,
      );

      if (binding !== null) {
        const {key, attach} = EventListeners.domEvent(
          target,
          binding.eventName,
        );

        const once = $.#onceFromModifiers($.#modifiersDom(attrDom));

        $.listenerBindings.push({
          target,
          key,
          attach,
          handler: binding.handler,
          slotKey,
          once,
        });

        if ($.#isEnabledDropBinding(attrDom)) {
          dropSlots.push({once, slotKey});
        }
      }
    }

    $.#collectDropTargetBindings(attrsDom, {target, dropSlots}, dataTransfer);
  }

  // Records each $reach_<edge> attribute on the element as a deferred scroll-edge binding. A reach
  // is delivered by a scroll listener reading the container's own scroll metrics, not a DOM event,
  // so it cannot ride the element's "on" map, and the container is a live DOM node Snabbdom sets on
  // the vnode only during patch. So the binding carries the vnode, the edge, its handler, and the
  // within modifier's distance, and resolveReachBindings turns it into a registry binding once `.elm`
  // exists. The handler keys its debounce/throttle window on the dispatched event's target (the
  // container). The Hologram event type is "reach_<edge>", which selects ReachEvent and carries the
  // edge for a handler that branches on it.
  static #collectReachBindings(attrsDom, elementVnode, defaultTarget) {
    let nextIndex = 0;

    for (const attrDom of Type.listItems(attrsDom)) {
      const attrIndex = nextIndex++;
      const attributeName = $.#eventAttributeName(attrDom);

      if (attributeName === null) {
        continue;
      }

      const eventName = attributeName.substring(1);

      if (!eventName.startsWith("reach_")) {
        continue;
      }

      const edge = eventName.substring("reach_".length);
      const modifiersDom = $.#modifiersDom(attrDom);
      const within = $.#withinFromModifiers(modifiersDom);

      const handler = $.#buildEventHandler(
        attrDom,
        attrIndex,
        eventName,
        defaultTarget,
        (event) => event.target,
      );

      $.reachBindings.push({
        vnode: elementVnode,
        edge,
        handler,
        within,
        slotKey: attrIndex,
        once: $.#onceFromModifiers(modifiersDom),
      });
    }
  }

  // Records each $resize attribute on the element as a deferred resize-observer binding. Element
  // resize is delivered by a ResizeObserver, not a DOM event, so it cannot ride the element's "on"
  // map, and the observer's target is the element's live DOM node, which Snabbdom sets on the vnode
  // only during patch. So the binding carries the vnode and its handler, and resolveResizeBindings
  // turns it into a registry binding once `.elm` exists. The handler keys its debounce/throttle
  // window on the entry's target (the observed element), as a ResizeObserverEntry has no
  // currentTarget. The Hologram event type is "resize", the same one the window binding dispatches.
  static #collectResizeBindings(attrsDom, elementVnode, defaultTarget) {
    let nextIndex = 0;

    for (const attrDom of Type.listItems(attrsDom)) {
      const attrIndex = nextIndex++;

      if ($.#eventAttributeName(attrDom) !== "$resize") {
        continue;
      }

      const handler = $.#buildEventHandler(
        attrDom,
        attrIndex,
        "resize",
        defaultTarget,
        (event) => event.target,
      );

      $.resizeBindings.push({
        vnode: elementVnode,
        handler,
        slotKey: attrIndex,
        once: $.#onceFromModifiers($.#modifiersDom(attrDom)),
      });
    }
  }

  // Snabbdom update hook, for an element the diff kept. Only a change asks for focus: a re-render
  // that declares the same thing again leaves focus where the user put it. A page arrival is the
  // exception, see isPageArrival.
  //
  // What the previous render declared is read off its autofocus attribute rather than its
  // hologramFocused: an element kept from a navigation's interim page carries the attribute the
  // server rendered and no hologramFocused, and it was focused when that page appeared, so the
  // mount's render must see no change on it.
  static #collectUpdatedFocus(oldVnode, newVnode) {
    const hadAutofocus = $.#hasAutofocus(oldVnode);

    if ($.#hasAutofocus(newVnode) && ($.isPageArrival || !hadAutofocus)) {
      $.focusCandidates.push(newVnode.elm);
    }

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    if (hadAutofocus && newVnode.data.hologramFocused === false) {
      $.blurCandidates.push(newVnode.elm);
    }
  }

  // Based on completes_sequence?/2
  //
  // Whether the given text starts with a whole guarded sequence of the given element. Lowercasing a
  // non-ASCII letter never makes a text match one.
  //
  // WARNING: must match completes_sequence?/2 on the server.
  static #completesSequence(text, tagName) {
    const lowercaseText = text.toLowerCase();

    return GUARDED_SEQUENCES[tagName].some((sequence) =>
      lowercaseText.startsWith(sequence),
    );
  }

  // Based on compose_attribute_name/2
  // HTML attribute names are dash-separated, while Elixir identifiers can't contain dashes, so each
  // name segment converts to the convention of the namespace it lands in. Nesting composes the
  // segments with hyphens, e.g. %{data: %{user_id: 1}} becomes "data-user-id".
  static #composeAttributeName(key, namePrefix) {
    const name = $.#validateSpreadKey($.toBitstring(key));
    const segment = Bitstring.toDisplayText(name).replaceAll("_", "-");

    return namePrefix === null ? segment : `${namePrefix}-${segment}`;
  }

  // Based on component_key_scope/3
  //
  // The key scope a component's template renders in. A $key on the component takes the place of
  // the item's own part, and so does the cid of a stateful component placed in a loop item, since
  // the cid already is that component's identity. A stateful component can't take both: two
  // identities could disagree. An override is a scope of its own, never a change to the one the
  // component was given.
  //
  // WARNING: must match component_key_scope/3 on the server.
  // Deps: [:maps.get/2]
  static #componentKeyScope(explicitKey, props, keyScope) {
    const hasCid = Renderer.#hasCidProp(props);

    if (explicitKey !== null) {
      if (hasCid) {
        Interpreter.raiseArgumentError(
          "a stateful component is keyed by its cid, so it can't take $key",
        );
      }

      return $.#putKeyScopeLevel(keyScope, $.#explicitKeyPart(explicitKey));
    }

    if (hasCid && keyScope) {
      const body = $.#keyBody(Erlang_Maps["get/2"](Type.atom("cid"), props));

      return body === null
        ? keyScope
        : $.#putKeyScopeLevel(keyScope, `#${body}`);
    }

    return keyScope;
  }

  // Based on Hologram.Component.Derived.compute/6
  //
  // Computes the given derived field entries in the order given, each function given its arguments
  // by name: the props (params on a page), then the state, then the values computed so far. A
  // query result is normalized, checked against the field's type and answered by the data layer;
  // any other result is checked against the field's type. Returns the computed values with the new
  // ones added.
  //
  // The fields that aren't ready (see DataLayer.answerDerivedQuery) are added to the given set of
  // names, the unready set, which the props that aren't ready and the fields computed before them
  // are already in: a field reading a prop or a field that isn't ready isn't ready either, since its
  // value comes from the old answer. The cid is the component's, or null for one rendered without a
  // cid.
  //
  // WARNING: must match compute/6 on the server, messages included - but for a value each tier
  // spells with its own inspect, which spell structs and the key order of maps differently, for a
  // claim of trust, which the client's trust/1 refuses in its own words where the field's function
  // calls it, and for a query reading a type with no allow lines, which only the server refuses
  // (see QueryCheck).
  // Deps: [:maps.put/3]
  static #computeDerived(
    moduleProxy,
    entries,
    props,
    state,
    computed,
    stateless,
    cid = null,
    unready = new Set(),
  ) {
    if (entries.length === 0) {
      return computed;
    }

    const module = Interpreter.moduleExName(moduleProxy.__exModule__);
    let acc = computed;

    for (const entry of entries) {
      const args = entry.args.map((name) =>
        Renderer.#derivedArgument(
          name,
          entry,
          moduleProxy,
          module,
          props,
          state,
          acc,
          stateless,
        ),
      );

      const mark = ActionLock.mark();

      const result = Interpreter.withNoWaitPlace(
        () => `derived field ${Interpreter.inspect(entry.name)} in ${module}`,
        () => Interpreter.callAnonymousFunction(entry.function, args),
      );

      // A field's function that calls one that awaits a task returns a promise.
      if (result instanceof Promise) {
        Interpreter.raiseCantWaitError(
          result,
          `derived field ${Interpreter.inspect(entry.name)} in ${module}`,
          "a derived field can't wait for it",
          mark,
        );
      }

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      const {ready, value} = Renderer.#derivedValue(
        result,
        entry,
        moduleProxy,
        module,
        args,
        cid,
      );

      if (
        !ready ||
        entry.args.some((name) => unready.has(Type.atomToString(name)))
      ) {
        unready.add(Type.atomToString(entry.name));
      }

      acc = Erlang_Maps["put/3"](entry.name, value, acc);
    }

    return acc;
  }

  // Whether rendered children hold trusted HTML, at any depth.
  static #containsTrustedHtml(childrenVdom) {
    return childrenVdom.some(
      (child) =>
        typeof child === "object" &&
        child !== null &&
        (child.sel === TRUSTED_HTML_SEL ||
          (Array.isArray(child.children) &&
            $.#containsTrustedHtml(child.children))),
    );
  }

  static #contextKey(opts) {
    return Interpreter.accessKeywordListElement(
      opts,
      Type.atom("from_context"),
    );
  }

  // Based on data_transfer_entries/1
  // The entries of a $data_transfer value: a keyword list's, each key once, in the order written, or
  // a map's, in the order of their keys, which both renderers can reproduce.
  static #dataTransferEntries(value) {
    if (Type.isMap(value) && !Type.isStruct(value)) {
      return Type.mapEntries(value).toSorted(([keyA], [keyB]) =>
        Interpreter.compareTerms(keyA, keyB),
      );
    }

    if (!Type.isProperList(value) || !Type.isKeywordList(value)) {
      Interpreter.raiseMisuseError(
        `the $data_transfer attribute takes a keyword list or a map, got ${$.#inspectDataTransferValue(value)}`,
      );
    }

    const entries = Array.from(Type.listItems(value), (entry) =>
      Type.tupleToArray(entry),
    );

    const seenKeys = new Set();

    for (const [key] of entries) {
      if (seenKeys.has(Type.atomToString(key))) {
        Interpreter.raiseMisuseError(
          `the $data_transfer attribute takes each key once, but got the ${$.#inspectDataTransferValue(key)} key twice`,
        );
      }

      seenKeys.add(Type.atomToString(key));
    }

    return entries;
  }

  // Returns the debounce window in milliseconds from a modifiers map, or null when there is no
  // debounce modifier.
  static #debounceMsFromModifiers(modifiersDom) {
    if (!modifiersDom) {
      return null;
    }

    const debounce = Type.mapGet(modifiersDom, Type.atom("debounce"));

    return debounce === undefined ? null : Type.integerToNumber(debounce);
  }

  // Based on dedupe_attributes/1
  // Event attributes are exempt, because a tag may carry multiple bindings which share a base name
  // once their modifiers are decomposed at compile time, e.g. both $key_down.enter and
  // $key_down.escape are named "$key_down".
  // A flat run of alternating names and values, with null for an attribute that has no value.
  static #decodeAttributes(attributes) {
    const decoded = new Array(attributes.length / 2);

    for (let i = 0, j = 0; i < attributes.length; i += 2, j += 1) {
      const value = attributes[i + 1];

      decoded[j] = Type.tuple([
        Type.bitstring(attributes[i]),
        value === null
          ? Type.list([])
          : Type.keywordList([[Type.atom("text"), Type.bitstring(value)]]),
      ]);
    }

    return decoded;
  }

  static #decodeNode(node) {
    if (typeof node === "string") {
      return Type.tuple([Type.atom("text"), Type.bitstring(node)]);
    }

    if (node.length === 3) {
      return Type.tuple([
        Type.atom("tree_element"),
        Type.bitstring(node[0]),
        Type.list(Renderer.#decodeAttributes(node[1])),
        Type.list(node[2].map(Renderer.#decodeNode)),
      ]);
    }

    if (node[0] === "c") {
      return Type.tuple([
        Type.atom("public_comment"),
        Type.list(node[1].map(Renderer.#decodeNode)),
      ]);
    }

    if (node[0] === "h") {
      return Type.tuple([Type.atom("trusted_html"), Type.bitstring(node[1])]);
    }

    return Type.tuple([Type.atom("doctype"), Type.bitstring(node[1])]);
  }

  static #dedupeAttributes(attrs) {
    const lastIndexByName = new Map();

    attrs.forEach(([name], index) => {
      if (!name.startsWith("$")) {
        lastIndexByName.set(name, index);
      }
    });

    return attrs.filter(
      ([name], index) =>
        name.startsWith("$") || lastIndexByName.get(name) === index,
    );
  }

  // Based on Hologram.Component.Derived's argument!/7
  static #derivedArgument(
    name,
    entry,
    moduleProxy,
    module,
    props,
    state,
    computed,
    stateless,
  ) {
    const propValue = Type.mapGet(props, name);

    if (propValue !== undefined) {
      return propValue;
    }

    if (
      stateless &&
      Renderer.#getDeclaredStateNames(moduleProxy).has(Type.encodeMapKey(name))
    ) {
      Interpreter.raiseError(
        "Hologram.StateError",
        `derived field ${Interpreter.inspect(entry.name)} in ${module} reads state ${Interpreter.inspect(name)}, which a component rendered without a cid doesn't have - give it a cid`,
      );
    }

    const stateValue = Type.mapGet(state, name);

    if (stateValue !== undefined) {
      return stateValue;
    }

    const computedValue = Type.mapGet(computed, name);

    if (computedValue !== undefined) {
      return computedValue;
    }

    Interpreter.raiseMisuseError(
      `derived field ${Interpreter.inspect(entry.name)} in ${module} reads ${Interpreter.inspect(name)}, which is not set - ${Renderer.#derivedUnsetHint(moduleProxy, name)}`,
    );
  }

  // Based on Hologram.Component.Derived's query_description/1
  static #derivedQueryDescription(term) {
    switch (term.cardinality) {
      case "count":
        return `a count of ${term.entity} rows`;

      case "one":
        return `one ${term.entity} row`;

      default:
        return `a set of ${term.entity} rows`;
    }
  }

  // Based on Hologram.Component.Derived's unset_hint/2
  //
  // Names init/2 where the server names init/3: a component the server initialized has its state
  // set by init/3 before the client sees it, so a state left unset here is one init/2 left unset.
  static #derivedUnsetHint(moduleProxy, name) {
    if (
      Renderer.#getDeclaredStateNames(moduleProxy).has(Type.encodeMapKey(name))
    ) {
      return "give it a default or set it in init/2";
    }

    if ("__params__/0" in moduleProxy) {
      return "pass it as a param of the page";
    }

    const definition = Renderer.#getPropDefinitions(moduleProxy).find((prop) =>
      Interpreter.isStrictlyEqual(Type.tupleGet(prop, 0), name),
    );

    return definition &&
      Renderer.#contextKey(Type.tupleGet(definition, 2)) !== null
      ? "the context has no such key"
      : "give it a default or pass it";
  }

  // Based on Hologram.Component.Derived's computed_value!/5
  //
  // The data layer answers the query (see DataLayer.answerDerivedQuery). The handle is read without
  // `?.`: a query reads rows of entity types, which only a build that declares them has, and that
  // build ships the data layer.
  //
  // Returns {ready, value}: a query's answer may not be ready yet (see
  // DataLayer.answerDerivedQuery), any other value is.
  static #derivedValue(value, entry, moduleProxy, module, args, cid) {
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    if (Renderer.#isDerivedQuery(value, entry.type)) {
      const term = Hologram.dataLayer.normalizeQuery(value);

      Renderer.#validateDerivedQueryType(term, entry, module);
      Renderer.#validateDerivedQuery(term, entry, module);
      Renderer.#validateDerivedArgs(term, entry, module, args);

      return Hologram.dataLayer.answerDerivedQuery(
        cid,
        module,
        entry.name,
        args,
        term,
      );
    }

    Renderer.#validateDerivedValueType(value, entry, module);

    Hologram.dataLayer?.forgetAnswer(cid, module, entry.name);

    return {ready: true, value};
  }

  static #determineInputType(tagName, attrs) {
    let typeAttr;

    switch (tagName) {
      case "input":
        typeAttr = attrs.find(([name, _valueDom]) => name === "type");
        return typeAttr
          ? $.#lowercaseTypeValue(Renderer.#valueDomToText(typeAttr[1]))
          : "text";

      case "select":
        return "select";

      case "textarea":
        return "textarea";
    }

    return null;
  }

  // Based on drop_leading_line_break/3
  //
  // Drops the line break the HTML parser drops at the start of a pre, a textarea or a listing from
  // the children of a dynamic tag naming one, and the text node itself when nothing is left of it.
  // Only template text is a text node here, so the line break a value starts with stays. Takes the
  // elements the children sit in, null when they aren't known, and then the element is read as an
  // HTML one.
  //
  // WARNING: must match drop_leading_line_break/3 on the server.
  static #dropLeadingLineBreak(childrenDom, tagName, ancestors) {
    if (
      !LEADING_LINE_FEED_ELEMENTS.has(tagName) ||
      Type.listItems(childrenDom).length === 0 ||
      (ancestors !== null && ancestors[0].namespace !== "html")
    ) {
      return childrenDom;
    }

    const [firstChild, ...rest] = Type.listItems(childrenDom);

    // A nil node, like an if block whose condition is false, is an atom.
    if (
      !Type.isTuple(firstChild) ||
      Type.atomToString(Type.tupleGet(firstChild, 0)) !== "text"
    ) {
      return childrenDom;
    }

    const binary = Type.tupleGet(firstChild, 1);
    const text = Bitstring.toDisplayText(binary);
    const lineBreakLength = /^(\r\n|\n|\r)?/.exec(text)[0].length;

    if (text.length === lineBreakLength) {
      return Type.list(rest);
    }

    if (lineBreakLength === 0) {
      return childrenDom;
    }

    // A binary that isn't valid UTF-8 is cut from its bytes, since a character it ends in the middle of
    // can go on in the next node.
    const keptBinary = Bitstring.isText(binary)
      ? Type.bitstring(text.slice(lineBreakLength))
      : Bitstring.takeChunk(
          binary,
          8 * lineBreakLength,
          8 * (Bitstring.byteCount(binary) - lineBreakLength),
        );

    return Type.list([
      Type.tuple([Type.tupleGet(firstChild, 0), keptBinary]),
      ...rest,
    ]);
  }

  // Based on duplicate_ref_message/3
  //
  // WARNING: must match duplicate_ref_message/3 on the server.
  static #duplicateRefMessage(ref, firstModule, secondModule) {
    return (
      `two elements are rendered under the ref ${Interpreter.inspect(ref)}${$.#refWriters(firstModule, secondModule)} - ` +
      "a ref names one element, so give each element a ref of its own, " +
      `like ${$.#refExample(ref)} for the items of a loop`
    );
  }

  // Based on ends_in_comment?/1
  //
  // Whether the last "<!--" of a script's literal text is still open at its end. The two dashes of a "<!--"
  // can be those of the "-->" too, as in "<!-->".
  //
  // WARNING: must match ends_in_comment?/1 on the server.
  static #endsInComment(text) {
    const start = text.lastIndexOf("<!--");

    return start !== -1 && !text.includes("-->", start + 2);
  }

  // Based on print_node/3 (text case)
  //
  // WARNING: must match print_node/3's last text clause on the server.
  static #escapeCommentText(text) {
    return text.replace(
      COMMENT_TEXT_ESCAPABLE_CHARS,
      (char) => COMMENT_TEXT_ESCAPES[char],
    );
  }

  // Based on escape_first_char/2
  //
  // Writes the first character, which has to be an ASCII one, as an escape. Both escapes read back as the
  // character inside a string literal, and a letter's does in an identifier too. The script one has four
  // digits, since a regular expression without the u flag doesn't read the form in braces. The space the
  // CSS one ends with is a part of it - see STYLE_TEXT_ESCAPES.
  //
  // WARNING: must match escape_first_char/2 on the server.
  static #escapeFirstChar(text, tagName) {
    const hex = text.charCodeAt(0).toString(16).toUpperCase();

    const escape =
      tagName === "script"
        ? `\\u${hex.padStart(4, "0")}`
        : `\\${hex.padStart(6, "0")} `;

    return escape + text.slice(1);
  }

  // Based on escape_key_text/1
  //
  // Backslash-escapes the characters key parts are delimited by. The slot key holds no "#", its
  // hash being base 36, so with values escaped every unescaped "#" after it starts a part, every
  // unescaped ":" is a suffix Vdom.dedupeKeys adds, and every unescaped "," inside a tuple's body
  // ends one of its elements. A value can therefore never pose as another part, as a repeat's
  // number or as two elements of a tuple.
  //
  // WARNING: must match escape_key_text/1 on the server.
  static #escapeKeyText(text) {
    return text.replace(/[\\#:,]/g, "\\$&");
  }

  // Based on escape_json_script_literal_text/1
  //
  // Writes every "<" as an escape. An unpaired backslash before one gets a second backslash, since it would
  // otherwise pair with the escape's own.
  //
  // WARNING: must match escape_json_script_literal_text/1 on the server.
  static #escapeJsonScriptLiteralText(text) {
    return text.replace(/\\.|</gs, (match) => {
      switch (match) {
        case "<":
          return "\\u003C";

        case "\\<":
          return "\\\\\\u003C";

        default:
          return match;
      }
    });
  }

  // Based on escape_json_string_text/1
  //
  // WARNING: must match escape_json_string_text/1 on the server.
  static #escapeJsonStringText(text) {
    return text.replace(
      JSON_STRING_TEXT_ESCAPABLE_CHARS,
      (char) =>
        JSON_STRING_TEXT_ESCAPES[char] ??
        `\\u${char.charCodeAt(0).toString(16).toUpperCase().padStart(4, "0")}`,
    );
  }

  // Based on escape_json_text/1
  //
  // Writes a value that is JSON itself, such as a whole document or a number. It isn't checked to be
  // valid.
  //
  // Valid JSON has a "<" only inside a string, where the escape reads back as it, and a raw carriage
  // return only as whitespace. The HTML parser turns "\r\n" and "\r" into "\n", so they are written
  // that way, or the text rendered here would differ from the one in the page.
  //
  // WARNING: must match escape_json_text/1 on the server.
  static #escapeJsonText(text) {
    return text.replace(/\r\n?/g, "\n").replaceAll("<", "\\u003C");
  }

  // Based on escape_literal_continuation/3
  //
  // Writes the first character of a literal text as an escape when the text completes a guarded
  // sequence the text before it starts. Neighbouring literal texts are merged and a value that goes on
  // with such a start has its first character escaped, so only an empty value can stand between the two.
  //
  // WARNING: must match escape_literal_continuation/3 on the server.
  static #escapeLiteralContinuation(text, sequenceStart, tagName) {
    if (
      sequenceStart !== "" &&
      $.#completesSequence(sequenceStart + text, tagName)
    ) {
      return $.#escapeFirstChar(text, tagName);
    }

    return text;
  }

  // Based on escape_literal_script_tags/1
  //
  // Writes the first character after the "<" of every script tag in a script's literal text as an escape.
  //
  // WARNING: must match escape_literal_script_tags/1 on the server.
  static #escapeLiteralScriptTags(childrenVdom) {
    return childrenVdom.map((child) =>
      typeof child === "string"
        ? child.replace(
            /<(\/?script[\t\n\f\r />])/gi,
            (_match, tag) => `<${$.#escapeFirstChar(tag, "script")}`,
          )
        : child,
    );
  }

  // Based on escape_range_marker/1
  //
  // WARNING: must match escape_range_marker/1 on the server.
  static #escapeRangeMarker(text) {
    return text === TRUSTED_HTML_RANGE_START || text === TRUSTED_HTML_RANGE_END
      ? text.replaceAll("-", "&#45;")
      : text;
  }

  // Based on stringify_for_script_interpolation/1
  static #escapeScriptText(text) {
    return text.replace(
      SCRIPT_TEXT_ESCAPABLE_CHARS,
      (char) => SCRIPT_TEXT_ESCAPES[char],
    );
  }

  // Based on stringify_for_style_interpolation/1
  static #escapeStyleText(text) {
    return text.replace(
      STYLE_TEXT_ESCAPABLE_CHARS,
      (char) => STYLE_TEXT_ESCAPES[char],
    );
  }

  // Based on escape_value_continuation/3
  //
  // Writes the first character of an escaped value as an escape when the value completes a guarded
  // sequence the text before it starts, or goes on with it to its end, so that what follows could
  // complete it.
  //
  // WARNING: must match escape_value_continuation/3 on the server.
  static #escapeValueContinuation(text, sequenceStart, tagName) {
    if (text === "" || sequenceStart === "") {
      return text;
    }

    const candidate = sequenceStart + text;

    if (
      $.#completesSequence(candidate, tagName) ||
      $.#isSequenceStart(candidate, tagName)
    ) {
      return $.#escapeFirstChar(text, tagName);
    }

    return text;
  }

  // A spread entry is {:spread, {value}} (see #isSpread) - its name slot holds the :spread atom
  // rather than a bitstring name. Event bindings can never come from a spread, since "$"-prefixed
  // keys are rejected during expansion, so the binding collectors read names through this and skip
  // spreads. They walk the unexpanded attribute list on purpose: their positional slot keys
  // (debounce and throttle windows, once state) must not shift when a spread's entry count
  // changes.
  static #eventAttributeName(attrDom) {
    return Renderer.#isSpread(attrDom)
      ? null
      : Bitstring.toText(Type.tupleGet(attrDom, 0));
  }

  // Based on expand_attribute/1
  // Returns unboxed [name, valueDom] pairs, since every caller unboxes the name anyway.
  //
  // A spread's own entries are sorted by name, so that rendering is reproducible: map key order is
  // undefined in Erlang, and a keyword list's order decides only which duplicate key wins, never how
  // the surviving entries are laid out. Array.prototype.sort() is stable, which is what keeps that
  // later-wins rule intact. Only the block a single spread expands to is sorted, so attributes
  // written literally in the markup keep their authored position.
  static #expandAttribute(attrDom) {
    if (!Renderer.#isSpread(attrDom)) {
      return [
        [
          Bitstring.toText(Type.tupleGet(attrDom, 0)),
          Type.tupleGet(attrDom, 1),
        ],
      ];
    }

    return $.#expandSpreadAttributes(
      Type.tupleGet(Type.tupleGet(attrDom, 1), 0),
      null,
    ).sort(([nameA], [nameB]) => StringOrder.compare(nameA, nameB));
  }

  // Based on expand_attribute_spreads/1
  // Spread entries are splatted into synthetic named attributes at the spread's position, so that
  // everything downstream (event attribute filtering, boolean attribute rules, value rendering) is
  // reached through the same path as attributes written literally in the markup. Names then resolve
  // positionally, last one wins. A tag with no spread is left alone, so that duplicate names written
  // literally keep behaving as they did.
  static #expandAttributeSpreads(attrsDom) {
    const attrDoms = Type.listToArray(attrsDom);

    const hasSpread = attrDoms.some((attrDom) => Renderer.#isSpread(attrDom));

    const expanded = attrDoms.flatMap((attrDom) => $.#expandAttribute(attrDom));

    return hasSpread ? $.#dedupeAttributes(expanded) : expanded;
  }

  // Based on expand_prop/1
  //
  // A spread that isn't ready makes each prop it sets not ready.
  static #expandProp(propDom) {
    if (!Renderer.#isSpread(propDom)) {
      return [propDom];
    }

    const propDoms = $.#expandSpreadProps(
      Type.tupleGet(Type.tupleGet(propDom, 1), 0),
    );

    return Renderer.#isPropUnready(propDom)
      ? propDoms.map((spreadPropDom) =>
          Renderer.#markPropUnready(spreadPropDom),
        )
      : propDoms;
  }

  // Based on expand_prop_spreads/1
  // Spread entries are splatted into synthetic named props at the spread's position, so that
  // everything downstream (filtering to declared props, name normalization, context injection,
  // defaults, cid detection) is reached through the same path as props written literally in the
  // markup. Names then resolve positionally, last one wins, which the final collapse into a map
  // already does - no deduplication step is needed here.
  //
  // Returns an array of prop tuples rather than a boxed list, since the caller iterates it anyway.
  static #expandPropSpreads(propsDom) {
    const propDoms = Type.listToArray(propsDom);

    const hasSpread = propDoms.some((propDom) => Renderer.#isSpread(propDom));

    return hasSpread
      ? propDoms.flatMap((propDom) => $.#expandProp(propDom))
      : propDoms;
  }

  // Based on expand_slots/3 (including fallback case)
  static #expandSlots(dom, slots, supplier) {
    // A nil node, like an if block whose condition is false, stays where it is, as on the server:
    // the children of a tag still count it, whatever template passes the tag on.
    if (Type.isNil(dom)) {
      return dom;
    }

    if (Type.isList(dom)) {
      return Renderer.#expandSlotsInNodes(dom, slots, supplier);
    }

    const nodeType = Type.atomToString(Type.tupleGet(dom, 0));

    if (nodeType === "component") {
      return Renderer.#expandSlotsInComponentNode(dom, slots, supplier);
    }

    if (nodeType === "dynamic_tag") {
      return Renderer.#expandSlotsInDynamicTagNode(dom, slots, supplier);
    }

    if (nodeType === "element") {
      return Renderer.#expandSlotsInElementNode(dom, slots, supplier);
    }

    if (nodeType === "loop_item") {
      return Renderer.#expandSlotsInLoopItemNode(dom, slots, supplier);
    }

    return dom;
  }

  // Based on expand_slots/3 (component case)
  static #expandSlotsInComponentNode(dom, slots, supplier) {
    const [nodeType, moduleAlias, propsDom, childrenDom] =
      Type.tupleToArray(dom);

    return Type.tuple([
      nodeType,
      moduleAlias,
      propsDom,
      Renderer.#expandSlots(childrenDom, slots, supplier),
    ]);
  }

  // Based on expand_slots/3 (dynamic tag case)
  static #expandSlotsInDynamicTagNode(dom, slots, supplier) {
    const [nodeType, value, attrsDom, childrenDom] = Type.tupleToArray(dom);

    return Type.tuple([
      nodeType,
      value,
      attrsDom,
      Renderer.#expandSlots(childrenDom, slots, supplier),
    ]);
  }

  // Based on expand_slots/3 (element cases)
  //
  // The content goes on rendering as written by the template that supplied it, though it now sits
  // in the children of a usage another template wrote.
  static #expandSlotsInElementNode(dom, slots, supplier) {
    const [nodeType, tagName, attrsDom, childrenDom] = Type.tupleToArray(dom);

    if (Interpreter.isStrictlyEqual(tagName, Type.bitstring("slot"))) {
      const slotDom = Interpreter.accessKeywordListElement(
        slots,
        Type.atom("default"),
      );

      return slotDom
        ? Type.tuple([Type.atom("slot_content"), supplier, slotDom])
        : Type.nil();
    }

    return Type.tuple([
      nodeType,
      tagName,
      attrsDom,
      Renderer.#expandSlots(childrenDom, slots, supplier),
    ]);
  }

  // Based on expand_slots/3 (loop item case)
  static #expandSlotsInLoopItemNode(dom, slots, supplier) {
    const [nodeType, source, nodes] = Type.tupleToArray(dom);

    return Type.tuple([
      nodeType,
      source,
      Renderer.#expandSlots(nodes, slots, supplier),
    ]);
  }

  // Based on expand_slots/3 (list case)
  static #expandSlotsInNodes(nodes, slots, supplier) {
    const expandedNodes = Type.list(
      Array.from(Type.listItems(nodes), (node) =>
        Renderer.#expandSlots(node, slots, supplier),
      ),
    );

    return Type.list(Type.flattenedListToArray(expandedNodes));
  }

  // Based on expand_spread_attribute/2
  static #expandSpreadAttribute(key, value, namePrefix) {
    const name = $.#composeAttributeName(key, namePrefix);

    if ($.#isNestedSpreadValue(value)) {
      return $.#expandSpreadAttributes(value, name);
    }

    return [
      [
        name,
        Type.list([Type.tuple([Type.atom("expression"), Type.tuple([value])])]),
      ],
    ];
  }

  // Based on expand_spread_attributes/2
  static #expandSpreadAttributes(value, namePrefix) {
    return $.#spreadEntries(value).flatMap(([key, entryValue]) =>
      $.#expandSpreadAttribute(key, entryValue, namePrefix),
    );
  }

  // Based on expand_spread_props/1
  // Props live in the Elixir namespace, so unlike attribute names they are verbatim and flat - a map
  // or keyword list entry value is simply a raw prop value, and doesn't compose a nested name.
  static #expandSpreadProps(value) {
    return $.#spreadEntries(value).map(([key, entryValue]) => {
      const name = $.#validateSpreadKey($.toBitstring(key));

      return Type.tuple([
        name,
        Type.list([
          Type.tuple([Type.atom("expression"), Type.tuple([entryValue])]),
        ]),
      ]);
    });
  }

  // Based on evaluate_prop_value/2
  static #evalutatePropValue(propDom) {
    const [name, valueDom] = Type.tupleToArray(propDom);
    let evaluatedValue;

    if (
      Type.listLength(valueDom) === 1 &&
      Interpreter.isStrictlyEqual(
        Type.tupleGet(Type.listHead(valueDom), 0),
        Type.atom("expression"),
      )
    ) {
      evaluatedValue = $.#expressionValue(
        Type.tupleGet(Type.listHead(valueDom), 1),
      );
    } else {
      evaluatedValue = Renderer.valueDomToBitstring(valueDom);
    }

    return Type.tuple([name, evaluatedValue]);
  }

  // Based on evaluate_template/2
  //
  // WARNING: must match evaluate_template/2 on the server: the same KeyErrors become the same
  // Hologram.MisuseError, every other error passes through untouched.
  //
  // A template reads `@name` as `vars.name`, so a var the template doesn't have fails as a
  // KeyError on the vars map, which names neither the var nor the template. The template gets the
  // map with a marker key put in, which is what tells that KeyError apart from one raised on any
  // other map - one the template holds or builds. The one way around it is a template handing the
  // bare `vars` on to a helper that reads a missing key from it. The marker costs a copy of the
  // map per render, the catch nothing until something raises.
  // The new error carries the KeyError's stacktrace, as the server's reraise does, since that's
  // where the template's own frame is - a raise from here would only see the renderer's.
  // Deps: [:maps.get/2, :maps.put/3]
  static #evaluateTemplate(moduleProxy, vars) {
    const markedVars = Erlang_Maps["put/3"](
      Type.atom("__hologram_vars__"),
      Type.boolean(true),
      vars,
    );

    const mark = ActionLock.mark();
    let dom;

    try {
      dom = Interpreter.withNoWaitPlace(
        () =>
          `the template of ${Interpreter.moduleExName(moduleProxy.__exModule__)}`,
        () =>
          Interpreter.callAnonymousFunction(
            Renderer.#notWaitingTemplate(
              moduleProxy["template/0"](),
              moduleProxy,
              mark,
            ),
            [markedVars],
          ),
      );

      Renderer.#notWaitingTemplate(dom, moduleProxy, mark);
    } catch (error) {
      if (!Renderer.#isUndefinedVarError(error)) {
        throw error;
      }

      const key = Erlang_Maps["get/2"](Type.atom("key"), error.struct);

      const misuseError = HologramBoxedError.underived(
        Type.errorStruct(
          "Hologram.MisuseError",
          Renderer.#undefinedVarMessage(key, moduleProxy.__exModule__, vars),
        ),
      );

      misuseError.stacktrace = error.stacktrace;
      misuseError.maxTraceDepth = error.maxTraceDepth;
      misuseError.rederive();

      throw misuseError;
    }

    // The names recorded with its props are this template's own, while what it renders as slot
    // content is rendered by another component, so they are looked up here.
    const unreadyMap = Type.mapGet(vars, Type.atom(UNREADY_KEY));

    return unreadyMap === undefined
      ? dom
      : Renderer.#markUnreadyProps(dom, unreadyMap);
  }

  // Decides whether a live event satisfies an attribute's modifier filters. Modifiers are a
  // tagged list; a {:key, values} modifier is matched by the keyboard matcher, and any other
  // kind does not gate dispatch.
  static #eventMatchesModifiers(modifiersDom, event) {
    const keyFilters =
      Type.mapGet(modifiersDom, Type.atom("key")) ?? Type.list();

    for (const keyFilter of Type.listItems(keyFilters)) {
      if (!KeyboardEvent.matchesKeyFilter(keyFilter, event)) {
        return false;
      }
    }

    return true;
  }

  // Based on explicit_key/1
  //
  // The template author's $key among a component's props: the expression part of its value, which
  // on a dynamic tag follows the key of the tag's place. Null when there is none.
  static #explicitKey(propsDom) {
    for (const propDom of Type.listItems(propsDom)) {
      if (
        Renderer.#isSpread(propDom) ||
        Bitstring.toText(Type.tupleGet(propDom, 0)) !== "$key"
      ) {
        continue;
      }

      for (const partDom of Type.listItems(Type.tupleGet(propDom, 1))) {
        if (Type.isRecordTuple(partDom, "expression", 2)) {
          return $.#expressionValue(Type.tupleGet(partDom, 1));
        }
      }
    }

    return null;
  }

  // Based on explicit_key_hint/1
  //
  // Why a value that can't be a key can't be one, for the $key error. Only a binary that isn't
  // valid UTF-8 gets here among strings, and only a map whose :id can't be a key among maps.
  //
  // WARNING: must match explicit_key_hint/1 on the server.
  static #explicitKeyHint(value) {
    if (Type.isBinary(value)) {
      return "strings must be valid UTF-8";
    }

    if (Type.isMap(value)) {
      return "the map has no :id that can be a key";
    }

    return Identifier.check(value).hint;
  }

  // Based on explicit_key_part/1
  //
  // The key part of a $key the template author wrote, which raises for a value that can't be a
  // key, since the author asked for that key. A map or struct gives the part a loop over it would
  // give it, so $key={comment} keys a comment the way the automatic key does.
  //
  // WARNING: must match explicit_key_part/1 on the server.
  static #explicitKeyPart(value) {
    if (Type.isMap(value)) {
      const part = $.#itemKeyPart(Type.tuple([value]));

      if (part === null) {
        $.#raiseInvalidExplicitKey(value);
      }

      return part;
    }

    const body = $.#keyBody(value);

    if (body === null) {
      $.#raiseInvalidExplicitKey(value);
    }

    return `#${body}`;
  }

  // Based on expression_value/1
  //
  // The value an expression evaluates to: the one value of {value}, or the whole tuple when the
  // braces hold none or several, so $key={:post, id} and $key={{:post, id}} give the same key.
  //
  // WARNING: must match expression_value/1 on the server.
  static #expressionValue(expression) {
    return Type.tupleSize(expression) === 1
      ? Type.tupleGet(expression, 0)
      : expression;
  }

  // Based on filter_allowed_props/2
  // Takes an array of prop tuples, as returned by #expandPropSpreads().
  //
  // A from_context prop is not a prop a template may set: it is resolved from a source of its own.
  static #filterAllowedProps(propDoms, moduleProxy) {
    const registeredPropNames = Renderer.#getPropDefinitions(moduleProxy)
      .filter((prop) => Renderer.#contextKey(Type.tupleGet(prop, 2)) === null)
      .map((prop) => $.toBitstring(Type.tupleGet(prop, 0)));

    const allowedPropNames = registeredPropNames.concat(Type.bitstring("cid"));

    return propDoms.filter((propDom) =>
      allowedPropNames.some((name) =>
        Interpreter.isStrictlyEqual(name, Type.tupleGet(propDom, 0)),
      ),
    );
  }

  // Turns the complete children list of an element, or of the document, into the form the diff works
  // on: the text decoded (see Bitstring.toJoinableText) and repeated keys numbered.
  static #finalizeChildren(children) {
    for (let i = 0; i < children.length; i++) {
      if (typeof children[i] === "string") {
        children[i] = Bitstring.decodeJoinedText(children[i]);
      }
    }

    return Vdom.finalizeChildren(children);
  }

  // The first "$"-prefixed attribute of the given name a tag carries, or null. Spread entries can't
  // carry such names, so they are passed over.
  static #findAttribute(attrsDom, name) {
    for (const attrDom of Type.listItems(attrsDom)) {
      if ($.#eventAttributeName(attrDom) === name) {
        return attrDom;
      }
    }

    return null;
  }

  // The spare element #normalizeFormInputValue writes to for elements of this kind, made the first
  // time one is needed. Keyed by the element's type property rather than its type attribute, so
  // "COLOR" and "color" share a spare, and an unknown type shares the text input's, as the
  // browser treats it.
  static #formInputValueSpare(element) {
    const key =
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      element.localName === "input" ? element.type : element.localName;

    let spare = $.#formInputValueSpares.get(key);

    if (spare === undefined) {
      spare = element.ownerDocument.createElement(element.localName);

      if (element.localName === "input") {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        spare.type = key;
      }

      $.#formInputValueSpares.set(key, spare);
    }

    return spare;
  }

  // Which props carry a required: or values: option is a property of the module, not of the render,
  // so it is derived once and cached on the module proxy the way __props__ already is. Most
  // components constrain nothing, which leaves the per-render cost at a single length check.
  // Deps: [:lists.keyfind/3]
  static #getConstrainedProps(moduleProxy) {
    if (!("__constrainedProps__" in moduleProxy)) {
      moduleProxy.__constrainedProps__ = Renderer.#getPropDefinitions(
        moduleProxy,
      )
        .map((prop) => {
          const opts = Type.tupleGet(prop, 2);

          const requiredEntry = Erlang_Lists["keyfind/3"](
            Type.atom("required"),
            Type.integer(1),
            opts,
          );

          const valuesEntry = Erlang_Lists["keyfind/3"](
            Type.atom("values"),
            Type.integer(1),
            opts,
          );

          const required =
            !Type.isFalse(requiredEntry) &&
            Type.isTrue(Type.tupleGet(requiredEntry, 1));

          const values = Type.isFalse(valuesEntry)
            ? null
            : Type.tupleGet(valuesEntry, 1);

          return required || values !== null
            ? {name: Type.tupleGet(prop, 0), required: required, values: values}
            : null;
        })
        .filter((entry) => entry !== null);
    }

    return moduleProxy.__constrainedProps__;
  }

  // The names of the module's declared state entries, as encoded map keys, cached on the module
  // proxy like the defaults.
  static #getDeclaredStateNames(moduleProxy) {
    if (!("__declaredStateNames__" in moduleProxy)) {
      moduleProxy.__declaredStateNames__ = new Set(
        Array.from(Type.listItems(moduleProxy["__state__/0"]()), (definition) =>
          Type.encodeMapKey(Type.tupleGet(definition, 0)),
        ),
      );
    }

    return moduleProxy.__declaredStateNames__;
  }

  // The module's derived field entries, read once and cached on the module proxy the way __props__
  // is. A module compiled without derived fields - or defined by hand in a test - has none.
  // Deps: [:maps.get/2]
  static #getDerivedEntries(moduleProxy) {
    if (!("__derivedEntries__" in moduleProxy)) {
      moduleProxy.__derivedEntries__ =
        "__derived__/0" in moduleProxy
          ? Array.from(
              Type.listItems(Renderer.#notWaitingDerived(moduleProxy)),
              (entry) => ({
                args: Type.listToArray(
                  Erlang_Maps["get/2"](Type.atom("args"), entry),
                ),
                function: Erlang_Maps["get/2"](Type.atom("function"), entry),
                name: Erlang_Maps["get/2"](Type.atom("name"), entry),
                readsState: Type.isTrue(
                  Erlang_Maps["get/2"](Type.atom("reads_state"), entry),
                ),
                type: Erlang_Maps["get/2"](Type.atom("type"), entry),
              }),
            )
          : [];
    }

    return moduleProxy.__derivedEntries__;
  }

  static #getPropDefinitions(moduleProxy) {
    if (!("__props__" in moduleProxy)) {
      moduleProxy.__props__ = Type.listToArray(moduleProxy["__props__/0"]());
    }

    return moduleProxy.__props__;
  }

  // Based on state_defaults/1
  //
  // The declared defaults are a property of the module, so the map is built once and cached on the
  // module proxy. Every component initialized from it shares the map, which is safe since nothing
  // changes a state map in place: every write builds a new one.
  // Deps: [:lists.keyfind/3]
  static #getStateDefaults(moduleProxy) {
    if (!("__stateDefaults__" in moduleProxy)) {
      const entries = Array.from(
        Type.listItems(moduleProxy["__state__/0"]()),
        (definition) => {
          const defaultEntry = Erlang_Lists["keyfind/3"](
            Type.atom("default"),
            Type.integer(1),
            Type.tupleGet(definition, 2),
          );

          return Type.isFalse(defaultEntry)
            ? null
            : [Type.tupleGet(definition, 0), Type.tupleGet(defaultEntry, 1)];
        },
      ).filter((entry) => entry !== null);

      moduleProxy.__stateDefaults__ = Type.map(entries);
    }

    return moduleProxy.__stateDefaults__;
  }

  // autofocus is a boolean attribute, so its presence is what counts: a bare attribute renders as
  // true, while autofocus={true} and autofocus="autofocus" render as text, and a falsy expression
  // leaves the attribute out entirely.
  static #hasAutofocus(vnode) {
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    return vnode.data.attrs?.autofocus !== undefined;
  }

  // Based on has_cid_prop?/1
  static #hasCidProp(props) {
    return Type.mapHas(props, Type.atom("cid"));
  }

  // Based on holds_value_in_comment?/1
  //
  // Whether a value not written yet stands after a "<!--" of the literal text that no "-->" closes before
  // it. Neighbouring literal texts are merged and the first such value settles it, so only the text right
  // before a value has to be checked.
  //
  // WARNING: must match holds_value_in_comment?/1 on the server.
  static #holdsValueInComment(childrenVdom) {
    return childrenVdom.some(
      (child, index) =>
        typeof child === "string" &&
        childrenVdom[index + 1]?.interpolatedValue !== undefined &&
        $.#endsInComment(child),
    );
  }

  // Based on inject_default_prop_values/2
  // Deps: [:lists.keyfind/3, :lists.keymember/3, :maps.is_key/2]
  static #injectDefaultPropValues(props, moduleProxy) {
    const defaults = [];
    const defaultedNames = new Set();

    for (const prop of Renderer.#getPropDefinitions(moduleProxy)) {
      const name = Type.tupleGet(prop, 0);
      const opts = Type.tupleGet(prop, 2);

      if (
        Type.isFalse(Erlang_Maps["is_key/2"](name, props)) &&
        Type.isTrue(
          Erlang_Lists["keymember/3"](
            Type.atom("default"),
            Type.integer(1),
            opts,
          ),
        )
      ) {
        const encodedName = Type.encodeMapKey(name);

        // The first default under a name wins, as on the server.
        if (!defaultedNames.has(encodedName)) {
          defaultedNames.add(encodedName);

          defaults.push([
            name,
            Type.tupleGet(
              Erlang_Lists["keyfind/3"](
                Type.atom("default"),
                Type.integer(1),
                opts,
              ),
              1,
            ),
          ]);
        }
      }
    }

    return defaults.length === 0
      ? props
      : Type.mapMerge(props, Type.map(defaults));
  }

  // Based on inject_props_from_context/3
  // Deps: [:maps.from_list/1, :maps.get/2, :maps.is_key/2, :maps.merge/2]
  static #injectPropsFromContext(propsFromTemplate, moduleProxy, context) {
    const propsFromContextTuples = Renderer.#getPropDefinitions(moduleProxy)
      .filter((prop) => {
        const contextKey = Renderer.#contextKey(Type.tupleGet(prop, 2));
        return (
          contextKey !== null &&
          Type.isTrue(Erlang_Maps["is_key/2"](contextKey, context))
        );
      })
      .map((prop) => {
        const contextKey = Renderer.#contextKey(Type.tupleGet(prop, 2));

        return Type.tuple([
          Type.tupleGet(prop, 0),
          Erlang_Maps["get/2"](contextKey, context),
        ]);
      });

    const propsFromContext = Erlang_Maps["from_list/1"](
      Type.list(propsFromContextTuples),
    );

    return Erlang_Maps["merge/2"](propsFromTemplate, propsFromContext);
  }

  // Based on invalid_dynamic_tag_value_message/1
  static #invalidDynamicTagValueMessage(value) {
    return `dynamic tag expression must evaluate to a component module or an HTML tag name string, got: ${Interpreter.inspect(value)}`;
  }

  // Based on Hologram.Commons.KernelUtils.inspect/1
  // Inspects a value for a $data_transfer message with its maps sorted, so the message reads the
  // same on the client and the server, whatever order a map's keys come in.
  static #inspectDataTransferValue(value) {
    return Interpreter.inspect(
      value,
      Type.keywordList([
        [
          Type.atom("custom_options"),
          Type.keywordList([[Type.atom("sort_maps"), Type.boolean(true)]]),
        ],
      ]),
    );
  }

  static #isControlledValueInputType(inputType) {
    // Control value for all input types except radio and checkbox
    // Radios and checkboxes use value attribute for submit value, not display value
    // Also control value for textarea and select elements
    return inputType !== "checkbox" && inputType !== "radio";
  }

  // Based on Hologram.Component.Derived's holds_query?/1
  //
  // Whether the value holds a query, anywhere inside it. Besides the struct a query the server built
  // arrives as, a query is the plain object the ported query stages build, which has no boxed type.
  static #holdsQuery(value) {
    // An explicit stack, as a value can be nested deeper than the JS stack allows. The nested terms
    // go on it last first, so they're searched first to last, as the recursion did: a query comes
    // up before a term after it that holds the same term in many places, which takes long to search.
    const stack = [value];

    while (stack.length > 0) {
      const term = stack.pop();

      if ($.#isQueryObject(term) || Type.isStruct(term, "Hologram.Query")) {
        return true;
      }

      if (Type.isTuple(term)) {
        $.#pushReversed(stack, Type.tupleToArray(term));
      } else if (Type.isNativeRecord(term)) {
        $.#pushReversed(stack, Type.nativeRecordValues(term));
      } else if (Type.isList(term)) {
        $.#pushReversed(stack, Array.from(Type.listItems(term)));
      } else if (Type.isMap(term)) {
        $.#pushReversed(stack, Type.mapEntries(term).flat());
      }
    }

    return false;
  }

  static #pushReversed(stack, items) {
    for (let i = items.length - 1; i >= 0; --i) stack.push(items[i]);
  }

  // Based on Hologram.Component.Derived's query?/2
  //
  // A query term is the plain object the ported query stages build, or the struct a query the
  // server built arrives as, in state or context (the stages build it again). An entity type stands
  // for every row of it - for a field declared to hold its rows, since one holding a module as a
  // plain value, like one declared :atom, never is.
  static #isDerivedQuery(value, type) {
    if ($.#isQueryObject(value) || Type.isStruct(value, "Hologram.Query")) {
      return true;
    }

    const rowType =
      Type.isList(type) && Type.listLength(type) === 1
        ? Type.listHead(type)
        : type;

    return (
      Renderer.#isEntityTypeAlias(value) &&
      Type.isAlias(rowType) &&
      Interpreter.isStrictlyEqual(value, rowType)
    );
  }

  // Based on Hologram.Component.Derived's value_of_type?/2
  //
  // nil stands for no value in every type, a float takes an integer as Elixir's arithmetic does, and
  // a type with no test of its own takes anything.
  static #isDerivedValueOfType(value, type) {
    if (Type.isNil(value)) {
      return true;
    }

    if (
      Type.isList(type) &&
      Type.listLength(type) === 1 &&
      Type.isAtom(Type.listHead(type))
    ) {
      const elementType = Type.listHead(type);

      if (!Renderer.#isEntityTypeAlias(elementType)) {
        return true;
      }

      if (!Type.isList(value)) {
        return false;
      }

      const elementModule = Interpreter.moduleExName(elementType);

      for (const element of Type.listItems(value)) {
        if (!Type.isStruct(element, elementModule)) {
          return false;
        }
      }

      return true;
    }

    if (!Type.isAtom(type)) {
      return true;
    }

    switch (Type.atomToString(type)) {
      case "atom":
        return Type.isAtom(value);

      case "boolean":
        return Type.isBoolean(value);

      case "float":
        return Type.isNumber(value);

      case "integer":
        return Type.isInteger(value);

      case "list":
        return Type.isList(value);

      case "map":
        return Type.isMap(value);

      case "string":
        return Type.isBinary(value);

      default:
        return Renderer.#isEntityTypeAlias(type)
          ? Type.isStruct(value, Interpreter.moduleExName(type))
          : true;
    }
  }

  // Whether the attribute is a $drop binding that isn't disabled ($drop={nil}).
  static #isEnabledDropBinding(attrDom) {
    return (
      $.#eventAttributeName(attrDom) === "$drop" &&
      !Dispatch.isDisabled(Type.tupleGet(attrDom, 1))
    );
  }

  // Whether the given atom names an entity type this build carries - the client's answer to the
  // server's Reflection.entity?/1 (see Model.isEntityType).
  static #isEntityTypeAlias(term) {
    return (
      Type.isAlias(term) &&
      Renderer.#isEntityTypeName(Interpreter.moduleExName(term))
    );
  }

  static #isEntityTypeName(name) {
    return Boolean(globalThis.Hologram.sync?.model?.[name]);
  }

  // Based on json_script?/2
  //
  // Whether a script element with the given rendered types, true standing for one with no value, holds
  // JSON rather than code: it has a type, and every type on it is a JSON one. Every type, since an
  // element can carry two, of which the browser takes the first.
  //
  // WARNING: must match json_script?/2 on the server.
  static #isJsonScript(types) {
    return types.length > 0 && types.every($.#isJsonScriptType);
  }

  // Based on json_script_type?/1
  //
  // What follows the first ";" is the type's parameters. Only ASCII whitespace around the type is
  // dropped, as the browser drops it.
  static #isJsonScriptType(type) {
    if (type === true) {
      return false;
    }

    const essence = type
      .split(";", 1)[0]
      .replace(/^[\t\n\f\r ]+|[\t\n\f\r ]+$/g, "")
      .toLowerCase();

    return JSON_SCRIPT_TYPES.includes(essence) || essence.endsWith("+json");
  }

  static #isModuleRegisteredForCid(cid, moduleProxy) {
    const registeredModule = ComponentRegistry.getComponentModule(cid);

    return (
      registeredModule !== null &&
      Interpreter.isStrictlyEqual(registeredModule, moduleProxy.__exModule__)
    );
  }

  // Based on nested_spread_value?/1
  // Maps and keyword lists compose nested attribute names, everything else is a leaf value. Structs
  // are excluded, since they are ordinary values which stringify through String.Chars, e.g. Date.
  static #isNestedSpreadValue(value) {
    return (
      (Type.isMap(value) && !Type.isStruct(value)) || Type.isKeywordList(value)
    );
  }

  // Whether the value is the plain object the ported query stages build.
  static #isQueryObject(value) {
    return value !== null && typeof value === "object" && "entity" in value;
  }

  // Whether the value is what Phoenix.HTML.raw/1 returns.
  static #isPhoenixSafeTuple(value) {
    return (
      Type.isTuple(value) &&
      Type.tupleSize(value) === 2 &&
      Interpreter.isStrictlyEqual(Type.tupleGet(value, 0), Type.atom("safe"))
    );
  }

  // Whether the given prop was told not ready (see #markPropUnready). One that wasn't can still hold
  // the names Hologram.Template.PropReads records, as a list or the :all atom.
  static #isPropUnready(propDom) {
    return (
      Type.tupleSize(propDom) === 3 &&
      Interpreter.isStrictlyEqual(
        Type.tupleGet(propDom, 2),
        Type.atom("unready"),
      )
    );
  }

  // Based on sequence_start?/2
  //
  // Whether the given text is the start of a guarded sequence of the given element, but not the whole of
  // it. The HTML parser matches them without regard to ASCII case, and lowercasing a non-ASCII letter
  // never makes a text match one.
  //
  // WARNING: must match sequence_start?/2 on the server.
  static #isSequenceStart(text, tagName) {
    const lowercaseText = text.toLowerCase();

    return GUARDED_SEQUENCES[tagName].some(
      (sequence) =>
        sequence !== lowercaseText && sequence.startsWith(lowercaseText),
    );
  }

  // A prop's spread may hold what Hologram.Template.PropReads records after its value.
  static #isSpread(attrDom) {
    return (
      Type.isRecordTuple(attrDom, "spread", 2) ||
      Type.isRecordTuple(attrDom, "spread", 3)
    );
  }

  static #isTrustedHtml(value) {
    return Type.isStruct(value, "Hologram.Template.TrustedHTML");
  }

  // Tells apart the KeyError a template raises for a var it doesn't have, see #evaluateTemplate.
  // A struct is null when its derivation was skipped or faulted.
  // Deps: [:maps.get/2]
  static #isUndefinedVarError(error) {
    if (
      !(error instanceof HologramBoxedError) ||
      Type.atomToString(error.kind) !== "error" ||
      error.struct === null
    ) {
      return false;
    }

    const struct = error.struct;

    if (
      !Interpreter.isStrictlyEqual(
        Erlang_Maps["get/2"](Type.atom("__struct__"), struct),
        Type.alias("KeyError"),
      )
    ) {
      return false;
    }

    const term = Erlang_Maps["get/2"](Type.atom("term"), struct);

    return (
      Type.isAtom(Erlang_Maps["get/2"](Type.atom("key"), struct)) &&
      Type.isMap(term) &&
      Type.isTrue(Type.mapGet(term, Type.atom("__hologram_vars__")))
    );
  }

  // Based on item_key_part/1
  //
  // The key part of a loop item: its :id, behind the struct's module for a struct, so that items
  // of two struct types sharing an id stay apart. An item whose :id can't be a key gets none and
  // falls back to its position, since nobody asked for that key. The source is the one-tuple
  // holding the item, or nil for a loop the compiler gives no item.
  //
  // WARNING: must match item_key_part/1 on the server.
  static #itemKeyPart(source) {
    if (!Type.isTuple(source) || Type.tupleSize(source) !== 1) {
      return null;
    }

    const item = Type.tupleGet(source, 0);

    if (!Type.isMap(item)) {
      return null;
    }

    const id = Type.mapGet(item, Type.atom("id"));

    if (id === undefined) {
      return null;
    }

    const body = $.#keyBody(id);

    return body === null ? null : `${$.#structKeyPart(item)}#${body}`;
  }

  // Based on json_position_after/2
  //
  // Where the given literal text leaves a JSON script, going by where the text before it left it:
  // "outside" a string, inside a "string", or inside one right after a backslash that escapes
  // whatever comes next ("string_escape").
  //
  // WARNING: must match json_position_after/2 on the server.
  static #jsonPositionAfter(text, positionBefore) {
    let position = positionBefore;

    for (let i = 0; i < text.length; i++) {
      if (position === "string_escape") {
        position = "string";
      } else if (text[i] === '"') {
        position = position === "string" ? "outside" : "string";
      } else if (text[i] === "\\" && position === "string") {
        position = "string_escape";
      }
    }

    return position;
  }

  // Based on key_body/1
  //
  // A key value as text, tagged by its type so that 1, "1" and :"1" stay apart, or null for a
  // value that can't be a key. Only an integer, a valid UTF-8 string or an identifier can be one,
  // so nil, true and false can't. An identifier tuple is "t" followed by its elements, each tagged
  // by its type and separated by ",".
  //
  // WARNING: must match key_body/1 on the server.
  static #keyBody(value) {
    if (Type.isInteger(value)) {
      return `i${Type.integerToBigInt(value).toString()}`;
    }

    if (Type.isTuple(value)) {
      return Identifier.check(value) === null
        ? `t${Type.tupleToArray(value)
            .map((element) => $.#keyBody(element))
            .join(",")}`
        : null;
    }

    if (Type.isBinary(value) && Bitstring.isText(value)) {
      return `s${$.#escapeKeyText(Bitstring.toText(value))}`;
    }

    if (Type.isAtom(value)) {
      const text = Type.atomToString(value);

      if (text !== "nil" && text !== "true" && text !== "false") {
        return `a${$.#escapeKeyText(text)}`;
      }
    }

    return null;
  }

  // Based on key_scope_parts/1
  //
  // The key parts a node in the given scope carries after its slot key: its item's own part, then
  // those of the enclosing items it also belongs to the top level of.
  //
  // WARNING: must match key_scope_parts/1 on the server.
  static #keyScopeParts(keyScope) {
    if (!keyScope) {
      return "";
    }

    return (keyScope.level ?? "") + keyScope.outer;
  }

  // A type value is read in any case, as the browser reads it. A value that isn't text is left as it
  // is.
  static #lowercaseTypeValue(type) {
    return typeof type === "string" ? $.#asciiDowncase(type) : type;
  }

  static #mapEventName(eventName, tagName, attrsVdom) {
    if (eventName === "change") {
      if (tagName === "input") {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        const inputType = $.#lowercaseTypeValue(attrsVdom?.type || "text");

        if (inputType !== "checkbox" && inputType !== "radio") {
          return "input";
        }
      } else if (tagName === "textarea") {
        return "input";
      }

      // Select elements keep the original change event (no mapping needed)
    }

    return eventName;
  }

  // The given prop, or a prop's spread, told not ready. What is told takes the place of the names
  // recorded with it.
  static #markPropUnready(propDom) {
    return Type.tuple([
      Type.tupleGet(propDom, 0),
      Type.tupleGet(propDom, 1),
      Type.atom("unready"),
    ]);
  }

  // The given DOM of an evaluated template with each prop told not ready whose recorded names (see
  // Hologram.Template.PropReads) hold one in the unready map of the template's vars, which isn't
  // empty.
  static #markUnreadyProps(dom, unreadyMap) {
    if (Type.isList(dom)) {
      return Type.list(
        Array.from(Type.listItems(dom), (node) =>
          Renderer.#markUnreadyProps(node, unreadyMap),
        ),
      );
    }

    if (!Type.isTuple(dom)) {
      return dom;
    }

    switch (Type.atomToString(Type.tupleGet(dom, 0))) {
      case "component":
      case "dynamic_tag": {
        const [nodeType, tag, propsDom, childrenDom] = Type.tupleToArray(dom);

        return Type.tuple([
          nodeType,
          tag,
          Type.list(
            Array.from(Type.listItems(propsDom), (propDom) =>
              Renderer.#readsUnready(propDom, unreadyMap)
                ? Renderer.#markPropUnready(propDom)
                : propDom,
            ),
          ),
          Renderer.#markUnreadyProps(childrenDom, unreadyMap),
        ]);
      }

      case "element":
      case "loop_item":
      case "public_comment": {
        const elements = Type.tupleToArray(dom);

        return Type.tuple([
          ...elements.slice(0, -1),
          Renderer.#markUnreadyProps(elements.at(-1), unreadyMap),
        ]);
      }

      default:
        return dom;
    }
  }

  // A stateful component's identity is {module, cid}. When the module rendered under a cid changes
  // between renders, the registered entry describes a different component, so it is discarded and
  // the new module initializes fresh - state, emitted context, and action/command targeting all
  // follow the new module.
  //
  // The given unready set holds the props that aren't ready, and the derived fields computed here
  // that aren't ready are added to it.
  // Deps: [:maps.get/2, :maps.merge/2, :maps.put/3]
  static #maybeInitComponent(cid, moduleProxy, props, unready) {
    let componentState = Renderer.#isModuleRegisteredForCid(cid, moduleProxy)
      ? ComponentRegistry.getComponentState(cid)
      : null;

    let componentEmittedContext;
    let derived = null;

    if (componentState === null) {
      // The declared defaults are in place before init/2 runs, so init/2 sees them and can override
      // them.
      //
      // The derived fields reading only props are computed before init/2, so it reads them. The
      // ones reading state hold a placeholder while it runs and are computed once it has returned,
      // from the state it returned.
      //
      // WARNING: must match the struct init_component/3 starts from on the server.
      const entries = Renderer.#getDerivedEntries(moduleProxy);
      const beforeInit = entries.filter((entry) => !entry.readsState);
      const afterInit = entries.filter((entry) => entry.readsState);
      const stateDefaults = Renderer.#getStateDefaults(moduleProxy);

      // A new component starts with no last answers, also under a cid another one had.
      const module = Interpreter.moduleExName(moduleProxy.__exModule__);

      for (const entry of entries) {
        Hologram.dataLayer?.forgetAnswer(cid, module, entry.name);
      }

      const computedBeforeInit = Renderer.#computeDerived(
        moduleProxy,
        beforeInit,
        props,
        stateDefaults,
        Type.map(),
        false,
        cid,
        unready,
      );

      const initialComponentStruct = Type.componentStruct({
        derived: Erlang_Maps["merge/2"](
          computedBeforeInit,
          Renderer.#notComputed(afterInit),
        ),
        meta: Type.componentMetadataStruct({
          unready: Renderer.#unreadyMap(unready),
        }),
        props,
        state: stateDefaults,
      });

      const mark = ActionLock.mark();

      let componentStruct = Interpreter.withNoWaitPlace(
        () => `${Interpreter.moduleExName(moduleProxy.__exModule__)}.init/2`,
        () => moduleProxy["init/2"](props, initialComponentStruct),
      );

      // An init/2 that calls a function that awaits a task returns a promise.
      if (componentStruct instanceof Promise) {
        Interpreter.raiseCantWaitError(
          componentStruct,
          `${Interpreter.moduleExName(moduleProxy.__exModule__)}.init/2`,
          "init/2 can't wait for it",
          mark,
        );
      }

      const initState = Erlang_Maps["get/2"](
        Type.atom("state"),
        componentStruct,
      );

      Renderer.validateDeclaredState(initState, moduleProxy, "init/2");

      // Only a field reading state is a placeholder while init runs, so a component declaring none
      // has nothing to look for - and its state, which can hold every row it loaded, isn't walked.
      if (afterInit.length > 0) {
        Renderer.#validateStateComputed(initState, moduleProxy, "init/2");
      }

      derived = Renderer.#computeDerived(
        moduleProxy,
        afterInit,
        props,
        initState,
        computedBeforeInit,
        false,
        cid,
        unready,
      );

      componentStruct = Erlang_Maps["put/3"](
        Type.atom("derived"),
        derived,
        componentStruct,
      );

      // Put anew as the derived fields are, so that the struct init/2 got keeps the names that agree
      // with the derived fields it holds.
      componentStruct = Erlang_Maps["put/3"](
        Type.atom("__meta__"),
        Type.componentMetadataStruct({unready: Renderer.#unreadyMap(unready)}),
        componentStruct,
      );

      ComponentRegistry.putEntry(
        cid,
        Type.map([
          [Type.atom("module"), moduleProxy.__exModule__],
          [Type.atom("struct"), componentStruct],
        ]),
      );

      componentState = Erlang_Maps["get/2"](
        Type.atom("state"),
        componentStruct,
      );

      componentEmittedContext = Erlang_Maps["get/2"](
        Type.atom("emitted_context"),
        componentStruct,
      );

      // The render on the stack holds the queue, so what init/2 put takes effect once this render
      // is done, with the page it rendered into. The served state's render shows nothing, so
      // nothing is queued from it (see isServedStateRender).
      if (!$.isServedStateRender) {
        ActionScheduler.queueInitResult(cid, componentStruct);
      }
    } else {
      componentEmittedContext =
        ComponentRegistry.getComponentEmittedContext(cid);
    }

    return [componentState, componentEmittedContext, derived];
  }

  // WARNING: must match merge_neighbouring_text_nodes/1 on the server: adjacent text nodes join
  // into one, other nodes pass through. The server joins their bytes, so a character split between
  // two nodes becomes whole. Here the texts come from Bitstring.toJoinableText(), which keeps such
  // bytes until the joined text is decoded.
  static #mergeNeighbouringTextNodes(nodes) {
    return nodes.reduce((acc, node) => {
      // Drop nil render results (e.g. <window>/<document> tags render to nil), otherwise
      // Snabbdom renders the boxed nil term as a stray "undefined" text node.
      if (Type.isNil(node)) {
        return acc;
      }

      if (
        typeof node === "string" &&
        acc.length > 0 &&
        typeof acc[acc.length - 1] === "string"
      ) {
        acc[acc.length - 1] = acc[acc.length - 1] + node;
      } else {
        acc.push(node);
      }

      return acc;
    }, []);
  }

  // Returns an event attribute's modifiers map, or null for one written without modifiers, whose
  // tuple has no third element.
  static #modifiersDom(attrDom) {
    return Type.tupleSize(attrDom) === 3 ? Type.tupleGet(attrDom, 2) : null;
  }

  // The moves settleFocus() decides on, made while FocusEvent.isRuntimeFocusChange is set.
  static #moveFocus(focusCandidates, blurCandidates, isPageArrival) {
    for (const element of blurCandidates) {
      if (document.activeElement === element) {
        Dom.wrap(element).blur();
      }
    }

    // Whether an element can take focus depends on more than its tag - disabled, hidden by CSS,
    // inert, a tabindex - so each candidate is asked the only reliable way: by trying. A try that
    // moves focus anywhere counts, not only onto the candidate: a candidate's own focus handler
    // may pass focus on to a field inside it, and a candidate in a shadow root shows up as its
    // host.
    const candidates = focusCandidates
      .filter((element) => Dom.wrap(element).isConnected)
      .sort((a, b) => {
        if (a === b) {
          return 0;
        }

        return Dom.wrap(a).compareDocumentPosition(b) &
          Node.DOCUMENT_POSITION_FOLLOWING
          ? -1
          : 1;
      });

    for (const element of candidates) {
      const previousActiveElement = document.activeElement;

      Dom.wrap(element).focus();

      if (
        document.activeElement === element ||
        document.activeElement !== previousActiveElement
      ) {
        return;
      }
    }

    if (isPageArrival) {
      Dom.wrap(document.activeElement)?.blur();
    }
  }

  // Based on namespace_label/1
  //
  // WARNING: must match namespace_label/1 on the server.
  static #namespaceLabel(namespace) {
    return {html: "HTML", math: "MathML", svg: "SVG"}[namespace];
  }

  // Based on nesting_children_ancestors/3
  //
  // Checks the element against the elements it sits in, and returns the ones its children sit in. A
  // <hologram-fill> marker is printed by the server as the HTML filed under its name, never as an
  // element with its children, so neither it nor anything in it is checked.
  //
  // WARNING: must match nesting_children_ancestors/3 on the server.
  static #nestingChildrenAncestors(
    tagName,
    attrs,
    parentModule,
    ancestors,
    spelling,
  ) {
    if (ancestors === null || tagName === "hologram-fill") {
      return null;
    }

    const isParentKnown = ancestors.length !== 0;
    const context = isParentKnown ? ancestors[0].context : "html";
    const checkedSpelling = isParentKnown && ancestors[0].checkedSpelling;
    const namespace = Nesting.elementNamespace(tagName, context);

    $.#validateNameSpellings(
      tagName,
      attrs,
      namespace,
      spelling,
      checkedSpelling,
      parentModule,
    );

    $.#validateElementNesting(tagName, attrs, parentModule, ancestors);

    const entry = {
      tag: tagName,
      checkedSpelling: $.#childrenCheckedSpelling(
        tagName,
        spelling,
        checkedSpelling,
      ),
      namespace,
      context: Nesting.childrenContext(tagName, attrs, namespace),
      module: parentModule,
    };

    return [Nesting.putScopes(entry, ancestors), ...ancestors];
  }

  // Based on nesting_message/5
  //
  // WARNING: must match nesting_message/5 on the server.
  static #nestingMessage(nodeDescription, module, ancestors, error) {
    const writer = $.#nestingWriter(module);

    if (error.index === null) {
      return (
        `${nodeDescription} rendered by ${writer} can't be used, ` +
        `since the browser's HTML parser ${error.explanation}`
      );
    }

    const ancestor = ancestors[error.index];

    const inside = nodeDescription.startsWith("text")
      ? "directly inside"
      : "inside";

    return (
      `${nodeDescription} rendered by ${writer} can't be ${inside} the <${ancestor.tag}> ` +
      `rendered by ${$.#nestingWriter(ancestor.module)}, since the browser's HTML parser ${error.explanation}`
    );
  }

  // Based on nesting_writer/1
  static #nestingWriter(module) {
    return module === null || typeof module === "undefined"
      ? "a template"
      : Interpreter.moduleExName(module);
  }

  static #normalizeEventName(eventName) {
    return eventName.replace(/_/g, "");
  }

  // What the element would hold if the given value were written to it, worked out on a detached
  // spare element of the same kind, so nothing on the page is touched. The spare gets the
  // element's attributes that decide the stored form and loses any left from an earlier element.
  // The patch has already applied this render's attribute changes by the time the hooks run.
  // Copying every attribute would throw on names setAttribute() refuses but the HTML
  // parser keeps, like "@click", and on inline handlers under Trusted Types. Spares are made with
  // createElement() rather than cloneNode(), which would run a customized built-in's constructor
  // and value setter.
  //
  // A select is left as it is: what it holds depends on its options, which a spare doesn't have.
  // The select's own options are already in place when the hook runs.
  static #normalizeFormInputValue(element, value) {
    if (element.localName === "select") {
      return value;
    }

    const spare = $.#formInputValueSpare(element);

    for (const name of VALUE_SANITIZATION_ATTRS) {
      const attrValue = element.getAttribute(name);

      if (attrValue === null) {
        spare.removeAttribute(name);
      } else if (spare.getAttribute(name) !== attrValue) {
        spare.setAttribute(name, attrValue);
      }
    }

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    spare.value = value;

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    return spare.value;
  }

  // Based on normalize_prop_name/1
  // Deps: [:erlang.binary_to_atom/2]
  static #normalizePropName(propDom) {
    return Type.tuple([
      Erlang["binary_to_atom/2"](Type.tupleGet(propDom, 0), Type.atom("utf8")),
      Type.tupleGet(propDom, 1),
    ]);
  }

  // Based on Hologram.Component.Derived.not_computed/1
  //
  // What the given derived fields hold while init runs: a placeholder each, since they read state,
  // which init sets.
  static #notComputed(entries) {
    return Type.map(
      entries.map((entry) => [
        entry.name,
        Type.struct("Hologram.Component.NotComputed", [
          [Type.atom("field"), entry.name],
        ]),
      ]),
    );
  }

  // Returns the module's __derived__/0 result, unless it's a promise, which it is when a field's
  // function calls one that awaits a task, since it holds a capture of each field's function.
  static #notWaitingDerived(moduleProxy) {
    const mark = ActionLock.mark();
    const derived = moduleProxy["__derived__/0"]();

    if (derived instanceof Promise) {
      Interpreter.raiseCantWaitError(
        derived,
        `a derived field in ${Interpreter.moduleExName(moduleProxy.__exModule__)}`,
        "a derived field can't wait for it",
        mark,
      );
    }

    return derived;
  }

  // Returns the given template/0 result, or the DOM its template returned, unless it's a promise,
  // which both are for a template that calls a function that awaits a task. The mark is the
  // ActionLock.mark() taken before template/0 was called.
  static #notWaitingTemplate(value, moduleProxy, mark) {
    if (value instanceof Promise) {
      Interpreter.raiseCantWaitError(
        value,
        `the template of ${Interpreter.moduleExName(moduleProxy.__exModule__)}`,
        "a template can't wait for it",
        mark,
      );
    }

    return value;
  }

  // Returns true when the modifiers map carries a once modifier, which fires the binding a single
  // time then stops re-dispatching.
  // Deps: [:maps.is_key/2]
  static #onceFromModifiers(modifiersDom) {
    if (!modifiersDom) {
      return false;
    }

    return Type.isTrue(
      Erlang_Maps["is_key/2"](Type.atom("once"), modifiersDom),
    );
  }

  // Based on open_spelling/1
  //
  // The ancestors of nodes another template writes, whose names the build checked with no namespace
  // known, see #childrenCheckedSpelling.
  //
  // WARNING: must match open_spelling/1 on the server.
  static #openSpelling(ancestors) {
    if (ancestors === null || ancestors.length === 0) {
      return ancestors;
    }

    const [parent, ...rest] = ancestors;

    return parent.checkedSpelling
      ? [{...parent, checkedSpelling: false}, ...rest]
      : ancestors;
  }

  // Based on outer_key_parts/1
  static #outerKeyParts(keyScope) {
    return keyScope ? keyScope.outer : "";
  }

  // The single vnode a document is patched from, given the children a render produced.
  //
  // A render that names no <html> element describes a fragment rather than a document, so it is
  // wrapped in the elements a document must have. The wrappers carry no key: head and body are
  // each the only one of their kind, reached by name rather than through a children diff.
  static #pageVnodeFromChildren(children) {
    const htmlVnode = children.find((childVnode) => childVnode.sel === "html");

    if (typeof htmlVnode === "undefined") {
      return vnode("html", {attrs: {}, on: {}}, [
        vnode("body", {attrs: {}, on: {}}, children),
      ]);
    }

    return htmlVnode;
  }

  // Based on Hologram.Component.Derived's placeholders_in/2
  //
  // Adds to the given array the placeholders the given term holds, itself or anywhere inside a map,
  // a list, a tuple or a native record (an improper list's tail too), and returns it.
  static #placeholdersIn(term, acc = []) {
    // An explicit stack, as a term can be nested deeper than the JS stack allows. The nested terms
    // go on it last first, so they come off in their order.
    const stack = [term];

    while (stack.length > 0) {
      const nested = stack.pop();
      let items = null;

      if (Type.isStruct(nested, "Hologram.Component.NotComputed")) {
        acc.push(nested);
      } else if (Type.isMap(nested)) {
        items = Type.mapEntries(nested).flat();
      } else if (Type.isList(nested)) {
        items = Type.listToArray(nested);
      } else if (Type.isTuple(nested)) {
        items = Type.tupleToArray(nested);
      } else if (Type.isNativeRecord(nested)) {
        items = Type.nativeRecordValues(nested);
      }

      if (items !== null) {
        for (let i = items.length - 1; i >= 0; --i) stack.push(items[i]);
      }
    }

    return acc;
  }

  // One handler for every drop target that declares no drop effect, so a re-render hands the
  // registry the same function.
  static #preventDefault(event) {
    event.preventDefault();
  }

  // Returns true when the modifiers map carries a prevent_default modifier, which forces the
  // framework's preventDefault even on events that allow the default by design.
  // Deps: [:maps.is_key/2]
  static #preventDefaultFromModifiers(modifiersDom) {
    if (!modifiersDom) {
      return false;
    }

    return Type.isTrue(
      Erlang_Maps["is_key/2"](Type.atom("prevent_default"), modifiersDom),
    );
  }

  // Based on print_attribute/1
  //
  // A valueless attribute and an empty one both arrive as true and print bare, as the server prints
  // both.
  static #printNoscriptAttribute(name, value) {
    return typeof value === "string" && value !== ""
      ? `${name}="${$.#escapeCommentText(value)}"`
      : name;
  }

  // Based on print_attributes/1
  //
  // The attributes #renderElement moved out of attrs - a controlled value or checked and a script's
  // src - print after the others.
  static #printNoscriptAttributes(data) {
    const attributes = Object.entries(data.attrs).map(([name, value]) =>
      $.#printNoscriptAttribute(name, value),
    );

    if (data.hologramFormInputValue !== undefined) {
      attributes.push(
        $.#printNoscriptAttribute("value", data.hologramFormInputValue),
      );
    }

    if (data.hologramFormInputChecked === true) {
      attributes.push("checked");
    }

    if (typeof data.hologramScript?.src === "string") {
      attributes.push(
        $.#printNoscriptAttribute("src", data.hologramScript.src),
      );
    }

    return attributes.map((attribute) => ` ${attribute}`).join("");
  }

  // Based on print_node/3
  //
  // Prints a node of a noscript's rendered content as the HTML the server prints it to, which is
  // the text the browser holds inside the noscript after parsing the server's page with scripting
  // on. The noscript's direct children are strings and vnodes, and the deeper text is text vnodes.
  //
  // The text can still differ from what the page holds, which only makes the boot patch rewrite
  // the inert text:
  // - a controlled value or checked, a script's src and an autofocus from $focused print after the
  //   other attributes, where the server prints them in template order
  // - a controlled checked prints bare whatever its value
  // - the server stamps a CSP nonce on a script, link or style
  // - of two attributes with one name only the last is here
  // - a doctype renders to nothing, and a <hologram-fill> prints as an element, not as its fill
  // - the server escapes the code of a script or a style inside svg or math
  // - the parser turns a carriage return in text into a line feed
  // - a textarea inside svg or math whose content starts with a line break gets the extra line feed
  //   an HTML one gets, since a vnode carries no namespace
  //
  // WARNING: must match print_node/3 and print_attributes/1 on the server.
  static #printNoscriptNode(node) {
    if (typeof node === "string") {
      return $.#escapeCommentText(node);
    }

    if (node.sel === undefined) {
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      return $.#escapeCommentText(node.text);
    }

    // The comment's text was escaped where #renderPublicComment built it.
    if (node.sel === "!") {
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      return `<!--${node.text}-->`;
    }

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const {data, sel} = node;
    const attributesHtml = $.#printNoscriptAttributes(data);

    if (VOID_ELEMENTS.has(sel)) {
      return `<${sel}${attributesHtml} />`;
    }

    let childrenHtml;

    // A script's code was moved out of its children (see #renderElement), and a style's children
    // are its code already: both print raw, as the server prints a raw text element's text.
    if (sel === "script") {
      childrenHtml = data.hologramScript.code ?? "";
    } else if (sel === "style") {
      childrenHtml = (node.children ?? [])
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        .map((child) => child.text)
        .join("");
    } else {
      childrenHtml = $.#printNoscriptNodes(node.children ?? []);
    }

    // WARNING: must match leading_line_feed/3 on the server.
    const leadingLineFeed =
      LEADING_LINE_FEED_ELEMENTS.has(sel) && /^[\n\r]/.test(childrenHtml)
        ? "\n"
        : "";

    return `<${sel}${attributesHtml}>${leadingLineFeed}${childrenHtml}</${sel}>`;
  }

  // Based on print_node/3 (list case)
  static #printNoscriptNodes(nodes) {
    return nodes.map((node) => $.#printNoscriptNode(node)).join("");
  }

  // Based on put_key_scope_level/2
  //
  // A new scope rather than a changed one, since the scope a component was given is shared with
  // its siblings.
  static #putKeyScopeLevel(keyScope, level) {
    return {level, outer: keyScope ? keyScope.outer : "", loop: keyScope?.loop};
  }

  // Based on put_rendered_ref/2
  //
  // Checks the element's ref and claims it for the element in the render in progress, returning the
  // binding the element's vnode goes into, or null when the element has no ref.
  //
  // WARNING: must match put_rendered_ref/2 on the server.
  static #putRenderedRef(attrsDom, module) {
    const attrDom = $.#findAttribute(attrsDom, "$ref");

    if (attrDom === null) {
      return null;
    }

    const ref = $.#validateRef(
      $.#expressionValue(
        Type.tupleGet(Type.listHead(Type.tupleGet(attrDom, 1)), 1),
      ),
    );

    const key = Type.encodeMapKey(ref);
    const claimed = $.refBindings.get(key);

    if (claimed !== undefined) {
      Interpreter.raiseMisuseError(
        $.#duplicateRefMessage(ref, claimed.module, module),
      );
    }

    const binding = {ref, module, vnode: null};
    $.refBindings.set(key, binding);

    return binding;
  }

  // Based on put_user_context/1
  // Deps: [:maps.put/3]
  //
  // WARNING: must match put_user_context/1 (renderer.ex).
  static #putSessionUserContext(cid) {
    const emittedContext = ComponentRegistry.getComponentEmittedContext(cid);

    ComponentRegistry.putComponentEmittedContext(
      cid,
      Erlang_Maps["put/3"](
        Type.tuple([Type.alias("Hologram"), Type.atom("user")]),
        Hologram.dataLayer.sessionUser(),
        emittedContext,
      ),
    );
  }

  // Based on raise_invalid_explicit_key/1
  //
  // WARNING: must match raise_invalid_explicit_key/1 on the server.
  static #raiseInvalidExplicitKey(value) {
    Interpreter.raiseArgumentError(
      Identifier.message(
        "$key takes an integer, a string, an identifier, like :search or {:message, 42}, or a map or struct with an :id that can be a key",
        value,
        $.#explicitKeyHint(value),
      ),
    );
  }

  // Based on raise_invalid_spread_value/1
  static #raiseInvalidSpreadValue(value) {
    Interpreter.raiseArgumentError(
      `spread value must be a map or a keyword list, got: ${Interpreter.inspect(value)}`,
    );
  }

  static #raisePhoenixSafeTuple() {
    Interpreter.raiseArgumentError(
      "Phoenix.HTML safe tuples aren't supported in Hologram templates, use trust_html/1 instead",
    );
  }

  // Whether the names Hologram.Template.PropReads recorded with the given prop hold one in the given
  // unready map, which isn't empty. An event's modifiers, a map, are no record.
  static #readsUnready(propDom, unreadyMap) {
    if (Type.tupleSize(propDom) < 3) {
      return false;
    }

    const reads = Type.tupleGet(propDom, 2);

    if (!Type.isList(reads)) {
      return Interpreter.isStrictlyEqual(reads, Type.atom("all"));
    }

    for (const name of Type.listItems(reads)) {
      if (Type.mapHas(unreadyMap, name)) {
        return true;
      }
    }

    return false;
  }

  // Based on ref_example/1
  static #refExample(ref) {
    const text = Interpreter.inspect(ref);

    return Type.isTuple(ref)
      ? `${text.slice(0, -1)}, item.id}`
      : `{${text}, item.id}`;
  }

  // Raises for a value that stands for markup where a value becomes text: an attribute value or a
  // prop value made of several parts.
  //
  // WARNING: must match value_dom_to_text/1 on the server.
  static #refuseMarkupValue(value) {
    if ($.#isTrustedHtml(value)) {
      Interpreter.raiseArgumentError(
        "trusted HTML can't be interpolated in an attribute value or in a prop value made of several parts, only as an element's content",
      );
    }

    if ($.#isPhoenixSafeTuple(value)) {
      $.#raisePhoenixSafeTuple();
    }
  }

  // Based on ref_writers/2
  static #refWriters(firstModule, secondModule) {
    if (!firstModule || !secondModule) {
      return "";
    }

    const firstName = Interpreter.moduleExName(firstModule);
    const secondName = Interpreter.moduleExName(secondModule);

    return firstName === secondName
      ? `, both from "${firstName}"`
      : `, one from "${firstName}" and one from "${secondName}"`;
  }

  // Based on render_tree_attribute/1
  //
  // WARNING: must match render_tree_attribute/1: an empty value list is a boolean attribute, a
  // nil or false expression value removes the attribute, and everything else collapses to one
  // unescaped string.
  static #renderAttribute(
    name,
    valueDom,
    isControlledValueAttr,
    isControlledCheckedAttr,
  ) {
    // Handle empty attribute: []
    if (Type.isEmptyList(valueDom)) {
      return [name, true];
    }

    // Handle single expressions: [expression: {value}]
    const partValue =
      Type.listLength(valueDom) === 1
        ? Type.tupleGet(Type.listHead(valueDom), 1)
        : null;

    if (
      partValue !== null &&
      Type.isTuple(partValue) &&
      Type.tupleSize(partValue) === 1
    ) {
      const expressionValue = Type.tupleGet(partValue, 0);

      // Refused before a checked attribute reads only the value's truthiness, as the server, which
      // stringifies every attribute value, refuses it.
      $.#refuseMarkupValue(expressionValue);

      // Checkbox & radio checked attribute: preserve boolean semantics
      if (isControlledCheckedAttr) {
        return [name, Type.isTruthy(expressionValue)];
      }

      // Other attributes: nil/false removes the attribute
      if (Type.isFalsy(expressionValue)) {
        return [name, null];
      }
    }

    // Convert to text for remaining cases
    const valueText = Renderer.#valueDomToText(valueDom);

    // Input value attribute: preserve strings (including empty strings)
    if (isControlledValueAttr) {
      return [name, valueText];
    }

    // Checkbox & radio checked attribute: everything else is truthy (HTML-like behavior)
    if (isControlledCheckedAttr) {
      return [name, true];
    }

    // Other attributes: empty string becomes boolean true
    return [name, valueText === "" ? true : valueText];
  }

  // Based on render_tree_attributes/1
  // "props" are Snabbdom props, not Hologram component props
  //
  // isJsonScript is settled here, since an element can carry two types and attrs holds only the last
  // of two same-named attributes, while the server prints both.
  static #renderAttributesAndProps(attrsDom, tagName, isNestingChecked) {
    const attrs = {};
    const props = {};
    const scriptTypes = [];

    // Every attribute the element renders with, in order and duplicates included, as [name, value]
    // pairs for the nesting check, which reads them as the server's render_tree_attributes/2 gives
    // them. Left empty when the element isn't checked.
    const nestingAttrs = [];

    if (Type.isEmptyList(attrsDom)) {
      return {attrs, isJsonScript: false, nestingAttrs, props};
    }

    // Expand spreads into unboxed [name, valueDom] pairs, then filter out event attributes
    // (starting with $).
    const isNoncedElement = Vdom.isNoncedElement(tagName);

    const regularAttrs = $.#expandAttributeSpreads(attrsDom).filter(
      ([name]) => !name.startsWith("$"),
    );

    // Check if this is a form element with special handling of checked and value attributes
    const isFormInput =
      tagName === "input" || tagName === "textarea" || tagName === "select";

    let inputType;
    if (isFormInput) {
      inputType = $.#determineInputType(tagName, regularAttrs);
    }

    for (const [name, valueDom] of regularAttrs) {
      // Text-based inputs should have controlled value behavior
      // Radio and checkbox inputs use their value attribute as a regular HTML attribute
      let isControlledCheckedAttr, isControlledValueAttr;

      if (isFormInput) {
        if (name === "value" && $.#isControlledValueInputType(inputType)) {
          isControlledValueAttr = true;
        } else if (name === "checked" && tagName === "input") {
          isControlledCheckedAttr = true;
        }
      }

      const [, valueText] = Renderer.#renderAttribute(
        name,
        valueDom,
        isControlledValueAttr,
        isControlledCheckedAttr,
      );

      if (valueText !== null) {
        // A checked attribute whose value is falsy is left out, as the server leaves it out.
        if (
          isNestingChecked &&
          !(isControlledCheckedAttr && valueText === false)
        ) {
          nestingAttrs.push([
            name,
            typeof valueText === "string" ? valueText : "",
          ]);
        }

        // A nonce the template wrote on a link, script or style element is dropped, as the server's
        // print_dom/2 drops it: only the document's nonce is in the policy, and the diff sets that
        // one on the element itself. Set as an attribute it would replace the document's nonce. It
        // stays in the nesting attributes, whose names are checked for spelling as on the server.
        if (isNoncedElement && name === "nonce") {
          continue;
        }

        if (tagName === "script" && name === "type") {
          scriptTypes.push(valueText);
        }

        // For form element values: only set the property, never the attribute to maintain proper form behavior
        // - Preserves the browser's dirty flag tracking
        // - Ensures correct form reset behavior (resets to original defaultValue)
        // - Maintains proper autocomplete/autofill behavior
        // See: https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#concept-fe-dirty
        if (isControlledValueAttr) {
          // Store the value for later use in hooks
          attrs["data-hologram-form-input-value"] = valueText;
        } else if (isControlledCheckedAttr) {
          // Store the checked state for later use in hooks
          attrs["data-hologram-form-input-checked"] = valueText;
        } else {
          attrs[name] = valueText;
        }
      }
    }

    return {
      attrs,
      isJsonScript: $.#isJsonScript(scriptTypes),
      nestingAttrs,
      props,
    };
  }

  // Based on render_tree/3 (component case)
  // Deps: [:maps.merge/2]
  static #renderComponent(
    dom,
    context,
    slots,
    defaultTarget,
    parentTagName,
    parentModule,
    slotsParentModule,
    keyScope,
    ancestors,
  ) {
    const moduleProxy = Interpreter.moduleProxy(Type.tupleGet(dom, 1));
    const propsDom = Type.tupleGet(dom, 2);
    let childrenDom = Type.tupleGet(dom, 3);

    const expandedChildrenDom = Renderer.#expandSlots(
      childrenDom,
      slots,
      slotsParentModule,
    );

    const {props: castProps, unready} = Renderer.#castProps(
      propsDom,
      moduleProxy,
    );

    let props = Renderer.#injectPropsFromContext(
      castProps,
      moduleProxy,
      context,
    );

    props = Renderer.#injectDefaultPropValues(props, moduleProxy);

    Renderer.#validateProps(
      props,
      moduleProxy,
      Type.tupleGet(dom, 1),
      parentModule,
    );

    const componentKeyScope = Renderer.#componentKeyScope(
      Renderer.#explicitKey(propsDom),
      props,
      keyScope,
    );

    if (Renderer.#hasCidProp(props)) {
      return Renderer.#renderStatefulComponent(
        moduleProxy,
        props,
        expandedChildrenDom,
        context,
        parentTagName,
        parentModule,
        componentKeyScope,
        unready,
        ancestors,
      );
    } else {
      // A component rendered without a cid has no struct and no state, so its derived fields are
      // computed from its props for this render alone.
      //
      // WARNING: must match the stateless branch of render_tree/3 on the server.
      const entries = Renderer.#getDerivedEntries(moduleProxy);

      const propsAndDerived =
        entries.length === 0
          ? props
          : Erlang_Maps["merge/2"](
              props,
              Renderer.#computeDerived(
                moduleProxy,
                entries,
                props,
                Type.map(),
                Type.map(),
                true,
                null,
                unready,
              ),
            );

      const vars = Renderer.#withUnready(
        propsAndDerived,
        Renderer.#unreadyMap(unready),
      );

      return Renderer.#renderTemplate(
        moduleProxy,
        vars,
        expandedChildrenDom,
        context,
        defaultTarget,
        parentTagName,
        parentModule,
        componentKeyScope,
        ancestors,
      );
    }
  }

  // Based on validate_data_transfer/2
  // Returns null when the tag has no $data_transfer, otherwise {data, dropEffect, effectsAllowed,
  // image, isSource}, where data holds [type, string or null] pairs, effectsAllowed is the
  // effectAllowed value and image is null or {ref, x, y}, with a null ref for nil.
  //
  // The value it renders with must be a keyword list or a map of the keys the attribute takes,
  // each given once, with a drop effect only on a tag with a $drop binding (a disabled one
  // included), and data, allowed effects and a drag image only on an element, where a drag can
  // start. tagName is "window" or "document" for those tags, and null for an element.
  //
  // WARNING: must match Hologram.Template.DataTransfer.
  static #renderDataTransfer(attrsDom, tagName = null) {
    const attrDom = $.#findAttribute(attrsDom, "$data_transfer");

    if (attrDom === null) {
      return null;
    }

    const value = $.#expressionValue(
      Type.tupleGet(Type.listHead(Type.tupleGet(attrDom, 1)), 1),
    );

    const dataTransfer = {
      data: [],
      dropEffect: null,
      effectsAllowed: null,
      image: null,
      isSource: false,
    };

    for (const [key, entryValue] of $.#dataTransferEntries(value)) {
      const keyName = Type.isAtom(key) ? Type.atomToString(key) : null;

      if (
        !["data", "drop_effect", "effects_allowed", "image"].includes(keyName)
      ) {
        Interpreter.raiseMisuseError(
          `the $data_transfer attribute takes the :data, :drop_effect, :effects_allowed and :image keys, got ${$.#inspectDataTransferValue(key)}`,
        );
      }

      if (keyName !== "drop_effect" && tagName !== null) {
        Interpreter.raiseMisuseError(
          `the $data_transfer ${keyName} goes on the element a drag starts from, so a <${tagName}> tag can't take it`,
        );
      }

      switch (keyName) {
        case "data":
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          dataTransfer.data = $.#renderDragData(entryValue);
          dataTransfer.isSource = true;
          break;

        case "drop_effect":
          dataTransfer.dropEffect = $.#renderDropEffect(entryValue, attrsDom);
          break;

        case "effects_allowed":
          dataTransfer.effectsAllowed = $.#renderEffectsAllowed(entryValue);
          dataTransfer.isSource = true;
          break;

        case "image":
          dataTransfer.image = $.#renderDragImage(entryValue);
          dataTransfer.isSource = true;
          break;
      }
    }

    return dataTransfer;
  }

  // A $data_transfer data: a map of drag data types to strings, or nil to remove a type.
  static #renderDragData(value) {
    const entries =
      Type.isMap(value) && !Type.isStruct(value)
        ? Type.mapEntries(value).toSorted(([typeA], [typeB]) =>
            Interpreter.compareTerms(typeA, typeB),
          )
        : null;

    if (
      entries === null ||
      !entries.every(
        ([type, typeValue]) =>
          Bitstring.isText(type) &&
          (Bitstring.isText(typeValue) || Type.isNil(typeValue)),
      )
    ) {
      Interpreter.raiseMisuseError(
        `the $data_transfer data takes a map of drag data types to strings or nil, like %{"text/plain" => "Buy milk"}, got ${$.#inspectDataTransferValue(value)}`,
      );
    }

    return entries.map(([type, typeValue]) => [
      Bitstring.toText(type),
      Type.isNil(typeValue) ? null : Bitstring.toText(typeValue),
    ]);
  }

  // A $data_transfer image: a map with the ref of the element to show, or nil for none, and its
  // optional integer x and y offsets from the pointer, which default to 0. The element is looked up
  // when the drag starts, since only then is it known what the page renders.
  static #renderDragImage(value) {
    const entries =
      Type.isMap(value) && !Type.isStruct(value) ? Type.mapEntries(value) : [];

    const image = Object.fromEntries(
      entries
        .filter(([key]) => Type.isAtom(key))
        .map(([key, entryValue]) => [Type.atomToString(key), entryValue]),
    );

    const isImage =
      entries.length > 0 &&
      Object.keys(image).length === entries.length &&
      Object.keys(image).every((key) => ["ref", "x", "y"].includes(key)) &&
      "ref" in image &&
      (Type.isNil(image.ref) || Identifier.check(image.ref) === null) &&
      ["x", "y"].every((key) => !(key in image) || Type.isInteger(image[key]));

    if (!isImage) {
      Interpreter.raiseMisuseError(
        `the $data_transfer image takes a map with a ref and optional integer x and y offsets, like %{ref: :task_preview, x: 16, y: 16}, got ${$.#inspectDataTransferValue(value)}`,
      );
    }

    return {
      ref: Type.isNil(image.ref) ? null : image.ref,
      x: "x" in image ? Type.integerToNumber(image.x) : 0,
      y: "y" in image ? Type.integerToNumber(image.y) : 0,
    };
  }

  // A $data_transfer drop_effect: one of the drop effects, on a tag with a $drop binding.
  static #renderDropEffect(value, attrsDom) {
    const effect = Type.isAtom(value) ? Type.atomToString(value) : null;

    if (!DROP_EFFECTS.includes(effect)) {
      Interpreter.raiseMisuseError(
        `the $data_transfer drop_effect takes :none, :copy, :move or :link, got ${$.#inspectDataTransferValue(value)}`,
      );
    }

    let hasDropBinding = false;

    for (const attr of Type.listItems(attrsDom)) {
      if ($.#eventAttributeName(attr) === "$drop") {
        hasDropBinding = true;
        break;
      }
    }

    if (!hasDropBinding) {
      Interpreter.raiseMisuseError(
        "the $data_transfer drop_effect goes on a tag with a $drop binding, which makes it a drop target",
      );
    }

    return effect;
  }

  // Based on render_tree/3 (dynamic tag cases)
  static #renderDynamicTag(
    dom,
    context,
    slots,
    defaultTarget,
    parentTagName,
    parentModule,
    slotsParentModule,
    keyScope,
    ancestors,
  ) {
    const value = Type.tupleGet(Type.tupleGet(dom, 1), 0);
    const attrsDom = Type.tupleGet(dom, 2);
    const childrenDom = Type.tupleGet(dom, 3);

    // Mirrors the server's is_binary/1 guard - a non-binary bitstring is not a tag name.
    if (Type.isBinary(value)) {
      const tagName = Bitstring.toDisplayText(value);

      // The slot, window and document branches take only a tag with no children, the one shape they
      // have, and anything else renders as an element like any other dynamic tag.
      const rendersElement =
        !["document", "slot", "window"].includes(tagName) ||
        !Type.isEmptyList(childrenDom);

      if ($.#findAttribute(attrsDom, "$ref") !== null) {
        $.#validateRefTag(tagName, rendersElement);
      }

      return Renderer.#renderElement(
        Type.tuple([Type.atom("element"), value, attrsDom, childrenDom]),
        context,
        slots,
        defaultTarget,
        parentTagName,
        parentModule,
        slotsParentModule,
        keyScope,
        ancestors,
        rendersElement ? "dynamic_tag" : "template",
      );
    }

    if (!Type.isAtom(value)) {
      Interpreter.raiseArgumentError(
        Renderer.#invalidDynamicTagValueMessage(value),
      );
    }

    Renderer.#validateDynamicTagModule(value);

    // WARNING: must match render_tree/3's dynamic tag component clause on the server.
    if ($.#findAttribute(attrsDom, "$ref") !== null) {
      Interpreter.raiseMisuseError(
        `$ref can't go on the ${Interpreter.moduleExName(value)} component a dynamic tag renders - ` +
          "a component renders no element of its own, so put $ref on an element in its template " +
          "and pass the ref as a prop, like input_ref={:search}",
      );
    }

    return Renderer.renderDom(
      Type.tuple([Type.atom("component"), value, attrsDom, childrenDom]),
      context,
      slots,
      defaultTarget,
      parentTagName,
      parentModule,
      slotsParentModule,
      keyScope,
      ancestors,
    );
  }

  // Based on rendered_from/1
  static #renderedFrom(parentModule) {
    return parentModule === null || typeof parentModule === "undefined"
      ? ""
      : `, rendered from "${Interpreter.moduleExName(parentModule)}"`;
  }

  // A $data_transfer effects_allowed: one effect, or a list of them in any order, which gives the
  // effectAllowed value naming the set.
  static #renderEffectsAllowed(value) {
    const effects = Type.isProperList(value)
      ? Type.listToArray(value)
      : [value];

    if (
      !effects.every(
        (effect) =>
          Type.isAtom(effect) &&
          EFFECTS_ALLOWED.includes(Type.atomToString(effect)),
      )
    ) {
      Interpreter.raiseMisuseError(
        `the $data_transfer effects_allowed takes :copy, :move or :link, or a list of them, got ${$.#inspectDataTransferValue(value)}`,
      );
    }

    const effectSet = [
      ...new Set(effects.map((effect) => Type.atomToString(effect))),
    ].sort();

    return EFFECT_ALLOWED_VALUES[effectSet.join(",")];
  }

  // Based on render_tree/3 (element & slot case) and render_element/6
  //
  // The origin tells whether the element was written in a template, named by a dynamic tag or
  // decoded from a tree the server rendered. A template writes slot, window and document only with
  // no children, and a dynamic tag naming one comes in as written in a template only then, so only
  // that origin takes their branches.
  static #renderElement(
    dom,
    context,
    slots,
    defaultTarget,
    parentTagName,
    parentModule,
    slotsParentModule,
    keyScope,
    ancestors,
    origin = "template",
  ) {
    const currentTagName = Bitstring.toDisplayText(Type.tupleGet(dom, 1));
    const attrsDom = Type.tupleGet(dom, 2);

    if (origin === "template" && currentTagName === "slot") {
      return Renderer.#renderSlotElement(
        slots,
        context,
        defaultTarget,
        parentTagName,
        slotsParentModule,
        keyScope,
        ancestors,
      );
    }

    // A <window> or <document> tag has no DOM node: it records its event bindings for the render loop
    // to reconcile into real listeners on the window or document, with the enclosing component
    // (defaultTarget) as the default dispatch target, and renders nil.
    if (
      origin === "template" &&
      (currentTagName === "window" || currentTagName === "document")
    ) {
      const target = currentTagName === "window" ? window : document;
      Renderer.#collectListenerBindings(target, attrsDom, defaultTarget);
      return Type.nil();
    }

    const {
      attrs: attrsVdom,
      isJsonScript,
      nestingAttrs,
      props: propsVdom,
    } = Renderer.#renderAttributesAndProps(
      attrsDom,
      currentTagName,
      ancestors !== null,
    );

    // Read right after the other attributes, before the children render, so that a $key which can't
    // be a key raises where render_tree_attributes/2 raises on the server - also on an element that
    // takes a resource key instead.
    const slotKey = $.#renderSlotKey(attrsDom, keyScope);

    const childrenAncestors = $.#nestingChildrenAncestors(
      currentTagName,
      nestingAttrs,
      parentModule,
      ancestors,
      $.#spellingSource(origin, attrsDom),
    );

    // Before the children, so an element is claimed ahead of the elements inside it, as the server
    // claims it.
    const refBinding = $.#putRenderedRef(attrsDom, parentModule);

    // $focused renders as autofocus, the way the server renders it, so the boot patch finds the
    // attribute the server sent and the focus hooks read one attribute either way. An autofocus
    // from a spread yields to $focused.
    //
    // WARNING: must match apply_focused_attribute/1 on the server.
    const focused = Renderer.#renderFocused(attrsDom);

    if (focused === true) {
      attrsVdom.autofocus = true;
    } else if (focused === false) {
      delete attrsVdom.autofocus;
    }

    const dataTransfer = Renderer.#renderDataTransfer(attrsDom);

    const eventListenersVdom = Renderer.#renderEventListeners(
      attrsDom,
      currentTagName,
      attrsVdom,
      defaultTarget,
    );

    // The template compiler does this for a tag whose name is written in the template.
    const childrenDom =
      origin === "dynamic_tag"
        ? $.#dropLeadingLineBreak(
            Type.tupleGet(dom, 3),
            currentTagName,
            childrenAncestors,
          )
        : Type.tupleGet(dom, 3);

    const isNoscript = currentTagName === "noscript";

    // A noscript's content becomes text below, so its elements never get DOM nodes, and nothing
    // inside it may leave a binding the render loop resolves against a live node after the patch.
    // A <window> or <document> tag inside it attaches nothing either: with scripting on the browser
    // never parsed it. The children still render, so their checks and ref claims match the server's.
    const bindingCounts = isNoscript ? $.#bindingCounts() : null;

    // The element is one node of whatever children list it sits in, so a loop item's key reaches
    // the element and stops there: its children are rendered without a key scope, as
    // render_tree/3's element clause renders them on the server.
    let childrenVdom = Renderer.renderDom(
      childrenDom,
      context,
      slots,
      defaultTarget,
      isJsonScript ? JSON_SCRIPT : currentTagName,
      parentModule,
      slotsParentModule,
      null,
      childrenAncestors,
    );

    if (isNoscript) {
      $.#truncateBindings(bindingCounts);
    }

    // Checked on the rendered children rather than where the value is interpolated, since the value
    // can get here through a nested element, which doesn't carry this tag name, and the browser
    // reads all of it as text all the same.
    //
    // WARNING: must match render_tree/3's element clause on the server.
    if (
      TRUSTED_HTML_REFUSED_PARENTS.has(currentTagName) &&
      $.#containsTrustedHtml(childrenVdom)
    ) {
      Interpreter.raiseArgumentError(
        `trusted HTML can't be interpolated inside a <${currentTagName}> element, whose content the browser reads as text`,
      );
    }

    if (currentTagName === "script" || currentTagName === "style") {
      $.#validateTextOnly(childrenVdom, currentTagName);
    }

    if (isJsonScript) {
      childrenVdom = $.#writeJsonScriptChildren(childrenVdom);
    } else if (currentTagName === "script" || currentTagName === "style") {
      childrenVdom = $.#writeCodeChildren(childrenVdom, currentTagName);

      $.#validateCodeNesting(
        childrenVdom,
        currentTagName,
        childrenAncestors,
        parentModule,
        ancestors,
      );
    }

    // The element's children are complete here, whatever nesting of blocks, loops and components
    // produced them, so this is where a repeated key is settled against the rest of the list.
    childrenVdom = $.#finalizeChildren(childrenVdom);

    // With scripting on, the browser's parser reads a noscript's content as raw text, so the live
    // noscript holds one text node with the markup the server printed, and nothing in it loads. The
    // noscript renders that text too: the boot patch then finds what the page holds, and a
    // navigation creates no element inside it, so no image or iframe there is fetched. An empty
    // noscript holds no text node at all.
    if (isNoscript) {
      const html = $.#printNoscriptNodes(childrenVdom);
      childrenVdom = html === "" ? [] : [html];
    }

    const data = {attrs: attrsVdom, on: eventListenersVdom};

    if (Object.keys(propsVdom).length > 0) {
      data.props = propsVdom;
    }

    if (focused !== null) {
      data.hologramFocused = focused;
    }

    // One hook object per element, assembled in steps, so that an input can carry a controlled
    // value and focus hooks at once.
    const hook = {};

    // Handle controlled form inputs (value for text inputs/textareas/selects, checked for checkboxes/radios)
    // Radio/checkbox inputs use regular value attributes and controlled checked attributes
    // An element has either controlled value OR controlled checked, never both

    if (
      (currentTagName === "input" ||
        currentTagName === "textarea" ||
        currentTagName === "select") &&
      attrsVdom["data-hologram-form-input-value"] !== undefined
    ) {
      const hologramFormInputValue =
        attrsVdom["data-hologram-form-input-value"];
      delete attrsVdom["data-hologram-form-input-value"];
      data.hologramFormInputValue = hologramFormInputValue;

      hook.create = (_emptyVnode, newVnode) => {
        Renderer.#updateFormInputValue(newVnode.elm, hologramFormInputValue);
      };

      // Runs after the children are patched, as create does, since this render may add the
      // option matching a select's value.
      hook.postpatch = (_oldVnode, newVnode) => {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        const newValue = newVnode.data.hologramFormInputValue;
        Renderer.#updateFormInputValue(newVnode.elm, newValue);
      };
    } else if (
      currentTagName === "input" &&
      attrsVdom["data-hologram-form-input-checked"] !== undefined
    ) {
      const hologramFormInputChecked =
        attrsVdom["data-hologram-form-input-checked"];
      delete attrsVdom["data-hologram-form-input-checked"];
      data.hologramFormInputChecked = hologramFormInputChecked;

      hook.create = (_emptyVnode, newVnode) => {
        Renderer.#updateFormInputChecked(
          newVnode.elm,
          hologramFormInputChecked,
        );
      };

      hook.update = (_oldVnode, newVnode) => {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        const newChecked = newVnode.data.hologramFormInputChecked;
        Renderer.#updateFormInputChecked(newVnode.elm, newChecked);
      };
    }

    // Only an element that can ask for focus carries the focus hooks, so every other element costs
    // nothing extra. A $focused that is false still needs the update hook, since its turning false
    // is what gives focus up.
    if (attrsVdom.autofocus !== undefined || focused !== null) {
      const updateFormInput = hook.update;

      hook.insert = $.#collectInsertedFocus;

      hook.update = (oldVnode, newVnode) => {
        updateFormInput?.(oldVnode, newVnode);
        $.#collectUpdatedFocus(oldVnode, newVnode);
      };
    }

    if (Object.keys(hook).length > 0) {
      data.hook = hook;
    }

    if (
      currentTagName === "link" &&
      typeof attrsVdom.href === "string" &&
      attrsVdom.href
    ) {
      data.key = `__hologramLink__:${attrsVdom.href}`;
    } else if (
      currentTagName === "script" &&
      typeof attrsVdom.src === "string" &&
      attrsVdom.src
    ) {
      data.key = `__hologramScript__:${attrsVdom.src}`;
    } else if (currentTagName === "script" && childrenVdom[0]) {
      // Make sure the script is executed if the code changes.
      //
      // The one child is the whole body: everything a script can hold renders to text, and
      // #mergeNeighbouringTextNodes joins adjacent text into a single child. That is what lets
      // this equal the textContent Vdom.#resourceKey reads off the live node, which is what the
      // boot patch compares the two sides by. Splitting a script body into more than one child
      // would part the two keys and make the page re-run its own scripts on boot.
      data.key = `__hologramScript__:${childrenVdom[0]}`;
    } else {
      // What the element loads names it better than where it sits, so a slot key only applies to
      // elements that load nothing.
      if (slotKey !== null) {
        data.key = slotKey.key;

        // An element keyed by its item's identity carries the item's key scope, which tells two
        // items of one loop that claim the same identity apart from one item rendering a place
        // twice, or one loop rendered twice - see Vdom.dedupeKeys.
        if (slotKey.isItemKeyed) {
          data.hologramKeyScope = keyScope;
        }
      }
    }

    // A script's URL and code go to a script sink Trusted Types guards, which takes them only through
    // a policy, while the diff would set the URL as a plain attribute and the code as a text child.
    // So they travel beside the attributes and children, and the vdom assigns them through the
    // runtime's policy when it creates the element. Its key, read from them above, names the
    // element by what it runs.
    if (currentTagName === "script") {
      data.hologramScript = {
        code: typeof childrenVdom[0] === "string" ? childrenVdom[0] : null,
        src: Vdom.scriptSrc(attrsVdom.src),
      };

      delete attrsVdom.src;
      childrenVdom = [];
    }

    const elementVnode = vnode(currentTagName, data, childrenVdom);

    if (refBinding !== null) {
      refBinding.vnode = elementVnode;
    }

    Renderer.#collectClickOutsideBindings(
      attrsDom,
      elementVnode,
      defaultTarget,
    );

    Renderer.#collectDragSourceBinding(elementVnode, dataTransfer);

    Renderer.#collectDropTargetBindings(
      attrsDom,
      {vnode: elementVnode},
      dataTransfer,
    );

    Renderer.#collectReachBindings(attrsDom, elementVnode, defaultTarget);

    Renderer.#collectResizeBindings(attrsDom, elementVnode, defaultTarget);

    return elementVnode;
  }

  static #renderEventListeners(attrsDom, tagName, attrsVdom, defaultTarget) {
    if (Type.isEmptyList(attrsDom)) {
      return {};
    }

    // Slot key = the attribute's position: stable across re-renders (attributes are never removed,
    // only nilled in place) and independent of the action spec's evaluated params.
    const handlersByEvent = {};
    let nextIndex = 0;

    for (const attrDom of Type.listItems(attrsDom)) {
      const attrIndex = nextIndex++;

      const binding = $.#buildEventBinding(
        attrDom,
        attrIndex,
        tagName,
        attrsVdom,
        defaultTarget,
      );

      if (binding === null) {
        continue;
      }

      handlersByEvent[binding.eventName] =
        handlersByEvent[binding.eventName] || [];

      handlersByEvent[binding.eventName].push(binding.handler);
    }

    // A DOM event name can have several bindings on one element (e.g. multiple keyboard key
    // filters), so each event maps to a single dispatcher that runs every registered handler.
    return Object.fromEntries(
      Object.entries(handlersByEvent).map(([eventName, handlers]) => [
        eventName,
        (event) => handlers.forEach((handler) => handler(event)),
      ]),
    );
  }

  // Based on apply_focused_attribute/1
  // Returns the element's $focused as a boolean, or null when the element doesn't declare it. The
  // last one wins, the way the server resolves it, so the walk keeps the last one it meets. The
  // build guarantees $focused carries no value (true, as for any boolean attribute) or a single
  // expression.
  static #renderFocused(attrsDom) {
    let focusedDom = null;

    for (const attrDom of Type.listItems(attrsDom)) {
      if (
        !Renderer.#isSpread(attrDom) &&
        Bitstring.toText(Type.tupleGet(attrDom, 0)) === "$focused"
      ) {
        focusedDom = attrDom;
      }
    }

    if (focusedDom === null) {
      return null;
    }

    const valueDom = Type.tupleGet(focusedDom, 1);

    return (
      Type.isEmptyList(valueDom) ||
      Type.isTruthy(Type.tupleGet(Type.tupleGet(Type.listHead(valueDom), 1), 0))
    );
  }

  // Based on render_tree/3 (loop item case)
  //
  // A loop's iteration renders into the children list the loop sits in, so the nodes it places
  // there carry the item's key on top of the place they hold in the template. Its scope starts
  // afresh even when the item has no key, so an enclosing item's part stays an outer part.
  //
  // The loop is the run of items one evaluation of a for block produced, shared by its items' scopes
  // (and by the scopes components in them override), so that Vdom.dedupeKeys tells two items of one
  // loop claiming the same identity apart from the same loop rendered twice into one list. The
  // server has no such check, so it keeps no loop.
  //
  // WARNING: the key parts must match render_tree/3's loop item clause on the server.
  static #renderLoopItem(
    dom,
    context,
    slots,
    defaultTarget,
    parentTagName,
    parentModule,
    slotsParentModule,
    keyScope,
    ancestors,
    loop = {},
  ) {
    const itemKeyScope = {
      level: $.#itemKeyPart(Type.tupleGet(dom, 1)),
      outer: $.#keyScopeParts(keyScope),
      loop,
    };

    return Renderer.renderDom(
      Type.tupleGet(dom, 2),
      context,
      slots,
      defaultTarget,
      parentTagName,
      parentModule,
      slotsParentModule,
      itemKeyScope,
      ancestors,
    );
  }

  // Based on render_tree/3 (list case)
  //
  // WARNING: must match render_tree/3's list clause step for step: filter out nil input nodes,
  // render each node, splice one level of node lists (a component renders to a list), then merge
  // adjacent text nodes.
  //
  // Blocks are left alone here: a block's body and a loop's iterations are lists of their own, and
  // the nodes they render are only ever part of the enclosing element's children. Numbering the
  // keys belongs to whoever owns that list - see Vdom.finalizeChildren.
  static #renderNodes(
    nodes,
    context,
    slots,
    defaultTarget,
    parentTagName,
    parentModule,
    slotsParentModule,
    keyScope,
    ancestors,
  ) {
    // The loop items of one list are one evaluation of a for block - see #renderLoopItem.
    const loop = {};
    const renderedNodes = [];

    for (const node of Type.listItems(nodes)) {
      // There may be nil DOM nodes resulting from "if" blocks, e.g. {%if false}abc{/if} or DOCTYPE
      if (Type.isNil(node)) {
        continue;
      }

      renderedNodes.push(
        Type.isRecordTuple(node, "loop_item", 3)
          ? Renderer.#renderLoopItem(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
              parentModule,
              slotsParentModule,
              keyScope,
              ancestors,
              loop,
            )
          : Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
              parentModule,
              slotsParentModule,
              keyScope,
              ancestors,
            ),
      );
    }

    return Renderer.#mergeNeighbouringTextNodes(renderedNodes.flat());
  }

  // Based on render_page_inside_layout/3
  // Deps: [:maps.get/2, :maps.merge/2]
  static #renderPageInsideLayout(
    pageModuleProxy,
    pageParams,
    pageComponentStruct,
  ) {
    const pageEmittedContext = Erlang_Maps["get/2"](
      Type.atom("emitted_context"),
      pageComponentStruct,
    );

    const pageState = Erlang_Maps["get/2"](
      Type.atom("state"),
      pageComponentStruct,
    );

    const pageDerived = Erlang_Maps["get/2"](
      Type.atom("derived"),
      pageComponentStruct,
    );

    const unreadyMap = ComponentRegistry.getUnready(pageComponentStruct);

    const vars = Renderer.#withUnready(
      Erlang_Maps["merge/2"](
        Erlang_Maps["merge/2"](pageParams, pageState),
        pageDerived,
      ),
      unreadyMap,
    );

    const pageDom = Renderer.#evaluateTemplate(pageModuleProxy, vars);

    const layoutModule = pageModuleProxy["__layout_module__/0"]();

    // The layout takes the page's state and derived fields as props, by name.
    const layoutPropsDom = Renderer.#buildLayoutPropsDom(
      pageModuleProxy,
      Erlang_Maps["merge/2"](pageState, pageDerived),
      unreadyMap,
    );

    const pageNodes = Type.tuple([Type.atom("page"), pageDom]);

    const layoutNode = Type.tuple([
      Type.atom("component"),
      layoutModule,
      layoutPropsDom,
      pageNodes,
    ]);

    return Renderer.renderDom(
      layoutNode,
      pageEmittedContext,
      Type.keywordList(),
      Type.bitstring("layout"),
      null,
      pageModuleProxy.__exModule__,
      null,
    );
  }

  // Based on render_tree/3 (public comment case)
  static #renderPublicComment(
    dom,
    context,
    slots,
    defaultTarget,
    parentModule,
    slotsParentModule,
    ancestors,
  ) {
    $.#validateCommentNesting(parentModule, ancestors);

    const childrenDom = Type.tupleGet(dom, 1);

    // Rendered without a key scope, as render_tree/3's public comment clause renders them: the
    // comment is one node, and its children are the text inside it. They are not the content of the
    // element it sits in either, so they get no parent tag name, and the browser reads them as text,
    // so their nesting isn't checked. Inside a script or a style element #renderElement refuses the
    // comment.
    //
    // WARNING: must match render_tree/3's public comment clause on the server, which clears the same.
    const childrenVdom = Renderer.renderDom(
      childrenDom,
      context,
      slots,
      defaultTarget,
      null,
      parentModule,
      slotsParentModule,
      null,
      null,
    );

    // WARNING: must match render_tree/3's public comment clause on the server.
    if ($.#containsTrustedHtml(childrenVdom)) {
      Interpreter.raiseArgumentError(
        "trusted HTML can't be interpolated inside an HTML comment, only as an element's content",
      );
    }

    // A template can only put text, expressions and blocks in a comment, so the children are strings.
    const commentText = Bitstring.decodeJoinedText(childrenVdom.join(""));

    return vnode("!", $.#escapeRangeMarker($.#escapeCommentText(commentText)));
  }

  // The key an element carries for the place it holds in its template, or null when it has none.
  //
  // The key is written as an attribute because that is how a value reaches an element through
  // every path a template has - spreads, dynamic tags, a component passing attributes on - but it
  // is never one: the server leaves it out of the markup and the client turns it into the vnode's
  // key here, so it exists only between the two renderers.
  //
  // Read straight off the attributes rather than through expand_attribute_spreads/1, which
  // #renderAttributesAndProps has already run over the same list: this runs for every element of
  // every render, and no spread has to be expanded to find the key. Spread entries are skipped
  // rather than looked into, since a spread carrying a $-prefixed name is refused before it gets
  // here.
  //
  // The compiler appends the key after everything the template author wrote, so the walk keeps the
  // last $key it meets.
  //
  // Inside a loop item the item's key parts follow the key of the element's place, as
  // render_tree_attribute/2 composes it on the server. A server tree carries the composed key as
  // the attribute's text and renders without a key scope, so it reads back unchanged.
  //
  // Returns {key, isItemKeyed}, where isItemKeyed says the element is keyed by the identity of the
  // item whose top level it belongs to - its own $key, the item's :id, or a component's $key or cid
  // - rather than only by its place and the parts of enclosing items.
  //
  // WARNING: the key must match render_tree_attribute/2's $key clause on the server.
  static #renderSlotKey(attrsDom, keyScope) {
    let keyDom = null;

    for (const attrDom of Type.listItems(attrsDom)) {
      if (
        !Renderer.#isSpread(attrDom) &&
        Bitstring.toText(Type.tupleGet(attrDom, 0)) === "$key"
      ) {
        keyDom = attrDom;
      }
    }

    if (keyDom === null) {
      return null;
    }

    const valueDom = Type.tupleGet(keyDom, 1);
    const parts = Type.listToArray(valueDom);

    if (parts.length === 1 && Type.isRecordTuple(parts[0], "text", 2)) {
      return {
        key:
          Bitstring.toText(Type.tupleGet(parts[0], 1)) +
          $.#keyScopeParts(keyScope),
        isItemKeyed: Boolean(keyScope) && keyScope.level !== null,
      };
    }

    // The template author's own $key, which the compiler puts behind the key of the element's
    // place. It takes the place of the item's own part, and the parts of enclosing items still
    // follow it.
    if (
      parts.length === 2 &&
      Type.isRecordTuple(parts[0], "text", 2) &&
      Type.isRecordTuple(parts[1], "expression", 2)
    ) {
      return {
        key:
          Bitstring.toText(Type.tupleGet(parts[0], 1)) +
          $.#explicitKeyPart($.#expressionValue(Type.tupleGet(parts[1], 1))) +
          $.#outerKeyParts(keyScope),
        isItemKeyed: Boolean(keyScope),
      };
    }

    return {key: $.#valueDomToText(valueDom), isItemKeyed: false};
  }

  // Based on render_tree/3 (slot case)
  static #renderSlotElement(
    slots,
    context,
    defaultTarget,
    parentTagName,
    slotsParentModule,
    keyScope,
    ancestors,
  ) {
    const slotDom = Interpreter.accessKeywordListElement(
      slots,
      Type.atom("default"),
    );

    return Renderer.renderDom(
      slotDom,
      context,
      Type.keywordList(),
      defaultTarget,
      parentTagName,
      slotsParentModule,
      slotsParentModule,
      keyScope,
      $.#openSpelling(ancestors),
    );
  }

  // Based on render_stateful_component/7
  //
  // The given unready set holds the props that aren't ready.
  // Deps: [:maps.get/2, :maps.merge/2]
  static #renderStatefulComponent(
    moduleProxy,
    props,
    childrenDom,
    context,
    parentTagName,
    parentModule,
    keyScope,
    unready,
    ancestors,
  ) {
    const cid = Erlang_Maps["get/2"](Type.atom("cid"), props);

    const [componentState, componentEmittedContext, initDerived] =
      Renderer.#maybeInitComponent(cid, moduleProxy, props, unready);

    // Rewritten on every render rather than only at init, so a handler reading a prop gets the
    // value the latest render used rather than one taken when the component mounted. Runs after
    // #maybeInitComponent, which is what creates the registry entry on a first render.
    ComponentRegistry.putComponentProps(
      cid,
      props,
      Renderer.#unreadyMap(unready),
    );

    // Computed again on every render after the first, which init's computed: the props, the state
    // or the rows they read may have changed since the last one. A handler reads what the latest
    // render computed - an action is always followed by a render - unless a frame changed rows
    // since or the latest render did not reach the target, when ActionRunner.execute
    // computes the target's again first (see refreshDerived).
    const entries = Renderer.#getDerivedEntries(moduleProxy);

    const derived =
      initDerived ??
      Renderer.#computeDerived(
        moduleProxy,
        entries,
        props,
        componentState,
        Type.map(),
        false,
        cid,
        unready,
      );

    const unreadyMap = Renderer.#unreadyMap(unready);

    // Written even for a component that declares none, since the write is what tells
    // ActionRunner.execute the render reached it (see ComponentRegistry.isDerivedCurrent).
    ComponentRegistry.putComponentDerived(cid, derived, unreadyMap);
    ComponentRegistry.unmarkForPreviousUser(cid);

    // WARNING: must match the vars of render_stateful_component/7 on the server.
    const propsAndState = Erlang_Maps["merge/2"](props, componentState);

    const vars = Renderer.#withUnready(
      entries.length === 0
        ? propsAndState
        : Erlang_Maps["merge/2"](propsAndState, derived),
      unreadyMap,
    );

    const mergedContext = Erlang_Maps["merge/2"](
      context,
      componentEmittedContext,
    );

    return Renderer.#renderTemplate(
      moduleProxy,
      vars,
      childrenDom,
      mergedContext,
      cid,
      parentTagName,
      parentModule,
      keyScope,
      ancestors,
    );
  }

  // Based on render_template/6
  //
  // A component has no node of its own: the nodes its template renders sit in the children list
  // the component is placed in, so they take the key scope the component was given. They also sit in
  // the element the component is placed in, so they take its tag name, which decides how an
  // expression among them is escaped.
  //
  // WARNING: must match render_template/6 on the server, which passes both on too.
  static #renderTemplate(
    moduleProxy,
    vars,
    childrenDom,
    context,
    defaultTarget,
    parentTagName,
    parentModule,
    keyScope,
    ancestors,
  ) {
    const dom = Renderer.#evaluateTemplate(moduleProxy, vars);
    const slots = Type.keywordList([[Type.atom("default"), childrenDom]]);

    return Renderer.renderDom(
      dom,
      context,
      slots,
      defaultTarget,
      parentTagName,
      moduleProxy.__exModule__,
      parentModule,
      keyScope,
      $.#openSpelling(ancestors),
    );
  }

  // Based on sequence_start_after/3
  //
  // The start of a guarded sequence a script or a style ends in after the given text, or "" when it
  // ends in none, going by the one it ended in before. Every sequence has its only "<" at the start,
  // so it can only start at the last one.
  //
  // WARNING: must match sequence_start_after/3 on the server.
  static #sequenceStartAfter(text, sequenceStartBefore, tagName) {
    const lastIndex = text.lastIndexOf("<");
    let candidate = "";

    if (lastIndex !== -1) {
      candidate = text.slice(lastIndex);
    } else if (sequenceStartBefore !== "") {
      candidate = sequenceStartBefore + text;
    }

    return $.#isSequenceStart(candidate, tagName) ? candidate : "";
  }

  // Enum.min/1 over the keys, in term order. Equal keys of different types, like 1 and 1.0, give
  // the integer, which sorts first among map keys on the BEAM.
  static #smallestStateKey(keys) {
    return keys.reduce((min, candidate) => {
      const order = Interpreter.compareTerms(candidate, min);

      return order < 0 || (order === 0 && Type.isInteger(candidate))
        ? candidate
        : min;
    });
  }

  // Based on spelling_namespace/3
  //
  // The namespace an element's names are spelled for. An element whose start tag ends SVG or MathML
  // content, like a <font> with a color, is spelled as in HTML, the only place the nesting check
  // lets it render, as the build spells it.
  //
  // WARNING: must match spelling_namespace/3 on the server.
  static #spellingNamespace(tagName, attrs, namespace) {
    return Nesting.isForeignBreakout(tagName, attrs) ? "html" : namespace;
  }

  // Based on spelling_source/2
  //
  // Where the names of an element come from, as far as the build's spelling check goes: a dynamic
  // tag, whose names the build never sees, a template with a spread, whose attribute names the
  // build never sees, or a template alone.
  static #spellingSource(origin, attrsDom) {
    if (origin === "dynamic_tag") {
      return "dynamic_tag";
    }

    for (const attrDom of Type.listItems(attrsDom)) {
      if (Type.isRecordTuple(attrDom, "spread", 2)) {
        return "spread";
      }
    }

    return "template";
  }

  // Based on spelling_unchecked?/3
  static #spellingUnchecked(name, check, namespaceDependentNames) {
    if (check === "all") {
      return true;
    }

    return check === "namespace_dependent" && namespaceDependentNames.has(name);
  }

  // Based on spread_entries/1
  // Returns [key, value] term pairs. Structs are maps, but their __struct__ key is not a name.
  static #spreadEntries(value) {
    if (Type.isMap(value) && !Type.isStruct(value)) {
      return Type.mapEntries(value);
    }

    if (Type.isKeywordList(value)) {
      return Array.from(Type.listItems(value), (entryDom) =>
        Type.tupleToArray(entryDom),
      );
    }

    return $.#raiseInvalidSpreadValue(value);
  }

  // Returns true when the modifiers map carries a stop_propagation modifier, which stops the
  // event from bubbling past the bound element.
  // Deps: [:maps.is_key/2]
  static #stopPropagationFromModifiers(modifiersDom) {
    if (!modifiersDom) {
      return false;
    }

    return Type.isTrue(
      Erlang_Maps["is_key/2"](Type.atom("stop_propagation"), modifiersDom),
    );
  }

  // Based on struct_key_part/1
  //
  // WARNING: must match struct_key_part/1 on the server.
  static #structKeyPart(item) {
    const module = Type.mapGet(item, Type.atom("__struct__"));

    return module !== undefined && Type.isAtom(module)
      ? `#m${$.#escapeKeyText(Type.atomToString(module))}`
      : "";
  }

  // Based on Hologram.Template.Helpers.tag_name_spelling/2
  //
  // How a tag name is spelled in the given namespace once the HTML parser has read it. The table is
  // keyed by tag names taken from a value, so a lookup goes through Object.hasOwn - a tag named
  // like an Object.prototype member would otherwise resolve to the inherited value instead of to
  // itself.
  static #tagNameSpelling(tagName, namespace) {
    const downcased = $.#asciiDowncase(tagName);

    return namespace === "svg" &&
      Object.hasOwn(SVG_ADJUSTED_TAG_NAMES, downcased)
      ? SVG_ADJUSTED_TAG_NAMES[downcased]
      : downcased;
  }

  // Based on tag_spelling_check/2
  //
  // How much of an element's tag name the render checks, see #validateNameSpellings.
  static #tagSpellingCheck(spelling, isOpen) {
    if (spelling === "dynamic_tag") {
      return "all";
    }

    return isOpen ? "namespace_dependent" : "none";
  }

  // Returns the throttle window in milliseconds from a modifiers map, or null when there is no
  // throttle modifier.
  static #throttleMsFromModifiers(modifiersDom) {
    if (!modifiersDom) {
      return null;
    }

    const throttle = Type.mapGet(modifiersDom, Type.atom("throttle"));

    return throttle === undefined ? null : Type.integerToNumber(throttle);
  }

  // Cuts the per-render binding lists back to the lengths #bindingCounts recorded. A listener
  // binding's slot key is the list's length when it was pushed, so the bindings after a noscript
  // get the slot keys an empty noscript gives them, the same on every render.
  static #truncateBindings(counts) {
    $.dragBindings.length = counts.drag;
    $.listenerBindings.length = counts.listener;
    $.reachBindings.length = counts.reach;
    $.resizeBindings.length = counts.resize;
  }

  // Deps: [:maps.get/2]
  static #trustedHtmlVnode(trustedHtml, parentModule) {
    const html = Erlang_Maps["get/2"](Type.atom("html"), trustedHtml);

    const module =
      parentModule === null || typeof parentModule === "undefined"
        ? null
        : Interpreter.moduleExName(parentModule);

    return Vdom.trustedHtmlVnode(Bitstring.toDisplayText(html), module);
  }

  // Based on undeclared_state_hint/2
  static #undeclaredStateHint(key, moduleProxy) {
    const isPage = "__params__/0" in moduleProxy;
    const name = Type.atomToString(key);

    if (isPage && name === "cid") {
      return `"cid" is the layout's cid prop, put the value under another name`;
    }

    const holder = isPage ? "param" : "prop";

    const holderNames = Array.from(
      Type.listItems(
        isPage ? moduleProxy["__params__/0"]() : moduleProxy["__props__/0"](),
      ),
      (definition) => Type.atomToString(Type.tupleGet(definition, 0)),
    );

    if (!isPage) {
      holderNames.push("cid");
    }

    return holderNames.includes(name)
      ? `"${name}" is a ${holder}, read it from component.props instead`
      : "declare it with state/2 or state/3";
  }

  // Based on undeclared_state_message/3
  static #undeclaredStateMessage(key, moduleProxy, handler) {
    const moduleName = Interpreter.moduleExName(moduleProxy.__exModule__);

    if (!Type.isAtom(key)) {
      return (
        `state key ${Interpreter.inspect(key)} isn't an atom, but ${handler} put it in ` +
        `"${moduleName}" - state is declared with atom names`
      );
    }

    return (
      `state "${Type.atomToString(key)}" isn't declared in "${moduleName}", but ${handler} put it - ` +
      Renderer.#undeclaredStateHint(key, moduleProxy)
    );
  }

  // The given unready set of names as the map Hologram.Component.ready?/2 reads.
  static #unreadyMap(unready) {
    return Type.map(
      [...unready].map((name) => [Type.atom(name), Type.boolean(true)]),
    );
  }

  // The set of the names of the props the given component struct holds that aren't ready. Derived
  // fields never go by the name of a prop, so the names of props can be told from theirs.
  static #unreadyPropNames(componentStruct, props) {
    const unreadyMap = ComponentRegistry.getUnready(componentStruct);

    const names = Type.mapKeys(unreadyMap)
      .filter((key) => Type.mapHas(props, key))
      .map((key) => Type.atomToString(key));

    return new Set(names);
  }

  // The given vars with the given unready map put in (see #unreadyMap), as
  // Hologram.Component.ready_in_vars?/2 reads it, or as they are when it is empty.
  // Deps: [:maps.put/3]
  static #withUnready(vars, unreadyMap) {
    return Type.mapSize(unreadyMap) === 0
      ? vars
      : Erlang_Maps["put/3"](Type.atom(UNREADY_KEY), unreadyMap, vars);
  }

  // Based on undefined_var_message/3
  //
  // WARNING: must match undefined_var_message/3 on the server character for character.
  //
  // Only atom keys are listed, since only those can be read with `@`.
  static #undefinedVarMessage(key, module, vars) {
    const names = Type.mapKeys(vars)
      .filter(
        (name) => Type.isAtom(name) && Type.atomToString(name) !== UNREADY_KEY,
      )
      .sort(Interpreter.compareTerms);

    const availableVars =
      names.length === 0
        ? "no vars are available"
        : "available vars: " +
          names.map((name) => "@" + Type.atomToString(name)).join(", ");

    return (
      `undefined var @${Type.atomToString(key)} in the template of ` +
      `"${Interpreter.moduleExName(module)}", ${availableVars}`
    );
  }

  static #updateFormInputChecked(element, newChecked) {
    // Skip redundant DOM writes
    if (newChecked === element.checked) {
      return;
    }

    element.checked = newChecked;
  }

  // Writes the controlled value onto the element, unless the write would leave it holding what it
  // holds now.
  //
  // The browser stores some values in another form than the one written: a color input lowercases
  // its hex, a range clamps to its bounds, a textarea turns CRLF into LF. Compared as plain strings,
  // state holding "#FF0000" never matches the "#ff0000" read back, so every render would write
  // again - and a write moves an open color picker, so it fights the pointer while it's dragged.
  //
  // An input can also hold half of a surrogate pair, between the two input events Chrome on Windows
  // may send for one emoji. State holds U+FFFD for it, and writing that over the half would leave the
  // other half nothing to join.
  //
  // An input right inside an <svg> is created in the SVG namespace, where it has no value property
  // until the first write sets one, and that one keeps whatever was written, true for a value
  // attribute written without a value.
  static #updateFormInputValue(element, newValue) {
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const elementValue = element.value;

    const currentValue =
      typeof elementValue === "string"
        ? elementValue.toWellFormed()
        : elementValue;

    // Skip redundant DOM writes
    if (newValue === currentValue) {
      return;
    }

    if ($.#normalizeFormInputValue(element, newValue) === currentValue) {
      return;
    }

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    element.value = newValue;
  }

  // Based on validate_attribute_name_spelling/5
  static #validateAttributeNameSpelling(
    name,
    check,
    tagName,
    namespace,
    parentModule,
  ) {
    if (
      name.startsWith("$") ||
      !$.#spellingUnchecked(name, check, NAMESPACE_DEPENDENT_ATTRIBUTE_NAMES)
    ) {
      return;
    }

    const spelling = $.#attributeNameSpelling(name, namespace);

    if (spelling !== name) {
      Interpreter.raiseMisuseError(
        `the ${name} attribute on the <${tagName}> rendered by ${$.#nestingWriter(parentModule)} ` +
          `has to be written ${spelling} in ${$.#namespaceLabel(namespace)}`,
      );
    }
  }

  // Based on Hologram.Component.Derived's validate_query_type!/3
  static #validateDerivedQueryType(term, entry, module) {
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const type = entry.type;
    let matches = false;

    if (Type.isList(type) && Type.listLength(type) === 1) {
      matches =
        term.cardinality === "set" &&
        term.entity === Interpreter.moduleExName(Type.listHead(type));
    } else if (Type.isAtom(type) && Type.atomToString(type) === "integer") {
      matches = term.cardinality === "count";
    } else if (Type.isAlias(type)) {
      matches =
        term.cardinality === "one" &&
        term.entity === Interpreter.moduleExName(type);
    }

    if (!matches) {
      Interpreter.raiseMisuseError(
        `derived field ${Interpreter.inspect(entry.name)} in ${module} is declared ${Interpreter.inspect(type)}, but its query is ${Renderer.#derivedQueryDescription(term)}`,
      );
    }
  }

  // Based on Hologram.Component.Derived's validate_lazy_args!/4
  //
  // The server builds a lazy query again from the values of the field's arguments, which the browser
  // sends it.
  //
  // WARNING: must match validate_query_args!/3 in Hologram.Component.Derived, message included.
  static #validateDerivedArgs(term, entry, module, args) {
    if (!Hologram.dataLayer.readsLazyType(term)) {
      return;
    }

    const index = args.findIndex((arg) => $.#holdsQuery(arg));

    if (index !== -1) {
      Interpreter.raiseMisuseError(
        `derived field ${Interpreter.inspect(entry.name)} in ${module} reads a lazy entity type (sync_mode: :lazy), but its argument ${Interpreter.inspect(entry.args[index])} holds a query, and the server can build a lazy query again only from plain values - build it in the child's field from plain values`,
      );
    }
  }

  // Based on Hologram.Component.Derived's validate_query!/3
  //
  // Read through the data layer's handle, as the query is answered, since only a build declaring
  // entity types ships the code that checks it.
  static #validateDerivedQuery(term, entry, module) {
    const refusal = Hologram.dataLayer.queryRefusal(term);

    if (refusal !== null) {
      Interpreter.raiseMisuseError(
        `derived field ${Interpreter.inspect(entry.name)} in ${module} ${refusal}`,
      );
    }
  }

  // Based on Hologram.Component.Derived's validate_value_type!/3
  static #validateDerivedValueType(value, entry, module) {
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const type = entry.type;

    if (!Renderer.#isDerivedValueOfType(value, type)) {
      Interpreter.raiseMisuseError(
        `derived field ${Interpreter.inspect(entry.name)} in ${module} is declared ${Interpreter.inspect(type)}, but computed ${Interpreter.inspect(value)}`,
      );
    }
  }

  // A component module is recognized by its __props__/0 function, which the compiler bundles for
  // every component it reaches (a page module carries __params__/0 instead). A module that isn't in
  // the bundle at all has no proxy: the compiler can follow only module atoms appearing as literals
  // in client-reachable code, so a module reached any other way never made it into the page bundle.
  static #validateDynamicTagModule(module) {
    if (Type.isAlias(module)) {
      const moduleProxy = Interpreter.moduleProxy(module);

      if (typeof moduleProxy === "undefined") {
        throw new HologramRuntimeError(
          `module ${Interpreter.inspect(module)} is not available on the client, because it was not reachable from client code at compile time`,
        );
      }

      if ("__props__/0" in moduleProxy) {
        return;
      }
    }

    Interpreter.raiseArgumentError(
      Renderer.#invalidDynamicTagValueMessage(module) +
        ", which is not a component module",
    );
  }

  // Based on validate_element_nesting/3
  //
  // Refuses an element the browser's HTML parser would put somewhere other than where the render puts
  // it, given the elements it sits in. These can be written in other templates than the element, so
  // the build, which sees one template at a time, can't catch it.
  //
  // WARNING: must match validate_element_nesting/3 on the server.
  static #validateElementNesting(tagName, attrs, parentModule, ancestors) {
    const error = Nesting.checkElement(tagName, attrs, ancestors);

    if (error !== null) {
      Interpreter.raiseMisuseError(
        $.#nestingMessage(`<${tagName}>`, parentModule, ancestors, error),
      );
    }
  }

  // Based on validate_name_spellings/6
  //
  // Refuses a name the build left unchecked that the browser's HTML parser would spell differently
  // in the element's namespace: a dynamic tag's name and attribute names, the attribute names a
  // spread gives, and the names of an element whose namespace the build didn't know. The build
  // refused those last ones when spelled wrong in every namespace, so only a name with another
  // spelling in some namespace can be wrong here, which takes one lookup.
  //
  // WARNING: must match validate_name_spellings/6 on the server.
  static #validateNameSpellings(
    tagName,
    attrs,
    namespace,
    spelling,
    checkedSpelling,
    parentModule,
  ) {
    const isOpen = !checkedSpelling && !Nesting.isForeignBreakout(tagName, []);

    const tagCheck = $.#tagSpellingCheck(spelling, isOpen);

    const attributeCheck = $.#attributeSpellingCheck(spelling, isOpen);

    if (tagCheck === "none" && attributeCheck === "none") {
      return;
    }

    const spellingNamespace = $.#spellingNamespace(tagName, attrs, namespace);

    if (
      $.#spellingUnchecked(tagName, tagCheck, NAMESPACE_DEPENDENT_TAG_NAMES)
    ) {
      $.#validateTagNameSpelling(tagName, spellingNamespace, parentModule);
    }

    for (const [name] of attrs) {
      $.#validateAttributeNameSpelling(
        name,
        attributeCheck,
        tagName,
        spellingNamespace,
        parentModule,
      );
    }
  }

  // Based on validate_props/3
  // Runs last in the props pipeline, so the map it sees is exactly what the component's template
  // will see. The compiler judges what a template spells out and what a declaration defaults to, so
  // what reaches here is what only exists once the page runs: a value from context, or one arriving
  // through a spread.
  // Deps: [:lists.member/2, :maps.get/2, :maps.is_key/2]
  static #validateProps(props, moduleProxy, module, parentModule) {
    const constrainedProps = Renderer.#getConstrainedProps(moduleProxy);

    if (constrainedProps.length === 0) {
      return;
    }

    const moduleName = Interpreter.moduleExName(module);

    for (const {name, required, values} of constrainedProps) {
      const isPresent = Type.isTrue(Erlang_Maps["is_key/2"](name, props));

      if (required && !isPresent) {
        Interpreter.raiseError(
          "Hologram.PropError",
          `component "${moduleName}" is missing required prop "${Type.atomToString(name)}"` +
            Renderer.#renderedFrom(parentModule),
        );
      }

      if (values !== null && isPresent) {
        const value = Erlang_Maps["get/2"](name, props);

        if (Type.isFalse(Erlang_Lists["member/2"](value, values))) {
          Interpreter.raiseError(
            "Hologram.PropError",
            `prop "${Type.atomToString(name)}" of component "${moduleName}" must be one of ` +
              `${Interpreter.inspect(values)}, got: ${Interpreter.inspect(value)}` +
              Renderer.#renderedFrom(parentModule),
          );
        }
      }
    }
  }

  // Based on validate_ref/1
  //
  // WARNING: must match validate_ref/1 on the server.
  static #validateRef(ref) {
    const name = Type.isAtom(ref) ? Type.atomToString(ref) : null;

    if (name === "window" || name === "document") {
      Interpreter.raiseMisuseError(
        `:${name} is a built-in ref, so a template can't name an element with it - JS.element(:${name}) returns the ${name}`,
      );
    }

    const result = Identifier.check(ref);

    if (result !== null) {
      const hint = Type.isReference(ref) ? ELIXIR_REFERENCE_HINT : result.hint;

      Interpreter.raiseMisuseError(
        Identifier.message(REF_EXPECTATION, ref, hint),
      );
    }

    return ref;
  }

  // Based on validate_ref_tag/2
  //
  // WARNING: must match validate_ref_tag/2 on the server.
  static #validateRefTag(tagName, rendersElement) {
    switch (tagName) {
      case "window":
      case "document":
        if (!rendersElement) {
          Interpreter.raiseMisuseError(
            `$ref can't go on a <${tagName}> tag, which renders no element - JS.element(:${tagName}) returns the ${tagName}`,
          );
        }

        break;

      case "slot":
        if (!rendersElement) {
          Interpreter.raiseMisuseError(
            "$ref can't go on a <slot> tag, which renders no element of its own - put it on an element in the slot content",
          );
        }

        break;

      case "html":
        Interpreter.raiseMisuseError(
          "$ref can't go on the <html> tag - JS.element(:document) returns the document, whose documentElement is the <html> element",
        );
    }
  }

  // Based on validate_spread_key/1
  // Event bindings require compile-time modifier parsing and listener collection, so they can be
  // written only as literal attributes. Silently not binding an intended event would be worse than
  // erroring here.
  static #validateSpreadKey(key) {
    if (Bitstring.toDisplayText(key).startsWith("$")) {
      Interpreter.raiseArgumentError(
        `event bindings can't be set through a spread, got the ${Interpreter.inspect(key)} key`,
      );
    }

    return key;
  }

  // Based on Hologram.Component.Derived.validate_state_computed!/3
  //
  // A state entry init copied a placeholder into would show it in every render after. Of several,
  // the smallest key is named, and of several under it the smallest field, so the message doesn't
  // depend on map order.
  static #validateStateComputed(state, moduleProxy, handler) {
    const stored = Type.mapEntries(state)
      .map(([key, value]) => [key, Renderer.#placeholdersIn(value)])
      .filter(([_key, placeholders]) => placeholders.length > 0);

    if (stored.length === 0) {
      return;
    }

    const key = Renderer.#smallestStateKey(stored.map(([key, _value]) => key));

    const placeholders = stored.find(([storedKey, _placeholders]) =>
      Interpreter.isStrictlyEqual(storedKey, key),
    )[1];

    const field = placeholders
      .map((placeholder) => Type.mapGet(placeholder, Type.atom("field")))
      .reduce((min, candidate) =>
        Interpreter.compareTerms(candidate, min) < 0 ? candidate : min,
      );
    const module = Interpreter.moduleExName(moduleProxy.__exModule__);

    Interpreter.raiseError(
      "Hologram.StateError",
      `${handler} of ${module} stored derived field ${Interpreter.inspect(field)} in state ${Interpreter.inspect(key)} before it was computed - it reads state, so it's computed after init`,
    );
  }

  // Based on validate_code_nesting/4
  //
  // Refuses the code of a script or a style that ends a <noscript> around it. The code is checked as
  // written, after the values in it are escaped, since a value can complete a "</noscript" the
  // literal text starts. Only in HTML: in SVG or MathML the server prints the "<" as an entity.
  //
  // WARNING: must match validate_code_nesting/4 on the server.
  static #validateCodeNesting(
    childrenVdom,
    tagName,
    childrenAncestors,
    parentModule,
    ancestors,
  ) {
    if (
      childrenAncestors === null ||
      childrenAncestors[0].namespace !== "html"
    ) {
      return;
    }

    const error = Nesting.checkCode(childrenVdom.join(""), ancestors);

    if (error !== null) {
      Interpreter.raiseMisuseError(
        $.#nestingMessage(
          `"</noscript" in a <${tagName}>`,
          parentModule,
          ancestors,
          error,
        ),
      );
    }
  }

  // Based on validate_comment_nesting/1
  //
  // Refuses an HTML comment the browser's HTML parser would read as text.
  //
  // WARNING: must match validate_comment_nesting/1 on the server.
  static #validateCommentNesting(parentModule, ancestors) {
    if (ancestors === null) {
      return;
    }

    const error = Nesting.checkComment(ancestors);

    if (error !== null) {
      Interpreter.raiseMisuseError(
        $.#nestingMessage("an HTML comment", parentModule, ancestors, error),
      );
    }
  }

  // Based on validate_tag_name_spelling/3
  static #validateTagNameSpelling(tagName, namespace, parentModule) {
    const spelling = $.#tagNameSpelling(tagName, namespace);

    if (spelling !== tagName) {
      Interpreter.raiseMisuseError(
        `<${tagName}> rendered by ${$.#nestingWriter(parentModule)} has to be written <${spelling}> ` +
          `in ${$.#namespaceLabel(namespace)}`,
      );
    }
  }

  // Based on validate_text_nesting/2
  //
  // Refuses text the browser's HTML parser would put somewhere other than where the render puts it.
  //
  // WARNING: must match validate_text_nesting/2 on the server.
  static #validateTextNesting(text, parentModule, ancestors) {
    if (ancestors === null) {
      return;
    }

    const error = Nesting.checkText(text, ancestors);

    if (error !== null) {
      Interpreter.raiseMisuseError(
        $.#nestingMessage("text", parentModule, ancestors, error),
      );
    }
  }

  // Based on validate_trusted_html_nesting/2
  //
  // Refuses trusted HTML whose nodes the browser's HTML parser would put somewhere other than where
  // they are when it parses the page, because of the elements the trusted HTML sits in. Every node
  // of the tree that reaches the page is checked against the elements above it, its parents in the
  // tree in front of the outer ones, and only an error about an outer element counts: what's wrong
  // inside the string itself the parser has already settled, the same way on the server and in the
  // client, and the hydration check stays the backstop for anything else. Trusted HTML inside an
  // element that refuses it altogether is left to #renderElement, and with no known parent nothing
  // can be moved, since the nodes the check refuses with no ancestors are dropped from trusted
  // HTML. The parse is shared with the one that puts the HTML in the page (see
  // Vdom.trustedHtmlParseCache).
  //
  // WARNING: must match validate_trusted_html_nesting/2 on the server.
  // Deps: [:maps.get/2]
  static #validateTrustedHtmlNesting(
    trustedHtml,
    parentTagName,
    parentModule,
    ancestors,
  ) {
    if (
      ancestors === null ||
      ancestors.length === 0 ||
      parentTagName === JSON_SCRIPT ||
      TRUSTED_HTML_REFUSED_PARENTS.has(parentTagName)
    ) {
      return;
    }

    const html = Bitstring.toDisplayText(
      Erlang_Maps["get/2"](Type.atom("html"), trustedHtml),
    );

    // A form or select as the context makes the parser drop a form start tag, or a select or input
    // one, in the HTML, which the server's parse keeps and refuses, so the check parses it with a
    // div in their place: the contexts differ in nothing else.
    const parent = ancestors[0];

    const context =
      parent.namespace === "html" &&
      (parent.tag === "form" || parent.tag === "select")
        ? {...parent, tag: "div"}
        : parent;

    $.#validateTrustedHtmlNodes(
      Vdom.parsedTrustedHtmlForAncestor(html, context),
      ancestors,
      0,
      parentModule,
    );
  }

  // Based on validate_trusted_html_nodes/4
  //
  // The ancestors are the trusted HTML's own elements the nodes sit in, as many as innerCount, in
  // front of the outer ones.
  static #validateTrustedHtmlNodes(nodes, ancestors, innerCount, module) {
    for (const node of nodes) {
      $.#validateTrustedHtmlNode(node, ancestors, innerCount, module);
    }
  }

  // Based on validate_trusted_html_node/4
  static #validateTrustedHtmlNode(node, ancestors, innerCount, module) {
    const wrappedNode = Dom.wrap(node);

    if (
      wrappedNode.nodeType === Node.TEXT_NODE ||
      wrappedNode.nodeType === Node.CDATA_SECTION_NODE
    ) {
      $.#raiseTrustedHtmlNestingError(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        Nesting.checkText(node.data, ancestors),
        "text",
        innerCount,
        ancestors,
        module,
      );

      return;
    }

    if (wrappedNode.nodeType !== Node.ELEMENT_NODE) {
      return;
    }

    const tagName = wrappedNode.localName;

    const attrs = Array.from(wrappedNode.attributes).map((attribute) => [
      attribute.name,
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      attribute.value,
    ]);

    $.#raiseTrustedHtmlNestingError(
      Nesting.checkElement(tagName, attrs, ancestors),
      `<${tagName}>`,
      innerCount,
      ancestors,
      module,
    );

    // The outer ancestors are never empty, see #validateTrustedHtmlNesting.
    const namespace = Nesting.elementNamespace(tagName, ancestors[0].context);

    const entry = {
      tag: tagName,
      namespace,
      context: Nesting.childrenContext(tagName, attrs, namespace),
      module,
    };

    const children =
      tagName === "template" && namespace === "html"
        ? node.content.childNodes
        : wrappedNode.childNodes;

    $.#validateTrustedHtmlNodes(
      children,
      [Nesting.putScopes(entry, ancestors), ...ancestors],
      innerCount + 1,
      module,
    );
  }

  // Based on raise_trusted_html_nesting_error/5
  //
  // An error about an element of the trusted HTML itself doesn't count, see
  // #validateTrustedHtmlNesting. A null index, which names no element, is only given for a
  // <plaintext>, which trusted HTML drops.
  static #raiseTrustedHtmlNestingError(
    error,
    description,
    innerCount,
    ancestors,
    module,
  ) {
    if (error !== null && error.index !== null && error.index >= innerCount) {
      Interpreter.raiseMisuseError(
        $.#nestingMessage(
          `${description} in trusted HTML`,
          module,
          ancestors,
          error,
        ),
      );
    }
  }

  // Based on validate_text_only/2
  //
  // The browser reads all that a script or a style element holds as text, so any other node in it would
  // reach the page as code. Only a tag the parser doesn't know for a script or a style can hold one, such
  // as a dynamic tag. The rendered children are what is checked, so a component that renders only text is
  // fine.
  //
  // WARNING: must match validate_text_only/2 on the server.
  static #validateTextOnly(childrenVdom, tagName) {
    const node = childrenVdom.find(
      (child) =>
        typeof child !== "string" && child.interpolatedValue === undefined,
    );

    if (node === undefined) {
      return;
    }

    let found;

    if (node.isDoctype) {
      found = "a doctype";
    } else if (node.sel === "!") {
      found = "an HTML comment";
    } else {
      found = `a <${node.sel}> element`;
    }

    Interpreter.raiseMisuseError(
      `a <${tagName}> element can only hold text, but it has ${found} inside`,
    );
  }

  // The text to show for what valueDomToBitstring() gives, with U+FFFD for each sequence that isn't
  // valid UTF-8.
  static #valueDomToText(valueDom) {
    return Bitstring.toDisplayText(Renderer.valueDomToBitstring(valueDom));
  }

  // Returns the within modifier's CSS distance (e.g. "200px", "50%") from a modifiers map, or
  // undefined when there is no within modifier, so the scroll-edge listener falls back to its
  // default within (100%).
  static #withinFromModifiers(modifiersDom) {
    if (!modifiersDom) {
      return undefined;
    }

    const within = Type.mapGet(modifiersDom, Type.atom("within"));

    return within === undefined ? undefined : Bitstring.toText(within);
  }

  // Based on write_code_children/2
  //
  // Turns the children of a script or a style element into their final text. A marker becomes the text
  // of a string literal of the language the element holds.
  //
  // An escaped value holds no "<", but it can go on with one of the literal text, as "/script>" does in
  // "<{@value}", and end the element. So the walk keeps the start of a guarded sequence the text so far
  // ends in, and a value that completes it, or that could be completed by what follows, has its first
  // character escaped. An empty value leaves the start for what comes next, so literal text that completes
  // it there, as "script>" does in "</{@value}script>", has its first character escaped too.
  //
  // Between a "<!--" and a "-->" the HTML parser pairs the script tags in a script's text, so whether the
  // literal text's own "</script>" ends the element would depend on a value there, as in
  // "<!--<script{@value}></script>-->". So in a script that holds such a value, the tags of the literal
  // text are escaped as well.
  //
  // WARNING: must match write_code_children/2 on the server.
  static #writeCodeChildren(childrenVdom, tagName) {
    const guardedChildren =
      tagName === "script" && $.#holdsValueInComment(childrenVdom)
        ? $.#escapeLiteralScriptTags(childrenVdom)
        : childrenVdom;

    let sequenceStart = "";

    const writtenChildren = guardedChildren.map((child) => {
      let text;

      if (child.interpolatedValue !== undefined) {
        const escapedText =
          tagName === "script"
            ? $.#escapeScriptText(child.interpolatedValue)
            : $.#escapeStyleText(child.interpolatedValue);

        text = $.#escapeValueContinuation(escapedText, sequenceStart, tagName);
      } else {
        text = $.#escapeLiteralContinuation(child, sequenceStart, tagName);
      }

      sequenceStart = $.#sequenceStartAfter(text, sequenceStart, tagName);

      return text;
    });

    return $.#mergeNeighbouringTextNodes(writtenChildren);
  }

  // Based on write_json_script_children/1
  //
  // Turns a JSON script's children into its final text. A marker becomes the text of a JSON string inside
  // one, and JSON text anywhere else. Only literal text opens or closes a string, so no value changes how
  // the next one is written.
  //
  // A "<" in the literal text is written as an escape, since a value could otherwise go on with it and
  // form "</script". Valid JSON has one only inside a string, where the escape reads back as it.
  //
  // A backslash the literal text leaves unpaired before a value would pair with the value's first
  // escape, and the value could end the string. A second backslash makes it a literal one.
  //
  // WARNING: must match write_json_script_children/1 on the server.
  static #writeJsonScriptChildren(childrenVdom) {
    let position = "outside";

    const writtenChildren = childrenVdom.map((child) => {
      if (typeof child === "string") {
        position = $.#jsonPositionAfter(child, position);
        return $.#escapeJsonScriptLiteralText(child);
      }

      const isAfterBackslash = position === "string_escape";

      // The value is written after the second backslash.
      if (isAfterBackslash) {
        position = "string";
      }

      if (position === "outside") {
        return $.#escapeJsonText(child.interpolatedValue);
      }

      const text = $.#escapeJsonStringText(child.interpolatedValue);

      return isAfterBackslash ? `\\${text}` : text;
    });

    return $.#mergeNeighbouringTextNodes(writtenChildren);
  }
}

const $ = Renderer;
