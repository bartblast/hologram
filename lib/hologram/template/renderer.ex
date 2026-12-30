defmodule Hologram.Template.Renderer do
  @moduledoc false

  require Hologram.Query
  require Logger

  alias Hologram.Assets.ChunkRegistry
  alias Hologram.Assets.PageDigestRegistry
  alias Hologram.Auth
  alias Hologram.Auth.Context
  alias Hologram.Auth.RoleGrant
  alias Hologram.Commons.StringUtils
  alias Hologram.Commons.Types, as: T
  alias Hologram.Component
  alias Hologram.Component.Derived, as: ComponentDerived
  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Oplog
  alias Hologram.DB.QueryCache
  alias Hologram.DB.QueryRunner
  alias Hologram.Entity
  alias Hologram.Entity.Derived
  alias Hologram.Entity.Model
  alias Hologram.Entity.NotIncluded
  alias Hologram.Identifier
  alias Hologram.Policy
  alias Hologram.Query
  alias Hologram.Query.Stage
  alias Hologram.Query.Window
  alias Hologram.Reflection
  alias Hologram.Router.Helpers, as: RouterHelpers
  alias Hologram.Server
  alias Hologram.StaleDataModelError
  alias Hologram.Sync.Carry
  alias Hologram.Sync.FinalSeq
  alias Hologram.Sync.Frame
  alias Hologram.Sync.Inverses
  alias Hologram.Sync.Rebuild
  alias Hologram.Template.DataTransfer
  alias Hologram.Template.DOM
  alias Hologram.Template.Helpers
  alias Hologram.Template.HTMLNormalizer
  alias Hologram.Template.Nesting
  alias Hologram.Template.TrustedHTML
  alias Hologram.WriteBatch.Record

  # https://html.spec.whatwg.org/multipage/syntax.html#void-elements
  @void_elems ~w(area base br col embed hr img input link meta param source track wbr)

  # The HTML elements whose content loses a line feed right after the start tag when parsed.
  # See leading_line_feed/3.
  #
  # https://html.spec.whatwg.org/multipage/parsing.html#parsing-main-inbody
  #
  # WARNING: must match LEADING_LINE_FEED_ELEMENTS in the client renderer (renderer.mjs).
  @leading_line_feed_elems ~w(listing pre textarea)

  # The elements the HTML parser reads as raw text: their content reaches the language they hold -
  # JavaScript, CSS - without entity decoding, so entity-encoding it on the way out would put a
  # different program in the document than the tree holds. That goes for the HTML elements only: inside
  # <svg> and <math> the parser reads the content of both as markup. See print_node/3.
  #
  # https://html.spec.whatwg.org/multipage/syntax.html#raw-text-elements
  @raw_text_elems ~w(script style)

  # The elements trusted HTML can't be interpolated in: the HTML parser reads their content as text
  # - raw text, RCDATA, or, in a browser running JavaScript, noscript's content - so neither the
  # markup nor the comments its range is printed between would be anything but text there.
  #
  # WARNING: must match TRUSTED_HTML_REFUSED_PARENTS in the client renderer (renderer.mjs).
  @trusted_html_refused_parents ~w(iframe noembed noframes noscript plaintext script style textarea title xmp)

  # The elements HTML gives a nonce attribute to. A nonce the template wrote on one is dropped
  # whatever the policy stamps, as the client renderer drops it. See print_dom/2.
  @nonce_elems ~w(link script style)

  # The refs that name the window and the document, which a template can't give an element.
  @built_in_refs [:window, :document]

  # An element ref and an Elixir reference are both called a ref, so a reference passed as one gets
  # this hint.
  #
  # WARNING: must match ELIXIR_REFERENCE_HINT in the client renderer (renderer.mjs).
  @elixir_reference_hint "an element ref is an identifier, not an Elixir reference"

  # WARNING: must match REF_EXPECTATION in the client renderer (renderer.mjs).
  @ref_expectation "$ref takes an identifier, like :search or {:message, 42}"

  # Where the refs of the render in progress are kept, each with the module whose template wrote its
  # element, so that a second element under one of them is caught wherever in the page it renders.
  @rendered_refs_key {__MODULE__, :rendered_refs}
  @response_changes_key {__MODULE__, :response_changes}
  @restart_render {__MODULE__, :restart_render}

  # The characters a value cannot carry into a script element as the text of a JavaScript string
  # literal, each with the escape sequence it is written as instead. Every sequence is valid
  # inside all three kinds of literal - double-quoted, single-quoted and template - and reads back
  # as the character it stands for, so the value arrives unchanged whichever quotes the template
  # wrote around it.
  #
  #   \\   would eat the character after it
  #   "    '    `    would close the literal
  #   $    would open an expression inside a template literal
  #   \n   and \r are not allowed inside a literal at all
  #   NUL  is rewritten to U+FFFD by the HTML parser inside script data
  #   <    so that no value can hold "</script", "<script" or "<!--"
  #
  # A value can also go on with a "<" of the template's own text - see write_code_children/2.
  #
  # Hologram.Compiler.JsCode escapes a shorter set for the same reason: it writes the quotes
  # around its literal itself, so only one kind of quote can close it and "$" opens nothing. Here
  # the template author writes the quotes, so every kind has to be covered.
  #
  # WARNING: must match SCRIPT_TEXT_ESCAPES in the client renderer (renderer.mjs). The text the
  # two sides put inside a script element has to be identical, or the boot patch rebuilds the
  # element instead of adopting it, and the script runs twice.
  @script_text_escapes %{
    "\\" => "\\\\",
    "\"" => "\\\"",
    "'" => "\\'",
    "`" => "\\`",
    "$" => "\\$",
    "\n" => "\\n",
    "\r" => "\\r",
    <<0>> => "\\u{0}",
    "<" => "\\u{3C}"
  }

  @script_text_escapable_chars Map.keys(@script_text_escapes)

  # The types of the script elements that hold JSON, next to every type ending with "+json". Other
  # types the browser doesn't run are left out on purpose: what they hold can be code another
  # program runs, such as text/babel.
  #
  # WARNING: must match JSON_SCRIPT_TYPES in the client renderer (renderer.mjs).
  @json_script_types ~w(application/json importmap speculationrules text/json)

  # The characters a value cannot carry into a JSON script element as the text of a JSON string, each
  # with the escape sequence it is written as instead. Every sequence is valid JSON and reads back
  # as the character it stands for.
  #
  #   \\   would eat the character after it
  #   "    would close the string
  #   <    so that neither "</script" nor "<!--" can form in the element
  #
  # The rest are the control characters, none of which JSON allows inside a string.
  #
  # WARNING: must match JSON_STRING_TEXT_ESCAPES in the client renderer (renderer.mjs). The text the
  # two sides put inside a script element has to be identical, or the boot patch rebuilds the
  # element instead of adopting it.
  @json_string_text_escapes 0x00..0x1F
                            |> Map.new(fn code ->
                              hex =
                                code
                                |> Integer.to_string(16)
                                |> String.pad_leading(4, "0")

                              {<<code>>, "\\u" <> hex}
                            end)
                            |> Map.merge(%{
                              "\\" => "\\\\",
                              "\"" => "\\\"",
                              "\n" => "\\n",
                              "\r" => "\\r",
                              "\t" => "\\t",
                              "<" => "\\u003C"
                            })

  @json_string_text_escapable_chars Map.keys(@json_string_text_escapes)

  # The characters a value cannot carry into a style element as the text of a CSS string literal,
  # each with the escape sequence it is written as instead. Every sequence is valid inside both
  # kinds of literal - double-quoted and single-quoted - and reads back as the character it stands
  # for, so the value arrives unchanged whichever quotes the template wrote around it.
  #
  #   \\   would eat the character after it
  #   "    '    would close the literal
  #   \n   \r and \f are not allowed inside a literal at all - CSS preprocessing folds CR
  #        and FF into LF before tokenizing, so a form feed breaks a string as a newline does
  #   NUL  is rewritten to U+FFFD by the CSS tokenizer, so it cannot travel as itself
  #   <    so that no value can hold "</style"
  #
  # A value can also go on with a "<" of the template's own text - see write_code_children/2.
  #
  # ">" and "&" are absent on purpose: neither can end a raw text element, and writing ">" as an
  # escape would break a child combinator in an interpolated selector.
  #
  # A hex escape is six digits long, so a hex digit following it in the value is never absorbed
  # into it, and it ends with a space of its own: the CSS tokenizer consumes one whitespace
  # character after an escape, and that space is there to be the one it eats. DO NOT trim it - a
  # space that was in the value would be swallowed in its place.
  #
  # WARNING: must match STYLE_TEXT_ESCAPES in the client renderer (renderer.mjs). The text the two
  # sides put inside a style element has to be identical, or the boot patch rewrites it.
  @style_text_escapes %{
    "\\" => "\\\\",
    "\"" => "\\\"",
    "'" => "\\'",
    "\n" => "\\00000A ",
    "\r" => "\\00000D ",
    "\f" => "\\00000C ",
    <<0>> => "\\00FFFD ",
    "<" => "\\00003C "
  }

  @style_text_escapable_chars Map.keys(@style_text_escapes)

  # The characters that end a tag's name in the HTML parser.
  #
  # WARNING: must match TAG_NAME_TERMINATORS in the client renderer (renderer.mjs).
  @tag_name_terminators ["\t", "\n", "\f", "\r", " ", "/", ">"]

  # What no value may complete inside a script or a style element, in lowercase: what ends the
  # element and, in a script, what makes the HTML parser take the script's end tag for a part of its
  # text. A tag's name is whole only once one of @tag_name_terminators follows it, so "</script" alone
  # ends nothing yet, and a value can go on with it.
  #
  # WARNING: must match GUARDED_SEQUENCES in the client renderer (renderer.mjs).
  @guarded_sequences %{
    "script" => [
      "<!--" | for(tag <- ["</script", "<script"], char <- @tag_name_terminators, do: tag <> char)
    ],
    "style" => for(char <- @tag_name_terminators, do: "</style" <> char)
  }

  @typedoc """
  A node of an evaluated tree: only what a document can hold - elements, text, comments, and the
  doctype. Text and attribute values are unescaped, and each attribute value is a single string
  (an empty value list is a boolean attribute).
  """
  @type tree_node ::
          {:doctype, String.t()}
          | {:element, String.t(), [{String.t(), [] | [text: String.t()]}], [tree_node]}
          | {:public_comment, [tree_node]}
          | {:text, String.t()}
          | {:trusted_html, String.t()}

  @typedoc """
  A rendered template as data: expressions evaluated, components flattened into the nodes their
  templates render, and slots expanded. `nil` is the tree of a tag that renders no node at all.

  For how this vocabulary is put on the wire for a client-side navigation, and the alternatives it
  was measured against, see: docs/navigation_payload_wire_format.md
  """
  @type tree :: tree_node | [tree_node] | nil

  @typedoc """
  Slot content a template passes on through a nested slot, with the module of the template that
  wrote it. The renderer makes it while it renders and no compiled template holds one.
  """
  @type slot_content :: {:slot_content, module, expanded_dom}

  @typedoc """
  DOM with the slot content passed on through nested slots spliced in. A spliced node can sit in any
  list of nodes, the children of an element or a component included.
  """
  @type expanded_dom :: DOM.t() | slot_content | [DOM.dom_node() | slot_content]

  defmodule Env do
    @moduledoc false

    # key_scope is nil wherever no loop item's key reaches: outside loop items, and under an element
    # or a comment inside one. Where one does, level is the item's own key part (nil when the item
    # has no key) and outer holds the parts of the enclosing loop items whose iteration this node
    # also belongs to the top level of.
    #
    # ancestors holds the elements the nodes sit in, innermost first, each with the module whose
    # template wrote it, as far as this render reaches up: an empty list when the parent is unknown,
    # and nil where nothing is checked: inside a public comment, whose content is text, and inside a
    # <hologram-fill> marker, whose children are never printed. An element's checked_spelling? tells
    # whether the build checked the names of the elements in it for the namespace they're in, which
    # it does for the elements its own template writes inside it, once that template tells their
    # namespace (see Hologram.Template.DOM).
    #
    # json_script? tells whether the nodes are the content of a script element holding JSON.
    defstruct ancestors: [],
              context: %{},
              json_script?: false,
              key_scope: nil,
              parent_module: nil,
              slots: [],
              slots_parent_module: nil,
              tag_name: nil

    @type t :: %__MODULE__{
            ancestors:
              [
                %{
                  tag: String.t(),
                  checked_spelling?: boolean,
                  namespace: Hologram.Template.HTMLNormalizer.namespace(),
                  context: Hologram.Template.HTMLNormalizer.context(),
                  scopes: Hologram.Template.Nesting.scopes(),
                  module: module | nil
                }
              ]
              | nil,
            context: %{(atom | {any, atom}) => any},
            json_script?: boolean,
            key_scope: %{level: String.t() | nil, outer: String.t()} | nil,
            parent_module: module | nil,
            slots: keyword(Hologram.Template.Renderer.expanded_dom()),
            slots_parent_module: module | nil,
            tag_name: String.t() | nil
          }
  end

  @doc """
  Builds the element carrying the first page's boot data: a `<script type="application/json">` the
  browser never runs, holding the given map as JSON, for the client to read when it boots. Printed
  where the Runtime component's `boot_data` marker sits (see `print_dom/2`).

  Every `<` in the JSON is written as `\\u003C`, so neither `</script` nor `<!--` can form inside
  the element, whatever text the data holds. A `<` can only occur inside a JSON string, where the
  escape reads back as the same character, so this holds for serialized terms nested as JSON
  values too.

  The element carries the given nonce whenever there is one, whatever kinds of element the policy
  stamps. The browser never reads a data block's nonce. The client does: it takes only the block
  whose nonce is the document's, which an element injected into the page cannot carry.

  ## Examples

      iex> boot_data_element(%{csrfToken: "abc"}, "xyz")
      ~s(<script nonce="xyz" type="application/json" id="hologram-boot-data">{"csrfToken":"abc"}</script>)
  """
  @spec boot_data_element(map, String.t() | nil) :: String.t()
  def boot_data_element(boot_data, csp_nonce) do
    boot_data_json =
      boot_data
      |> Jason.encode!()
      |> String.replace("<", "\\u003C")

    nonce_attribute_html = if csp_nonce, do: ~s( nonce="#{csp_nonce}"), else: ""

    ~s(<script#{nonce_attribute_html} type="application/json" id="hologram-boot-data">) <>
      boot_data_json <> "</script>"
  end

  @doc """
  Builds a script tag per chunk supplied by the caller, given by its digest. Printed where the
  Runtime component's `chunk_script_tags` marker sits (see `print_dom/2`). The digests are the
  compiler's own, which need no escaping.

  The script tags carry the given Content Security Policy nonce, as every script element of the
  page does, or no nonce when it is `nil`. The nonce is a generated one in the base64 alphabet,
  which needs no escaping either.

  ## Examples

      iex> chunk_script_tags(["AAAAAAAA"], "abc123")
      ~s(<script nonce="abc123" async src="/hologram/chunk-AAAAAAAA.js"></script>)
  """
  @spec chunk_script_tags([String.t()], String.t() | nil) :: String.t()
  def chunk_script_tags(chunk_digests, csp_nonce) do
    nonce_attribute_html = if csp_nonce, do: ~s( nonce="#{csp_nonce}"), else: ""

    Enum.map_join(chunk_digests, fn chunk_digest ->
      chunk_bundle_path = RouterHelpers.chunk_bundle_path(chunk_digest)
      ~s(<script#{nonce_attribute_html} async src="#{chunk_bundle_path}"></script>)
    end)
  end

  @doc """
  Builds the script tag of the data model bundle at the given path, printed where the Runtime
  component's `data_model_script_tag` marker sits (see `print_dom/2`), or nothing when the build
  has no data model bundle (see `Hologram.Compiler.build_data_model_js/1`). The path is the asset
  path registry's, which names the compiler's own file and needs no escaping.

  The script tag carries the given Content Security Policy nonce like the chunk script tags do (see
  `chunk_script_tags/2`), or no nonce when it is `nil`.

  ## Examples

      iex> data_model_script_tag("/hologram/data-model-AAAAAAAA.js", "abc123")
      ~s(<script nonce="abc123" async src="/hologram/data-model-AAAAAAAA.js"></script>)
  """
  @spec data_model_script_tag(String.t() | nil, String.t() | nil) :: String.t()
  def data_model_script_tag(nil, _csp_nonce), do: ""

  def data_model_script_tag(data_model_bundle_path, csp_nonce) do
    nonce_attribute_html = if csp_nonce, do: ~s( nonce="#{csp_nonce}"), else: ""
    ~s(<script#{nonce_attribute_html} async src="#{data_model_bundle_path}"></script>)
  end

  # TODO: revisit this shape when the vdom renderer and the template format are rewritten. It was
  # chosen for a client that rebuilds boxed terms from it; a client that walks plain JavaScript
  # literals wants a different one, and the object-attribute forms ruled out here become eligible
  # once the consumer collapses attributes by name anyway.
  # See: docs/navigation_payload_wire_format.md
  @doc """
  Encodes an evaluated tree as a JSON-encodable term, for a client that renders the page itself.

  The tree is a render the server already performed: it holds only elements, text, comments and
  the doctype, with every expression resolved. That is a closed vocabulary with no Elixir
  semantics in it, so it needs neither `Hologram.Compiler.Bytecode.Constant` nor the boxed
  terms it writes - a nested array says the same thing, and the client gets it already parsed
  out of the response body.

  A node's shape is what tells the client what it is, so nothing carries a constructor name it
  does not need. An element is `[tag_name, attributes, children]` and is the only node of length
  three. Attributes are one flat run of alternating names and values, with `nil` for an attribute
  that has no value. Text is a bare string. A comment is `["c", children]`, a doctype
  `["d", content]` and trusted HTML `["h", html]`, all of length two. Trusted HTML travels as the
  string it was given, not normalized: the client parses it itself.

  JSON holds only valid UTF-8, so each invalid sequence in a string becomes U+FFFD, the way a
  browser decodes it in the page's HTML.

  Unlike `print_dom/1` this is not a markup projection, so nothing is escaped and nothing is
  dropped: `$key` travels, because it is what carries element identity across a navigation, and a
  void element keeps the children the tree gave it.

  The result is always a list, even for a single node or for a tag that rendered nothing, so the
  client never has to tell a node apart from a list of them.

  For why this shape and not one of the other 111 measured, see:
  docs/navigation_payload_wire_format.md

  ## Examples

      iex> tree = {:element, "div", [{"class", [text: "big"]}], [{:text, "Hologram"}]}
      iex> encode_tree(tree)
      [["div", ["class", "big"], ["Hologram"]]]
  """
  @spec encode_tree(tree) :: [term]
  def encode_tree(tree) do
    tree
    |> List.wrap()
    |> Enum.map(&encode_node/1)
  end

  @doc """
  Prints an evaluated DOM as HTML.

  An evaluated DOM holds text verbatim and each attribute value as a single string, both
  unescaped, so escaping belongs here: text is entity-encoded everywhere except inside a script or a
  style element, whose body is code rather than markup. Inside `<svg>` and `<math>` the browser's
  parser reads that body as markup too, so there it is encoded as well. Trusted HTML is printed the
  way the browser's parser reads it where it sits (see
  `Hologram.Template.HTMLNormalizer.normalize/3`), between the comments the client finds it by.

  The `$`-prefixed attributes name what the framework reads rather than what the markup carries -
  event bindings and element keys among them - so they are left out. An attribute with an empty
  value prints as a bare name, and a void element prints without children.

  Given a `csp_nonce:` option and the tag names of the elements to stamp in `csp_nonced_elements:`,
  every element of those kinds is printed with the nonce as its first attribute, so the document's
  Content Security Policy lets it load or run. The kinds are the ones a directive of the policy
  names the nonce for, among the elements HTML gives a nonce attribute to: link, script and style.
  A nonce the template wrote on a link, script or style element is dropped whatever kinds are
  stamped, since only the generated one is in the policy. Without the options, with a `nil` nonce
  or with no element kinds, nothing is stamped.

  Given a `fills:` map from a name to HTML, a `<hologram-fill name="...">` marker element is printed
  as the HTML filed under its name, and a marker the map names nothing for prints nothing, its
  children included. This is how values known only once the page has rendered reach it, the boot
  data and the chunk tags among them: written where the marker sits rather than substituted for a
  token afterwards, so no text a user put on the page can be taken for the place a value goes.
  Interpolated values become text and attribute values, never elements, and trusted HTML is
  printed from its string without being read as tree nodes, so only markup a template writes makes
  a marker, or a dynamic tag a template hands a tag name to, which can make a
  `<script>` just the same. The client renderer knows no markers: the Runtime component renders
  them only on a first page, which the client never renders itself.

  ## Examples

      iex> dom = {:element, "div", [{"class", [text: "big"]}], [{:text, "Hologram"}]}
      iex> print_dom(dom)
      ~s(<div class="big">Hologram</div>)

      iex> dom = {:element, "script", [{"src", [text: "/app.js"]}], []}
      iex> print_dom(dom, csp_nonce: "abc123", csp_nonced_elements: ["script"])
      ~s(<script nonce="abc123" src="/app.js"></script>)
  """
  @spec print_dom(tree, T.opts()) :: String.t()
  def print_dom(tree, opts \\ []) do
    print_node(tree, nil, print_opts(opts))
  end

  @doc """
  Renders the given DOM.

  ## Examples

      iex> dom = {:component, MyModule, [{"cid", [text: "my_component"]}], []}
      iex> render_dom(dom, %Env{}, %Server{})
      {
        "<div>state_a = 1, state_b = 2</div>",
        %{"my_component" => %{module: MyModule, struct: %Component{state: %{a: 1, b: 2}}}},
        %Server{session: %{user_id: 123}}
      }
  """
  @spec render_dom(DOM.t(), Env.t(), Server.t()) ::
          {String.t(), %{String.t() => %{module: module, struct: Component.t()}}, Server.t()}
  def render_dom(dom, env, server_struct)

  # Also refused inside the traversal, which is where a template-nested dynamic tag lands. This
  # boundary clause exists because a raise-only traversal clause contributes nothing to the
  # function's inferred input domain, so without it the type checker refuses callers handing in
  # the very values the raise is for.
  def render_dom({:dynamic_tag, {value}, _attrs_dom, _children_dom}, _env, _server_struct)
      when not is_atom(value) and not is_binary(value) do
    raise ArgumentError, message: invalid_dynamic_tag_value_message(value)
  end

  def render_dom(dom, env, server_struct) do
    {tree, component_registry, mutated_server_struct} =
      with_rendered_refs(fn -> render_tree(dom, env, server_struct) end)

    {print_node(tree, env.tag_name, print_opts([])), component_registry, mutated_server_struct}
  end

  # TODO: Refactor once there is something akin to {...@vars} syntax
  # (it would be possible to pass page state as layout props this way).
  @doc """
  Renders the given page as an evaluated tree: the render described as data, which a navigation
  carries as it is and a first page is printed from (see `print_dom/2`).

  The tree holds no mount data. It is returned beside it as terms, for the caller to serialize
  into the first page's boot data (see `boot_data_element/2`) or into a navigation's payload. A
  first page is printed once the caller has every value its markers are filled with: the boot
  data, which joins Realtime values to the mount data, and the chunk tags, since the chunks the
  struct types in the component registry need are returned as digests and the caller knows of
  more (see `chunk_script_tags/2`).

  A page whose `init/3` sets a response status isn't rendered: neither its template nor its layout
  runs, and the server struct `init/3` left is returned in a `{:terminal, server_struct}` tuple.

  ## Examples

      iex> render_page(MyPage, %{param: "value"}, %Server{}, initial_page?: true)
      %{
        chunk_digests: ["ABCDEFGH"],
        component_registry: %{"page" => %{module: MyPage, struct: %Component{state: %{a: 1, b: 2}}}},
        mount_data: %{
          actor_user_id: "123",
          component_registry: %{"page" => %{module: MyPage, struct: %Component{}}},
          page_module: MyPage,
          page_params: %{param: "value"},
          sync_answers: %{},
          sync_applied: %{replica_id: "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e0f", seq: 3},
          sync_count_types: %{},
          sync_counts: %{},
          sync_inverses: %{},
          sync_lazy_keys: %{},
          sync_log_seq: nil,
          sync_point: "1234",
          sync_policy_digest: "fedcba9876543210fedcba9876543210",
          sync_rebuild_seq: 0,
          sync_rows: %{},
          sync_tokens_digest: "0123456789abcdef0123456789abcdef"
        },
        server_struct: %Server{session: %{user_id: 123}},
        tree: [{:element, "div", [{"$key", [text: "k2xq91:0"]}], [{:text, "full page content including layout"}]}]
      }

      iex> render_page(MyTerminalPage, %{param: "value"}, %Server{}, initial_page?: true)
      {:terminal, %Server{status: 404}}
  """
  @spec render_page(module, %{atom => any}, Server.t(), T.opts()) ::
          %{
            chunk_digests: [String.t()],
            component_registry: %{String.t() => %{module: module, struct: Component.t()}},
            mount_data: %{
              actor_user_id: Server.identity_id() | nil,
              component_registry: %{String.t() => %{module: module, struct: Component.t()}},
              page_module: module,
              page_params: %{atom => any},
              sync_answers: %{String.t() => [any]},
              sync_applied: %{replica_id: String.t(), seq: non_neg_integer} | nil,
              sync_count_types: %{String.t() => [String.t()]},
              sync_counts: %{String.t() => integer},
              sync_inverses: Inverses.meanings(),
              sync_lazy_keys: %{String.t() => [any] | nil},
              sync_log_seq: non_neg_integer | String.t() | nil,
              sync_point: String.t(),
              sync_policy_digest: String.t() | nil,
              sync_rebuild_seq: non_neg_integer,
              sync_rows: map,
              sync_tokens_digest: String.t() | nil
            },
            server_struct: Server.t(),
            tree: tree
          }
          | {:terminal, Server.t()}
  def render_page(page_module, params, server_struct, opts) do
    render_page_once(page_module, params, server_struct, opts)
  catch
    :throw, {@restart_render, user_id, changes} ->
      # Logged here and not where it's thrown, so a change in the render for the new user, which
      # raises, doesn't log it a second time.
      {module, _cid} = changes.component
      warn_user_changed(module)

      Process.put(@response_changes_key, changes)

      try do
        page_module
        |> rerender_page_as(params, %{server_struct | user_id: user_id}, opts)
        |> put_uncarried_changes()
      after
        Process.delete(@response_changes_key)
      end
  end

  # One limit for the whole render, so a number every query of the page reads is final in all of
  # them or in none: one shown in a list and hidden in another would leave the page disagreeing
  # with what the browser works out from the rows it carries. A render again for a user signed in
  # during it is a render of its own, and pins a limit of its own. The one exception is a limit
  # doubted partway through the render: a query run after that reads no number as final, and pins 0
  # with no digest for the rest of the render (see `Hologram.Sync.FinalSeq.with_limit/1`), so the
  # page names no digest and carries no number, since the queries before it read theirs from the
  # server as it was before the doubt (see `Hologram.Sync.Carry.take/1`).
  defp render_page_once(page_module, params, server_struct, opts) do
    FinalSeq.with_pinned(fn ->
      Context.with_actor(server_struct.user_id, fn ->
        render_page_as_actor(page_module, params, server_struct, opts)
      end)
    end)
  end

  # A layout's or child's init/3 changed who is signed in after the render had read data as the
  # previous user. Rendering again is the one way for the whole page to be the new user's. Started
  # from the struct the render began with, so what the first run queued isn't done twice. What that
  # init/3 set in the response along with the user is kept, since it runs again for the new user
  # and need not set it then. It's put back where that init/3 runs, so the inits before and after
  # it write over one another as they did (see response_changes/3).
  defp rerender_page_as(page_module, params, server_struct, opts) do
    render_page_once(page_module, params, server_struct, opts)
  catch
    :throw, {@restart_render, _user_id, _changes} ->
      raise Hologram.MisuseError,
        message:
          "#{inspect(page_module)} changed the logged-in user in a layout's or component's " <>
            "init/3 again when it was rendered for the new user - change it in one place: " <>
            "the page's init/3, middleware or a command"
  end

  # Queries evaluated during the render are filtered by the session user's policies, and the
  # actor reaches them through the process context: prop queries run deep inside the render,
  # with no server struct in their signatures.
  defp render_page_as_actor(page_module, params, server_struct, opts) do
    # Read before any row, since a restart of the node's database part can raise it during the
    # render, and a page naming the raised one would claim its rows were read after that rebuild.
    rebuild_seq = Rebuild.seq()

    # Read before any row for the same reason, since a live reload can change the rules during the
    # render.
    policy_digest = read_policy_digest()

    # Read before any row, so the rows include every batch at or below the number it names. They can
    # include one confirmed during the render too, which the number doesn't say. Read after the rows,
    # it could name a batch they lack, and the browser would hide that batch's writes.
    applied = read_applied(opts[:client_replica_id])

    Carry.start()

    {page_component_struct, page_server_struct} =
      init_component(page_module, params, server_struct, true)

    if page_server_struct.status do
      # Nothing carries what init/3 read.
      Carry.take_grant_scopes()
      Carry.discard()

      {:terminal, page_server_struct}
    else
      render_initialized_page(
        page_module,
        params,
        page_component_struct,
        page_server_struct,
        applied,
        policy_digest,
        rebuild_seq,
        opts
      )
    end
  end

  @doc """
  Returns the session user's row as the given user sees it, spelled the way a page carries its rows
  (see `Hologram.Sync.Carry.take/1`), or nil when there's no row to carry: nobody is logged in, the
  app designates no user entity type, the id isn't an entity id, or the user's read rules deny the
  row. On a build checking permissions on the client, the rows its type's rules read through
  relationships come with it.

  Read the way a page reads the row it hands its components as `{Hologram, :user}`, for a stream or
  a command's reply telling a tab that its session changed user, so the tab holds the new user's row
  before its stream fills it. Called outside a render: it clears the rows the process gathered before
  it reads, and takes the ones its read gathers.
  """
  @spec session_user_rows(Server.identity_id() | nil) :: map | nil
  def session_user_rows(user_id) do
    Carry.discard()

    # Checks the id before the data model, which raises while a live reload holds it.
    with id when id != nil <- Auth.canonical_id(user_id),
         row when row != nil <- read_session_user(RoleGrant.user_entity(), id) do
      Carry.take(id)
    end
  end

  # The session user's row (see session_user_rows/1) for telling a tab that its session changed user,
  # with the digest of the sync tokens its numbers were taken under and what the inverse sets it
  # states reverse (see Frame.carried_inverses/1). The row and the digest are read under one pin, so
  # the digest belongs to the limit the row was read under. With no row there's no digest and no
  # inverse either, and it's the same when the row can't be read: a raise would keep the tab from
  # hearing of the change. The tab then holds the row once its stream fills it or its next page
  # carries it.
  #
  # Nor is it read for a tab of another model, which the given function answers: the row is spelled
  # the way the current model names it, and that tab reads the old names, which only its sync
  # translates to. Asked in here, since the current data model's digest raises while a live reload
  # holds the data model.
  @doc false
  @spec try_session_user_rows(Server.identity_id() | nil, (-> boolean)) ::
          {map | nil, String.t() | nil, Inverses.meanings()}
  def try_session_user_rows(user_id, of_current_model?) do
    if of_current_model?.() do
      FinalSeq.with_pinned(fn ->
        user_rows = session_user_rows(user_id)

        {user_rows, user_rows && FinalSeq.sync_tokens_digest(), Frame.carried_inverses(user_rows)}
      end)
    else
      {nil, nil, %{}}
    end
  rescue
    # A live reload holds the data model, which is no failure.
    StaleDataModelError ->
      {nil, nil, %{}}

    exception ->
      Logger.warning(
        "Hologram: reading the session user's row failed: " <> Exception.message(exception)
      )

      {nil, nil, %{}}
  catch
    # A database pool that's down exits rather than raises.
    :exit, reason ->
      Logger.warning("Hologram: reading the session user's row failed: " <> inspect(reason))

      {nil, nil, %{}}
  end

  @doc """
  Renders the given DOM into an evaluated tree: expressions evaluated, components flattened into
  the nodes their templates render, slots expanded, attribute values collapsed to single strings.
  Text and attribute values are held unescaped - escaping is a projection concern, and belongs to
  whatever prints the tree.

  WARNING: the evaluated tree is shipped to the client on navigation and converted to vnodes by
  the client renderer, which then must produce exactly what the client's own render of the same
  page produces - otherwise hydration rebuilds nodes instead of adopting them. Every
  normalization step here must therefore match the client renderer (renderer.mjs), clause by
  clause.

  ## Examples

      iex> dom = {:element, "div", [{"class", [text: "big"]}], [{:text, "Hologram"}]}
      iex> render_tree(dom, %Env{}, %Server{})
      {{:element, "div", [{"class", [text: "big"]}], [{:text, "Hologram"}]}, %{}, %Server{}}
  """
  @spec render_tree(expanded_dom, Env.t(), Server.t()) ::
          {tree, %{String.t() => %{module: module, struct: Component.t()}}, Server.t()}
  def render_tree(dom, env, server_struct)

  def render_tree({:component, module, props_dom, children_dom}, env, server_struct) do
    expanded_children_dom = expand_slots(children_dom, env.slots, env.slots_parent_module)

    given_props =
      props_dom
      |> cast_props(module)
      |> inject_props_from_context(module, env.context)

    # A default is checked as declared, and its server-only values are replaced by placeholders
    # only then, since the :values it has to be one of are declared the same way.
    props =
      given_props
      |> inject_default_prop_values(module)
      |> validate_props(module, env.parent_module)
      |> strip_default_prop_values(given_props)

    key_scope = component_key_scope(explicit_key(props_dom), props, env.key_scope)

    if has_cid_prop?(props) do
      render_stateful_component(
        module,
        props,
        expanded_children_dom,
        env,
        server_struct,
        key_scope
      )
    else
      # A component rendered without a cid has no struct and no state, so its derived fields are
      # computed from its props for this render alone.
      #
      # WARNING: must match the client renderer's #renderComponent.
      derived =
        compute_derived(
          module.__derived__(),
          module,
          props,
          %{},
          %{},
          [{:stateless, true} | derived_compute_opts(module)]
        )

      render_template(
        module,
        Map.merge(props, derived),
        expanded_children_dom,
        env,
        server_struct,
        key_scope
      )
    end
  end

  # A dynamic tag decides between the element and the component branch at render time, then behaves
  # exactly like the equivalent static tag would. Its name and attribute names only exist once the
  # page renders, out of the compiler's reach, so their spelling is checked by the render.
  def render_tree({:dynamic_tag, {tag_name}, attrs_dom, children_dom}, env, server_struct)
      when is_binary(tag_name) do
    # The slot, window and document clauses take only a tag with no children, the one shape they
    # have, and anything else renders as an element like any other dynamic tag.
    renders_element? = tag_name not in ["document", "slot", "window"] or children_dom != []

    if List.keymember?(attrs_dom, "$ref", 0) do
      validate_ref_tag(tag_name, renders_element?)
    end

    attrs_dom = drop_prop_reads(attrs_dom)

    if renders_element? do
      render_element(tag_name, attrs_dom, children_dom, env, server_struct, :dynamic_tag)
    else
      render_tree({:element, tag_name, attrs_dom, children_dom}, env, server_struct)
    end
  end

  def render_tree({:dynamic_tag, {module}, props_dom, children_dom}, env, server_struct)
      when is_atom(module) do
    if Reflection.component?(module) do
      # WARNING: must match the client renderer's #renderDynamicTag (renderer.mjs).
      if List.keymember?(props_dom, "$ref", 0) do
        raise Hologram.MisuseError,
          message:
            "$ref can't go on the #{Reflection.module_name(module)} component a dynamic tag renders - " <>
              "a component renders no element of its own, so put $ref on an element in its template " <>
              "and pass the ref as a prop, like input_ref={:search}"
      end

      render_tree({:component, module, props_dom, children_dom}, env, server_struct)
    else
      raise ArgumentError,
        message: invalid_dynamic_tag_value_message(module) <> ", which is not a component module"
    end
  end

  def render_tree({:dynamic_tag, {value}, _attrs_dom, _children_dom}, _env, _server_struct) do
    raise ArgumentError, message: invalid_dynamic_tag_value_message(value)
  end

  # Kept in the tree for the HTML projection. The client renderer renders a doctype to nothing,
  # since the document it patches already has one, except in a script or a style element, where both
  # renderers refuse it.
  def render_tree({:doctype, content}, _env, server_struct) do
    {{:doctype, content}, %{}, server_struct}
  end

  def render_tree({:element, "slot", _attrs_dom, []}, %Env{} = env, server_struct) do
    # Slot content was written in the template that supplied it, not in the one holding the <slot />,
    # so a component in it belongs to the supplier. Without this a page's whole template would be
    # attributed to its layout, since a page's DOM is the layout's slot content.
    slot_env = %Env{
      env
      | ancestors: open_spelling(env.ancestors),
        slots: [],
        parent_module: env.slots_parent_module
    }

    render_tree(env.slots[:default], slot_env, server_struct)
  end

  # The <window> and <document> tags bind events to the window or document on the client. They have
  # no server rendering - they produce no markup and no hydration node. Their $data_transfer is
  # judged all the same, as the client judges it.
  def render_tree({:element, tag_name, attrs_dom, []}, _env, server_struct)
      when tag_name in ["window", "document"] do
    validate_data_transfer(attrs_dom, tag_name)

    {nil, %{}, server_struct}
  end

  # Children of a void element are rendered even though no projection shows them, so that whatever
  # side effects the render has (component inits, server struct mutations) do not depend on the
  # tag they happen to sit in.
  #
  # An element is one node of whatever children list it sits in, so a loop item's key reaches the
  # element and stops there: its children make a list of their own.
  #
  # WARNING: must match the client renderer's #renderElement, which clears the key scope for the
  # children the same way.
  def render_tree({:element, tag_name, attrs_dom, children_dom}, %Env{} = env, server_struct) do
    render_element(tag_name, attrs_dom, children_dom, env, server_struct, :template)
  end

  # Trusted HTML stays a node of its own in the tree, holding the string it was given: normalizing
  # it is a print concern, like escaping, and the client builds from the same string.
  #
  # WARNING: must match the client renderer's expression case (renderer.mjs). These clauses come
  # before the script and style one, which stringifies the value first. Trusted HTML inside an
  # element whose content is text is refused by the element clause.
  def render_tree({:expression, {%TrustedHTML{html: html}}}, env, server_struct) do
    validate_trusted_html_nesting(html, env)

    {{:trusted_html, html}, %{}, server_struct}
  end

  def render_tree({:expression, {{:safe, _iodata}}}, _env, _server_struct) do
    raise_phoenix_safe_tuple()
  end

  # An expression evaluated inside a script or a style element is escaped in the tree, unlike every
  # other text there, which is held unescaped and escaped by whatever prints it. This is deliberate:
  # in the tree the value merges with the element's literal code, which is the last moment the two
  # are distinguishable, so the escaping that keeps a value from ending the element, and from ending
  # the string literal the template wrote it into, has to happen before they merge.
  #
  # How a value is written depends on the text before it too. So it renders to a marker holding the
  # value's unescaped text, which the element clause replaces once all the children are
  # rendered - see write_code_children/2 and write_json_script_children/1.
  #
  # WARNING: must match the client renderer's expression case (renderer.mjs).
  def render_tree({:expression, {value}}, %Env{tag_name: tag_name}, server_struct)
      when tag_name in @raw_text_elems do
    {{:interpolated_value, stringify(value)}, %{}, server_struct}
  end

  def render_tree({:expression, {value}}, env, server_struct) do
    text = stringify(value)

    validate_text_nesting(text, env)

    {{:text, text}, %{}, server_struct}
  end

  # A loop's iteration renders into the children list the loop sits in, so the nodes it places
  # there carry the item's key on top of the place they hold in the template. Its scope starts
  # afresh even when the item has no key, so an enclosing item's part stays an outer part.
  #
  # WARNING: must match the client renderer's loop_item case (renderer.mjs).
  def render_tree({:loop_item, source, nodes}, %Env{} = env, server_struct) do
    key_scope = %{level: item_key_part(source), outer: key_scope_parts(env.key_scope)}

    render_tree(nodes, %Env{env | key_scope: key_scope}, server_struct)
  end

  def render_tree({:public_comment, children_dom}, %Env{} = env, server_struct) do
    validate_comment_nesting(env)

    # A comment's children are not the content of the element it sits in, and the browser reads them
    # as text, so their nesting isn't checked. Inside a script or a style element the element clause
    # refuses the comment.
    #
    # WARNING: must match the client renderer's #renderPublicComment, which clears the same.
    children_env = %Env{env | ancestors: nil, json_script?: false, key_scope: nil, tag_name: nil}

    {children, component_registry, mutated_server_struct} =
      render_tree(children_dom, children_env, server_struct)

    # Checked on the rendered children, since the value can get here through a nested element.
    if contains_trusted_html?(children) do
      raise ArgumentError,
        message:
          "trusted HTML can't be interpolated inside an HTML comment, only as an element's content"
    end

    {{:public_comment, children}, component_registry, mutated_server_struct}
  end

  # Slot content passed on through a nested slot renders as written by the template that supplied it,
  # whose names the build checked with no namespace known, like any other slot content.
  #
  # WARNING: must match the client renderer's slot_content case (renderer.mjs).
  def render_tree({:slot_content, module, nodes}, %Env{} = env, server_struct) do
    slot_content_env = %Env{env | ancestors: open_spelling(env.ancestors), parent_module: module}

    render_tree(nodes, slot_content_env, server_struct)
  end

  def render_tree({:text, text}, env, server_struct) do
    validate_text_nesting(text, env)

    {{:text, text}, %{}, server_struct}
  end

  # WARNING: must match the client renderer's #renderNodes step for step: filter out nil input
  # nodes, render each node, splice one level of node lists (a component renders to a list), then
  # merge adjacent text nodes. List.wrap/1 also drops nil render results (<window>, <document>),
  # which the client's merge step does.
  def render_tree(nodes, env, server_struct) when is_list(nodes) do
    # There may be nil DOM nodes resulting from "if" blocks, e.g. {%if false}abc{/if}
    {reversed_node_lists, component_registry, mutated_server_struct} =
      nodes
      |> Enum.filter(& &1)
      |> Enum.reduce({[], %{}, server_struct}, fn node,
                                                  {acc_node_lists, acc_component_registry,
                                                   acc_server_struct} ->
        {tree, component_registry, mutated_server_struct} =
          render_tree(node, env, acc_server_struct)

        {[List.wrap(tree) | acc_node_lists],
         Map.merge(acc_component_registry, component_registry), mutated_server_struct}
      end)

    merged_nodes =
      reversed_node_lists
      |> Enum.reverse()
      |> Enum.concat()
      |> merge_neighbouring_text_nodes()

    {merged_nodes, component_registry, mutated_server_struct}
  end

  @doc """
  Converts a value to the text it contributes to a script element: its string form, escaped as
  the text of a JavaScript string literal.

  Every character that could end the literal, end the script element or be altered by the HTML
  parser on the way in is written as an escape sequence that reads back as that character, and
  every other character travels as itself. The value therefore reaches the script unchanged when
  the template writes it between quotes of any kind, and it holds nothing that ends the script it
  is part of. What it could form with the text before it is up to the caller.

  ## Examples

      iex> stringify_for_script_interpolation("hello")
      "hello"

      iex> stringify_for_script_interpolation(~s(say "hi"))
      ~S(say \\"hi\\")

      iex> stringify_for_script_interpolation("</script>")
      ~S(\\u{3C}/script>)
  """
  @spec stringify_for_script_interpolation(any) :: String.t()
  def stringify_for_script_interpolation(value) do
    value
    |> stringify()
    |> String.replace(@script_text_escapable_chars, &Map.fetch!(@script_text_escapes, &1))
  end

  @doc """
  Converts a value to the text it contributes to a style element: its string form, escaped as the
  text of a CSS string literal.

  Every character that could end the literal, end the style element or be altered by the CSS
  tokenizer on the way in is written as an escape sequence that reads back as that character, and
  every other character travels as itself - ">" and "&" included, so a child combinator survives.
  The value therefore reaches the stylesheet unchanged when the template writes it between quotes
  of either kind, and it holds nothing that ends the style element it is part of. What it could form
  with the text before it is up to the caller.

  ## Examples

      iex> stringify_for_style_interpolation("nav > a")
      "nav > a"

      iex> stringify_for_style_interpolation(~s(say "hi"))
      ~S(say \\"hi\\")

      iex> stringify_for_style_interpolation("</style>")
      ~S(\\00003C /style>)
  """
  @spec stringify_for_style_interpolation(any) :: String.t()
  def stringify_for_style_interpolation(value) do
    value
    |> stringify()
    |> String.replace(@style_text_escapable_chars, &Map.fetch!(@style_text_escapes, &1))
  end

  # How much of an element's attribute names the render checks, see validate_name_spellings/6.
  defp attribute_spelling_check(spelling, _open?) when spelling in [:dynamic_tag, :spread],
    do: :all

  defp attribute_spelling_check(_spelling, true), do: :namespace_dependent

  defp attribute_spelling_check(_spelling, false), do: :none

  # The props the layout declaration spells out hold placeholders for their server-only values, like
  # the page values merged over them.
  defp build_layout_props_dom(page_module, page_values) do
    page_module.__layout_props__()
    |> Entity.strip_server_only_deep()
    |> Enum.into(%{cid: "layout"})
    |> Map.merge(page_values)
    |> Enum.map(fn {name, value} -> {to_string(name), [expression: {value}]} end)
  end

  defp cast_props(props_dom, module) do
    props_dom
    |> drop_prop_reads()
    |> expand_prop_spreads()
    |> filter_allowed_props(module)
    |> Stream.map(&evaluate_prop_value/1)
    |> Stream.map(&normalize_prop_name/1)
    |> Enum.into(%{})
  end

  # Whether the build checked the names of the elements its template writes inside the element for
  # their namespace: once the element tells their namespace, and until something it doesn't write,
  # like a component or slot content, starts. An element whose start tag ends SVG or MathML content
  # is in HTML, and so tells it. A dynamic tag's content goes where the render puts it, and an
  # annotation-xml's encoding can come from an expression, so neither tells it.
  #
  # WARNING: must match the client renderer's #childrenCheckedSpelling (renderer.mjs).
  defp children_checked_spelling?(_tag_name, :dynamic_tag, _checked_spelling?), do: false

  defp children_checked_spelling?("annotation-xml", _spelling, _checked_spelling?), do: false

  defp children_checked_spelling?(tag_name, _spelling, checked_spelling?) do
    checked_spelling? or Nesting.foreign_breakout?(tag_name, [])
  end

  # The context the children of an element printed in the given context sit in. Attribute values
  # matter only to annotation-xml, whose encoding decides whether its content is HTML.
  defp children_context(tag_name, attributes, context) do
    namespace = HTMLNormalizer.element_namespace(tag_name, context)

    attributes =
      if tag_name == "annotation-xml" do
        Enum.map(attributes, fn
          {name, []} -> {name, ""}
          {name, [text: value]} -> {name, value}
        end)
      else
        []
      end

    HTMLNormalizer.children_context(tag_name, attributes, namespace)
  end

  defp claim_rendered_ref(ref, module) do
    refs = Process.get(@rendered_refs_key)

    cond do
      is_nil(refs) ->
        :ok

      Map.has_key?(refs, ref) ->
        raise Hologram.MisuseError, message: duplicate_ref_message(ref, refs[ref], module)

      true ->
        Process.put(@rendered_refs_key, Map.put(refs, ref, module))
        :ok
    end
  end

  # HTML attribute names are dash-separated, while Elixir identifiers can't contain dashes, so each
  # name segment converts to the convention of the namespace it lands in. Nesting composes the
  # segments with hyphens, e.g. %{data: %{user_id: 1}} becomes "data-user-id".
  # A flat run of alternating names and values rather than a pair per attribute: the run allocates
  # one array where pairs allocate one per attribute, and it is the cheapest source for the
  # attribute object the client builds out of it.
  defp encode_attributes(attributes) do
    Enum.flat_map(attributes, fn
      {name, [text: value]} -> [encode_text(name), encode_text(value)]
      {name, []} -> [encode_text(name), nil]
    end)
  end

  defp encode_node({:doctype, content}), do: ["d", encode_text(content)]

  defp encode_node({:element, tag_name, attributes, children}) do
    [encode_text(tag_name), encode_attributes(attributes), Enum.map(children, &encode_node/1)]
  end

  defp encode_node({:public_comment, children}) do
    ["c", Enum.map(children, &encode_node/1)]
  end

  defp encode_node({:text, text}), do: encode_text(text)

  defp encode_node({:trusted_html, html}), do: ["h", encode_text(html)]

  defp encode_text(text) do
    if String.valid?(text, :fast_ascii), do: text, else: String.replace_invalid(text)
  end

  # Whether the last "<!--" of a script's literal text is still open at its end. The two dashes of a "<!--"
  # can be those of the "-->" too, as in "<!-->".
  #
  # WARNING: must match the client renderer's #endsInComment (renderer.mjs).
  defp ends_in_comment?(text) do
    case String.split(text, "<!--") do
      [_text] -> false
      parts -> not String.contains?("--" <> List.last(parts), "-->")
    end
  end

  # Whether the given text starts with a whole guarded sequence of the given element.
  #
  # WARNING: must match the client renderer's #completesSequence (renderer.mjs).
  defp completes_sequence?(text, tag_name) do
    text
    |> String.downcase(:ascii)
    |> String.starts_with?(@guarded_sequences[tag_name])
  end

  defp compose_attribute_name(key, name_prefix) do
    segment =
      key
      |> stringify()
      |> validate_spread_key()
      |> String.replace("_", "-")

    if name_prefix, do: name_prefix <> "-" <> segment, else: segment
  end

  # The key scope a component's template renders in. A $key on the component takes the place of the
  # item's own part, and so does the cid of a stateful component placed in a loop item, since the
  # cid already is that component's identity. A stateful component can't take both: two
  # identities could disagree.
  #
  # WARNING: must match the client renderer's #componentKeyScope (renderer.mjs).
  defp component_key_scope({:ok, value}, props, key_scope) do
    if has_cid_prop?(props) do
      raise ArgumentError,
        message: "a stateful component is keyed by its cid, so it can't take $key"
    end

    put_key_scope_level(key_scope, explicit_key_part(value))
  end

  defp component_key_scope(:error, %{cid: cid}, %{} = key_scope) do
    case key_body(cid) do
      nil -> key_scope
      body -> put_key_scope_level(key_scope, "#" <> body)
    end
  end

  defp component_key_scope(:error, _props, key_scope), do: key_scope

  # A derived function reading the database itself gets the rows with their server-only attributes
  # as placeholders, as the browser computes it, so nothing computed from a server-only value
  # reaches the HTML.
  defp compute_derived(entries, module, props, state, computed, opts) do
    Context.in_render(fn ->
      ComponentDerived.compute(entries, module, props, state, computed, opts)
    end)
  end

  # The derived fields of a page or component whose init/3 returned: the ones computed before it, and
  # over again when it changed who is signed in, then the ones reading the state it left.
  defp compute_derived_after_init(
         module,
         props,
         state,
         {before_init, after_init, computed_before_init},
         {server_struct, returned_server_struct},
         page?
       ) do
    compute_opts = derived_compute_opts(module)

    derived_before_init =
      cond do
        returned_server_struct.user_id == server_struct.user_id ->
          computed_before_init

        page? ->
          render_as_user(returned_server_struct.user_id)

          compute_derived(before_init, module, props, state_defaults(module), %{}, compute_opts)

        true ->
          follow_user_change(module, server_struct, returned_server_struct)

          computed_before_init
      end

    # Only a field reading state is a placeholder while init runs, so a component declaring none
    # has nothing to look for - and its state, which can hold every row it loaded, isn't walked.
    if after_init != [] do
      ComponentDerived.validate_state_computed!(state, module, "init/3")
    end

    # Computed over the state with its server-only values replaced by their placeholders, as the
    # browser computes them, so nothing computed from a server-only value reaches the HTML. The
    # struct keeps the real state for the server code that reads it.
    compute_derived(
      after_init,
      module,
      props,
      Entity.strip_server_only_deep(state),
      derived_before_init,
      compute_opts
    )
  end

  defp contains_trusted_html?(nodes) do
    Enum.any?(nodes, fn
      {:trusted_html, _html} -> true
      {:element, _tag_name, _attributes, children} -> contains_trusted_html?(children)
      {:public_comment, children} -> contains_trusted_html?(children)
      _node -> false
    end)
  end

  # The nonce and the element kinds it goes on, as one value of the options print_node/3 carries,
  # or nil when nothing is to be stamped.
  defp csp_stamp(opts) do
    csp_nonce = opts[:csp_nonce]
    nonced_elements = opts[:csp_nonced_elements] || []

    if csp_nonce && nonced_elements != [], do: {csp_nonce, nonced_elements}, else: nil
  end

  defp dedupe_attributes(attrs_dom) do
    attrs_dom
    |> Enum.with_index()
    |> Enum.reverse()
    |> Enum.uniq_by(fn {attr_dom, index} ->
      name = elem(attr_dom, 0)

      # Names that differ only in invalid bytes are the same name once the browser decodes them.
      if String.starts_with?(name, "$"), do: {name, index}, else: encode_text(name)
    end)
    |> Enum.reverse()
    |> Enum.map(fn {attr_dom, _index} -> attr_dom end)
  end

  defp delete_csp_nonce_context(%{emitted_context: context} = page_component_struct) do
    %{
      page_component_struct
      | emitted_context: Map.delete(context, {Hologram, :csp_nonce})
    }
  end

  # A derived field returning a query runs it against the database, policies applied.
  defp derived_compute_opts(module) do
    [run_query: &run_query!(module, &1, &2, &3)]
  end

  # An event with modifiers is a tuple of three as well.
  defp drop_attribute_prop_reads({"$" <> _event, _value_dom, _modifiers} = attr_dom), do: attr_dom

  defp drop_attribute_prop_reads({name_or_spread, value, _prop_reads}),
    do: {name_or_spread, value}

  defp drop_attribute_prop_reads(attr_dom), do: attr_dom

  # Drops the line break the HTML parser drops at the start of a pre, a textarea or a listing from the
  # children of a dynamic tag naming one, and the text node itself when nothing is left of it. Only
  # template text is a text node here, so the line break a value starts with stays. Takes the elements
  # the children sit in, nil when they aren't known, and then the element is read as an HTML one.
  #
  # WARNING: must match the client renderer's #dropLeadingLineBreak (renderer.mjs).
  defp drop_leading_line_break([{:text, text} | rest] = children_dom, tag_name, ancestors)
       when tag_name in @leading_line_feed_elems do
    if ancestors == nil or hd(ancestors).namespace == :html do
      case String.replace(text, ~r/\A(\r\n|\n|\r)/, "") do
        "" -> rest
        kept_text -> [{:text, kept_text} | rest]
      end
    else
      children_dom
    end
  end

  defp drop_leading_line_break(children_dom, _tag_name, _ancestors), do: children_dom

  # What Hologram.Template.PropReads records tells which props aren't ready, which on the server they
  # always are.
  defp drop_prop_reads(attrs_dom), do: Enum.map(attrs_dom, &drop_attribute_prop_reads/1)

  # WARNING: must match the client renderer's #duplicateRefMessage (renderer.mjs).
  defp duplicate_ref_message(ref, first_module, second_module) do
    "two elements are rendered under the ref #{inspect(ref)}#{ref_writers(first_module, second_module)} - " <>
      "a ref names one element, so give each element a ref of its own, " <>
      "like #{ref_example(ref)} for the items of a loop"
  end

  # The browser answers a derived field's query from the rows sync sends it, so every type the query
  # reads has to be one sync sends. The build lists those from the names browser code spells (see
  # Hologram.Compiler.build_sync_constants/3), so a type reached only through a name the code builds
  # at run time is missing - and without this the browser would show the rows the render carried and
  # never update them.
  #
  # WARNING: must match the client's QueryCheck.unsyncedRefusal (query_check.mjs), messages included.
  defp validate_synced_types!(module, name, term) do
    synced_types = QueryCache.synced_types()

    unsynced_types =
      term
      |> Window.entity_types()
      |> Enum.reject(&(&1 in synced_types))

    if unsynced_types != [] do
      rows = if length(unsynced_types) == 1, do: "its rows", else: "their rows"

      raise Hologram.MisuseError,
        message:
          "derived field #{inspect(name)} in #{Reflection.module_name(module)} reads #{Enum.map_join(unsynced_types, ", ", &inspect/1)}, which browser code never names, so sync never sends #{rows} - name the entity type, or the relationship or derived field leading to it, as written in browser code, like include(project) or %Project{}"
    end

    :ok
  end

  # WARNING: must match the client renderer's valueDomToBitstring: parts evaluate raw and concatenate,
  # with no escaping. An attribute value lands in the DOM through setAttribute on the client, a
  # prop is a value a component receives rather than markup, and the HTML projection escapes
  # either one at print time.
  defp value_dom_to_text(value_dom) do
    Enum.map_join(value_dom, fn
      {:text, text} ->
        text

      {:expression, {%TrustedHTML{}}} ->
        raise ArgumentError,
          message:
            "trusted HTML can't be interpolated in an attribute value or in a prop value made of several parts, only as an element's content"

      {:expression, {{:safe, _iodata}}} ->
        raise_phoenix_safe_tuple()

      {:expression, {value}} ->
        stringify(value)
    end)
  end

  # Writes the first character, which has to be an ASCII one, as an escape. Both escapes read back as the
  # character inside a string literal, and a letter's does in an identifier too. The script one has four
  # digits, since a regular expression without the u flag doesn't read the form in braces. The space the
  # CSS one ends with is a part of it - see @style_text_escapes.
  #
  # WARNING: must match the client renderer's #escapeFirstChar (renderer.mjs).
  defp escape_first_char(<<char, rest::binary>>, tag_name) do
    hex = Integer.to_string(char, 16)

    case tag_name do
      "script" -> "\\u" <> String.pad_leading(hex, 4, "0") <> rest
      "style" -> "\\" <> String.pad_leading(hex, 6, "0") <> " " <> rest
    end
  end

  # Backslash-escapes the characters key parts are delimited by. The slot key holds no "#", its hash
  # being base 36, so with values escaped every unescaped "#" after it starts a part, every
  # unescaped ":" is a suffix Vdom.dedupeKeys adds on the client, and every unescaped "," inside a
  # tuple's body ends one of its elements. A value can therefore never pose as another part, as a
  # repeat's number or as two elements of a tuple.
  #
  # WARNING: must match the client renderer's #escapeKeyText (renderer.mjs).
  defp escape_key_text(text) do
    String.replace(text, ["\\", "#", ":", ","], &("\\" <> &1))
  end

  # Writes every "<" as an escape. An unpaired backslash before one gets a second backslash, since it would
  # otherwise pair with the escape's own.
  #
  # WARNING: must match the client renderer's #escapeJsonScriptLiteralText (renderer.mjs).
  defp escape_json_script_literal_text(text) do
    Regex.replace(~r/\\.|</s, text, fn
      "<" -> "\\u003C"
      "\\<" -> "\\\\\\u003C"
      escape -> escape
    end)
  end

  # WARNING: must match the client renderer's #escapeJsonStringText (renderer.mjs).
  defp escape_json_string_text(text) do
    String.replace(
      text,
      @json_string_text_escapable_chars,
      &Map.fetch!(@json_string_text_escapes, &1)
    )
  end

  # Writes a value that is JSON itself, such as a whole document or a number. It isn't checked to be
  # valid.
  #
  # Valid JSON has a "<" only inside a string, where the escape reads back as it, and a raw carriage
  # return only as whitespace. The HTML parser turns "\r\n" and "\r" into "\n", so they are written
  # that way, or the text the client renders would differ from the one in the page.
  #
  # WARNING: must match the client renderer's #escapeJsonText (renderer.mjs).
  defp escape_json_text(text) do
    text
    |> String.replace(["\r\n", "\r"], "\n")
    |> String.replace("<", "\\u003C")
  end

  # Writes the first character of a literal text as an escape when the text completes a guarded
  # sequence the text before it starts. Neighbouring literal texts are merged and a value that goes on
  # with such a start has its first character escaped, so only an empty value can stand between the two.
  #
  # WARNING: must match the client renderer's #escapeLiteralContinuation (renderer.mjs).
  defp escape_literal_continuation(text, "", _tag_name), do: text

  defp escape_literal_continuation(text, sequence_start, tag_name) do
    if completes_sequence?(sequence_start <> text, tag_name) do
      escape_first_char(text, tag_name)
    else
      text
    end
  end

  # Writes the first character after the "<" of every script tag in a script's literal text as an escape.
  #
  # WARNING: must match the client renderer's #escapeLiteralScriptTags (renderer.mjs).
  defp escape_literal_script_tags(nodes) do
    Enum.map(nodes, fn
      {:text, text} ->
        escaped_text =
          Regex.replace(~r"<(/?script[\t\n\f\r />])"i, text, fn _match, tag ->
            "<" <> escape_first_char(tag, "script")
          end)

        {:text, escaped_text}

      node ->
        node
    end)
  end

  # A public comment spelled like one a trusted HTML range is printed between would be taken by the
  # client for one (see HTMLNormalizer), so its hyphen is written as an entity, which the text of a
  # comment keeps as it is.
  #
  # WARNING: must match the client renderer's #escapeRangeMarker (renderer.mjs).
  defp escape_range_marker(text) do
    if text in [HTMLNormalizer.range_start_marker(), HTMLNormalizer.range_end_marker()] do
      String.replace(text, "-", "&#45;")
    else
      text
    end
  end

  # Writes the first character of an escaped value as an escape when the value completes a guarded
  # sequence the text before it starts, or goes on with it to its end, so that what follows could
  # complete it.
  #
  # WARNING: must match the client renderer's #escapeValueContinuation (renderer.mjs).
  defp escape_value_continuation("", _sequence_start, _tag_name), do: ""

  defp escape_value_continuation(text, "", _tag_name), do: text

  defp escape_value_continuation(text, sequence_start, tag_name) do
    candidate = sequence_start <> text

    if completes_sequence?(candidate, tag_name) or sequence_start?(candidate, tag_name) do
      escape_first_char(text, tag_name)
    else
      text
    end
  end

  defp evaluate_prop_value({name, [expression: expression]}) do
    {name, expression_value(expression)}
  end

  # WARNING: must match the client renderer's #evalutatePropValue: parts evaluate raw and
  # concatenate, with no escaping. A prop is a value the component receives rather than markup,
  # so the HTML projection escapes it at print time, like every other text the tree holds.
  defp evaluate_prop_value({name, value_dom}) do
    {name, value_dom_to_text(value_dom)}
  end

  # WARNING: must match the client renderer's #evaluateTemplate.
  #
  # A template reads `@name` as `vars.name`, so a var the template doesn't have fails as a KeyError
  # on the vars map, which names neither the var nor the template. The template gets the map with
  # a marker key put in, which is what tells that KeyError apart from one raised on any other map -
  # one the template holds or builds. The one way around it is a template handing the bare `vars`
  # on to a helper that reads a missing key from it. The marker costs a copy of the map per render,
  # the rescue nothing until something raises.
  #
  # Every template renders through here, so this is where the server-only values the server holds
  # are replaced by their placeholders: what a template reads is what the browser's copy holds, and
  # neither the HTML nor the props it passes on carry a value the browser never gets. A row the
  # template reads from the database itself is stripped the same way. Text carries no origin, so
  # the check can't sit on the HTML.
  defp evaluate_template(module, vars) do
    marked_vars =
      vars
      |> Entity.strip_server_only_deep()
      |> Map.put(:__hologram_vars__, true)

    Context.in_render(fn -> module.template().(marked_vars) end)
  rescue
    error in KeyError ->
      case error do
        %KeyError{key: key, term: %{__hologram_vars__: true}} when is_atom(key) ->
          reraise Hologram.MisuseError,
                  [message: undefined_var_message(key, module, vars)],
                  __STACKTRACE__

        _error ->
          reraise error, __STACKTRACE__
      end
  end

  defp expand_attribute(attr_dom)

  # A spread's own entries are sorted by name, so that rendering is reproducible: map key order is
  # undefined in Erlang, and a keyword list's order decides only which duplicate key wins, never how
  # the surviving entries are laid out. The sort is stable, which is what keeps that later-wins rule
  # intact. Only the block a single spread expands to is sorted, so attributes written literally in
  # the markup keep their authored position.
  defp expand_attribute({:spread, {value}}) do
    value
    |> expand_spread_attributes(nil)
    |> Enum.sort_by(fn {name, _value_dom} -> name end)
  end

  defp expand_attribute(attr_dom), do: [attr_dom]

  # Spread entries are splatted into synthetic named attributes at the spread's position, so that
  # everything downstream (event attribute filtering, boolean attribute rules, value rendering) is
  # reached through the same path as attributes written literally in the markup. Names then resolve
  # positionally, last one wins.
  defp expand_attribute_spreads(attrs_dom) do
    if Enum.any?(attrs_dom, &match?({:spread, _value}, &1)) do
      attrs_dom
      |> Enum.flat_map(&expand_attribute/1)
      |> dedupe_attributes()
    else
      attrs_dom
    end
  end

  defp expand_prop(prop_dom)

  defp expand_prop({:spread, {value}}), do: expand_spread_props(value)

  defp expand_prop(prop_dom), do: [prop_dom]

  # Spread entries are splatted into synthetic named props at the spread's position, so that
  # everything downstream (filtering to declared props, name normalization, context injection,
  # defaults, cid detection) is reached through the same path as props written literally in the
  # markup. Names then resolve positionally, last one wins, which the final collapse into a map
  # already does - no deduplication step is needed here.
  defp expand_prop_spreads(props_dom) do
    if Enum.any?(props_dom, &match?({:spread, _value}, &1)) do
      Enum.flat_map(props_dom, &expand_prop/1)
    else
      props_dom
    end
  end

  defp expand_slots(dom, slots, supplier)

  defp expand_slots(nodes, slots, supplier) when is_list(nodes) do
    nodes
    |> Enum.map(&expand_slots(&1, slots, supplier))
    |> List.flatten()
  end

  defp expand_slots({:component, module, props_dom, children_dom}, slots, supplier) do
    {:component, module, props_dom, expand_slots(children_dom, slots, supplier)}
  end

  defp expand_slots({:dynamic_tag, {value}, attrs_dom, children_dom}, slots, supplier) do
    {:dynamic_tag, {value}, attrs_dom, expand_slots(children_dom, slots, supplier)}
  end

  # The content goes on rendering as written by the template that supplied it, though it now sits in
  # the children of a usage another template wrote.
  defp expand_slots({:element, "slot", _attrs_dom, []}, slots, supplier) do
    case slots[:default] do
      nil -> nil
      content -> {:slot_content, supplier, content}
    end
  end

  defp expand_slots({:element, tag_name, attrs_dom, children_dom}, slots, supplier) do
    {:element, tag_name, attrs_dom, expand_slots(children_dom, slots, supplier)}
  end

  defp expand_slots({:loop_item, source, nodes}, slots, supplier) do
    {:loop_item, source, expand_slots(nodes, slots, supplier)}
  end

  defp expand_slots(node, _slots, _supplier), do: node

  defp expand_spread_attribute({key, value}, name_prefix) do
    name = compose_attribute_name(key, name_prefix)

    if nested_spread_value?(value) do
      expand_spread_attributes(value, name)
    else
      [{name, [expression: {value}]}]
    end
  end

  defp expand_spread_attributes(value, name_prefix) do
    value
    |> spread_entries()
    |> Enum.flat_map(&expand_spread_attribute(&1, name_prefix))
  end

  # Props live in the Elixir namespace, so unlike attribute names they are verbatim and flat - a map
  # or keyword list entry value is simply a raw prop value, and doesn't compose a nested name.
  defp expand_spread_props(value) do
    value
    |> spread_entries()
    |> Enum.map(fn {key, entry_value} ->
      name =
        key
        |> stringify()
        |> validate_spread_key()

      {name, [expression: {entry_value}]}
    end)
  end

  # The template author's $key among a component's props: the expression part of its value, which on
  # a dynamic tag follows the key of the tag's place.
  defp explicit_key(props_dom) do
    Enum.find_value(props_dom, :error, fn
      {"$key", value_dom} ->
        Enum.find_value(value_dom, fn
          {:expression, expression} -> {:ok, expression_value(expression)}
          _part -> nil
        end)

      _prop_dom ->
        nil
    end)
  end

  # Why a value that can't be a key can't be one, for the $key error. Only a binary that isn't
  # valid UTF-8 gets here among strings, and only a map whose :id can't be a key among maps.
  #
  # WARNING: must match the client renderer's #explicitKeyHint (renderer.mjs).
  defp explicit_key_hint(value) when is_binary(value), do: "strings must be valid UTF-8"

  defp explicit_key_hint(value) when is_map(value), do: "the map has no :id that can be a key"

  defp explicit_key_hint(value) do
    {:error, hint} = Identifier.check(value)
    hint
  end

  # The key part of a $key the template author wrote, which raises for a value that can't be a
  # key, since the author asked for that key. A map or struct gives the part a loop over it would
  # give it, so $key={comment} keys a comment the way the automatic key does.
  #
  # WARNING: must match the client renderer's #explicitKeyPart (renderer.mjs).
  defp explicit_key_part(value) when is_map(value) do
    item_key_part({value}) || raise_invalid_explicit_key(value)
  end

  defp explicit_key_part(value) do
    case key_body(value) do
      nil -> raise_invalid_explicit_key(value)
      body -> "#" <> body
    end
  end

  # The value an expression evaluates to: the one value of {value}, or the whole tuple when the
  # braces hold none or several, so $key={:post, id} and $key={{:post, id}} give the same key.
  #
  # WARNING: must match the client renderer's #expressionValue (renderer.mjs).
  defp expression_value({value}), do: value

  defp expression_value(expression), do: expression

  # The name a fill marker files its value under: the text of its name attribute.
  defp fill_name(attributes) do
    Enum.find_value(attributes, fn
      {"name", [text: name]} -> name
      _attribute -> nil
    end)
  end

  defp filter_allowed_props(props_dom, module) do
    registered_prop_names =
      module.__props__()
      |> Enum.reject(fn {_name, _type, opts} -> opts[:from_context] end)
      |> Enum.map(fn {name, _type, _opts} -> to_string(name) end)

    allowed_prop_names = ["cid" | registered_prop_names]

    Enum.filter(props_dom, fn {name, _value_dom} -> name in allowed_prop_names end)
  end

  defp has_cid_prop?(props) do
    Enum.any?(props, fn {name, _value} -> name == :cid end)
  end

  # Whether a value not written yet stands after a "<!--" of the literal text that no "-->" closes before
  # it. Neighbouring literal texts are merged and the first such value settles it, so only the text right
  # before a value has to be checked.
  #
  # WARNING: must match the client renderer's #holdsValueInComment (renderer.mjs).
  defp holds_value_in_comment?(nodes) do
    nodes
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.any?(fn
      [{:text, text}, {:interpolated_value, _value}] -> ends_in_comment?(text)
      _nodes -> false
    end)
  end

  # The client works every struct's props and derived fields out again during its first render, so
  # sending them would put each value in the payload a second time - a prop once inside the parent's
  # state and once as the child's props, a derived field's rows once beside the rows the page
  # carries - for the client to immediately overwrite. The keys stay and hold an empty map: the
  # client reads the fields with :maps.get/2, which raises on a key that isn't there. What this
  # relies on is that nothing runs a handler before that first render, which is why PageMount
  # (page_mount.mjs) says so where it orders its drains.
  defp hollow_struct(component_registry) do
    Map.new(component_registry, fn {cid, %{module: module, struct: struct}} ->
      {cid, %{module: module, struct: %{struct | derived: %{}, props: %{}}}}
    end)
  end

  # What the template is handed is what the query asked for: a relationship read only for the rows
  # a path reads keeps the sentinel saying nobody asked for it, as it would had it not been read. A
  # derived field's rows keep what its definition embeds beside what the query asked for.
  defp included_as_asked(rows, term) when is_list(rows),
    do: Enum.map(rows, &included_as_asked(&1, term))

  defp included_as_asked(%entity_type{} = row, term) do
    entity_type
    |> Entity.loadable_names()
    |> Enum.reduce(row, fn name, acc ->
      case Map.fetch(term.include, name) do
        {:ok, nil} ->
          acc

        {:ok, sub_term} ->
          rows_term = Derived.rows_term(entity_type, name, sub_term)

          Map.update!(acc, name, &included_as_asked(&1, rows_term))

        :error ->
          Map.put(acc, name, %NotIncluded{__meta__: %{field: name}})
      end
    end)
  end

  defp included_as_asked(result, _term), do: result

  # The props are both handed to init and written back onto whatever it returned, so the field holds
  # the props the render actually used rather than anything a handler put there. That is what lets a
  # later handler read a prop's current value instead of a copy taken when the component mounted.
  # A page reaches this with its URL params in the props position, which is how its params land on
  # its struct too.
  #
  # The declared state defaults are in place before init runs, so init sees them and can override
  # them, and a component or page with nothing else to set up needs no init at all.
  #
  # The derived fields reading only props are computed before init, so init reads them. The ones
  # reading state hold a placeholder while init runs and are computed once it has returned, from
  # the state it returned - so the template renders once, with what init set.
  #
  # WARNING: the struct it starts from must match the client renderer's #maybeInitComponent.
  defp init_component(module, props, server_struct, page? \\ false) do
    {before_init, after_init} = ComponentDerived.split_by_init(module.__derived__())
    state_defaults = state_defaults(module)
    compute_opts = derived_compute_opts(module)

    computed_before_init =
      compute_derived(before_init, module, props, state_defaults, %{}, compute_opts)

    initial_component_struct = %Component{
      derived: Map.merge(computed_before_init, ComponentDerived.not_computed(after_init)),
      props: props,
      state: state_defaults
    }

    init_result =
      if Reflection.has_function?(module, :init, 3) do
        module.init(props, initial_component_struct, server_struct)
      else
        {initial_component_struct, server_struct}
      end

    {component_struct, initialized_server_struct} =
      case init_result do
        {component_struct, mutaded_server_struct} ->
          {component_struct, mutaded_server_struct}

        %Component{} = component_struct ->
          {component_struct, server_struct}

        %Server{} = mutated_server_struct ->
          {initial_component_struct, mutated_server_struct}
      end

    validate_declared_state(component_struct.state, module, "init/3")

    returned_server_struct = put_carried_changes(initialized_server_struct, module, server_struct)

    validate_no_next_page(component_struct.next_page, module)
    if !page?, do: validate_no_status(returned_server_struct.status, module)

    # A page that ends the request isn't rendered, and its init/3 needn't have set the state the
    # derived fields read, so they aren't computed.
    derived =
      if returned_server_struct.status do
        component_struct.derived
      else
        compute_derived_after_init(
          module,
          props,
          component_struct.state,
          {before_init, after_init, computed_before_init},
          {server_struct, returned_server_struct},
          page?
        )
      end

    {%{component_struct | derived: derived, props: props}, %{returned_server_struct | cid: nil}}
  end

  # What follows a page's init/3 that changed who is signed in renders for the user it left signed
  # in. What the render gathered before it belongs to the previous user, so it stays behind.
  defp render_as_user(user_id) do
    Context.put_actor(user_id)
    Carry.start()
  end

  # A layout's or child's init/3 changed who is signed in. When the render read anything as the
  # previous user, part of the page is theirs, so it starts over (see render_page/4). The page's
  # {Hologram, :user} context counts, worked out for them even for a visitor, as does a query that
  # found nothing. With nothing read, as in an app with no data model, the render just goes
  # on as the new user. Outside a page render there's no actor to move.
  defp follow_user_change(module, server_struct, returned_server_struct) do
    user_id = returned_server_struct.user_id

    cond do
      not Carry.active?() ->
        :ok

      RoleGrant.user_entity() != nil or Carry.read?() ->
        changes = response_changes(module, server_struct, returned_server_struct)
        throw({@restart_render, user_id, changes})

      true ->
        warn_user_changed(module)
        Context.put_actor(user_id)
    end
  end

  defp warn_user_changed(module) do
    Logger.warning(
      "Hologram: #{inspect(module)} changed the logged-in user in its init/3 while the page was " <>
        "rendering. The page's init/3 has already run for the previous user and may run a second " <>
        "time. Change the user in the page's middleware or in a command instead. A later version " <>
        "of Hologram will raise an error here."
    )
  end

  # The session entries, cookies and response headers one init/3 set or deleted, each as the key
  # and what the returned struct holds under it, :error for a deleted one, and the body it set. Only
  # that init/3's: the ones before it run again, and a change carried over would then be made twice.
  # Named by the component and its cid, which the render for the new user gives it again.
  #
  # A write of the value already there changes the entry's operation and not its value. Its value
  # goes with it all the same: an earlier init/3 can set another one when it runs again, and the
  # page would then read one value and persist the other.
  defp response_changes(module, server_struct, returned_server_struct) do
    cookie_ops =
      map_changes(server_struct.__meta__.cookie_ops, returned_server_struct.__meta__.cookie_ops)

    session_ops =
      map_changes(server_struct.__meta__.session_ops, returned_server_struct.__meta__.session_ops)

    %{
      component: {module, server_struct.cid},
      cookie_ops: cookie_ops,
      cookies: value_changes(server_struct.cookies, returned_server_struct.cookies, cookie_ops),
      response_fields: field_changes(server_struct, returned_server_struct, [:response_body]),
      response_headers:
        map_changes(server_struct.response_headers, returned_server_struct.response_headers),
      session: value_changes(server_struct.session, returned_server_struct.session, session_ops),
      session_ops: session_ops
    }
  end

  defp field_changes(before, returned, fields) do
    for field <- fields,
        value = Map.fetch!(returned, field),
        value != Map.fetch!(before, field),
        do: {field, value}
  end

  defp value_changes(before, returned, op_changes) do
    changes = map_changes(before, returned)
    op_keys = for {key, _op} <- op_changes, not List.keymember?(changes, key, 0), do: key

    changes ++ Enum.map(op_keys, &{&1, Map.fetch(returned, &1)})
  end

  defp map_changes(before, returned) do
    keys = Enum.uniq(Map.keys(before) ++ Map.keys(returned))

    for key <- keys,
        fetched = Map.fetch(returned, key),
        fetched != Map.fetch(before, key),
        do: {key, fetched}
  end

  # Puts back what the init/3 that changed the user set, after it runs again for the new user.
  defp put_carried_changes(returned_server_struct, module, server_struct) do
    case Process.get(@response_changes_key) do
      %{component: {^module, cid}} = changes when cid == server_struct.cid ->
        Process.delete(@response_changes_key)
        put_response_changes(returned_server_struct, changes)

      _no_changes ->
        returned_server_struct
    end
  end

  # The component that changed the user can be left out of the render for the new user, like a
  # sign-in form shown only to a visitor. What it set goes on the response then.
  # So it does when the page's init/3 ends the request instead of rendering for the new user.
  defp put_uncarried_changes(result) do
    case {Process.delete(@response_changes_key), result} do
      {nil, _result} ->
        result

      {changes, {:terminal, server_struct}} ->
        {:terminal, put_response_changes(server_struct, changes)}

      {changes, _result} ->
        %{result | server_struct: put_response_changes(result.server_struct, changes)}
    end
  end

  defp put_response_changes(server_struct, changes) do
    meta = %{
      server_struct.__meta__
      | cookie_ops: put_map_changes(server_struct.__meta__.cookie_ops, changes.cookie_ops),
        session_ops: put_map_changes(server_struct.__meta__.session_ops, changes.session_ops)
    }

    server_struct = %{
      server_struct
      | __meta__: meta,
        cookies: put_map_changes(server_struct.cookies, changes.cookies),
        response_headers:
          put_map_changes(server_struct.response_headers, changes.response_headers),
        session: put_map_changes(server_struct.session, changes.session)
    }

    struct!(server_struct, changes.response_fields)
  end

  defp put_map_changes(map, changes) do
    Enum.reduce(changes, map, fn
      {key, {:ok, value}}, acc -> Map.put(acc, key, value)
      {key, :error}, acc -> Map.delete(acc, key)
    end)
  end

  defp inject_default_prop_values(props, module) do
    Enum.reduce(module.__props__(), props, fn {name, _type, opts}, acc ->
      if !Map.has_key?(acc, name) && Keyword.has_key?(opts, :default) do
        Map.put(acc, name, Keyword.get(opts, :default))
      else
        acc
      end
    end)
  end

  defp inject_props_from_context(props, module, context) do
    props_from_context =
      module.__props__()
      |> Enum.filter(fn {_name, _type, opts} ->
        opts[:from_context] && Map.has_key?(context, opts[:from_context])
      end)
      |> Enum.map(fn {name, _type, opts} -> {name, context[opts[:from_context]]} end)
      |> Enum.into(%{})

    Map.merge(props, props_from_context)
  end

  defp invalid_dynamic_tag_value_message(value) do
    "dynamic tag expression must evaluate to a component module or an HTML tag name string, got: #{inspect(value)}"
  end

  # The key part of a loop item: its :id, behind the struct's module for a struct, so that items of
  # two struct types sharing an id stay apart. An item whose :id can't be a key gets none and falls
  # back to its position, since nobody asked for that key.
  #
  # WARNING: must match the client renderer's #itemKeyPart (renderer.mjs).
  defp item_key_part({%{id: id} = item}) do
    case key_body(id) do
      nil -> nil
      body -> struct_key_part(item) <> "#" <> body
    end
  end

  defp item_key_part(_source), do: nil

  # Where the given literal text leaves a JSON script, going by where the text before it left it: outside
  # a string, inside one, or inside one right after a backslash that escapes whatever comes next. A
  # byte at a time is enough: no byte of a multi-byte character equals a quote or a backslash.
  #
  # WARNING: must match the client renderer's #jsonPositionAfter (renderer.mjs).
  defp json_position_after("", position), do: position

  defp json_position_after(<<_escaped, rest::binary>>, :string_escape) do
    json_position_after(rest, :string)
  end

  defp json_position_after(<<"\\", rest::binary>>, :string) do
    json_position_after(rest, :string_escape)
  end

  defp json_position_after(<<"\"", rest::binary>>, :string) do
    json_position_after(rest, :outside)
  end

  defp json_position_after(<<"\"", rest::binary>>, :outside) do
    json_position_after(rest, :string)
  end

  defp json_position_after(<<_byte, rest::binary>>, position) do
    json_position_after(rest, position)
  end

  # Whether a script element holds JSON rather than code: it has a type, and every type on it is a JSON
  # one. Every type, since an element can carry two, of which the browser takes the first. The
  # rendered attributes are what is checked, so it doesn't matter how the template wrote the type.
  #
  # WARNING: must match the client renderer's #isJsonScript (renderer.mjs).
  defp json_script?("script", attributes) do
    types = for {"type", value} <- attributes, do: value

    types != [] and Enum.all?(types, &json_script_type?/1)
  end

  defp json_script?(_tag_name, _attributes), do: false

  defp json_script_type?([]), do: false

  # What follows the first ";" is the type's parameters. Only ASCII whitespace around the type is
  # dropped, as the browser drops it.
  defp json_script_type?(text: value) do
    essence =
      value
      |> String.split(";", parts: 2)
      |> hd()
      |> String.replace(~r/\A[\t\n\f\r ]+|[\t\n\f\r ]+\z/, "")
      |> String.downcase(:ascii)

    essence in @json_script_types or String.ends_with?(essence, "+json")
  end

  # A key value as text, tagged by its type so that 1, "1" and :"1" stay apart, or nil for a value
  # that can't be a key. Only an integer, a valid UTF-8 string or an identifier can be one, so nil,
  # true and false can't. An identifier tuple is "t" followed by its elements, each tagged by its
  # type and separated by ",".
  #
  # WARNING: must match the client renderer's #keyBody (renderer.mjs).
  defp key_body(value) when is_integer(value), do: "i" <> Integer.to_string(value)

  defp key_body(value) when is_tuple(value) do
    if Identifier.check(value) == :ok do
      body =
        value
        |> Tuple.to_list()
        |> Enum.map_join(",", &key_body/1)

      "t" <> body
    end
  end

  defp key_body(value) when is_binary(value) do
    if String.valid?(value), do: "s" <> escape_key_text(value)
  end

  defp key_body(value) when is_atom(value) and value not in [nil, true, false] do
    "a" <> escape_key_text(Atom.to_string(value))
  end

  defp key_body(_value), do: nil

  # The key parts a node in the given scope carries after its slot key: its item's own part, then
  # those of the enclosing items it also belongs to the top level of.
  #
  # WARNING: must match the client renderer's #keyScopeParts (renderer.mjs).
  defp key_scope_parts(nil), do: ""

  defp key_scope_parts(%{level: level, outer: outer}), do: (level || "") <> outer

  # The HTML parser drops one line feed right after the start tag of a pre, a textarea or a listing,
  # so content that starts with a line break is printed with a line feed in front of it, which the
  # parser drops instead. A carriage return counts too, since the parser turns it, alone or with the
  # line feed after it, into a line feed first. Takes the context the element sits in.
  #
  # WARNING: must match the client renderer's #printNoscriptNode (renderer.mjs).
  defp leading_line_feed(tag_name, <<first_char, _rest::binary>>, context)
       when tag_name in @leading_line_feed_elems and first_char in [?\n, ?\r] do
    if HTMLNormalizer.element_namespace(tag_name, context) == :html, do: "\n", else: ""
  end

  defp leading_line_feed(_tag_name, _children_html, _context), do: ""

  # An initial page puts the nonce in the context when it is given one, and nothing otherwise.
  defp maybe_put_csp_nonce_context(page_component_struct, opts, true) do
    case opts[:csp_nonce] do
      nil ->
        page_component_struct

      csp_nonce ->
        Component.put_context(
          page_component_struct,
          {Hologram, :csp_nonce},
          csp_nonce
        )
    end
  end

  defp maybe_put_csp_nonce_context(page_component_struct, _opts, false) do
    page_component_struct
  end

  defp maybe_stamp_csp_nonce(attributes, tag_name, csp_stamp) when tag_name in @nonce_elems do
    attributes_without_nonce =
      Enum.reject(attributes, &match?({"nonce", _value}, &1))

    case csp_stamp do
      {csp_nonce, nonced_elements} ->
        if tag_name in nonced_elements do
          [{"nonce", [text: csp_nonce]} | attributes_without_nonce]
        else
          attributes_without_nonce
        end

      nil ->
        attributes_without_nonce
    end
  end

  defp maybe_stamp_csp_nonce(attributes, _tag_name, _csp_stamp), do: attributes

  # WARNING: must match the client renderer's #mergeNeighbouringTextNodes: adjacent text nodes
  # join into one, other nodes pass through. Merged text is also what an HTML parser produces, so
  # the tree stays in the one form the live DOM can hold.
  defp merge_neighbouring_text_nodes(nodes) do
    nodes
    |> Enum.reduce([], fn
      {:text, text}, [{:text, preceding_text} | rest] ->
        [{:text, preceding_text <> text} | rest]

      node, acc ->
        [node | acc]
    end)
    |> Enum.reverse()
  end

  # Maps and keyword lists compose nested attribute names, everything else is a leaf value. Structs
  # are excluded, since they are ordinary values which stringify through String.Chars, e.g. Date.
  defp nested_spread_value?(value) do
    (is_map(value) and not is_struct(value)) or (is_list(value) and Keyword.keyword?(value))
  end

  # WARNING: must match the client renderer's #namespaceLabel (renderer.mjs).
  defp namespace_label(:html), do: "HTML"

  defp namespace_label(:math), do: "MathML"

  defp namespace_label(:svg), do: "SVG"

  # Checks the element against the elements it sits in, and returns the ones its children sit in. A
  # <hologram-fill> marker is printed as the HTML filed under its name, never as an element with its
  # children, so neither it nor anything in it is checked.
  #
  # WARNING: must match the client renderer's #nestingChildrenAncestors (renderer.mjs).
  defp nesting_children_ancestors(_tag_name, _attributes, %Env{ancestors: nil}, _spelling),
    do: nil

  defp nesting_children_ancestors("hologram-fill", _attributes, _env, _spelling), do: nil

  defp nesting_children_ancestors(
         tag_name,
         attributes,
         %Env{ancestors: ancestors} = env,
         spelling
       ) do
    {context, checked_spelling?} =
      case ancestors do
        [] -> {:html, false}
        [parent | _ancestors] -> {parent.context, parent.checked_spelling?}
      end

    namespace = HTMLNormalizer.element_namespace(tag_name, context)

    validate_name_spellings(tag_name, attributes, namespace, spelling, checked_spelling?, env)

    validate_element_nesting(tag_name, attributes, env)

    entry = %{
      tag: tag_name,
      checked_spelling?: children_checked_spelling?(tag_name, spelling, checked_spelling?),
      namespace: namespace,
      context: children_context(tag_name, attributes, context),
      module: env.parent_module
    }

    [Nesting.put_scopes(entry, ancestors) | ancestors]
  end

  # WARNING: must match the client renderer's #nestingMessage (renderer.mjs).
  defp nesting_message(node_description, module, ancestors, index, explanation)

  defp nesting_message(node_description, module, _ancestors, nil, explanation) do
    "#{node_description} rendered by #{nesting_writer(module)} can't be used, " <>
      "since the browser's HTML parser #{explanation}"
  end

  defp nesting_message("text" <> _rest = node_description, module, ancestors, index, explanation) do
    ancestor = Enum.at(ancestors, index)

    "#{node_description} rendered by #{nesting_writer(module)} can't be directly inside the <#{ancestor.tag}> " <>
      "rendered by #{nesting_writer(ancestor.module)}, since the browser's HTML parser #{explanation}"
  end

  defp nesting_message(node_description, module, ancestors, index, explanation) do
    ancestor = Enum.at(ancestors, index)

    "#{node_description} rendered by #{nesting_writer(module)} can't be inside the <#{ancestor.tag}> " <>
      "rendered by #{nesting_writer(ancestor.module)}, since the browser's HTML parser #{explanation}"
  end

  defp nesting_writer(nil), do: "a template"

  defp nesting_writer(module), do: Reflection.module_name(module)

  defp normalize_prop_name({name, value}) do
    {String.to_existing_atom(name), value}
  end

  defp outer_key_parts(nil), do: ""

  defp outer_key_parts(%{outer: outer}), do: outer

  defp print_attribute({name, []}), do: name

  defp print_attribute({name, [text: ""]}), do: name

  defp print_attribute({name, [text: value]}) do
    ~s(#{name}="#{HtmlEntities.encode(value)}")
  end

  defp print_attributes(attributes) do
    attributes
    |> Enum.reject(fn {name, _value} -> String.starts_with?(name, "$") end)
    |> Enum.map_join(" ", &print_attribute/1)
    |> StringUtils.prepend_if_not_empty(" ")
  end

  # The tag the printed node sits in travels down, since it decides whether text is markup or the
  # code of a raw text element.
  defp print_node(nodes, parent_tag_name, print_opts) when is_list(nodes) do
    Enum.map_join(nodes, &print_node(&1, parent_tag_name, print_opts))
  end

  # A <window> or <document> tag renders to no node at all.
  defp print_node(nil, _parent_tag_name, _print_opts), do: ""

  defp print_node({:doctype, content}, _parent_tag_name, _print_opts), do: "<!DOCTYPE #{content}>"

  # A marker for a value written at print time, which the printed page carries in its place.
  defp print_node(
         {:element, "hologram-fill", attributes, _children},
         _parent_tag_name,
         print_opts
       ) do
    Map.get(print_opts.fills, fill_name(attributes), "")
  end

  defp print_node({:element, tag_name, attributes, children}, _parent_tag_name, print_opts) do
    attributes_html =
      attributes
      |> maybe_stamp_csp_nonce(tag_name, print_opts.csp_stamp)
      |> print_attributes()

    if tag_name in @void_elems do
      "<#{tag_name}#{attributes_html} />"
    else
      children_print_opts = %{
        print_opts
        | context: children_context(tag_name, attributes, print_opts.context)
      }

      children_html = print_node(children, tag_name, children_print_opts)

      leading_line_feed = leading_line_feed(tag_name, children_html, print_opts.context)

      "<#{tag_name}#{attributes_html}>#{leading_line_feed}#{children_html}</#{tag_name}>"
    end
  end

  defp print_node({:public_comment, children}, _parent_tag_name, print_opts) do
    text =
      children
      |> print_node(nil, print_opts)
      |> escape_range_marker()

    "<!--#{text}-->"
  end

  defp print_node({:text, text}, parent_tag_name, %{context: :html})
       when parent_tag_name in @raw_text_elems do
    text
  end

  # A script or a style in SVG or MathML, where the parser decodes entities and reads tags. A carriage
  # return is encoded too, since the parser turns a raw one into a line feed. Quotes mean
  # nothing to it in text, so they stay. That keeps a value inside its string literal also when the
  # parser reads the element as an HTML one after all, as it does when an HTML tag like <div> before it
  # ends the <svg>.
  defp print_node({:text, text}, parent_tag_name, _print_opts)
       when parent_tag_name in @raw_text_elems do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace("\r", "&#13;")
  end

  # WARNING: the client renderer's #escapeCommentText (renderer.mjs) must escape the text of a
  # public comment the way this clause does.
  defp print_node({:text, text}, _parent_tag_name, _print_opts), do: HtmlEntities.encode(text)

  # Printed the way the browser's parser reads it under the parent it sits in, between the comments
  # the client finds the range by in a server-rendered page.
  defp print_node({:trusted_html, html}, parent_tag_name, print_opts) do
    normalized_html = HTMLNormalizer.normalize(html, parent_tag_name, print_opts.context)

    "<!--#{HTMLNormalizer.range_start_marker()}-->" <>
      normalized_html <> "<!--#{HTMLNormalizer.range_end_marker()}-->"
  end

  # What print_node/3 carries down the tree: the nonce stamp and the values markers are filled with.
  # The context is where the children of the element being printed sit as the HTML parser sees it
  # (see Hologram.Template.HTMLNormalizer.t:context/0), which trusted HTML among them is
  # normalized for, and which decides whether the text of a script or a style is raw.
  defp print_opts(opts) do
    %{context: :html, csp_stamp: csp_stamp(opts), fills: opts[:fills] || %{}}
  end

  # The ancestors of nodes another template writes, whose names the build checked with no namespace
  # known, see children_checked_spelling?/3.
  #
  # WARNING: must match the client renderer's #openSpelling (renderer.mjs).
  defp open_spelling([%{checked_spelling?: true} = parent | ancestors]) do
    [%{parent | checked_spelling?: false} | ancestors]
  end

  defp open_spelling(ancestors), do: ancestors

  defp put_initial_page_flag_context(page_component_struct, initial_page?) do
    Component.put_context(
      page_component_struct,
      {Hologram, :initial_page?},
      initial_page?
    )
  end

  defp put_key_scope_level(nil, level), do: %{level: level, outer: ""}

  defp put_key_scope_level(key_scope, level), do: %{key_scope | level: level}

  defp put_page_digest_context(page_component_struct, page_digest) do
    Component.put_context(
      page_component_struct,
      {Hologram, :page_digest},
      page_digest
    )
  end

  defp put_page_module_context(page_component_struct, page_module) do
    Component.put_context(
      page_component_struct,
      {Hologram, :page_module},
      page_module
    )
  end

  defp put_page_mounted_flag_context(page_component_struct, page_mounted?) do
    Component.put_context(
      page_component_struct,
      {Hologram, :page_mounted?},
      page_mounted?
    )
  end

  # Checks the element's ref and claims it for the element in the render in progress. A render
  # outside render_dom/3 and render_page/4 tracks no refs, so it checks only the values.
  #
  # WARNING: must match the client renderer's #putRenderedRef (renderer.mjs).
  defp put_rendered_ref(attrs_dom, module) do
    case List.keyfind(attrs_dom, "$ref", 0) do
      {"$ref", [expression: expression]} ->
        expression
        |> expression_value()
        |> validate_ref()
        |> claim_rendered_ref(module)

      nil ->
        :ok
    end
  end

  # The row is handed over already carrying the sentinel, so the server-rendered HTML and the
  # client re-render agree on framework-delivered rows. It was carried as stored, before the
  # strip: the wire leaves server-only values out of what the client is told.
  #
  # WARNING: must match the client renderer's #putSessionUserContext (renderer.mjs).
  defp put_user_context(page_component_struct) do
    user =
      RoleGrant.user_entity()
      |> read_session_user(Auth.user_id())
      |> Entity.strip_server_only_deep()

    Component.put_context(page_component_struct, {Hologram, :user}, user)
  end

  # WARNING: must match the client renderer's #raiseInvalidExplicitKey (renderer.mjs).
  defp raise_invalid_explicit_key(value) do
    raise ArgumentError,
      message:
        Identifier.message(
          "$key takes an integer, a string, an identifier, like :search or {:message, 42}, or a map or struct with an :id that can be a key",
          value,
          explicit_key_hint(value)
        )
  end

  defp raise_invalid_spread_value(value) do
    raise ArgumentError,
      message: "spread value must be a map or a keyword list, got: #{inspect(value)}"
  end

  defp raise_phoenix_safe_tuple do
    raise ArgumentError,
      message:
        "Phoenix.HTML safe tuples aren't supported in Hologram templates, use trust_html/1 instead"
  end

  # The highest batch number the named replica has had confirmed, nil when no replica is named, when it
  # has had none confirmed, or when the number can't be read. That's no reason to fail the page: the
  # browser takes one naming none for a page that says nothing of its batches.
  defp read_applied(nil), do: nil

  defp read_applied(replica_id) do
    if Model.exists?() do
      case Record.highest_confirmed_seq(replica_id) do
        nil -> nil
        seq -> %{replica_id: replica_id, seq: seq}
      end
    end
  rescue
    _error -> nil
  catch
    :exit, _reason -> nil
  end

  # Read once the page's rows, their sets and their verdicts were, so nothing in them is past it.
  defp read_log_seq(sync_rows) when sync_rows == %{}, do: nil

  defp read_log_seq(_sync_rows), do: Codec.encode_wire(Oplog.last_seq(), :integer)

  # The digest cursors name the rules by, nil when the model has no entity types or the digest can't
  # be read, like with no secret key base. That's no reason to fail the page: the browser takes one
  # naming none for a page of unknown rules.
  defp read_policy_digest do
    if Model.exists?(), do: Policy.cursor_digest()
  rescue
    _error -> nil
  end

  # The session user's row, read through the policied path - the framework grants itself
  # no bypass, so the value is the row AS VISIBLE to that user: nil when the user entity's
  # read rules deny it (or none matches the own row), nil when anonymous, nil when no user
  # entity is designated. A session user id that is not a canonical entity id also yields
  # nil - the session's user_id keeps its wider latitude for apps not using the data layer.
  #
  # The row is carried with the page the way a derived field's rows are, so the client's database
  # holds it from the first render. On a build checking permissions on the client it is read with
  # the rows its type's rules read through relationships, so the client's checks on the context
  # user read what the server's did, and it is handed back with only what was asked included.
  #
  # WARNING: must match the client's DataLayer.sessionUser (data_layer.mjs).
  defp read_session_user(nil, _user_id), do: nil

  defp read_session_user(user_entity, user_id) do
    if Auth.canonical_id(user_id) do
      term =
        user_entity
        |> Query.filter(id: ^user_id)
        |> Query.one()
        |> Stage.normalize()

      read_term = Window.embed(term, QueryCache.permission_checking?())

      stored = QueryRunner.run_policied(read_term, DB.mapping(), user_id)

      Carry.collect(stored)

      if read_term == term, do: stored, else: included_as_asked(stored, term)
    end
  end

  # The ref with a loop item's id added as a part, written as template code, to show how the
  # elements of a loop get refs of their own.
  defp ref_example(ref) when is_tuple(ref) do
    ref
    |> inspect()
    |> String.replace_suffix("}", ", item.id}")
  end

  defp ref_example(ref), do: "{#{inspect(ref)}, item.id}"

  defp ref_writers(nil, _second_module), do: ""

  defp ref_writers(_first_module, nil), do: ""

  defp ref_writers(module, module), do: ~s/, both from "#{Reflection.module_name(module)}"/

  defp ref_writers(first_module, second_module) do
    ~s/, one from "#{Reflection.module_name(first_module)}" and one from "#{Reflection.module_name(second_module)}"/
  end

  # Naming the template the component was rendered from is what turns the error into something
  # actionable - a component used in thirty places says nothing on its own. A top-level render has
  # no parent, and then the message simply ends after the prop.
  defp rendered_from(nil), do: ""

  defp rendered_from(module), do: ~s/, rendered from "#{Reflection.module_name(module)}"/

  # The origin tells whether the element was written in a template or named by a dynamic tag.
  defp render_element(tag_name, attrs_dom, children_dom, %Env{} = env, server_struct, origin) do
    attributes = render_tree_attributes(attrs_dom, env.key_scope)

    spelling = spelling_source(origin, attrs_dom)

    children_ancestors = nesting_children_ancestors(tag_name, attributes, env, spelling)

    # Before the children, so an element is claimed ahead of the elements inside it, as the client
    # renderer claims it.
    put_rendered_ref(attrs_dom, env.parent_module)

    validate_data_transfer(attrs_dom, nil)

    json_script? = json_script?(tag_name, attributes)

    children_env = %Env{
      env
      | ancestors: children_ancestors,
        json_script?: json_script?,
        key_scope: nil,
        tag_name: tag_name
    }

    # The template compiler does this for a tag whose name is written in the template.
    kept_children_dom =
      if origin == :dynamic_tag do
        drop_leading_line_break(children_dom, tag_name, children_ancestors)
      else
        children_dom
      end

    {children, component_registry, mutated_server_struct} =
      render_tree(kept_children_dom, children_env, server_struct)

    # Checked on the rendered children rather than where the value is interpolated, since the value
    # can get here through a nested element, which doesn't carry this tag name, and the browser
    # reads all of it as text all the same.
    if tag_name in @trusted_html_refused_parents and contains_trusted_html?(children) do
      raise ArgumentError,
        message:
          "trusted HTML can't be interpolated inside a <#{tag_name}> element, whose content the browser reads as text"
    end

    if tag_name in @raw_text_elems do
      validate_text_only(children, tag_name)
    end

    final_children =
      cond do
        json_script? ->
          write_json_script_children(children)

        tag_name in @raw_text_elems ->
          written_children = write_code_children(children, tag_name)
          validate_code_nesting(written_children, tag_name, children_ancestors, env)
          written_children

        true ->
          children
      end

    {{:element, tag_name, attributes, final_children}, component_registry, mutated_server_struct}
  end

  defp render_initialized_page(
         page_module,
         params,
         page_component_struct,
         page_server_struct,
         applied,
         policy_digest,
         rebuild_seq,
         opts
       ) do
    initial_page? = opts[:initial_page?] || false

    page_digest = PageDigestRegistry.lookup(page_module)

    page_component_struct_with_emitted_context_before_rendering =
      page_component_struct
      |> put_initial_page_flag_context(initial_page?)
      |> put_page_digest_context(page_digest)
      |> put_page_module_context(page_module)
      |> put_page_mounted_flag_context(false)
      |> maybe_put_csp_nonce_context(opts, initial_page?)
      |> put_user_context()

    {initial_tree, initial_component_registry, final_server_struct} =
      with_rendered_refs(fn ->
        render_page_inside_layout(
          page_module,
          params,
          page_component_struct_with_emitted_context_before_rendering,
          page_server_struct
        )
      end)

    # The nonce belongs to the one document it was generated for, so it leaves the context before
    # the page struct goes to the client, where nothing reads it and a page snapshot would keep it.
    page_component_struct_with_emitted_context_after_rendering =
      page_component_struct_with_emitted_context_before_rendering
      |> delete_csp_nonce_context()
      |> put_initial_page_flag_context(false)
      |> put_page_mounted_flag_context(true)

    component_registry_with_page_struct =
      Map.put(
        initial_component_registry,
        "page",
        %{module: page_module, struct: page_component_struct_with_emitted_context_after_rendering}
      )

    # The rows this render read, and who read them, both read by the data layer rather than by
    # compiled code: the rows go through the same ingest a frame does, and the acting user is what
    # binds the actor predicates of the queries the client re-runs. Gathered first, because it
    # answers what the render ASKED rather than what it read: a permission check reads no rows, so
    # the rows behind its answer are looked up once the questions are all in - and they join what
    # the page carries like any other rows.
    Carry.take_grant_scopes()
    |> Auth.carried_grants()
    |> Carry.collect()

    component_registry_for_client = hollow_struct(component_registry_with_page_struct)

    # Taken before the log's last seq is read, since taking the rows reads the verdicts they carry.
    sync_rows = Carry.take(final_server_struct.user_id)

    # The values a mount reads, grouped because they travel together, and returned as terms for the
    # controller to serialize: into the first page's boot data block, or into a navigation's
    # payload. The values that depend on the render's Realtime state, the self-echoes and the
    # receipts, join them there, which keeps the renderer Realtime-agnostic. The acting user and the
    # rows travel as plain JSON, since the data layer reads them as JSON. The acting user is the one
    # the render leaves signed in, since that's whose session the page's writes go out under. The
    # point is the final limit the render read under: every save at or below it had ended, so the
    # rows lack only changes above it, which tells the browser whether its stored place is past
    # them. It goes as a string, since a JavaScript number can't hold every bigint - the limit a
    # test sandbox reads (see FinalSeq.all_final/0) is 2^63 - 1. The digest of the sync tokens is
    # the one the point was worked out under, the only one it says anything about, and is nil when
    # the point was worked out under none (see FinalSeq.sync_tokens_digest/0). The rebuild seq is
    # the one the node had when the render started, so the browser can tell a page rendered before
    # the last rebuild it did (see Hologram.Sync.Rebuild). The policy digest is the one a cursor names
    # the rules by, so the browser can tell a page whose verdicts and sets were judged by other rules
    # than its stored rows were. The log seq says how far the log went when the rows were read, as a
    # sync frame's does (see Hologram.Sync.Frame.encode_deltas_envelope/8), so every logged change in
    # them is at or below it. A page carrying no rows has nothing to say it of, and names none. It's
    # read apart from the digest of the sync tokens, so after a failover it can be of another log than
    # the digest says. The browser drops it then, with every other seq, once it's told the new digest.
    # The applied batches are named by the replica the request named and the highest number it has had
    # confirmed, so the browser can tell which of its queued batches the rows include. The inverses
    # say what each inverse set in the rows reverses, so a browser whose own inverse of that name
    # reverses something else doesn't take the set as its own (see Hologram.Sync.Inverses).
    mount_data = %{
      actor_user_id: final_server_struct.user_id,
      component_registry: component_registry_for_client,
      page_module: page_module,
      page_params: params,
      sync_answers: Carry.take_answers(),
      sync_applied: applied,
      sync_count_types: Carry.take_count_types(),
      sync_counts: Carry.take_counts(),
      sync_inverses: Frame.carried_inverses(sync_rows),
      sync_lazy_keys: Carry.take_lazy_keys(),
      sync_log_seq: read_log_seq(sync_rows),
      sync_point: Integer.to_string(FinalSeq.current()),
      sync_policy_digest: policy_digest,
      sync_rebuild_seq: rebuild_seq,
      sync_rows: sync_rows,
      sync_tokens_digest: FinalSeq.sync_tokens_digest()
    }

    %{
      chunk_digests: ChunkRegistry.lookup_term(component_registry_for_client),
      component_registry: component_registry_with_page_struct,
      mount_data: mount_data,
      server_struct: final_server_struct,
      tree: initial_tree
    }
  end

  defp render_page_inside_layout(
         page_module,
         params,
         %{
           derived: page_derived,
           emitted_context: page_emitted_context,
           state: page_state
         },
         server_struct
       ) do
    # WARNING: must match the client renderer's #renderPageInsideLayout.
    vars =
      params
      |> Map.merge(page_state)
      |> Map.merge(page_derived)

    page_dom = evaluate_template(page_module, vars)

    layout_module = page_module.__layout_module__()

    # The layout takes the page's state and derived fields as props, by name, with their
    # server-only values replaced by placeholders, like any prop a template passes.
    layout_props_dom =
      page_state
      |> Map.merge(page_derived)
      |> Entity.strip_server_only_deep()
      |> then(&build_layout_props_dom(page_module, &1))

    layout_node = {:component, layout_module, layout_props_dom, page_dom}

    # The context the page emitted keeps its real values on the page's struct, while the props the
    # components below take from it hold placeholders, like the props a template passes.
    render_tree(
      layout_node,
      %Env{
        context: Entity.strip_server_only_deep(page_emitted_context),
        parent_module: page_module
      },
      server_struct
    )
  end

  defp render_stateful_component(
         module,
         props,
         children_dom,
         %Env{} = env,
         server_struct,
         key_scope
       ) do
    server_struct = %{server_struct | cid: props.cid}
    {component_struct, mutated_server_struct} = init_component(module, props, server_struct)

    # WARNING: must match the client renderer's #renderStatefulComponent.
    vars =
      props
      |> Map.merge(component_struct.state)
      |> Map.merge(component_struct.derived)

    # The context the component emitted keeps its real values on its struct, while the props the
    # components below take from it hold placeholders, like the props a template passes.
    merged_context =
      Map.merge(env.context, Entity.strip_server_only_deep(component_struct.emitted_context))

    {tree, children_component_registry, final_server_struct} =
      render_template(
        module,
        vars,
        children_dom,
        %Env{env | context: merged_context},
        mutated_server_struct,
        key_scope
      )

    component_registry =
      Map.put(children_component_registry, vars.cid, %{module: module, struct: component_struct})

    {tree, component_registry, final_server_struct}
  end

  # The env is the one this usage sits in. Its parent module is the module whose template holds the
  # usage - it owns the slot content passed in, except the parts it passed on from its own slot, which
  # keep their writer (see expand_slots/3), while the template about to be rendered owns everything
  # written inside it.
  #
  # A component has no node of its own: the nodes its template renders are what sits in the
  # children list the component is placed in, so they take the key scope the component was given.
  # They also sit in the element the component is placed in, so they keep the tag name and the JSON
  # script flag of the env, which decide how an expression among them is escaped.
  #
  # WARNING: must match the client renderer's #renderTemplate, which passes them on too.
  defp render_template(
         module,
         vars,
         children_dom,
         %Env{} = env,
         server_struct,
         key_scope
       ) do
    template_env = %Env{
      env
      | ancestors: open_spelling(env.ancestors),
        key_scope: key_scope,
        parent_module: module,
        slots: [default: children_dom],
        slots_parent_module: env.parent_module
    }

    module
    |> evaluate_template(vars)
    |> render_tree(template_env, server_struct)
  end

  # `$focused` is what the client reads, and `autofocus` is its markup counterpart: the browser
  # applies it on a full page load, before the runtime starts, which is how a declared focus holds
  # on the first load. The last `$focused` on the element decides, and an `autofocus` yields to it.
  # The build rejects a literal `autofocus` next to `$focused`, so what is dropped here came through
  # a spread. That way the markup and the client never disagree about the element.
  #
  # WARNING: must match the client renderer's handling of `$focused` in #renderElement.
  defp apply_focused_attribute(attrs_dom) do
    if List.keymember?(attrs_dom, "$focused", 0) do
      last_index =
        attrs_dom
        |> Enum.with_index()
        |> Enum.reduce(nil, fn
          {{"$focused", _value_dom}, index}, _acc -> index
          _attr_dom_with_index, acc -> acc
        end)

      attrs_dom
      |> Enum.with_index()
      |> Enum.flat_map(fn
        {{"$focused", value_dom}, ^last_index} -> focused_attribute(value_dom)
        {{name, _value_dom}, _index} when name in ["$focused", "autofocus"] -> []
        {attr_dom, _index} -> [attr_dom]
      end)
    else
      attrs_dom
    end
  end

  # The build guarantees `$focused` carries no value (true, as for any boolean attribute) or a single
  # expression.
  defp focused_attribute([]), do: [{"autofocus", []}]

  defp focused_attribute(expression: {value}) when value in [nil, false], do: []

  defp focused_attribute(expression: {_value}), do: [{"autofocus", []}]

  # WARNING: must match the client renderer's #renderAttribute normalization: an empty value list
  # is a boolean attribute, a nil or false expression value removes the attribute, and everything
  # else collapses to one unescaped string.
  #
  # The key the compiler gives an element for its place in the template is the only key an element
  # outside a loop item has. Inside one, the item's key parts follow it, so the tree carries the
  # key the client diffs by, whole. That one is not collapsed like other values.
  #
  # WARNING: the $key clause must match the client renderer's #renderSlotKey, which composes the
  # key from the scope the same way.
  defp render_tree_attribute(attr_dom, key_scope)

  defp render_tree_attribute({"$key", [text: slot_key]}, key_scope) do
    {"$key", [text: slot_key <> key_scope_parts(key_scope)]}
  end

  # The template author's own $key, which the compiler puts behind the key of the element's place.
  # It takes the place of the item's own part, and the parts of enclosing items still follow it.
  defp render_tree_attribute({"$key", [text: slot_key, expression: expression]}, key_scope) do
    explicit_part =
      expression
      |> expression_value()
      |> explicit_key_part()

    {"$key", [text: slot_key <> explicit_part <> outer_key_parts(key_scope)]}
  end

  defp render_tree_attribute({name, []}, _key_scope), do: {name, []}

  defp render_tree_attribute({_name, [expression: {nil}]}, _key_scope), do: nil

  defp render_tree_attribute({_name, [expression: {false}]}, _key_scope), do: nil

  defp render_tree_attribute({name, value_dom}, _key_scope) do
    {name, [text: value_dom_to_text(value_dom)]}
  end

  # Event bindings stay behind: they are built from compile-time listener information the tree
  # cannot carry, and the interim page a navigation patches in is display-only until hydration
  # attaches real listeners. The `$key` attribute travels, since it is what carries element
  # identity into the client's diff. `$focused` travels as the `autofocus` attribute it renders as.
  defp render_tree_attributes(attrs_dom, key_scope)

  defp render_tree_attributes([], _key_scope), do: []

  defp render_tree_attributes(attrs_dom, key_scope) do
    attrs_dom
    |> expand_attribute_spreads()
    |> apply_focused_attribute()
    |> Enum.reject(fn attr_dom ->
      name = elem(attr_dom, 0)
      String.starts_with?(name, "$") and name != "$key"
    end)
    |> Enum.map(&render_tree_attribute(&1, key_scope))
    |> Enum.reject(&is_nil/1)
  end

  # Runs the given normalized query term a derived field of the given module is defined by, for the
  # given name. The arguments its function was called with are in the term, as the values it reads.
  defp run_query!(module, name, _args, term) do
    validate_synced_types!(module, name, term)

    # A path reads rows the query does not return, and the client answers the query over what it
    # holds - so the rows along the paths are read with it, the read policy deciding which, and
    # carried beside the rows it returns. A client checking permissions answers each rule over what
    # it holds too, so the rows the rules read through relationships are read and carried the same
    # way, and its first check reads the rows the server's did, as far as the session user may read
    # them. A count is answered by the number alone.
    read_term =
      if term.cardinality == :count do
        term
      else
        Window.embed(term, QueryCache.permission_checking?())
      end

    stored = QueryRunner.run_policied(read_term, DB.mapping(), Auth.user_id())

    # Gathered as the query resolves, so the client is handed the rows this render read - which is
    # what lets its own first render answer the same query from its own database rather than from
    # a value passed down beside it. Gathered as stored: the server works a carried row's verdicts
    # out over the row as it is stored, and the wire leaves its server-only values out of what the
    # client is told.
    Carry.collect(stored)

    result = Entity.strip_server_only_deep(stored)

    # A count has no rows behind it, so carried rows cannot re-derive one - the number itself is
    # handed over, and the client holds it until its own database is complete enough to count.
    if is_integer(result) do
      Carry.collect_count(module, name, term, result)
    end

    # A lazy type's rows reach the client only through the queries reading them, so the client is
    # told which ones this render answered in full, and with which rows, to answer them from those
    # rows until its own subscription is ready.
    Carry.collect_lazy_key(term, result)

    # The client's store can bring back rows an eager query no longer matches, so the client is told
    # which rows this render answered it with.
    Carry.collect_answer(term, result)

    if read_term == term, do: result, else: included_as_asked(result, term)
  end

  # Whether the given text is the start of a guarded sequence of the given element, but not the whole of
  # it. The HTML parser matches them without regard to ASCII case.
  #
  # WARNING: must match the client renderer's #isSequenceStart (renderer.mjs).
  defp sequence_start?(text, tag_name) do
    lowercase_text = String.downcase(text, :ascii)

    Enum.any?(
      @guarded_sequences[tag_name],
      &(&1 != lowercase_text and String.starts_with?(&1, lowercase_text))
    )
  end

  # The start of a guarded sequence a script or a style ends in after the given text, or "" when it
  # ends in none, going by the one it ended in before. Every sequence has its only "<" at the start,
  # so it can only start at the last one.
  #
  # WARNING: must match the client renderer's #sequenceStartAfter (renderer.mjs).
  defp sequence_start_after(text, sequence_start_before, tag_name) do
    candidate =
      case String.split(text, "<") do
        [^text] when sequence_start_before == "" -> ""
        [^text] -> sequence_start_before <> text
        parts -> "<" <> List.last(parts)
      end

    if sequence_start?(candidate, tag_name), do: candidate, else: ""
  end

  # The namespace an element's names are spelled for. An element whose start tag ends SVG or MathML
  # content, like a <font> with a color, is spelled as in HTML, the only place the nesting check
  # lets it render, as the build spells it.
  #
  # WARNING: must match the client renderer's #spellingNamespace (renderer.mjs).
  defp spelling_namespace(tag_name, attributes, namespace) do
    if Nesting.foreign_breakout?(tag_name, attributes), do: :html, else: namespace
  end

  # Where the names of an element come from, as far as the build's spelling check goes: a dynamic
  # tag, whose names the build never sees, a template with a spread, whose attribute names the build
  # never sees, or a template alone.
  defp spelling_source(:dynamic_tag, _attrs_dom), do: :dynamic_tag

  defp spelling_source(:template, attrs_dom) do
    if Enum.any?(attrs_dom, &match?({:spread, _value}, &1)), do: :spread, else: :template
  end

  defp spelling_unchecked?(_name, :all, _namespace_dependent?), do: true

  defp spelling_unchecked?(_name, :none, _namespace_dependent?), do: false

  defp spelling_unchecked?(name, :namespace_dependent, namespace_dependent?) do
    namespace_dependent?.(name)
  end

  defp spread_entries(value)

  # Structs are maps, but their __struct__ key is not a name.
  defp spread_entries(%_struct{} = value), do: raise_invalid_spread_value(value)

  defp spread_entries(value) when is_map(value), do: Enum.to_list(value)

  defp spread_entries(value) when is_list(value) do
    if Keyword.keyword?(value), do: value, else: raise_invalid_spread_value(value)
  end

  defp spread_entries(value), do: raise_invalid_spread_value(value)

  defp state_defaults(module) do
    Enum.reduce(module.__state__(), %{}, fn {name, _type, opts}, acc ->
      case Keyword.fetch(opts, :default) do
        {:ok, default} -> Map.put(acc, name, default)
        :error -> acc
      end
    end)
  end

  # The text of a value a template prints. Elixir implements String.Chars for binaries, numbers and
  # atoms itself. The implementation for any other value can be app code the render runs, so what it
  # reads holds its server-only values as placeholders, as in the template.
  defp stringify(value) when is_binary(value) or is_number(value) or is_atom(value) do
    to_string(value)
  end

  defp stringify(value) do
    Context.in_render(fn -> to_string(value) end)
  end

  defp stringify_for_interpolation(value, "script"), do: stringify_for_script_interpolation(value)

  defp stringify_for_interpolation(value, "style"), do: stringify_for_style_interpolation(value)

  # A prop the component was not given holds its default. Its server-only values are replaced by
  # placeholders, like those of a prop a template passes, so neither the template, the derived
  # functions nor init/3 read them.
  defp strip_default_prop_values(props, given_props) do
    props
    |> Map.drop(Map.keys(given_props))
    |> Entity.strip_server_only_deep()
    |> Map.merge(given_props)
  end

  defp struct_key_part(%{__struct__: module}) when is_atom(module) do
    "#m" <> escape_key_text(Atom.to_string(module))
  end

  defp struct_key_part(_map), do: ""

  # How much of an element's tag name the render checks, see validate_name_spellings/6.
  defp tag_spelling_check(:dynamic_tag, _open?), do: :all

  defp tag_spelling_check(_spelling, true), do: :namespace_dependent

  defp tag_spelling_check(_spelling, false), do: :none

  # A key named like a prop (a param on a page) can't be declared, since the state would shadow it,
  # so the hint points at the props instead: the usual cause is init copying its props into state. A
  # page's state is merged over its layout's cid, so a page can't keep a cid entry at all.
  defp undeclared_state_hint(key, module) do
    name = Atom.to_string(key)
    page? = Reflection.page?(module)

    {holder, holder_definitions} =
      if page? do
        {"param", module.__params__()}
      else
        {"prop", [{:cid, :string, []} | module.__props__()]}
      end

    cond do
      page? and key == :cid ->
        ~s/"cid" is the layout's cid prop, put the value under another name/

      List.keymember?(holder_definitions, key, 0) ->
        ~s/"#{name}" is a #{holder}, read it from component.props instead/

      true ->
        "declare it with state/2 or state/3"
    end
  end

  defp undeclared_state_message(key, module, handler) when is_atom(key) do
    ~s/state "#{Atom.to_string(key)}" isn't declared in "#{Reflection.module_name(module)}", / <>
      "but #{handler} put it - #{undeclared_state_hint(key, module)}"
  end

  defp undeclared_state_message(key, module, handler) do
    "state key #{inspect(key)} isn't an atom, but #{handler} put it in " <>
      ~s/"#{Reflection.module_name(module)}" - state is declared with atom names/
  end

  # WARNING: must match the client renderer's #undefinedVarMessage.
  # Only atom keys are listed, since only those can be read with `@`.
  defp undefined_var_message(key, module, vars) do
    names =
      vars
      |> Map.keys()
      |> Enum.filter(&is_atom/1)
      |> Enum.sort()

    available_vars =
      case names do
        [] -> "no vars are available"
        names -> "available vars: " <> Enum.map_join(names, ", ", &("@" <> Atom.to_string(&1)))
      end

    ~s/undefined var @#{key} in the template of "#{Reflection.module_name(module)}", #{available_vars}/
  end

  defp validate_attribute_name_spelling("$" <> _rest, _check, _tag_name, _namespace, _module),
    do: :ok

  defp validate_attribute_name_spelling(name, check, tag_name, namespace, module) do
    if spelling_unchecked?(name, check, &Helpers.namespace_dependent_attribute_name?/1) do
      spelling = Helpers.attribute_name_spelling(name, namespace)

      if spelling != name do
        raise Hologram.MisuseError,
          message:
            "the #{name} attribute on the <#{tag_name}> rendered by #{nesting_writer(module)} " <>
              "has to be written #{spelling} in #{namespace_label(namespace)}"
      end
    end
  end

  # The build judges a literal $data_transfer. This judges the value it renders with, literal or not.
  #
  # WARNING: must match the client renderer's #renderDataTransfer (renderer.mjs).
  defp validate_data_transfer(attrs_dom, tag) do
    with {"$data_transfer", [expression: expression]} <-
           List.keyfind(attrs_dom, "$data_transfer", 0),
         {:error, message} <-
           expression
           |> expression_value()
           |> DataTransfer.check(List.keymember?(attrs_dom, "$drop", 0), tag) do
      raise Hologram.MisuseError, message: message
    end

    :ok
  end

  # put_state/2,3 can't tell which module it runs in, so the state is checked where the struct comes
  # back from the module's own code. Of several undeclared keys the smallest in term order is named,
  # so the message doesn't depend on map order.
  #
  # WARNING: must match the client renderer's validateDeclaredState.
  defp validate_declared_state(state, module, handler) do
    declared_names = Enum.map(module.__state__(), fn {name, _type, _opts} -> name end)

    undeclared_keys =
      state
      |> Map.keys()
      |> Enum.reject(&(&1 in declared_names))

    case undeclared_keys do
      [] ->
        :ok

      _non_empty ->
        message =
          undeclared_keys
          |> Enum.min()
          |> undeclared_state_message(module, handler)

        raise Hologram.StateError, message: message
    end
  end

  # Refuses an element the browser's HTML parser would put somewhere other than where the render puts
  # it, given the elements it sits in. These can be written in other templates than the element, so
  # the build, which sees one template at a time, can't catch it.
  #
  # WARNING: must match the client renderer's #validateElementNesting (renderer.mjs).
  defp validate_element_nesting(tag_name, attributes, %Env{ancestors: ancestors} = env) do
    nesting_attributes =
      Enum.map(attributes, fn
        {name, []} -> {name, ""}
        {name, [text: value]} -> {name, value}
      end)

    case Nesting.check_element(tag_name, nesting_attributes, ancestors) do
      :ok ->
        :ok

      {:error, index, explanation} ->
        raise Hologram.MisuseError,
          message:
            nesting_message("<#{tag_name}>", env.parent_module, ancestors, index, explanation)
    end
  end

  # Refuses a name the build left unchecked that the browser's HTML parser would spell differently
  # in the element's namespace, see Hologram.Template.DOM: a dynamic tag's name and attribute names,
  # the attribute names a spread gives, and the names of an element whose namespace the build didn't
  # know. The build refused those last ones when spelled wrong in every namespace, so only a name
  # with another spelling in some namespace can be wrong here, which takes one lookup.
  #
  # WARNING: must match the client renderer's #validateNameSpellings (renderer.mjs).
  defp validate_name_spellings(tag_name, attributes, namespace, spelling, checked_spelling?, env) do
    open? = not checked_spelling? and not Nesting.foreign_breakout?(tag_name, [])

    tag_check = tag_spelling_check(spelling, open?)

    attribute_check = attribute_spelling_check(spelling, open?)

    if tag_check != :none or attribute_check != :none do
      spelling_namespace = spelling_namespace(tag_name, attributes, namespace)

      if spelling_unchecked?(tag_name, tag_check, &Helpers.namespace_dependent_tag_name?/1) do
        validate_tag_name_spelling(tag_name, spelling_namespace, env.parent_module)
      end

      Enum.each(attributes, fn {name, _value} ->
        validate_attribute_name_spelling(
          name,
          attribute_check,
          tag_name,
          spelling_namespace,
          env.parent_module
        )
      end)
    end

    :ok
  end

  # The browser could only open the page after showing the one being rendered, so the visitor would
  # see the wrong page flash, and Back would land on it. A redirect set along with it doesn't make
  # the put_page right, so it raises then too.
  defp validate_no_next_page(nil, _module), do: :ok

  defp validate_no_next_page(_next_page, module) do
    raise Hologram.MisuseError,
      message:
        "#{Reflection.module_name(module)} called put_page in init/3, but the browser could open that page only after showing the one being rendered. To open another page instead, use put_redirect in the page's init/3 or in middleware. To show this page first, put an action that calls put_page."
  end

  # Only a page's init/3 ends the request. A component is initialized after it, in template order,
  # and one started on the client has no request to end. Ignoring the status would show a page it
  # was meant to withhold, so it raises.
  defp validate_no_status(nil, _module), do: :ok

  defp validate_no_status(status, module) do
    raise Hologram.MisuseError,
      message:
        "#{Reflection.module_name(module)} set the response status to #{status} in init/3, but a component or layout is rendered as part of a page, so it can't end the request. Set the status in the page's init/3 or in its middleware."
  end

  # Runs last in the props pipeline, so the map it sees is exactly what the component's template
  # will see - defaults filled and context injected. The compiler already rejects a required prop
  # missing from a usage it can decide; what reaches here is what it can't: spreads, dynamic tags
  # and props sourced from context. Mirrored by #validateProps in renderer.mjs.
  defp validate_props(props, module, parent_module) do
    Enum.each(module.__props__(), fn {name, _type, opts} ->
      validate_prop(props, name, opts, module, parent_module)
    end)

    props
  end

  # The compiler judges a value written in a template and a default written in a declaration, so what
  # is left here is what only exists once the page runs: a value from context, or one arriving
  # through a spread.
  defp validate_prop(props, name, opts, module, parent_module) do
    cond do
      opts[:required] && !Map.has_key?(props, name) ->
        raise Hologram.PropError,
          message:
            ~s/component "#{Reflection.module_name(module)}" is missing required prop "#{name}"/ <>
              rendered_from(parent_module)

      opts[:values] && Map.has_key?(props, name) && props[name] not in opts[:values] ->
        raise Hologram.PropError,
          message:
            ~s/prop "#{name}" of component "#{Reflection.module_name(module)}" must be one of / <>
              "#{inspect(opts[:values])}, got: #{inspect(props[name])}" <>
              rendered_from(parent_module)

      true ->
        :ok
    end
  end

  # WARNING: must match the client renderer's #validateRef (renderer.mjs).
  defp validate_ref(ref) when ref in @built_in_refs do
    raise Hologram.MisuseError,
      message:
        "#{inspect(ref)} is a built-in ref, so a template can't name an element with it - JS.element(#{inspect(ref)}) returns the #{ref}"
  end

  defp validate_ref(ref) do
    case Identifier.check(ref) do
      :ok ->
        ref

      {:error, hint} ->
        hint = if is_reference(ref), do: @elixir_reference_hint, else: hint
        raise Hologram.MisuseError, message: Identifier.message(@ref_expectation, ref, hint)
    end
  end

  # A dynamic tag can name a tag the build keeps $ref off, so the build's rule is applied here. The
  # client patches the <html> element's attributes through a node of its own rather than the
  # rendered one, so a ref there would name nothing. A slot, window or document tag holding children
  # renders as an element, which a ref can name.
  #
  # WARNING: must match the client renderer's #validateRefTag (renderer.mjs).
  defp validate_ref_tag(tag_name, false) when tag_name in ["window", "document"] do
    raise Hologram.MisuseError,
      message:
        "$ref can't go on a <#{tag_name}> tag, which renders no element - JS.element(:#{tag_name}) returns the #{tag_name}"
  end

  defp validate_ref_tag("slot", false) do
    raise Hologram.MisuseError,
      message:
        "$ref can't go on a <slot> tag, which renders no element of its own - put it on an element in the slot content"
  end

  defp validate_ref_tag("html", _renders_element?) do
    raise Hologram.MisuseError,
      message:
        "$ref can't go on the <html> tag - JS.element(:document) returns the document, whose documentElement is the <html> element"
  end

  defp validate_ref_tag(_tag_name, _renders_element?), do: :ok

  # Event bindings require compile-time modifier parsing and listener collection, so they can be
  # written only as literal attributes. Silently not binding an intended event would be worse than
  # erroring here.
  defp validate_spread_key("$" <> _rest = key) do
    raise ArgumentError,
      message: "event bindings can't be set through a spread, got the #{inspect(key)} key"
  end

  defp validate_spread_key(key), do: key

  defp validate_tag_name_spelling(tag_name, namespace, module) do
    spelling = Helpers.tag_name_spelling(tag_name, namespace)

    if spelling != tag_name do
      raise Hologram.MisuseError,
        message:
          "<#{tag_name}> rendered by #{nesting_writer(module)} has to be written <#{spelling}> " <>
            "in #{namespace_label(namespace)}"
    end
  end

  # Refuses the code of a script or a style that ends a <noscript> around it. The code is checked as
  # written, after the values in it are escaped, since a value can complete a "</noscript" the
  # literal text starts. Only in HTML: in SVG or MathML the "<" is printed as an entity.
  #
  # WARNING: must match the client renderer's #validateCodeNesting (renderer.mjs).
  defp validate_code_nesting(nodes, tag_name, [%{namespace: :html} | _ancestors], env) do
    code = Enum.map_join(nodes, fn {:text, text} -> text end)

    case Nesting.check_code(code, env.ancestors) do
      :ok ->
        :ok

      {:error, index, explanation} ->
        raise Hologram.MisuseError,
          message:
            nesting_message(
              ~s("</noscript" in a <#{tag_name}>),
              env.parent_module,
              env.ancestors,
              index,
              explanation
            )
    end
  end

  defp validate_code_nesting(_nodes, _tag_name, _children_ancestors, _env), do: :ok

  # Refuses an HTML comment the browser's HTML parser would read as text.
  #
  # WARNING: must match the client renderer's #validateCommentNesting (renderer.mjs).
  defp validate_comment_nesting(%Env{ancestors: nil}), do: :ok

  defp validate_comment_nesting(%Env{ancestors: ancestors} = env) do
    case Nesting.check_comment(ancestors) do
      :ok ->
        :ok

      {:error, index, explanation} ->
        raise Hologram.MisuseError,
          message:
            nesting_message("an HTML comment", env.parent_module, ancestors, index, explanation)
    end
  end

  # Refuses text the browser's HTML parser would put somewhere other than where the render puts it.
  #
  # WARNING: must match the client renderer's #validateTextNesting (renderer.mjs).
  defp validate_text_nesting(_text, %Env{ancestors: nil}), do: :ok

  defp validate_text_nesting(text, %Env{ancestors: ancestors} = env) do
    case Nesting.check_text(text, ancestors) do
      :ok ->
        :ok

      {:error, index, explanation} ->
        raise Hologram.MisuseError,
          message: nesting_message("text", env.parent_module, ancestors, index, explanation)
    end
  end

  # Refuses trusted HTML whose nodes the browser's HTML parser would put somewhere other than where
  # they are when it parses the page, because of the elements the trusted HTML sits in. Every node of
  # the tree that reaches the page is checked against the elements above it, its parents in the
  # tree in front of the outer ones, and only an error about an outer element counts: what's wrong
  # inside the string itself the parser has already settled, the same way on the server and in the
  # client, and the hydration check stays the backstop for anything else. Trusted HTML inside an
  # element that refuses it altogether is left to the element clause, and with no known parent
  # nothing can be moved, since the nodes the check refuses with no ancestors are dropped from
  # trusted HTML.
  #
  # WARNING: must match the client renderer's #validateTrustedHtmlNesting (renderer.mjs).
  defp validate_trusted_html_nesting(_html, %Env{ancestors: ancestors})
       when ancestors in [nil, []],
       do: :ok

  defp validate_trusted_html_nesting(_html, %Env{tag_name: tag_name})
       when tag_name in @trusted_html_refused_parents,
       do: :ok

  defp validate_trusted_html_nesting(html, %Env{ancestors: [parent | _rest] = ancestors} = env) do
    html
    |> HTMLNormalizer.page_nodes(parent.tag, parent.context)
    |> validate_trusted_html_nodes(ancestors, 0, env.parent_module)
  end

  # The ancestors are the trusted HTML's own elements the nodes sit in, as many as inner_count, in
  # front of the outer ones.
  defp validate_trusted_html_nodes(nodes, ancestors, inner_count, module) do
    Enum.each(nodes, &validate_trusted_html_node(&1, ancestors, inner_count, module))
  end

  defp validate_trusted_html_node({:comment, _text}, _ancestors, _inner_count, _module), do: :ok

  defp validate_trusted_html_node({tag_name, attrs, children}, ancestors, inner_count, module) do
    tag_name
    |> Nesting.check_element(attrs, ancestors)
    |> raise_trusted_html_nesting_error("<#{tag_name}>", inner_count, ancestors, module)

    # The outer ancestors are never empty, see validate_trusted_html_nesting/2.
    [parent | _ancestors] = ancestors
    namespace = HTMLNormalizer.element_namespace(tag_name, parent.context)

    entry = %{
      tag: tag_name,
      namespace: namespace,
      context: HTMLNormalizer.children_context(tag_name, attrs, namespace),
      module: module
    }

    validate_trusted_html_nodes(
      children,
      [Nesting.put_scopes(entry, ancestors) | ancestors],
      inner_count + 1,
      module
    )
  end

  defp validate_trusted_html_node(text, ancestors, inner_count, module) do
    text
    |> Nesting.check_text(ancestors)
    |> raise_trusted_html_nesting_error("text", inner_count, ancestors, module)
  end

  # An error about an element of the trusted HTML itself doesn't count, see
  # validate_trusted_html_nesting/2. A nil index, which names no element, is only given for a
  # <plaintext>, which trusted HTML drops.
  defp raise_trusted_html_nesting_error(:ok, _description, _inner_count, _ancestors, _module),
    do: :ok

  defp raise_trusted_html_nesting_error(
         {:error, index, explanation},
         description,
         inner_count,
         ancestors,
         module
       ) do
    if is_integer(index) and index >= inner_count do
      raise Hologram.MisuseError,
        message:
          nesting_message("#{description} in trusted HTML", module, ancestors, index, explanation)
    end

    :ok
  end

  # The browser reads all that a script or a style element holds as text, so any other node in it would
  # reach the page as code. Only a tag the parser doesn't know for a script or a style can hold one, such
  # as a dynamic tag. The rendered children are what is checked, so a component that renders only text is
  # fine.
  #
  # WARNING: must match the client renderer's #validateTextOnly (renderer.mjs).
  defp validate_text_only(nodes, tag_name) do
    found =
      Enum.find_value(nodes, fn
        {:doctype, _content} -> "a doctype"
        {:element, child_tag_name, _attributes, _children} -> "a <#{child_tag_name}> element"
        {:public_comment, _children} -> "an HTML comment"
        _text_or_value -> nil
      end)

    if found do
      raise Hologram.MisuseError,
        message: "a <#{tag_name}> element can only hold text, but it has #{found} inside"
    end
  end

  # Each render claims its refs afresh, and a render started inside another leaves the outer one's
  # refs as they were.
  defp with_rendered_refs(fun) do
    outer_refs = Process.put(@rendered_refs_key, %{})

    try do
      fun.()
    after
      if outer_refs do
        Process.put(@rendered_refs_key, outer_refs)
      else
        Process.delete(@rendered_refs_key)
      end
    end
  end

  # Turns the children of a script or a style element into their final text. A marker becomes the text
  # of a string literal of the language the element holds.
  #
  # An escaped value holds no "<", but it can go on with one of the literal text, as "/script>" does in
  # "<{@value}", and end the element. So the walk keeps the start of a guarded sequence the text so far
  # ends in, and a value that completes it, or that could be completed by what follows, has its first
  # character escaped. An empty value leaves the start for what comes next, so literal text that completes
  # it there, as "script>" does in "</{@value}script>", has its first character escaped too.
  #
  # Between a "<!--" and a "-->" the HTML parser pairs the script tags in a script's text, so whether the
  # literal text's own "</script>" ends the element would depend on a value there, as in
  # "<!--<script{@value}></script>-->". So in a script that holds such a value, the tags of the literal
  # text are escaped as well.
  #
  # WARNING: must match the client renderer's #writeCodeChildren (renderer.mjs).
  defp write_code_children(nodes, tag_name) do
    guarded_nodes =
      if tag_name == "script" and holds_value_in_comment?(nodes) do
        escape_literal_script_tags(nodes)
      else
        nodes
      end

    {written_nodes, _sequence_start} =
      Enum.map_reduce(guarded_nodes, "", fn
        {:interpolated_value, value}, sequence_start ->
          text =
            value
            |> stringify_for_interpolation(tag_name)
            |> escape_value_continuation(sequence_start, tag_name)

          {{:text, text}, sequence_start_after(text, sequence_start, tag_name)}

        {:text, literal_text}, sequence_start ->
          text = escape_literal_continuation(literal_text, sequence_start, tag_name)

          {{:text, text}, sequence_start_after(text, sequence_start, tag_name)}
      end)

    merge_neighbouring_text_nodes(written_nodes)
  end

  # Turns a JSON script's children into its final text. A marker becomes the text of a JSON string inside
  # one, and JSON text anywhere else. Only literal text opens or closes a string, so no value changes how
  # the next one is written.
  #
  # A "<" in the literal text is written as an escape, since a value could otherwise go on with it and
  # form "</script". Valid JSON has one only inside a string, where the escape reads back as it.
  #
  # A backslash the literal text leaves unpaired before a value would pair with the value's first
  # escape, and the value could end the string. A second backslash makes it a literal one.
  #
  # WARNING: must match the client renderer's #writeJsonScriptChildren (renderer.mjs).
  defp write_json_script_children(nodes) do
    {written_nodes, _position} =
      Enum.map_reduce(nodes, :outside, fn
        {:interpolated_value, text}, :outside ->
          {{:text, escape_json_text(text)}, :outside}

        {:interpolated_value, text}, :string ->
          {{:text, escape_json_string_text(text)}, :string}

        {:interpolated_value, text}, :string_escape ->
          {{:text, "\\" <> escape_json_string_text(text)}, :string}

        {:text, text}, position ->
          {{:text, escape_json_script_literal_text(text)}, json_position_after(text, position)}
      end)

    merge_neighbouring_text_nodes(written_nodes)
  end
end
