defmodule HologramFeatureTests.WorkerPoolTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.WorkerPool.BlockedPage
  alias HologramFeatureTests.WorkerPool.Page1
  alias HologramFeatureTests.WorkerPool.Page2

  # Takes the runtime's classes the way a page's script gets them, and leaves in globalThis.__test__
  # what the tests need. The runtime never requested a script with this digest, so it isn't passed on to
  # the workers.
  #
  # The functions are given by the page's module and their name, and the args as integers. What they
  # return is a promise of the boxed result.
  @setup_script """
  let deps;

  globalThis.Hologram.pendingScripts.push({
    digest: "worker-pool-test",
    define: (scriptDeps) => {
      deps = scriptDeps;
    },
  });

  document.dispatchEvent(new CustomEvent("hologram:scriptLoaded"));

  const {ERTS, Interpreter, Type} = deps;
  const pool = ERTS.workerPool;

  const mfa = (module, fun, args) => [
    Type.alias(module),
    Type.atom(fun),
    Type.list(args.map((arg) => Type.integer(arg))),
  ];

  globalThis.__test__ = {
    ERTS,
    pool,

    callInWorker: (id, module, fun, ...args) =>
      pool.call(id, ...mfa(module, fun, args)),

    callOnPage: async (module, fun, ...args) => {
      const scheduler = Interpreter.scheduler();

      return scheduler.start(
        {entry: () => scheduler.apply(...mfa(module, fun, args))},
        [],
      );
    },

    inspect: (term) => Interpreter.inspect(term),

    isDefinedOnPage: (module, functionArity) => {
      const moduleProxy = Interpreter.moduleProxy(Type.alias(module));

      return moduleProxy !== undefined && Object.hasOwn(moduleProxy, functionArity);
    },
  };
  """

  feature "a worker calls a function of the page's module", %{session: session} do
    result =
      session
      |> visit_with_pool(Page1)
      |> script_result("""
      const {callInWorker, inspect, pool} = globalThis.__test__;

      return callInWorker(pool.startWorker(), "#{inspect(Page1)}", "multiply", 6, 7).then(inspect);
      """)

    assert result == "42"
  end

  feature "as many workers start as the device has cores", %{session: session} do
    result =
      session
      |> visit_with_pool(Page1)
      |> script_result("""
      return (async () => {
        const {callInWorker, inspect, pool} = globalThis.__test__;

        const ids = Array.from({length: pool.maxSize}, () => pool.startWorker());
        const nextId = pool.startWorker();

        const products = await Promise.all(
          ids.map((id) => callInWorker(id, "#{inspect(Page1)}", "multiply", id, 10)),
        );

        return {
          coreCount: navigator.hardwareConcurrency,
          maxSize: pool.maxSize,
          nextId: nextId,
          products: products.map(inspect),
        };
      })();
      """)

    # Slot 0 is the page's, so the workers' ids start at 1.
    expected_products = Enum.map(1..result["maxSize"], &inspect(&1 * 10))

    assert result["maxSize"] == min(result["coreCount"], 255)
    assert result["nextId"] == nil
    assert result["products"] == expected_products
  end

  # The listener runs right after the runtime's own, which defines the page's functions. The worker has
  # only been sent the page's script at that time.
  feature "a call made right after a navigation finds the new page's function", %{
    session: session
  } do
    defined_before? =
      session
      |> visit_with_pool(Page1)
      |> script_result("""
      const {callInWorker, isDefinedOnPage, pool} = globalThis.__test__;
      const isDefined = () => isDefinedOnPage("#{inspect(Page2)}", "add/2");

      const id = pool.startWorker();
      const isDefinedBefore = isDefined();

      document.addEventListener("hologram:scriptLoaded", () => {
        if (globalThis.__sum__ === undefined && isDefined()) {
          globalThis.__sum__ = callInWorker(id, "#{inspect(Page2)}", "add", 1, 2);
        }
      });

      return isDefinedBefore;
      """)

    refute defined_before?

    sum =
      session
      |> click(link("Page 2 link"))
      |> await_page_mount(Page2)
      |> script_result("return globalThis.__sum__.then(globalThis.__test__.inspect);")

    assert sum == "3"
  end

  feature "a worker has the page's startup values", %{session: session} do
    result =
      session
      |> visit_with_pool(Page1)
      |> script_result("""
      return (async () => {
        const {ERTS, callInWorker, callOnPage, inspect, pool} = globalThis.__test__;
        const id = pool.startWorker();

        const inWorker = (fun) => callInWorker(id, "#{inspect(Page1)}", fun);
        const onPage = (fun) => callOnPage("#{inspect(Page1)}", fun);

        const readValues = async (call) => ({
          creation: (await call("own_pid")).segments[2],
          hasEmptyStacktrace: inspect(await call("empty_stacktrace?")),
          localBinary: inspect(await call("local_binary")),
          timeOffset: inspect(await call("time_offset")),
        });

        return {
          clientCreation: ERTS.nodeTable.clientCreation,
          page: await readValues(onPage),
          worker: await readValues(inWorker),
        };
      })();
      """)

    assert result["worker"] == result["page"]
    assert result["worker"]["creation"] == result["clientCreation"]
    assert result["worker"]["hasEmptyStacktrace"] == "false"
  end

  # A worker's own clock starts with the worker, so without the page's offset it would be more than a
  # second behind.
  feature "a worker's monotonic time is the page's", %{session: session} do
    result =
      session
      |> visit_with_pool(Page1)
      |> await_script("return performance.now() > 1000;")
      |> script_result("""
      return (async () => {
        const {callInWorker, callOnPage, pool} = globalThis.__test__;
        const id = pool.startWorker();

        // The worker is running from here on, so the readings are close to each other.
        await callInWorker(id, "#{inspect(Page1)}", "monotonic_time");

        const before = await callOnPage("#{inspect(Page1)}", "monotonic_time");
        const inWorker = await callInWorker(id, "#{inspect(Page1)}", "monotonic_time");
        const after = await callOnPage("#{inspect(Page1)}", "monotonic_time");

        // In milliseconds
        return {
          sinceBefore: Number(inWorker - before) / 1_000_000,
          untilAfter: Number(after - inWorker) / 1_000_000,
        };
      })();
      """)

    # The page and the worker work out the offset from clocks that move in whole milliseconds.
    assert result["sinceBefore"] >= -10
    assert result["untilAfter"] >= -10
  end

  # Each step waits until the change has arrived, as a change can still be on its way to the other worker when
  # the call that made it returns.
  feature "the page and its workers share the env, the persistent terms and the atoms", %{
    session: session
  } do
    result =
      session
      |> visit_with_pool(Page1)
      |> script_result("""
      return (async () => {
        const {callInWorker, callOnPage, inspect, pool} = globalThis.__test__;

        const onPage = (fun, ...args) => callOnPage("#{inspect(Page1)}", fun, ...args);
        const inWorker = (id) => (fun, ...args) => callInWorker(id, "#{inspect(Page1)}", fun, ...args);

        const waitFor = async (call, expected, fun, ...args) => {
          const deadline = performance.now() + 5_000;
          let text;

          do {
            text = inspect(await call(fun, ...args));
            await new Promise((resolve) => setTimeout(resolve, 10));
          } while (text !== expected && performance.now() < deadline);

          return text;
        };

        // The test needs two workers, also on a device with one core.
        pool.maxSize = Math.max(pool.maxSize, 2);

        await onPage("put_shared_values", 1);
        await onPage("make_atom", 1);

        const worker1 = inWorker(pool.startWorker());
        const inSnapshot = [inspect(await worker1("shared_values")), inspect(await worker1("atom_exists?", 1))];

        const worker2 = inWorker(pool.startWorker());
        const hadAtom = inspect(await onPage("atom_exists?", 2));
        await worker1("put_shared_values", 2);
        await worker1("make_atom", 2);

        const fromWorker = [
          await waitFor(onPage, '{2, "2", 2}', "shared_values"),
          await waitFor(onPage, "true", "atom_exists?", 2),
          await waitFor(worker2, '{2, "2", 2}', "shared_values"),
          await waitFor(worker2, "true", "atom_exists?", 2),
        ];

        await onPage("put_shared_values", 3);
        const fromPage = await Promise.all(
          [worker1, worker2].map((worker) => waitFor(worker, '{3, "3", 3}', "shared_values")),
        );

        return {fromPage, fromWorker, hadAtom, inSnapshot};
      })();
      """)

    assert result == %{
             "fromPage" => [~s({3, "3", 3}), ~s({3, "3", 3})],
             "fromWorker" => [~s({2, "2", 2}), "true", ~s({2, "2", 2}), "true"],
             "hadAtom" => "false",
             "inSnapshot" => [~s({1, "1", 1}), "true"]
           }
  end

  # The error bundle builds the message, and the worker imports it at the first error.
  feature "an error raised in a worker reaches the page with its full message", %{
    session: session
  } do
    result =
      session
      |> visit_with_pool(Page1)
      |> script_result("""
      const {callInWorker, pool} = globalThis.__test__;

      return callInWorker(pool.startWorker(), "#{inspect(Page1)}", "wrong_byte_size").then(
        () => null,
        (error) => ({text: error.text, type: error.type}),
      );
      """)

    assert result == %{
             "text" => build_argument_error_msg(1, "not a bitstring"),
             "type" => "ArgumentError"
           }
  end

  # The worker tells of the failure before it answers the call, so the page has retired it by then.
  feature "a worker that can't load a later script is retired before its next call is rejected",
          %{
            session: session
          } do
    result =
      session
      |> visit_with_pool(Page1)
      |> script_result("""
      return (async () => {
        const {ERTS, callInWorker, inspect, pool} = globalThis.__test__;
        const id = pool.startWorker();

        const multiply = () => callInWorker(id, "#{inspect(Page1)}", "multiply", 6, 7);
        const readState = () => ERTS.threads.slotStates.get(id);

        const product = inspect(await multiply());
        const stateBefore = readState();

        pool.addScript({digest: "missing-script", path: "/missing-script.js"}, false);

        const [errorName, stateAfter] = await multiply().then(
          () => [null, readState()],
          (error) => [error.name, readState()],
        );

        return {errorName, product, stateAfter, stateBefore};
      })();
      """)

    assert result == %{
             "errorName" => "WorkerLostError",
             "product" => "42",
             "stateAfter" => "retired",
             "stateBefore" => "ready"
           }
  end

  feature "the page goes on when its policy blocks workers", %{session: session} do
    session = visit_with_pool(session, BlockedPage)

    result =
      script_result(session, """
      return (async () => {
        const {callInWorker, pool} = globalThis.__test__;

        const errorName = await callInWorker(
          pool.startWorker(),
          "#{inspect(BlockedPage)}",
          "multiply",
          6,
          7,
        ).then(
          () => null,
          (error) => error.name,
        );

        return {
          errorName: errorName,
          isAvailable: pool.isAvailable(),
          nextId: pool.startWorker(),
        };
      })();
      """)

    assert result == %{"errorName" => "WorkerLostError", "isAvailable" => false, "nextId" => nil}

    session
    |> click(button("Multiply"))
    |> assert_text(css("#result"), "42")
  end

  # A new document would have no started slots either, so the mark shows that it's still the same one.
  feature "no worker starts by itself", %{session: session} do
    session
    |> visit_with_pool(Page1)
    |> mark_document()
    |> click(button("Spawn process"))
    |> assert_text(css("#result"), inspect({:from_process, 42}))
    |> click(link("Page 2 link"))
    |> await_page_mount(Page2)
    |> assert_script_result("return globalThis.__hologramMarkedDocument === true;", true)
    |> assert_script_result("return globalThis.__test__.ERTS.threads.slotStates.size;", 0)
  end

  defp visit_with_pool(session, page_module) do
    session
    |> visit(page_module)
    |> await_page_mount(page_module)
    |> execute_script(@setup_script)
  end
end
