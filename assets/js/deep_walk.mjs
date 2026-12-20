"use strict";

import Type from "./type.mjs";

// The import cycle type -> deep_walk -> type is safe because no top-level code here calls Type.

// How many levels of a term a walk goes down by plain recursion. Ordinary terms never nest this
// deep, so all they pay for is passing the depth.
export const MAX_DEPTH = 100;

const TOO_DEEP = Symbol("too deep");

// Runs recursive walks over terms nested deeper than the JS stack allows.
export default class DeepWalk {
  // Returns the terms nested directly in the given term, or null for a term that can't hold any.
  // It's for walks that go into every kind of container, compiled funs included.
  static childrenOf(term) {
    switch (Type.typeOf(term)) {
      case "anonymous_function":
        return term.lambda === null ? null : term.env;

      case "list":
        return Type.isEmptyList(term) ? null : Type.listItems(term);

      case "map":
        return Type.mapEntries(term).flat();

      case "native_record":
        return Type.nativeRecordValues(term);

      case "tuple":
        return Type.tupleToArray(term);

      default:
        return null;
    }
  }

  // A step calls it at MAX_DEPTH in place of going into a container, and gets the container's
  // result.
  static cut(term, results) {
    if (results === null) throw TOO_DEEP;

    return results.get(term);
  }

  // Builds a term's result from the results of the terms nested in it. The step takes a term, its
  // depth and the results to give to cut(), and calls itself one level deeper on each nested term.
  //
  // A step must go down exactly the levels childrenOf gives, and cut exactly the terms childrenOf
  // doesn't return null for. It must be safe to run twice on the same term: the first run over a
  // term that turns out too deep is thrown away. The walk then starts again from the inside: it
  // finds the containers at every MAX_DEPTH levels and computes them innermost first, so the step
  // never goes deeper than that.
  //
  // A walk over values that can make new objects each time they're read, like ones with getters,
  // gives maxLevels: such a value can go on without end, and a term can't. The limit only catches a
  // value with one endless field per object: one with more runs out of memory before it gets that
  // deep.
  static fold(
    root,
    step,
    childrenOf = DeepWalk.childrenOf,
    maxLevels = Infinity,
  ) {
    try {
      return step(root, 0, null);
    } catch (error) {
      return DeepWalk.foldAfter(error, root, step, childrenOf, maxLevels);
    }
  }

  // Goes on with fold() after the first run of the step over the root, which the caller made
  // itself, threw the given error: a walk on a hot path saves the closures fold() takes. Rethrows
  // any error that isn't that of a term too deep.
  static foldAfter(
    error,
    root,
    step,
    childrenOf = DeepWalk.childrenOf,
    maxLevels = Infinity,
  ) {
    if (error !== TOO_DEEP) throw error;

    const results = new Map();
    const expanded = new Set();
    const stack = [root];

    while (stack.length > 0) {
      const term = stack.at(-1);

      if (results.has(term)) {
        stack.pop();
      } else if (expanded.has(term)) {
        results.set(term, step(term, 0, results));
        stack.pop();
      } else {
        expanded.add(term);

        // The expanded terms with no result yet are nested in one another
        if ((expanded.size - results.size) * MAX_DEPTH > maxLevels) {
          throw new RangeError("value is nested too deeply");
        }

        DeepWalk.#pushCuts(term, 0, {
          childrenOf,
          expanded,
          path: new Set(),
          results,
          seen: new Map(),
          stack,
        });
      }
    }

    return results.get(root);
  }

  // Pushes the containers MAX_DEPTH levels below the term that have no result yet. One that is
  // expanded but has no result is waiting for this very term, so it contains itself. The path
  // finds shorter cycles at once, without following them in every combination. A term already
  // seen at the same depth is skipped before its nested terms are listed, as it was already
  // searched from there: a term that holds the same term in many places would otherwise be
  // searched, and pushed, once per path to it. Only containers go on the path and in the record.
  static #pushCuts(term, depth, walk) {
    if (walk.path.has(term)) throw new TypeError("cyclic value");

    let depths = walk.seen.get(term);
    if (depths !== undefined && depths.has(depth)) return;

    const children = walk.childrenOf(term);
    if (children === null) return;

    if (depths === undefined) {
      depths = new Set();
      walk.seen.set(term, depths);
    }

    depths.add(depth);

    if (depth === MAX_DEPTH) {
      if (!walk.results.has(term)) {
        if (walk.expanded.has(term)) throw new TypeError("cyclic value");
        walk.stack.push(term);
      }

      return;
    }

    walk.path.add(term);

    for (const child of children) {
      DeepWalk.#pushCuts(child, depth + 1, walk);
    }

    walk.path.delete(term);
  }
}
