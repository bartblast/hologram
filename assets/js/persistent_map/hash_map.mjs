"use strict";

import FlatMap from "./flat_map.mjs";
import KeyHash from "./key_hash.mjs";
import KeyOrder from "./key_order.mjs";

// A key and its value in a trie, with the key's hash, so that splitting a slot
// never hashes the key again.
export class Leaf {
  constructor(hash, key, value) {
    this.hash = hash;
    this.key = key;
    this.value = value;
  }
}

// A 16-way trie node. Bit i of the 16-bit bitmap says whether the node has a
// slot for hash nibble i, and the slots are stored densely in bit order. A
// slot is a Leaf, a TrieNode one level down, or, in a level 7 node only, a
// CollisionNode.
export class TrieNode {
  constructor(bitmap, slots) {
    this.bitmap = bitmap;
    this.slots = slots;
  }
}

// Keys whose 32-bit hashes are all equal, sorted by KeyOrder, with their values
// in parallel.
export class CollisionNode {
  constructor(hash, keys, values) {
    this.hash = hash;
    this.keys = keys;
    this.values = values;
  }
}

// A persistent map in the BEAM's hash trie layout, for maps of more than 32
// keys. Each level takes the next 4 bits of the key's hash, from the low bits
// up, so 8 levels use all 32 bits. A put or a delete copies only the nodes on
// the key's path and shares every other node with the old map. The same key
// set gives the same trie whatever the order of puts and deletes that built
// it: a delete leaves the trie a fresh build of the remaining keys would give.
//
// It iterates in trie walk order: depth first, a node's slots in bitmap order
// (hash nibbles from the low bits up), and a collision node's keys in their
// KeyOrder. So the same keys always come out in the same order within one page
// load, but atoms are numbered by first use in the running client and hashed by
// those numbers, so for keys holding atoms the order can differ between page
// loads. Above 32 keys it never matches the BEAM's order.
export default class HashMap {
  static #BITS_PER_LEVEL = 4;

  static #HASH_BITS = 32;

  // One bucket for each value of the hash's two lowest nibbles.
  static BUCKET_COUNT = 256;

  static EMPTY = new HashMap(new TrieNode(0, []), 0);

  constructor(root, size) {
    this.root = root;
    this.size = size;
  }

  // Returns the values, in iteration order, whose key's hash has index >>> 4 as
  // its lowest nibble and index & 0xf as the next one. So the buckets from 0 to
  // BUCKET_COUNT - 1 put together give the iteration order of the whole map.
  static bucketValues(map, index) {
    const rootSlot = HashMap.#slotForNibble(map.root, index >>> 4);
    const nibble = index & 0xf;
    let slot = null;

    if (rootSlot instanceof TrieNode) {
      slot = HashMap.#slotForNibble(rootSlot, nibble);
    } else if (
      rootSlot !== null &&
      HashMap.#bit(rootSlot.hash, HashMap.#BITS_PER_LEVEL) === 1 << nibble
    ) {
      slot = rootSlot;
    }

    const values = [];

    if (slot !== null) {
      const node = new TrieNode(1 << nibble, [slot]);
      HashMap.#walk(node, values, 0, (_key, value) => value);
    }

    return values;
  }

  // Deleting a missing key returns the same map. The hash parameter works as in
  // get.
  static delete(map, key, hash = KeyHash.hash(key)) {
    const root = HashMap.#deleteFromNode(map.root, 0, hash, key);

    if (root === map.root) {
      return map;
    }

    if (map.size === 1) {
      return HashMap.EMPTY;
    }

    return new HashMap(root, map.size - 1);
  }

  // Returns new [key, value] pairs in iteration order.
  static entries(map) {
    return HashMap.#walkAll(map, (key, value) => [key, value]);
  }

  // Returns the [key, value] pair that comes first in iteration order, or null
  // for an empty map.
  static first(map) {
    return map.size === 0 ? null : HashMap.#firstInSlot(map.root);
  }

  // Builds a trie from the parallel key and value arrays of a full flat map.
  static fromEntries(keys, values) {
    let map = HashMap.EMPTY;

    for (let i = 0; i < keys.length; ++i) {
      map = HashMap.put(map, keys[i], values[i]);
    }

    return map;
  }

  // The hash parameter lets tests force hash collisions. It must be an unsigned
  // 32-bit integer, as KeyHash.hash returns, since leaves compare hashes with
  // ===.
  static get(map, key, hash = KeyHash.hash(key)) {
    let node = map.root;
    let shift = 0;

    while (true) {
      const bit = HashMap.#bit(hash, shift);

      if ((node.bitmap & bit) === 0) {
        return undefined;
      }

      const slot = node.slots[HashMap.#slotIndex(node.bitmap, bit)];

      if (slot instanceof TrieNode) {
        node = slot;
        shift += HashMap.#BITS_PER_LEVEL;
      } else if (slot instanceof Leaf) {
        if (slot.hash !== hash || KeyOrder.compare(slot.key, key) !== 0) {
          return undefined;
        }

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        return slot.value;
      } else {
        // A collision node is only reached when all 32 bits of the hash match.
        const index = FlatMap.indexOf(slot, key);

        return index >= 0 ? slot.values[index] : undefined;
      }
    }
  }

  static has(map, key, hash = KeyHash.hash(key)) {
    return HashMap.get(map, key, hash) !== undefined;
  }

  static keys(map) {
    return HashMap.#walkAll(map, (key) => key);
  }

  // Returns the first [key, value] pair after the key's place in iteration
  // order, or null when there is none. The key doesn't have to be in the map, as
  // its hash and KeyOrder alone give its place. The hash parameter works as in
  // get.
  static next(map, key, hash = KeyHash.hash(key)) {
    return HashMap.#nextInNode(map.root, 0, hash, key);
  }

  // Replacing the value of a stored key keeps the size, a new key adds one.
  // Giving a stored key the value object it already holds returns the same map.
  static put(map, key, value, hash = KeyHash.hash(key)) {
    const result = {added: false};
    const root = HashMap.#putInNode(map.root, 0, hash, key, value, result);

    if (root === map.root) {
      return map;
    }

    return new HashMap(root, result.added ? map.size + 1 : map.size);
  }

  static size(map) {
    return map.size;
  }

  // Moves the entries of a trie of at most 32 keys to a flat map, with the keys
  // sorted by KeyOrder.
  static toFlatMap(map) {
    const entries = HashMap.entries(map);

    entries.sort((entryA, entryB) => KeyOrder.compare(entryA[0], entryB[0]));

    const keys = new Array(entries.length);
    const values = new Array(entries.length);

    for (let i = 0; i < entries.length; ++i) {
      keys[i] = entries[i][0];
      values[i] = entries[i][1];
    }

    return new FlatMap(keys, values);
  }

  static #bit(hash, shift) {
    return 1 << ((hash >>> shift) & 0xf);
  }

  static #bitCount(bitmap) {
    let count = 0;

    while (bitmap !== 0) {
      bitmap &= bitmap - 1;
      ++count;
    }

    return count;
  }

  // Compares two hashes by their place in iteration order: by the lowest nibble
  // they differ in. Returns 0 when they're equal.
  static #compareHashes(hashA, hashB) {
    const difference = hashA ^ hashB;

    if (difference === 0) {
      return 0;
    }

    const lowestBitIndex = 31 - Math.clz32(difference & -difference);
    const shift = lowestBitIndex - (lowestBitIndex % HashMap.#BITS_PER_LEVEL);

    return HashMap.#bit(hashA, shift) < HashMap.#bit(hashB, shift) ? -1 : 1;
  }

  // Returns the node itself when it doesn't have the key, and a leaf when the
  // node is left with one key.
  static #deleteFromCollisionNode(node, key) {
    const index = FlatMap.indexOf(node, key);

    if (index < 0) {
      return node;
    }

    if (node.keys.length === 2) {
      const otherIndex = 1 - index;

      return new Leaf(
        node.hash,
        node.keys[otherIndex],
        node.values[otherIndex],
      );
    }

    return new CollisionNode(
      node.hash,
      HashMap.#removeAt(node.keys, index),
      HashMap.#removeAt(node.values, index),
    );
  }

  // Returns the node itself when the key isn't under it, otherwise the node's
  // replacement: a TrieNode, or a Leaf when only one key is left under a node
  // below the root. A removed leaf's slot is dropped. A node below the root
  // holds at least 2 keys, as in a fresh build, so it never ends up empty or
  // with a lone leaf, and the root always stays a TrieNode (an empty one after
  // the last key goes, which delete swaps for EMPTY).
  static #deleteFromNode(node, shift, hash, key) {
    const bit = HashMap.#bit(hash, shift);

    if ((node.bitmap & bit) === 0) {
      return node;
    }

    const index = HashMap.#slotIndex(node.bitmap, bit);
    const slot = node.slots[index];
    let newSlot;

    if (slot instanceof TrieNode) {
      newSlot = HashMap.#deleteFromNode(
        slot,
        shift + HashMap.#BITS_PER_LEVEL,
        hash,
        key,
      );
    } else if (slot instanceof Leaf) {
      newSlot =
        slot.hash === hash && KeyOrder.compare(slot.key, key) === 0
          ? null
          : slot;
    } else {
      newSlot = HashMap.#deleteFromCollisionNode(slot, key);
    }

    if (newSlot === slot) {
      return node;
    }

    if (shift > 0) {
      if (
        newSlot === null &&
        node.slots.length === 2 &&
        node.slots[1 - index] instanceof Leaf
      ) {
        return node.slots[1 - index];
      }

      if (newSlot instanceof Leaf && node.slots.length === 1) {
        return newSlot;
      }
    }

    if (newSlot === null) {
      return new TrieNode(
        node.bitmap & ~bit,
        HashMap.#removeAt(node.slots, index),
      );
    }

    const slots = node.slots.slice();
    slots[index] = newSlot;

    return new TrieNode(node.bitmap, slots);
  }

  // The slot can't be an empty root.
  static #firstInSlot(slot) {
    while (slot instanceof TrieNode) {
      slot = slot.slots[0];
    }

    return slot instanceof Leaf
      ? // eslint-disable-next-line hologram/no-term-field-access -- not a term
        [slot.key, slot.value]
      : [slot.keys[0], slot.values[0]];
  }

  static #insertAt(array, index, item) {
    const result = new Array(array.length + 1);

    for (let i = 0; i < index; ++i) {
      result[i] = array[i];
    }

    result[index] = item;

    for (let i = index; i < array.length; ++i) {
      result[i + 1] = array[i];
    }

    return result;
  }

  // Joins two leaves that share the hash bits below the shift into one slot:
  // a collision node when all 32 bits match, otherwise a node that holds both
  // leaves, nested as deep as their next nibbles keep matching.
  static #join(leafA, leafB, shift) {
    if (shift === HashMap.#HASH_BITS) {
      const [first, second] =
        KeyOrder.compare(leafA.key, leafB.key) < 0
          ? [leafA, leafB]
          : [leafB, leafA];

      return new CollisionNode(
        leafA.hash,
        [first.key, second.key],
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        [first.value, second.value],
      );
    }

    const bitA = HashMap.#bit(leafA.hash, shift);
    const bitB = HashMap.#bit(leafB.hash, shift);

    if (bitA === bitB) {
      return new TrieNode(bitA, [
        HashMap.#join(leafA, leafB, shift + HashMap.#BITS_PER_LEVEL),
      ]);
    }

    const slots = bitA < bitB ? [leafA, leafB] : [leafB, leafA];

    return new TrieNode(bitA | bitB, slots);
  }

  // Returns the first [key, value] pair under the node after the key's place, or
  // null when there is none. The node is on the path of the key's hash.
  static #nextInNode(node, shift, hash, key) {
    const bit = HashMap.#bit(hash, shift);
    let index = HashMap.#slotIndex(node.bitmap, bit);

    if ((node.bitmap & bit) !== 0) {
      const entry = HashMap.#nextInSlot(node.slots[index], shift, hash, key);

      if (entry !== null) {
        return entry;
      }

      ++index;
    }

    return index < node.slots.length
      ? HashMap.#firstInSlot(node.slots[index])
      : null;
  }

  // The slot is the one for the key's hash in a node at the given shift.
  static #nextInSlot(slot, shift, hash, key) {
    if (slot instanceof TrieNode) {
      return HashMap.#nextInNode(
        slot,
        shift + HashMap.#BITS_PER_LEVEL,
        hash,
        key,
      );
    }

    if (slot instanceof Leaf) {
      const order =
        HashMap.#compareHashes(slot.hash, hash) ||
        KeyOrder.compare(slot.key, key);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      return order > 0 ? [slot.key, slot.value] : null;
    }

    // A collision node is only reached when all 32 bits of the hash match.
    const keyIndex = FlatMap.indexOf(slot, key);
    const index = keyIndex >= 0 ? keyIndex + 1 : -keyIndex - 1;

    return index < slot.keys.length
      ? [slot.keys[index], slot.values[index]]
      : null;
  }

  static #putInCollisionNode(node, key, value, result) {
    const index = FlatMap.indexOf(node, key);

    if (index >= 0) {
      if (node.values[index] === value) {
        return node;
      }

      const values = node.values.slice();
      values[index] = value;

      return new CollisionNode(node.hash, node.keys, values);
    }

    const insertionPoint = -index - 1;
    result.added = true;

    return new CollisionNode(
      node.hash,
      HashMap.#insertAt(node.keys, insertionPoint, key),
      HashMap.#insertAt(node.values, insertionPoint, value),
    );
  }

  // Returns the node itself when the put changes nothing under it.
  static #putInNode(node, shift, hash, key, value, result) {
    const bit = HashMap.#bit(hash, shift);
    const index = HashMap.#slotIndex(node.bitmap, bit);

    if ((node.bitmap & bit) === 0) {
      result.added = true;

      return new TrieNode(
        node.bitmap | bit,
        HashMap.#insertAt(node.slots, index, new Leaf(hash, key, value)),
      );
    }

    const slot = node.slots[index];
    let newSlot;

    if (slot instanceof TrieNode) {
      newSlot = HashMap.#putInNode(
        slot,
        shift + HashMap.#BITS_PER_LEVEL,
        hash,
        key,
        value,
        result,
      );
    } else if (slot instanceof Leaf) {
      if (slot.hash === hash && KeyOrder.compare(slot.key, key) === 0) {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        newSlot = slot.value === value ? slot : new Leaf(hash, slot.key, value);
      } else {
        result.added = true;

        newSlot = HashMap.#join(
          slot,
          new Leaf(hash, key, value),
          shift + HashMap.#BITS_PER_LEVEL,
        );
      }
    } else {
      newSlot = HashMap.#putInCollisionNode(slot, key, value, result);
    }

    // Nothing changed below this node, so the node itself stays.
    if (newSlot === slot) {
      return node;
    }

    const slots = node.slots.slice();
    slots[index] = newSlot;

    return new TrieNode(node.bitmap, slots);
  }

  static #removeAt(array, index) {
    const result = new Array(array.length - 1);

    for (let i = 0; i < index; ++i) {
      result[i] = array[i];
    }

    for (let i = index + 1; i < array.length; ++i) {
      result[i - 1] = array[i];
    }

    return result;
  }

  static values(map) {
    return HashMap.#walkAll(map, (_key, value) => value);
  }

  // Walks the trie in iteration order. visitNode(node, slotCount) gets each TrieNode and
  // CollisionNode, the root first, and what is below a node is skipped when it returns false.
  // visitLeaf(leaf, key, value) gets each leaf. A collision node has no leaves of its own, so each
  // of its keys comes with the node itself as the leaf.
  static visitNodes(map, visitNode, visitLeaf) {
    HashMap.#visitNodesFrom(map.root, visitNode, visitLeaf);
  }

  // Returns null when the node has no slot for the nibble.
  static #slotForNibble(node, nibble) {
    const bit = 1 << nibble;

    return (node.bitmap & bit) === 0
      ? null
      : node.slots[HashMap.#slotIndex(node.bitmap, bit)];
  }

  // The index in a node's dense slots of the slot for the given bit.
  static #slotIndex(bitmap, bit) {
    return HashMap.#bitCount(bitmap & (bit - 1));
  }

  static #visitNodesFrom(node, visitNode, visitLeaf) {
    if (node instanceof CollisionNode) {
      if (visitNode(node, node.keys.length) !== false) {
        for (let i = 0; i < node.keys.length; ++i) {
          visitLeaf(node, node.keys[i], node.values[i]);
        }
      }

      return;
    }

    if (visitNode(node, node.slots.length) === false) {
      return;
    }

    for (const slot of node.slots) {
      if (slot instanceof Leaf) {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        visitLeaf(slot, slot.key, slot.value);
      } else {
        HashMap.#visitNodesFrom(slot, visitNode, visitLeaf);
      }
    }
  }

  // Stores pick(key, value) for each key under the node at result[index] on,
  // in iteration order, and returns the index after the last one stored.
  static #walk(node, result, index, pick) {
    for (const slot of node.slots) {
      if (slot instanceof TrieNode) {
        index = HashMap.#walk(slot, result, index, pick);
      } else if (slot instanceof Leaf) {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        result[index++] = pick(slot.key, slot.value);
      } else {
        for (let i = 0; i < slot.keys.length; ++i) {
          result[index++] = pick(slot.keys[i], slot.values[i]);
        }
      }
    }

    return index;
  }

  static #walkAll(map, pick) {
    const result = new Array(map.size);
    HashMap.#walk(map.root, result, 0, pick);

    return result;
  }
}
