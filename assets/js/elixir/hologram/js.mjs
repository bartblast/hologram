"use strict";

import {box} from "../../js_interop.mjs";

import Bitstring from "../../bitstring.mjs";
import DeepWalk, {MAX_DEPTH} from "../../deep_walk.mjs";
import Dom from "../../dom.mjs";
import ERTS from "../../erts.mjs";
import ElementRefRegistry from "../../element_ref_registry.mjs";
import HologramBoxedError from "../../errors/boxed_error.mjs";
import Identifier from "../../identifier.mjs";
import Interpreter from "../../interpreter.mjs";
import JsError from "../../errors/js_error.mjs";
import Type from "../../type.mjs";

const ELEMENT_EXPECTATION =
  "JS.element/1 takes a ref, like :search or {:message, 42}, or a native value";

// WARNING: must match ELIXIR_REFERENCE_HINT in the client renderer (renderer.mjs).
const ELIXIR_REFERENCE_HINT =
  "an element ref is an identifier, not an Elixir reference";

// Throws an error that names what was to be called when it isn't a function. The browser's own message
// names a variable of the runtime.
function assertCallable(value, name) {
  if (typeof value !== "function") {
    throw new TypeError(`${name} is not a function`);
  }
}

// Throws an error that names what JS.instanceof was to use as a class when the operator doesn't take it.
// It takes a function, or an object with a Symbol.hasInstance method, and reading that method can run
// the app's JS.
function assertClass(value, name) {
  const isClass =
    typeof value === "function" ||
    (typeof value === "object" &&
      value !== null &&
      typeof value[Symbol.hasInstance] === "function");

  if (!isClass) {
    throw new TypeError(`${name} is not a class`);
  }
}

// Throws an error that names what was to be called with new when it isn't a constructor. Not every
// function is one, like an arrow function or a method. A proxy can be called with new only when its
// target can, and the trap here answers that call, so none of the app's JS runs. Any other error, like
// a full stack, says nothing about the value.
function assertConstructor(value, name) {
  try {
    new new Proxy(value, {construct: () => ({})})();
  } catch (error) {
    if (!(error instanceof TypeError)) throw error;

    throw new TypeError(`${name} is not a constructor`);
  }
}

// Throws an error that says what can't be done with a receiver or a target that is null or undefined.
// Some browsers name a variable of the runtime in their own message.
function assertNotNullish(value, operation, step, name) {
  if (value === null || value === undefined) {
    throw new TypeError(`Cannot ${operation} ${value} (${step} '${name}')`);
  }
}

// Returns the text that names a method of a receiver or a target, which only an atom has a name for.
function methodText(term, methodName) {
  return Type.isAtom(term)
    ? `${Type.atomToString(term)}.${methodName}`
    : methodName;
}

// Returns the text that names the function or the class a port was given. A native value has no name,
// so its type stands for it.
function nameText(term, value) {
  return Type.isAtom(term)
    ? Type.atomToString(term)
    : `a value of type ${typeof value}`;
}

// Reads a global that exists. The page can define one with a getter, which can throw.
function readGlobal(name) {
  return JsError.run(() => globalThis[name]);
}

// Returns the JS value that a receiver, a target, a class or a value to look at stands for. nil is JS
// null, as in unbox().
function resolveBinding(term, callerModule) {
  if (Type.isNil(term)) return null;

  if (Type.isAtom(term)) {
    const name = Type.atomToString(term);
    const moduleProxy = Interpreter.moduleProxy(callerModule);

    if (moduleProxy.__jsBindings__.has(name)) {
      return moduleProxy.__jsBindings__.get(name);
    }

    // A name that is neither an imported binding nor a global cannot resolve, and returning
    // undefined here would surface much later as a TypeError in a minified frame that names
    // neither the module nor the binding.
    if (!(name in globalThis)) {
      Interpreter.raiseMisuseError(
        `there is no JS binding or global named "${name}" in scope in ${Interpreter.moduleExName(callerModule)} (is a js_import declaration missing, or does this browser not have it?)`,
      );
    }

    return readGlobal(name);
  }

  if (Type.isNativeValueStruct(term)) {
    return unboxNativeValue(term);
  }

  return unbox(term, callerModule);
}

// Builds the text a JS array becomes as a property key, the way Array.prototype.join(",") does,
// which goes into nested arrays by plain recursion: null and undefined give no text, and an array
// already being joined gives none, so a cycle ends. It reads an array's length once, before its
// items, as join() does. An array with its own way of becoming text, like an imported one with its
// own join(), becomes text that way.
function arrayKeyText(array) {
  const path = new Set([array]);
  const frames = [{array: array, index: 0, length: keyArrayLength(array)}];
  let text = "";

  while (frames.length > 0) {
    const frame = frames.at(-1);

    if (frame.index >= frame.length) {
      path.delete(frame.array);
      frames.pop();
      continue;
    }

    if (frame.index > 0) text += ",";

    const item = frame.array[frame.index++];

    if (isPlainKeyArray(item)) {
      if (!path.has(item)) {
        path.add(item);
        frames.push({array: item, index: 0, length: keyArrayLength(item)});
      }
    } else if (item !== null && item !== undefined) {
      // Not String(item), which gives a symbol's description where join() raises
      text += `${item}`;
    }
  }

  return text;
}

// An array's length the way join() reads it, which a proxy can give as any value: a number from 0
// to the largest safe integer, cut to a whole number.
function keyArrayLength(array) {
  const length = Math.trunc(+array.length);

  if (!(length > 0)) return 0;

  return Math.min(length, Number.MAX_SAFE_INTEGER);
}

// Whether the value is an array that becomes text through the built-in join(), which
// arrayKeyText() does in its place.
function isPlainKeyArray(value) {
  return (
    Array.isArray(value) &&
    value[Symbol.toPrimitive] === undefined &&
    value.toString === Array.prototype.toString &&
    value.join === Array.prototype.join
  );
}

// Turns an unboxed map key into the property key it stands for. An object becomes text through its
// own code, or the code of the values in it, which can throw. The other values are returned as they
// are, as no such code runs for them.
function propertyKey(value) {
  if (
    value === null ||
    (typeof value !== "object" && typeof value !== "function")
  ) {
    return value;
  }

  // The text of a nested array is built here, as the language would join it by plain recursion. For
  // the rest, a computed key converts the value exactly as Object.defineProperty() would, also to a
  // symbol.
  return JsError.run(() =>
    isPlainKeyArray(value)
      ? arrayKeyText(value)
      : Reflect.ownKeys({[value]: null})[0],
  );
}

// The terms unboxStep() goes into from the given term, or null for one it gives back whole or
// turns into a single JS value.
function unboxChildrenOf(term) {
  switch (Type.typeOf(term)) {
    case "list":
      return Type.isEmptyList(term) ? null : Type.listItems(term);

    case "map":
      return Type.isNativeValueStruct(term)
        ? null
        : Type.mapEntries(term).flat();

    case "tuple":
      return Type.tupleToArray(term);

    default:
      return null;
  }
}

// A term nested thousands of levels deep would overflow the stack in a plain recursion, so it goes
// through DeepWalk.fold().
function unbox(term, callerModule) {
  // handedOut holds the containers unboxCut() gave the result of.
  const walk = {callerModule: callerModule, handedOut: null};

  return DeepWalk.fold(
    term,
    (nested, depth, results) => unboxStep(nested, depth, results, walk),
    unboxChildrenOf,
  );
}

// Gives the result of a container MAX_DEPTH levels down. The result is the same object for each
// place the container is at, so a container found again is unboxed again: JS code that changes
// the value in one place doesn't change it in another.
function unboxCut(term, results, walk) {
  if (results === null) return DeepWalk.cut(term, results);

  walk.handedOut ??= new Set();

  if (walk.handedOut.has(term)) {
    return unbox(term, walk.callerModule);
  }

  walk.handedOut.add(term);

  return DeepWalk.cut(term, results);
}

// Makes the JS function a fun unboxes to. It's made here, not in unboxStep(), so it doesn't keep
// the walk alive, as JS code can hold on to it long after the walk is over.
//
// An error of the runtime is marked, so that it stays uncatchable once it has passed through the JS
// that called the function. Boxing the args can run the app's getters, so what it throws isn't marked.
// Unboxing the result is code of the runtime, and the few steps of it that run the app's JS give a
// boxed error, which is never marked. The report of an error is built before it leaves, as the JS gets
// the original of a JS error, which no catcher above can settle.
//
// The function works for the page and the user that the code that made it works for, whenever JS calls
// it. So a listener added on one page doesn't act on the next one.
function unboxFun(term, callerModule) {
  const origin = ERTS.scheduler?.originForSpawn() ?? null;

  // The result is unboxed here too, so a function in it gets the same origin.
  const callAndUnbox = (boxedArgs) => {
    const result = Interpreter.withNoWaitPlace(
      () => "a callback JavaScript calls",
      () => Interpreter.callAnonymousFunction(term, boxedArgs),
    );

    return unbox(result, callerModule);
  };

  return (...jsArgs) => {
    try {
      return HologramBoxedError.withReport(() => {
        const boxedArgs = jsArgs.slice(0, term.arity).map(box);

        return JsError.runRuntime(() =>
          ERTS.scheduler === null
            ? callAndUnbox(boxedArgs)
            : ERTS.scheduler.withOrigin(origin, () => callAndUnbox(boxedArgs)),
        );
      });
    } catch (error) {
      throw JsError.unwrap(error);
    }
  };
}

// Unboxes a term nested the given number of levels deep in what unbox() was given. It's the step of
// DeepWalk.fold(), so running it twice on a term must give the same JS value: an atom resolves to
// the same binding, and a fun becomes a new JS function, which is as good as the first.
function unboxStep(term, depth, results, walk) {
  switch (Type.typeOf(term)) {
    case "anonymous_function":
      return unboxFun(term, walk.callerModule);

    case "atom": {
      const name = Type.atomToString(term);

      if (name === "true") return true;
      if (name === "false") return false;
      if (name === "nil") return null;

      const moduleProxy = Interpreter.moduleProxy(walk.callerModule);

      if (moduleProxy.__jsBindings__.has(name)) {
        return moduleProxy.__jsBindings__.get(name);
      }

      return name in globalThis ? readGlobal(name) : name;
    }

    case "bitstring":
      return Bitstring.toText(term);

    case "float":
      return Type.floatToNumber(term);

    case "integer":
      return Type.numberValue(term);

    case "list":
      if (Type.isEmptyList(term)) return [];
      if (depth === MAX_DEPTH) return unboxCut(term, results, walk);

      return Array.from(Type.listItems(term), (item) =>
        unboxStep(item, depth + 1, results, walk),
      );

    case "map":
      if (Type.isNativeValueStruct(term)) {
        return unboxNativeValue(term);
      }

      if (depth === MAX_DEPTH) return unboxCut(term, results, walk);

      {
        const obj = {};

        for (const [key, value] of Type.mapEntries(term)) {
          const jsKey = Type.isAtom(key)
            ? Type.atomToString(key)
            : propertyKey(unboxStep(key, depth + 1, results, walk));

          Object.defineProperty(obj, jsKey, {
            value: unboxStep(value, depth + 1, results, walk),
            writable: true,
            enumerable: true,
            configurable: true,
          });
        }

        return obj;
      }

    case "tuple":
      if (depth === MAX_DEPTH) return unboxCut(term, results, walk);

      return Type.tupleToArray(term).map((item) =>
        unboxStep(item, depth + 1, results, walk),
      );

    default:
      return term;
  }
}

function unboxNonFiniteNumber(boxedValue) {
  switch (Type.atomToString(boxedValue)) {
    case "infinity":
      return Infinity;

    case "nan":
      return NaN;

    case "neg_infinity":
      return -Infinity;
  }
}

function unboxNativeValue(term) {
  const jsType = Type.atomToString(Type.mapGet(term, Type.atom("type")));
  const boxedValue = Type.mapGet(term, Type.atom("value"));

  switch (jsType) {
    case "bigint":
      return Type.integerToBigInt(boxedValue);

    case "function":
    case "object":
    case "symbol":
      return ERTS.nativeObjectRegistry.get(boxedValue);

    case "number":
      return unboxNonFiniteNumber(boxedValue);

    case "undefined":
      return undefined;
  }
}

// Runs JS code, given as text, as the body of a function, and boxes what it returns.
function evaluate(code) {
  const context = Interpreter.buildContext();

  return JsError.run(() =>
    box(Interpreter.evaluateJavaScriptCode(code, context)),
  );
}

// What the user's JS throws becomes a Hologram.JSError, which Elixir code can catch. JsError.run()
// goes around the steps that run that JS and around boxing, whose errors are about the value being
// boxed. Unboxing stays out of it, as it's code of the runtime except for the few steps that it
// passes to JsError.run() itself.
//
// The ports that run the user's JS build error reports at once, even when a caller catches the error.
// That JS can call back into Elixir from a listener, a callback or a promise, where an error can
// escape to the browser without passing through the caller. They're wrapped whole, as boxing and
// unboxing can run getters too.
const Elixir_Hologram_JS = {
  "call/4": (receiver, method, args, callerModule) =>
    HologramBoxedError.withoutDeferring(() => {
      const jsReceiver = resolveBinding(receiver, callerModule);
      const methodName = Type.atomToString(method);

      const jsMethod = JsError.run(() => {
        assertNotNullish(
          jsReceiver,
          "read properties of",
          "reading",
          methodName,
        );

        const value = jsReceiver[methodName];
        assertCallable(value, methodText(receiver, methodName));

        return value.bind(jsReceiver);
      });

      const jsArgs = unbox(args, callerModule);

      return JsError.run(() => box(jsMethod(...jsArgs)));
    }),

  // JS.call/2, which has no receiver. It's not call/4 with a nil receiver, as that one is JS null.
  "call_function/3": (fun, args, callerModule) =>
    HologramBoxedError.withoutDeferring(() => {
      const jsFunction = resolveBinding(fun, callerModule);

      JsError.run(() => assertCallable(jsFunction, nameText(fun, jsFunction)));

      const jsArgs = unbox(args, callerModule);

      return JsError.run(() => box(jsFunction(...jsArgs)));
    }),

  "delete/3": (receiver, property, callerModule) =>
    HologramBoxedError.withoutDeferring(() => {
      const jsReceiver = resolveBinding(receiver, callerModule);
      const jsPropertyName = Type.atomToString(property);

      JsError.run(() => {
        assertNotNullish(
          jsReceiver,
          "delete properties of",
          "deleting",
          jsPropertyName,
        );

        delete jsReceiver[jsPropertyName];
      });

      return receiver;
    }),

  "dispatch_event/5": (target, eventType, eventName, opts, callerModule) =>
    HologramBoxedError.withoutDeferring(() => {
      const jsTarget = resolveBinding(target, callerModule);
      const EventClass = resolveBinding(eventType, callerModule);
      const jsEventName = Bitstring.toText(eventName);

      JsError.run(() => {
        assertNotNullish(
          jsTarget,
          "dispatch events on",
          "dispatching",
          jsEventName,
        );

        assertConstructor(EventClass, nameText(eventType, EventClass));
      });

      const jsOpts = unbox(opts, callerModule);

      return JsError.run(() => {
        const targetView = Dom.wrap(jsTarget);
        const dispatchEvent = targetView.dispatchEvent;
        assertCallable(dispatchEvent, methodText(target, "dispatchEvent"));

        const event = new EventClass(jsEventName, jsOpts);

        return box(Reflect.apply(dispatchEvent, targetView, [event]));
      });
    }),

  // A native value is returned as it is, so code that takes a ref or an element alike can pass
  // either here. :window and :document name the window and the document, which no template
  // renders.
  "element/1": (ref) => {
    if (Type.isNativeValueStruct(ref)) {
      return ref;
    }

    if (Type.isAtom(ref) && Type.atomToString(ref) === "window") {
      return box(window);
    }

    if (Type.isAtom(ref) && Type.atomToString(ref) === "document") {
      return box(document);
    }

    const result = Identifier.check(ref);

    if (result !== null) {
      const hint = Type.isReference(ref) ? ELIXIR_REFERENCE_HINT : result.hint;

      Interpreter.raiseMisuseError(
        Identifier.message(ELEMENT_EXPECTATION, ref, hint),
      );
    }

    const element = ElementRefRegistry.get(ref);

    if (element === null) {
      Interpreter.raiseMisuseError(
        `no element is rendered under the ref ${Interpreter.inspect(ref)}${ElementRefRegistry.missingElementHint(ref)}`,
      );
    }

    return box(element);
  },

  "eval/1": (expression) =>
    HologramBoxedError.withoutDeferring(() =>
      evaluate("return (" + Bitstring.toText(expression) + ")"),
    ),

  "exec/1": (code) =>
    HologramBoxedError.withoutDeferring(() => evaluate(Bitstring.toText(code))),

  "get/3": (receiver, property, callerModule) =>
    HologramBoxedError.withoutDeferring(() => {
      const jsReceiver = resolveBinding(receiver, callerModule);
      const jsPropertyName = Type.atomToString(property);

      return JsError.run(() => {
        assertNotNullish(
          jsReceiver,
          "read properties of",
          "reading",
          jsPropertyName,
        );

        return box(jsReceiver[jsPropertyName]);
      });
    }),

  "instanceof/3": (value, className, callerModule) =>
    HologramBoxedError.withoutDeferring(() => {
      const jsValue = resolveBinding(value, callerModule);
      const jsClass = resolveBinding(className, callerModule);

      return JsError.run(() => {
        assertClass(jsClass, nameText(className, jsClass));

        return box(jsValue instanceof jsClass);
      });
    }),

  "new/3": (className, args, callerModule) =>
    HologramBoxedError.withoutDeferring(() => {
      const jsClass = resolveBinding(className, callerModule);

      JsError.run(() =>
        assertConstructor(jsClass, nameText(className, jsClass)),
      );

      const jsArgs = unbox(args, callerModule);

      return JsError.run(() => box(new jsClass(...jsArgs)));
    }),

  "set/4": (receiver, property, value, callerModule) =>
    HologramBoxedError.withoutDeferring(() => {
      const jsReceiver = resolveBinding(receiver, callerModule);
      const jsPropertyName = Type.atomToString(property);

      const jsValue = unbox(value, callerModule);

      JsError.run(() => {
        assertNotNullish(
          jsReceiver,
          "set properties of",
          "setting",
          jsPropertyName,
        );

        jsReceiver[jsPropertyName] = jsValue;
      });

      return receiver;
    }),

  "typeof/2": (value, callerModule) =>
    HologramBoxedError.withoutDeferring(() => {
      const jsValue = unbox(value, callerModule);

      return box(typeof jsValue);
    }),
};

export {resolveBinding, unbox};
export default Elixir_Hologram_JS;
