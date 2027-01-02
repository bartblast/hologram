"use strict";

// The locks that keep the changes of the client's files apart, in all the tabs of the origin. They're Web
// Locks, one for each path, so changes of different files run at the same time.
//
// A path is a list of names, from the app's folder down, like ["dir", "a.txt"], and has at least one. The
// app's folder itself has no lock, as it can't be deleted or renamed.
export default class FileLocks {
  // The most characters the name of a lock can have in Safari, which refuses a longer one.
  static #MAX_NAME_LENGTH = 1024;

  // What the name of each lock starts with.
  static #PREFIX = "hologram_files";

  // Made public to make tests easier
  // The runs of this thread that aren't done yet, in the order of their calls. Each has its claims, which
  // are the names and the modes of its locks as the later runs see them (see #locks()), and a promise
  // that resolves when it's done. A worker has its own set, as calls in different threads have no order.
  static pending = new Set();

  // Gives the same name for all the names that can lead to one file. Safari on macOS ignores case and how a
  // letter is composed, as macOS does. The locks fold both in every browser, as the only harm is that a few
  // changes wait for no reason. Either can be left out, for who knows what the device does.
  //
  // Without the lowercase "ẞ" differs from "ß", and without the NFD before the uppercase the order of the
  // combining marks can matter. No known letter needs the NFD after it, which only makes sure that the
  // result is decomposed.
  static foldName(name, {foldCase = true, foldComposition = true} = {}) {
    const decompose = (text) =>
      foldComposition ? text.normalize("NFD") : text;

    if (!foldCase) {
      return decompose(name);
    }

    return decompose(decompose(name.toLowerCase()).toUpperCase());
  }

  // Runs an operation with the locks of the paths, and gives its result:
  //
  //   - exclusive: what the operation changes, like a file that it writes or deletes
  //   - shared: what must stay as it is, like a file that it reads
  //   - create: a folder that it makes, and leaves alone when it's there
  //
  // The folders above each path are shared too, so an exclusive folder keeps out whatever runs inside it.
  //
  // The locks are taken one after another, in the order of their names, which is the same in all the tabs. So
  // whoever waits for a lock has only ones that come before it, and no two operations can wait for each
  // other. An operation must not ask for locks itself, as it could wait for its own.
  //
  // The locks alone don't keep the order of the calls. An operation that waits for its first lock hasn't
  // asked for the others yet, so a later one could get those first. So a run asks for its locks only once
  // the earlier runs of this thread that it conflicts with are done. It has no lock while it waits for them.
  //
  // Making a folder doesn't wait for earlier runs inside it, so one of those can find the folder there,
  // although it was called first.
  //
  // Safari releases the locks of a page that it keeps for the Back button, and the page's code goes on when
  // the user comes back, while another tab can have the locks. So the operation gets whileLocked(), and
  // makes each call that other tabs can see through it. It makes the call at once, or throws when the locks
  // were lost. An operation that fails after the loss runs again, with new locks. One whose last call was
  // made before the loss isn't run again when that call works, as it would make the change twice. Safari
  // applies a close() that was called before the loss before another tab gets the lock.
  static async run({create = [], exclusive = [], shared = []}, operation) {
    const {claims, locks} = $.#locks({create, exclusive, shared});

    // Nothing is awaited before the run is added, so the runs are in the order of the calls. The set is
    // kept, as a test can put another one in its place.
    const {pending} = $;
    const earlier = [];

    for (const run of pending) {
      if ($.#isConflict(locks, run.claims)) {
        earlier.push(run.done);
      }
    }

    let finish;

    const done = new Promise((resolve) => {
      finish = resolve;
    });

    const run = {claims, done};
    pending.add(run);

    try {
      await Promise.all(earlier);

      return await $.#withLocks(locks, operation);
    } finally {
      // It's also done when it failed, and the runs that wait for it go on.
      pending.delete(run);
      finish();
    }
  }

  // Tells whether a run with the locks has to wait for an earlier one with the claims.
  static #isConflict(locks, claims) {
    return locks.some(
      ([name, mode]) =>
        claims.has(name) &&
        (mode === "exclusive" || claims.get(name) === "exclusive"),
    );
  }

  // Gives the text as the name of a lock. A long one is cut in every browser. Paths that are cut to one name
  // share its lock, so the only harm is that a few changes wait for no reason. A lone surrogate, which the
  // cut can leave too, is replaced, as a browser could refuse it.
  static #lockName(text) {
    return text.slice(0, $.#MAX_NAME_LENGTH).toWellFormed();
  }

  // Gives the names and the modes of the locks, each name once, in the order they're taken. A folder comes
  // before what's in it, or has the same name when that is cut. Also gives the claims, which are the same,
  // except that a folder to create is exclusive: what's called after it can need the folder, while making it
  // waits for nothing inside.
  static #locks({create, exclusive, shared}) {
    const modes = new Map();

    const add = (name, mode) => {
      if (mode === "exclusive" || !modes.has(name)) {
        modes.set(name, mode);
      }
    };

    // Gives the name of the path's own lock.
    const addPath = (path, mode) =>
      path.reduce((parent, name, index) => {
        const lockName = $.#lockName(`${parent}/${$.foldName(name)}`);
        add(lockName, index === path.length - 1 ? mode : "shared");

        return lockName;
      }, $.#PREFIX);

    for (const path of exclusive) {
      addPath(path, "exclusive");
    }

    for (const path of shared) {
      addPath(path, "shared");
    }

    // Nothing can be in a folder that isn't there yet, so making one has to keep out only those that make,
    // change or delete the same path. With an exclusive lock on the folder, File.mkdir_p/1, which makes
    // each folder of its path, would wait for every change inside them. No path has a lock with a "/" at the
    // end of its name, unless the name is cut.
    const created = create.map((path) => addPath(path, "shared"));

    for (const name of created) {
      add($.#lockName(`${name}/`), "exclusive");
    }

    return {
      claims: new Map([
        ...modes,
        ...created.map((name) => [name, "exclusive"]),
      ]),
      locks: Array.from(modes).sort(([left], [right]) =>
        left < right ? -1 : 1,
      ),
    };
  }

  // Takes the locks one inside the other, and runs an operation once with all of them (see run()). Gives its
  // result, or that the locks were lost and the operation has to run again.
  static async #runWithLocks(locks, operation) {
    let isLost = false;
    let run = null;

    const lose = () => {
      isLost = true;
    };

    const whileLocked = async (call) => {
      if (isLost) {
        throw new Error("The locks were lost");
      }

      return call();
    };

    const next = (index) => {
      // The locks can be lost while it waits for a further one. The operation must not start then, as its
      // next run can be under way already.
      if (isLost) {
        return;
      }

      if (index === locks.length) {
        run = operation(whileLocked);

        return run.catch(() => {});
      }

      const [name, mode] = locks[index];

      return navigator.locks.request(name, {mode}, () => next(index + 1));
    };

    // It comes before the locks are released. The page's code can go on before the promises of the locks are
    // rejected. The scripts of the tests can run without a window.
    globalThis.window?.addEventListener("pagehide", lose);

    try {
      try {
        // This promise only tells when the locks are gone. The outcome is the one of the run, as its last step
        // can be done although the locks were lost after it.
        await next(0);
      } catch (error) {
        // A request that was still waiting is dropped with an AbortError too.
        if (!run && error.name !== "AbortError") {
          throw error;
        }

        // The only sign of it when the browser suspends a page without a pagehide event.
        lose();
      }

      return run ? {isLost: false, result: await run} : {isLost: true};
    } catch (error) {
      // Whatever fails after the loss can be due to it.
      if (isLost) {
        return {isLost: true};
      }

      throw error;
    } finally {
      globalThis.window?.removeEventListener("pagehide", lose);
    }
  }

  // Runs an operation with the locks, again each time they're lost before it's done (see run()).
  static async #withLocks(locks, operation) {
    // Without locks there's nothing to lose.
    if (locks.length === 0) {
      return operation((call) => call());
    }

    let outcome;

    // Each run asks for the locks after the one before it is over, or it would wait for itself.
    do {
      outcome = await $.#runWithLocks(locks, operation);
    } while (outcome.isLost);

    return outcome.result;
  }
}

const $ = FileLocks;
