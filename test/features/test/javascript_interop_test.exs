defmodule HologramFeatureTests.JavaScriptInteropTest do
  use HologramFeatureTests.TestCase, async: true

  alias Hologram.MisuseError
  alias HologramFeatureTests.Components.JavaScriptInterop.AsyncInitComponent
  alias HologramFeatureTests.Components.JavaScriptInterop.SearchComponent
  alias HologramFeatureTests.JavaScriptInterop.AsyncPage
  alias HologramFeatureTests.JavaScriptInterop.AsyncTemplatePage
  alias HologramFeatureTests.JavaScriptInterop.AwaitingStringCharsPage
  alias HologramFeatureTests.JavaScriptInterop.DispatchActionPage
  alias HologramFeatureTests.JavaScriptInterop.DispatchEventPage
  alias HologramFeatureTests.JavaScriptInterop.DOMPatchingPage
  alias HologramFeatureTests.JavaScriptInterop.JSErrorsPage
  alias HologramFeatureTests.JavaScriptInterop.LoneSurrogatesPage
  alias HologramFeatureTests.JavaScriptInterop.NativeValuesPage
  alias HologramFeatureTests.JavaScriptInterop.NpmImportPage
  alias HologramFeatureTests.JavaScriptInterop.PendingActionErrorPage
  alias HologramFeatureTests.JavaScriptInterop.PendingActionsPage
  alias HologramFeatureTests.JavaScriptInterop.PendingActionsSourcePage
  alias HologramFeatureTests.JavaScriptInterop.PendingActionWithoutParamsPage
  alias HologramFeatureTests.JavaScriptInterop.PendingSwappedActionPage
  alias HologramFeatureTests.JavaScriptInterop.SwappedActionPage
  alias HologramFeatureTests.JavaScriptInterop.SyncPage

  @dismiss_overlay_button css("#hologram-uncaught-error-overlay button[aria-label='Dismiss']")
  @error_overlay css("#hologram-uncaught-error-overlay")

  describe "JS.call/2" do
    feature "calls imported function directly", %{session: session} do
      session
      |> visit(SyncPage)
      |> click(button("Call receiverless function"))
      |> assert_text(css("#call_result"), "{27, true}")
    end

    feature "calls global function", %{session: session} do
      session
      |> visit(SyncPage)
      |> click(button("Call global function"))
      |> assert_text(css("#call_result"), "{42, true}")
    end
  end

  describe "JS.call/3 with sync methods" do
    feature "sync method", %{session: session} do
      session
      |> visit(SyncPage)
      |> click(button("Call sync method"))
      |> assert_text(css("#call_result"), "{3, true}")
    end

    feature "callback interop", %{session: session} do
      session
      |> visit(SyncPage)
      |> click(button("Callback interop"))
      |> assert_text(css("#call_result"), "[2, 4, 6]")
    end
  end

  # Async tests use JS.call/3 but cover JS.call/2 as well, since both box what the call returns
  # the same way, which is where a Promise becomes a task.
  describe "JS.call/3 with async methods" do
    feature "async method", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Call async method"))
      |> assert_text(css("#call_result"), "{30, true}")
    end

    feature "promise-returning method", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Call promise method"))
      |> assert_text(css("#call_result"), "{300, true}")
    end

    feature "async andalso", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Async andalso"))
      |> assert_text(css("#call_result"), ":andalso_right")
    end

    feature "async anonymous function call", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Async anonymous function call"))
      |> assert_text(css("#call_result"), "{27, true}")
    end

    feature "async apply", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Async apply"))
      |> assert_text(css("#call_result"), "{31, true}")
    end

    feature "async case", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Async case"))
      |> assert_text(css("#call_result"), ":matched")
    end

    feature "async comprehension", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Async comprehension"))
      |> assert_text(css("#call_result"), "[30, 60, 90]")
    end

    feature "async cond", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Async cond"))
      |> assert_text(css("#call_result"), ":correct")
    end

    feature "async dynamic call", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Async dynamic call"))
      |> assert_text(css("#call_result"), "{33, true}")
    end

    feature "async compiled Erlang function", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Async compiled Erlang"))
      |> assert_text(css("#call_result"), "{42, true}")
    end

    feature "async compiled Erlang function called through a fun made in compiled code",
            %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Async fun made in compiled Erlang"))
      |> assert_text(css("#call_result"), "{42, true}")
    end

    feature "async orelse", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Async orelse"))
      |> assert_text(css("#call_result"), ":orelse_right")
    end

    feature "async with", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Async with"))
      |> assert_text(css("#call_result"), "{:ok, 40}")
    end

    # TODO: add "async try" feature test once async try expression is fully implemented
  end

  describe "Task.await/1 in callbacks" do
    feature "Enum.map/2 far into a long list", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Callback Enum.map long list"))
      |> assert_text(css("#call_result"), "[9999, 10005, 10001]")
    end

    feature "Enum.map/2 with an anonymous function", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Callback Enum.map fn"))
      |> assert_text(css("#call_result"), "[20, 30, 40]")
    end

    feature "Enum.map/2 with a function capture", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Callback Enum.map capture"))
      |> assert_text(css("#call_result"), "[20, 30, 40]")
    end

    feature "Enum.reduce/3", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Callback Enum.reduce"))
      |> assert_text(css("#call_result"), "106")
    end

    feature "Enum.sort_by/2", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Callback Enum.sort_by"))
      |> assert_text(css("#call_result"), "[3, 2, 1]")
    end

    feature "Enum.filter/2", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Callback Enum.filter"))
      |> assert_text(css("#call_result"), "[3, 4]")
    end

    feature "Enum.map/2 over a map", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Callback Enum.map over map"))
      |> assert_text(css("#call_result"), "[a: 11, b: 12]")
    end

    feature "the app's own function that calls a callback", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Callback own function"))
      |> assert_text(css("#call_result"), "21")
    end

    feature "compiled Erlang function that applies a function calling a callback",
            %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Callback compiled Erlang apply"))
      |> assert_text(css("#call_result"), "{:applied, [20, 30]}")
    end

    feature "compiled Erlang function that calls a callback as its last expression",
            %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Callback compiled Erlang fun last"))
      |> assert_text(css("#call_result"), "21")
    end

    feature "compiled Erlang function that calls a callback from a local function",
            %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Callback compiled Erlang local"))
      |> assert_text(css("#call_result"), "[20, 30, 40]")
    end

    feature "compiled Erlang function that calls a callback from a lambda", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Callback compiled Erlang lambda"))
      |> assert_text(css("#call_result"), "[{1, 11}, {2, 12}]")
    end

    feature "compiled Erlang function that calls another module's function calling a callback",
            %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Callback compiled Erlang remote"))
      |> assert_text(css("#call_result"), "{:mapped, [20, 30, 40]}")
    end

    feature "compiled :binary.replace/3", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Callback compiled binary replace"))
      |> assert_text(css("#call_result"), ~s/"acc"/)
    end

    feature "compiled :maps.fold/3", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Callback compiled maps fold"))
      |> assert_text(css("#call_result"), "103")
    end

    feature "Enum.map/2 with &Task.await/1", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Callback Task.await capture"))
      |> assert_text(css("#call_result"), "[3, 7]")
    end

    feature "IO.warn_once/3", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Callback IO.warn_once"))
      |> assert_text(css("#call_result"), ":ok")
    end

    feature "URI.encode/2", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Callback URI.encode"))
      |> assert_text(css("#call_result"), ~s/"é%20b"/)
    end

    feature "nested callbacks", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Callback nested"))
      |> assert_text(css("#call_result"), "[[20], [30, 40]]")
    end

    feature "callback JavaScript calls from an action that waits", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Callback JS in waiting action"))
      |> assert_text(css("#call_result"), "[3, 6, 9]")
    end

    feature "stored function that returns a task the action awaits", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Store task fun"))
      |> click(button("Await stored task fun"))
      |> assert_text(css("#call_result"), "{42, true}")
    end

    feature "callback that awaits passed to code that can't wait", %{session: session} do
      expected_msg = can_not_wait_message("a callback passed to Hologram.DB.transaction/2")

      assert_client_error session, MisuseError, expected_msg, fn ->
        session
        |> visit(AsyncPage)
        |> click(button("Callback DB.transaction"))
      end
    end

    feature "stored function that awaits", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Store waiting fun"))
      |> click(button("Call stored fun"))
      |> assert_text(css("#stored_fun_result"), "42")
    end
  end

  describe "Task.await/1 in calls resolved at run time" do
    feature "apply/3", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Await apply"))
      |> assert_text(css("#call_result"), "{42, true}")
    end

    feature "module held in a variable", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Await module in variable"))
      |> assert_text(css("#call_result"), "{42, true}")
    end

    feature "module held in a variable of a private function", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Await module in private function"))
      |> assert_text(css("#call_result"), "{42, true}")
    end
  end

  describe "Task.await/1 in a String.Chars implementation" do
    feature "to_string/1 in an action", %{session: session} do
      session
      |> visit(AwaitingStringCharsPage)
      |> click(button("Run to_string/1"))
      |> assert_text(css("#result"), "text of the task")
    end

    # Every page's bundle can reach the implementation through the protocol.
    feature "a page that doesn't use the struct", %{session: session} do
      session
      |> visit(AsyncTemplatePage)
      |> click(button("Await nowhere"))
      |> assert_text(css("#init_sum"), "0")
    end
  end

  describe "Task.await/1 in code that renders" do
    feature "derived field", %{session: session} do
      expected_msg =
        can_not_wait_message("derived field :derived_sum in #{inspect(AsyncTemplatePage)}")

      assert_client_error session, MisuseError, expected_msg, fn ->
        session
        |> visit(AsyncTemplatePage)
        |> click(button("Await in derived field"))
      end
    end

    feature "init/2", %{session: session} do
      expected_msg = can_not_wait_message("#{inspect(AsyncInitComponent)}.init/2")

      assert_client_error session, MisuseError, expected_msg, fn ->
        session
        |> visit(AsyncTemplatePage)
        |> click(button("Await in init"))
      end
    end

    feature "template", %{session: session} do
      expected_msg = can_not_wait_message("the template of #{inspect(AsyncTemplatePage)}")

      assert_client_error session, MisuseError, expected_msg, fn ->
        session
        |> visit(AsyncTemplatePage)
        |> click(button("Await in template"))
      end
    end

    # The component shows only after a client render, which runs the code of all three places.
    feature "branches that never run", %{session: session} do
      session
      |> visit(AsyncTemplatePage)
      |> click(button("Await nowhere"))
      |> assert_text(css("#init_sum"), "0")
      |> assert_text(css("#derived_sum"), "0")
      |> assert_text(css("#template_sum"), "0")
    end
  end

  feature "JS.delete/2", %{session: session} do
    session
    |> visit(SyncPage)
    |> click(button("Delete property"))
    |> assert_text(css("#call_result"), ~s({"undefined", true}))
  end

  describe "JS.dispatch_event" do
    feature "dispatch_event/2 (CustomEvent, no opts)", %{session: session} do
      session
      |> visit(DispatchEventPage)
      |> click(button("Dispatch default"))
      |> assert_text(css("#call_result"), ~s("test:alpha"))
    end

    feature "dispatch_event/3 with opts (CustomEvent, with detail)", %{session: session} do
      session
      |> visit(DispatchEventPage)
      |> click(button("Dispatch with detail"))
      |> assert_text(css("#call_result"), "{99, true}")
    end

    feature "dispatch_event/3 with type (MouseEvent, no opts)", %{session: session} do
      session
      |> visit(DispatchEventPage)
      |> click(button("Dispatch with event type"))
      |> assert_text(css("#call_result"), ~s("MouseEvent"))
    end

    feature "dispatch_event/4 (CustomEvent, cancelable)", %{session: session} do
      session
      |> visit(DispatchEventPage)
      |> click(button("Dispatch cancelable"))
      |> assert_text(css("#call_result"), "{false, true}")
    end

    feature "dispatch on :document target", %{session: session} do
      session
      |> visit(DispatchEventPage)
      |> click(button("Dispatch on document"))
      |> assert_text(css("#call_result"), ~s("test:delta"))
    end
  end

  describe "JS.eval/1" do
    feature "sync", %{session: session} do
      session
      |> visit(SyncPage)
      |> click(button("Evaluate expression"))
      |> assert_text(css("#call_result"), "{7, true}")
    end

    feature "returning NaN", %{session: session} do
      session
      |> visit(SyncPage)
      |> click(button("Eval NaN"))
      |> assert_text(
        css("#call_result"),
        "{%Hologram.JS.NativeValue{type: :number, value: :nan}, true}"
      )
    end

    feature "returning negative infinity", %{session: session} do
      session
      |> visit(SyncPage)
      |> click(button("Eval negative infinity"))
      |> assert_text(
        css("#call_result"),
        "{%Hologram.JS.NativeValue{type: :number, value: :neg_infinity}, false}"
      )
    end

    feature "async (Promise -> Task)", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Async eval"))
      |> assert_text(css("#call_result"), "{88, true}")
    end
  end

  describe "JS.exec/1" do
    feature "sync", %{session: session} do
      session
      |> visit(SyncPage)
      |> click(button("Execute code"))
      |> assert_text(css("#call_result"), "{5, true}")
    end

    feature "async (Promise -> Task)", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Async exec"))
      |> assert_text(css("#call_result"), "{66, true}")
    end
  end

  describe "JS.get/2" do
    feature "sync", %{session: session} do
      session
      |> visit(SyncPage)
      |> click(button("Get property"))
      |> assert_text(css("#call_result"), "{10, true}")
    end

    feature "async (Promise -> Task)", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Async get"))
      |> assert_text(css("#call_result"), "{77, true}")
    end
  end

  feature "JS.instanceof/2", %{session: session} do
    session
    |> visit(SyncPage)
    |> click(button("Instanceof check"))
    |> assert_text(css("#call_result"), "{true, true}")
  end

  describe "JS.new/2" do
    feature "sync", %{session: session} do
      session
      |> visit(SyncPage)
      |> click(button("New instance"))
      |> assert_text(css("#call_result"), "{42, true}")
    end

    feature "async (Promise -> Task)", %{session: session} do
      session
      |> visit(AsyncPage)
      |> click(button("Async new"))
      |> assert_text(css("#call_result"), "{51, true}")
    end
  end

  feature "JS.set/3", %{session: session} do
    session
    |> visit(SyncPage)
    |> click(button("Set property"))
    |> assert_text(css("#call_result"), "{20, true}")
  end

  feature "JS.typeof/1", %{session: session} do
    session
    |> visit(SyncPage)
    |> click(button("Typeof value"))
    |> assert_text(css("#call_result"), ~s("object"))
  end

  describe "~JS sigil" do
    feature "DOM manipulation", %{session: session} do
      session
      |> visit(SyncPage)
      |> click(button("Run JS sigil void"))
      |> assert_text(css("#js_sigil_result"), "Hologram")
    end

    feature "return value is boxed", %{session: session} do
      session
      |> visit(SyncPage)
      |> click(button("Run JS sigil returning value"))
      |> assert_text(css("#call_result"), "{11, true}")
    end
  end

  describe "Hologram.dispatchAction()" do
    feature "with params", %{session: session} do
      session
      |> visit(DispatchActionPage)
      |> execute_script(
        "Hologram.dispatchAction('page', 'dispatch_with_params', {amount: 42, label: 'test'});"
      )
      |> assert_text(css("#call_result"), ~s({42, "test"}))
    end

    feature "with an infinity param", %{session: session} do
      session
      |> visit(DispatchActionPage)
      |> execute_script(
        "Hologram.dispatchAction('page', 'dispatch_with_value_param', {value: Infinity});"
      )
      |> assert_text(
        css("#call_result"),
        "%{value: %Hologram.JS.NativeValue{type: :number, value: :infinity}}"
      )
    end

    feature "without params", %{session: session} do
      session
      |> visit(DispatchActionPage)
      |> execute_script("Hologram.dispatchAction('page', 'dispatch_without_params');")
      |> assert_text(css("#call_result"), ":dispatched")
    end

    feature "params key too long for an atom", %{session: session} do
      session
      |> visit(DispatchActionPage)
      |> execute_script(
        """
        try {
          Hologram.dispatchAction("page", "dispatch_logged", {["a".repeat(256)]: 1});
        } catch (error) {
          return error.message;
        } finally {
          Hologram.dispatchAction("page", "dispatch_logged", {a: 1, b: 2});
        }
        """,
        [],
        fn message ->
          assert message =~ "** (SystemLimitError) a system limit has been reached\n"
        end
      )
      |> assert_text(css("#call_result"), "[2]")
    end

    feature "pending action dispatched before runtime loads", %{session: session} do
      session
      |> visit(PendingActionsPage)
      |> assert_text(css("#call_result"), "{99, true}")
    end

    feature "pending action without params", %{session: session} do
      session
      |> visit(PendingActionWithoutParamsPage)
      |> assert_text(css("#call_result"), "{:params, %{}}")
    end

    feature "pending action with a params key too long for an atom", %{session: session} do
      assert_client_error session, SystemLimitError, "a system limit has been reached", fn ->
        visit(session, PendingActionErrorPage)
      end

      assert_text(session, css("#call_result"), "[2]")
    end

    feature "action dispatched by an inline script after a client-side navigation",
            %{session: session} do
      session
      |> visit(PendingActionsSourcePage)
      |> click(link("Pending actions link"))
      |> assert_page(PendingActionsPage)
      |> assert_text(css("#call_result"), "{99, true}")
    end

    # The target comes straight from the caller here, so a cid nothing is registered under is a
    # mistake in the calling code rather than a dispatch that outlived its page. It is named as
    # one, which is what puts it in front of whoever mistyped it.
    feature "target that no component is registered under", %{session: session} do
      expected_msg = ~s(invalid action target, there is no component with CID: "no_such_cid")

      assert_client_error session, ArgumentError, expected_msg, fn ->
        session
        |> visit(DispatchActionPage)
        |> execute_script("Hologram.dispatchAction('no_such_cid', 'whatever');")
      end
    end

    feature "swapped arguments", %{session: session} do
      expected_msg =
        ~s/invalid action target, there is no component with CID: "dispatch_without_params". The arguments of Hologram.dispatchAction look swapped. Since Hologram 0.14 the target comes first: Hologram.dispatchAction("page", "dispatch_without_params", params)/

      assert_client_error session, ArgumentError, expected_msg, fn ->
        session
        |> visit(DispatchActionPage)
        |> execute_script("Hologram.dispatchAction('dispatch_without_params', 'page');")
      end
    end

    # The call reaches the component, which has no action named after the page's cid.
    feature "swapped arguments, with an action's name that is also a component's cid", %{
      session: session
    } do
      raised_msg =
        Regex.escape("no function clause matching in #{inspect(SearchComponent)}.action/3\n")

      note =
        Regex.escape(
          ~s/The arguments of Hologram.dispatchAction look swapped. Since Hologram 0.14 the target comes first: Hologram.dispatchAction("page", "search", params)/
        )

      expected_msg = ~r/\A#{raised_msg}.+\n\n#{note}\n\z/s

      assert_client_error session, FunctionClauseError, expected_msg, fn ->
        session
        |> visit(SwappedActionPage)
        |> execute_script("Hologram.dispatchAction('search', 'page');")
      end
    end

    feature "swapped arguments in a pending action", %{session: session} do
      expected_msg =
        ~s/invalid action target, there is no component with CID: "dispatch_pending". The arguments of Hologram.dispatchAction look swapped. Since Hologram 0.14 the target comes first: Hologram.dispatchAction("page", "dispatch_pending", params)/

      assert_client_error session, ArgumentError, expected_msg, fn ->
        visit(session, PendingSwappedActionPage)
      end
    end
  end

  describe "binding resolution" do
    feature "global", %{session: session} do
      session
      |> visit(SyncPage)
      |> click(button("Resolve global"))
      |> assert_text(css("#call_result"), "{4, true}")
    end

    feature "imported", %{session: session} do
      session
      |> visit(SyncPage)
      |> click(button("Resolve imported"))
      |> assert_text(css("#call_result"), "{12, true}")
    end

    feature "object ref", %{session: session} do
      session
      |> visit(SyncPage)
      |> click(button("Resolve object ref"))
      |> assert_text(css("#call_result"), "{15, true}")
    end
  end

  describe "js_import path resolution" do
    feature "colocated file (relative to caller)", %{session: session} do
      session
      |> visit(SyncPage)
      |> click(button("Call colocated function"))
      |> assert_text(css("#call_result"), "{24, true}")
    end

    feature "assets dir file (relative to caller)", %{session: session} do
      session
      |> visit(SyncPage)
      |> click(button("Call assets dir function"))
      |> assert_text(css("#call_result"), "{16, true}")
    end

    feature "npm package", %{session: session} do
      session
      |> visit(NpmImportPage)
      |> click(button("Call npm method"))
      |> assert_text(css("#call_result"), "{123, true}")
    end
  end

  describe "JS errors" do
    feature "rescue and after of an action that awaits a rejected promise", %{session: session} do
      session
      |> visit(JSErrorsPage)
      |> click(button("Load user"))
      |> assert_text(css("#result"), ~s("Couldn't load the user"))
      |> click(button("Read spinner"))
      |> assert_text(css("#result"), "{:spinner_visible, false}")
    end

    feature "rescue of a thrown error", %{session: session} do
      session
      |> visit(JSErrorsPage)
      |> click(button("Rescue throw"))
      |> assert_text(
        css("#result"),
        ~s({:rescued, "TypeError", "offline", "TypeError: offline"})
      )
    end

    feature "rescue of a rejected promise", %{session: session} do
      session
      |> visit(JSErrorsPage)
      |> click(button("Rescue rejection"))
      |> assert_text(
        css("#result"),
        ~s({:rescued, "TypeError", "offline", "TypeError: offline"})
      )
    end

    feature "catch of a thrown error", %{session: session} do
      session
      |> visit(JSErrorsPage)
      |> click(button("Catch throw"))
      |> assert_text(css("#result"), ~s({:caught, "TypeError", "offline"}))
    end

    feature "catch of a rejected promise", %{session: session} do
      session
      |> visit(JSErrorsPage)
      |> click(button("Catch rejection"))
      |> assert_text(css("#result"), ~s({:caught, "TypeError", "offline"}))
    end

    feature "after of a thrown error that nothing handles", %{session: session} do
      session
      |> assert_js_error_report("After throw", "read_user/0")
      |> click(@dismiss_overlay_button)
      |> click(button("Read spinner"))
      |> assert_text(css("#result"), "{:spinner_visible, false}")
    end

    feature "after of a rejected promise that nothing handles", %{session: session} do
      session
      |> assert_js_error_report("After rejection", "fetch_user/0")
      |> click(@dismiss_overlay_button)
      |> click(button("Read spinner"))
      |> assert_text(css("#result"), "{:spinner_visible, false}")
    end

    feature "property of the original error", %{session: session} do
      session
      |> visit(JSErrorsPage)
      |> click(button("Read code"))
      |> assert_text(css("#result"), ~s({:code, "ERR_OFFLINE"}))
    end

    feature "thrown string", %{session: session} do
      session
      |> visit(JSErrorsPage)
      |> click(button("String throw"))
      |> assert_text(
        css("#result"),
        ~s({:thrown, %Hologram.JSError{message: "my reason", name: nil, value: "my reason"}})
      )
    end

    feature "promise rejected with a string", %{session: session} do
      session
      |> visit(JSErrorsPage)
      |> click(button("String rejection"))
      |> assert_text(
        css("#result"),
        ~s({:rejected, %Hologram.JSError{message: "my reason", name: nil, value: "my reason"}})
      )
    end

    feature "thrown undefined", %{session: session} do
      session
      |> visit(JSErrorsPage)
      |> click(button("Undefined throw"))
      |> assert_text(
        css("#result"),
        ~s({:thrown, %Hologram.JSError{message: "undefined", name: nil, value: %Hologram.JS.NativeValue{type: :undefined, value: nil}}})
      )
    end

    feature "promise rejected with undefined", %{session: session} do
      session
      |> visit(JSErrorsPage)
      |> click(button("Undefined rejection"))
      |> assert_text(
        css("#result"),
        ~s({:rejected, %Hologram.JSError{message: "undefined", name: nil, value: %Hologram.JS.NativeValue{type: :undefined, value: nil}}})
      )
    end

    feature "method call on an element that querySelector didn't find", %{session: session} do
      session
      |> visit(JSErrorsPage)
      |> click(button("Call on missing element"))
      |> assert_text(
        css("#result"),
        ~s|{:rescued, "TypeError", "Cannot read properties of null (reading 'focus')"}|
      )
    end

    # The report has the function the error was first raised in, not only the one that raised it again.
    feature "reraise of a thrown error", %{session: session} do
      assert_js_error_report(session, "Reraise throw", "read_user/0")
    end

    feature "reraise of a rejected promise", %{session: session} do
      assert_js_error_report(session, "Reraise rejection", "fetch_user/0")
    end

    # The browser reports it with an "error" event.
    feature "thrown error that left a callback called by a timer", %{session: session} do
      assert_js_error_report(session, "Throw in timer", "read_user/0")
    end

    # The browser reports it with an "unhandledrejection" event.
    feature "thrown error that left a callback called in a promise", %{session: session} do
      assert_js_error_report(session, "Throw in promise", "read_user/0")
    end
  end

  describe "lone surrogates" do
    feature "two halves of a pair don't join when concatenated", %{session: session} do
      session
      |> visit(LoneSurrogatesPage)
      |> click(button("Get byte sizes"))
      |> assert_text(css("#result"), "{3, 3, 6}")
      |> click(button("Compare joined"))
      |> assert_text(css("#result"), "{:compare_joined, true}")
    end

    feature "a half is read as U+FFFD", %{session: session} do
      session
      |> visit(LoneSurrogatesPage)
      |> click(button("Convert to list"))
      |> assert_text(css("#result"), "{:convert_to_list, [65533]}")
    end
  end

  describe "DOM patching" do
    feature "JS-managed subtree is preserved after state change", %{session: session} do
      session
      |> visit(DOMPatchingPage)
      |> click(button("Populate JS subtree"))
      |> assert_text(css("#counter"), "1")
      |> assert_text(css("#js_managed"), "JS managed content")
      |> click(button("Increment counter"))
      |> assert_text(css("#counter"), "2")
      |> assert_text(css("#js_managed"), "JS managed content")
    end
  end

  describe "native value equality" do
    feature "values for the same element are equal", %{session: session} do
      session
      |> visit(NativeValuesPage)
      |> click(button("Compare elements"))
      |> assert_text(
        css("#result"),
        "[same: {true, true, true, true, true}, other: {false, false, false, false, false}, uniq_count: 2]"
      )
    end

    feature "element kept in state equals the one read again later", %{session: session} do
      session
      |> visit(NativeValuesPage)
      |> click(button("Store element"))
      |> assert_text(css("#result"), ":stored")
      |> collect_garbage()
      |> click(button("Compare stored element"))
      |> assert_text(css("#result"), "{true, false}")
    end
  end

  describe "native value lifetime" do
    feature "element is released once it's removed and no term holds it", %{session: session} do
      session
      |> visit(NativeValuesPage)
      |> click(button("Add element"))
      |> assert_text(css("#result"), ":added")
      |> click(button("Measure element"))
      |> assert_text(css("#result"), "123")
      |> click(button("Remove element"))
      |> assert_text(css("#result"), ":removed")
      # Polled, as one collection may not be enough for a DOM node.
      |> await_script("gc(); return globalThis.measuredElementRef.deref() === undefined;")
    end

    feature "value kept in state works after garbage collection", %{session: session} do
      session
      |> visit(NativeValuesPage)
      |> click(button("Store calculator"))
      |> assert_text(css("#result"), ":stored")
      |> collect_garbage()
      |> click(button("Use stored calculator"))
      |> assert_text(css("#result"), "15")
    end

    feature "value sent in a command works in the reply's action", %{session: session} do
      session
      |> visit(NativeValuesPage)
      |> click(button("Send calculator"))
      |> assert_text(css("#command_status"), ":sent")
      |> collect_garbage()
      |> assert_text(css("#command_status"), ":replied")
      |> assert_text(css("#result"), "25")
    end
  end

  # Clicks the button and asserts that the browser reports the JS error as an uncaught Elixir error,
  # with the given function of the page in the stacktrace. The browser's log leaves out the middle of
  # a long entry, so the stacktrace is read from the error overlay.
  defp assert_js_error_report(session, button_text, function) do
    session = visit(session, JSErrorsPage)

    assert_js_error(session, "** (Hologram.JSError) TypeError: offline", fn ->
      click(session, button(button_text))
    end)

    session
    |> assert_text(@error_overlay, "** (Hologram.JSError) TypeError: offline")
    |> assert_text(@error_overlay, "#{inspect(JSErrorsPage)}.#{function}")
  end

  defp can_not_wait_message(place) do
    "can't await a task with Task.await/1 in #{place}, because code there can't wait. Do it in an action instead, outside any callback passed to JavaScript or to a function that can't wait, like DB.transaction/2."
  end

  # Collects twice, in scripts of their own: a WeakRef target stays alive until the script that
  # read it ends, and the callbacks that drop the entries of collected values run between scripts.
  defp collect_garbage(session) do
    session
    |> execute_script("gc();")
    |> sleep(100)
    |> execute_script("gc();")
    |> sleep(100)
  end
end
