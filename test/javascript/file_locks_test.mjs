"use strict";

import {
  assert,
  callFromAnotherTab,
  defineRuntimeGlobals,
  installOpfs,
  sinon,
} from "./support/helpers.mjs";

import FileLocks from "../../assets/js/file_locks.mjs";

defineRuntimeGlobals();

describe("FileLocks", () => {
  let events, opfs, originalLocks, originalStorage;

  const restore = (name, original) =>
    original
      ? Object.defineProperty(navigator, name, original)
      : delete navigator[name];

  const setLocks = (locks) =>
    Object.defineProperty(navigator, "locks", {
      configurable: true,
      value: locks,
    });

  // Gives the requests made so far, as names and modes.
  const requests = () =>
    events
      .filter(([event]) => event === "request")
      .map(([_event, name, mode]) => [name, mode]);

  // Gives the requests for the paths.
  const requestsFor = async (paths) => {
    events = [];
    await FileLocks.run(paths, async () => {});

    return requests();
  };

  // Gives the name of the lock of a file in the app's folder.
  const lockName = async (name) => {
    const [[lock]] = await requestsFor({exclusive: [[name]]});

    return lock;
  };

  // Time for the runs to get as far as they can.
  const settle = () => new Promise((resolve) => setTimeout(resolve));

  // Starts a run whose operation goes on until the test finishes it.
  const start = (paths) => {
    const {promise, resolve} = Promise.withResolvers();
    const run = {isStarted: false};

    run.result = FileLocks.run(paths, () => {
      run.isStarted = true;

      return promise;
    });

    run.finish = () => {
      resolve();

      return run.result;
    };

    return run;
  };

  // Does the same as start(), in another tab.
  const startInAnotherTab = (paths) => callFromAnotherTab(() => start(paths));

  // Checks that the second run starts only once the first one is done. In one tab, it hasn't even asked for
  // a lock until then.
  const assertWaits = async (paths_1, paths_2, startSecond) => {
    const requests_1 = await requestsFor(paths_1);
    events = [];

    const run_1 = start(paths_1);
    const run_2 = startSecond(paths_2);
    await settle();

    assert.isTrue(run_1.isStarted);
    assert.isFalse(run_2.isStarted);

    if (startSecond === start) {
      assert.deepStrictEqual(requests(), requests_1);
    }

    await run_1.finish();
    await settle();

    assert.isTrue(run_2.isStarted);

    await run_2.finish();
  };

  // Checks that the two runs are under way at the same time.
  const assertTogether = async (paths_1, paths_2, startSecond) => {
    const run_1 = start(paths_1);
    const run_2 = startSecond(paths_2);
    await settle();

    assert.isTrue(run_1.isStarted);
    assert.isTrue(run_2.isStarted);

    await Promise.all([run_1.finish(), run_2.finish()]);
  };

  beforeEach(() => {
    originalLocks = Object.getOwnPropertyDescriptor(navigator, "locks");
    originalStorage = Object.getOwnPropertyDescriptor(navigator, "storage");

    FileLocks.pending = new Set();
    opfs = installOpfs({droppableLocks: true});
    events = [];

    const {locks} = navigator;

    setLocks({
      request: async (name, {mode}, callback) => {
        events.push(["request", name, mode]);

        try {
          return await locks.request(name, {mode}, (lock) => {
            events.push(["get", name]);

            return callback(lock);
          });
        } finally {
          events.push(["release", name]);
        }
      },
    });
  });

  afterEach(() => {
    restore("locks", originalLocks);
    restore("storage", originalStorage);
  });

  describe("foldName()", () => {
    const UPPER = "\u00C9";
    const LOWER = "\u00E9";
    const UPPER_DECOMPOSED = "E\u0301";
    const LOWER_DECOMPOSED = "e\u0301";

    const mixes = [
      [
        "case and composition by default",
        undefined,
        [[UPPER, LOWER, UPPER_DECOMPOSED, LOWER_DECOMPOSED]],
      ],
      [
        "case only",
        {foldComposition: false},
        [
          [UPPER, LOWER],
          [UPPER_DECOMPOSED, LOWER_DECOMPOSED],
        ],
      ],
      [
        "composition only",
        {foldCase: false},
        [
          [UPPER, UPPER_DECOMPOSED],
          [LOWER, LOWER_DECOMPOSED],
        ],
      ],
      [
        "nothing",
        {foldCase: false, foldComposition: false},
        [[UPPER], [LOWER], [UPPER_DECOMPOSED], [LOWER_DECOMPOSED]],
      ],
    ];

    for (const [label, opts, groups] of mixes) {
      it(`folds ${label}`, () => {
        const folded = groups.map(
          (names) =>
            new Set(names.map((name) => FileLocks.foldName(name, opts))),
        );

        // One name for each group, and no two groups with the same one.
        assert.isTrue(folded.every((names) => names.size === 1));

        assert.equal(
          new Set(folded.flatMap((names) => [...names])).size,
          groups.length,
        );
      });
    }

    it("leaves a name as it is when nothing is folded", () => {
      const name = "aB\u00E9e\u0301\u00DF";

      assert.equal(
        FileLocks.foldName(name, {foldCase: false, foldComposition: false}),
        name,
      );
    });
  });

  describe("requests", () => {
    it("asks for each lock while it has the ones before it", async () => {
      await FileLocks.run({exclusive: [["dir", "a.txt"]]}, async () => {
        events.push(["run"]);
      });

      assert.deepStrictEqual(events, [
        ["request", "hologram_files/DIR", "shared"],
        ["get", "hologram_files/DIR"],
        ["request", "hologram_files/DIR/A.TXT", "exclusive"],
        ["get", "hologram_files/DIR/A.TXT"],
        ["run"],
        ["release", "hologram_files/DIR/A.TXT"],
        ["release", "hologram_files/DIR"],
      ]);
    });

    const cases = [
      [
        "an exclusive path",
        {exclusive: [["a.txt"]]},
        [["hologram_files/A.TXT", "exclusive"]],
      ],
      [
        "a shared path",
        {shared: [["dir", "a.txt"]]},
        [
          ["hologram_files/DIR", "shared"],
          ["hologram_files/DIR/A.TXT", "shared"],
        ],
      ],
      [
        "a path to create",
        {create: [["dir", "sub"]]},
        [
          ["hologram_files/DIR", "shared"],
          ["hologram_files/DIR/SUB", "shared"],
          ["hologram_files/DIR/SUB/", "exclusive"],
        ],
      ],
      [
        "two paths with a common folder, sorted",
        {
          exclusive: [
            ["dir", "sub", "b.txt"],
            ["dir", "a.txt"],
          ],
        },
        [
          ["hologram_files/DIR", "shared"],
          ["hologram_files/DIR/A.TXT", "exclusive"],
          ["hologram_files/DIR/SUB", "shared"],
          ["hologram_files/DIR/SUB/B.TXT", "exclusive"],
        ],
      ],
      [
        "paths of different kinds, sorted",
        {create: [["a"]], exclusive: [["c"]], shared: [["b"]]},
        [
          ["hologram_files/A", "shared"],
          ["hologram_files/A/", "exclusive"],
          ["hologram_files/B", "shared"],
          ["hologram_files/C", "exclusive"],
        ],
      ],
      [
        "a path both exclusive and shared",
        {exclusive: [["a.txt"]], shared: [["a.txt"]]},
        [["hologram_files/A.TXT", "exclusive"]],
      ],
      [
        "a path both exclusive and to create",
        {create: [["dir"]], exclusive: [["dir"]]},
        [
          ["hologram_files/DIR", "exclusive"],
          ["hologram_files/DIR/", "exclusive"],
        ],
      ],
      [
        "two paths that fold to one",
        {exclusive: [["A.txt"], ["a.txt"]]},
        [["hologram_files/A.TXT", "exclusive"]],
      ],
      [
        "an exclusive path and one inside it",
        {exclusive: [["dir"], ["dir", "a.txt"]]},
        [
          ["hologram_files/DIR", "exclusive"],
          ["hologram_files/DIR/A.TXT", "exclusive"],
        ],
      ],
      [
        "an exclusive path after one inside it",
        {exclusive: [["dir", "a.txt"], ["dir"]]},
        [
          ["hologram_files/DIR", "exclusive"],
          ["hologram_files/DIR/A.TXT", "exclusive"],
        ],
      ],
    ];

    for (const [label, paths, expected] of cases) {
      it(label, async () => {
        assert.deepStrictEqual(await requestsFor(paths), expected);
      });
    }

    it("no paths", async () => {
      assert.equal(await FileLocks.run({}, async () => "result"), "result");
      assert.deepStrictEqual(events, []);
    });

    it("no paths, in a browser without locks", async () => {
      setLocks(undefined);

      assert.equal(await FileLocks.run({}, async () => "result"), "result");
    });
  });

  describe("names", () => {
    const same = [
      ["upper and lower case", ["A", "a"]],
      ["composed and decomposed letters", ["\u00E9", "e\u0301", "E\u0301"]],
      ["sharp s", ["\u00DF", "ss", "\u1E9E"]],
      ["a ligature", ["\uFB01", "fi"]],
      ["the two small sigmas", ["\u03C2", "\u03C3"]],
      ["the Kelvin sign", ["\u212A", "k"]],
      ["the capital I with a dot", ["\u0130", "i\u0307"]],
      [
        "combining marks in another order",
        ["\u03B1\u0345\u0301", "\u03B1\u0301\u0345"],
      ],
    ];

    for (const [label, names] of same) {
      it(`one lock for ${label}`, async () => {
        const locks = [];

        for (const name of names) {
          locks.push(await lockName(name));
        }

        assert.equal(new Set(locks).size, 1);
      });
    }

    it("a lock for each of two different letters", async () => {
      assert.notEqual(await lockName("a"), await lockName("b"));
    });

    it("a lock for each of a letter with an accent and without", async () => {
      assert.notEqual(await lockName("a"), await lockName("\u00E1"));
    });

    it("replaces a lone surrogate", async () => {
      assert.equal(await lockName("a\uD800"), "hologram_files/A\uFFFD");
    });

    describe("longer than Safari takes", () => {
      // A folder whose own name is cut, and the longest one whose isn't.
      const deepPath = Array(20).fill("a".repeat(100));
      const longestName = "a".repeat(1024 - "hologram_files/".length);

      for (const [label, paths] of [
        ["a path to change", {exclusive: [[...deepPath, "b.txt"]]}],
        ["a path to share", {shared: [[...deepPath, "b.txt"]]}],
        ["a folder to create", {create: [deepPath]}],
        ["a folder to create, for its second lock", {create: [[longestName]]}],
      ]) {
        it(`are cut, ${label}`, async () => {
          const names = (await requestsFor(paths)).map(([name]) => name);

          assert.equal(Math.max(...names.map(({length}) => length)), 1024);
          assert.equal(new Set(names).size, names.length);
        });
      }

      it("keep the stronger mode when they're cut to one", async () => {
        const [name, mode] = (
          await requestsFor({exclusive: [[...deepPath, "b.txt"]]})
        ).at(-1);

        assert.equal(name.length, 1024);
        assert.equal(mode, "exclusive");
      });

      it("are well-formed when the cut splits a character", async () => {
        const name = await lockName(`${longestName.slice(1)}\u{1F600}`);

        assert.equal(name.length, 1024);
        assert.isTrue(name.endsWith("A\uFFFD"));
      });

      for (const [label, startSecond] of [
        ["one tab", start],
        ["two tabs", startInAnotherTab],
      ]) {
        it(`changes of two files whose names are cut to one wait for each other, in ${label}`, () =>
          assertWaits(
            {exclusive: [[...deepPath, "b.txt"]]},
            {exclusive: [[...deepPath, "c.txt"]]},
            startSecond,
          ));
      }
    });
  });

  describe("runs at the same time", () => {
    const together = [
      [
        "changes of different files",
        {exclusive: [["a.txt"]]},
        {exclusive: [["b.txt"]]},
      ],
      [
        "changes of different files in one folder",
        {exclusive: [["dir", "a.txt"]]},
        {exclusive: [["dir", "b.txt"]]},
      ],
      [
        "operations that share a path",
        {shared: [["dir", "a.txt"]]},
        {shared: [["dir", "a.txt"]]},
      ],
      [
        "making a folder and a change inside it that runs",
        {exclusive: [["dir", "a.txt"]]},
        {create: [["dir"]]},
      ],
    ];

    for (const [label, paths_1, paths_2] of together) {
      it(`${label}, in one tab`, () => assertTogether(paths_1, paths_2, start));

      it(`${label}, in two tabs`, () =>
        assertTogether(paths_1, paths_2, startInAnotherTab));
    }

    // In one tab these wait, as they can need the folder (see "order within a tab")
    const togetherInTwoTabs = [
      [
        "a change inside a folder and making the folder",
        {create: [["dir"]]},
        {exclusive: [["dir", "a.txt"]]},
      ],
      [
        "making a folder and another one inside it",
        {create: [["dir"]]},
        {create: [["dir", "sub"]]},
      ],
    ];

    for (const [label, paths_1, paths_2] of togetherInTwoTabs) {
      it(`${label}, in two tabs`, () =>
        assertTogether(paths_1, paths_2, startInAnotherTab));
    }
  });

  describe("waits", () => {
    const waiting = [
      [
        "a change for one of the same file",
        {exclusive: [["a.txt"]]},
        {exclusive: [["a.txt"]]},
      ],
      [
        "a change for a read of the file",
        {shared: [["a.txt"]]},
        {exclusive: [["a.txt"]]},
      ],
      [
        "a read for a change of the file",
        {exclusive: [["a.txt"]]},
        {shared: [["a.txt"]]},
      ],
      [
        "a change of a folder for one deep inside it",
        {exclusive: [["dir", "sub", "a.txt"]]},
        {exclusive: [["dir"]]},
      ],
      [
        "a change deep inside a folder for one of the folder",
        {exclusive: [["dir"]]},
        {exclusive: [["dir", "sub", "a.txt"]]},
      ],
      [
        "making a folder for making the same one",
        {create: [["dir"]]},
        {create: [["dir"]]},
      ],
      [
        "making a folder for a change of the same path",
        {exclusive: [["dir"]]},
        {create: [["dir"]]},
      ],
      [
        "a change for making a folder at the same path",
        {create: [["dir"]]},
        {exclusive: [["dir"]]},
      ],
      [
        "making a folder for a change of the one above",
        {exclusive: [["dir"]]},
        {create: [["dir", "sub"]]},
      ],
      [
        "a change of a folder for making one inside it",
        {create: [["dir", "sub"]]},
        {exclusive: [["dir"]]},
      ],
    ];

    for (const [label, paths_1, paths_2] of waiting) {
      it(`${label}, in one tab`, () => assertWaits(paths_1, paths_2, start));

      it(`${label}, in two tabs`, () =>
        assertWaits(paths_1, paths_2, startInAnotherTab));
    }
  });

  describe("order within a tab", () => {
    it("runs the changes of a path in the order of the calls", async () => {
      const order = [];

      await Promise.all(
        [1, 2, 3].map((number) =>
          FileLocks.run({exclusive: [["a.txt"]]}, async () => {
            await settle();
            order.push(number);
          }),
        ),
      );

      assert.deepStrictEqual(order, [1, 2, 3]);
    });

    it("doesn't let a later run overtake one that waits for its first lock", async () => {
      const other = startInAnotherTab({exclusive: [["a.txt"]]});
      await settle();

      const run_1 = start({exclusive: [["a.txt"], ["b.txt"]]});
      const run_2 = start({exclusive: [["b.txt"]]});
      await settle();

      assert.isFalse(run_1.isStarted);
      assert.isFalse(run_2.isStarted);

      await other.finish();
      await settle();

      assert.isTrue(run_1.isStarted);
      assert.isFalse(run_2.isStarted);

      await run_1.finish();
      await settle();

      assert.isTrue(run_2.isStarted);

      await run_2.finish();
    });

    it("starts a run that conflicts with nothing while earlier ones wait", async () => {
      const run_1 = start({exclusive: [["a.txt"]]});
      const run_2 = start({exclusive: [["a.txt"]]});
      const run_3 = start({exclusive: [["b.txt"]]});
      await settle();

      assert.isFalse(run_2.isStarted);
      assert.isTrue(run_3.isStarted);

      await Promise.all([run_1.finish(), run_2.finish(), run_3.finish()]);
    });

    it("waits for the making of a folder before a change inside it", () =>
      assertWaits({create: [["dir"]]}, {exclusive: [["dir", "a.txt"]]}, start));

    it("waits for the making of a folder before making one inside it", () =>
      assertWaits({create: [["dir"]]}, {create: [["dir", "sub"]]}, start));

    it("asks for no lock while it waits for an earlier run", async () => {
      const run_1 = start({exclusive: [["b.txt"]]});
      await settle();
      events = [];

      const run_2 = start({exclusive: [["a.txt"], ["b.txt"]]});
      await settle();

      assert.deepStrictEqual(requests(), []);

      await run_1.finish();
      await run_2.finish();

      assert.deepStrictEqual(requests(), [
        ["hologram_files/A.TXT", "exclusive"],
        ["hologram_files/B.TXT", "exclusive"],
      ]);
    });

    it("starts a run after an earlier one that failed", async () => {
      const error = new Error("failed");

      const [caught, result] = await Promise.all([
        FileLocks.run({exclusive: [["a.txt"]]}, async () => {
          throw error;
        }).catch((reason) => reason),
        FileLocks.run({exclusive: [["a.txt"]]}, async () => "next"),
      ]);

      assert.equal(caught, error);
      assert.equal(result, "next");
    });

    it("forgets the runs that are done, failed ones too", async () => {
      const {pending} = FileLocks;

      const run_1 = start({exclusive: [["a.txt"]]});

      const run_2 = FileLocks.run({exclusive: [["b.txt"]]}, async () => {
        throw new Error("failed");
      }).catch(() => {});

      assert.equal(pending.size, 2);

      // They leave the set they were added to, whichever one is there when they're done
      FileLocks.pending = new Set();
      await Promise.all([run_1.finish(), run_2]);

      assert.equal(pending.size, 0);
    });
  });

  it("finishes two changes of the same paths in opposite roles", async () => {
    const results = await Promise.all([
      FileLocks.run({exclusive: [["a"]], shared: [["b"]]}, async () => 1),
      callFromAnotherTab(() =>
        FileLocks.run({exclusive: [["b"]], shared: [["a"]]}, async () => 2),
      ),
    ]);

    assert.deepStrictEqual(results, [1, 2]);
  });

  describe("outcome", () => {
    const paths = {exclusive: [["dir", "a.txt"]]};

    it("gives the result of the operation", async () => {
      assert.equal(await FileLocks.run(paths, async () => "result"), "result");
    });

    it("gives the error of the operation, and releases the locks", async () => {
      const error = new Error("failed");

      const caught = await FileLocks.run(paths, async () => {
        throw error;
      }).catch((reason) => reason);

      assert.equal(caught, error);

      // It needs both locks, the one of the folder too
      assert.equal(
        await FileLocks.run(
          {exclusive: [["dir"], ["dir", "a.txt"]]},
          async () => "next",
        ),
        "next",
      );
    });

    it("gives the error of a request, and releases the locks", async () => {
      const {locks} = navigator;
      const error = new DOMException("", "SecurityError");
      let isRun = false;

      setLocks({
        request: (name, ...args) =>
          name === "hologram_files/DIR/A.TXT"
            ? Promise.reject(error)
            : locks.request(name, ...args),
      });

      const caught = await FileLocks.run(paths, async () => {
        isRun = true;
      }).catch((reason) => reason);

      assert.equal(caught, error);
      assert.isFalse(isRun);

      assert.equal(
        await FileLocks.run({exclusive: [["dir"]]}, async () => "next"),
        "next",
      );
    });
  });

  describe("lost locks", () => {
    const paths = {exclusive: [["dir", "a.txt"]]};

    const hidePage = () => window.dispatchEvent(new window.Event("pagehide"));

    // Does what Safari does when the user leaves the page and it keeps the page for the Back button.
    const leave = () => {
      hidePage();
      opfs.dropLocks();
    };

    const losses = [
      ["with a pagehide event", leave],
      ["without one", () => opfs.dropLocks()],
    ];

    // Starts a run whose operation waits for the test each time it runs, and then makes its change.
    const startChange = (paths) => {
      const change = {count: 0, isOverlapping: false, runs: []};
      let activeCount = 0;

      change.result = FileLocks.run(paths, async (whileLocked) => {
        const {promise, resolve} = Promise.withResolvers();
        change.runs.push({goOn: resolve});

        activeCount += 1;
        change.isOverlapping ||= activeCount > 1;

        try {
          await promise;

          return await whileLocked(() => {
            change.count += 1;

            return "changed";
          });
        } finally {
          activeCount -= 1;
        }
      });

      return change;
    };

    // Checks that the operation runs for the given time now, and makes its change, for the only time.
    const assertChanges = async (change, runCount) => {
      await settle();
      assert.equal(change.runs.length, runCount);

      change.runs.at(-1).goOn();

      assert.equal(await change.result, "changed");
      assert.equal(change.runs.length, runCount);
      assert.equal(change.count, 1);
      assert.isFalse(change.isOverlapping);
    };

    // Takes a lock as another tab would, until the test releases it.
    const hold = async (name) => {
      const {promise, resolve} = Promise.withResolvers();
      navigator.locks
        .request(name, {mode: "exclusive"}, () => promise)
        .catch(() => {});
      await settle();
      events = [];

      return resolve;
    };

    for (const [label, lose] of losses) {
      it(`runs again when they're lost while the operation runs, ${label}`, async () => {
        const change = startChange(paths);
        await settle();
        lose();
        await settle();

        // The next run waits until this one is over
        assert.equal(change.runs.length, 1);

        change.runs[0].goOn();

        await assertChanges(change, 2);
      });

      for (const [lockLabel, name, expected] of [
        [
          "the first lock",
          "hologram_files/DIR",
          [["hologram_files/DIR", "shared"]],
        ],
        [
          "a later lock",
          "hologram_files/DIR/A.TXT",
          [
            ["hologram_files/DIR", "shared"],
            ["hologram_files/DIR/A.TXT", "exclusive"],
          ],
        ],
      ]) {
        it(`asks again when they're lost while it waits for ${lockLabel}, ${label}`, async () => {
          const release = await hold(name);
          const change = startChange(paths);
          await settle();

          assert.deepStrictEqual(requests(), expected);
          assert.equal(change.runs.length, 0);

          events = [];
          lose();
          release();
          await assertChanges(change, 1);

          assert.deepStrictEqual(requests(), [
            ["hologram_files/DIR", "shared"],
            ["hologram_files/DIR/A.TXT", "exclusive"],
          ]);
        });
      }

      it(`starts the operation once when they're lost between two locks, ${label}`, async () => {
        const {locks} = navigator;
        const {promise, resolve: release} = Promise.withResolvers();
        let isLost = false;

        setLocks({
          request: (name, opts, callback) =>
            locks.request(name, opts, (lock) => {
              if (!isLost) {
                isLost = true;
                lose();

                // Another tab gets the later lock, so what the first run may still ask for has to wait
                locks.request(
                  "hologram_files/DIR/A.TXT",
                  {mode: "exclusive"},
                  () => promise,
                );
              }

              return callback(lock);
            }),
        });

        const change = startChange(paths);
        await settle();

        assert.isTrue(isLost);
        assert.equal(change.runs.length, 0);

        release();

        await assertChanges(change, 1);
      });
    }

    for (const [label, name, expected] of [
      [
        // It doesn't go on to the later lock
        "the first lock",
        "hologram_files/DIR",
        [
          ["hologram_files/DIR", "shared"],
          ["hologram_files/DIR", "shared"],
          ["hologram_files/DIR/A.TXT", "exclusive"],
        ],
      ],
      [
        "a later lock",
        "hologram_files/DIR/A.TXT",
        [
          ["hologram_files/DIR", "shared"],
          ["hologram_files/DIR/A.TXT", "exclusive"],
          ["hologram_files/DIR", "shared"],
          ["hologram_files/DIR/A.TXT", "exclusive"],
        ],
      ],
    ]) {
      it(`asks again after a pagehide event without a loss while it waits for ${label}`, async () => {
        const release = await hold(name);
        const change = startChange(paths);
        await settle();
        hidePage();
        release();

        await assertChanges(change, 1);

        assert.deepStrictEqual(requests(), expected);
      });
    }

    it("an operation without paths has none to lose", async () => {
      const change = startChange({});
      await settle();
      leave();

      await assertChanges(change, 1);
    });

    it("runs again each time", async () => {
      const change = startChange(paths);

      for (const index of [0, 1, 2]) {
        await settle();
        leave();
        change.runs[index].goOn();
      }

      await assertChanges(change, 4);
    });

    for (const [label, lose] of [
      ...losses,
      ["before the promises of the locks are rejected", hidePage],
    ]) {
      it(`whileLocked() makes no call after the loss, ${label}`, async () => {
        const calls = [];
        const errors = [];
        let runCount = 0;

        await FileLocks.run(paths, async (whileLocked) => {
          runCount += 1;
          await whileLocked(() => calls.push(`before ${runCount}`));

          if (runCount === 1) {
            lose();
            await settle();
          }

          try {
            await whileLocked(() => calls.push(`after ${runCount}`));
          } catch (error) {
            errors.push(error.message);
            throw error;
          }
        });

        assert.deepStrictEqual(calls, ["before 1", "before 2", "after 2"]);
        assert.deepStrictEqual(errors, ["The locks were lost"]);
      });
    }

    it("whileLocked() makes the call at once", async () => {
      await FileLocks.run(paths, async (whileLocked) => {
        let isCalled = false;

        const result = whileLocked(() => {
          isCalled = true;
        });

        assert.isTrue(isCalled);

        await result;
      });
    });

    for (const [label, lose] of losses) {
      it(`doesn't run again when they're lost after the last call, ${label}`, async () => {
        let runCount = 0;

        const result = await FileLocks.run(paths, async (whileLocked) => {
          runCount += 1;

          return whileLocked(async () => {
            lose();
            await settle();

            return "result";
          });
        });

        assert.equal(result, "result");
        assert.equal(runCount, 1);
      });

      it(`runs again when it fails in any way after the loss, ${label}`, async () => {
        let runCount = 0;

        const result = await FileLocks.run(paths, async () => {
          runCount += 1;

          if (runCount === 1) {
            lose();
            await settle();

            throw new Error("failed");
          }

          return "result";
        });

        assert.equal(result, "result");
        assert.equal(runCount, 2);
      });
    }

    it("leaves no pagehide listener behind", async () => {
      const added = sinon.spy(window, "addEventListener");
      const removed = sinon.spy(window, "removeEventListener");

      // Gives the listeners that the calls were made with.
      const listeners = (spy) =>
        spy.args
          .filter(([event]) => event === "pagehide")
          .map(([_event, listener]) => listener);

      try {
        await FileLocks.run(paths, async () => {});

        assert.equal(listeners(added).length, 1);
        assert.deepStrictEqual(listeners(removed), listeners(added));

        await FileLocks.run(paths, async () => {
          throw new Error("failed");
        }).catch(() => {});

        assert.equal(listeners(added).length, 2);
        assert.deepStrictEqual(listeners(removed), listeners(added));

        const change = startChange(paths);
        await settle();
        leave();
        change.runs[0].goOn();
        await assertChanges(change, 2);

        assert.equal(listeners(added).length, 4);
        assert.deepStrictEqual(listeners(removed), listeners(added));
      } finally {
        added.restore();
        removed.restore();
      }
    });

    it("starts a later run of the same path once the one that lost them has run again", async () => {
      const change_1 = startChange(paths);
      const change_2 = startChange(paths);
      await settle();
      leave();
      change_1.runs[0].goOn();
      await settle();

      assert.equal(change_1.runs.length, 2);
      assert.equal(change_2.runs.length, 0);

      await assertChanges(change_1, 2);
      await assertChanges(change_2, 1);

      assert.equal(FileLocks.pending.size, 0);
    });
  });
});
