Hologram is a full-stack isomorphic Elixir web framework. It compiles Elixir to JavaScript for the browser. It is NOT Phoenix LiveView - it has its own template syntax (~HOLO), component model, and state management. Do not use Phoenix/LiveView patterns. Read documentation before attempting to use its features. Do not assume that you have prior knowledge of the framework or its conventions.

For additional details beyond these rules, see deps/hologram/llms-full.txt or https://hologram.page/llms.txt

## Common Pitfalls

- **Never** use Phoenix/LiveView syntax: no `<%= %>`, no `phx-click`, no `<.component>`, no `<:slot>`, no `to_form`, no `<.simple_form>`, no `live_redirect`, no `handle_event`, no `assign`.
- **Never** use HEEx templates. Hologram uses `~HOLO` sigil, not `~H`.
- Actions use `put_state`, not `assign`. State is accessed with `component.state.key`, not `socket.assigns.key`.
- Commands use `server` struct, not `socket`. Return `%Server{}`, not `{:noreply, socket}`.
- Cookie keys are strings (`"my_cookie"`), session keys are atoms or strings (`:locale`). Mixing these up causes errors.
- `init/3` for pages receives URL params, not props. Don't confuse with component `init/3` which receives props.
- Declare every state key with `state :name, :type`, in components and pages. Putting a key that isn't declared raises `Hologram.StateError` once the `init` or action that put it returns. A state key with the same name as one of the module's props or params, or named `cid`, fails the build.
- Never copy a prop into state so an action can read it. Read it from the struct: `component.props.name`. Props follow whatever the parent passes, so an action always reads the current value.
- Stateless components cannot handle events. You need a `cid` to make a component stateful.
- The page cid is `"page"`, the layout cid is `"layout"`. Don't forget these when targeting actions.
- Not all Elixir standard library functions are available client-side yet. Check the Client Runtime reference for coverage.
- The code of a struct type, its protocol implementations and its `__struct__` functions, is not in the runtime or page bundles. The browser loads it as separate chunks when a struct of the type or the type's module atom reaches it: in the state `init/3` sets, in an action a command returns, or in an action the server broadcasts. An exception type's chunks also hold its `message/1`, so `Exception.message/1` works on an exception the server sent. A page also preloads the chunks of the struct types its own client code names. This covers every struct type, whether or not the app's code names it, so never reference a struct module only to get its code bundled. A module the client builds from a string (`String.to_existing_atom/1`, `Module.concat/2`) loads nothing.
- Reflection functions (`__changeset__/0`, `__schema__/1,2`) called on a named module (`User.__changeset__()`) ship like any other function. Called on a module the code does not name (`mod.__changeset__()`, `apply(mod, :__schema__, [:fields])`), they ship with a page only for the types the page can see: the struct types its client code names, and the ones `init/3`, a command or code that broadcasts an action creates. A call through `apply/3` with a function name known only at runtime is not detected, so a reflection function reached only that way raises `UndefinedFunctionError` on the client - write the function name in the call (`apply(mod, :__schema__, args)`), or call the function on its module somewhere in client-reachable code. Naming the module alone is not enough.
- `try` (with `rescue`/`catch`/`else`/`after`), `raise`, `reraise`, `throw`, and `exit` work client-side, and so does `__STACKTRACE__`. Client errors carry the same messages and stacktraces as server errors, except in environments where `:client_stacktraces` is disabled (the default outside `dev`/`test`), where a trace holds only the frame the error was raised in.
- Realtime: inside `init/3`/commands use `put_subscription`/`put_broadcast` on the `server` struct (deferred until the handler succeeds). The `Hologram.Realtime.*` functions fire immediately and are only for code outside a handler (background jobs, workers).

## Architecture

- Hologram applications are built with two building blocks: **Pages** (route entry points) and **Components** (reusable UI elements).
- **Actions** run on the client (browser). Use them for state updates, navigation, and triggering commands.
- **Commands** run on the server. Use them for database access, API calls, session/cookie management, and other server-side operations.
- State lives in the browser, not on the server. This enables instant UI updates without network round-trips.
- Client-server communication happens automatically over two transports: HTTP/2 request/response for action-command round-trips, and a Server-Sent Events (SSE) stream for server-pushed updates such as broadcast actions. You never configure HTTP endpoints or write boilerplate for either.
- Hologram automatically determines which code runs on the client vs server and compiles the client portions to JavaScript. You don't manually split code.

## Template Syntax

- Hologram templates use the `~HOLO` sigil, not HEEx. **Never** use HEEx syntax (`<%= %>`, `<.component>`, `<:slot>`).
- Access props and state with `@var` syntax: `{@name}`, `{@count}`.
- Reading a var the template doesn't have raises `Hologram.MisuseError`, naming the var and the vars the template has. A declared prop with no default is a var only when the usage passes it, so give it a default if the template reads it.
- Interpolate Elixir expressions with curly braces: `{expression}`. **Not** `<%= expression %>`.
- Component nodes use module names: `<MyComponent prop="value" />`. **Not** `<.my_component>`.
- Close every element and component with an end tag, even `</li>`, `</p>`, `</td>` and `</option>`, which HTML lets you leave out. Only void elements like `<input>` and self-closing tags like `<MyComponent />` go without one. An end tag spells its name exactly as its start tag does. A missing, extra or misplaced end tag or block marker fails the build with `Hologram.TemplateSyntaxError`.
- Write markup the browser's HTML parser keeps as written. Invalid nesting in one template fails the build with `Hologram.TemplateSyntaxError`. Invalid nesting that only appears once templates are put together, like a component rendering a `<div>` inside another template's `<p>`, raises `Hologram.MisuseError` while rendering, on the server and in the browser.
- Never put a block element like `<div>`, `<ul>`, `<form>`, `<table>` or `<h2>` in a `<p>`, or a component that renders one. Use a `<div>` instead.
- Table rows go in `<tbody>`, `<thead>` or `<tfoot>`, cells in `<tr>`, `<col>` in `<colgroup>`. Hologram doesn't add the `<tbody>` the browser would, so `<tr>` directly in `<table>` fails the build. No text other than whitespace directly in `<table>`, `<tbody>`, `<thead>`, `<tfoot>` or `<tr>`.
- HTML elements inside `<svg>` go in a `<foreignObject>`. `<textarea>`, `<iframe>` and `<title>` (outside `<svg>`) hold text and expressions, never elements or HTML comments. Don't use `<plaintext>`.
- A line break right after a `<pre>`, `<textarea>` or `<listing>` start tag is ignored, as in HTML. Leave an empty line there if the text has to start with one. A line break at the start of an interpolated value stays.
- Never write the same attribute twice on a tag. It fails the build. Event bindings and spreads don't count.
- Write element and attribute names as the browser stores them, all lower case except the SVG and MathML names it keeps mixed-case, like `viewBox` and `linearGradient` inside `<svg>`. **Not** `tabIndex` or `<DIV>`. A wrong spelling fails the build with `Hologram.TemplateSyntaxError`, or raises `Hologram.MisuseError` while rendering for names the build can't see, like a dynamic tag's name, a spread's keys or the attributes of a component's `<path>` that another template puts inside an `<svg>`. Component names, props and `$` attributes keep their case.
- Tag names can be dynamic: `<{@module} cid="my_id" title="Hello" />` renders a component when the expression yields a component module, `<{@tag} class="heading">` renders an HTML element when it yields a string, anything else raises `ArgumentError`.
- Pair a dynamic tag with a spread when the props are data too: `<{widget.module} ...{widget.props} />`.
- Close a dynamic tag by repeating the opening expression: `<{@module}>content</{@module}>`.
- Page modules are not valid dynamic tags - a page is a root component, renderable only as the root of a page.
- Changing the module rendered under a given `cid` discards the old component's state and initializes the new one.
- A dynamic component's module must appear as a literal in code the compiler can see - a template, a client-reachable function, `init/3`, `command/3`, or code that broadcasts an action. Modules conjured at runtime (`Module.concat/1`, `String.to_existing_atom/1`, values from the database or config) are not bundled and raise on the client.
- Conditional rendering uses `{%if condition}...{/if}` and `{%if condition}...{%else}...{/if}`. **Not** `:if` attribute.
- Iteration uses `{%for item <- @items}...{/for}`. **Not** `:for` attribute.
- Hologram matches loop items by key, so each item with a key keeps its DOM node, focus, typed text and `once`/`debounce`/`throttle` state when the list changes. It keys a map or struct item by its `:id` automatically when the `:id` is an integer, a string or an identifier. An identifier is an atom like `:search`, or a tuple of an atom followed by one or more integers, strings or atoms like `{:message, 42}`, with no `nil`, `true` or `false` among its atoms. For other items, put `$key={...}` on the tag directly inside the `{%for}`: `<li $key={tag}>{tag}</li>`. **Not** `key=` or `:key=`.
- `$key` keys only the tag it's on, so a loop body that renders several tags needs one on each. It works on stateless component tags too. Hologram keys stateful components by their `cid`, and they can't take `$key`. The value must be an integer, a string, an identifier like `$key={:variant, size, color}`, or a map or struct with an `:id` that can be a key. Hologram keys a map or struct the way it would key that item automatically, so `$key={comment}` works in `{%for {comment, index} <- Enum.with_index(@comments)}`. Anything else raises `ArgumentError`. A `$key` on a tag that isn't directly inside a `{%for}`, or inside an `{%if}` there, fails the build.
- Hologram matches items without a key by position, including the items of a loop with several generators or `uniq`. When two items of one loop share a key, they fall back to position and Hologram logs a warning in the browser console.
- Escape curly braces with backslash: `\{literal\}`. Any other backslash in template text reaches the page as written, so don't double it: `"\n"` in a script stays `"\n"`.
- Raw output (no processing): `{%raw}...{/raw}`.
- Hologram still evaluates expressions and blocks inside an HTML comment. When you comment out template code, wrap it in a raw block: `<!-- {%raw}...{/raw} -->`. If that code has a raw block of its own, escape the end of the inner block: `\{/raw}`.
- A block can't go inside an attribute or prop value. Use an expression: `class={if @active? do "active" end}`. **Not** `class="{%if @active?}active{/if}"`.
- When an attribute expression evaluates to `nil` or `false`, the attribute is not rendered at all.
- Spread a map or keyword list as attributes or props with `...{expr}`: `<div ...{@html_attrs}>`, `<MyComponent ...{@props} />`. **Not** HEEx's `{@rest}` - the `...` marker is required.
- Spreads and named attributes resolve by position, last one wins: a literal before a spread is a default, a literal after it is forced.
- On elements, spread keys dasherize (`user_id` renders `user-id`) and nested maps or keyword lists compose dash-joined names (`data: [user_id: 1]` renders `data-user-id="1"`). On components, keys match declared prop names verbatim and values stay raw terms.
- Event bindings (`$`-prefixed keys) can't be spread and raise `ArgumentError` - write them as literal attributes.
- To forward arbitrary attributes through a wrapper component, declare a map prop (`prop :html_attrs, :map`) and spread it onto the inner element: `<button class="fancy" ...{@html_attrs}>`.
- Interpolated expressions in text content and HTML attributes are automatically HTML-escaped to prevent XSS. `<script>` and `<style>` are the exceptions, below.
- Inside a `<script>` element an interpolated expression is escaped as the text of a JavaScript string literal instead, so write it between quotes - `"{@value}"`, `'{@value}'` or `` `{@value}` `` - and the script receives the value exactly as it is; it can never end the script element or the literal. Bare interpolation (`var x = {@value};`) puts the value in code position, where escaping cannot protect it. A value of `alert(1)` runs. A value holding a quote or a `<` becomes a syntax error that stops the script. Write one only for code your own application generates, such as a number or a boolean, and never for anything coming from a user, a request or a database.
- Inside a `<script>` with a JSON `type` (`application/json`, `text/json`, `importmap`, `speculationrules` or any type ending with `+json`, like `application/ld+json`), values are escaped as JSON instead. Encode a whole document in `init/3` with `JSON.encode!/1` and interpolate it without quotes: `<script type="application/ld+json">{@json_ld}</script>`. Or write the JSON in the template with its braces escaped and put values between double quotes: `\{"name": "{@name}"\}`. Without quotes, interpolate only complete JSON your own application encoded, never a user's text. Scripts of every other type keep the JavaScript escaping.
- A `<script>` or `<style>` can only hold text. An element or an HTML comment in one written with a dynamic tag, like `<{"script"}>`, raises `Hologram.MisuseError`.
- Inside a `<style>` element values are escaped as in a JavaScript script, but for CSS. The stylesheet you write reaches the page as spelled, so a child combinator stays a `>`, and an interpolated expression is escaped as the text of a CSS string literal. Between quotes - `"{@value}"` or `'{@value}'` - the stylesheet gets the value exactly as it is, and no value can end the literal or the element. Escape the braces of a CSS rule as `\{` and `\}`, or wrap the stylesheet in a `{%raw}...{/raw}` block. Bare interpolation (`color: {@value};`) puts the value in code position, where most CSS passes through unchanged, so a generated fragment can be interpolated whole; a newline, a quote or a `<` in it becomes a CSS escape sequence that drops the declaration. As with a script, write one only for values your own application produced.
- To output HTML as markup (rendered Markdown, CMS content), mark it with `trust_html/1` and interpolate it as an element's content: `put_state(component, :body, trust_html(html))`, then `<article>{@body}</article>`. **Not** `Phoenix.HTML.raw/1`, whose `{:safe, ...}` tuple raises. It isn't sanitized, so sanitize anything a user wrote first; `<script>` elements are removed. It raises in an attribute, a prop value made of several parts, an HTML comment and inside `<script>`, `<style>`, `<textarea>` or `<title>`, and while rendering (`Hologram.MisuseError`) when it isn't valid where it's placed, like a `<div>` inside a `<p>`. A command whose params hold it fails before it runs. Send the HTML as a string and mark it in the command.

## Components

- Components use `use Hologram.Component`. **Not** `use Phoenix.Component` or `use Phoenix.LiveComponent`.
- Define props with `prop :name, :type` or `prop :name, :type, default: value`.
- Available prop types: `:any`, `:atom`, `:boolean`, `:bitstring`, `:float`, `:function`, `:integer`, `:list`, `:map`, `:pid`, `:port`, `:reference`, `:string`, `:tuple`.
- Prop options are `default:`, `from_context:`, `required:` and `values:`. Any other option is a compile error, so a typo like `defualt:` fails the build instead of being ignored.
- Source props from context: `prop :user, :map, from_context: :current_user`.
- Require a prop with `prop :size, :atom, required: true`. It can't be combined with `default:` (a prop with a default is never missing), but it can be combined with `from_context:` (the context must then supply it).
- Restrict a prop to a set of values with `prop :size, :atom, values: [:small, :large]`. A `default:` outside its own `values:` list is a compile error.
- A missing required prop is caught at compile time wherever a template writes the component out, and so is any value the compiler can evaluate without running anything: plain text with no interpolation, or a literal - including composites like `{[:small, :large]}` and `{%{size: :small}}`.
- Everything else is checked while rendering and raises `Hologram.PropError`: a `...{@props}` spread, a `<{@module} />` dynamic tag, a `from_context:` prop, an interpolated value (`size="a{@b}"`), and any expression, including one nested inside an otherwise literal value (`{[:small, @other]}`).
- Read a prop in an action with `component.props.name`. Defaults and context-sourced props are in there too, and so is `cid`.
- Declare state with `state :name, :type` or `state :name, :type, default: value`. The default is in the state before `init/3` or `init/2` runs, so a component whose state starts as constants needs no `init`.
- The only state option is `default:`. Any other option is a compile error.
- A nested update like `put_state(component, [:form, :email], value)` needs only `:form` declared.
- Stateful components require a `cid` attribute: `<MyComponent cid="my_id" />`. Without `cid`, the component is stateless.
- Each stateful instance is initialized exactly once: `init/3` (props, component, server) runs when its lifecycle starts during server-side page rendering, `init/2` (props, component) when it is dynamically added to an already-loaded page. The one exception: when a layout's or component's `init/3` logs the user in or out, Hologram can render the page again, and each `init/3` that the second render reaches runs again.
- `init/3` can return a `Component` struct, a `Server` struct, or a `{component, server}` tuple.
- Both `init/3` and `init/2` are optional.
- Use `<slot />` for child content. **Not** `<:slot>` or `inner_block`.
- Templates can be defined as a `template/0` function with `~HOLO` sigil, or in a colocated `.holo` file (same name, same directory).
- Colocated `.holo` files contain only markup, without the `~HOLO` sigil wrapper.

## Pages

- Pages use `use Hologram.Page`. **Not** `use Phoenix.LiveView`.
- Every page except an error page must define a route: `route "/path"` or `route "/path/:param"`.
- Every page must specify a layout: `layout MyApp.MainLayout` or `layout MyApp.MainLayout, prop: value`.
- Pages are always stateful and always initialized server-side with `init/3` (params, component, server).
- `init/3` receives URL params, not props. Use `param :name, :type` to declare typed params. A param the route names comes from the path, any other declared param from the query string.
- Supported param types: `:atom`, `:float`, `:id`, `:integer`, `:string`. `:id` takes only an entity ID, 22 letters and digits.
- `param` takes one option, `default:`, and only on a param the route doesn't name: `param :page, :integer, default: 1`. A default on a route param, or one that doesn't fit the type, fails the build (`nil` fits every type). A query param with no default is required, and a request without it raises `Hologram.ParamError`.
- An empty query value (`?category=`) counts as missing and gets the default. A query value that can't be cast raises `Hologram.ParamError`, like a route param, and so do values that aren't valid UTF-8 and numbers with anything after them (`2abc`, in route params too). Undeclared query params are ignored. A route param wins over a query param of the same name.
- A page's `init/3` can end the request instead of rendering: set a status with `put_status` or `put_redirect` on `server`. The template and layout then don't run. An error status with no body (`put_status(server, :not_found)`) shows the app's error page for that status. To send your own body instead, use `put_response_header` with a `content-type`, `put_response_body`, then `put_status`. **Never** do this in a component's or layout's `init/3`, where a status raises - use the page's `init/3` or middleware. A status raises in a command too. To deny a single command, check in the command and put an action that shows the user why or navigates. Use middleware for a check that covers all of a page's or component's commands.
- Define an error page with `use Hologram.ErrorPage`, a layout and a status: `status :not_found`, `status 404`, `status [:unauthorized, :forbidden]`, or `status :any` for every 400..599 status no other error page names. **Never** give it a `route` or `param`, and never link or redirect to it (`page_path`, `Link`, `put_page` and `put_redirect` raise).
- An error page works like any page otherwise. Read its `status`, an integer, as `@status` in the template, `params.status` in `init/3` and `component.props.status` in an action. Its `init/3` and its middleware on the page render can't set a status or redirect (raises `Hologram.MisuseError`), and it can't have a state entry named `status`. Pass it data from the requested page's middleware or `init/3` with `put_stash`. It isn't shown for URLs no route matches or for a status set by a command's middleware.
- An exception in a page request (middleware, any `init/3` or template, building the response) shows the error page for 500, always with a 500 status, whatever status the exception declares. For a missing record use `Repo.get` and `put_status(server, :not_found)`, **not** `Repo.get!`, which shows the 500 page. Nothing the failed request put on `server` applies or reaches the error page, the stash included. Hologram raises the exception again after it sends the error page, so logs and error trackers get it, but `handle_errors/2` of a `Plug.ErrorHandler` around Hologram doesn't run. Exceptions in URL param casting or from a missing required query param, in plugs before Hologram, in commands and while the response is being sent don't show an error page.
- A page's params are its props, so an action reads a URL param with `component.props.name`, the same way a component reads a prop.
- Declare page state with `state :name, :type`, the same way as in a component. A state key can't share a param's name.
- The page's component ID (cid) is always `"page"`. Use `target: "page"` to target actions at it.
- Hologram uses a search tree router, not ordered routing. Static segments always match before parameterized ones. You cannot have two ambiguous parameterized routes at the same level (e.g. `/:username` and `/:post_slug`) - use distinct prefixes instead.

## Layouts

- Layouts are regular components using `use Hologram.Component`. There is no special layout module or macro.
- A layout template **must** include `<Hologram.UI.Runtime />` inside the `<head>` tag.
- A layout template **must** include `<slot />` where page content will be inserted.
- The layout's component ID (cid) is always `"layout"`. Use `target: "layout"` to target actions at it.
- Pass props to layouts via `layout MyApp.MainLayout, prop: value` or via page state named like the layout's props, declared with `state` and put in the page's `init/3`.
- `<script>` elements in layouts and templates get the page's Content Security Policy nonce automatically, so inline and third-party scripts need nothing. Don't write a `nonce` attribute yourself, since Hologram drops it. The policy blocks inline `on*` handler attributes and `javascript:` URLs, so use event bindings like `$click`.

## Assets

- Link static files with `asset_path("assets/css/app.css")`. The path is relative to `priv/static`, with no leading slash. **Never** hardcode `/assets/...`, since in a release `asset_path/1` returns a copy whose name includes a hash of its content.
- `asset_path/1` raises `Hologram.AssetNotFoundError` for a file that isn't in `priv/static`.
- Outside `dev`, `asset_path/1` knows only the files present at boot. Link files written at runtime, like user uploads, with a plain path.
- Link stylesheets in the layout's `<head>`: `<link rel="stylesheet" href={asset_path("assets/css/app.css")} />`.
- Root-level files like `/favicon.ico` and `/robots.txt` take a plain path, not `asset_path/1`.

## Events

- Bind events with `$` prefix: `$click`, `$click_outside`, `$change`, `$submit`, `$blur`, `$focus`, `$drag_start`, `$drag`, `$drag_enter`, `$drag_over`, `$drag_leave`, `$drop`, `$drag_end`, `$key_down`, `$key_up`, `$mouse_move`, `$pointer_down`, `$pointer_up`, `$pointer_move`, `$pointer_cancel`, `$resize`, `$scroll`, `$reach_bottom`, `$reach_left`, `$reach_right`, `$reach_top`, `$select`, `$transition_end`, `$transition_start`, `$transition_run`, `$transition_cancel`. **Not** `phx-click` or `phx-change`.
- Text syntax (actions only): `$click="my_action"`.
- Shorthand with params (actions only): `$click={:my_action, key: value}`.
- Longhand (actions or commands): `$click={action: :my_action, target: "cid", params: %{key: value}}`.
- Trigger commands with longhand: `$click={command: :my_command, params: %{key: value}}`.
- Delays (actions only): `$click={action: :my_action, delay: 1000}`.
- A binding that resolves to no operation is disabled: nothing dispatches and the browser's native default proceeds (no `preventDefault`, no `stopPropagation`). Covers a `nil` whole value (`$click={nil}`), a `nil` shorthand name slot (`$click={nil, x: 1}`), and a `nil` longhand `action:`/`command:` key (`$click={action: nil}`). The value is read at event time, so a re-render can enable or disable the binding: `$click={if @editable do :save end}`.
- Conditionals inside template braces need the `do...end` form: `{if @editable, do: :save}` fails the build (template braces are tuple braces, making the call ambiguous), `{if @editable do :save end}` works.
- Valid targets: `"page"`, `"layout"`, or a component's cid string. Default is the containing stateful component.
- Event data is available in `params.event` inside the action/command handler.
- A `$click` binding does not fire on a modified click (`Alt`, `Ctrl`, `Command`, or `Shift` held) - Hologram leaves the event to the browser so the user's shortcut (e.g. open in a new tab) still works.
- `$change` on an input fires on every keystroke (text inputs) or on selection change (checkboxes, radios, selects). On a form element, it fires on field blur.
- Bind global events (not tied to any element, e.g. a global keyboard shortcut) with the `<window>` or `<document>` tag, which attaches to the global `window` or `document`: `<window $key_down.ctrl+k="open_palette" />`. They render nothing and reuse the same `$event` syntax, key filters, and modifiers as element bindings.
- A `<window>` or `<document>` binding follows the same targeting rules as a regular element and accepts only event bindings (any other attribute fails the build). Its listener lives only while the tag renders, so one behind a conditional listens only while that condition holds.
- Use `<window>` for window events (resize, scroll) and `<document>` for document events (tab visibility). Bubbling events like keyboard and pointer reach both, so either tag works for a global shortcut.
- `$click_outside` fires when a click lands anywhere outside the bound element and its descendants - for dismissible UI like dropdowns, popovers, modals, and menus. A click on or inside the element does nothing. Usually rendered only while the element is open (behind a conditional) so it listens for outside clicks just then. Its action runs before the clicked element's own action, unless it has a delay or its component is still running an action that awaits a `Task`. The params of the clicked element still hold the values from before it, so compute a value that depends on the current state (e.g. a toggled flag) in the action, not in the binding.
- A file input inside the part that a `$click_outside` action removes never runs its `$change` action, and a `<select>` there can close before the user picks an option. Bind `$click_outside` to an element that contains both the opening button and the removed part.
- `$resize` fires when the bound target's size changes (no initial dispatch on first render) - bind it to an element to track that element, or to `<window>` for the browser window. For an element, `params.event` has `border_box_size`, `content_box_size`, and `device_pixel_content_box_size`, each a `%{block_size, inline_size}` map (the device-pixel one is `nil` where unsupported - notably Safari and all iOS browsers). A window resize has an empty payload (the native event provides no size data). It fires rapidly, so pair it with `throttle(ms)` or `debounce(ms)`.
- `$scroll` fires when a scrollable element, or the page, is scrolled - bind it to an element to track that element, or to `<window>` / `<document>` to track the page. `params.event` has `scroll_left` and `scroll_top`. It fires rapidly, so pair it with `throttle(ms)` or `debounce(ms)`.
- Drag and drop events (`$drag_start`, `$drag`, `$drag_enter`, `$drag_over`, `$drag_leave`, `$drop`, `$drag_end`) bind native drag and drop. The dragged element needs `draggable="true"`. `params.event` has the mouse fields plus `data_transfer`: `data` (type => string, filled only on `$drag_start` and `$drop`), `drop_effect` (`:none | :copy | :move | :link`), `effects_allowed` (`%{copy: bool, link: bool, move: bool}`), `files` (`%Hologram.File{path: path}` structs, on `$drop` only), `items` (`%{kind: :string | :file, type: string}`), `types`. For in-page drags, keep the dragged item in state from `$drag_start` instead of reading `data` during the drag.
- An enabled `$drop` makes the element a drop target: Hologram cancels its `$drag_enter`/`$drag_over` events and prevents the drop's default (`$drop.allow_default` lets the browser open the file or link). `$drop={nil}` leaves it alone. `$drag_enter`/`$drag_leave` fire only when the drag crosses the element's own edge, and no `$drag_leave` follows a drop.
- Set what a drag carries with `$data_transfer` (never in an action, the browser accepts it only while the event runs): `$data_transfer={data: %{"text/plain" => @task.title}, effects_allowed: :move, image: %{ref: {:task_preview, @task.id}, x: 16, y: 16}}` on the dragged element, `$data_transfer={drop_effect: :move}` on a tag with `$drop`. `nil` in `data` removes a type, `effects_allowed` takes an atom or a list, the image element must be rendered (off-screen is fine). `<window>`/`<document>` take only `drop_effect`. Nested: the nearest declaring element wins, outer ones add nothing.
- A dropped `%Hologram.File{}` exists only in the browser tab it was dropped in, and its path doesn't survive a reload. Sending one to the server in a command is coming soon. `Path.basename(file.path)` and `MIME.from_path(file.path)` give the name and type.
- `$reach_bottom`, `$reach_left`, `$reach_right`, `$reach_top` fire when a scroll container is scrolled so the matching edge comes into view (the basis for infinite scroll, load-more, pull-to-refresh) - bind them to the scrolling element, one per edge. They carry no `params.event` data (a pure trigger). Each also fires on mount when its edge is already in view, and again each time the content grows while the edge stays in range, so resolve the binding to `nil` to stop it (e.g. at end-of-data). For loads that take time, turn it off during the load too, with `$reach_bottom={if @more? && !@loading? do :load_more end}`, and turn it back on in the same update that adds the items. Keep a loading row outside the scroll container, since inside it counts as added content. It doesn't fire when a shorter list replaces the current one while the edge stays in range (e.g. after a tab or filter change), so the action that switches lists should load enough items to put the edge out of range (by default, content more than twice the size of the container), or all of them if there are fewer. Append `within(<distance>)` to fire ahead of the edge - a length (`200px`) or a percentage of the container (`50%`), with a default of `100%` (the container's height for top/bottom, its width for left/right). Edges are the visual ones in every layout, `column-reverse`, `row-reverse` and `direction: rtl` containers included.
- Keyboard events (`$key_down`, `$key_up`): `params.event` has `key` (e.g. `"k"`, `"Enter"`, `"ArrowUp"`), `code`, `alt_key`, `ctrl_key`, `meta_key`, `shift_key`, `repeat`. Keyboard events that carry no key (Chromium sends them on autofill, scripts can dispatch them as a plain `Event`) are ignored, so `key` is always a string.
- Filter keyboard events to a key with a dot: `$key_down.enter="submit"`; combine modifiers with `+`: `$key_down.ctrl+enter="send"`. Works on `$key_down` and `$key_up`, case-insensitive, and matches a superset (extra held modifiers do not block it).
- Filter keys: letters/digits as the character (`k`, `7`); modifiers `alt`/`ctrl`/`meta`/`shift` (only when combined with a key); named keys (`arrow_up`, `enter`, `escape`, `space`, `tab`, `f1`-`f12`, ...); symbol keys as alias words (`slash`, `period`, `comma`, `minus`, ...) **not** raw characters.
- Key filters are validated at compile time - a misspelled key like `$key_down.entr` fails the build, **not** a silent runtime no-op.
- For runtime-determined keys, bind bare `$key_down` and match `params.event.key` in the handler.
- The same event can be bound more than once on one element - each `$event` attribute is an independent binding with its own modifiers, timer, and window, and bindings for the same event run in written order. Pairing a plain binding with a debounced one keeps state current on every event while debouncing only the expensive work: `$change="update_query" $change.debounce(300)="run_search"` (the typeahead pattern). Windows can also be layered - `debounce(250)` next to `debounce(1000)` stages cheap and expensive work.
- Debounce high-frequency events by appending `debounce(ms)`, coalescing a burst into one trailing dispatch that carries the last event's data: `$change.debounce(300)="search"`. Bare `debounce` uses a 250ms default. Works on any event, combines with key filters (`$key_down.enter.debounce(300)`), each binding keeps its own timer, and the window is validated at compile time (`$change.debounce(0)` fails the build).
- `debounce` is an event modifier (gates whether and when an event dispatches) - distinct from the `delay` action option (postpones an already-decided dispatch, also settable via `put_action`).
- A pending debounced dispatch resolves early at lifecycle boundaries: it fires immediately when the bound element loses focus (the burst is over) and when the enclosing form is submitted (the submit action observes fresh state, with no trailing dispatch afterward), and it is dropped without firing when the user navigates to another page. Debounce is a pure timing concern - it changes when the dispatch happens, never what the app observes at a boundary.
- Throttle high-frequency events by appending `throttle(ms)`, dispatching at most once per `ms` while events keep firing - the first immediately (leading edge) and the latest of each window on the trailing edge: `$mouse_move.throttle(100)="track"`. Bare `throttle` uses a 100ms default. Works on any event, combines with key filters, each binding keeps its own window, validated at compile time. Cannot be combined with `debounce` on one binding (opposite strategies, fails the build).
- `throttle` caps the dispatch rate during continuous activity, while `debounce` waits for it to stop and dispatches once - throttle for live updates (cursor, drag, scroll), debounce for a final value (search after typing stops).
- Like a pending debounced dispatch, a trailing dispatch held inside an open throttle window is dropped when the user navigates to another page - it never fires into a page it was not meant for.
- Append `once` to fire a binding a single time then stop - one-shot buttons, `$submit.once` against a double-submit, lazy-load on first reach: `$click.once="confirm"`. Works on every event and combines with `debounce`/`throttle` (the single debounced or throttled dispatch fires, then it stops). A spent binding still suppresses the native default and stops propagation per its modifiers - only the action stops dispatching. It is a precise guarantee scoped to the binding's target: an element binding re-arms only when the element is removed and re-added as a fresh DOM node (a re-render keeps it spent, and in a `{%for}` list it stays with an item that has a key, firing again only when the key changes, or with the element matched by position when the item has no key), while a `<window>`/`<document>` binding keys on the global target and so fires once for the page without re-arming. For at-most-once over the page lifetime regardless of re-creation, drive it from state instead.
- Append `allow_default` so Hologram does not call `preventDefault` for that binding, letting the browser's native default run while the action still dispatches: `$submit.allow_default="track"`. Hologram calls `preventDefault` by default only on `$submit` and `$drop` (and the drag events of a drop target), so `allow_default` is meaningful only there - e.g. a form that posts to an external endpoint you also want to track. Composes with key filters, `stop_propagation`, `debounce`, and `throttle`.
- Append `prevent_default` so Hologram calls `preventDefault` for a binding - since only `$submit` and `$drop` are prevented by default, this is how you prevent the native default on any other event: `$key_down.enter.prevent_default="send_message"` fires the action without Enter inserting a newline or submitting the form. Only affects cancelable events (no-op on `$change`, `$input`, `$select`, `$scroll`, `$resize`, `$focus`, `$blur`, `$pointer_cancel`, `$drag_leave`, `$drag_end`, `$transition_*`). `$drag_start.prevent_default` cancels the drag. It is the mirror of `allow_default`, and the two cannot combine on one binding (fails the build). Composes with key filters (only the matched key is prevented), `stop_propagation`, `debounce`, and `throttle`.
- Append `stop_propagation` to stop the event at the bound element, so ancestor bindings no longer fire while the action still dispatches: `<button $click.stop_propagation="delete_card">` inside a `$click` card fires only the button's action. Hologram never stops propagation on its own. A stopped event also never reaches `<window>`/`<document>` bindings. `$click_outside` still sees a stopped click, so a click on such an element outside an open popover dismisses it. Composes with key filters (on keyboard events, propagation stops only for matching keys), `allow_default`, `prevent_default`, `debounce`, and `throttle`.
## Actions

- Actions are client-side. Define with `def action(name, params, component)`. **Not** `handle_event`.
- Actions must return a `%Component{}` struct. Chain operations with `|>`.
- Update state: `put_state(component, :key, value)` or `put_state(component, key: val1, key2: val2)`. Every top-level key must be declared with `state`.
- Nested state update: `put_state(component, [:path, :key], value)`.
- Trigger a command: `put_command(component, :cmd_name)` or `put_command(component, :cmd_name, param: value)`.
- Navigate: `put_page(component, PageModule)` or `put_page(component, PageModule, param: value)`.
- Update context: `put_context(component, :key, value)`.
- Chain another action: `put_action(component, :action_name)` or `put_action(component, :action_name, param: value)`. A chained action with no `delay` runs right after the current one, before the browser paints. The browser paints once the chain has finished, or while one of its actions awaits a task. To update the page between other steps, give the chained action a `delay`.
- Delays are available for actions only (not commands): `put_action(component, name: :my_action, delay: 750)`.
- A component's actions run one at a time, in dispatch order, and each sees the state the previous one left. An action that awaits a `Task` holds back later actions for that component only - other components keep running. If the user has moved to another page by the time an awaiting action finishes, its whole result is dropped. That includes its state update and what it put with `put_action`, `put_command` or `put_page`, even when the new page has a component with the same cid, such as `"page"` or `"layout"`.

## Commands

- Commands are server-side. Define with `def command(name, params, server)`. **Not** `handle_event` or `handle_info`.
- Command params can't hold a function, captures like `&String.length/1` included, or a stream over something the server holds, like `%File.Stream{}`. Send an atom and choose the function for it in the command, or send the data itself.
- Check a command param's type before relying on it, for example with `is_list/1` before going through a list.
- Commands must return a `%Server{}` struct. Chain operations with `|>`.
- Commands are always executed asynchronously.
- Trigger a client action from a command: `put_action(server, :action_name)` or `put_action(server, :action_name, param: value)`.
- The action a command puts runs on the page the command was sent from; it is dropped if the user navigates to another page before it runs. The command's server-side effects (session, cookies, broadcasts) still apply.
- Manage session: `put_session(server, :key, value)`, `get_session(server, :key)`, `delete_session(server, :key)`.
- Manage cookies: `put_cookie(server, "key", value)`, `get_cookie(server, "key")`, `delete_cookie(server, "key")`.
- A command can take up to 8,000,000 bytes of JSON, and no setting changes that yet. The endpoint's `Plug.Parsers` limit doesn't apply, but a proxy has to let that much through to `/hologram/command`. Decoding a command may take up to 128 MB of memory, so a big list, or text with many quotes or line breaks, can be refused earlier. Its params hold at most 500 regexes, with 1,000,000 bytes of source in total. A command over a limit doesn't run, no action tells the app, and the browser raises an error like `command failed: the command takes more than the limit of 8000000 bytes`. Split big data between several commands.
- Commands can be triggered from templates via longhand event syntax or from actions via `put_command/2`/`put_command/3`.

## Navigation

- Use `Hologram.UI.Link` for navigation links: `<Link to={MyPage}>text</Link>`. **Not** `<.link navigate={...}>` or `live_redirect`.
- With params: `<Link to={MyPage, id: 123}>text</Link>`.
- `Link`, `put_page` and `put_redirect` put route params in the path and the page's other params in the query string, sorted by name. A query param that is `nil`, `""` or equal to its default is left out. Pass values in the param's type (`page: 2`, **not** `page: "2"`). Links don't cast before comparing with the default, so `page: "01"` writes `?page=01`. Building the URL raises for a missing, `nil` or `""` route param or required query param, an undeclared param, and a value that isn't an atom, number or string.
- Programmatic navigation from actions: `put_page(component, MyPage)` or `put_page(component, MyPage, id: 123)`.
- Hologram prefetches pages on `$pointer_down` for near-instant transitions. Only a press with the main mouse button or the first finger, with no modifier key held, prefetches. A right-click, a middle-click or a Shift+click doesn't.
- Navigating to a page loads it fresh from the server. Back/forward restores a page as the user left it, except after a login or logout: then the page renders fresh and its middleware runs. It also renders fresh after a deploy that changed the page's code, the runtime, the data model or any struct, once the tab has loaded the new code. A page is restored only under the URL it was left at, query string included. Moving between entries your own JavaScript pushes for the page on screen leaves it as is. Coming back to one from another page restores the state saved under its URL, or renders fresh. Jumps to a `#fragment` are left to the browser.

## Forms

- Use standard HTML `<form>`, `<input>`, `<select>`, `<textarea>` elements. **Not** Phoenix form helpers (`to_form`, `<.simple_form>`, `<.input>`).
- **Synchronized inputs** use `value={@state_var}` + `$change="handler"` on the input element. The component state is the single source of truth.
- **Non-synchronized inputs** omit `$change` on the input. Access values via form-level `$change` or `$submit` handlers from `params.event`.
- Text inputs, textareas, and selects sync with the `value` attribute. Checkboxes and radio buttons sync with the `checked` attribute.
- Input-level `$change` on text inputs fires on every keystroke. Form-level `$change` fires on field blur.
- `$submit` event data contains all form field values as a map: `params.event` => `%{field_name: value}`.
- Elixir validation code (including Ecto changesets) runs both client-side and server-side since Hologram runs Elixir in the browser.

## DOM

- **Focus** is driven from state with `$focused={expr}`: the element takes focus when it appears with the expression true or when the expression turns true, and loses it when it turns false. An unchanged value never moves focus, so clear the state in a `$blur` handler to let the same element be focused again. **Not** `.focus()` through JS interop.
- When several elements ask for focus in one render, the first in document order that can take focus gets it. The first page load renders `$focused={true}` as `autofocus`.
- Plain `autofocus` also works on a page reached by client-side navigation and on an element a re-render inserts. Don't combine it with `$focused` on one element (fails the build). A navigated-to page that declares no focus starts with nothing focused.
- `$focus` and `$blur` fire only for focus changes the user (or JS interop) makes, never for focus Hologram moves.
- `$focus` is an event, `$focused` is state: `$focus={true}` fails the build, and a binding that evaluates to `true` raises when the event fires. `$focused` on a component tag does nothing, so set it on an element inside the component.
- **Element refs** name an element for JS interop: `<ul $ref="messages">` or, in a loop, `<li $ref={:message, message.id}>`, then `JS.element(:messages)` or `JS.element({:message, 42})` in an action. A ref is an identifier, never an Elixir reference from `make_ref/0`. `$ref="name"` is the atom `:name`, and a ref can come from state or props: `$ref={@list_ref}`. **Not** `id=` plus `JS.call(:document, :getElementById, [...])`.
- Refs are page-wide, and two elements rendered under one ref raise. An atom ref like `:search` inside a `{%for}`, twice in a template, or in a component rendered twice fails the build, so give loop items tuple refs like `{:item, item.id}`. Elements in `{%if}`/`{%else}` branches don't clash.
- `$ref` goes on an element. On a component tag it fails the build, so pass the ref as a prop. It fails on `<slot>`, `<window>`, `<document>` and `<html>` too. `:window` and `:document` are built-in refs.
- Keep the ref in state, never the element. An action can't look up an element its own state change renders, so look it up in a chained action with `put_action/2`. `JS.element/1` in a template fails the build.
- Direct DOM manipulation via JS interop is preserved across Hologram re-renders, as long as the container element stays in the template.
- Tags other tools put directly in `<head>` or `<body>` before the first render, like a dev toolbar's `<script>` or an extension's `<div>`, stay where they are, and so do attributes Hologram didn't render on `<html>`, `<head>` and `<body>`. When one of Hologram's own tags is missing, Hologram can take a tool's tag of the same kind in its place. The first render removes nodes added inside elements Hologram renders, except inside trusted HTML, whose nodes stay as they are until its HTML changes. Where Hologram's own live reload runs, it removes Phoenix's live reload iframe.

## Context

- Context shares data down the component tree without prop drilling. **Not** a global store.
- Set context: `put_context(component, :key, value)` in actions or init functions.
- Namespaced keys to avoid conflicts: `put_context(component, {MyModule, :key}, value)`.
- Access context via props: `prop :user, :map, from_context: :current_user`.
- Context values are available to all descendant components, not siblings or ancestors.
- Prefer props for data passed to direct children. Use context for deeply nested data sharing.

## Middleware

- Middleware is reusable server-side logic that runs before a page renders (before `init/3`) and before commands execute - for authentication, authorization, request enrichment, rate limiting, audit logging. **Not** Phoenix `Plug` or router pipelines.
- Modules use `use Hologram.Middleware`. Three forms: an **inline function** on a page/component, a **leaf** module (does the work), or a **composite** module (combines other middleware).
- Inline: attach with `middleware :name` and define a public `def name(server, opts)` on the same page/component.
- Leaf: a `use Hologram.Middleware` module that defines `def call(server, opts)`.
- Composite: a `use Hologram.Middleware` module that declares a sub-chain with `middleware ...` lines and omits `call/2` (generated for you). It attaches anywhere a leaf can, including inside another composite.
- Attach to a page or component with `middleware SomeModule` or `middleware :some_function`, each with optional keyword opts (`middleware SomeModule, role: :admin`). Declarations run top to bottom.
- Every middleware receives and returns a `%Server{}` struct - the same one `init/3` and commands use. The `Server` helpers (`put_status`, `put_redirect`, `put_session`, `put_stash`, `get_request_header`, ...) are imported unqualified.
- Read the incoming request as `Server` struct fields: `method`, `scheme`, `host`, `port`, `path`, `query`, `raw_query`, `params`, `ip`. `params` is the same map the handler gets: the page's cast params on a page load, the command's params as the client sent them on a command. The fields are **not** authenticated - `host` is client-supplied and spoofable, so validate it against an allowlist before any security decision and never build security-sensitive URLs (password-reset links, emails) from it.
- Set or clear the authenticated user with `put_user_id(server, user_id)` / `delete_user_id(server)` (persisted to the session) - the canonical login/logout mechanism. A user id is a UTF-8 string or an integer.
- Log in and out in a command, or in middleware shared through a base page module (`__using__` with `use Hologram.Page`, the `middleware` line and the `layout`). **Not** in a layout's or component's `init/3`: Hologram logs a warning there, and a later version will raise. If the app has a user entity, or the page has read entities by then, Hologram also renders the page again for the new user, so writes and emails in the page's `init/3` happen twice.
- Middleware reads and writes entities as the user the request arrived with, also after a `put_user_id` earlier in the chain.
- Stop the chain by setting a status - `put_status(server, :forbidden)`, `put_status(server, 403)`, or `put_redirect(server, MyApp.LoginPage)`. There is no separate `halt`: a non-nil status is the signal, checked after each middleware returns (it does not abort on the spot). A page's `init/3` can end the request the same way. A component's or layout's `init/3` and a command can't: a status set there raises. On a page request, an error status with no body shows the app's error page for it. When middleware ends a command, a redirect opens its target, a 2xx leaves the page as it is, and an error status leaves the page as it is and is reported in the browser as an uncaught `command failed: 403`. **Never** pass a user-supplied URL to `put_redirect` unchecked: Hologram refuses to open a `javascript:` target, but other schemes and other sites go through.
- Response headers set with `put_response_header` / `append_response_header` go out with every response the request ends in - the rendered page, a navigation, a command's reply, or a terminal response - not only with terminal ones. An error page shown in place of a terminal response drops the ones that describe the body that response meant to send, and its `content-security-policy`. The Error Pages docs list them. A `content-type` describes the body, and a `content-security-policy` is set in config, so each is allowed only on a response that middleware or a page's `init/3` ends with `put_status`. Anywhere else it raises. When middleware ends a command with a redirect or a 2xx, or after changing subscriptions, Hologram writes the body itself and drops both.
- Pass data downstream with `put_stash(server, :key, value)`, read later with `get_stash` in middleware, `init/3`, or commands.
- Dispatch is flat: page middleware covers the page render and the page's own commands; component middleware covers only that component's commands. A page's middleware does **not** cover its components' commands - attach the gate to the component (or a shared composite) to protect them. A check that reads `server.params` runs on commands too, so send every param it reads with each command, read it with `server.params.project_id` (raises when missing), not `server.params[:project_id]` (gives `nil`), and give a param one meaning everywhere (`project_id`, not `id`). Look up the command's own record within what was checked.
- Compose without a global registry: a base module's `__using__` can inject `middleware` lines into every page/component that uses it (parent first, then child). There is no forced global middleware list - app-wide concerns are plugged into the pages/components that need them.

## Session

- Session is server-side secure storage. Use it in `init/3` and commands only.
- Read: `get_session(server, :key)` or `get_session(server, :key, default)`.
- Write: `put_session(server, :key, value)`.
- Delete: `delete_session(server, :key)`.
- Session keys must be atoms or strings (atoms are converted to strings, so `:locale` and `"locale"` address the same value).
- `put_session` and `delete_session` raise for Hologram's own keys, `:hologram_csrf_token`, `:hologram_identity_stamp`, `:hologram_session_id` and `:hologram_user_id`.
- Sessions can store any Elixir data type (maps, lists, tuples, etc.).
- Record the logged-in user with `put_user_id/2`, not a session key of your own. Hologram knows the user only through it, for the Back/forward check and realtime subscriptions.
- Session data cannot be read by client-side code. Use cookies if you need client-side access.

## Cookies

- Cookies are managed server-side. Use them in `init/3` and commands only.
- Cookie keys must be **strings** (not atoms).
- Read: `get_cookie(server, "key")` or `get_cookie(server, "key", default)`.
- Write: `put_cookie(server, "key", value)` or `put_cookie(server, "key", value, opts)`.
- Delete: `delete_cookie(server, "key")`.
- Cookies can store complex Elixir data structures (maps, lists, etc.) - Hologram handles encoding/decoding automatically.
- `put_cookie` raises `Hologram.MisuseError` for a value holding a function, a `%Hologram.File{}`, HTML marked with `trust_html/1` or a stream over something the server holds (`%File.Stream{}`, database streams), at any depth. Hologram drops a cookie that can't be decoded or holds such a value from `server.cookies` and logs a warning, so `get_cookie` returns `nil` or the default for it.
- Default cookie options: `http_only: true`, `path: "/"`, `same_site: :lax`, `secure: true`.
- Custom options: `http_only`, `path`, `same_site` (`:strict`, `:lax`, `:none`), `secure`, `max_age`, `domain`.
- Use sessions for sensitive data. Use cookies when you need client-side access or specific cookie behavior.
- The data layer sets a cookie of its own, `hologram_replica`, while an `increment` or `decrement` waits for the server's answer. Hologram leaves it out of `server.cookies`. Don't use that name for your own cookie.

## Realtime

- Realtime lets server-side code push actions to connected clients without polling. A broadcast dispatches an action that runs in the client's `action/3` handler - the trigger just comes from the server. **Not** Phoenix Channels, `phx-join`, or calling `Phoenix.PubSub` directly.
- **In handlers (default):** call `put_subscription`, `delete_subscription`, `put_broadcast`, `put_broadcast_except` on the `server` struct inside `init/3` or `command/3`. They are deferred and transactional - applied only after the handler returns successfully, and discarded if it raises (like `put_session`/`put_cookie`). On a page request, broadcasts wait until the response is built, so an exception anywhere before that drops them. Middleware can broadcast too, with `Hologram.Component.put_broadcast` in a `use Hologram.Middleware` module. When middleware or a page's `init/3` ends the request with a status, queued broadcasts are still sent (with an error page, once it has rendered, and not at all if it raises), while the subscriptions queued on a page request are dropped. When middleware ends a command with a 2xx or an error status, its subscription changes take effect. If a command finishes after the visitor has moved to another page, Hologram ignores its `put_subscription` and `delete_subscription` calls, so the next page keeps its own subscriptions. A few rare timings, like the connection dropping and coming back while the command runs, can still let them through.
- **Outside handlers (escape hatch - background jobs, workers, GenServers, incremental Phoenix adoption):** `Hologram.Realtime.broadcast_action`, `broadcast_action_except`, `subscribe`, `unsubscribe`, `unsubscribe_all`. These fire immediately and do not roll back, and `subscribe`/`unsubscribe` require an explicit cid (e.g. `"page"`). Prefer the in-handler API - reach for these only when there is genuinely no handler.
- Channels are identifiers, never topic strings: an atom (`:notifications`) or a tuple of an atom followed by one or more integers, strings or atoms (`{:room, 42}`, `{:doc, "abc-123", "v2"}`). `nil`, `true` and `false` can't be in a channel, so `{:room, nil}` raises `ArgumentError`.
- Identity channels address recipients - `{:instance, id}` (one tab), `{:session, id}` (one session), `{:user, id}` (one user) - built from `server.instance_id`, `server.session_id`, `server.user_id`.
- Application channels (`:notifications`, `{:room, 42}`) fan a single broadcast out to every component subscribed to them.
- Subscriptions are per-component (cid). `put_subscription` always subscribes the current component - you cannot subscribe on another component's behalf. They are sticky for the page lifetime and auto-cleaned on navigation, so `delete_subscription` is only for removing one mid-page.
- A broadcast names only a channel and an action, never a component. `params` is a keyword list at the call site that arrives as a map in the `action/3` handler. The sender's own instance receives its broadcast too - exclude it with `put_broadcast_except`/`broadcast_action_except` and `{:instance, server.instance_id}`.
- `server.subscriptions` and `server.broadcasts` are readable public fields holding the current component's subscriptions and the broadcasts queued so far.
- Realtime does no authorization - check permissions yourself before any broadcast, subscribe, or unsubscribe.
- Delivery is fire-and-forget and subscription-driven (at-most-once, no acks, replay, or ordering guarantees). Treat broadcasts as live nudges to update already-loaded state and keep authoritative data in your data layer.

## Data Layer

- Hologram has its own local-first data layer on PostgreSQL. It is **not** Ecto: no repo module, no `Ecto.Schema`, no changesets, no `Repo.insert`, and nothing to add to the supervision tree. The data layer starts once the app declares its first entity type.
- An entity type is a module with `use Hologram.Entity` that declares `attribute`, `relationship` and `derived` fields, and `allow` lines. Hologram finds entity types on its own. Mark the one that stands for the app's users with `use Hologram.Entity, user: true`.
- A module that reads or writes data starts with `use Hologram.DB`, whether it's a page, a component, a command, a job or a seed file. It brings in the query stages (`filter`, `sort`, `include`, `take`, `skip`, `paginate`, `count`, `one`), the write stages (`put_attribute`, `increment`, `decrement`, `add_relationship`, `delete_relationship`), `trust`, and the `DB`, `Entity` and `Job` aliases.
- Queries name fields bare and pin outside values with `^`: `Task |> filter(project_id == ^project_id and status != :done) |> sort(title) |> DB.read()`.
- Show data with a `derived` field in a page or component, like `derived :todos, [Todo], fn -> Todo |> sort(title) end`. It's a live read: it follows every change, made in this tab or by another user, with no code. Don't copy query results into state.
- Build an entity with `Type.new(fields)` and write it with `DB.create`. To create it with related entities in a to-many, pipe it through `add_relationship(:tags, tag)` before `DB.create`, with no update after. Record changes with `put_attribute` and write them with `DB.update(entity)`, or call `DB.update(Type, id, changes)`. Writes return `{:ok, entity}` (`DB.delete` returns `:ok`) or `{:error, reason}`, like `{:error, violations}`, a map of each field to its reasons, or `{:error, :entity_not_found}`. Bang versions such as `DB.create!` raise and are for seeds, scripts and tests.
- Let `new` make the ID. When you give one with `id:`, make it with `Hologram.Entity.generate_id/0` or convert a random UUID from elsewhere with `Hologram.Entity.uuid_to_id/1`. Never build it from a name or other data, since sync hashes IDs and a guessable ID can be read back from its hash.
- Writes in actions apply in the browser at once and reach the server later as one batch per action. If the server refuses any write in a batch, it undoes the whole batch, and the app can't see that yet. Make a write the server is likely to refuse, like taking a unique name, in a command, which gets the answer back.
- The server settles a delete that crosses another user's write on its own, so don't code around it. A delete in an action loses when every entity pointing at it is one the browser never saw point there. A write that points at, or makes a newer edit of, an entity someone else deleted after the browser's copy brings it back.
- `DB.transaction(fn -> ... end)` keeps the writes when the function returns `:ok` or `{:ok, value}`, and undoes them on `{:error, reason}`.
- Access is denied by default. Each entity type says who may do what with `allow` lines: `allow :read, when: owner_id == user_id()`, `allow :update, to: :member`, `allow :delete, to: MyApp.Admin`. The `:create` lines also check the relationships an entity is created with. Use `can?(user, operation, entity)` to show a button only to users who may press it.
- Reads and writes in `init/3`, commands, middleware and jobs go through the rules of the logged-in user (or the visitor). Server code goes past them only by piping the query, or the entity before a write, through `trust()`. Never `trust` a write built from params without checking it yourself.
- Log a user in with `put_user_id(server, user.id)` and out with `delete_user_id`, in a command or in middleware shared through a base page module, **not** in a layout's or component's `init/3`. Components get the logged-in user's entity with `prop :current_user, User, from_context: {Hologram, :user}`.
- Mark secrets and internal fields `server_only: true`. They never reach the browser.
- Everything a user may read of an `:eager` type (the default) syncs to the browser. For a type with too many entities, like a catalog, use `use Hologram.Entity, sync_mode: :lazy`, and check `ready?(:field)` in the template before showing an empty result.
- `DB.sql(statement, params)` runs raw SQL on the server only, skips the access rules and returns server-only columns, so filter for the user in the SQL and select only what the browser may see. Pass values as `$1`-style params, never in the text.
- Background work goes in a job type: `use Hologram.Job` with `run/1`, created with `Job.create(JobType, fields)`. A job runs as the user who created it.
- After changing an entity type in `dev`, run `mix holo.db.migrate`. It writes the change into the migration draft, `app/migrations/draft.ex`, and applies it to the dev database. When it can't tell what you meant, like a rename, it leaves a `# RESOLVE:` question in the draft: answer it and run the task again. Before shipping, `mix holo.db.finalize` turns the draft into a migration. Never write a migration from scratch, and never edit one that's finalized. `mix holo.db.reset` rebuilds the dev database and runs `app/seeds.exs`.

## Testing

- Call `Hologram.Test.setup/0` in `test_helper.exs` after `ExUnit.start()`. The database user must be allowed to create databases. Rows can't be created in `test_helper.exs` after it.
- Tests that use the data layer need `use Hologram.Test.DatabaseCase`, or `use Hologram.Test.E2ECase` when they drive the app from its UI. Both import `Hologram.Test`, start each test with an empty database and work with `async: true`. They also bring in everything `use Hologram.DB` does: the `DB`, `Entity` and `Job` aliases, and the query and write functions like `filter`, `sort`, `put_attribute` and `trust`. Don't add `alias Hologram.DB` or `use Hologram.DB` to a test. Data layer calls in any other test raise `Hologram.MisuseError`. In an app without entities both cases raise, so use the Ecto sandbox setup alone there.
- `DatabaseCase` rolls the test back, so live sync isn't covered and no worker runs jobs. `run_jobs/0` runs the due ones and returns `{job_type, id, :done | :failed}` for each. It raises inside a `DB.transaction/1` block.
- `E2ECase` commits, so live sync and the job worker work. Put `use Wallaby.Feature` **after** it. In a module that calls `count/1` on a Hologram query, write `import Wallaby.Query, except: [count: 1]`, since both have a `count/1`. Only the Chrome browsers that `use Wallaby.Feature` starts use the test's database in an async test. A test that uses Firefox, Selenium, Chrome with `mobileEmulation`, a session it starts itself or an HTTP client needs `async: false`, with no extra code.
- Create rows in `setup`, never in `setup_all` or an async test's `on_exit`. Use `as_user/1` or `as_user/2` to act as a user, since test code otherwise goes past the access rules.
- In async `DatabaseCase` tests generate unique values, like `"user-#{System.unique_integer([:positive])}@example.com"`. Tests that write the same ones wait for each other and can deadlock.
- A process the test didn't start raises `Hologram.MisuseError` when it uses data in an async test, until `claim_process/1` claims it. With `async: false` it uses the test's database. Plugs before `Hologram.Router` and LiveView or Channel sockets belong to no test, so tests where a LiveView or Channel uses Hologram data need `async: false`.
- Don't kill a process, or let it time out, in the middle of a query in a `DatabaseCase` test. The connection is lost and later data layer calls raise.

## JavaScript Interop

- Add `use Hologram.JS` to any module that needs JS interop. **Not** Phoenix hooks or `phx-hook`.
- Import JS modules: `js_import from: "decimal.js", as: :Decimal` (default export) or `js_import :multiply, from: "./helpers.mjs"` (named export).
- Relative paths (`./`, `../`) resolve relative to the Elixir source file. Bare specifiers resolve as npm packages.
- Add every npm package you import to `assets/package.json` and install it with `npm install --prefix assets`. Hologram doesn't install the app's npm packages. Nothing else in Hologram needs Node.js or npm, so **never** add them just for Hologram when the app imports no npm packages.
- Call a function: `JS.call(:multiply, [4, 6])`. Call a method: `JS.call(:Math, :round, [3.7])`.
- Instantiate a class: `JS.new(:Calculator, [10])`. Chain with `|>`: `:Calculator |> JS.new([10]) |> JS.call(:add, [5])`.
- Get/set/delete properties: `JS.get(obj, :value)`, `JS.set(obj, :value, 20)`, `JS.delete(obj, :value)`. Inspect values: `JS.typeof(obj)`, `JS.instanceof(obj, :Class)`.
- Evaluate JS: `JS.eval("3 + 4")`. Execute JS: `JS.exec("const x = 2; return x + 3;")`. Inline JS: `~JS"""..."""`.
- `JS.eval`, `JS.exec` and `~JS` work under Hologram's Content Security Policy and need no `'unsafe-eval'`.
- Never build `JS.eval` / `JS.exec` code from user input, since it runs as code with the page's nonce. Pass values with `JS.call/3` instead.
- Async: JS Promises become Elixir Tasks. Use `Task.await/1` to get the result.
- `Task.await/1` works inside callbacks passed to `Enum`, `Map` and the app's own functions, when they run in an action or in any function it calls, at any depth. Each callback waits before the next starts. To run tasks at the same time, start them all, then `Enum.map(tasks, &Task.await/1)`.
- Templates, `init/2`, derived fields, callbacks inside functions JavaScript calls, `URI.encode/2`, `DB.transaction`, `apply/3` and calls through a module held in a variable can't wait. A function that awaits a task raises there. Await the task in the action or a function it calls, or use a `for` comprehension in it in place of the callback. A template that calls a function that awaits raises on every client render, even from a branch that never runs.
- A function stored in state or props should return the task, not await it. The action, or a function it calls by name, awaits it: `Task.await(component.props.load_user.())`. A stored function that awaits itself can raise.
- Dispatch actions from JS: `Hologram.dispatchAction("action_name", "page", {key: value})`. Available immediately - calls before the runtime loads are queued and replayed on mount (safe for inline `<script>`).
- Get an element a template names with `$ref`: `JS.element(:search)`. `JS.element(:window)` and `JS.element(:document)` return the window and the document as native values too.
- Two native values for the same JavaScript object, function or symbol are equal, so `==`, `^` matches, `in` and map keys work: `JS.get(:document, :activeElement) == input`. Different objects are never equal, even with the same content.
- Dispatch DOM events from Elixir: `JS.dispatch_event(target, "my:event", detail: %{value: 42})`.
- Elixir anonymous functions can be passed as JS callbacks.
- JS interop only works in action handlers (client-side). It is a no-op during server-side rendering.
- Prefer `JS.call` over `JS.exec`/`JS.eval`. Isolate JS interop behind facade modules.

## Configuration

- Hologram settings live under `:hologram` in `config/config.exs`, or in an environment-specific file like `config/prod.exs`. They are read while the client bundles compile, so `config/runtime.exs` is too late and changing one requires a recompile, not just a restart. The exceptions, which work from `config/runtime.exs` too, are `:content_security_policy`, `:database` and every `:sync` key but `max_write_batch_size`.
- `:client_stacktraces` defaults to `true` in `dev`/`test` and `false` elsewhere. `:client_error_overlay` follows it unless set on its own - set it to `false` to keep the console report without showing an error screen to users. In `dev`/`test` it also decides whether a server exception shows on top of the error page for 500. No other environment shows server exceptions.
- Enabling `:client_stacktraces` outside `dev`/`test` puts argument values, source paths and line numbers in front of users, and makes the compiled Elixir in a bundle roughly a third larger over the wire.
- `:database` holds the PostgreSQL connection: `url`, or `host`, `port`, `database`, `user` and `password`, plus `pool_size` and `ssl`. Every key has a default in `dev` and `test`. Set it in `config/runtime.exs` for production, like `config :hologram, :database, url: System.fetch_env!("DATABASE_URL")`.
- `:max_bundle_size` (bytes) fails the build when a generated bundle grows past it. Unset by default.
- `config :hologram, :sync, max_write_batch_size: n` (bytes) caps the JSON of the writes one action makes. The server refuses a request over the limit plus 64,000 bytes for the rest of the request. A write past it raises `Hologram.WriteBatchTooLargeError` in the action. Defaults to 8,000,000 and takes any positive integer. The server also refuses a batch that takes more than 128 MB of memory to decode, or 16 bytes for each byte of the limit when that's more. A batch of up to about 2 MB fits whatever it holds, so split bigger writes between chained actions. To fit a proxy that refuses bigger requests, set it 64,000 below the proxy's request body limit, like 984,576 for nginx's 1 MB default. Lowering it refuses batches whose request is over the new limit plus 64,000 bytes when browsers queued them before the change, or when tabs opened before the deploy made them. Set it in `config/config.exs`, since compiling puts it into the runtime bundle and the app refuses to start when the server's value differs.
- `:content_security_policy` - Hologram sends a strict policy by default: `script-src` by nonce with `'strict-dynamic'`, `object-src 'none'`, `base-uri 'none'`, `form-action 'self'` and `frame-ancestors 'self'`. Configure it as a keyword list of directives with underscores, as in `img_src: [:self, "data:"]`. Atoms are keywords such as `:self`, `:nonce` and `:unsafe_inline`, strings are written as they are, a directive you give replaces the default, `false` removes one, and `content_security_policy: false` turns the policy off. It's read per page, so it also works from `config/runtime.exs`. Turn on Trusted Types with `require_trusted_types_for: [:script]`. Don't set `content-security-policy` with `put_response_header`, except on a response that middleware or a page's `init/3` ends with `put_status`.

## Umbrella Projects

- Only the child app that owns the Phoenix endpoint gets the compiler entry (`compilers: Mix.compilers() ++ [:hologram]`). It also takes the `:hologram` dep and the `Hologram.Router` plug.
- Child apps that only define pages and components take the `:hologram` dep alone. **Never** add the compiler entry to them - their pages are discovered and bundled when the endpoint app compiles.
- Endpoint configuration lives in the umbrella root `config` directory, not in the child app.
- Run `mix holo` from the umbrella root. Started from inside the endpoint app it watches only that app's sources, so changes in sibling apps do not trigger a live reload.
- Add `listeners: [Phoenix.CodeReloader]` to the umbrella root `mix.exs` project config. Mix reads listeners from the project it runs as - the entry Phoenix generates in the endpoint app is not seen when `mix holo` runs from the root.
- npm packages go in an `assets` directory at the umbrella root, not in a child app.
- One Hologram endpoint app per running BEAM instance. If several apps in the umbrella have a configured Phoenix endpoint, Hologram raises a descriptive error.
