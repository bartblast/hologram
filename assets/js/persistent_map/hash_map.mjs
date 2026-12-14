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
// up, so 8 levels use all 32 bits. A put copies only the nodes on the key's
// path and shares every other node with the old map. The same key set gives
// the same trie whatever the insertion order.
export default class HashMap {
  static #BITS_PER_LEVEL = 4;

  static #HASH_BITS = 32;

  static EMPTY = new HashMap(new TrieNode(0, []), 0);

  constructor(root, size) {
    this.root = root;
    this.size = size;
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
        return slot.hash === hash && KeyOrder.compare(slot.key, key) === 0
          ? slot.value
          : undefined;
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

  // The index in a node's dense slots of the slot for the given bit.
  static #slotIndex(bitmap, bit) {
    return HashMap.#bitCount(bitmap & (bit - 1));
  }
}
