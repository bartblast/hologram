defmodule Hologram.Template.RendererTest do
  use Hologram.Test.BasicCase, async: false

  import Hologram.Template.Renderer
  import Hologram.Test.Stubs
  import Mox

  alias Hologram.Assets.PathRegistry, as: AssetPathRegistry
  alias Hologram.Commons.ETS
  alias Hologram.Component
  alias Hologram.Policy
  alias Hologram.Runtime.Cookie
  alias Hologram.Runtime.Deserializer
  alias Hologram.Runtime.Serializer
  alias Hologram.Server
  alias Hologram.Server.Broadcast
  alias Hologram.Server.Metadata
  alias Hologram.Sync.FinalSeq
  alias Hologram.Sync.Rebuild
  alias Hologram.Template.Renderer
  alias Hologram.Template.TrustedHTML
  alias Hologram.Test.Fixtures.Entity.Module15, as: ServerOnlyEntity
  alias Hologram.Test.Fixtures.LayoutFixture
  alias Hologram.Test.Fixtures.Template.Renderer.Module1
  alias Hologram.Test.Fixtures.Template.Renderer.Module10
  alias Hologram.Test.Fixtures.Template.Renderer.Module100
  alias Hologram.Test.Fixtures.Template.Renderer.Module101
  alias Hologram.Test.Fixtures.Template.Renderer.Module102
  alias Hologram.Test.Fixtures.Template.Renderer.Module103
  alias Hologram.Test.Fixtures.Template.Renderer.Module104
  alias Hologram.Test.Fixtures.Template.Renderer.Module105
  alias Hologram.Test.Fixtures.Template.Renderer.Module106
  alias Hologram.Test.Fixtures.Template.Renderer.Module107
  alias Hologram.Test.Fixtures.Template.Renderer.Module108
  alias Hologram.Test.Fixtures.Template.Renderer.Module109
  alias Hologram.Test.Fixtures.Template.Renderer.Module11
  alias Hologram.Test.Fixtures.Template.Renderer.Module110
  alias Hologram.Test.Fixtures.Template.Renderer.Module111
  alias Hologram.Test.Fixtures.Template.Renderer.Module113
  alias Hologram.Test.Fixtures.Template.Renderer.Module114
  alias Hologram.Test.Fixtures.Template.Renderer.Module115
  alias Hologram.Test.Fixtures.Template.Renderer.Module116
  alias Hologram.Test.Fixtures.Template.Renderer.Module117
  alias Hologram.Test.Fixtures.Template.Renderer.Module118
  alias Hologram.Test.Fixtures.Template.Renderer.Module119
  alias Hologram.Test.Fixtures.Template.Renderer.Module12
  alias Hologram.Test.Fixtures.Template.Renderer.Module120
  alias Hologram.Test.Fixtures.Template.Renderer.Module121
  alias Hologram.Test.Fixtures.Template.Renderer.Module122
  alias Hologram.Test.Fixtures.Template.Renderer.Module123
  alias Hologram.Test.Fixtures.Template.Renderer.Module125
  alias Hologram.Test.Fixtures.Template.Renderer.Module127
  alias Hologram.Test.Fixtures.Template.Renderer.Module128
  alias Hologram.Test.Fixtures.Template.Renderer.Module130
  alias Hologram.Test.Fixtures.Template.Renderer.Module131
  alias Hologram.Test.Fixtures.Template.Renderer.Module132
  alias Hologram.Test.Fixtures.Template.Renderer.Module133
  alias Hologram.Test.Fixtures.Template.Renderer.Module134
  alias Hologram.Test.Fixtures.Template.Renderer.Module139
  alias Hologram.Test.Fixtures.Template.Renderer.Module14
  alias Hologram.Test.Fixtures.Template.Renderer.Module140
  alias Hologram.Test.Fixtures.Template.Renderer.Module141
  alias Hologram.Test.Fixtures.Template.Renderer.Module143
  alias Hologram.Test.Fixtures.Template.Renderer.Module16
  alias Hologram.Test.Fixtures.Template.Renderer.Module17
  alias Hologram.Test.Fixtures.Template.Renderer.Module176
  alias Hologram.Test.Fixtures.Template.Renderer.Module18
  alias Hologram.Test.Fixtures.Template.Renderer.Module184
  alias Hologram.Test.Fixtures.Template.Renderer.Module186
  alias Hologram.Test.Fixtures.Template.Renderer.Module187
  alias Hologram.Test.Fixtures.Template.Renderer.Module188
  alias Hologram.Test.Fixtures.Template.Renderer.Module19
  alias Hologram.Test.Fixtures.Template.Renderer.Module190
  alias Hologram.Test.Fixtures.Template.Renderer.Module198
  alias Hologram.Test.Fixtures.Template.Renderer.Module199
  alias Hologram.Test.Fixtures.Template.Renderer.Module2
  alias Hologram.Test.Fixtures.Template.Renderer.Module200
  alias Hologram.Test.Fixtures.Template.Renderer.Module201
  alias Hologram.Test.Fixtures.Template.Renderer.Module204
  alias Hologram.Test.Fixtures.Template.Renderer.Module208
  alias Hologram.Test.Fixtures.Template.Renderer.Module209
  alias Hologram.Test.Fixtures.Template.Renderer.Module21
  alias Hologram.Test.Fixtures.Template.Renderer.Module210
  alias Hologram.Test.Fixtures.Template.Renderer.Module211
  alias Hologram.Test.Fixtures.Template.Renderer.Module212
  alias Hologram.Test.Fixtures.Template.Renderer.Module214
  alias Hologram.Test.Fixtures.Template.Renderer.Module217
  alias Hologram.Test.Fixtures.Template.Renderer.Module221
  alias Hologram.Test.Fixtures.Template.Renderer.Module222
  alias Hologram.Test.Fixtures.Template.Renderer.Module223
  alias Hologram.Test.Fixtures.Template.Renderer.Module224
  alias Hologram.Test.Fixtures.Template.Renderer.Module225
  alias Hologram.Test.Fixtures.Template.Renderer.Module24
  alias Hologram.Test.Fixtures.Template.Renderer.Module25
  alias Hologram.Test.Fixtures.Template.Renderer.Module27
  alias Hologram.Test.Fixtures.Template.Renderer.Module28
  alias Hologram.Test.Fixtures.Template.Renderer.Module29
  alias Hologram.Test.Fixtures.Template.Renderer.Module3
  alias Hologram.Test.Fixtures.Template.Renderer.Module30
  alias Hologram.Test.Fixtures.Template.Renderer.Module31
  alias Hologram.Test.Fixtures.Template.Renderer.Module34
  alias Hologram.Test.Fixtures.Template.Renderer.Module35
  alias Hologram.Test.Fixtures.Template.Renderer.Module36
  alias Hologram.Test.Fixtures.Template.Renderer.Module37
  alias Hologram.Test.Fixtures.Template.Renderer.Module38
  alias Hologram.Test.Fixtures.Template.Renderer.Module39
  alias Hologram.Test.Fixtures.Template.Renderer.Module4
  alias Hologram.Test.Fixtures.Template.Renderer.Module40
  alias Hologram.Test.Fixtures.Template.Renderer.Module41
  alias Hologram.Test.Fixtures.Template.Renderer.Module42
  alias Hologram.Test.Fixtures.Template.Renderer.Module43
  alias Hologram.Test.Fixtures.Template.Renderer.Module44
  alias Hologram.Test.Fixtures.Template.Renderer.Module45
  alias Hologram.Test.Fixtures.Template.Renderer.Module46
  alias Hologram.Test.Fixtures.Template.Renderer.Module47
  alias Hologram.Test.Fixtures.Template.Renderer.Module48
  alias Hologram.Test.Fixtures.Template.Renderer.Module5
  alias Hologram.Test.Fixtures.Template.Renderer.Module51
  alias Hologram.Test.Fixtures.Template.Renderer.Module52
  alias Hologram.Test.Fixtures.Template.Renderer.Module6
  alias Hologram.Test.Fixtures.Template.Renderer.Module62
  alias Hologram.Test.Fixtures.Template.Renderer.Module64
  alias Hologram.Test.Fixtures.Template.Renderer.Module65
  alias Hologram.Test.Fixtures.Template.Renderer.Module66
  alias Hologram.Test.Fixtures.Template.Renderer.Module67
  alias Hologram.Test.Fixtures.Template.Renderer.Module68
  alias Hologram.Test.Fixtures.Template.Renderer.Module69
  alias Hologram.Test.Fixtures.Template.Renderer.Module7
  alias Hologram.Test.Fixtures.Template.Renderer.Module70
  alias Hologram.Test.Fixtures.Template.Renderer.Module76
  alias Hologram.Test.Fixtures.Template.Renderer.Module77
  alias Hologram.Test.Fixtures.Template.Renderer.Module79
  alias Hologram.Test.Fixtures.Template.Renderer.Module8
  alias Hologram.Test.Fixtures.Template.Renderer.Module80
  alias Hologram.Test.Fixtures.Template.Renderer.Module84
  alias Hologram.Test.Fixtures.Template.Renderer.Module86
  alias Hologram.Test.Fixtures.Template.Renderer.Module87
  alias Hologram.Test.Fixtures.Template.Renderer.Module88
  alias Hologram.Test.Fixtures.Template.Renderer.Module89
  alias Hologram.Test.Fixtures.Template.Renderer.Module9
  alias Hologram.Test.Fixtures.Template.Renderer.Module90
  alias Hologram.Test.Fixtures.Template.Renderer.Module91
  alias Hologram.Test.Fixtures.Template.Renderer.Module92
  alias Hologram.Test.Fixtures.Template.Renderer.Module93
  alias Hologram.Test.Fixtures.Template.Renderer.Module94
  alias Hologram.Test.Fixtures.Template.Renderer.Module95
  alias Hologram.Test.Fixtures.Template.Renderer.Module96
  alias Hologram.Test.Fixtures.Template.Renderer.Module97
  alias Hologram.Test.Fixtures.Template.Renderer.Module98
  alias Hologram.Test.Fixtures.Template.Renderer.Module99

  @csp_nonce "test-csp-nonce"
  @csp_nonced_elements ["link", "script", "style"]
  @env %Renderer.Env{}
  @opts [
    csp_nonce: @csp_nonce,
    csp_nonced_elements: @csp_nonced_elements,
    initial_page?: true
  ]
  @params %{}

  @server %Server{
    cookies: %{
      "initial_cookie_key" => :initial_cookie_value
    },
    __meta__: %Metadata{
      cookie_ops: %{
        "initial_cookie_key" => %Cookie{value: :initial_cookie_value}
      }
    }
  }

  use_module_stub :asset_path_registry
  use_module_stub :chunk_registry
  use_module_stub :page_digest_registry

  setup :set_mox_global

  test "text node" do
    node = {:text, "Hologram"}
    assert render_dom(node, @env, @server) == {"Hologram", %{}, @server}
  end

  describe "public comment node" do
    test "empty" do
      # <!---->
      node = {:public_comment, []}

      assert render_dom(node, @env, @server) == {"<!---->", %{}, @server}
    end

    test "with single child" do
      # <!--<div></div>-->
      node = {:public_comment, [{:element, "div", [], []}]}

      assert render_dom(node, @env, @server) == {"<!--<div></div>-->", %{}, @server}
    end

    test "with multiple children" do
      # <!--abc<div></div>-->
      node = {:public_comment, [{:text, "abc"}, {:element, "div", [], []}]}

      assert render_dom(node, @env, @server) == {"<!--abc<div></div>-->", %{}, @server}
    end

    test "with nested stateful components" do
      # <!--<div attr="value"><Module3 /><Module7 /></div>-->
      node =
        {:public_comment,
         [
           {:element, "div", [{"attr", [text: "value"]}],
            [
              {:component, Module3, [{"cid", [text: "component_3"]}], []},
              {:component, Module7, [{"cid", [text: "component_7"]}], []}
            ]}
         ]}

      assert render_dom(node, @env, @server) ==
               {~s(<!--<div attr="value"><div>state_a = 1, state_b = 2</div><div>state_c = 3, state_d = 4</div></div>-->),
                %{
                  "component_3" => %{
                    module: Module3,
                    struct: %Component{
                      props: %{cid: "component_3"},
                      state: %{a: 1, b: 2}
                    }
                  },
                  "component_7" => %{
                    module: Module7,
                    struct: %Component{
                      props: %{cid: "component_7"},
                      state: %{c: 3, d: 4}
                    }
                  }
                },
                %Server{
                  cookies: %{
                    "initial_cookie_key" => :initial_cookie_value,
                    "cookie_key_3" => :cookie_value_3,
                    "cookie_key_7" => :cookie_value_7
                  },
                  __meta__: %Metadata{
                    cookie_ops: %{
                      "initial_cookie_key" => %Cookie{value: :initial_cookie_value},
                      "cookie_key_3" => %Cookie{value: :cookie_value_3},
                      "cookie_key_7" => %Cookie{value: :cookie_value_7}
                    }
                  }
                }}
    end
  end

  test "DOCTYPE node" do
    node = {:doctype, "html"}
    assert render_dom(node, @env, @server) == {"<!DOCTYPE html>", %{}, @server}
  end

  test "expression node" do
    # {123}
    node = {:expression, {123}}

    assert render_dom(node, @env, @server) == {"123", %{}, @server}
  end

  describe "element node" do
    test "non-void element, without attributes or children" do
      node = {:element, "div", [], []}
      assert render_dom(node, @env, @server) == {"<div></div>", %{}, @server}
    end

    test "non-void element, with attributes" do
      node =
        {:element, "div",
         [
           {"attr_1", [text: "aaa"]},
           {"attr_2", [expression: {123}]},
           {"attr_3", [text: "ccc", expression: {987}, text: "eee"]}
         ], []}

      assert render_dom(node, @env, @server) ==
               {~s(<div attr_1="aaa" attr_2="123" attr_3="ccc987eee"></div>), %{}, @server}
    end

    test "non-void element, with children" do
      node = {:element, "div", [], [{:element, "span", [], [text: "abc"]}, {:text, "xyz"}]}
      assert render_dom(node, @env, @server) == {"<div><span>abc</span>xyz</div>", %{}, @server}
    end

    test "void element, without attributes" do
      node = {:element, "img", [], []}
      assert render_dom(node, @env, @server) == {"<img />", %{}, @server}
    end

    test "void element, with attributes" do
      node =
        {:element, "img",
         [
           {"attr_1", [text: "aaa"]},
           {"attr_2", [expression: {123}]},
           {"attr_3", [text: "ccc", expression: {987}, text: "eee"]}
         ], []}

      assert render_dom(node, @env, @server) ==
               {~s(<img attr_1="aaa" attr_2="123" attr_3="ccc987eee" />), %{}, @server}
    end

    test "boolean attributes" do
      node = {:element, "img", [{"attr_1", []}, {"attr_2", [text: ""]}], []}
      assert render_dom(node, @env, @server) == {~s(<img attr_1 attr_2 />), %{}, @server}
    end

    test "attributes that evaluate to nil are not rendered" do
      node =
        {:element, "img",
         [
           {"attr_1", [expression: {nil}]},
           {"attr_2", [expression: {"value_2"}]},
           {"attr_3", [expression: {nil}]}
         ], []}

      assert render_dom(node, @env, @server) == {~s(<img attr_2="value_2" />), %{}, @server}
    end

    test "attributes that evaluate to false are not rendered" do
      node =
        {:element, "img",
         [
           {"attr_1", [expression: {false}]},
           {"attr_2", [expression: {"value_2"}]},
           {"attr_3", [expression: {false}]}
         ], []}

      assert render_dom(node, @env, @server) == {~s(<img attr_2="value_2" />), %{}, @server}
    end

    test "if there are no attributes to render there is no whitespace inside the tag, non-void element" do
      node =
        {:element, "div",
         [
           {"attr_1", [expression: {nil}]},
           {"attr_2", [expression: {nil}]}
         ], []}

      assert render_dom(node, @env, @server) == {~s(<div></div>), %{}, @server}
    end

    test "if there are no attributes to render there is no whitespace inside the tag, void element" do
      node =
        {:element, "img",
         [
           {"attr_1", [expression: {nil}]},
           {"attr_2", [expression: {nil}]}
         ], []}

      assert render_dom(node, @env, @server) == {~s(<img />), %{}, @server}
    end

    test "filters out attributes that specify event handlers (starting with '$' character)" do
      node =
        {:element, "div",
         [
           {"attr_1", [text: "aaa"]},
           {"$attr_2", [text: "bbb"]},
           {"attr_3", [expression: {111}]},
           {"$attr_4", [expression: {222}]},
           {"attr_5", [text: "ccc", expression: {999}, text: "ddd"]},
           {"$attr_6", [text: "eee", expression: {888}, text: "fff"]},
           {"attr_7", []},
           {"$attr_8", []},
           {"$attr_9", [text: "ggg"], ["mod_1"]}
         ], []}

      assert render_dom(node, @env, @server) ==
               {~s(<div attr_1="aaa" attr_3="111" attr_5="ccc999ddd" attr_7></div>), %{}, @server}
    end

    test "renders $focused as a bare autofocus attribute" do
      # <input $focused={true} />
      node = {:element, "input", [{"$focused", [expression: {true}]}], []}

      assert render_dom(node, @env, @server) == {"<input autofocus />", %{}, @server}
    end

    test "with nested stateful components" do
      node =
        {:element, "div", [{"attr", [text: "value"]}],
         [
           {:component, Module3, [{"cid", [text: "component_3"]}], []},
           {:component, Module7, [{"cid", [text: "component_7"]}], []}
         ]}

      assert render_dom(node, @env, @server) ==
               {~s(<div attr="value"><div>state_a = 1, state_b = 2</div><div>state_c = 3, state_d = 4</div></div>),
                %{
                  "component_3" => %{
                    module: Module3,
                    struct: %Component{
                      props: %{cid: "component_3"},
                      state: %{a: 1, b: 2}
                    }
                  },
                  "component_7" => %{
                    module: Module7,
                    struct: %Component{
                      props: %{cid: "component_7"},
                      state: %{c: 3, d: 4}
                    }
                  }
                },
                %Server{
                  cookies: %{
                    "initial_cookie_key" => :initial_cookie_value,
                    "cookie_key_3" => :cookie_value_3,
                    "cookie_key_7" => :cookie_value_7
                  },
                  __meta__: %Metadata{
                    cookie_ops: %{
                      "initial_cookie_key" => %Cookie{value: :initial_cookie_value},
                      "cookie_key_3" => %Cookie{value: :cookie_value_3},
                      "cookie_key_7" => %Cookie{value: :cookie_value_7}
                    }
                  }
                }}
    end
  end

  describe "element spread" do
    test "map value" do
      # <div ...{%{id: "my_id"}}></div>
      node = {:element, "div", [{:spread, {%{id: "my_id"}}}], []}

      assert render_dom(node, @env, @server) == {~s(<div id="my_id"></div>), %{}, @server}
    end

    test "keyword list value" do
      node = {:element, "div", [{:spread, {[id: "my_id", class: "my_class"]}}], []}

      assert render_dom(node, @env, @server) ==
               {~s(<div class="my_class" id="my_id"></div>), %{}, @server}
    end

    test "map value with multiple entries" do
      node = {:element, "div", [{:spread, {%{id: "my_id", class: "my_class"}}}], []}

      assert render_dom(node, @env, @server) ==
               {~s(<div class="my_class" id="my_id"></div>), %{}, @server}
    end

    test "string keys" do
      node = {:element, "div", [{:spread, {%{"id" => "my_id"}}}], []}

      assert render_dom(node, @env, @server) == {~s(<div id="my_id"></div>), %{}, @server}
    end

    test "entries are sorted by name, regardless of key type" do
      node =
        {:element, "div", [{:spread, {%{:my_key_3 => "c", "my_key_1" => "a", :my_key_2 => "b"}}}],
         []}

      assert render_dom(node, @env, @server) ==
               {~s(<div my-key-1="a" my-key-2="b" my-key-3="c"></div>), %{}, @server}
    end

    test "entries are sorted by code point" do
      node = {:element, "div", [{:spread, {%{"😀": "my_value_1", "\uFFFD": "my_value_2"}}}], []}

      assert render_dom(node, @env, @server) ==
               {~s(<div \uFFFD="my_value_2" 😀="my_value_1"></div>), %{}, @server}
    end

    test "entries are sorted by the composed name, so nested ones stay next to their siblings" do
      node =
        {:element, "div",
         [{:spread, {[my_key_2: "b", data: [user_id: 1, role: "admin"], my_key_1: "a"]}}], []}

      assert render_dom(node, @env, @server) ==
               {~s(<div data-role="admin" data-user-id="1" my-key-1="a" my-key-2="b"></div>), %{},
                @server}
    end

    # Only the block a single spread expands to is sorted.
    test "sorting doesn't move attributes written literally" do
      node =
        {:element, "div",
         [
           {"zzz", [text: "my_value_1"]},
           {:spread, {%{bbb: "my_value_2", aaa: "my_value_3"}}},
           {"yyy", [text: "my_value_4"]}
         ], []}

      assert render_dom(node, @env, @server) ==
               {~s(<div zzz="my_value_1" aaa="my_value_3" bbb="my_value_2" yyy="my_value_4"></div>),
                %{}, @server}
    end

    test "each spread is sorted on its own" do
      node =
        {:element, "div",
         [
           {:spread, {%{zzz: "my_value_1", aaa: "my_value_2"}}},
           {:spread, {%{bbb: "my_value_3"}}}
         ], []}

      assert render_dom(node, @env, @server) ==
               {~s(<div aaa="my_value_2" zzz="my_value_1" bbb="my_value_3"></div>), %{}, @server}
    end

    test "underscores in an atom key are converted to hyphens" do
      node = {:element, "div", [{:spread, {%{my_key: "my_value"}}}], []}

      assert render_dom(node, @env, @server) == {~s(<div my-key="my_value"></div>), %{}, @server}
    end

    test "underscores in a string key are converted to hyphens" do
      node = {:element, "div", [{:spread, {%{"my_key" => "my_value"}}}], []}

      assert render_dom(node, @env, @server) == {~s(<div my-key="my_value"></div>), %{}, @server}
    end

    test "nested map value composes a dash-joined name" do
      node = {:element, "div", [{:spread, {%{data: %{user_id: 1}}}}], []}

      assert render_dom(node, @env, @server) == {~s(<div data-user-id="1"></div>), %{}, @server}
    end

    test "nested keyword list value composes a dash-joined name" do
      node = {:element, "div", [{:spread, {[data: [user_id: 1]]}}], []}

      assert render_dom(node, @env, @server) == {~s(<div data-user-id="1"></div>), %{}, @server}
    end

    test "map nested in a keyword list" do
      node = {:element, "div", [{:spread, {[data: %{user_id: 1}]}}], []}

      assert render_dom(node, @env, @server) == {~s(<div data-user-id="1"></div>), %{}, @server}
    end

    test "keyword list nested in a map" do
      node = {:element, "div", [{:spread, {%{data: [user_id: 1]}}}], []}

      assert render_dom(node, @env, @server) == {~s(<div data-user-id="1"></div>), %{}, @server}
    end

    test "nesting at multiple levels" do
      node = {:element, "div", [{:spread, {[data: [my_group: %{my_key: "my_value"}]]}}], []}

      assert render_dom(node, @env, @server) ==
               {~s(<div data-my-group-my-key="my_value"></div>), %{}, @server}
    end

    # Sorting is stable, so a keyword list's order still decides which duplicate key wins.
    test "duplicate keys in a keyword list, later wins" do
      node = {:element, "div", [{:spread, {[id: "my_value_1", id: "my_value_2"]}}], []}

      assert render_dom(node, @env, @server) == {~s(<div id="my_value_2"></div>), %{}, @server}
    end

    test "entry with nil value is not rendered" do
      node = {:element, "div", [{:spread, {[id: nil, class: "my_class"]}}], []}

      assert render_dom(node, @env, @server) == {~s(<div class="my_class"></div>), %{}, @server}
    end

    test "entry with false value is not rendered" do
      node = {:element, "div", [{:spread, {[id: false, class: "my_class"]}}], []}

      assert render_dom(node, @env, @server) == {~s(<div class="my_class"></div>), %{}, @server}
    end

    test "entry with true value is stringified, same as a named attribute" do
      node = {:element, "div", [{:spread, {%{id: true}}}], []}

      assert render_dom(node, @env, @server) == {~s(<div id="true"></div>), %{}, @server}
    end

    test "entry with empty string value renders the bare name, same as a named attribute" do
      node = {:element, "div", [{:spread, {%{id: ""}}}], []}

      assert render_dom(node, @env, @server) == {~s(<div id></div>), %{}, @server}
    end

    test "struct entry value is a leaf and is stringified" do
      node = {:element, "div", [{:spread, {%{my_key: ~D[2024-01-15]}}}], []}

      assert render_dom(node, @env, @server) ==
               {~s(<div my-key="2024-01-15"></div>), %{}, @server}
    end

    # Only maps and keyword lists recurse, so a non-keyword list nested inside a spread is a value.
    test "nested list which is not a keyword list is a leaf and is stringified" do
      node = {:element, "div", [{:spread, {%{my_key: ~c"abc"}}}], []}

      assert render_dom(node, @env, @server) == {~s(<div my-key="abc"></div>), %{}, @server}
    end

    test "empty map value renders no attributes" do
      node = {:element, "div", [{:spread, {%{}}}], []}

      assert render_dom(node, @env, @server) == {"<div></div>", %{}, @server}
    end

    test "empty keyword list value renders no attributes" do
      node = {:element, "div", [{:spread, {[]}}], []}

      assert render_dom(node, @env, @server) == {"<div></div>", %{}, @server}
    end

    test "void element" do
      node = {:element, "img", [{:spread, {%{id: "my_id"}}}], []}

      assert render_dom(node, @env, @server) == {~s(<img id="my_id" />), %{}, @server}
    end

    test "named attribute before the spread is overridden" do
      node =
        {:element, "div", [{"id", [text: "my_value_1"]}, {:spread, {%{id: "my_value_2"}}}], []}

      assert render_dom(node, @env, @server) == {~s(<div id="my_value_2"></div>), %{}, @server}
    end

    test "named attribute after the spread wins" do
      node =
        {:element, "div", [{:spread, {%{id: "my_value_1"}}}, {"id", [text: "my_value_2"]}], []}

      assert render_dom(node, @env, @server) == {~s(<div id="my_value_2"></div>), %{}, @server}
    end

    test "later spread wins over an earlier one" do
      node =
        {:element, "div", [{:spread, {%{id: "my_value_1"}}}, {:spread, {%{id: "my_value_2"}}}],
         []}

      assert render_dom(node, @env, @server) == {~s(<div id="my_value_2"></div>), %{}, @server}
    end

    test "names that differ only in invalid bytes in one spread, last by name wins" do
      node =
        {:element, "div",
         [{:spread, {%{<<"a", 0xFF>> => "my_value_2", <<"a", 0xFE>> => "my_value_1"}}}], []}

      assert render_dom(node, @env, @server) ==
               {<<"<div a", 0xFF, "=\"my_value_2\"></div>">>, %{}, @server}
    end

    test "names that differ only in invalid bytes, later spread wins" do
      node =
        {:element, "div",
         [
           {:spread, {%{<<"a", 0xFF>> => "my_value_1"}}},
           {:spread, {%{<<"a", 0xFE>> => "my_value_2"}}}
         ], []}

      assert render_dom(node, @env, @server) ==
               {<<"<div a", 0xFE, "=\"my_value_2\"></div>">>, %{}, @server}
    end

    # Attribute order carries no meaning in HTML, so the winning entry simply stays where it is.
    test "overridden name is rendered at the position of the winning entry" do
      node =
        {:element, "div",
         [
           {"id", [text: "my_value_1"]},
           {"class", [text: "my_class"]},
           {:spread, {%{id: "my_value_2"}}}
         ], []}

      assert render_dom(node, @env, @server) ==
               {~s(<div class="my_class" id="my_value_2"></div>), %{}, @server}
    end

    test "interleaved with named attributes" do
      node =
        {:element, "div",
         [
           {"attr_1", [text: "my_value_1"]},
           {:spread, {%{attr_2: "my_value_2"}}},
           {"attr_3", [expression: {"my_value_3"}]}
         ], []}

      assert render_dom(node, @env, @server) ==
               {~s(<div attr_1="my_value_1" attr-2="my_value_2" attr_3="my_value_3"></div>), %{},
                @server}
    end

    test "event attributes are filtered out, same as without a spread" do
      node =
        {:element, "div",
         [
           {"$click", [expression: {:my_command}]},
           {:spread, {%{id: "my_id"}}},
           {"$key_down", [expression: {:my_command}], %{key: [["enter"]]}}
         ], []}

      assert render_dom(node, @env, @server) == {~s(<div id="my_id"></div>), %{}, @server}
    end

    test "raises for a nil value" do
      node = {:element, "div", [{:spread, {nil}}], []}

      assert_raise ArgumentError,
                   "spread value must be a map or a keyword list, got: nil",
                   fn -> render_dom(node, @env, @server) end
    end

    test "raises for a string value" do
      node = {:element, "div", [{:spread, {"my_string"}}], []}

      assert_raise ArgumentError,
                   ~s(spread value must be a map or a keyword list, got: "my_string"),
                   fn -> render_dom(node, @env, @server) end
    end

    test "raises for a list which is not a keyword list" do
      node = {:element, "div", [{:spread, {[1, 2, 3]}}], []}

      assert_raise ArgumentError,
                   "spread value must be a map or a keyword list, got: [1, 2, 3]",
                   fn -> render_dom(node, @env, @server) end
    end

    test "raises for a struct value" do
      node = {:element, "div", [{:spread, {~D[2024-01-15]}}], []}

      assert_raise ArgumentError,
                   "spread value must be a map or a keyword list, got: ~D[2024-01-15]",
                   fn -> render_dom(node, @env, @server) end
    end

    test "raises for a '$'-prefixed atom key" do
      node = {:element, "div", [{:spread, {%{"$click": :my_command}}}], []}

      assert_raise ArgumentError,
                   ~s(event bindings can't be set through a spread, got the "$click" key),
                   fn -> render_dom(node, @env, @server) end
    end

    test "raises for a '$'-prefixed string key" do
      node = {:element, "div", [{:spread, {%{"$click" => :my_command}}}], []}

      assert_raise ArgumentError,
                   ~s(event bindings can't be set through a spread, got the "$click" key),
                   fn -> render_dom(node, @env, @server) end
    end

    test "raises for a '$'-prefixed nested key" do
      node = {:element, "div", [{:spread, {%{data: %{"$click" => :my_command}}}}], []}

      assert_raise ArgumentError,
                   ~s(event bindings can't be set through a spread, got the "$click" key),
                   fn -> render_dom(node, @env, @server) end
    end

    test "a false $focused drops an autofocus from the spread" do
      # <input ...{[autofocus: true]} $focused={false} />
      node =
        {:element, "input", [{:spread, {[autofocus: true]}}, {"$focused", [expression: {false}]}],
         []}

      assert render_dom(node, @env, @server) == {"<input />", %{}, @server}
    end

    test "a true $focused overrides a false autofocus from the spread" do
      # <input $focused={true} ...{[autofocus: false]} />
      node =
        {:element, "input", [{"$focused", [expression: {true}]}, {:spread, {[autofocus: false]}}],
         []}

      assert render_dom(node, @env, @server) == {"<input autofocus />", %{}, @server}
    end

    test "a true $focused next to a true autofocus from the spread renders one autofocus" do
      # <input ...{[autofocus: true]} $focused={true} />
      node =
        {:element, "input", [{:spread, {[autofocus: true]}}, {"$focused", [expression: {true}]}],
         []}

      assert render_dom(node, @env, @server) == {"<input autofocus />", %{}, @server}
    end
  end

  # Some client tests are different than server tests.
  describe "node list" do
    test "text and expression nodes" do
      nodes = [
        {:text, "aaa"},
        {:expression, {111}},
        {:text, "bbb"},
        {:expression, {222}}
      ]

      assert render_dom(nodes, @env, @server) == {"aaa111bbb222", %{}, @server}
    end

    test "nil nodes" do
      nodes = [
        {:text, "abc"},
        nil,
        {:text, "xyz"},
        nil
      ]

      assert render_dom(nodes, @env, @server) == {"abcxyz", %{}, @server}
    end

    test "with components having a root node" do
      nodes = [
        {:text, "abc"},
        {:component, Module3, [{"cid", [text: "component_3"]}], []},
        {:text, "xyz"},
        {:component, Module7, [{"cid", [text: "component_7"]}], []}
      ]

      assert render_dom(nodes, @env, @server) ==
               {
                 "abc<div>state_a = 1, state_b = 2</div>xyz<div>state_c = 3, state_d = 4</div>",
                 %{
                   "component_3" => %{
                     module: Module3,
                     struct: %Component{props: %{cid: "component_3"}, state: %{a: 1, b: 2}}
                   },
                   "component_7" => %{
                     module: Module7,
                     struct: %Component{props: %{cid: "component_7"}, state: %{c: 3, d: 4}}
                   }
                 },
                 %Server{
                   cookies: %{
                     "initial_cookie_key" => :initial_cookie_value,
                     "cookie_key_3" => :cookie_value_3,
                     "cookie_key_7" => :cookie_value_7
                   },
                   __meta__: %Metadata{
                     cookie_ops: %{
                       "initial_cookie_key" => %Cookie{value: :initial_cookie_value},
                       "cookie_key_3" => %Cookie{value: :cookie_value_3},
                       "cookie_key_7" => %Cookie{value: :cookie_value_7}
                     }
                   }
                 }
               }
    end

    test "with components not having a root node" do
      nodes = [
        {:text, "abc"},
        {:component, Module51, [{"cid", [text: "component_51"]}], []},
        {:text, "xyz"},
        {:component, Module52, [{"cid", [text: "component_52"]}], []}
      ]

      assert render_dom(nodes, @env, @server) ==
               {
                 "abc<div>state_a = 1</div><div>state_b = 2</div>xyz<div>state_c = 3</div><div>state_d = 4</div>",
                 %{
                   "component_51" => %{
                     module: Module51,
                     struct: %Component{props: %{cid: "component_51"}, state: %{a: 1, b: 2}}
                   },
                   "component_52" => %{
                     module: Module52,
                     struct: %Component{props: %{cid: "component_52"}, state: %{c: 3, d: 4}}
                   }
                 },
                 %Server{
                   cookies: %{
                     "initial_cookie_key" => :initial_cookie_value,
                     "cookie_key_51" => :cookie_value_51,
                     "cookie_key_52" => :cookie_value_52
                   },
                   __meta__: %Metadata{
                     cookie_ops: %{
                       "initial_cookie_key" => %Cookie{value: :initial_cookie_value},
                       "cookie_key_51" => %Cookie{value: :cookie_value_51},
                       "cookie_key_52" => %Cookie{value: :cookie_value_52}
                     }
                   }
                 }
               }
    end
  end

  describe "component props" do
    test "single-valued" do
      node = {:component, Module64, [{"my_prop", [expression: {123}]}], []}
      assert render_dom(node, @env, @server) == {"my_prop = 123", %{}, @server}
    end

    test "multi-valued" do
      node = {:component, Module64, [{"my_prop", [expression: {1, 2, 3}]}], []}
      assert render_dom(node, @env, @server) == {"my_prop = {1, 2, 3}", %{}, @server}
    end

    test "cast" do
      node =
        {:component, Module16,
         [
           {"cid", [text: "my_component"]},
           {"prop_1", [text: "value_1"]},
           {"prop_2", [expression: {2}]},
           {"prop_3", [text: "aaa", expression: {2}, text: "bbb"]},
           {"prop_4", [text: "value_4"]}
         ], []}

      assert {~s'component vars = %{__hologram_vars__: true, cid: &quot;my_component&quot;, prop_1: &quot;value_1&quot;, prop_2: 2, prop_3: &quot;aaa2bbb&quot;}',
              _component_registry, _server_struct} = render_dom(node, @env, @server)
    end

    test "default value specified" do
      node = {:component, Module65, [{"prop_2", [expression: {:xyz}]}], []}

      assert {~s'component vars = %{__hologram_vars__: true, prop_1: &quot;abc&quot;, prop_2: :xyz, prop_3: 123}',
              _component_registry, _server_struct} = render_dom(node, @env, @server)
    end

    test "default value not specified" do
      node = {:component, Module66, [{"prop_2", [expression: {:xyz}]}], []}

      assert {~s'component vars = %{__hologram_vars__: true, prop_2: :xyz}', _component_registry,
              _server_struct} =
               render_dom(node, @env, @server)
    end

    test "declared to take value from context, value in context" do
      node = {:component, Module37, [{"cid", [text: "component_37"]}], []}

      assert {"prop_aaa = 123", _component_registry, _server_struct} =
               render_dom(node, @env, @server)
    end

    test "declared to take value from context, value not in context, default value not specified" do
      node = {:component, Module76, [{"cid", [text: "component_76"]}], []}

      expected_msg =
        ~s'undefined var @aaa in the template of "#{inspect(Module38)}", no vars are available'

      assert_raise Hologram.MisuseError, expected_msg, fn ->
        render_dom(node, @env, @server)
      end
    end

    test "declared to take value from context, value not in context, default value specified" do
      node = {:component, Module77, [{"cid", [text: "component_77"]}], []}

      assert {"prop_aaa = 987", _component_registry, _server_struct} =
               render_dom(node, @env, @server)
    end

    test "required prop given" do
      node = {:component, Module89, [{"aaa", [text: "my_value"]}], []}

      assert render_dom(node, @env, @server) == {"prop_aaa = my_value", %{}, @server}
    end

    test "required prop missing" do
      node = {:component, Module89, [], []}

      expected_msg =
        ~s/component "Hologram.Test.Fixtures.Template.Renderer.Module89" is missing required prop "aaa"/

      assert_raise Hologram.PropError, expected_msg, fn ->
        render_dom(node, @env, @server)
      end
    end

    test "required prop missing, rendered from a parent template" do
      node = {:component, Module89, [], []}
      env = %Renderer.Env{parent_module: Module64}

      expected_msg =
        ~s/component "Hologram.Test.Fixtures.Template.Renderer.Module89" is missing required prop "aaa", / <>
          ~s/rendered from "Hologram.Test.Fixtures.Template.Renderer.Module64"/

      assert_raise Hologram.PropError, expected_msg, fn ->
        render_dom(node, env, @server)
      end
    end

    test "required prop declared to take value from context, value in context" do
      node = {:component, Module90, [], []}
      env = %Renderer.Env{context: %{my_context_key: "my_value"}}

      assert render_dom(node, env, @server) == {"prop_aaa = my_value", %{}, @server}
    end

    test "required prop declared to take value from context, value not in context" do
      node = {:component, Module90, [], []}

      expected_msg =
        ~s/component "Hologram.Test.Fixtures.Template.Renderer.Module90" is missing required prop "aaa"/

      assert_raise Hologram.PropError, expected_msg, fn ->
        render_dom(node, @env, @server)
      end
    end

    test "prop value in the :values list" do
      node = {:component, Module91, [{"aaa", [expression: {:small}]}], []}

      assert render_dom(node, @env, @server) ==
               {"component vars = %{__hologram_vars__: true, aaa: :small}", %{}, @server}
    end

    # A value written in a template is rejected by the compiler, so what reaches this check comes
    # from a spread or from context.
    test "prop value not in the :values list, arriving through a spread" do
      node = {:component, Module91, [{:spread, {%{aaa: :huge}}}], []}

      expected_msg =
        ~s/prop "aaa" of component "Hologram.Test.Fixtures.Template.Renderer.Module91" / <>
          "must be one of [:small, :large], got: :huge"

      assert_raise Hologram.PropError, expected_msg, fn ->
        render_dom(node, @env, @server)
      end
    end

    test "prop value not in the :values list names the template it was rendered from" do
      node = {:component, Module91, [{:spread, {%{aaa: :huge}}}], []}
      env = %Renderer.Env{parent_module: Module64}

      expected_msg =
        ~s/prop "aaa" of component "Hologram.Test.Fixtures.Template.Renderer.Module91" / <>
          "must be one of [:small, :large], got: :huge, " <>
          ~s/rendered from "Hologram.Test.Fixtures.Template.Renderer.Module64"/

      assert_raise Hologram.PropError, expected_msg, fn ->
        render_dom(node, env, @server)
      end
    end

    test "prop value from context not in the :values list" do
      node = {:component, Module92, [], []}
      env = %Renderer.Env{context: %{my_context_key: :huge}}

      expected_msg =
        ~s/prop "aaa" of component "Hologram.Test.Fixtures.Template.Renderer.Module92" / <>
          "must be one of [:small, :large], got: :huge"

      assert_raise Hologram.PropError, expected_msg, fn ->
        render_dom(node, env, @server)
      end
    end

    test "absent prop with a :values list doesn't raise" do
      node = {:component, Module91, [], []}

      assert render_dom(node, @env, @server) ==
               {"component vars = %{__hologram_vars__: true}", %{}, @server}
    end

    test "recorded prop reads change nothing" do
      node =
        {:component, Module2,
         [
           {"a", [text: "ddd"]},
           {"b", [expression: {222}], [:x]},
           {"c", [text: "fff", expression: {333}, text: "hhh"], :all}
         ], []}

      assert render_dom(node, @env, @server) ==
               {"<div>prop_a = ddd, prop_b = 222, prop_c = fff333hhh</div>", %{}, @server}
    end
  end

  describe "component prop spread" do
    test "map value" do
      node = {:component, Module16, [{:spread, {%{prop_1: "my_value_1", prop_2: 2}}}], []}

      assert {~s'component vars = %{__hologram_vars__: true, prop_1: &quot;my_value_1&quot;, prop_2: 2}',
              _registry, _server_struct} = render_dom(node, @env, @server)
    end

    test "keyword list value" do
      node = {:component, Module16, [{:spread, {[prop_1: "my_value_1", prop_2: 2]}}], []}

      assert {~s'component vars = %{__hologram_vars__: true, prop_1: &quot;my_value_1&quot;, prop_2: 2}',
              _registry, _server_struct} = render_dom(node, @env, @server)
    end

    test "string keys" do
      node = {:component, Module16, [{:spread, {%{"prop_1" => "my_value_1"}}}], []}

      assert {~s'component vars = %{__hologram_vars__: true, prop_1: &quot;my_value_1&quot;}',
              _registry, _server_struct} =
               render_dom(node, @env, @server)
    end

    # Prop names live in the Elixir namespace, so they are not dasherized the way attributes are.
    test "underscores in names are kept verbatim" do
      node = {:component, Module86, [{:spread, {%{my_prop_1: "my_value_1"}}}], []}

      assert {~s'component vars = %{__hologram_vars__: true, my_prop_1: &quot;my_value_1&quot;}',
              _registry, _server_struct} =
               render_dom(node, @env, @server)
    end

    test "undeclared keys are filtered out" do
      node =
        {:component, Module16, [{:spread, {%{prop_1: "my_value_1", undeclared: "my_value_2"}}}],
         []}

      assert {~s'component vars = %{__hologram_vars__: true, prop_1: &quot;my_value_1&quot;}',
              _registry, _server_struct} =
               render_dom(node, @env, @server)
    end

    test "values are passed as raw terms" do
      node = {:component, Module64, [{:spread, {%{my_prop: {1, 2, 3}}}}], []}

      assert render_dom(node, @env, @server) == {"my_prop = {1, 2, 3}", %{}, @server}
    end

    # Unlike the element branch, a map value doesn't recurse into composed names.
    test "map value of an entry is a raw prop value" do
      node = {:component, Module86, [{:spread, {%{my_prop_2: %{my_nested_key: 1}}}}], []}

      assert {~s'component vars = %{__hologram_vars__: true, my_prop_2: %{my_nested_key: 1}}',
              _registry, _server_struct} =
               render_dom(node, @env, @server)
    end

    test "keyword list value of an entry is a raw prop value" do
      node = {:component, Module86, [{:spread, {%{my_prop_3: [my_nested_key: 1]}}}], []}

      assert {~s'component vars = %{__hologram_vars__: true, my_prop_3: [my_nested_key: 1]}',
              _registry, _server_struct} =
               render_dom(node, @env, @server)
    end

    test "nil value is passed as-is" do
      node = {:component, Module86, [{:spread, {%{my_prop_1: nil}}}], []}

      assert {"component vars = %{__hologram_vars__: true, my_prop_1: nil}", _registry,
              _server_struct} =
               render_dom(node, @env, @server)
    end

    test "false value is passed as-is" do
      node = {:component, Module86, [{:spread, {%{my_prop_1: false}}}], []}

      assert {"component vars = %{__hologram_vars__: true, my_prop_1: false}", _registry,
              _server_struct} =
               render_dom(node, @env, @server)
    end

    test "named prop before the spread is overridden" do
      node =
        {:component, Module16,
         [{"prop_1", [text: "my_value_1"]}, {:spread, {%{prop_1: "my_value_2"}}}], []}

      assert {~s'component vars = %{__hologram_vars__: true, prop_1: &quot;my_value_2&quot;}',
              _registry, _server_struct} =
               render_dom(node, @env, @server)
    end

    test "named prop after the spread wins" do
      node =
        {:component, Module16,
         [{:spread, {%{prop_1: "my_value_1"}}}, {"prop_1", [text: "my_value_2"]}], []}

      assert {~s'component vars = %{__hologram_vars__: true, prop_1: &quot;my_value_2&quot;}',
              _registry, _server_struct} =
               render_dom(node, @env, @server)
    end

    test "later spread wins over an earlier one" do
      node =
        {:component, Module16,
         [{:spread, {%{prop_1: "my_value_1"}}}, {:spread, {%{prop_1: "my_value_2"}}}], []}

      assert {~s'component vars = %{__hologram_vars__: true, prop_1: &quot;my_value_2&quot;}',
              _registry, _server_struct} =
               render_dom(node, @env, @server)
    end

    test "cid supplied through a spread initializes a stateful component" do
      node = {:component, Module16, [{:spread, {%{cid: "my_component", prop_1: "my_value"}}}], []}

      assert {~s'component vars = %{__hologram_vars__: true, cid: &quot;my_component&quot;, prop_1: &quot;my_value&quot;}',
              %{"my_component" => %{module: Module16, struct: %Component{}}}, _server_struct} =
               render_dom(node, @env, @server)
    end

    test "declared default value is applied for a key not supplied by the spread" do
      node = {:component, Module65, [{:spread, {%{prop_2: :my_value}}}], []}

      assert {~s'component vars = %{__hologram_vars__: true, prop_1: &quot;abc&quot;, prop_2: :my_value, prop_3: 123}',
              _registry, _server_struct} = render_dom(node, @env, @server)
    end

    test "empty map value supplies no props" do
      node = {:component, Module16, [{"prop_1", [text: "my_value_1"]}, {:spread, {%{}}}], []}

      assert {~s'component vars = %{__hologram_vars__: true, prop_1: &quot;my_value_1&quot;}',
              _registry, _server_struct} =
               render_dom(node, @env, @server)
    end

    test "raises for a nil value" do
      node = {:component, Module16, [{:spread, {nil}}], []}

      assert_raise ArgumentError,
                   "spread value must be a map or a keyword list, got: nil",
                   fn -> render_dom(node, @env, @server) end
    end

    test "raises for a string value" do
      node = {:component, Module16, [{:spread, {"my_string"}}], []}

      assert_raise ArgumentError,
                   ~s(spread value must be a map or a keyword list, got: "my_string"),
                   fn -> render_dom(node, @env, @server) end
    end

    test "raises for a list which is not a keyword list" do
      node = {:component, Module16, [{:spread, {[1, 2, 3]}}], []}

      assert_raise ArgumentError,
                   "spread value must be a map or a keyword list, got: [1, 2, 3]",
                   fn -> render_dom(node, @env, @server) end
    end

    test "raises for a struct value" do
      node = {:component, Module16, [{:spread, {~D[2024-01-15]}}], []}

      assert_raise ArgumentError,
                   "spread value must be a map or a keyword list, got: ~D[2024-01-15]",
                   fn -> render_dom(node, @env, @server) end
    end

    test "raises for a '$'-prefixed key" do
      node = {:component, Module16, [{:spread, {%{"$click" => :my_command}}}], []}

      assert_raise ArgumentError,
                   ~s(event bindings can't be set through a spread, got the "$click" key),
                   fn -> render_dom(node, @env, @server) end
    end

    test "recorded prop reads change nothing" do
      node =
        {:component, Module16,
         [
           {:spread, {%{prop_1: "my_value_1", prop_2: 1}}, [:x]},
           {"prop_2", [expression: {2}], [:y]}
         ], []}

      assert {~s'component vars = %{__hologram_vars__: true, prop_1: &quot;my_value_1&quot;, prop_2: 2}',
              _registry, _server_struct} = render_dom(node, @env, @server)
    end
  end

  describe "stateless component" do
    test "without props" do
      node = {:component, Module1, [], []}
      assert render_dom(node, @env, @server) == {"<div>abc</div>", %{}, @server}
    end

    test "with props" do
      node =
        {:component, Module2,
         [
           {"a", [text: "ddd"]},
           {"b", [expression: {222}]},
           {"c", [text: "fff", expression: {333}, text: "hhh"]}
         ], []}

      assert render_dom(node, @env, @server) ==
               {"<div>prop_a = ddd, prop_b = 222, prop_c = fff333hhh</div>", %{}, @server}
    end

    test "with unregistered var used" do
      node = {:component, Module17, [{"a", [text: "111"]}, {"b", [text: "222"]}], []}

      expected_msg =
        ~s'undefined var @b in the template of "#{inspect(Module17)}", available vars: @a'

      assert_raise Hologram.MisuseError, expected_msg, fn ->
        render_dom(node, @env, @server)
      end
    end

    test "with a missing key read from a var's value" do
      node = {:component, Module123, [{"a", [expression: {%{}}]}], []}

      assert_raise KeyError, build_key_error_msg(:b, %{}), fn ->
        render_dom(node, @env, @server)
      end
    end

    test "with a missing key read from a map the template builds, template without vars" do
      node = {:component, Module176, [], []}

      assert_raise KeyError, build_key_error_msg(:b, %{}), fn ->
        render_dom(node, @env, @server)
      end
    end

    test "with a missing key read by a helper the template calls, template without vars" do
      node = {:component, Module125, [], []}

      assert_raise KeyError, build_key_error_msg(:b, %{}), fn ->
        render_dom(node, @env, @server)
      end
    end
  end

  # Some client tests are different than server tests.
  describe "stateful component" do
    test "without props or state" do
      node = {:component, Module1, [{"cid", [text: "my_component"]}], []}

      assert render_dom(node, @env, @server) ==
               {"<div>abc</div>",
                %{
                  "my_component" => %{
                    module: Module1,
                    struct: %Component{props: %{cid: "my_component"}, state: %{}}
                  }
                }, @server}
    end

    test "with props" do
      node =
        {:component, Module2,
         [
           {"cid", [text: "my_component"]},
           {"a", [text: "ddd"]},
           {"b", [expression: {222}]},
           {"c", [text: "fff", expression: {333}, text: "hhh"]}
         ], []}

      assert render_dom(node, @env, @server) ==
               {"<div>prop_a = ddd, prop_b = 222, prop_c = fff333hhh</div>",
                %{
                  "my_component" => %{
                    module: Module2,
                    struct: %Component{
                      props: %{a: "ddd", b: 222, c: "fff333hhh", cid: "my_component"},
                      state: %{}
                    }
                  }
                }, @server}
    end

    test "with a prop that has a default value" do
      node =
        {:component, Module65,
         [{"cid", [text: "my_component"]}, {"prop_2", [expression: {:xyz}]}], []}

      assert {_html, component_registry, _server_struct} = render_dom(node, @env, @server)

      assert component_registry["my_component"].struct.props == %{
               cid: "my_component",
               prop_1: "abc",
               prop_2: :xyz,
               prop_3: 123
             }
    end

    test "with a prop injected from context" do
      node = {:component, Module38, [{"cid", [text: "my_component"]}], []}
      env = %Renderer.Env{context: %{{:my_scope, :my_key} => 123}}

      assert {_html, component_registry, _server_struct} = render_dom(node, env, @server)

      assert component_registry["my_component"].struct.props == %{aaa: 123, cid: "my_component"}
    end

    test "with an attribute that isn't declared as a prop" do
      node =
        {:component, Module1,
         [{"cid", [text: "my_component"]}, {"my_undeclared_prop", [text: "my_value"]}], []}

      assert {_html, component_registry, _server_struct} = render_dom(node, @env, @server)

      assert component_registry["my_component"].struct.props == %{cid: "my_component"}
    end

    test "with state / only component struct returned from init/3" do
      node = {:component, Module69, [{"cid", [text: "my_component"]}], []}

      assert render_dom(node, @env, @server) ==
               {"<div>state_a = 1, state_b = 2</div>",
                %{
                  "my_component" => %{
                    module: Module69,
                    struct: %Component{props: %{cid: "my_component"}, state: %{a: 1, b: 2}}
                  }
                }, @server}
    end

    test "with declared state defaults and no init/3" do
      node = {:component, Module100, [{"cid", [text: "my_component"]}], []}

      assert render_dom(node, @env, @server) ==
               {"<div>state_a = 1, state_b = abc</div>",
                %{
                  "my_component" => %{
                    module: Module100,
                    struct: %Component{props: %{cid: "my_component"}, state: %{a: 1, b: "abc"}}
                  }
                }, @server}
    end

    test "with declared state defaults, which init/3 sees and can override" do
      node = {:component, Module101, [{"cid", [text: "my_component"]}], []}

      assert render_dom(node, @env, @server) ==
               {"<div>state_a = 1, state_b = xyz</div>",
                %{
                  "my_component" => %{
                    module: Module101,
                    struct: %Component{
                      props: %{cid: "my_component"},
                      state: %{a: 1, b: "xyz", c: %{a: 1, b: "abc"}}
                    }
                  }
                }, @server}
    end

    test "with declared state defaults and only server struct returned from init/3" do
      node = {:component, Module103, [{"cid", [text: "my_component"]}], []}

      assert {"<div>state_a = 1</div>", component_registry, _server_struct} =
               render_dom(node, @env, @server)

      assert component_registry["my_component"].struct.state == %{a: 1}
    end

    test "with state that init/3 put without declaring it" do
      node = {:component, Module105, [{"cid", [text: "my_component"]}], []}

      expected_msg =
        ~s/state "b" isn't declared in "Hologram.Test.Fixtures.Template.Renderer.Module105", / <>
          "but init/3 put it - declare it with state/2 or state/3"

      assert_error Hologram.StateError, expected_msg, fn ->
        render_dom(node, @env, @server)
      end
    end

    test "with props that init/3 copied into state" do
      node =
        {:component, Module108, [{"cid", [text: "my_component"]}, {"label", [text: "abc"]}], []}

      expected_msg =
        ~s/state "cid" isn't declared in "Hologram.Test.Fixtures.Template.Renderer.Module108", / <>
          ~s/but init\/3 put it - "cid" is a prop, read it from component.props instead/

      assert_error Hologram.StateError, expected_msg, fn ->
        render_dom(node, @env, @server)
      end
    end

    test "with state that init/3 put under a key that isn't an atom" do
      node = {:component, Module110, [{"cid", [text: "my_component"]}], []}

      expected_msg =
        ~s/state key "b" isn't an atom, but init\/3 put it in / <>
          ~s/"Hologram.Test.Fixtures.Template.Renderer.Module110" - state is declared with atom names/

      assert_error Hologram.StateError, expected_msg, fn ->
        render_dom(node, @env, @server)
      end
    end

    test "with state put by init/3 under a path, whose top key is declared" do
      node = {:component, Module107, [{"cid", [text: "my_component"]}], []}

      assert {"", component_registry, _server_struct} = render_dom(node, @env, @server)

      assert component_registry["my_component"].struct.state == %{values: %{x: 1}}
    end

    test "with props and state" do
      node =
        {:component, Module4,
         [
           {"cid", [text: "my_component"]},
           {"b", [text: "prop_b"]},
           {"c", [text: "prop_c"]}
         ], []}

      assert render_dom(node, @env, @server) ==
               {"<div>var_a = state_a, var_b = prop_b, var_c = prop_c</div>",
                %{
                  "my_component" => %{
                    module: Module4,
                    struct: %Component{
                      props: %{b: "prop_b", c: "prop_c", cid: "my_component"},
                      state: %{a: "state_a"}
                    }
                  }
                }, @server}
    end

    test "with only server struct returned from init/3" do
      node =
        {:component, Module5,
         [
           {"cid", [text: "my_component"]},
           {"a", [text: "aaa"]},
           {"b", [text: "bbb"]}
         ], []}

      assert render_dom(node, @env, @server) ==
               {
                 "<div>prop_a = aaa, prop_b = bbb</div>",
                 %{
                   "my_component" => %{
                     module: Module5,
                     struct: %Component{
                       props: %{a: "aaa", b: "bbb", cid: "my_component"},
                       state: %{}
                     }
                   }
                 },
                 %Server{
                   cookies: %{
                     "initial_cookie_key" => :initial_cookie_value,
                     "cookie_key_5" => :cookie_value_5
                   },
                   __meta__: %Metadata{
                     cookie_ops: %{
                       "initial_cookie_key" => %Cookie{value: :initial_cookie_value},
                       "cookie_key_5" => %Cookie{value: :cookie_value_5}
                     }
                   }
                 }
               }
    end

    test "with component and server structs returned from init/3" do
      node = {:component, Module6, [{"cid", [text: "my_component"]}], []}

      assert render_dom(node, @env, @server) ==
               {
                 "<div>state_a = 1, state_b = 2</div>",
                 %{
                   "my_component" => %{
                     module: Module6,
                     struct: %Component{props: %{cid: "my_component"}, state: %{a: 1, b: 2}}
                   }
                 },
                 %Server{
                   cookies: %{
                     "initial_cookie_key" => :initial_cookie_value,
                     "cookie_key_6" => :cookie_value_6
                   },
                   __meta__: %Metadata{
                     cookie_ops: %{
                       "initial_cookie_key" => %Cookie{value: :initial_cookie_value},
                       "cookie_key_6" => %Cookie{value: :cookie_value_6}
                     }
                   }
                 }
               }
    end

    test "with unregistered var used" do
      node =
        {:component, Module18,
         [{"cid", [text: "my_component"]}, {"a", [text: "111"]}, {"c", [text: "333"]}], []}

      expected_msg =
        ~s'undefined var @c in the template of "#{inspect(Module18)}", ' <>
          "available vars: @a, @b, @cid"

      assert_raise Hologram.MisuseError, expected_msg, fn ->
        render_dom(node, @env, @server)
      end
    end

    test "raises when init/3 sets a status" do
      node = {:component, Module130, [{"cid", [text: "my_component"]}], []}

      assert_error Hologram.MisuseError,
                   "Hologram.Test.Fixtures.Template.Renderer.Module130 set the response status to 404 in init/3, but a component or layout is rendered as part of a page, so it can't end the request. Set the status in the page's init/3 or in its middleware.",
                   fn -> render_dom(node, @env, @server) end
    end

    test "raises when a nested component's init/3 sets a status" do
      node = {:component, Module131, [{"cid", [text: "my_component"]}], []}

      assert_error Hologram.MisuseError,
                   "Hologram.Test.Fixtures.Template.Renderer.Module130 set the response status to 404 in init/3, but a component or layout is rendered as part of a page, so it can't end the request. Set the status in the page's init/3 or in its middleware.",
                   fn -> render_dom(node, @env, @server) end
    end

    test "raises when init/3 puts a page and returns only the component struct" do
      node = {:component, Module221, [{"cid", [text: "my_component"]}], []}

      assert_error Hologram.MisuseError,
                   "Hologram.Test.Fixtures.Template.Renderer.Module221 called put_page in init/3, but the browser could open that page only after showing the one being rendered. To open another page instead, use put_redirect in the page's init/3 or in middleware. To show this page first, put an action that calls put_page.",
                   fn -> render_dom(node, @env, @server) end
    end

    test "raises when init/3 puts a page with params and returns a tuple" do
      node = {:component, Module222, [{"cid", [text: "my_component"]}], []}

      assert_error Hologram.MisuseError,
                   "Hologram.Test.Fixtures.Template.Renderer.Module222 called put_page in init/3, but the browser could open that page only after showing the one being rendered. To open another page instead, use put_redirect in the page's init/3 or in middleware. To show this page first, put an action that calls put_page.",
                   fn -> render_dom(node, @env, @server) end
    end

    test "framework sets server.cid to the component's cid during init/3" do
      node = {:component, Module79, [{"cid", [text: "my_component"]}], []}

      {_html, registry, _server} = render_dom(node, @env, @server)

      assert registry["my_component"].struct.state.observed_cid == "my_component"
    end
  end

  describe "default slot" do
    test "with single node" do
      node = {:component, Module8, [], [text: "123"]}
      assert render_dom(node, @env, @server) == {"abc123xyz", %{}, @server}
    end

    # Slot content belongs to the template that wrote it, not to the one holding the <slot />, so a
    # prop error in it must name the writer. The page/layout pair is the same case: a page's whole
    # template is its layout's slot content.
    test "a prop error in slot content names the template that wrote it" do
      node = {:component, Module8, [], [{:component, Module89, [], []}]}
      env = %Renderer.Env{parent_module: Module64}

      expected_msg =
        ~s/component "Hologram.Test.Fixtures.Template.Renderer.Module89" is missing required prop "aaa", / <>
          ~s/rendered from "Hologram.Test.Fixtures.Template.Renderer.Module64"/

      assert_raise Hologram.PropError, expected_msg, fn ->
        render_dom(node, env, @server)
      end
    end

    # A template that puts its own <slot /> inside a component usage passes the content on, and the
    # content is still the writer's, however many templates pass it on.
    test "a prop error in slot content passed on through a nested slot names the template that wrote it" do
      for passing_module <- [Module114, Module115] do
        node = {:component, passing_module, [], [{:component, Module89, [], []}]}
        env = %Renderer.Env{parent_module: Module64}

        expected_msg =
          ~s/component "Hologram.Test.Fixtures.Template.Renderer.Module89" is missing required prop "aaa", / <>
            ~s/rendered from "Hologram.Test.Fixtures.Template.Renderer.Module64"/

        assert_raise Hologram.PropError, expected_msg, fn ->
          render_dom(node, env, @server)
        end
      end
    end

    test "slot content passed on through a nested slot renders in its place" do
      node = {:component, Module115, [], [text: "123"]}
      assert render_tree(node, @env, @server) == {[text: "abc123xyz"], %{}, @server}
    end

    test "slot content passed on through two slots of a nested usage renders in both" do
      node = {:component, Module117, [], [text: "123"]}
      assert render_tree(node, @env, @server) == {[text: "abc123123xyz"], %{}, @server}
    end

    test "with multiple nodes" do
      node = {:component, Module8, [], [text: "123", expression: {456}]}
      assert render_dom(node, @env, @server) == {"abc123456xyz", %{}, @server}
    end

    test "nested components with slots, no slot tag in the top component template, not using vars" do
      node = {:component, Module8, [], [{:component, Module9, [], [text: "789"]}]}
      assert render_dom(node, @env, @server) == {"abcdef789uvwxyz", %{}, @server}
    end

    test "nested components with slots, no slot tag in the top component template, using vars" do
      node = {:component, Module10, [{"cid", [text: "component_10"]}], []}

      assert render_dom(node, @env, @server) ==
               {"10,11,10,12,10",
                %{
                  "component_10" => %{
                    module: Module10,
                    struct: %Component{props: %{cid: "component_10"}, state: %{a: 10}}
                  },
                  "component_11" => %{
                    module: Module11,
                    struct: %Component{props: %{cid: "component_11"}, state: %{a: 11}}
                  },
                  "component_12" => %{
                    module: Module12,
                    struct: %Component{props: %{cid: "component_12"}, state: %{a: 12}}
                  }
                },
                %Server{
                  cookies: %{
                    "initial_cookie_key" => :initial_cookie_value,
                    "cookie_key_10" => :cookie_value_10,
                    "cookie_key_11" => :cookie_value_11,
                    "cookie_key_12" => :cookie_value_12
                  },
                  __meta__: %Metadata{
                    cookie_ops: %{
                      "initial_cookie_key" => %Cookie{value: :initial_cookie_value},
                      "cookie_key_10" => %Cookie{value: :cookie_value_10},
                      "cookie_key_11" => %Cookie{value: :cookie_value_11},
                      "cookie_key_12" => %Cookie{value: :cookie_value_12}
                    }
                  }
                }}
    end

    test "nested components with slots, slot tag in the top component template, not using vars" do
      node = {:component, Module31, [], [text: "abc"]}

      assert render_dom(node, @env, @server) ==
               {"31a,32a,31b,33a,31c,abc,31x,33z,31y,32z,31z", %{}, @server}
    end

    test "nested components with slots, slot tag in the top component template, using vars" do
      node =
        {:component, Module34, [{"cid", [text: "component_34"]}, {"a", [text: "34a_prop"]}],
         [text: "abc"]}

      assert render_dom(node, @env, @server) ==
               {"34a_prop,35a_prop,34b_state,36a_prop,34c_state,abc,34x_state,36z_state,34y_state,35z_state,34z_state",
                %{
                  "component_34" => %{
                    module: Module34,
                    struct: %Component{
                      props: %{a: "34a_prop", cid: "component_34"},
                      state: %{
                        b: "34b_state",
                        c: "34c_state",
                        x: "34x_state",
                        y: "34y_state",
                        z: "34z_state"
                      }
                    }
                  },
                  "component_35" => %{
                    module: Module35,
                    struct: %Component{
                      props: %{a: "35a_prop", cid: "component_35"},
                      state: %{z: "35z_state"}
                    }
                  },
                  "component_36" => %{
                    module: Module36,
                    struct: %Component{
                      props: %{a: "36a_prop", cid: "component_36"},
                      state: %{z: "36z_state"}
                    }
                  }
                },
                %Server{
                  cookies: %{
                    "initial_cookie_key" => :initial_cookie_value,
                    "cookie_key_34" => :cookie_value_34,
                    "cookie_key_35" => :cookie_value_35,
                    "cookie_key_36" => :cookie_value_36
                  },
                  __meta__: %Metadata{
                    cookie_ops: %{
                      "initial_cookie_key" => %Cookie{value: :initial_cookie_value},
                      "cookie_key_34" => %Cookie{value: :cookie_value_34},
                      "cookie_key_35" => %Cookie{value: :cookie_value_35},
                      "cookie_key_36" => %Cookie{value: :cookie_value_36}
                    }
                  }
                }}
    end

    test "with nested nil node resulting from if block" do
      node = {:component, Module67, [], []}

      {html, component_registry, server_struct} = render_dom(node, @env, @server)

      assert normalize_newlines(html) == "\n  \n"

      assert component_registry == %{}
      assert server_struct == @server
    end
  end

  describe "dynamic tag node, element branch" do
    test "without attributes or children" do
      # <{"div"}></{"div"}>
      node = {:dynamic_tag, {"div"}, [], []}

      assert render_dom(node, @env, @server) == {"<div></div>", %{}, @server}
    end

    test "with attributes" do
      node =
        {:dynamic_tag, {"div"},
         [
           {"attr_1", [text: "aaa"]},
           {"attr_2", [expression: {123}]},
           {"attr_3", [text: "ccc", expression: {987}, text: "eee"]}
         ], []}

      assert render_dom(node, @env, @server) ==
               {~s(<div attr_1="aaa" attr_2="123" attr_3="ccc987eee"></div>), %{}, @server}
    end

    test "with children" do
      node = {:dynamic_tag, {"div"}, [], [{:element, "span", [], [text: "abc"]}, {:text, "xyz"}]}

      assert render_dom(node, @env, @server) == {"<div><span>abc</span>xyz</div>", %{}, @server}
    end

    test "void element" do
      node = {:dynamic_tag, {"img"}, [{"attr_1", [text: "aaa"]}], []}

      assert render_dom(node, @env, @server) == {~s(<img attr_1="aaa" />), %{}, @server}
    end

    test "custom element" do
      node = {:dynamic_tag, {"my-widget"}, [], [{:text, "abc"}]}

      assert render_dom(node, @env, @server) == {"<my-widget>abc</my-widget>", %{}, @server}
    end

    test "named slot, window or document, with children" do
      for tag_name <- ["slot", "window", "document"] do
        # <{"slot"}><span>abc</span></{"slot"}>
        node = {:dynamic_tag, {tag_name}, [], [{:element, "span", [], [text: "abc"]}]}

        assert render_dom(node, @env, @server) ==
                 {"<#{tag_name}><span>abc</span></#{tag_name}>", %{}, @server}
      end
    end

    test "named slot, without children" do
      # <{"slot"}></{"slot"}>
      node = {:dynamic_tag, {"slot"}, [], []}
      env = %Renderer.Env{@env | slots: [default: [text: "abc"]]}

      assert render_dom(node, env, @server) == {"abc", %{}, @server}
    end

    test "named window or document, without children" do
      for tag_name <- ["window", "document"] do
        # <{"window"}></{"window"}>
        node = {:dynamic_tag, {tag_name}, [], []}

        assert render_tree(node, @env, @server) == {nil, %{}, @server}
      end
    end

    test "filters out attributes that specify event handlers (starting with '$' character)" do
      node =
        {:dynamic_tag, {"div"},
         [
           {"attr_1", [text: "aaa"]},
           {"$attr_2", [text: "bbb"]},
           {"$attr_3", [text: "ccc"], ["mod_1"]}
         ], []}

      assert render_dom(node, @env, @server) == {~s(<div attr_1="aaa"></div>), %{}, @server}
    end

    test "cid attribute is rendered as a plain HTML attribute" do
      node = {:dynamic_tag, {"div"}, [{"cid", [text: "my_component"]}], []}

      assert render_dom(node, @env, @server) ==
               {~s(<div cid="my_component"></div>), %{}, @server}
    end

    test "with spread" do
      # <{"div"} ...{%{id: "my_id", class: "my_class"}}></{"div"}>
      node = {:dynamic_tag, {"div"}, [{:spread, {%{id: "my_id", class: "my_class"}}}], []}

      assert render_dom(node, @env, @server) ==
               {~s(<div class="my_class" id="my_id"></div>), %{}, @server}
    end

    test "with nested stateful component" do
      node =
        {:dynamic_tag, {"div"}, [], [{:component, Module3, [{"cid", [text: "component_3"]}], []}]}

      {html, component_registry, _server_struct} = render_dom(node, @env, @server)

      assert html == "<div><div>state_a = 1, state_b = 2</div></div>"

      assert component_registry == %{
               "component_3" => %{
                 module: Module3,
                 struct: %Component{props: %{cid: "component_3"}, state: %{a: 1, b: 2}}
               }
             }
    end

    test "tag name with uppercase chars" do
      # <{"DIV"}></{"DIV"}>
      node = {:dynamic_tag, {"DIV"}, [], []}

      assert_error Hologram.MisuseError,
                   "<DIV> rendered by a template has to be written <div> in HTML",
                   fn -> render_dom(node, @env, @server) end
    end

    test "tag name with mixed case chars" do
      # <{"dIV"}></{"dIV"}>
      node = {:dynamic_tag, {"dIV"}, [], []}

      assert_error Hologram.MisuseError,
                   "<dIV> rendered by a template has to be written <div> in HTML",
                   fn -> render_dom(node, @env, @server) end
    end

    test "SVG tag name spelled the way the parser spells it, inside SVG" do
      # <svg><{"linearGradient"}></{"linearGradient"}></svg>
      node = {:element, "svg", [], [{:dynamic_tag, {"linearGradient"}, [], []}]}

      assert render_dom(node, @env, @server) ==
               {"<svg><linearGradient></linearGradient></svg>", %{}, @server}
    end

    test "SVG tag name that lost its case, inside SVG" do
      # <svg><{"lineargradient"}></{"lineargradient"}></svg>
      node = {:element, "svg", [], [{:dynamic_tag, {"lineargradient"}, [], []}]}

      assert_error Hologram.MisuseError,
                   "<lineargradient> rendered by a template has to be written <linearGradient> in SVG",
                   fn -> render_dom(node, @env, @server) end
    end

    test "SVG tag name spelled the way the parser spells it in SVG, outside SVG" do
      # <{"linearGradient"}></{"linearGradient"}>
      node = {:dynamic_tag, {"linearGradient"}, [], []}

      assert_error Hologram.MisuseError,
                   "<linearGradient> rendered by a template has to be written <lineargradient> in HTML",
                   fn -> render_dom(node, @env, @server) end
    end

    test "attribute name with uppercase chars" do
      # <{"div"} tabIndex="1"></{"div"}>
      node = {:dynamic_tag, {"div"}, [{"tabIndex", [text: "1"]}], []}

      assert_error Hologram.MisuseError,
                   "the tabIndex attribute on the <div> rendered by a template has to be written tabindex in HTML",
                   fn -> render_dom(node, @env, @server) end
    end

    test "recorded prop reads change nothing" do
      node =
        {:dynamic_tag, {"div"},
         [
           {"title", [expression: {123}], [:x]},
           {:spread, {%{lang: "aaa"}}, :all},
           {"$click", [text: "my_action"], [debounce: 300]}
         ], []}

      assert render_dom(node, @env, @server) ==
               {~s(<div title="123" lang="aaa"></div>), %{}, @server}
    end
  end

  describe "dynamic tag node, line break right after the start tag" do
    for tag_name <- ["listing", "pre", "textarea"] do
      test "#{tag_name}, dropped from the text" do
        # <{"pre"}>\nx</{"pre"}>
        for line_break <- ["\n", "\r\n", "\r"] do
          assert rendered_children(unquote(tag_name), text: line_break <> "x") == [text: "x"]
        end
      end
    end

    test "only the first one is dropped" do
      assert rendered_children("pre", text: "\n\nx\n") == [text: "\nx\n"]
      assert rendered_children("pre", text: "\r\n\r\nx") == [text: "\r\nx"]
      assert rendered_children("pre", text: "\n", text: "\nx") == [text: "\nx"]
    end

    test "text that is only a line break leaves no node" do
      # <{"pre"}>\n</{"pre"}>
      assert rendered_children("pre", text: "\n") == []

      # <{"pre"}>\n{"\nx"}</{"pre"}>
      assert rendered_children("pre", text: "\n", expression: {"\nx"}) == [text: "\nx"]
    end

    test "no children" do
      # <{"pre"}></{"pre"}>
      assert rendered_children("pre", []) == []
    end

    test "kept in a value" do
      # <{"pre"}>{"\nx"}</{"pre"}>
      assert rendered_children("pre", expression: {"\nx"}) == [text: "\nx"]
    end

    test "kept after other content" do
      # <{"pre"}> \nx</{"pre"}>
      assert rendered_children("pre", text: " \nx") == [text: " \nx"]

      # <{"pre"}>{%if false}{/if}\nx</{"pre"}>
      assert rendered_children("pre", [nil, {:text, "\nx"}]) == [text: "\nx"]
    end

    test "kept in an element other than pre, textarea and listing" do
      # <{"div"}>\nx</{"div"}>
      assert rendered_children("div", text: "\nx") == [text: "\nx"]
    end

    test "kept in textarea in SVG" do
      # <svg><{"textarea"}>\nx</{"textarea"}></svg>
      node = {:element, "svg", [], [{:dynamic_tag, {"textarea"}, [], [text: "\nx"]}]}

      assert {{:element, "svg", [], [{:element, "textarea", [], [text: "\nx"]}]}, %{}, @server} =
               render_tree(node, @env, @server)
    end

    test "dropped when the elements it sits in aren't known" do
      # <hologram-fill><{"pre"}>\nx</{"pre"}></hologram-fill>
      env = %{@env | ancestors: nil}
      node = {:dynamic_tag, {"pre"}, [], [text: "\nx"]}

      assert {{:element, "pre", [], [text: "x"]}, %{}, @server} =
               render_tree(node, env, @server)
    end

    # The name isn't known when the template compiles, so these three differ from a static tag.

    test "an if block's text loses it in slot content, and keeps it elsewhere" do
      # <{"pre"}>{%if true}\nx{/if}</{"pre"}>
      node = {:dynamic_tag, {"pre"}, [], [[text: "\nx"]]}

      assert {{:element, "pre", [], [text: "\nx"]}, %{}, @server} =
               render_tree(node, @env, @server)

      # <Module8><{"pre"}>{%if true}\nx{/if}</{"pre"}></Module8>
      assert render_dom({:component, Module8, [], [node]}, @env, @server) ==
               {"abc<pre>x</pre>xyz", %{}, @server}
    end

    test "text after an empty block loses it in slot content, and keeps it elsewhere" do
      # <{"pre"}>{%for item <- []}{item}{/for}\nx</{"pre"}>
      node = {:dynamic_tag, {"pre"}, [], [[], {:text, "\nx"}]}

      assert {{:element, "pre", [], [text: "\nx"]}, %{}, @server} =
               render_tree(node, @env, @server)

      # <Module8><{"pre"}>{%for item <- []}{item}{/for}\nx</{"pre"}></Module8>
      assert render_dom({:component, Module8, [], [node]}, @env, @server) ==
               {"abc<pre>x</pre>xyz", %{}, @server}
    end

    test "an encoded carriage return is dropped, since the compiled template holds it decoded" do
      # <{"pre"}>&#13;x</{"pre"}>
      assert rendered_children("pre", text: "\rx") == [text: "x"]
    end

    defp rendered_children(tag_name, children_dom) do
      node = {:dynamic_tag, {tag_name}, [], children_dom}

      assert {{:element, ^tag_name, [], children}, %{}, @server} =
               render_tree(node, @env, @server)

      children
    end
  end

  describe "dynamic tag node, component branch" do
    test "stateless component without props" do
      # <{Module1} />
      node = {:dynamic_tag, {Module1}, [], []}

      assert render_dom(node, @env, @server) == {"<div>abc</div>", %{}, @server}
    end

    test "stateless component with props" do
      node =
        {:dynamic_tag, {Module2},
         [
           {"a", [text: "ddd"]},
           {"b", [expression: {222}]},
           {"c", [text: "fff", expression: {333}, text: "hhh"]}
         ], []}

      assert render_dom(node, @env, @server) ==
               {"<div>prop_a = ddd, prop_b = 222, prop_c = fff333hhh</div>", %{}, @server}
    end

    test "stateful component" do
      node = {:dynamic_tag, {Module3}, [{"cid", [text: "my_component"]}], []}

      assert render_dom(node, @env, @server) ==
               {"<div>state_a = 1, state_b = 2</div>",
                %{
                  "my_component" => %{
                    module: Module3,
                    struct: %Component{props: %{cid: "my_component"}, state: %{a: 1, b: 2}}
                  }
                },
                %Server{
                  cookies: %{
                    "initial_cookie_key" => :initial_cookie_value,
                    "cookie_key_3" => :cookie_value_3
                  },
                  __meta__: %Metadata{
                    cookie_ops: %{
                      "initial_cookie_key" => %Cookie{value: :initial_cookie_value},
                      "cookie_key_3" => %Cookie{value: :cookie_value_3}
                    }
                  }
                }}
    end

    test "undeclared props are dropped" do
      node = {:dynamic_tag, {Module1}, [{"my_undeclared_prop", [text: "my_value"]}], []}

      assert render_dom(node, @env, @server) == {"<div>abc</div>", %{}, @server}
    end

    test "event attributes are not passed as props" do
      node = {:dynamic_tag, {Module2}, [{"$click", [text: "my_action"]}], []}

      expected_msg =
        ~s'undefined var @a in the template of "#{inspect(Module2)}", no vars are available'

      assert_raise Hologram.MisuseError, expected_msg, fn ->
        render_dom(node, @env, @server)
      end
    end

    test "with slot content" do
      node = {:dynamic_tag, {Module8}, [], [text: "123"]}

      assert render_dom(node, @env, @server) == {"abc123xyz", %{}, @server}
    end

    test "with prop spread" do
      node = {:dynamic_tag, {Module2}, [{:spread, {%{a: "ddd", b: 222, c: "fff"}}}], []}

      assert render_dom(node, @env, @server) ==
               {"<div>prop_a = ddd, prop_b = 222, prop_c = fff</div>", %{}, @server}
    end

    test "recorded prop reads change nothing" do
      node =
        {:dynamic_tag, {Module2},
         [
           {"a", [text: "ddd"]},
           {"b", [expression: {222}], [:x]},
           {:spread, {%{c: "ccc"}}, :all}
         ], []}

      assert render_dom(node, @env, @server) ==
               {"<div>prop_a = ddd, prop_b = 222, prop_c = ccc</div>", %{}, @server}
    end
  end

  describe "dynamic tag node, slots" do
    test "slot content is expanded through dynamic tag children" do
      node = {:component, Module87, [], [text: "abc"]}

      assert render_dom(node, @env, @server) ==
               {"87a,32a,87b,<div>abc</div>,87x,32z,87z", %{}, @server}
    end
  end

  describe "dynamic tag node, invalid tag name value" do
    test "non-component atom" do
      node = {:dynamic_tag, {:div}, [], []}

      expected_msg =
        "dynamic tag expression must evaluate to a component module or an HTML tag name string, got: :div, which is not a component module"

      assert_raise ArgumentError, expected_msg, fn ->
        render_dom(node, @env, @server)
      end
    end

    test "page module" do
      node = {:dynamic_tag, {Module14}, [], []}

      expected_msg =
        "dynamic tag expression must evaluate to a component module or an HTML tag name string, got: Hologram.Test.Fixtures.Template.Renderer.Module14, which is not a component module"

      assert_raise ArgumentError, expected_msg, fn ->
        render_dom(node, @env, @server)
      end
    end

    test "nil" do
      node = {:dynamic_tag, {nil}, [], []}

      expected_msg =
        "dynamic tag expression must evaluate to a component module or an HTML tag name string, got: nil, which is not a component module"

      assert_raise ArgumentError, expected_msg, fn ->
        render_dom(node, @env, @server)
      end
    end

    test "integer" do
      node = {:dynamic_tag, {123}, [], []}

      expected_msg =
        "dynamic tag expression must evaluate to a component module or an HTML tag name string, got: 123"

      assert_raise ArgumentError, expected_msg, fn ->
        render_dom(node, @env, @server)
      end
    end

    test "non-binary bitstring" do
      node = {:dynamic_tag, {<<3::2>>}, [], []}

      expected_msg =
        "dynamic tag expression must evaluate to a component module or an HTML tag name string, got: <<3::size(2)>>"

      assert_raise ArgumentError, expected_msg, fn ->
        render_dom(node, @env, @server)
      end
    end

    test "map" do
      node = {:dynamic_tag, {%{a: 1}}, [], []}

      expected_msg =
        "dynamic tag expression must evaluate to a component module or an HTML tag name string, got: %{a: 1}"

      assert_raise ArgumentError, expected_msg, fn ->
        render_dom(node, @env, @server)
      end
    end
  end

  describe "window node" do
    test "renders no markup" do
      node = {:element, "window", [{"$key_down", [text: "my_action"]}], []}

      assert render_dom(node, @env, @server) == {"", %{}, @server}
    end
  end

  describe "document node" do
    test "renders no markup" do
      node = {:element, "document", [{"$key_down", [text: "my_action"]}], []}

      assert render_dom(node, @env, @server) == {"", %{}, @server}
    end
  end

  describe "render_tree/3, $data_transfer" do
    test "leaves no attribute in the tree" do
      # <div $drop="dropped" $data_transfer={drop_effect: :move}></div>
      node = data_transfer_element(drop_effect: :move)

      assert render_tree(node, @env, @server) == {{:element, "div", [], []}, %{}, @server}
    end

    test "takes a map" do
      # <div $drop="dropped" $data_transfer={%{drop_effect: :copy}}></div>
      node = data_transfer_element(%{drop_effect: :copy})

      assert render_tree(node, @env, @server) == {{:element, "div", [], []}, %{}, @server}
    end

    test "takes a drop effect on a disabled drop target" do
      # <div $drop={nil} $data_transfer={drop_effect: :move}></div>
      node =
        {:element, "div",
         [
           {"$drop", [expression: {nil}]},
           {"$data_transfer", [expression: {[drop_effect: :move]}]}
         ], []}

      assert render_tree(node, @env, @server) == {{:element, "div", [], []}, %{}, @server}
    end

    test "takes a drop effect on a drop target whose $drop binding has modifiers" do
      # <div $drop.once="dropped" $data_transfer={drop_effect: :move}></div>
      node =
        {:element, "div",
         [
           {"$drop", [text: "dropped"], %{once: true}},
           {"$data_transfer", [expression: {[drop_effect: :move]}]}
         ], []}

      assert render_tree(node, @env, @server) == {{:element, "div", [], []}, %{}, @server}
    end

    test "takes drag data" do
      # <div $data_transfer={data: %{"text/plain" => "Buy milk", "text/uri-list" => nil}}></div>
      node =
        {:element, "div",
         [
           {"$data_transfer",
            [expression: {[data: %{"text/plain" => "Buy milk", "text/uri-list" => nil}]}]}
         ], []}

      assert render_tree(node, @env, @server) == {{:element, "div", [], []}, %{}, @server}
    end

    test "takes an allowed effect" do
      # <div $data_transfer={effects_allowed: :move}></div>
      node = {:element, "div", [{"$data_transfer", [expression: {[effects_allowed: :move]}]}], []}

      assert render_tree(node, @env, @server) == {{:element, "div", [], []}, %{}, @server}
    end

    test "takes a list of allowed effects" do
      # <div $data_transfer={effects_allowed: [:copy, :move]}></div>
      node =
        {:element, "div", [{"$data_transfer", [expression: {[effects_allowed: [:copy, :move]]}]}],
         []}

      assert render_tree(node, @env, @server) == {{:element, "div", [], []}, %{}, @server}
    end

    test "takes an empty list of allowed effects" do
      # <div $data_transfer={effects_allowed: []}></div>
      node = {:element, "div", [{"$data_transfer", [expression: {[effects_allowed: []]}]}], []}

      assert render_tree(node, @env, @server) == {{:element, "div", [], []}, %{}, @server}
    end

    test "takes a drag image" do
      # <div $data_transfer={image: %{ref: {:task_preview, 42}, x: 16, y: 8}}></div>
      node =
        {:element, "div",
         [{"$data_transfer", [expression: {[image: %{ref: {:task_preview, 42}, x: 16, y: 8}]}]}],
         []}

      assert render_tree(node, @env, @server) == {{:element, "div", [], []}, %{}, @server}
    end

    test "takes a drag image with no offsets" do
      # <div $data_transfer={image: %{ref: :task_preview}}></div>
      node =
        {:element, "div", [{"$data_transfer", [expression: {[image: %{ref: :task_preview}]}]}],
         []}

      assert render_tree(node, @env, @server) == {{:element, "div", [], []}, %{}, @server}
    end

    test "takes a drag image with a nil ref" do
      # <div $data_transfer={image: %{ref: nil}}></div>
      node = {:element, "div", [{"$data_transfer", [expression: {[image: %{ref: nil}]}]}], []}

      assert render_tree(node, @env, @server) == {{:element, "div", [], []}, %{}, @server}
    end

    test "raises for a value that is neither a keyword list nor a map" do
      assert_error Hologram.MisuseError,
                   "the $data_transfer attribute takes a keyword list or a map, got :move",
                   fn -> render_tree(data_transfer_element(:move), @env, @server) end
    end

    test "raises for a list that isn't a keyword list" do
      assert_error Hologram.MisuseError,
                   "the $data_transfer attribute takes a keyword list or a map, got [:move]",
                   fn -> render_tree(data_transfer_element([:move]), @env, @server) end
    end

    test "raises for a struct" do
      assert_error Hologram.MisuseError,
                   "the $data_transfer attribute takes a keyword list or a map, got ~D[2026-11-10]",
                   fn -> render_tree(data_transfer_element(~D[2026-11-10]), @env, @server) end
    end

    test "raises for an unknown key" do
      assert_error Hologram.MisuseError,
                   "the $data_transfer attribute takes the :data, :drop_effect, :effects_allowed and :image keys, got :effect",
                   fn -> render_tree(data_transfer_element(effect: :move), @env, @server) end
    end

    test "raises for a map key that isn't an atom" do
      assert_error Hologram.MisuseError,
                   ~s'the $data_transfer attribute takes the :data, :drop_effect, :effects_allowed and :image keys, got "drop_effect"',
                   fn ->
                     render_tree(data_transfer_element(%{"drop_effect" => :move}), @env, @server)
                   end
    end

    test "raises for a key given twice" do
      assert_error Hologram.MisuseError,
                   "the $data_transfer attribute takes each key once, but got the :drop_effect key twice",
                   fn ->
                     render_tree(
                       data_transfer_element(drop_effect: :move, drop_effect: :copy),
                       @env,
                       @server
                     )
                   end
    end

    test "raises for a key given twice before judging the entries" do
      assert_error Hologram.MisuseError,
                   "the $data_transfer attribute takes each key once, but got the :drop_effect key twice",
                   fn ->
                     render_tree(
                       data_transfer_element(drop_effect: :all, drop_effect: :move),
                       @env,
                       @server
                     )
                   end
    end

    test "judges a keyword list's entries in the order written" do
      assert_error Hologram.MisuseError,
                   "the $data_transfer attribute takes the :data, :drop_effect, :effects_allowed and :image keys, got :effect",
                   fn ->
                     render_tree(
                       data_transfer_element(effect: :move, drop_effect: :all),
                       @env,
                       @server
                     )
                   end
    end

    test "judges a map's entries in the order of their keys" do
      assert_error Hologram.MisuseError,
                   "the $data_transfer drop_effect takes :none, :copy, :move or :link, got :all",
                   fn ->
                     render_tree(
                       data_transfer_element(%{effect: :move, drop_effect: :all}),
                       @env,
                       @server
                     )
                   end
    end

    test "raises for a drop effect outside the drop effects" do
      assert_error Hologram.MisuseError,
                   "the $data_transfer drop_effect takes :none, :copy, :move or :link, got :all",
                   fn -> render_tree(data_transfer_element(drop_effect: :all), @env, @server) end
    end

    test "raises for a drop effect that isn't an atom" do
      assert_error Hologram.MisuseError,
                   ~s'the $data_transfer drop_effect takes :none, :copy, :move or :link, got "move"',
                   fn ->
                     render_tree(data_transfer_element(drop_effect: "move"), @env, @server)
                   end
    end

    test "raises for a drop effect on a tag with no $drop binding" do
      # <div $data_transfer={drop_effect: :move}></div>
      node = {:element, "div", [{"$data_transfer", [expression: {[drop_effect: :move]}]}], []}

      assert_error Hologram.MisuseError,
                   "the $data_transfer drop_effect goes on a tag with a $drop binding, which makes it a drop target",
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for a drop effect on a <window> tag with no $drop binding" do
      # <window $data_transfer={drop_effect: :move} />
      node = {:element, "window", [{"$data_transfer", [expression: {[drop_effect: :move]}]}], []}

      assert_error Hologram.MisuseError,
                   "the $data_transfer drop_effect goes on a tag with a $drop binding, which makes it a drop target",
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for a drop effect outside the drop effects on a <window> tag" do
      # <window $drop="dropped" $data_transfer={drop_effect: :all} />
      node =
        {:element, "window",
         [{"$drop", [text: "dropped"]}, {"$data_transfer", [expression: {[drop_effect: :all]}]}],
         []}

      assert_error Hologram.MisuseError,
                   "the $data_transfer drop_effect takes :none, :copy, :move or :link, got :all",
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for drag data that isn't a map" do
      node = {:element, "div", [{"$data_transfer", [expression: {[data: "Buy milk"]}]}], []}

      assert_error Hologram.MisuseError,
                   ~s'the $data_transfer data takes a map of drag data types to strings or nil, like %{"text/plain" => "Buy milk"}, got "Buy milk"',
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for drag data that is a struct" do
      node = {:element, "div", [{"$data_transfer", [expression: {[data: ~D[2026-11-10]]}]}], []}

      assert_error Hologram.MisuseError,
                   ~s'the $data_transfer data takes a map of drag data types to strings or nil, like %{"text/plain" => "Buy milk"}, got ~D[2026-11-10]',
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for drag data whose type isn't a string" do
      node =
        {:element, "div", [{"$data_transfer", [expression: {[data: %{text: "Buy milk"}]}]}], []}

      assert_error Hologram.MisuseError,
                   ~s'the $data_transfer data takes a map of drag data types to strings or nil, like %{"text/plain" => "Buy milk"}, got %{text: "Buy milk"}',
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for drag data whose value isn't a string or nil" do
      node =
        {:element, "div",
         [{"$data_transfer", [expression: {[data: %{"application/x-task" => 42}]}]}], []}

      assert_error Hologram.MisuseError,
                   ~s'the $data_transfer data takes a map of drag data types to strings or nil, like %{"text/plain" => "Buy milk"}, got %{"application/x-task" => 42}',
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for drag data whose type isn't valid UTF-8" do
      node =
        {:element, "div", [{"$data_transfer", [expression: {[data: %{<<255>> => "Buy milk"}]}]}],
         []}

      assert_error Hologram.MisuseError,
                   ~s'the $data_transfer data takes a map of drag data types to strings or nil, like %{"text/plain" => "Buy milk"}, got %{<<255>> => "Buy milk"}',
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for drag data whose value isn't valid UTF-8" do
      node =
        {:element, "div",
         [{"$data_transfer", [expression: {[data: %{"text/plain" => <<255>>}]}]}], []}

      assert_error Hologram.MisuseError,
                   ~s'the $data_transfer data takes a map of drag data types to strings or nil, like %{"text/plain" => "Buy milk"}, got %{"text/plain" => <<255>>}',
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for an allowed effect outside the effects" do
      node = {:element, "div", [{"$data_transfer", [expression: {[effects_allowed: :all]}]}], []}

      assert_error Hologram.MisuseError,
                   "the $data_transfer effects_allowed takes :copy, :move or :link, or a list of them, got :all",
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for a list of allowed effects holding one outside the effects" do
      node =
        {:element, "div", [{"$data_transfer", [expression: {[effects_allowed: [:move, :none]]}]}],
         []}

      assert_error Hologram.MisuseError,
                   "the $data_transfer effects_allowed takes :copy, :move or :link, or a list of them, got [:move, :none]",
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for an improper list of allowed effects" do
      node =
        {:element, "div",
         [{"$data_transfer", [expression: {[effects_allowed: [:move | :copy]]}]}], []}

      assert_error Hologram.MisuseError,
                   "the $data_transfer effects_allowed takes :copy, :move or :link, or a list of them, got [:move | :copy]",
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for drag data on a <document> tag before judging it" do
      node = {:element, "document", [{"$data_transfer", [expression: {[data: "Buy milk"]}]}], []}

      assert_error Hologram.MisuseError,
                   "the $data_transfer data goes on the element a drag starts from, so a <document> tag can't take it",
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for allowed effects on a <document> tag before judging them" do
      node =
        {:element, "document", [{"$data_transfer", [expression: {[effects_allowed: :all]}]}], []}

      assert_error Hologram.MisuseError,
                   "the $data_transfer effects_allowed goes on the element a drag starts from, so a <document> tag can't take it",
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for drag data on a <window> tag before judging it" do
      node = {:element, "window", [{"$data_transfer", [expression: {[data: "Buy milk"]}]}], []}

      assert_error Hologram.MisuseError,
                   "the $data_transfer data goes on the element a drag starts from, so a <window> tag can't take it",
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for allowed effects on a <window> tag before judging them" do
      node =
        {:element, "window", [{"$data_transfer", [expression: {[effects_allowed: :all]}]}], []}

      assert_error Hologram.MisuseError,
                   "the $data_transfer effects_allowed goes on the element a drag starts from, so a <window> tag can't take it",
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for a drag image that isn't a map" do
      node = {:element, "div", [{"$data_transfer", [expression: {[image: :task_preview]}]}], []}

      assert_error Hologram.MisuseError,
                   ~s'the $data_transfer image takes a map with a ref and optional integer x and y offsets, like %{ref: :task_preview, x: 16, y: 16}, got :task_preview',
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for a drag image with no ref" do
      node = {:element, "div", [{"$data_transfer", [expression: {[image: %{x: 16}]}]}], []}

      assert_error Hologram.MisuseError,
                   ~s'the $data_transfer image takes a map with a ref and optional integer x and y offsets, like %{ref: :task_preview, x: 16, y: 16}, got %{x: 16}',
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for a drag image with a key it doesn't take" do
      node =
        {:element, "div",
         [{"$data_transfer", [expression: {[image: %{ref: :task_preview, width: 16}]}]}], []}

      assert_error Hologram.MisuseError,
                   ~s'the $data_transfer image takes a map with a ref and optional integer x and y offsets, like %{ref: :task_preview, x: 16, y: 16}, got %{ref: :task_preview, width: 16}',
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for a drag image offset that isn't an integer" do
      node =
        {:element, "div",
         [{"$data_transfer", [expression: {[image: %{ref: :task_preview, x: 16.5}]}]}], []}

      assert_error Hologram.MisuseError,
                   ~s'the $data_transfer image takes a map with a ref and optional integer x and y offsets, like %{ref: :task_preview, x: 16, y: 16}, got %{ref: :task_preview, x: 16.5}',
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for a drag image ref that isn't an identifier" do
      node =
        {:element, "div", [{"$data_transfer", [expression: {[image: %{ref: "task_preview"}]}]}],
         []}

      assert_error Hologram.MisuseError,
                   ~s'the $data_transfer image takes a map with a ref and optional integer x and y offsets, like %{ref: :task_preview, x: 16, y: 16}, got %{ref: "task_preview"}',
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for a drag image that is a struct" do
      node = {:element, "div", [{"$data_transfer", [expression: {[image: ~D[2026-11-10]]}]}], []}

      assert_error Hologram.MisuseError,
                   ~s'the $data_transfer image takes a map with a ref and optional integer x and y offsets, like %{ref: :task_preview, x: 16, y: 16}, got ~D[2026-11-10]',
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for a drag image on a <document> tag" do
      node =
        {:element, "document",
         [{"$data_transfer", [expression: {[image: %{ref: :task_preview}]}]}], []}

      assert_error Hologram.MisuseError,
                   "the $data_transfer image goes on the element a drag starts from, so a <document> tag can't take it",
                   fn -> render_tree(node, @env, @server) end
    end

    test "raises for a drag image on a <window> tag" do
      node =
        {:element, "window", [{"$data_transfer", [expression: {[image: %{ref: :task_preview}]}]}],
         []}

      assert_error Hologram.MisuseError,
                   "the $data_transfer image goes on the element a drag starts from, so a <window> tag can't take it",
                   fn -> render_tree(node, @env, @server) end
    end
  end

  describe "render_tree/3, refs" do
    test "an element's ref leaves no attribute in the tree" do
      assert render_tree(ref_element(:search), @env, @server) ==
               {{:element, "div", [], []}, %{}, @server}
    end

    test "a ref of several parts leaves no attribute in the tree" do
      # <div $ref={:message, 42}></div>
      node = {:element, "div", [{"$ref", [expression: {:message, 42}]}], []}

      assert render_tree(node, @env, @server) == {{:element, "div", [], []}, %{}, @server}
    end
  end

  describe "render_dom/3, refs" do
    test "raises for a value that isn't an identifier" do
      assert_error Hologram.MisuseError,
                   ~s/$ref takes an identifier, like :search or {:message, 42}, got: "search"/,
                   fn -> render_dom(ref_element("search"), @env, @server) end
    end

    test "raises for a value that isn't an identifier, with the reason" do
      assert_error Hologram.MisuseError,
                   "$ref takes an identifier, like :search or {:message, 42}, got: {:message, nil} - nil, true and false can't be in an identifier",
                   fn -> render_dom(ref_element({:message, nil}), @env, @server) end
    end

    test "raises for an Elixir reference, with a hint" do
      ref = make_ref()

      assert_error Hologram.MisuseError,
                   "$ref takes an identifier, like :search or {:message, 42}, got: #{inspect(ref)} - an element ref is an identifier, not an Elixir reference",
                   fn -> render_dom(ref_element(ref), @env, @server) end
    end

    test "raises for a built-in ref" do
      for {ref, name} <- [window: "window", document: "document"] do
        assert_error Hologram.MisuseError,
                     ":#{name} is a built-in ref, so a template can't name an element with it - JS.element(:#{name}) returns the #{name}",
                     fn -> render_dom(ref_element(ref), @env, @server) end
      end
    end

    test "raises for a ref on the component a dynamic tag renders" do
      node = {:dynamic_tag, {Module1}, [{"$ref", [expression: {:search}]}], []}

      assert_error Hologram.MisuseError,
                   "$ref can't go on the Hologram.Test.Fixtures.Template.Renderer.Module1 component a dynamic tag renders - " <>
                     "a component renders no element of its own, so put $ref on an element in its template " <>
                     "and pass the ref as a prop, like input_ref={:search}",
                   fn -> render_dom(node, @env, @server) end
    end

    test "raises for a ref on a tag a dynamic tag renders that the build keeps refs off" do
      messages = %{
        "window" =>
          "$ref can't go on a <window> tag, which renders no element - JS.element(:window) returns the window",
        "document" =>
          "$ref can't go on a <document> tag, which renders no element - JS.element(:document) returns the document",
        "slot" =>
          "$ref can't go on a <slot> tag, which renders no element of its own - put it on an element in the slot content",
        "html" =>
          "$ref can't go on the <html> tag - JS.element(:document) returns the document, whose documentElement is the <html> element"
      }

      for {tag_name, message} <- messages do
        node = {:dynamic_tag, {tag_name}, [{"$ref", [expression: {:root}]}], []}

        assert_error Hologram.MisuseError, message, fn -> render_dom(node, @env, @server) end
      end
    end

    test "a ref on the element a dynamic tag renders" do
      node = {:dynamic_tag, {"div"}, [{"$ref", [expression: {:search}]}], []}

      assert render_dom(node, @env, @server) == {"<div></div>", %{}, @server}
    end

    test "a ref on a slot, window or document tag a dynamic tag renders with children" do
      for tag_name <- ["slot", "window", "document"] do
        node = {:dynamic_tag, {tag_name}, [{"$ref", [expression: {:root}]}], [text: "abc"]}

        assert render_dom(node, @env, @server) ==
                 {"<#{tag_name}>abc</#{tag_name}>", %{}, @server}
      end
    end

    test "raises for two elements of one template under one ref" do
      env = %Renderer.Env{parent_module: Module64}

      assert_error Hologram.MisuseError,
                   ~s/two elements are rendered under the ref :search, both from "Hologram.Test.Fixtures.Template.Renderer.Module64" - / <>
                     "a ref names one element, so give each element a ref of its own, like {:search, item.id} for the items of a loop",
                   fn ->
                     render_dom([ref_element(:search), ref_element(:search)], env, @server)
                   end
    end

    test "raises for elements of two components under one ref" do
      nodes = [
        {:component, Module118, [{"ref", [expression: {:search}]}], []},
        {:component, Module119, [{"ref", [expression: {:search}]}], []}
      ]

      assert_error Hologram.MisuseError,
                   ~s/two elements are rendered under the ref :search, / <>
                     ~s/one from "Hologram.Test.Fixtures.Template.Renderer.Module118" / <>
                     ~s/and one from "Hologram.Test.Fixtures.Template.Renderer.Module119" - / <>
                     "a ref names one element, so give each element a ref of its own, like {:search, item.id} for the items of a loop",
                   fn -> render_dom(nodes, @env, @server) end
    end

    test "names slot content after the template that supplied it" do
      node = {:component, Module118, [{"ref", [expression: {:search}]}], [ref_element(:search)]}
      env = %Renderer.Env{parent_module: Module64}

      assert_error Hologram.MisuseError,
                   ~s/two elements are rendered under the ref :search, / <>
                     ~s/one from "Hologram.Test.Fixtures.Template.Renderer.Module118" / <>
                     ~s/and one from "Hologram.Test.Fixtures.Template.Renderer.Module64" - / <>
                     "a ref names one element, so give each element a ref of its own, like {:search, item.id} for the items of a loop",
                   fn -> render_dom(node, env, @server) end
    end

    test "names an element before the elements inside it" do
      node =
        ref_element(:search, [{:component, Module119, [{"ref", [expression: {:search}]}], []}])

      env = %Renderer.Env{parent_module: Module64}

      assert_error Hologram.MisuseError,
                   ~s/two elements are rendered under the ref :search, / <>
                     ~s/one from "Hologram.Test.Fixtures.Template.Renderer.Module64" / <>
                     ~s/and one from "Hologram.Test.Fixtures.Template.Renderer.Module119" - / <>
                     "a ref names one element, so give each element a ref of its own, like {:search, item.id} for the items of a loop",
                   fn -> render_dom(node, env, @server) end
    end

    test "elements under refs that differ in their keys" do
      nodes = [ref_element({:item, 1}), ref_element({:item, 2}), ref_element(:item)]

      assert render_dom(nodes, @env, @server) ==
               {"<div></div><div></div><div></div>", %{}, @server}
    end

    test "a ref of several parts names the same ref as the tuple it makes" do
      # <div $ref={:message, 42}></div>
      several_parts = {:element, "div", [{"$ref", [expression: {:message, 42}]}], []}

      assert_error Hologram.MisuseError,
                   "two elements are rendered under the ref {:message, 42} - " <>
                     "a ref names one element, so give each element a ref of its own, like {:message, 42, item.id} for the items of a loop",
                   fn ->
                     render_dom([several_parts, ref_element({:message, 42})], @env, @server)
                   end
    end

    test "the items of a loop and the branches of an if block render under refs of their own" do
      node =
        {:component, Module121,
         [{"items", [expression: {[1, 2]}]}, {"open?", [expression: {true}]}], []}

      assert render_dom(node, @env, @server) == {"<li></li><li></li><p></p>", %{}, @server}
    end

    test "a render that raised leaves no refs behind" do
      assert_error Hologram.MisuseError,
                   "two elements are rendered under the ref :search - " <>
                     "a ref names one element, so give each element a ref of its own, like {:search, item.id} for the items of a loop",
                   fn ->
                     render_dom([ref_element(:search), ref_element(:search)], @env, @server)
                   end

      assert render_dom(ref_element(:search), @env, @server) == {"<div></div>", %{}, @server}
    end

    test "each render claims its refs afresh" do
      assert render_dom(ref_element(:search), @env, @server) == {"<div></div>", %{}, @server}
      assert render_dom(ref_element(:search), @env, @server) == {"<div></div>", %{}, @server}
    end
  end

  describe "context" do
    setup do
      setup_asset_path_registry(AssetPathRegistryStub)
      AssetPathRegistry.register("hologram/runtime.js", "/hologram/runtime-1234567890abcdef.js")

      setup_chunk_registry(ChunkRegistryStub)

      setup_page_digest_registry(PageDigestRegistryStub)
    end

    test "emitted in page, accessed in component nested in page" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module39, :dummy_module_39_digest)

      assert render_page_without_tree(Module39, @params, @server, @opts) ==
               {"prop_aaa = 123",
                %{
                  "layout" => %{
                    module: LayoutFixture,
                    struct: %Component{
                      emitted_context: %{},
                      props: %{cid: "layout"}
                    }
                  },
                  "page" => %{
                    module: Module39,
                    struct: %Component{
                      emitted_context: %{
                        {Hologram, :initial_page?} => false,
                        {Hologram, :page_digest} => :dummy_module_39_digest,
                        {Hologram, :page_module} => Module39,
                        {Hologram, :page_mounted?} => true,
                        {Hologram, :user} => nil,
                        {:my_scope, :my_key} => 123
                      }
                    }
                  }
                }, @server}
    end

    test "emitted in page, accessed in component nested in layout" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module46, :dummy_module_46_digest)

      assert render_page_without_tree(Module46, @params, @server, @opts) ==
               {"prop_aaa = 123",
                %{
                  "layout" => %{
                    module: Module47,
                    struct: %Component{
                      emitted_context: %{},
                      props: %{cid: "layout"}
                    }
                  },
                  "page" => %{
                    module: Module46,
                    struct: %Component{
                      emitted_context: %{
                        {Hologram, :initial_page?} => false,
                        {Hologram, :page_digest} => :dummy_module_46_digest,
                        {Hologram, :page_module} => Module46,
                        {Hologram, :page_mounted?} => true,
                        {Hologram, :user} => nil,
                        {:my_scope, :my_key} => 123
                      }
                    }
                  }
                }, @server}
    end

    test "emitted in page, accessed in layout" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module40, :dummy_module_40_digest)

      assert render_page_without_tree(Module40, @params, @server, @opts) ==
               {"prop_aaa = 123",
                %{
                  "layout" => %{
                    module: Module41,
                    struct: %Component{
                      emitted_context: %{},
                      props: %{aaa: 123, cid: "layout"}
                    }
                  },
                  "page" => %{
                    module: Module40,
                    struct: %Component{
                      emitted_context: %{
                        {Hologram, :initial_page?} => false,
                        {Hologram, :page_digest} => :dummy_module_40_digest,
                        {Hologram, :page_module} => Module40,
                        {Hologram, :page_mounted?} => true,
                        {Hologram, :user} => nil,
                        {:my_scope, :my_key} => 123
                      }
                    }
                  }
                }, @server}
    end

    test "emmited in layout, accessed in component nested in page" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module43, :dummy_module_43_digest)

      assert render_page_without_tree(Module43, @params, @server, @opts) ==
               {"prop_aaa = 123",
                %{
                  "layout" => %{
                    module: Module42,
                    struct: %Component{
                      emitted_context: %{{:my_scope, :my_key} => 123},
                      props: %{cid: "layout"}
                    }
                  },
                  "page" => %{
                    module: Module43,
                    struct: %Component{
                      emitted_context: %{
                        {Hologram, :initial_page?} => false,
                        {Hologram, :page_digest} => :dummy_module_43_digest,
                        {Hologram, :page_module} => Module43,
                        {Hologram, :page_mounted?} => true,
                        {Hologram, :user} => nil
                      }
                    }
                  }
                }, @server}
    end

    test "emitted in layout, accessed in component nested in layout" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module45, :dummy_module_45_digest)

      assert render_page_without_tree(Module45, @params, @server, @opts) ==
               {"prop_aaa = 123",
                %{
                  "layout" => %{
                    module: Module44,
                    struct: %Component{
                      emitted_context: %{{:my_scope, :my_key} => 123},
                      props: %{cid: "layout"}
                    }
                  },
                  "page" => %{
                    module: Module45,
                    struct: %Component{
                      emitted_context: %{
                        {Hologram, :initial_page?} => false,
                        {Hologram, :page_digest} => :dummy_module_45_digest,
                        {Hologram, :page_module} => Module45,
                        {Hologram, :page_mounted?} => true,
                        {Hologram, :user} => nil
                      }
                    }
                  }
                }, @server}
    end

    test "emitted in component, accessed in component" do
      node = {:component, Module37, [{"cid", [text: "component_37"]}], []}

      assert render_dom(node, @env, @server) ==
               {"prop_aaa = 123",
                %{
                  "component_37" => %{
                    module: Module37,
                    struct: %Component{
                      emitted_context: %{
                        {:my_scope, :my_key} => 123
                      },
                      props: %{cid: "component_37"}
                    }
                  }
                }, @server}
    end
  end

  describe "page" do
    setup do
      setup_asset_path_registry(AssetPathRegistryStub)
      AssetPathRegistry.register("hologram/runtime.js", "/hologram/runtime-1234567890abcdef.js")

      setup_chunk_registry(ChunkRegistryStub)

      setup_page_digest_registry(PageDigestRegistryStub)
    end

    test "with declared state defaults and no init/3" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module102, :dummy_module_102_digest)

      assert {"page state_a = 1, state_b = abc", component_registry, _server_struct} =
               render_page_without_tree(Module102, @params, @server, @opts)

      assert component_registry["page"].struct.state == %{a: 1, b: "abc"}
    end

    test "with declared state defaults, which init/3 sees and can override" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module104, :dummy_module_104_digest)

      assert {"page state_a = 1, state_b = xyz", component_registry, _server_struct} =
               render_page_without_tree(Module104, @params, @server, @opts)

      assert component_registry["page"].struct.state == %{a: 1, b: "xyz", c: %{a: 1, b: "abc"}}
    end

    test "with state that init/3 put without declaring it" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module106, :dummy_module_106_digest)

      expected_msg =
        ~s/state "b" isn't declared in "Hologram.Test.Fixtures.Template.Renderer.Module106", / <>
          "but init/3 put it - declare it with state/2 or state/3"

      assert_error Hologram.StateError, expected_msg, fn ->
        render_page_without_tree(Module106, @params, @server, @opts)
      end
    end

    test "with params that init/3 copied into state" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module109, :dummy_module_109_digest)

      expected_msg =
        ~s/state "id" isn't declared in "Hologram.Test.Fixtures.Template.Renderer.Module109", / <>
          ~s/but init\/3 put it - "id" is a param, read it from component.props instead/

      assert_error Hologram.StateError, expected_msg, fn ->
        render_page_without_tree(Module109, %{id: 1}, @server, @opts)
      end
    end

    test "with a cid entry that init/3 put into the page state" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module113, :dummy_module_113_digest)

      expected_msg =
        ~s/state "cid" isn't declared in "Hologram.Test.Fixtures.Template.Renderer.Module113", / <>
          ~s/but init\/3 put it - "cid" is the layout's cid prop, put the value under another name/

      assert_error Hologram.StateError, expected_msg, fn ->
        render_page_without_tree(Module113, @params, @server, @opts)
      end
    end

    test "with state that the layout's init/3 put without declaring it" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module111, :dummy_module_111_digest)

      expected_msg =
        ~s/state "b" isn't declared in "Hologram.Test.Fixtures.Template.Renderer.Module112", / <>
          "but init/3 put it - declare it with state/2 or state/3"

      assert_error Hologram.StateError, expected_msg, fn ->
        render_page_without_tree(Module111, @params, @server, @opts)
      end
    end

    test "a prop error in page content its layout passes on through a nested slot names the page" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module116, :dummy_module_116_digest)

      expected_msg =
        ~s/component "Hologram.Test.Fixtures.Template.Renderer.Module89" is missing required prop "aaa", / <>
          ~s/rendered from "Hologram.Test.Fixtures.Template.Renderer.Module116"/

      assert_raise Hologram.PropError, expected_msg, fn ->
        render_page_without_tree(Module116, @params, @server, @opts)
      end
    end

    test "raises for an element of the page and one of its layout under one ref" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module120, :dummy_module_120_digest)

      assert_error Hologram.MisuseError,
                   ~s/two elements are rendered under the ref :shared, / <>
                     ~s/one from "Hologram.Test.Fixtures.Template.Renderer.Module118" / <>
                     ~s/and one from "Hologram.Test.Fixtures.Template.Renderer.Module120" - / <>
                     "a ref names one element, so give each element a ref of its own, like {:shared, item.id} for the items of a loop",
                   fn -> render_page(Module120, @params, @server, @opts) end
    end

    test "inside layout slot" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module14, :dummy_module_14_digest)

      assert {"layout template start, page template, layout template end", _component_registry,
              _server_struct} =
               render_page_without_tree(Module14, @params, @server, @opts)
    end

    test "with unregistered var used" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module122, :dummy_module_122_digest)

      expected_msg =
        ~s'undefined var @c in the template of "#{inspect(Module122)}", available vars: @b'

      assert_raise Hologram.MisuseError, expected_msg, fn ->
        render_page(Module122, @params, @server, @opts)
      end
    end

    test "cast page param values to correct type" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module19, :dummy_module_19_digest)

      params = %{param_1: "abc", param_3: 123}

      assert {~s'page vars = %{__hologram_vars__: true, param_1: &quot;abc&quot;, param_3: 123}',
              _component_registry, _server_struct} =
               render_page_without_tree(Module19, params, @server, @opts)
    end

    test "cast layout explicit static props" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module25, :dummy_module_25_digest)

      assert {~s'layout vars = %{__hologram_vars__: true, cid: &quot;layout&quot;, prop_1: &quot;prop_value_1&quot;, prop_3: &quot;prop_value_3&quot;}',
              _component_registry, _server_struct} =
               render_page_without_tree(Module25, @params, @server, @opts)
    end

    test "cast layout props passed implicitely from page state" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module27, :dummy_module_27_digest)

      assert {~s'layout vars = %{__hologram_vars__: true, cid: &quot;layout&quot;, prop_1: &quot;prop_value_1&quot;, prop_3: &quot;prop_value_3&quot;}',
              _component_registry, _server_struct} =
               render_page_without_tree(Module27, @params, @server, @opts)
    end

    test "aggregate page vars" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module21, :dummy_module_21_digest)

      params = %{key_1: "param_value_1", key_2: "param_value_2"}

      assert {~s'page vars = %{__hologram_vars__: true, key_1: &quot;param_value_1&quot;, key_2: &quot;param_value_2&quot;, key_3: &quot;state_value_3&quot;}',
              _component_registry, _server_struct} =
               render_page_without_tree(Module21, params, @server, @opts)
    end

    test "aggregate layout vars" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module24, :dummy_module_24_digest)

      assert {~s'layout vars = %{__hologram_vars__: true, cid: &quot;layout&quot;, key_1: &quot;prop_value_1&quot;, key_2: &quot;prop_value_2&quot;, key_3: &quot;state_value_3&quot;}',
              _component_registry, _server_struct} =
               render_page_without_tree(Module24, @params, @server, @opts)
    end

    test "name the chunks the struct types in the page state need" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module93, :dummy_module_93_digest)

      assert render_page(Module93, @params, @server, @opts).chunk_digests == [
               "AAAAAAAA",
               "BBBBBBBB",
               "CCCCCCCC"
             ]
    end

    test "name no chunk when the page state holds no struct of a type that needs one" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module21, :dummy_module_21_digest)

      assert render_page(Module21, @params, @server, @opts).chunk_digests == []
    end

    test "merge the page params into the page component struct" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module21, :dummy_module_21_digest)

      params = %{key_1: "param_value_1", key_2: "param_value_2"}

      assert {_html, component_registry, _server_struct} =
               render_page_without_tree(Module21, params, @server, @opts)

      assert component_registry["page"].struct.props == params
    end

    test "merge the page component struct into the result" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module28, :dummy_module_28_digest)

      assert render_page_without_tree(Module28, @params, @server, @opts) ==
               {"",
                %{
                  "layout" => %{
                    module: LayoutFixture,
                    struct: %Component{props: %{cid: "layout"}}
                  },
                  "page" => %{
                    module: Module28,
                    struct: %Component{
                      emitted_context: %{
                        {Hologram, :initial_page?} => false,
                        {Hologram, :page_digest} => :dummy_module_28_digest,
                        {Hologram, :page_module} => Module28,
                        {Hologram, :page_mounted?} => true,
                        {Hologram, :user} => nil
                      },
                      state: %{state_1: "value_1", state_2: "value_2"}
                    }
                  }
                }, @server}
    end

    test "merge the layout component struct into the result" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module29, :dummy_module_29_digest)

      assert render_page_without_tree(Module29, @params, @server, @opts) ==
               {"",
                %{
                  "layout" => %{
                    module: Module30,
                    struct: %Component{
                      props: %{cid: "layout"},
                      state: %{state_1: "value_1", state_2: "value_2"}
                    }
                  },
                  "page" => %{
                    module: Module29,
                    struct: %Component{
                      emitted_context: %{
                        {Hologram, :initial_page?} => false,
                        {Hologram, :page_digest} => :dummy_module_29_digest,
                        {Hologram, :page_module} => Module29,
                        {Hologram, :page_mounted?} => true,
                        {Hologram, :user} => nil
                      }
                    }
                  }
                }, @server}
    end

    test "passes server struct to layout and nested components and aggregates mutations" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module70, :dummy_module_70_digest)

      {_html, _component_registry, server_struct} =
        render_page_without_tree(Module70, @params, @server, @opts)

      assert server_struct == %Server{
               cookies: %{
                 "initial_cookie_key" => :initial_cookie_value,
                 "cookie_key_page" => :cookie_value_page,
                 "cookie_key_layout" => :cookie_value_layout,
                 "cookie_key_72" => :cookie_value_72,
                 "cookie_key_73" => :cookie_value_73,
                 "cookie_key_74" => :cookie_value_74,
                 "cookie_key_75" => :cookie_value_75
               },
               __meta__: %Metadata{
                 cookie_ops: %{
                   "initial_cookie_key" => %Cookie{value: :initial_cookie_value},
                   "cookie_key_page" => %Cookie{value: :cookie_value_page},
                   "cookie_key_layout" => %Cookie{value: :cookie_value_layout},
                   "cookie_key_72" => %Cookie{value: :cookie_value_72},
                   "cookie_key_73" => %Cookie{value: :cookie_value_73},
                   "cookie_key_74" => %Cookie{value: :cookie_value_74},
                   "cookie_key_75" => %Cookie{value: :cookie_value_75}
                 }
               }
             }
    end

    test "accumulates broadcasts queued during init across the full page + layout + component tree" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module84, :dummy_module_84_digest)

      server = %{@server | cid: "page", instance_id: "test-instance-id"}

      {_html, _registry, returned_server} =
        render_page_without_tree(Module84, @params, server, @opts)

      # Render order: page init -> layout init -> comp_1 init -> comp_2 init
      # server.broadcasts is LIFO (head = most recent put_broadcast call):
      assert returned_server.broadcasts == [
               %Broadcast{
                 channel: {:instance, "test-instance-id"},
                 action_name: :component_broadcast,
                 params: %{text: "hi"}
               },
               %Broadcast{
                 channel: {:instance, "test-instance-id"},
                 action_name: :component_broadcast,
                 params: %{text: "hi"}
               },
               %Broadcast{
                 channel: {:instance, "test-instance-id"},
                 action_name: :layout_broadcast,
                 params: %{level: "layout"}
               },
               %Broadcast{
                 channel: {:instance, "test-instance-id"},
                 action_name: :page_broadcast,
                 params: %{level: "page"}
               }
             ]
    end

    # Neither page's digest is registered, and the template of each page and the init/3 of their
    # layout raise, so the result also shows that nothing past the page's init/3 runs.
    test "returns the server struct alone when init/3 sets a status and returns a tuple" do
      assert render_page(Module127, @params, @server, @opts) ==
               {:terminal, %{@server | status: 404}}
    end

    test "returns the server struct alone when init/3 sets a status and returns only the server struct" do
      assert render_page(Module128, @params, @server, @opts) ==
               {:terminal, %{@server | status: 403}}
    end

    test "raises when the layout's init/3 sets a status" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module132, :dummy_module_132_digest)

      assert_error Hologram.MisuseError,
                   "Hologram.Test.Fixtures.Template.Renderer.Module130 set the response status to 404 in init/3, but a component or layout is rendered as part of a page, so it can't end the request. Set the status in the page's init/3 or in its middleware.",
                   fn -> render_page(Module132, @params, @server, @opts) end
    end

    test "raises when init/3 puts a page" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module223, :dummy_module_223_digest)

      assert_error Hologram.MisuseError,
                   "Hologram.Test.Fixtures.Template.Renderer.Module223 called put_page in init/3, but the browser could open that page only after showing the one being rendered. To open another page instead, use put_redirect in the page's init/3 or in middleware. To show this page first, put an action that calls put_page.",
                   fn -> render_page(Module223, @params, @server, @opts) end
    end

    test "raises when init/3 puts a page with params along with a redirect" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module224, :dummy_module_224_digest)

      assert_error Hologram.MisuseError,
                   "Hologram.Test.Fixtures.Template.Renderer.Module224 called put_page in init/3, but the browser could open that page only after showing the one being rendered. To open another page instead, use put_redirect in the page's init/3 or in middleware. To show this page first, put an action that calls put_page.",
                   fn -> render_page(Module224, @params, @server, @opts) end
    end

    test "raises when the layout's init/3 puts a page" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module225, :dummy_module_225_digest)

      assert_error Hologram.MisuseError,
                   "Hologram.Test.Fixtures.Template.Renderer.Module221 called put_page in init/3, but the browser could open that page only after showing the one being rendered. To open another page instead, use put_redirect in the page's init/3 or in middleware. To show this page first, put an action that calls put_page.",
                   fn -> render_page(Module225, @params, @server, @opts) end
    end

    test "keeps the props out of the mount data the client is sent" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module21, :dummy_module_21_digest)

      params = %{key_1: "param_value_1", key_2: "param_value_2"}

      %{component_registry: component_registry, mount_data: mount_data} =
        render_page(Module21, params, @server, @opts)

      # The renderer keeps them; only what the client is sent is hollowed, and the key stays.
      assert component_registry["page"].struct.props == params

      assert mount_data.component_registry["page"].struct.props == %{}
    end

    test "leaves a marker for each value the caller fills, and encodes no JavaScript" do
      ETS.put(
        PageDigestRegistryStub.ets_table_name(),
        Module48,
        "102790adb6c3b1956db310be523a7693"
      )

      %{tree: tree} = render_page(Module48, @params, @server, @opts)

      printed_with_fills =
        print_dom(tree,
          fills: %{
            "boot_data" => "<boot />",
            "chunk_script_tags" => "<chunks />",
            "data_model_script_tag" => "<data_model />"
          }
        )

      assert String.contains?(printed_with_fills, "<boot />")
      assert String.contains?(printed_with_fills, "<chunks />")
      assert String.contains?(printed_with_fills, "<data_model />")
      refute String.contains?(printed_with_fills, "hologram-fill")
      refute String.contains?(printed_with_fills, "Type.")
    end

    test "with a layout and components put together into a valid document" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module208, :dummy_module_208_digest)

      assert {html, _component_registry, _server_struct} =
               render_page_without_tree(Module208, @params, @server, @opts)

      assert html =~ "<td><div>card</div></td>"
    end

    test "with an element the page puts into an element its layout wrote" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module143, :dummy_module_143_digest)

      assert_error Hologram.MisuseError,
                   "<div> rendered by Hologram.Test.Fixtures.Template.Renderer.Module143 can't be inside the <p> rendered by Hologram.Test.Fixtures.Template.Renderer.Module142, since the browser's HTML parser closes the <p> before it",
                   fn -> render_page(Module143, @params, @server, @opts) end
    end

    test "with DOCTYPE" do
      ETS.put(
        PageDigestRegistryStub.ets_table_name(),
        Module62,
        "102790adb6c3b1956db310be523a7693"
      )

      assert {html, _component_registry, _server_struct} =
               render_page_without_tree(Module62, @params, @server, @opts)

      expected_html = """
      <!DOCTYPE html>
      <html>
        <body>
          Module62
        </body>
      </html>\
      """

      assert normalize_newlines(html) == normalize_newlines(expected_html)
    end

    test "CSP nonce reaches the components through the context for initial page requests" do
      ETS.put(
        PageDigestRegistryStub.ets_table_name(),
        Module48,
        "102790adb6c3b1956db310be523a7693"
      )

      assert {html, _component_registry, _server_struct} =
               render_page_without_tree(Module48, @params, @server, @opts)

      assert String.contains?(html, ~s(globalThis.Hologram.cspNonce = "#{@csp_nonce}";))
    end

    test "CSP nonce is kept out of the page emitted context the client is sent" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module28, :dummy_module_28_digest)

      assert {_html, component_registry, _server_struct} =
               render_page_without_tree(Module28, @params, @server, @opts)

      page_emitted_context = component_registry["page"].struct.emitted_context

      refute Map.has_key?(page_emitted_context, {Hologram, :csp_nonce})
    end

    # A page sent without a policy has no nonce.
    test "CSP nonce is optional for initial page requests" do
      ETS.put(
        PageDigestRegistryStub.ets_table_name(),
        Module48,
        "102790adb6c3b1956db310be523a7693"
      )

      opts = [csp_nonce: nil, csp_nonced_elements: [], initial_page?: true]

      assert {html, _component_registry, _server_struct} =
               render_page_without_tree(Module48, @params, @server, opts)

      assert String.contains?(html, "globalThis.Hologram._pendingJsInteropActions")
      refute String.contains?(html, "nonce")
    end

    test "CSP nonce left out, script elements of an initial page printed without one" do
      ETS.put(
        PageDigestRegistryStub.ets_table_name(),
        Module48,
        "102790adb6c3b1956db310be523a7693"
      )

      opts = [csp_nonce: nil, csp_nonced_elements: ["script"], initial_page?: true]

      assert {html, _component_registry, _server_struct} =
               render_page_without_tree(Module48, @params, @server, opts)

      assert String.contains?(html, "<script")
      refute String.contains?(html, "nonce")
    end

    test "CSP nonce is not required for subsequent page requests" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module28, :dummy_module_28_digest)

      opts = [initial_page?: false]

      assert {html, _component_registry, _server_struct} =
               render_page_without_tree(Module28, @params, @server, opts)

      refute String.contains?(html, "nonce=")
    end

    test "script elements of an initial page carry the CSP nonce" do
      ETS.put(
        PageDigestRegistryStub.ets_table_name(),
        Module48,
        "102790adb6c3b1956db310be523a7693"
      )

      assert {html, _component_registry, _server_struct} =
               render_page_without_tree(Module48, @params, @server, @opts)

      script_tag_count = length(Regex.scan(~r/<script[ >]/, html))
      nonced_script_tag_count = length(Regex.scan(~r/<script nonce="#{@csp_nonce}"[ >]/, html))

      assert script_tag_count > 0
      assert nonced_script_tag_count == script_tag_count
    end

    test "script elements of an initial page carry no CSP nonce when scripts are not among the stamped kinds" do
      ETS.put(
        PageDigestRegistryStub.ets_table_name(),
        Module48,
        "102790adb6c3b1956db310be523a7693"
      )

      opts = Keyword.put(@opts, :csp_nonced_elements, ["style"])

      assert {html, _component_registry, _server_struct} =
               render_page_without_tree(Module48, @params, @server, opts)

      assert String.contains?(html, "<script")
      refute String.contains?(html, "nonce=")
    end

    test "framework sets server.cid to \"layout\" during layout init/3" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module80, :dummy_module_80_digest)

      {_html, registry, _server} = render_page_without_tree(Module80, @params, @server, @opts)

      assert registry["layout"].struct.state.observed_cid == "layout"
    end

    test "carries no mount data in the tree's scripts" do
      ETS.put(
        PageDigestRegistryStub.ets_table_name(),
        Module48,
        "102790adb6c3b1956db310be523a7693"
      )

      %{tree: tree} = render_page(Module48, @params, @server, @opts)

      script_text =
        tree
        |> collect_script_texts()
        |> Enum.join()

      assert String.contains?(script_text, "globalThis.Hologram.cspNonce")
      refute String.contains?(script_text, "Module48")
    end

    test "returns the mount data as terms" do
      ETS.put(
        PageDigestRegistryStub.ets_table_name(),
        Module48,
        "102790adb6c3b1956db310be523a7693"
      )

      %{mount_data: mount_data} = render_page(Module48, @params, @server, @opts)

      assert mount_data
             |> Map.keys()
             |> Enum.sort() == [
               :actor_user_id,
               :component_registry,
               :page_module,
               :page_params,
               :sync_answers,
               :sync_applied,
               :sync_count_types,
               :sync_counts,
               :sync_inverses,
               :sync_lazy_keys,
               :sync_log_seq,
               :sync_point,
               :sync_policy_digest,
               :sync_rebuild_seq,
               :sync_rows,
               :sync_tokens_digest
             ]

      assert mount_data.actor_user_id == nil
      assert mount_data.page_module == Module48
      assert mount_data.page_params == %{}
      assert mount_data.sync_answers == %{}
      assert mount_data.sync_applied == nil
      assert mount_data.sync_count_types == %{}
      assert mount_data.sync_counts == %{}
      assert mount_data.sync_inverses == %{}
      assert mount_data.sync_lazy_keys == %{}
      assert mount_data.sync_log_seq == nil
      assert mount_data.sync_rows == %{}
      assert %{"page" => %{module: Module48}} = mount_data.component_registry
    end

    # The browser tells from it whether the place it stored is past what the render read, so it is
    # the limit the render's queries read under, as text a JavaScript number can't round.
    test "carries the final limit the render read under as the sync point" do
      ETS.put(
        PageDigestRegistryStub.ets_table_name(),
        Module48,
        "102790adb6c3b1956db310be523a7693"
      )

      %{mount_data: mount_data} =
        FinalSeq.with_pinned(9_007_199_254_740_993, fn ->
          render_page(Module48, @params, @server, @opts)
        end)

      assert mount_data.sync_point == "9007199254740993"
    end

    # A point says nothing under another digest of the sync tokens, so the browser reads it by the
    # one the page names.
    test "carries the digest of the sync tokens the sync point was taken under" do
      ETS.put(
        PageDigestRegistryStub.ets_table_name(),
        Module48,
        "102790adb6c3b1956db310be523a7693"
      )

      sync_tokens_digest = "0123456789abcdef0123456789abcdef"

      %{mount_data: mount_data} =
        FinalSeq.with_pinned(4_216, sync_tokens_digest, fn ->
          render_page(Module48, @params, @server, @opts)
        end)

      assert mount_data.sync_tokens_digest == sync_tokens_digest
      assert mount_data.sync_point == "4216"
    end

    test "carries no digest of the sync tokens when the sync point was taken under none" do
      ETS.put(
        PageDigestRegistryStub.ets_table_name(),
        Module48,
        "102790adb6c3b1956db310be523a7693"
      )

      %{mount_data: mount_data} =
        FinalSeq.with_pinned(4_216, fn ->
          render_page(Module48, @params, @server, @opts)
        end)

      assert mount_data.sync_tokens_digest == nil
      assert mount_data.sync_point == "4216"
    end

    # The browser tells from it whether the page was rendered before the last rebuild it did.
    test "carries the node's rebuild seq" do
      ETS.put(
        PageDigestRegistryStub.ets_table_name(),
        Module48,
        "102790adb6c3b1956db310be523a7693"
      )

      seq = Rebuild.seq()
      on_exit(fn -> Rebuild.put_seq(seq) end)

      Rebuild.put_seq(3)

      %{mount_data: mount_data} = render_page(Module48, @params, @server, @opts)

      assert mount_data.sync_rebuild_seq == 3
    end

    test "carries the rebuild seq the node had when the render started" do
      ETS.put(
        PageDigestRegistryStub.ets_table_name(),
        Module204,
        "102790adb6c3b1956db310be523a7693"
      )

      seq = Rebuild.seq()
      on_exit(fn -> Rebuild.put_seq(seq) end)

      Rebuild.put_seq(3)

      # The page's init/3 raises the seq to 4.
      %{mount_data: mount_data} = render_page(Module204, @params, @server, @opts)

      assert Rebuild.seq() == 4
      assert mount_data.sync_rebuild_seq == 3
    end

    # The browser tells from it whether the page's rows were judged by the rules its stored ones were.
    test "carries the policy digest the node had when the render started" do
      ETS.put(
        PageDigestRegistryStub.ets_table_name(),
        Module217,
        "102790adb6c3b1956db310be523a7693"
      )

      on_exit(&Policy.reset_model_facts_cache/0)

      policy_digest = "0123456789abcdef0123456789abcdef"
      :persistent_term.put({Policy, :cursor_digest}, policy_digest)

      # The page's init/3 puts another one.
      %{mount_data: mount_data} = render_page(Module217, @params, @server, @opts)

      assert Policy.cursor_digest() != policy_digest
      assert mount_data.sync_policy_digest == policy_digest
    end

    test "carries no policy digest when no secret key base resolves" do
      ETS.put(
        PageDigestRegistryStub.ets_table_name(),
        Module48,
        "102790adb6c3b1956db310be523a7693"
      )

      secret_key_base = System.fetch_env!("SECRET_KEY_BASE")

      on_exit(fn ->
        System.put_env("SECRET_KEY_BASE", secret_key_base)
        Policy.reset_model_facts_cache()
      end)

      System.delete_env("SECRET_KEY_BASE")
      Policy.reset_model_facts_cache()

      %{mount_data: mount_data} = render_page(Module48, @params, @server, @opts)

      assert mount_data.sync_policy_digest == nil
    end
  end

  describe "server-only values" do
    @token_placeholder "%Hologram.Entity.ServerOnly{__meta__: %{field: :token}}"

    setup do
      setup_asset_path_registry(AssetPathRegistryStub)
      AssetPathRegistry.register("hologram/runtime.js", "/hologram/runtime-1234567890abcdef.js")

      setup_chunk_registry(ChunkRegistryStub)

      setup_page_digest_registry(PageDigestRegistryStub)
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module184, :dummy_module_184_digest)

      :ok
    end

    test "a page's template reads a state row with its server-only attributes as placeholders" do
      {html, component_registry, _server_struct} =
        render_page_without_tree(Module184, @params, @server, @opts)

      assert String.contains?(html, "page = #{@token_placeholder};")
      refute String.contains?(html, "tok_page_secret")

      assert component_registry["page"].struct.state.row.token == "tok_page_secret"
    end

    test "a layout's template reads a page's state row with its server-only attributes as placeholders" do
      {html, component_registry, _server_struct} =
        render_page_without_tree(Module184, @params, @server, @opts)

      assert String.contains?(html, "layout = #{@token_placeholder};")

      assert component_registry["layout"].struct.props.row.token ==
               %Hologram.Entity.ServerOnly{__meta__: %{field: :token}}
    end

    test "a page's derived field computed after init reads a state row's server-only attributes as placeholders" do
      {html, _component_registry, _server_struct} =
        render_page_without_tree(Module184, @params, @server, @opts)

      assert String.contains?(html, "derived = true;")
    end

    test "a stateless component's template reads a prop row with its server-only attributes as placeholders" do
      row = ServerOnlyEntity.new(%{token: "tok_prop_secret"})
      node = {:component, Module186, [{"row", [expression: {row}]}], []}

      assert render_dom(node, @env, @server) ==
               {"stateless = #{@token_placeholder}", %{}, @server}
    end

    test "a stateful component's template reads a state row with its server-only attributes as placeholders" do
      row = ServerOnlyEntity.new(%{token: "tok_state_secret"})

      node =
        {:component, Module187, [{"cid", [text: "my_component"]}, {"row", [expression: {row}]}],
         []}

      {html, component_registry, _server_struct} = render_dom(node, @env, @server)

      assert String.starts_with?(html, "stateful = #{@token_placeholder};")
      refute String.contains?(html, "tok_state_secret")

      assert component_registry["my_component"].struct.state.copy.token == "tok_state_secret"
    end

    test "a stateful component's derived field computed after init reads a state row's server-only attributes as placeholders" do
      row = ServerOnlyEntity.new(%{token: "tok_state_secret"})

      node =
        {:component, Module187, [{"cid", [text: "my_component"]}, {"row", [expression: {row}]}],
         []}

      {html, _component_registry, _server_struct} = render_dom(node, @env, @server)

      assert String.ends_with?(html, "derived = true")
    end

    test "a component's template reads a context row with its server-only attributes as placeholders" do
      node = {:component, Module188, [{"cid", [text: "parent"]}], []}

      {html, component_registry, _server_struct} = render_dom(node, @env, @server)

      assert String.starts_with?(html, "context = #{@token_placeholder};")
      refute String.contains?(html, "tok_context_secret")

      assert component_registry["parent"].struct.emitted_context[{:module_188, :row}].token ==
               "tok_context_secret"
    end

    test "a derived field computed before init reads a context row's server-only attributes as placeholders" do
      node = {:component, Module188, [{"cid", [text: "parent"]}], []}

      {html, _component_registry, _server_struct} = render_dom(node, @env, @server)

      assert String.ends_with?(html, "derived = true")
    end

    test "a child's init/3 reads a row its parent's template passes with its server-only attributes as placeholders" do
      node = {:component, Module190, [{"cid", [text: "parent"]}], []}

      {html, component_registry, _server_struct} = render_dom(node, @env, @server)

      assert html == "child init = true"
      assert component_registry["parent"].struct.state.row.token == "tok_parent_secret"
    end

    test "a stateless component's template reads a prop default with its server-only attributes as placeholders" do
      node = {:component, Module198, [], []}

      {html, _component_registry, _server_struct} = render_dom(node, @env, @server)

      assert String.starts_with?(html, "stateless = #{@token_placeholder};")
      refute String.contains?(html, "tok_default_secret")
    end

    test "a stateless component's derived field reads a prop default's server-only attributes as placeholders" do
      node = {:component, Module198, [], []}

      {html, _component_registry, _server_struct} = render_dom(node, @env, @server)

      assert String.ends_with?(html, "derived = true")
    end

    test "a stateful component's template reads a prop default with its server-only attributes as placeholders" do
      node = {:component, Module199, [{"cid", [text: "my_component"]}], []}

      {html, _component_registry, _server_struct} = render_dom(node, @env, @server)

      assert String.starts_with?(html, "stateful = #{@token_placeholder};")
      refute String.contains?(html, "tok_default_secret")
    end

    test "a stateful component's derived field computed before init reads a prop default's server-only attributes as placeholders" do
      node = {:component, Module199, [{"cid", [text: "my_component"]}], []}

      {html, _component_registry, _server_struct} = render_dom(node, @env, @server)

      assert String.contains?(html, "derived = true;")
    end

    test "init/3 reads a prop default with its server-only attributes as placeholders" do
      node = {:component, Module199, [{"cid", [text: "my_component"]}], []}

      {html, _component_registry, _server_struct} = render_dom(node, @env, @server)

      assert String.ends_with?(html, "init = true")
    end

    test "a component's struct stores a prop default with its server-only attributes as placeholders" do
      node = {:component, Module199, [{"cid", [text: "my_component"]}], []}

      {_html, component_registry, _server_struct} = render_dom(node, @env, @server)

      assert component_registry["my_component"].struct.props.row.token ==
               %Hologram.Entity.ServerOnly{__meta__: %{field: :token}}
    end

    test "a prop default is checked against the declared values as declared" do
      node = {:component, Module201, [], []}

      assert render_dom(node, @env, @server) ==
               {"limited = #{@token_placeholder}", %{}, @server}
    end

    test "a layout reads a literal prop with its server-only attributes as placeholders" do
      ETS.put(PageDigestRegistryStub.ets_table_name(), Module200, :dummy_module_200_digest)

      {html, component_registry, _server_struct} =
        render_page_without_tree(Module200, @params, @server, @opts)

      assert String.contains?(html, "layout = #{@token_placeholder};")
      refute String.contains?(html, "tok_layout_secret")

      assert component_registry["layout"].struct.props.row.token ==
               %Hologram.Entity.ServerOnly{__meta__: %{field: :token}}
    end
  end

  # IMPORTANT!
  # Keep client-side Renderer "escaping" and server-side Renderer "escaping" unit tests consistent.
  #
  # Note: the behaviour is different on client-side vs server-side
  # because client-side escaping is delegated to Snabbdom
  describe "escaping" do
    test "text inside non-raw-text elements" do
      # <div>abc < xyz</div>
      node = {:element, "div", [], [text: "abc < xyz"]}

      assert render_dom(node, @env, @server) == {"<div>abc &lt; xyz</div>", %{}, @server}
    end

    test "text inside script elements" do
      # <script>abc < xyz</script>
      node = {:element, "script", [], [text: "abc < xyz"]}

      assert render_dom(node, @env, @server) == {"<script>abc < xyz</script>", %{}, @server}
    end

    test "text inside style elements" do
      # <style>a > b & c</style>
      node = {:element, "style", [], [text: "a > b & c"]}

      assert render_dom(node, @env, @server) == {"<style>a > b & c</style>", %{}, @server}
    end

    test "text inside public comments" do
      # <!-- abc < xyz -->
      node = {:public_comment, [text: " abc < xyz "]}

      assert render_dom(node, @env, @server) == {"<!-- abc &lt; xyz -->", %{}, @server}
    end

    # The client would take the comment for one a trusted HTML range is printed between.
    test "public comment spelled like the comment a trusted HTML range starts with" do
      # <!--hologram-html-->
      node = {:public_comment, [text: "hologram-html"]}

      assert render_dom(node, @env, @server) == {"<!--hologram&#45;html-->", %{}, @server}
    end

    test "public comment spelled like the comment a trusted HTML range ends with" do
      # <!--/hologram-{"html"}-->
      node = {:public_comment, [text: "/hologram-", expression: {"html"}]}

      assert render_dom(node, @env, @server) == {"<!--/hologram&#45;html-->", %{}, @server}
    end

    test "text inside attribute" do
      # <div class="abc < xyz"></div>
      node = {:element, "div", [{"class", [text: "abc < xyz"]}], []}

      assert render_dom(node, @env, @server) ==
               {~s'<div class="abc &lt; xyz"></div>', %{}, @server}
    end

    test "expression inside non-raw-text elements" do
      # <div>{"abc < xyz"}</div>
      node = {:element, "div", [], [expression: {"abc < xyz"}]}

      assert render_dom(node, @env, @server) == {"<div>abc &lt; xyz</div>", %{}, @server}
    end

    test "expression inside script elements" do
      # <script>{"abc < xyz"}</script>
      node = {:element, "script", [], [expression: {"abc < xyz"}]}

      assert render_dom(node, @env, @server) ==
               {"<script>abc \\u{3C} xyz</script>", %{}, @server}
    end

    test "expression inside style elements" do
      # <style>{"abc < xyz"}</style>
      node = {:element, "style", [], [expression: {"abc < xyz"}]}

      assert render_dom(node, @env, @server) ==
               {"<style>abc \\00003C  xyz</style>", %{}, @server}
    end

    test "expression in the template of a stateless component inside script elements" do
      # <{"script"}><Module123 a={%{b: "</script>"}} /></{"script"}>
      component_node = {:component, Module123, [{"a", [expression: {%{b: "</script>"}}]}], []}
      node = {:dynamic_tag, {"script"}, [], [component_node]}

      assert render_dom(node, @env, @server) ==
               {"<script>a_b = \\u{3C}/script></script>", %{}, @server}
    end

    test "expression in the template of a stateful component inside script elements" do
      # <{"script"}><Module123 cid="my_component" a={%{b: "</script>"}} /></{"script"}>
      component_node =
        {:component, Module123,
         [{"cid", [text: "my_component"]}, {"a", [expression: {%{b: "</script>"}}]}], []}

      node = {:dynamic_tag, {"script"}, [], [component_node]}

      assert render_dom(node, @env, @server) ==
               {"<script>a_b = \\u{3C}/script></script>",
                %{
                  "my_component" => %{
                    module: Module123,
                    struct: %Component{
                      props: %{a: %{b: "</script>"}, cid: "my_component"},
                      state: %{}
                    }
                  }
                }, @server}
    end

    test "expression in the slot content of a component inside script elements" do
      # <{"script"}><Module8>{"</script>"}</Module8></{"script"}>
      component_node = {:component, Module8, [], [expression: {"</script>"}]}
      node = {:dynamic_tag, {"script"}, [], [component_node]}

      assert render_dom(node, @env, @server) ==
               {"<script>abc\\u{3C}/script>xyz</script>", %{}, @server}
    end

    test "expression in the template of a component inside style elements" do
      # <{"style"}><Module123 a={%{b: "</style>"}} /></{"style"}>
      component_node = {:component, Module123, [{"a", [expression: {%{b: "</style>"}}]}], []}
      node = {:dynamic_tag, {"style"}, [], [component_node]}

      assert render_dom(node, @env, @server) ==
               {"<style>a_b = \\00003C /style></style>", %{}, @server}
    end

    test "expression inside public comments" do
      # <!-- {"abc < xyz"} -->
      node = {:public_comment, [text: " ", expression: {"abc < xyz"}, text: " "]}

      assert render_dom(node, @env, @server) == {"<!-- abc &lt; xyz -->", %{}, @server}
    end

    test "expression inside non-input attribute" do
      # <div class={"abc < xyz"}></div>
      node = {:element, "div", [{"class", [expression: {"abc < xyz"}]}], []}

      assert render_dom(node, @env, @server) ==
               {~s'<div class="abc &lt; xyz"></div>', %{}, @server}
    end

    test "expression inside input non-controlled attribute" do
      # <input type="text" class={"abc < xyz"} />
      node =
        {:element, "input", [{"type", [text: "text"]}, {"class", [expression: {"abc < xyz"}]}],
         []}

      assert render_dom(node, @env, @server) ==
               {~s'<input type="text" class="abc &lt; xyz" />', %{}, @server}
    end

    test "multi-part attribute" do
      # <div class="a < b {"< c <"} d < e"></div>
      node =
        {:element, "div", [{"class", [text: "a < b ", expression: {"< c <"}, text: " d < e"]}],
         []}

      assert render_dom(node, @env, @server) ==
               {~s'<div class="a &lt; b &lt; c &lt; d &lt; e"></div>', %{}, @server}
    end

    test "text inside component prop" do
      # <Module64 my_prop="abc < xyz" />
      node = {:component, Module64, [{"my_prop", [text: "abc < xyz"]}], []}

      assert render_dom(node, @env, @server) ==
               {~s'my_prop = &quot;abc &lt; xyz&quot;', %{}, @server}
    end

    test "expression inside component prop" do
      # <Module64 my_prop={"abc < xyz"} />
      node = {:component, Module64, [{"my_prop", [expression: {"abc < xyz"}]}], []}

      assert render_dom(node, @env, @server) ==
               {~s'my_prop = &quot;abc &lt; xyz&quot;', %{}, @server}
    end

    test "multi-part component prop" do
      # <Module64 my_prop="a < b {"< c <"} d < e" />
      node =
        {:component, Module64,
         [{"my_prop", [text: "a < b ", expression: {"< c <"}, text: " d < e"]}], []}

      assert render_dom(node, @env, @server) ==
               {~s'my_prop = &quot;a &lt; b &lt; c &lt; d &lt; e&quot;', %{}, @server}
    end
  end

  # IMPORTANT!
  # Keep client-side Renderer "value completing a sequence" and server-side Renderer "value completing
  # a sequence" unit tests consistent.
  describe "value completing a sequence, script elements" do
    test "closing script tag, after its less-than char" do
      # <script>"<{"/script>"}"</script>
      assert script_text([], text: ~s'"<', expression: {"/script>"}, text: ~s'"') ==
               ~S'"<\u002Fscript>"'
    end

    test "closing script tag, after its slash" do
      # <script>"</{"script>"}"</script>
      assert script_text([], text: ~s'"</', expression: {"script>"}, text: ~s'"') ==
               ~S'"</\u0073cript>"'
    end

    test "closing script tag, at its last char" do
      # <script>"</scrip{"t>"}"</script>
      assert script_text([], text: ~s'"</scrip', expression: {"t>"}, text: ~s'"') ==
               ~S'"</scrip\u0074>"'
    end

    test "closing script tag, in uppercase" do
      # <script>"</SC{"RIPT>"}"</script>
      assert script_text([], text: ~s'"</SC', expression: {"RIPT>"}, text: ~s'"') ==
               ~S'"</SC\u0052IPT>"'
    end

    for {name, char, escape} <- [
          {"greater-than char", ">", ~S"\u003E"},
          {"slash", "/", ~S"\u002F"},
          {"space", " ", ~S"\u0020"},
          {"tab", "\t", ~S"\u0009"},
          {"form feed", "\f", ~S"\u000C"},
          {"line feed", "\n", ~S"\n"},
          {"carriage return", "\r", ~S"\r"}
        ] do
      test "closing script tag, after its name, #{name}" do
        # <script>"</script{char <> "a"}"</script>
        children_dom = [text: ~s'"</script', expression: {unquote(char) <> "a"}, text: ~s'"']

        assert script_text([], children_dom) == ~s'"</script' <> unquote(escape) <> ~s'a"'
      end
    end

    test "opening script tag, after its name" do
      # <script>"<!--<script{">"}"</script>
      assert script_text([], text: ~s'"<!--<script', expression: {">"}, text: ~s'"') ==
               ~S'"<!--<script\u003E"'
    end

    test "opening script tag" do
      # <script>"<{"script>"}"</script>
      assert script_text([], text: ~s'"<', expression: {"script>"}, text: ~s'"') ==
               ~S'"<\u0073cript>"'
    end

    test "comment start" do
      # <script>"<{"!--"}"</script>
      assert script_text([], text: ~s'"<', expression: {"!--"}, text: ~s'"') == ~S'"<\u0021--"'
    end

    test "comment start, at its last char" do
      # <script>"<!-{"-"}"</script>
      assert script_text([], text: ~s'"<!-', expression: {"-"}, text: ~s'"') == ~S'"<!-\u002D"'
    end

    test "split across two values" do
      # <script>"<{"/scr"}{"ipt>"}"</script>
      children_dom = [text: ~s'"<', expression: {"/scr"}, expression: {"ipt>"}, text: ~s'"']

      assert script_text([], children_dom) == ~S'"<\u002Fscript>"'
    end

    test "split across a value and the literal text after it" do
      # <script>"<{"/"}script>"</script>
      assert script_text([], text: ~s'"<', expression: {"/"}, text: ~s'script>"') ==
               ~S'"<\u002Fscript>"'
    end

    test "after empty values" do
      # <script>"<{""}{nil}{"/script>"}"</script>
      children_dom = [
        text: ~s'"<',
        expression: {""},
        expression: {nil},
        expression: {"/script>"},
        text: ~s'"'
      ]

      assert script_text([], children_dom) == ~S'"<\u002Fscript>"'
    end

    test "after an empty value and more literal text" do
      # <script>"<{""}/scr{"ipt>"}"</script>
      children_dom = [
        text: ~s'"<',
        expression: {""},
        text: "/scr",
        expression: {"ipt>"},
        text: ~s'"'
      ]

      assert script_text([], children_dom) == ~S'"</scr\u0069pt>"'
    end

    test "after an earlier less-than char in the literal text" do
      # <script>"<b><{"/script>"}"</script>
      assert script_text([], text: ~s'"<b><', expression: {"/script>"}, text: ~s'"') ==
               ~S'"<b><\u002Fscript>"'
    end

    test "inside an if block" do
      # <script>"<{%if true}{"/script>"}{/if}"</script>
      children_dom = [{:text, ~s'"<'}, [expression: {"/script>"}], {:text, ~s'"'}]

      assert script_text([], children_dom) == ~S'"<\u002Fscript>"'
    end

    test "in the slot content of a component" do
      # <{"script"}>"<<Module68>{"/script>"}</Module68>"</{"script"}>
      component_node = {:component, Module68, [], [expression: {"/script>"}]}
      children_dom = [{:text, ~s'"<'}, component_node, {:text, ~s'"'}]
      node = {:dynamic_tag, {"script"}, [], children_dom}

      assert render_dom(node, @env, @server) ==
               {~S'<script>"<\u002Fscript>"</script>', %{}, @server}
    end

    test "value not going on with the sequence" do
      # <script>"<{"b>"}"</script>
      assert script_text([], text: ~s'"<', expression: {"b>"}, text: ~s'"') == ~s'"<b>"'
    end

    test "value going on with a sequence only a style element guards" do
      # <script>"</s{"tyle>"}"</script>
      assert script_text([], text: ~s'"</s', expression: {"tyle>"}, text: ~s'"') == ~s'"</style>"'
    end

    test "value after a less-than char followed by other text" do
      # <script>"< {"/script>"}"</script>
      assert script_text([], text: ~s'"< ', expression: {"/script>"}, text: ~s'"') ==
               ~s'"< /script>"'
    end

    test "value making the tag's name a different one" do
      # <script>"</script{"s>"}"</script>
      assert script_text([], text: ~s'"</script', expression: {"s>"}, text: ~s'"') ==
               ~s'"</scripts>"'
    end

    test "value after a whole sequence" do
      # <script>"<!--{"-"}"</script>
      assert script_text([], text: ~s'"<!--', expression: {"-"}, text: ~s'"') == ~s'"<!---"'
    end

    test "value with a non-ASCII first char" do
      # <script>"<{"图"}"</script>
      assert script_text([], text: ~s'"<', expression: {"图"}, text: ~s'"') == ~s'"<图"'
    end

    test "value sharing only its first char with the sequence" do
      # <script>"<{"span"}>"</script>
      children_dom = [text: ~s'"<', expression: {"span"}, text: ~s'>"']

      assert script_text([], children_dom) == ~S'"<span>"'
    end

    test "value sharing only its first chars with the sequence" do
      # <script>"</{"screen"}>"</script>
      children_dom = [text: ~s'"</', expression: {"screen"}, text: ~s'>"']

      assert script_text([], children_dom) == ~S'"</screen>"'
    end

    test "value what follows could complete, but does not" do
      # <script>"<{"s"}pan>"</script>
      children_dom = [text: ~s'"<', expression: {"s"}, text: ~s'pan>"']

      assert script_text([], children_dom) == ~S'"<\u0073pan>"'
    end

    test "literal text completing the closing script tag after an empty value" do
      # <script>"</{""}script>"</script>
      children_dom = [text: ~s'"</', expression: {""}, text: ~s'script>"']

      assert script_text([], children_dom) == ~S'"</\u0073cript>"'
    end

    test "literal text completing the closing script tag after its name and an empty value" do
      # <script>"</script{""}>"</script>
      children_dom = [text: ~s'"</script', expression: {""}, text: ~s'>"']

      assert script_text([], children_dom) == ~S'"</script\u003E"'
    end

    test "literal text completing the opening script tag after an empty value" do
      # <script>"<{""}script>"</script>
      children_dom = [text: ~s'"<', expression: {""}, text: ~s'script>"']

      assert script_text([], children_dom) == ~S'"<\u0073cript>"'
    end

    test "literal text completing the comment start after an empty value" do
      # <script>"<{""}!--"</script>
      children_dom = [text: ~s'"<', expression: {""}, text: ~s'!--"']

      assert script_text([], children_dom) == ~S'"<\u0021--"'
    end

    test "literal text completing the sequence after several empty values" do
      # <script>"<{""}/scr{""}ipt>"</script>
      children_dom = [
        text: ~s'"<',
        expression: {""},
        text: ~s'/scr',
        expression: {""},
        text: ~s'ipt>"'
      ]

      assert script_text([], children_dom) == ~S'"</scr\u0069pt>"'
    end

    test "literal text not completing the sequence after an empty value" do
      # <script>"<{""}span>"</script>
      children_dom = [text: ~s'"<', expression: {""}, text: ~s'span>"']

      assert script_text([], children_dom) == ~S'"<span>"'
    end

    test "literal text after a value not going on with the sequence" do
      # <script>"</{"my-"}script>"</script>
      children_dom = [text: ~s'"</', expression: {"my-"}, text: ~s'script>"']

      assert script_text([], children_dom) == ~S'"</my-script>"'
    end

    test "script tags in the literal text after a comment start, value between them" do
      # <script>"<!--<script>{"-->"}</script>-->"</script>
      children_dom = [text: ~s'"<!--<script>', expression: {"-->"}, text: ~s'</script>-->"']

      assert script_text([], children_dom) == ~S'"<!--<\u0073cript>--><\u002Fscript>-->"'
    end

    test "script tags in the literal text after a comment start, value in the opening one" do
      # <script>"<!--<script{" defer"}>a</script>-->"</script>
      children_dom = [text: ~s'"<!--<script', expression: {" defer"}, text: ~s'>a</script>-->"']

      assert script_text([], children_dom) == ~S'"<!--<script\u0020defer>a<\u002Fscript>-->"'
    end

    test "script tags in the literal text after a comment start, empty value in the opening one" do
      # <script>"<!--<script{""}>a</script>-->"</script>
      children_dom = [text: ~s'"<!--<script', expression: {""}, text: ~s'>a</script>-->"']

      assert script_text([], children_dom) == ~S'"<!--<script\u003Ea<\u002Fscript>-->"'
    end

    test "script tags in the literal text after a comment start, value making the opening one's name a different one" do
      # <script>"<!--<script{"s"}>a</script>-->"</script>
      children_dom = [text: ~s'"<!--<script', expression: {"s"}, text: ~s'>a</script>-->"']

      assert script_text([], children_dom) == ~S'"<!--<scripts>a<\u002Fscript>-->"'
    end

    test "script tags in the literal text after a comment start, in uppercase" do
      # <script>"<!--<SCRIPT>{"a"}</SCRIPT>-->"</script>
      children_dom = [text: ~s'"<!--<SCRIPT>', expression: {"a"}, text: ~s'</SCRIPT>-->"']

      assert script_text([], children_dom) == ~S'"<!--<\u0053CRIPT>a<\u002FSCRIPT>-->"'
    end

    test "script tags in the literal text after a comment start, no value" do
      # <script>"<!--<script>a</script>-->"</script>
      children_dom = [text: ~s'"<!--<script>a</script>-->"']

      assert script_text([], children_dom) == ~S'"<!--<script>a</script>-->"'
    end

    test "script tags in the literal text inside a closed comment, value after it" do
      # <script>"<!--<script>a</script>-->"; "{"b"}"</script>
      children_dom = [text: ~s'"<!--<script>a</script>-->"; "', expression: {"b"}, text: ~s'"']

      assert script_text([], children_dom) == ~s'"<!--<script>a</script>-->"; "b"'
    end

    test "script tags in the literal text inside a closed comment, value before it" do
      # <script>"{"b"}"; "<!--<script>a</script>-->"</script>
      children_dom = [text: ~s'"', expression: {"b"}, text: ~s'"; "<!--<script>a</script>-->"']

      assert script_text([], children_dom) == ~s'"b"; "<!--<script>a</script>-->"'
    end

    test "script tags in the literal text inside a comment that closes with the dashes it starts with, value after it" do
      # <script>"<!--><script>"; "{"b"}"</script>
      children_dom = [text: ~s'"<!--><script>"; "', expression: {"b"}, text: ~s'"']

      assert script_text([], children_dom) == ~s'"<!--><script>"; "b"'
    end

    test "script tags in the literal text inside a closed comment, value in the next one" do
      # <script>"<!--<script>a</script>-->"; "<!--{"b"}-->"</script>
      children_dom = [
        text: ~s'"<!--<script>a</script>-->"; "<!--',
        expression: {"b"},
        text: ~s'-->"'
      ]

      assert script_text([], children_dom) ==
               ~S'"<!--<\u0073cript>a<\u002Fscript>-->"; "<!--b-->"'
    end

    test "script tag in the literal text, no comment start" do
      # <script>"<script>{"a"}"</script>
      children_dom = [text: ~s'"<script>', expression: {"a"}, text: ~s'"']

      assert script_text([], children_dom) == ~S'"<script>a"'
    end

    test "bare number" do
      # <script>a <{123}</script>
      assert script_text([], text: "a <", expression: {123}) == "a <123"
    end
  end

  describe "value completing a sequence, style elements" do
    test "closing style tag, after its less-than char" do
      # <style>"<{"/style>"}"</style>
      assert style_text(text: ~s'"<', expression: {"/style>"}, text: ~s'"') ==
               ~S'"<\00002F style>"'
    end

    test "closing style tag, at its last char" do
      # <style>"</styl{"e>"}"</style>
      assert style_text(text: ~s'"</styl', expression: {"e>"}, text: ~s'"') ==
               ~S'"</styl\000065 >"'
    end

    for {name, char, escape} <- [
          {"greater-than char", ">", ~S"\00003E "},
          {"slash", "/", ~S"\00002F "},
          {"space", " ", ~S"\000020 "},
          {"tab", "\t", ~S"\000009 "},
          {"form feed", "\f", ~S"\00000C "},
          {"line feed", "\n", ~S"\00000A "},
          {"carriage return", "\r", ~S"\00000D "}
        ] do
      test "closing style tag, after its name, #{name}" do
        # <style>"</style{char <> "a"}"</style>
        children_dom = [text: ~s'"</style', expression: {unquote(char) <> "a"}, text: ~s'"']

        assert style_text(children_dom) == ~s'"</style' <> unquote(escape) <> ~s'a"'
      end
    end

    test "closing style tag, in uppercase" do
      # <style>"</{"STYLE>"}"</style>
      assert style_text(text: ~s'"</', expression: {"STYLE>"}, text: ~s'"') ==
               ~S'"</\000053 TYLE>"'
    end

    test "split across two values" do
      # <style>"<{"/st"}{"yle>"}"</style>
      children_dom = [text: ~s'"<', expression: {"/st"}, expression: {"yle>"}, text: ~s'"']

      assert style_text(children_dom) == ~S'"<\00002F style>"'
    end

    test "after an empty value" do
      # <style>"<{""}{"/style>"}"</style>
      children_dom = [text: ~s'"<', expression: {""}, expression: {"/style>"}, text: ~s'"']

      assert style_text(children_dom) == ~S'"<\00002F style>"'
    end

    test "in the slot content of a component" do
      # <{"style"}>"<<Module68>{"/style>"}</Module68>"</{"style"}>
      component_node = {:component, Module68, [], [expression: {"/style>"}]}
      children_dom = [{:text, ~s'"<'}, component_node, {:text, ~s'"'}]
      node = {:dynamic_tag, {"style"}, [], children_dom}

      assert render_dom(node, @env, @server) ==
               {~S'<style>"<\00002F style>"</style>', %{}, @server}
    end

    test "value not going on with the sequence" do
      # <style>"<{"b>"}"</style>
      assert style_text(text: ~s'"<', expression: {"b>"}, text: ~s'"') == ~s'"<b>"'
    end

    test "script tags in the literal text after a comment start" do
      # <style>"<!--<script>{"a"}</script>"</style>
      children_dom = [text: ~s'"<!--<script>', expression: {"a"}, text: ~s'</script>"']

      assert style_text(children_dom) == ~s'"<!--<script>a</script>"'
    end

    test "value going on with a sequence only a script element guards" do
      # <style>"<{"!--"}"</style>
      assert style_text(text: ~s'"<', expression: {"!--"}, text: ~s'"') == ~s'"<!--"'
    end

    test "value sharing only its first chars with the sequence" do
      # <style>"</{"strong"}>"</style>
      children_dom = [text: ~s'"</', expression: {"strong"}, text: ~s'>"']

      assert style_text(children_dom) == ~S'"</strong>"'
    end

    test "literal text completing the closing style tag after an empty value" do
      # <style>"</{""}style>"</style>
      children_dom = [text: ~s'"</', expression: {""}, text: ~s'style>"']

      assert style_text(children_dom) == ~S'"</\000073 tyle>"'
    end

    test "literal text completing the closing style tag after its name and an empty value" do
      # <style>"</style{""}>"</style>
      children_dom = [text: ~s'"</style', expression: {""}, text: ~s'>"']

      assert style_text(children_dom) == ~S'"</style\00003E "'
    end

    test "literal text not completing the sequence after an empty value" do
      # <style>"<{""}span>"</style>
      children_dom = [text: ~s'"<', expression: {""}, text: ~s'span>"']

      assert style_text(children_dom) == ~S'"<span>"'
    end

    test "bare number" do
      # <style>@media (width <{600}px)</style>
      assert style_text(text: "@media (width <", expression: {600}, text: "px)") ==
               "@media (width <600px)"
    end
  end

  describe "script and style elements inside SVG" do
    test "a value can't start a tag after a literal tag start" do
      # <svg><style>a::before\{content:"<{@x}"\}</style></svg>
      node =
        {:element, "svg", [],
         [
           {:element, "style", [],
            [
              text: ~s(a::before{content:"<),
              expression: {"img src=x onerror=alert(1) "},
              text: ~s("})
            ]}
         ]}

      assert render_dom(node, @env, @server) ==
               {~s(<svg><style>a::before{content:"&lt;img src=x onerror=alert(1\) "}</style></svg>),
                %{}, @server}
    end

    test "a value can't end a string with an HTML entity" do
      # <svg><script>var a = "{@x}";</script></svg>
      node =
        {:element, "svg", [],
         [
           {:element, "script", [],
            [text: ~s(var a = "), expression: {"&quot;;alert(1)//"}, text: ~s(";)]}
         ]}

      assert render_dom(node, @env, @server) ==
               {~s(<svg><script>var a = "&amp;quot;;alert(1\)//";</script></svg>), %{}, @server}
    end

    # The <svg> is in another template, so the component's template was built without decoding the
    # entity, and the page has to carry the text the client renders.
    test "text with an HTML entity left as written" do
      # <svg><style>g &gt; path</style></svg>
      node = {:element, "svg", [], [{:element, "style", [], [text: "g &gt; path"]}]}

      {html, _component_registry, _server_struct} = render_dom(node, @env, @server)

      assert html == "<svg><style>g &amp;gt; path</style></svg>"

      assert html
             |> LazyHTML.from_fragment()
             |> LazyHTML.text() == "g &gt; path"
    end
  end

  # IMPORTANT!
  # Keep client-side Renderer "JSON script elements" and server-side Renderer "JSON script elements"
  # unit tests consistent.
  describe "JSON script elements, quoted value" do
    test "backslash char" do
      assert quoted_json_script_value_text("\\") == ~S'\\'
    end

    test "double quote char" do
      assert quoted_json_script_value_text("\"") == ~S'\"'
    end

    test "line feed char" do
      assert quoted_json_script_value_text("\n") == ~S'\n'
    end

    test "carriage return char" do
      assert quoted_json_script_value_text("\r") == ~S'\r'
    end

    test "tab char" do
      assert quoted_json_script_value_text("\t") == ~S'\t'
    end

    test "null char" do
      assert quoted_json_script_value_text(<<0>>) == ~S'\u0000'
    end

    test "other control chars" do
      assert quoted_json_script_value_text("\b\f\v" <> <<0x1F>>) == ~S'\u0008\u000C\u000B\u001F'
    end

    test "less-than char" do
      assert quoted_json_script_value_text("<") == ~S'\u003C'
    end

    test "closing script tag" do
      assert quoted_json_script_value_text("</script>") == ~S'\u003C/script>'
    end

    test "chars JSON strings can hold travel as themselves" do
      assert quoted_json_script_value_text("' ` $ & > / \d") == "' ` $ & > / \d"
    end

    test "non-ASCII text travels as itself" do
      assert quoted_json_script_value_text("全息图") == "全息图"
    end

    test "nil" do
      assert quoted_json_script_value_text(nil) == ""
    end

    test "integer" do
      assert quoted_json_script_value_text(123) == "123"
    end

    test "reads back as the value" do
      all_ascii_chars =
        0..127
        |> Enum.to_list()
        |> List.to_string()

      # <script type="application/ld+json">\{"a": "{all_ascii_chars}"\}</script>
      text =
        script_text([{"type", [text: "application/ld+json"]}],
          text: ~s'{"a": "',
          expression: {all_ascii_chars},
          text: ~s'"}'
        )

      assert Jason.decode!(text) == %{"a" => all_ascii_chars}
    end
  end

  describe "JSON script elements, bare value" do
    test "document" do
      json = ~S|{"a": "b's \"c\" \\ \n `$` & >", "d": [1, true, null]}|

      # <script type="application/json">{json}</script>
      assert json_script_text(expression: {json}) == json
    end

    test "closing script tag" do
      assert json_script_text(expression: {~s'{"a": "</script>"}'}) ==
               ~S'{"a": "\u003C/script>"}'
    end

    test "opening comment delimiter" do
      assert json_script_text(expression: {~s'{"a": "<!--"}'}) == ~S'{"a": "\u003C!--"}'
    end

    test "less-than char after an escaped backslash" do
      text = json_script_text(expression: {~S'"a\\<"'})

      assert text == ~S'"a\\\u003C"'
      assert Jason.decode!(text) == ~S'a\<'
    end

    test "line feed and tab chars" do
      assert json_script_text(expression: {"{\n\t\"a\": 1\n}"}) == "{\n\t\"a\": 1\n}"
    end

    test "carriage return and line feed chars" do
      assert json_script_text(expression: {"{\r\n\"a\": 1\r\n}"}) == "{\n\"a\": 1\n}"
    end

    test "lone carriage return chars" do
      assert json_script_text(expression: {"{\r\"a\": 1\r\r}"}) == "{\n\"a\": 1\n\n}"
    end

    test "non-ASCII text travels as itself" do
      assert json_script_text(expression: {~s'"全息图"'}) == ~s'"全息图"'
    end

    test "integer" do
      # <script type="application/json">\{"a": {123}\}</script>
      assert json_script_text(text: ~s'{"a": ', expression: {123}, text: "}") == ~s'{"a": 123}'
    end

    test "float" do
      assert json_script_text(text: ~s'{"a": ', expression: {1.23}, text: "}") == ~s'{"a": 1.23}'
    end

    test "boolean" do
      assert json_script_text(text: ~s'{"a": ', expression: {true}, text: "}") == ~s'{"a": true}'
    end

    test "nil" do
      assert json_script_text(text: "[", expression: {nil}, text: "]") == "[]"
    end

    test "map" do
      assert_error Protocol.UndefinedError,
                   ~r/protocol String.Chars not implemented for/,
                   fn -> json_script_text(expression: {%{a: 1}}) end
    end

    test "next to quoted values" do
      # <script type="application/json">["{"a'\"b"}", {~s'{"c": "d\'<"}'}, "{"e'\"f"}"]</script>
      children_dom = [
        text: ~s'["',
        expression: {~s'a\'"b'},
        text: ~s'", ',
        expression: {~s'{"c": "d\'<"}'},
        text: ~s', "',
        expression: {~s'e\'"f'},
        text: ~s'"]'
      ]

      text = json_script_text(children_dom)

      assert text == ~S|["a'\"b", {"c": "d'\u003C"}, "e'\"f"]|
      assert Jason.decode!(text) == [~s'a\'"b', %{"c" => "d'<"}, ~s'e\'"f']
    end

    test "holding an unpaired double quote, before a quoted value" do
      # Not valid JSON, but it doesn't change how the next value is written.
      children_dom = [expression: {~s'"'}, text: ~s', "', expression: {~s'a"b'}, text: ~s'"']

      assert json_script_text(children_dom) == ~S'", "a\"b"'
    end

    test "reads back as the document" do
      all_ascii_chars =
        0..127
        |> Enum.to_list()
        |> List.to_string()

      document = %{"a" => all_ascii_chars, "b" => [1, 2.5, true, nil, %{"c" => "</script><!--"}]}
      json = Jason.encode!(document, pretty: true)

      # <script type="application/ld+json">{json}</script>
      text = script_text([{"type", [text: "application/ld+json"]}], expression: {json})

      refute text =~ "<"
      assert Jason.decode!(text) == document
    end
  end

  describe "JSON script elements, position of a value" do
    test "after a value holding a double quote" do
      # <script type="application/json">["{"a\"b"}", "{"c\"d"}"]</script>
      children_dom = [
        text: ~s'["',
        expression: {~s'a"b'},
        text: ~s'", "',
        expression: {~s'c"d'},
        text: ~s'"]'
      ]

      assert json_script_text(children_dom) == ~S'["a\"b", "c\"d"]'
    end

    test "after an escaped double quote in the literal text" do
      # <script type="application/json">"a\"{"b'\"c"}"</script>
      children_dom = [text: ~S'"a\"', expression: {~s'b\'"c'}, text: ~s'"']

      assert json_script_text(children_dom) == ~S|"a\"b'\"c"|
    end

    test "after an escaped backslash and a closing double quote in the literal text" do
      # <script type="application/json">["a\\", "{"b'c"}"]</script>
      children_dom = [text: ~S'["a\\", "', expression: {"b'c"}, text: ~s'"]']

      assert json_script_text(children_dom) == ~S|["a\\", "b'c"]|
    end

    test "after non-ASCII literal text" do
      # <script type="application/json">["全\"息", "图{"a'b"}"]</script>
      children_dom = [text: ~S'["全\"息", "图', expression: {"a'b"}, text: ~s'"]']

      assert json_script_text(children_dom) == ~S|["全\"息", "图a'b"]|
    end

    test "after a less-than char in the literal text" do
      # <script type="application/json">["<{"/script>"}", "</{"script>"}", "<{"!--"}"]</script>
      children_dom = [
        text: ~s'["<',
        expression: {"/script>"},
        text: ~s'", "</',
        expression: {"script>"},
        text: ~s'", "<',
        expression: {"!--"},
        text: ~s'"]'
      ]

      assert json_script_text(children_dom) ==
               ~S'["\u003C/script>", "\u003C/script>", "\u003C!--"]'
    end

    test "after an unpaired backslash in the literal text" do
      # The backslash ends the text before a component: "a\<MyComponent />", "{"b'c"}"
      children_dom = [
        text: "[\"a\\",
        expression: {~s'", 1, "'},
        text: ~s'", "',
        expression: {"b'c"},
        text: ~s'"]'
      ]

      text = json_script_text(children_dom)

      assert text == ~S|["a\\\", 1, \"", "b'c"]|
      assert Jason.decode!(text) == [~S|a\", 1, "|, "b'c"]
    end

    test "empty, after an unpaired backslash in the literal text" do
      children_dom = [
        text: "[\"a\\",
        expression: {""},
        text: ~s'", "',
        expression: {"b'c"},
        text: ~s'"]'
      ]

      assert json_script_text(children_dom) == ~S|["a\\", "b'c"]|
    end

    test "after a value that follows an unpaired backslash" do
      children_dom = [text: "\"a\\", expression: {"b"}, expression: {~s'"'}, text: ~s'"']

      assert json_script_text(children_dom) == ~S|"a\\b\""|
    end

    test "after a paired backslash in the literal text" do
      children_dom = [text: "\"a\\\\", expression: {~s'"'}, text: ~s'"']

      assert json_script_text(children_dom) == ~S|"a\\\""|
    end

    test "no value, less-than char in the literal text" do
      # <script type="application/json">"<b>"</script>
      assert json_script_text(text: ~s'"<b>"') == ~S'"\u003Cb>"'
    end

    test "no value, less-than char after a backslash in the literal text" do
      assert json_script_text(text: "\"a\\<b\"") == ~S'"a\\\u003Cb"'
    end

    test "no value, less-than char after a paired backslash in the literal text" do
      assert json_script_text(text: "\"a\\\\<b\"") == ~S'"a\\\u003Cb"'
    end

    test "inside an if block" do
      # <script type="application/json">["{%if true}{"a'b"}", "{/if}{"c'd"}"]</script>
      children_dom = [
        {:text, ~s'["'},
        [expression: {"a'b"}, text: ~s'", "'],
        {:expression, {"c'd"}},
        {:text, ~s'"]'}
      ]

      assert json_script_text(children_dom) == ~s'["a\'b", "c\'d"]'
    end

    test "inside loop items" do
      # <script type="application/json">[0{%for x <- ["a'\"", "b'"]}, "{x}"{/for}]</script>
      children_dom = [
        {:text, "[0"},
        [
          {:loop_item, {~s'a\'"'}, [text: ~s', "', expression: {~s'a\'"'}, text: ~s'"']},
          {:loop_item, {"b'"}, [text: ~s', "', expression: {"b'"}, text: ~s'"']}
        ],
        {:text, "]"}
      ]

      assert json_script_text(children_dom) == ~s'[0, "a\'\\"", "b\'"]'
    end

    test "in the template of a component" do
      # <{"script"} type="application/json">"<Module123 a={%{b: "'</script>"}} />"</{"script"}>
      component_node = {:component, Module123, [{"a", [expression: {%{b: "'</script>"}}]}], []}
      children_dom = [{:text, ~s'"'}, component_node, {:text, ~s'"'}]
      node = {:dynamic_tag, {"script"}, [{"type", [text: "application/json"]}], children_dom}

      assert render_dom(node, @env, @server) ==
               {~S|<script type="application/json">"a_b = '\u003C/script>"</script>|, %{},
                @server}
    end

    test "in the template of a stateful component" do
      # <{"script"} type="application/json">"<Module123 cid="my_component" a={%{b: "'"}} />"</{"script"}>
      component_node =
        {:component, Module123,
         [{"cid", [text: "my_component"]}, {"a", [expression: {%{b: "'"}}]}], []}

      children_dom = [{:text, ~s'"'}, component_node, {:text, ~s'"'}]
      node = {:dynamic_tag, {"script"}, [{"type", [text: "application/json"]}], children_dom}

      assert {~s'<script type="application/json">"a_b = \'"</script>', _component_registry,
              @server} = render_dom(node, @env, @server)
    end

    test "in the slot content of a component" do
      # <{"script"} type="application/json">"<Module8>{"'"}</Module8>"</{"script"}>
      component_node = {:component, Module8, [], [expression: {"'"}]}
      children_dom = [{:text, ~s'"'}, component_node, {:text, ~s'"'}]
      node = {:dynamic_tag, {"script"}, [{"type", [text: "application/json"]}], children_dom}

      assert render_dom(node, @env, @server) ==
               {~s'<script type="application/json">"abc\'xyz"</script>', %{}, @server}
    end
  end

  describe "JSON script elements, type" do
    test "application/json" do
      assert json_script?([{"type", [text: "application/json"]}])
    end

    test "application/ld+json" do
      assert json_script?([{"type", [text: "application/ld+json"]}])
    end

    test "importmap" do
      assert json_script?([{"type", [text: "importmap"]}])
    end

    test "speculationrules" do
      assert json_script?([{"type", [text: "speculationrules"]}])
    end

    test "text/json" do
      assert json_script?([{"type", [text: "text/json"]}])
    end

    test "uppercase" do
      assert json_script?([{"type", [text: "APPLICATION/LD+JSON"]}])
    end

    test "with parameters" do
      assert json_script?([{"type", [text: "application/json ; charset=utf-8; a=b"]}])
    end

    test "with surrounding ASCII whitespace" do
      assert json_script?([{"type", [text: " \t\n\f\rapplication/json\r\f\n\t "]}])
    end

    test "with surrounding non-ASCII whitespace" do
      refute json_script?([{"type", [text: " application/json "]}])
    end

    test "from an expression" do
      assert json_script?([{"type", [expression: {"application/json"}]}])
    end

    test "from text and an expression" do
      assert json_script?([{"type", [text: "application/", expression: {"json"}]}])
    end

    test "from a spread" do
      assert json_script?([{:spread, {%{type: "application/json"}}}])
    end

    test "two JSON types" do
      assert json_script?([
               {"type", [text: "application/json"]},
               {"type", [text: "importmap"]}
             ])
    end

    test "JavaScript type before a JSON type" do
      refute json_script?([
               {"type", [text: "text/javascript"]},
               {"type", [text: "application/json"]}
             ])
    end

    test "JavaScript type after a JSON type" do
      refute json_script?([
               {"type", [text: "application/json"]},
               {"type", [text: "text/javascript"]}
             ])
    end

    test "nil" do
      refute json_script?([{"type", [expression: {nil}]}])
    end

    test "false" do
      refute json_script?([{"type", [expression: {false}]}])
    end

    test "nil next to a JSON type" do
      assert json_script?([
               {"type", [text: "application/json"]},
               {"type", [expression: {nil}]}
             ])
    end

    test "none" do
      refute json_script?([])
    end

    test "none, with another attribute" do
      refute json_script?([{"id", [text: "application/json"]}])
    end

    test "valueless" do
      refute json_script?([{"type", []}])
    end

    test "empty" do
      refute json_script?([{"type", [text: ""]}])
    end

    test "text/javascript" do
      refute json_script?([{"type", [text: "text/javascript"]}])
    end

    test "text/javascript, with a parameter ending with +json" do
      refute json_script?([{"type", [text: "text/javascript;a=b+json"]}])
    end

    test "module" do
      refute json_script?([{"type", [text: "module"]}])
    end

    test "text/plain" do
      refute json_script?([{"type", [text: "text/plain"]}])
    end

    test "text/babel" do
      refute json_script?([{"type", [text: "text/babel"]}])
    end

    test "JSON type on an element other than script" do
      # <style type="application/json">"{"'"}"</style>
      node =
        {:element, "style", [{"type", [text: "application/json"]}],
         [text: ~s'"', expression: {"'"}, text: ~s'"']}

      assert render_dom(node, @env, @server) ==
               {~S|<style type="application/json">"\'"</style>|, %{}, @server}
    end
  end

  describe "JSON script elements, values standing for markup" do
    test "trusted HTML" do
      # <script type="application/json">"{trust_html("x")}"</script>
      children_dom = [text: ~s'"', expression: {%TrustedHTML{html: "x"}}, text: ~s'"']

      assert_raise ArgumentError,
                   "trusted HTML can't be interpolated inside a <script> element, whose content the browser reads as text",
                   fn -> json_script_text(children_dom) end
    end

    test "Phoenix.HTML safe tuple" do
      # <script type="application/json">"{Phoenix.HTML.raw("x")}"</script>
      children_dom = [text: ~s'"', expression: {{:safe, "x"}}, text: ~s'"']

      assert_raise ArgumentError,
                   "Phoenix.HTML safe tuples aren't supported in Hologram templates, use trust_html/1 instead",
                   fn -> json_script_text(children_dom) end
    end
  end

  # IMPORTANT!
  # Keep client-side Renderer "HTML nesting" and server-side Renderer "HTML nesting" unit tests
  # consistent.
  describe "HTML nesting" do
    test "an element a component renders into an element another template wrote" do
      # <Module141 />, where Module141 is <p><Module134 /></p> and Module134 is <div>card</div>
      node = {:component, Module141, [], []}

      assert_error Hologram.MisuseError,
                   "<div> rendered by Hologram.Test.Fixtures.Template.Renderer.Module134 can't be inside the <p> rendered by Hologram.Test.Fixtures.Template.Renderer.Module141, since the browser's HTML parser closes the <p> before it",
                   fn -> render_tree(node, @env, @server) end
    end

    test "text a component renders into an element another template wrote" do
      # <Module140 />, where Module140 is <table><Module135 /></table> and Module135 is abc
      node = {:component, Module140, [], []}

      assert_error Hologram.MisuseError,
                   "text rendered by Hologram.Test.Fixtures.Template.Renderer.Module135 can't be directly inside the <table> rendered by Hologram.Test.Fixtures.Template.Renderer.Module140, since the browser's HTML parser moves the text out of the <table>",
                   fn -> render_tree(node, @env, @server) end
    end

    test "slot content placed into an element the component wrote" do
      # <Module139 />, where Module139 is <Module136><div>card</div></Module136> and Module136 is
      # <p><slot /></p>
      node = {:component, Module139, [], []}

      assert_error Hologram.MisuseError,
                   "<div> rendered by Hologram.Test.Fixtures.Template.Renderer.Module139 can't be inside the <p> rendered by Hologram.Test.Fixtures.Template.Renderer.Module136, since the browser's HTML parser closes the <p> before it",
                   fn -> render_tree(node, @env, @server) end
    end

    test "an element a stateful component renders into an element another template wrote" do
      # <p><Module134 cid="component_134" /></p>
      node =
        {:element, "p", [], [{:component, Module134, [{"cid", [text: "component_134"]}], []}]}

      assert_error Hologram.MisuseError,
                   "<div> rendered by Hologram.Test.Fixtures.Template.Renderer.Module134 can't be inside the <p> rendered by a template, since the browser's HTML parser closes the <p> before it",
                   fn -> render_tree(node, @env, @server) end
    end

    test "an interpolated value giving text directly inside a table" do
      # <table>{"abc"}</table>
      node = {:element, "table", [], [expression: {"abc"}]}

      assert_error Hologram.MisuseError,
                   "text rendered by a template can't be directly inside the <table> rendered by a template, since the browser's HTML parser moves the text out of the <table>",
                   fn -> render_tree(node, @env, @server) end
    end

    test "an HTML comment inside an element the browser reads as text" do
      # <textarea><!-- a --></textarea>
      node = {:element, "textarea", [], [{:public_comment, [text: " a "]}]}

      assert_error Hologram.MisuseError,
                   "an HTML comment rendered by a template can't be inside the <textarea> rendered by a template, since the browser's HTML parser reads it as text",
                   fn -> render_tree(node, @env, @server) end
    end

    test "an HTML comment inside an element the browser keeps comments in" do
      # <div><!-- a --></div>
      node = {:element, "div", [], [{:public_comment, [text: " a "]}]}

      assert {{:element, "div", [], [{:public_comment, [text: " a "]}]}, _registry, _server} =
               render_tree(node, @env, @server)
    end

    test "a noscript a component renders into a noscript another template wrote" do
      # <noscript><Module214 /></noscript>, where Module214 is <noscript>b</noscript>
      node = {:element, "noscript", [], [{:component, Module214, [], []}]}

      assert_error Hologram.MisuseError,
                   "<noscript> rendered by Hologram.Test.Fixtures.Template.Renderer.Module214 can't be inside the <noscript> rendered by a template, since the browser's HTML parser ends the outer <noscript> at the inner one's end tag",
                   fn -> render_tree(node, @env, @server) end
    end

    test "a noscript in SVG a component renders into a noscript another template wrote" do
      # <noscript><svg><Module214 /></svg></noscript>, where Module214 is <noscript>b</noscript>
      node =
        {:element, "noscript", [], [{:element, "svg", [], [{:component, Module214, [], []}]}]}

      assert_error Hologram.MisuseError,
                   "<noscript> rendered by Hologram.Test.Fixtures.Template.Renderer.Module214 can't be inside the <noscript> rendered by a template, since the browser's HTML parser ends the outer <noscript> at the inner one's end tag",
                   fn -> render_tree(node, @env, @server) end
    end

    test "noscripts next to each other render" do
      # <Module214 /><Module214 />
      nodes = [{:component, Module214, [], []}, {:component, Module214, [], []}]

      assert render_dom(nodes, @env, @server) ==
               {"<noscript>b</noscript><noscript>b</noscript>", %{}, @server}
    end

    test "a value in a script completing the end tag of a noscript around it" do
      # <noscript><div><script>a = "<{"/noscript>"}"</script></div></noscript>
      node =
        {:element, "noscript", [],
         [
           {:element, "div", [],
            [
              {:element, "script", [],
               [text: ~s(a = "<), expression: {"/noscript>"}, text: ~s(")]}
            ]}
         ]}

      assert_error Hologram.MisuseError,
                   ~s("</noscript" in a <script> rendered by a template can't be inside the <noscript> rendered by a template, since the browser's HTML parser ends the <noscript> there),
                   fn -> render_tree(node, @env, @server) end
    end

    test "the end tag of a noscript in a style inside it" do
      # <noscript><style>a::after { content: "</noscript>" }</style></noscript>
      node =
        {:element, "noscript", [],
         [{:element, "style", [], [text: ~s(a::after { content: "</noscript>" })]}]}

      assert_error Hologram.MisuseError,
                   ~s("</noscript" in a <style> rendered by a template can't be inside the <noscript> rendered by a template, since the browser's HTML parser ends the <noscript> there),
                   fn -> render_tree(node, @env, @server) end
    end

    test "the end tag of a noscript in a script in SVG inside it renders" do
      # <noscript><svg><script>a = "</noscript>"</script></svg></noscript>
      node =
        {:element, "noscript", [],
         [{:element, "svg", [], [{:element, "script", [], [text: ~s(a = "</noscript>")]}]}]}

      assert render_dom(node, @env, @server) ==
               {~s(<noscript><svg><script>a = "&lt;/noscript>"</script></svg></noscript>), %{},
                @server}
    end

    test "an element no ancestor is known for that the browser never closes" do
      # <plaintext></plaintext>
      node = {:element, "plaintext", [], []}

      assert_error Hologram.MisuseError,
                   "<plaintext> rendered by a template can't be used, since the browser's HTML parser never closes it, so the rest of the page turns into text",
                   fn -> render_tree(node, @env, @server) end
    end

    test "a valid composition renders" do
      # <div><Module134 /></div>
      node = {:element, "div", [], [{:component, Module134, [], []}]}

      assert render_dom(node, @env, @server) == {"<div><div>card</div></div>", %{}, @server}
    end

    test "whitespace an interpolated value gives directly inside a table renders" do
      # <table>{" "}</table>
      node = {:element, "table", [], [expression: {" "}]}

      assert render_tree(node, @env, @server) ==
               {{:element, "table", [], [text: " "]}, %{}, @server}
    end

    test "the content of a public comment isn't checked" do
      # <table><!-- abc --></table>
      node = {:element, "table", [], [{:public_comment, [text: " abc "]}]}

      assert render_dom(node, @env, @server) == {"<table><!-- abc --></table>", %{}, @server}
    end

    test "an attribute whose value isn't valid UTF-8 counts" do
      # <svg><font color={<<255>>}></font></svg>
      node = {:element, "svg", [], [{:element, "font", [{"color", [expression: {<<255>>}]}], []}]}

      assert_error Hologram.MisuseError,
                   "<font> rendered by a template can't be inside the <svg> rendered by a template, since the browser's HTML parser ends the <svg> before it",
                   fn -> render_tree(node, @env, @server) end
    end

    test "the children of a hologram-fill marker aren't checked" do
      # <p><hologram-fill name="boot_data"><div></div></hologram-fill></p>
      node =
        {:element, "p", [],
         [
           {:element, "hologram-fill", [{"name", [text: "boot_data"]}],
            [{:element, "div", [], []}]}
         ]}

      assert {{:element, "p", [], [{:element, "hologram-fill", _attributes, _children}]}, %{},
              @server} = render_tree(node, @env, @server)
    end

    test "an element in trusted HTML placed into an element a template wrote" do
      # <p>{trust_html("<div>a</div>")}</p>
      node = {:element, "p", [], [expression: {%TrustedHTML{html: "<div>a</div>"}}]}

      assert_error Hologram.MisuseError,
                   "<div> in trusted HTML rendered by a template can't be inside the <p> rendered by a template, since the browser's HTML parser closes the <p> before it",
                   fn -> render_tree(node, @env, @server) end
    end

    test "trusted HTML a component renders into an element another template wrote" do
      # <p><Module133 body={trust_html("<div>a</div>")} /></p>, where Module133 is {@body}
      node =
        {:element, "p", [],
         [
           {:component, Module133, [{"body", [expression: {%TrustedHTML{html: "<div>a</div>"}}]}],
            []}
         ]}

      assert_error Hologram.MisuseError,
                   "<div> in trusted HTML rendered by Hologram.Test.Fixtures.Template.Renderer.Module133 can't be inside the <p> rendered by a template, since the browser's HTML parser closes the <p> before it",
                   fn -> render_tree(node, @env, @server) end
    end

    test "a stray paragraph end tag in trusted HTML placed into a paragraph" do
      # <p>{trust_html("a</p>b")}</p>
      node = {:element, "p", [], [expression: {%TrustedHTML{html: "a</p>b"}}]}

      assert_error Hologram.MisuseError,
                   "<p> in trusted HTML rendered by a template can't be inside the <p> rendered by a template, since the browser's HTML parser closes the <p> before it",
                   fn -> render_tree(node, @env, @server) end
    end

    test "a form in trusted HTML placed directly into a form" do
      # <form>{trust_html("<form><span>a</span></form>")}</form>
      node =
        {:element, "form", [], [expression: {%TrustedHTML{html: "<form><span>a</span></form>"}}]}

      assert_error Hologram.MisuseError,
                   "<form> in trusted HTML rendered by a template can't be inside the <form> rendered by a template, since the browser's HTML parser drops the inner <form> start tag",
                   fn -> render_tree(node, @env, @server) end
    end

    test "a form in trusted HTML placed into a table inside a form" do
      # <form><table>{trust_html("<form></form>")}</table></form>
      node =
        {:element, "form", [],
         [{:element, "table", [], [expression: {%TrustedHTML{html: "<form></form>"}}]}]}

      assert_error Hologram.MisuseError,
                   "<form> in trusted HTML rendered by a template can't be inside the <form> rendered by a template, since the browser's HTML parser drops the inner <form> start tag",
                   fn -> render_tree(node, @env, @server) end
    end

    test "a select in trusted HTML placed directly into a select" do
      # <select>{trust_html("<select><option>a</option></select>")}</select>
      node =
        {:element, "select", [],
         [expression: {%TrustedHTML{html: "<select><option>a</option></select>"}}]}

      assert_error Hologram.MisuseError,
                   "<select> in trusted HTML rendered by a template can't be inside the <select> rendered by a template, since the browser's HTML parser ends the <select> at it and drops the inner one",
                   fn -> render_tree(node, @env, @server) end
    end

    test "an input in trusted HTML placed directly into a select" do
      # <select>{trust_html("<input>")}</select>
      node = {:element, "select", [], [expression: {%TrustedHTML{html: "<input>"}}]}

      assert_error Hologram.MisuseError,
                   "<input> in trusted HTML rendered by a template can't be inside the <select> rendered by a template, since the browser's HTML parser closes the <select> before it",
                   fn -> render_tree(node, @env, @server) end
    end

    test "an element deeper in trusted HTML that closes an element a template wrote" do
      # <p>{trust_html("<b><div>a</div></b>")}</p>
      node = {:element, "p", [], [expression: {%TrustedHTML{html: "<b><div>a</div></b>"}}]}

      assert_error Hologram.MisuseError,
                   "<div> in trusted HTML rendered by a template can't be inside the <p> rendered by a template, since the browser's HTML parser closes the <p> before it",
                   fn -> render_tree(node, @env, @server) end
    end

    test "table rows in trusted HTML placed directly into a table render" do
      # <table>{trust_html("<tr><td>a</td></tr>")}</table>
      node =
        {:element, "table", [], [expression: {%TrustedHTML{html: "<tr><td>a</td></tr>"}}]}

      assert render_tree(node, @env, @server) ==
               {{:element, "table", [], [{:trusted_html, "<tr><td>a</td></tr>"}]}, %{}, @server}
    end

    test "a hidden input starting trusted HTML rows placed into a tbody renders" do
      # <tbody>{trust_html(~s(<input type="hidden"><tr><td>a</td></tr>))}</tbody>
      html = ~s(<input type="hidden"><tr><td>a</td></tr>)
      node = {:element, "tbody", [], [expression: {%TrustedHTML{html: html}}]}

      assert render_tree(node, @env, @server) ==
               {{:element, "tbody", [], [{:trusted_html, html}]}, %{}, @server}
    end

    test "trusted HTML rows starting with a stray tbody end tag placed into a tbody render" do
      # <tbody>{trust_html("</tbody><tr><td>a</td></tr>")}</tbody>
      html = "</tbody><tr><td>a</td></tr>"
      node = {:element, "tbody", [], [expression: {%TrustedHTML{html: html}}]}

      assert render_tree(node, @env, @server) ==
               {{:element, "tbody", [], [{:trusted_html, html}]}, %{}, @server}
    end

    test "trusted HTML starting with a stray svg end tag placed into an SVG element renders" do
      # <svg>{trust_html("</svg><foreignObject><p>a</p></foreignObject>")}</svg>
      html = "</svg><foreignObject><p>a</p></foreignObject>"
      node = {:element, "svg", [], [expression: {%TrustedHTML{html: html}}]}

      assert render_tree(node, @env, @server) ==
               {{:element, "svg", [], [{:trusted_html, html}]}, %{}, @server}
    end

    test "a problem inside trusted HTML itself isn't raised" do
      # <div>{trust_html("<table><form></form></table>")}</div>
      html = "<table><form></form></table>"
      node = {:element, "div", [], [expression: {%TrustedHTML{html: html}}]}

      assert render_tree(node, @env, @server) ==
               {{:element, "div", [], [{:trusted_html, html}]}, %{}, @server}
    end

    test "text in trusted HTML placed directly into a table" do
      # <table>{trust_html("abc")}</table>
      node = {:element, "table", [], [expression: {%TrustedHTML{html: "abc"}}]}

      assert_error Hologram.MisuseError,
                   "text in trusted HTML rendered by a template can't be directly inside the <table> rendered by a template, since the browser's HTML parser moves the text out of the <table>",
                   fn -> render_tree(node, @env, @server) end
    end

    test "an HTML element in trusted HTML placed into an SVG element" do
      # <svg>{trust_html("<p>a</p>")}</svg>
      node = {:element, "svg", [], [expression: {%TrustedHTML{html: "<p>a</p>"}}]}

      assert_error Hologram.MisuseError,
                   "<p> in trusted HTML rendered by a template can't be inside the <svg> rendered by a template, since the browser's HTML parser ends the <svg> before it",
                   fn -> render_tree(node, @env, @server) end
    end

    test "an HTML element in trusted HTML that breaks out of the SVG it starts with" do
      # <svg>{trust_html("<g></g><p>a</p>")}</svg>
      node = {:element, "svg", [], [expression: {%TrustedHTML{html: "<g></g><p>a</p>"}}]}

      assert_error Hologram.MisuseError,
                   "<p> in trusted HTML rendered by a template can't be inside the <svg> rendered by a template, since the browser's HTML parser ends the <svg> before it",
                   fn -> render_tree(node, @env, @server) end
    end

    test "inline content in trusted HTML placed into a paragraph renders" do
      # <p>{trust_html("<b>a</b> b")}</p>
      node = {:element, "p", [], [expression: {%TrustedHTML{html: "<b>a</b> b"}}]}

      assert render_tree(node, @env, @server) ==
               {{:element, "p", [], [{:trusted_html, "<b>a</b> b"}]}, %{}, @server}
    end

    test "an element deeper in trusted HTML that a cell keeps renders" do
      # <table>{trust_html("<tbody><tr><td><div>a</div></td></tr></tbody>")}</table>
      html = "<tbody><tr><td><div>a</div></td></tr></tbody>"
      node = {:element, "table", [], [expression: {%TrustedHTML{html: html}}]}

      assert render_tree(node, @env, @server) ==
               {{:element, "table", [], [{:trusted_html, html}]}, %{}, @server}
    end

    test "the nodes trusted HTML drops aren't checked" do
      # <table>{trust_html("<script>a</script><!-- b -->")}</table>
      html = "<script>a</script><!-- b -->"
      node = {:element, "table", [], [expression: {%TrustedHTML{html: html}}]}

      assert render_tree(node, @env, @server) ==
               {{:element, "table", [], [{:trusted_html, html}]}, %{}, @server}
    end

    test "trusted HTML with no known parent isn't checked" do
      # {trust_html("<tr><td>a</td></tr>")}
      node = {:expression, {%TrustedHTML{html: "<tr><td>a</td></tr>"}}}

      assert render_tree(node, @env, @server) ==
               {{:trusted_html, "<tr><td>a</td></tr>"}, %{}, @server}
    end

    test "a hologram-fill marker isn't checked" do
      # <table><hologram-fill name="boot_data" /></table>
      node =
        {:element, "table", [],
         [{:element, "hologram-fill", [{"name", [text: "boot_data"]}], []}]}

      assert render_tree(node, @env, @server) ==
               {{:element, "table", [],
                 [{:element, "hologram-fill", [{"name", [text: "boot_data"]}], []}]}, %{},
                @server}
    end
  end

  # IMPORTANT!
  # Keep client-side Renderer "name spelling" and server-side Renderer "name spelling" unit tests
  # consistent.
  describe "name spelling" do
    test "spread key with uppercase chars" do
      # <div {...%{tabIndex: 1}}></div>
      node = {:element, "div", [{:spread, {%{tabIndex: 1}}}], []}

      assert_error Hologram.MisuseError,
                   "the tabIndex attribute on the <div> rendered by a template has to be written tabindex in HTML",
                   fn -> render_dom(node, @env, @server) end
    end

    test "spread key spelled the way the parser spells it in SVG, inside SVG" do
      # <svg {...%{viewBox: "0 0 1 1"}}></svg>
      node = {:element, "svg", [{:spread, {%{viewBox: "0 0 1 1"}}}], []}

      assert render_dom(node, @env, @server) ==
               {~s(<svg viewBox="0 0 1 1"></svg>), %{}, @server}
    end

    test "attribute name that lost its case, on a component's top-level element inside SVG" do
      # <div><svg><Module209 /></svg></div>, where Module209 is <path viewbox="0 0 1 1" />
      node = {:element, "div", [], [{:element, "svg", [], [{:component, Module209, [], []}]}]}

      assert_error Hologram.MisuseError,
                   "the viewbox attribute on the <path> rendered by Hologram.Test.Fixtures.Template.Renderer.Module209 has to be written viewBox in SVG",
                   fn -> render_dom(node, @env, @server) end
    end

    test "attribute name spelled the way the parser spells it, on a component's top-level element inside SVG" do
      # <div><svg><Module210 /></svg></div>, where Module210 is <path viewBox="0 0 1 1" />
      node = {:element, "div", [], [{:element, "svg", [], [{:component, Module210, [], []}]}]}

      assert render_dom(node, @env, @server) ==
               {~s(<div><svg><path viewBox="0 0 1 1"></path></svg></div>), %{}, @server}
    end

    test "attribute name spelled the way the parser spells it in SVG, on a component's top-level element outside SVG" do
      # <div><Module210 /></div>, where Module210 is <path viewBox="0 0 1 1" />
      node = {:element, "div", [], [{:component, Module210, [], []}]}

      assert_error Hologram.MisuseError,
                   "the viewBox attribute on the <path> rendered by Hologram.Test.Fixtures.Template.Renderer.Module210 has to be written viewbox in HTML",
                   fn -> render_dom(node, @env, @server) end
    end

    test "attribute name that lost its case, in slot content placed inside SVG" do
      # <Module211><path viewbox="0 0 1 1" /></Module211>, where Module211 is
      # <div><svg><slot /></svg></div>
      node =
        {:component, Module211, [], [{:element, "path", [{"viewbox", [text: "0 0 1 1"]}], []}]}

      assert_error Hologram.MisuseError,
                   "the viewbox attribute on the <path> rendered by a template has to be written viewBox in SVG",
                   fn -> render_dom(node, @env, @server) end
    end

    test "attribute name that lost its case, in slot content passed on through a nested slot inside SVG" do
      # <Module212><path viewbox="0 0 1 1" /></Module212>, where Module212 is
      # <Module213><div><svg><slot /></svg></div></Module213> and Module213 is <slot />
      node =
        {:component, Module212, [], [{:element, "path", [{"viewbox", [text: "0 0 1 1"]}], []}]}

      assert_error Hologram.MisuseError,
                   "the viewbox attribute on the <path> rendered by a template has to be written viewBox in SVG",
                   fn -> render_dom(node, @env, @server) end
    end

    test "attribute name that lost its case, inside a dynamic tag rendered as SVG" do
      # <div><{"svg"}><path viewbox="0 0 1 1" /></{"svg"}></div>
      node =
        {:element, "div", [],
         [
           {:dynamic_tag, {"svg"}, [], [{:element, "path", [{"viewbox", [text: "0 0 1 1"]}], []}]}
         ]}

      assert_error Hologram.MisuseError,
                   "the viewbox attribute on the <path> rendered by a template has to be written viewBox in SVG",
                   fn -> render_dom(node, @env, @server) end
    end

    test "attribute name that lost its case, inside an annotation-xml" do
      # <div><math><annotation-xml encoding="application/x"><mi definitionurl="a"></mi></annotation-xml></math></div>
      mi_node = {:element, "mi", [{"definitionurl", [text: "a"]}], []}

      annotation_xml_node =
        {:element, "annotation-xml", [{"encoding", [text: "application/x"]}], [mi_node]}

      node = {:element, "div", [], [{:element, "math", [], [annotation_xml_node]}]}

      assert_error Hologram.MisuseError,
                   "the definitionurl attribute on the <mi> rendered by a template has to be written definitionURL in MathML",
                   fn -> render_dom(node, @env, @server) end
    end

    test "attribute name on an element that ends SVG content, in slot content placed inside SVG" do
      # <Module211><font color="red" viewbox="0 0 1 1"></font></Module211>, where Module211 is
      # <div><svg><slot /></svg></div>
      font_node =
        {:element, "font", [{"color", [text: "red"]}, {"viewbox", [text: "0 0 1 1"]}], []}

      node = {:component, Module211, [], [font_node]}

      assert_error Hologram.MisuseError,
                   "<font> rendered by a template can't be inside the <svg> rendered by Hologram.Test.Fixtures.Template.Renderer.Module211, since the browser's HTML parser ends the <svg> before it",
                   fn -> render_dom(node, @env, @server) end
    end

    test "nonce spread key with uppercase chars" do
      # <script {...%{NONCE: "a"}}></script>
      node = {:element, "script", [{:spread, {%{NONCE: "a"}}}], []}

      assert_error Hologram.MisuseError,
                   "the NONCE attribute on the <script> rendered by a template has to be written nonce in HTML",
                   fn -> render_dom(node, @env, @server) end
    end

    test "attribute name that lost its case, inside a dynamic tag named window that holds children" do
      # <div><svg><{"window"}><path viewbox="0 0 1 1" /></{"window"}></svg></div>
      path_node = {:element, "path", [{"viewbox", [text: "0 0 1 1"]}], []}

      node =
        {:element, "div", [],
         [{:element, "svg", [], [{:dynamic_tag, {"window"}, [], [path_node]}]}]}

      assert_error Hologram.MisuseError,
                   "the viewbox attribute on the <path> rendered by a template has to be written viewBox in SVG",
                   fn -> render_dom(node, @env, @server) end
    end

    test "attribute name spelled the way the parser spells it in MathML, inside MathML" do
      # <math><{"mi"} definitionURL="a"></{"mi"}></math>
      node =
        {:element, "math", [], [{:dynamic_tag, {"mi"}, [{"definitionURL", [text: "a"]}], []}]}

      assert render_dom(node, @env, @server) ==
               {~s(<math><mi definitionURL="a"></mi></math>), %{}, @server}
    end
  end

  # IMPORTANT!
  # Keep client-side Renderer "elements that can only hold text" and server-side Renderer "elements that
  # can only hold text" unit tests consistent.
  describe "elements that can only hold text" do
    # A script, a JSON script and a style, each written as a dynamic tag holding the given children.
    defp text_only_nodes(children_dom) do
      json_type_attribute = {"type", [text: "application/json"]}

      [
        {"script", {:dynamic_tag, {"script"}, [], children_dom}},
        {"script", {:dynamic_tag, {"script"}, [json_type_attribute], children_dom}},
        {"style", {:dynamic_tag, {"style"}, [], children_dom}}
      ]
    end

    defp assert_refused(children_dom, found) do
      for {tag_name, node} <- text_only_nodes(children_dom) do
        assert_error Hologram.MisuseError,
                     "a <#{tag_name}> element can only hold text, but it has #{found} inside",
                     fn -> render_dom(node, @env, @server) end
      end
    end

    test "element" do
      # <{"script"}>"a<b>{"c"}</b>"</{"script"}>
      element_node = {:element, "b", [], [expression: {"c"}]}

      assert_refused([{:text, ~s'"a'}, element_node, {:text, ~s'"'}], "a <b> element")
    end

    test "script element" do
      # <{"script"}><{"script"}>{"a"}</{"script"}></{"script"}>
      script_node = {:dynamic_tag, {"script"}, [], [expression: {"a"}]}

      assert_refused([script_node], "a <script> element")
    end

    test "style element" do
      # <{"script"}><{"style"}>{"a"}</{"style"}></{"script"}>
      style_node = {:dynamic_tag, {"style"}, [], [expression: {"a"}]}

      assert_refused([style_node], "a <style> element")
    end

    test "public comment" do
      # <{"script"}>{"a"}<!--b {"c"}--></{"script"}>
      comment_node = {:public_comment, [text: "b ", expression: {"c"}]}

      assert_refused([{:expression, {"a"}}, comment_node], "an HTML comment")
    end

    test "doctype" do
      # <{"script"}><!DOCTYPE html></{"script"}>
      assert_refused([{:doctype, "html"}], "a doctype")
    end

    test "element in the template of a component" do
      # <{"script"}><Module94 body="a" /></{"script"}>
      component_node = {:component, Module94, [{"body", [text: "a"]}], []}

      assert_refused([component_node], "a <div> element")
    end

    test "element in the slot content of a component" do
      # <{"script"}><Module8><b></b></Module8></{"script"}>
      component_node = {:component, Module8, [], [{:element, "b", [], []}]}

      assert_refused([component_node], "a <b> element")
    end

    test "names the first one" do
      # <{"script"}><!--a--><b></b></{"script"}>
      assert_refused(
        [{:public_comment, [text: "a"]}, {:element, "b", [], []}],
        "an HTML comment"
      )
    end

    test "trusted HTML is refused first" do
      # <{"script"}><b></b>{trust_html("<i>a</i>")}</{"script"}>
      children_dom = [
        {:element, "b", [], []},
        {:expression, {%TrustedHTML{html: "<i>a</i>"}}}
      ]

      for {tag_name, node} <- text_only_nodes(children_dom) do
        assert_error ArgumentError,
                     "trusted HTML can't be interpolated inside a <#{tag_name}> element, whose content the browser reads as text",
                     fn -> render_dom(node, @env, @server) end
      end
    end

    test "component rendering only text" do
      # <{"script"}><Module8>{"1"}</Module8></{"script"}>
      component_node = {:component, Module8, [], [expression: {"1"}]}

      html =
        [component_node]
        |> text_only_nodes()
        |> Enum.map(fn {_tag_name, node} ->
          {html, %{}, @server} = render_dom(node, @env, @server)
          html
        end)

      assert html == [
               "<script>abc1xyz</script>",
               ~s'<script type="application/json">abc1xyz</script>',
               "<style>abc1xyz</style>"
             ]
    end

    test "tag rendering no node" do
      # <{"script"}>a<window />b</{"script"}>
      node =
        {:dynamic_tag, {"script"}, [], [{:text, "a"}, {:element, "window", [], []}, {:text, "b"}]}

      assert render_dom(node, @env, @server) == {"<script>ab</script>", %{}, @server}
    end
  end

  describe "trusted HTML" do
    test "is markup between the range comments" do
      # <div>{trust_html("<b>bold</b>")}</div>
      node = {:element, "div", [], [expression: {%TrustedHTML{html: "<b>bold</b>"}}]}

      assert render_dom(node, @env, @server) ==
               {"<div><!--hologram-html--><b>bold</b><!--/hologram-html--></div>", %{}, @server}
    end

    test "is normalized when printed" do
      # <div>{trust_html("<b>bold")}</div>
      node = {:element, "div", [], [expression: {%TrustedHTML{html: "<b>bold"}}]}

      assert render_dom(node, @env, @server) ==
               {"<div><!--hologram-html--><b>bold</b><!--/hologram-html--></div>", %{}, @server}
    end

    test "loses its script elements when printed" do
      # <div>{trust_html("a<script>alert(1)</script>")}</div>
      node =
        {:element, "div", [], [expression: {%TrustedHTML{html: "a<script>alert(1)</script>"}}]}

      assert render_dom(node, @env, @server) ==
               {"<div><!--hologram-html-->a<!--/hologram-html--></div>", %{}, @server}
    end

    test "sits among its siblings" do
      # <p>a{trust_html("<b>b</b>")}c</p>
      node =
        {:element, "p", [], [text: "a", expression: {%TrustedHTML{html: "<b>b</b>"}}, text: "c"]}

      assert render_dom(node, @env, @server) ==
               {"<p>a<!--hologram-html--><b>b</b><!--/hologram-html-->c</p>", %{}, @server}
    end

    test "rows under a table parent get the tbody the browser adds" do
      # <table>{trust_html("<tr><td>a</td></tr>")}</table>
      node =
        {:element, "table", [], [expression: {%TrustedHTML{html: "<tr><td>a</td></tr>"}}]}

      assert render_dom(node, @env, @server) ==
               {"<table><!--hologram-html--><tbody><tr><td>a</td></tr></tbody><!--/hologram-html--></table>",
                %{}, @server}
    end

    test "under an SVG parent is SVG content" do
      # <svg>{trust_html(~s(<path d="a"/><path d="b"/>))}</svg>
      node =
        {:element, "svg", [], [expression: {%TrustedHTML{html: ~s(<path d="a"/><path d="b"/>)}}]}

      assert render_dom(node, @env, @server) ==
               {~s(<svg><!--hologram-html--><path d="a"></path><path d="b"></path><!--/hologram-html--></svg>),
                %{}, @server}
    end

    test "under an SVG foreignObject parent is HTML content" do
      # <svg><foreignObject>{trust_html("<p>a<br>b</p>")}</foreignObject></svg>
      node =
        {:element, "svg", [],
         [
           {:element, "foreignObject", [], [expression: {%TrustedHTML{html: "<p>a<br>b</p>"}}]}
         ]}

      assert render_dom(node, @env, @server) ==
               {"<svg><foreignObject><!--hologram-html--><p>a<br>b</p><!--/hologram-html--></foreignObject></svg>",
                %{}, @server}
    end

    test "under a MathML parent is MathML content" do
      # <math>{trust_html("<style>a>b</style>")}</math>
      node = {:element, "math", [], [expression: {%TrustedHTML{html: "<style>a>b</style>"}}]}

      assert render_dom(node, @env, @server) ==
               {"<math><!--hologram-html--><style>a&gt;b</style><!--/hologram-html--></math>",
                %{}, @server}
    end

    test "under a template parent keeps table rows" do
      # <template>{trust_html("<tr><td>a</td></tr>")}</template>
      node =
        {:element, "template", [], [expression: {%TrustedHTML{html: "<tr><td>a</td></tr>"}}]}

      assert render_dom(node, @env, @server) ==
               {"<template><!--hologram-html--><tr><td>a</td></tr><!--/hologram-html--></template>",
                %{}, @server}
    end

    test "under a MathML text integration point parent is HTML content" do
      # <math><mi>{trust_html("<style>a>b</style>")}</mi></math>
      node =
        {:element, "math", [],
         [{:element, "mi", [], [expression: {%TrustedHTML{html: "<style>a>b</style>"}}]}]}

      assert render_dom(node, @env, @server) ==
               {"<math><mi><!--hologram-html--><style>a>b</style><!--/hologram-html--></mi></math>",
                %{}, @server}
    end

    test "under an annotation-xml parent with an HTML encoding is HTML content" do
      # <math><annotation-xml encoding="text/html">{trust_html("<style>a>b</style>")}</annotation-xml></math>
      node =
        {:element, "math", [],
         [
           {:element, "annotation-xml", [{"encoding", [text: "text/html"]}],
            [expression: {%TrustedHTML{html: "<style>a>b</style>"}}]}
         ]}

      assert render_dom(node, @env, @server) ==
               {~s(<math><annotation-xml encoding="text/html"><!--hologram-html--><style>a>b</style><!--/hologram-html--></annotation-xml></math>),
                %{}, @server}
    end

    test "under an annotation-xml parent with a valueless encoding attribute" do
      # <math><annotation-xml encoding>{trust_html("<mi>x</mi>")}</annotation-xml></math>
      node =
        {:element, "math", [],
         [
           {:element, "annotation-xml", [{"encoding", []}],
            [expression: {%TrustedHTML{html: "<mi>x</mi>"}}]}
         ]}

      assert render_dom(node, @env, @server) ==
               {"<math><annotation-xml encoding><!--hologram-html--><mi>x</mi><!--/hologram-html--></annotation-xml></math>",
                %{}, @server}
    end

    test "is passed to a component as a prop" do
      # <Module94 body={trust_html("<b>bold</b>")} />
      node =
        {:component, Module94, [{"body", [expression: {%TrustedHTML{html: "<b>bold</b>"}}]}], []}

      assert render_dom(node, @env, @server) ==
               {"<div><!--hologram-html--><b>bold</b><!--/hologram-html--></div>", %{}, @server}
    end

    test "can't be interpolated inside an element whose content is text" do
      for tag_name <- ~w(iframe noembed noframes noscript script style textarea title xmp) do
        node = {:element, tag_name, [], [expression: {%TrustedHTML{html: "<b>bold</b>"}}]}

        assert_raise ArgumentError,
                     "trusted HTML can't be interpolated inside a <#{tag_name}> element, whose content the browser reads as text",
                     fn -> render_dom(node, @env, @server) end
      end
    end

    # A <plaintext> is refused as soon as it's rendered, except below a <noscript>, whose content
    # isn't checked.
    test "can't be interpolated inside a plaintext element" do
      # <noscript><plaintext>{trust_html("<b>bold</b>")}</plaintext></noscript>
      node =
        {:element, "noscript", [],
         [{:element, "plaintext", [], [expression: {%TrustedHTML{html: "<b>bold</b>"}}]}]}

      assert_raise ArgumentError,
                   "trusted HTML can't be interpolated inside a <plaintext> element, whose content the browser reads as text",
                   fn -> render_dom(node, @env, @server) end
    end

    test "can't be interpolated inside an element nested in an element whose content is text" do
      # <noscript><div>{trust_html("<b>bold</b>")}</div></noscript>
      node =
        {:element, "noscript", [],
         [{:element, "div", [], [expression: {%TrustedHTML{html: "<b>bold</b>"}}]}]}

      assert_raise ArgumentError,
                   "trusted HTML can't be interpolated inside a <noscript> element, whose content the browser reads as text",
                   fn -> render_dom(node, @env, @server) end
    end

    test "can't reach an element whose content is text through a component" do
      # <textarea><Module133 body={trust_html("<b>bold</b>")} /></textarea>
      node =
        {:element, "textarea", [],
         [
           {:component, Module133, [{"body", [expression: {%TrustedHTML{html: "<b>bold</b>"}}]}],
            []}
         ]}

      assert_raise ArgumentError,
                   "trusted HTML can't be interpolated inside a <textarea> element, whose content the browser reads as text",
                   fn -> render_dom(node, @env, @server) end
    end

    test "can't reach an element whose content is text through a slot" do
      # <Module95>{trust_html("<b>bold</b>")}</Module95>
      node = {:component, Module95, [], [expression: {%TrustedHTML{html: "<b>bold</b>"}}]}

      assert_raise ArgumentError,
                   "trusted HTML can't be interpolated inside a <textarea> element, whose content the browser reads as text",
                   fn -> render_dom(node, @env, @server) end
    end

    test "can't be interpolated inside a dynamic tag whose content is text" do
      # <{"title"}>{trust_html("<b>bold</b>")}</{"title"}>
      node =
        {:dynamic_tag, {"title"}, [], [expression: {%TrustedHTML{html: "<b>bold</b>"}}]}

      assert_raise ArgumentError,
                   "trusted HTML can't be interpolated inside a <title> element, whose content the browser reads as text",
                   fn -> render_dom(node, @env, @server) end
    end

    test "can't be interpolated in an attribute value" do
      # <div class={trust_html("<b>bold</b>")}></div>
      node =
        {:element, "div", [{"class", [expression: {%TrustedHTML{html: "<b>bold</b>"}}]}], []}

      assert_raise ArgumentError,
                   "trusted HTML can't be interpolated in an attribute value or in a prop value made of several parts, only as an element's content",
                   fn -> render_dom(node, @env, @server) end
    end

    test "can't be interpolated in an attribute value made of several parts" do
      # <div class="a {trust_html("<b>bold</b>")}"></div>
      node =
        {:element, "div",
         [{"class", [text: "a ", expression: {%TrustedHTML{html: "<b>bold</b>"}}]}], []}

      assert_raise ArgumentError,
                   "trusted HTML can't be interpolated in an attribute value or in a prop value made of several parts, only as an element's content",
                   fn -> render_dom(node, @env, @server) end
    end

    test "can't be interpolated in an attribute spread" do
      # <div {...%{title: trust_html("<b>bold</b>")}}></div>
      node =
        {:element, "div", [{:spread, {%{title: %TrustedHTML{html: "<b>bold</b>"}}}}], []}

      assert_raise ArgumentError,
                   "trusted HTML can't be interpolated in an attribute value or in a prop value made of several parts, only as an element's content",
                   fn -> render_dom(node, @env, @server) end
    end

    test "can't be interpolated in a prop value made of several parts" do
      # <Module94 body="a {trust_html("<b>bold</b>")}" />
      node =
        {:component, Module94,
         [{"body", [text: "a ", expression: {%TrustedHTML{html: "<b>bold</b>"}}]}], []}

      assert_raise ArgumentError,
                   "trusted HTML can't be interpolated in an attribute value or in a prop value made of several parts, only as an element's content",
                   fn -> render_dom(node, @env, @server) end
    end

    test "can't be interpolated inside an HTML comment" do
      # <!--{trust_html("<b>bold</b>")}-->
      node = {:public_comment, [expression: {%TrustedHTML{html: "<b>bold</b>"}}]}

      assert_raise ArgumentError,
                   "trusted HTML can't be interpolated inside an HTML comment, only as an element's content",
                   fn -> render_dom(node, @env, @server) end
    end

    test "can't reach an HTML comment through a component" do
      # <!--<Module94 body={trust_html("<b>bold</b>")} />-->
      node =
        {:public_comment,
         [
           {:component, Module94, [{"body", [expression: {%TrustedHTML{html: "<b>bold</b>"}}]}],
            []}
         ]}

      assert_raise ArgumentError,
                   "trusted HTML can't be interpolated inside an HTML comment, only as an element's content",
                   fn -> render_dom(node, @env, @server) end
    end

    test "can't be interpolated inside an element inside an HTML comment" do
      # <!--<div>{trust_html("<b>bold</b>")}</div>-->
      node =
        {:public_comment,
         [{:element, "div", [], [expression: {%TrustedHTML{html: "<b>bold</b>"}}]}]}

      assert_raise ArgumentError,
                   "trusted HTML can't be interpolated inside an HTML comment, only as an element's content",
                   fn -> render_dom(node, @env, @server) end
    end
  end

  describe "Phoenix.HTML safe tuple" do
    test "can't be interpolated as an element's content" do
      # <div>{Phoenix.HTML.raw("<b>bold</b>")}</div>
      node = {:element, "div", [], [expression: {{:safe, "<b>bold</b>"}}]}

      assert_raise ArgumentError,
                   "Phoenix.HTML safe tuples aren't supported in Hologram templates, use trust_html/1 instead",
                   fn -> render_dom(node, @env, @server) end
    end

    test "can't be interpolated in a prop value made of several parts" do
      # <Module94 body="a {Phoenix.HTML.raw("x")}" />
      node = {:component, Module94, [{"body", [text: "a ", expression: {{:safe, "x"}}]}], []}

      assert_raise ArgumentError,
                   "Phoenix.HTML safe tuples aren't supported in Hologram templates, use trust_html/1 instead",
                   fn -> render_dom(node, @env, @server) end
    end

    test "can't be interpolated inside a script element" do
      # <script>{Phoenix.HTML.raw("x")}</script>
      node = {:element, "script", [], [expression: {{:safe, "x"}}]}

      assert_raise ArgumentError,
                   "Phoenix.HTML safe tuples aren't supported in Hologram templates, use trust_html/1 instead",
                   fn -> render_dom(node, @env, @server) end
    end

    test "can't be interpolated in an attribute value" do
      # <div class={Phoenix.HTML.raw("x")}></div>
      node = {:element, "div", [{"class", [expression: {{:safe, "x"}}]}], []}

      assert_raise ArgumentError,
                   "Phoenix.HTML safe tuples aren't supported in Hologram templates, use trust_html/1 instead",
                   fn -> render_dom(node, @env, @server) end
    end
  end

  describe "stringify_for_script_interpolation/1" do
    test "atom, non-boolean and non-nil" do
      assert stringify_for_script_interpolation(:abc) == "abc"
    end

    test "atom, true" do
      assert stringify_for_script_interpolation(true) == "true"
    end

    test "atom, false" do
      assert stringify_for_script_interpolation(false) == "false"
    end

    test "atom, nil" do
      assert stringify_for_script_interpolation(nil) == ""
    end

    test "bitstring, binary" do
      assert stringify_for_script_interpolation(<<97, 98, 99>>) == "abc"
    end

    test "bitstring, non-binary" do
      assert_error Protocol.UndefinedError,
                   ~r/protocol String.Chars not implemented for/,
                   fn ->
                     stringify_for_script_interpolation(<<97::6, 98::4>>)
                   end
    end

    test "float" do
      assert stringify_for_script_interpolation(1.23) == "1.23"
    end

    test "function, anonymous" do
      assert_error Protocol.UndefinedError,
                   ~r/protocol String.Chars not implemented for/,
                   fn ->
                     stringify_for_script_interpolation(fn x, y -> x + y end)
                   end
    end

    test "function, captured" do
      assert_error Protocol.UndefinedError,
                   ~r/protocol String.Chars not implemented for/,
                   fn ->
                     stringify_for_script_interpolation(&Map.put/3)
                   end
    end

    test "integer" do
      assert stringify_for_script_interpolation(123) == "123"
    end

    test "list, strings" do
      assert stringify_for_script_interpolation(["ab", "cd"]) == "abcd"
    end

    test "list, Unicode code points" do
      assert stringify_for_script_interpolation([97, 98, 99]) == "abc"
    end

    test "list, not stringifiable" do
      assert_error ArgumentError, ~r/cannot convert the given list to a string/, fn ->
        stringify_for_script_interpolation([1, nil, 2])
      end
    end

    test "map, atom keys" do
      assert_error Protocol.UndefinedError,
                   ~r/protocol String.Chars not implemented for/,
                   fn ->
                     stringify_for_script_interpolation(%{a: 1, b: 2})
                   end
    end

    test "map, mixed keys" do
      assert_error Protocol.UndefinedError,
                   ~r/protocol String.Chars not implemented for/,
                   fn ->
                     stringify_for_script_interpolation(%{:a => 1, "b" => nil, 2 => 3})
                   end
    end

    test "PID" do
      assert_error Protocol.UndefinedError,
                   ~r/protocol String.Chars not implemented for/,
                   fn ->
                     stringify_for_script_interpolation(pid("0.11.222"))
                   end
    end

    test "port" do
      assert_error Protocol.UndefinedError,
                   ~r/protocol String.Chars not implemented for/,
                   fn ->
                     stringify_for_script_interpolation(port("0.11"))
                   end
    end

    test "reference" do
      assert_error Protocol.UndefinedError,
                   ~r/protocol String.Chars not implemented for/,
                   fn ->
                     stringify_for_script_interpolation(ref("0.1.2.3"))
                   end
    end

    test "struct, having String.Chars protocol implementation" do
      value = %Version{major: 1, minor: 2, patch: 3}

      assert stringify_for_script_interpolation(value) == "1.2.3"
    end

    test "struct, not having String.Chars protocol implementation" do
      assert_error Protocol.UndefinedError,
                   ~r/protocol String.Chars not implemented for/,
                   fn ->
                     stringify_for_script_interpolation(MapSet.new([1, 2, 3]))
                   end
    end

    test "tuple" do
      assert_error Protocol.UndefinedError,
                   ~r/protocol String.Chars not implemented for/,
                   fn ->
                     stringify_for_script_interpolation({97, 98, 99})
                   end
    end

    test "backslash char" do
      assert stringify_for_script_interpolation("\\") == "\\\\"
    end

    test "double quote char" do
      assert stringify_for_script_interpolation("\"") == "\\\""
    end

    test "single quote char" do
      assert stringify_for_script_interpolation("'") == "\\'"
    end

    test "backtick char" do
      assert stringify_for_script_interpolation("`") == "\\`"
    end

    test "dollar char" do
      assert stringify_for_script_interpolation("$") == "\\$"
    end

    test "line feed char" do
      assert stringify_for_script_interpolation("\n") == "\\n"
    end

    test "carriage return char" do
      assert stringify_for_script_interpolation("\r") == "\\r"
    end

    test "null char" do
      assert stringify_for_script_interpolation(<<0>>) == "\\u{0}"
    end

    test "less-than char" do
      assert stringify_for_script_interpolation("<") == "\\u{3C}"
    end

    test "closing script tag" do
      # An unescaped "<" would end the script element the value is written into.
      assert stringify_for_script_interpolation("</script>") == "\\u{3C}/script>"
    end

    test "template literal expression opener" do
      # Inside a template literal an unescaped "${" would run what follows it as code.
      assert stringify_for_script_interpolation("${x}") == "\\${x}"
    end

    test "greater-than and ampersand chars travel as themselves" do
      assert stringify_for_script_interpolation("a > b & c") == "a > b & c"
    end

    test "non-ASCII text travels as itself" do
      assert stringify_for_script_interpolation("全息图") == "全息图"
    end

    test "text around escaped chars is kept" do
      assert stringify_for_script_interpolation(~s(say "hi" <b>)) == ~S(say \"hi\" \u{3C}b>)
    end
  end

  describe "stringify_for_style_interpolation/1" do
    test "atom, non-boolean and non-nil" do
      assert stringify_for_style_interpolation(:abc) == "abc"
    end

    test "atom, true" do
      assert stringify_for_style_interpolation(true) == "true"
    end

    test "atom, false" do
      assert stringify_for_style_interpolation(false) == "false"
    end

    test "atom, nil" do
      assert stringify_for_style_interpolation(nil) == ""
    end

    test "bitstring, binary" do
      assert stringify_for_style_interpolation(<<97, 98, 99>>) == "abc"
    end

    test "bitstring, non-binary" do
      assert_error Protocol.UndefinedError,
                   ~r/protocol String.Chars not implemented for/,
                   fn ->
                     stringify_for_style_interpolation(<<97::6, 98::4>>)
                   end
    end

    test "float" do
      assert stringify_for_style_interpolation(1.23) == "1.23"
    end

    test "function, anonymous" do
      assert_error Protocol.UndefinedError,
                   ~r/protocol String.Chars not implemented for/,
                   fn ->
                     stringify_for_style_interpolation(fn x, y -> x + y end)
                   end
    end

    test "function, captured" do
      assert_error Protocol.UndefinedError,
                   ~r/protocol String.Chars not implemented for/,
                   fn ->
                     stringify_for_style_interpolation(&Map.put/3)
                   end
    end

    test "integer" do
      assert stringify_for_style_interpolation(123) == "123"
    end

    test "list, strings" do
      assert stringify_for_style_interpolation(["ab", "cd"]) == "abcd"
    end

    test "list, Unicode code points" do
      assert stringify_for_style_interpolation([97, 98, 99]) == "abc"
    end

    test "list, not stringifiable" do
      assert_error ArgumentError, ~r/cannot convert the given list to a string/, fn ->
        stringify_for_style_interpolation([1, nil, 2])
      end
    end

    test "map, atom keys" do
      assert_error Protocol.UndefinedError,
                   ~r/protocol String.Chars not implemented for/,
                   fn ->
                     stringify_for_style_interpolation(%{a: 1, b: 2})
                   end
    end

    test "map, mixed keys" do
      assert_error Protocol.UndefinedError,
                   ~r/protocol String.Chars not implemented for/,
                   fn ->
                     stringify_for_style_interpolation(%{:a => 1, "b" => nil, 2 => 3})
                   end
    end

    test "PID" do
      assert_error Protocol.UndefinedError,
                   ~r/protocol String.Chars not implemented for/,
                   fn ->
                     stringify_for_style_interpolation(pid("0.11.222"))
                   end
    end

    test "port" do
      assert_error Protocol.UndefinedError,
                   ~r/protocol String.Chars not implemented for/,
                   fn ->
                     stringify_for_style_interpolation(port("0.11"))
                   end
    end

    test "reference" do
      assert_error Protocol.UndefinedError,
                   ~r/protocol String.Chars not implemented for/,
                   fn ->
                     stringify_for_style_interpolation(ref("0.1.2.3"))
                   end
    end

    test "struct, having String.Chars protocol implementation" do
      value = %Version{major: 1, minor: 2, patch: 3}

      assert stringify_for_style_interpolation(value) == "1.2.3"
    end

    test "struct, not having String.Chars protocol implementation" do
      assert_error Protocol.UndefinedError,
                   ~r/protocol String.Chars not implemented for/,
                   fn ->
                     stringify_for_style_interpolation(MapSet.new([1, 2, 3]))
                   end
    end

    test "tuple" do
      assert_error Protocol.UndefinedError,
                   ~r/protocol String.Chars not implemented for/,
                   fn ->
                     stringify_for_style_interpolation({97, 98, 99})
                   end
    end

    test "backslash char" do
      assert stringify_for_style_interpolation("\\") == "\\\\"
    end

    test "double quote char" do
      assert stringify_for_style_interpolation("\"") == "\\\""
    end

    test "single quote char" do
      assert stringify_for_style_interpolation("'") == "\\'"
    end

    test "line feed char" do
      assert stringify_for_style_interpolation("\n") == "\\00000A "
    end

    test "carriage return char" do
      assert stringify_for_style_interpolation("\r") == "\\00000D "
    end

    test "form feed char" do
      # CSS preprocessing folds a form feed into a newline, which a string literal can't hold.
      assert stringify_for_style_interpolation("\f") == "\\00000C "
    end

    test "null char" do
      assert stringify_for_style_interpolation(<<0>>) == "\\00FFFD "
    end

    test "less-than char" do
      assert stringify_for_style_interpolation("<") == "\\00003C "
    end

    test "closing style tag" do
      # An unescaped "<" would end the style element the value is written into.
      assert stringify_for_style_interpolation("</style>") == "\\00003C /style>"
    end

    test "backtick and dollar chars travel as themselves" do
      assert stringify_for_style_interpolation("`${x}") == "`${x}"
    end

    test "greater-than and ampersand chars travel as themselves" do
      # A child combinator in an interpolated selector is the point of the issue this covers.
      assert stringify_for_style_interpolation("a > b & c") == "a > b & c"
    end

    test "space after an escaped char is kept" do
      # The escape carries a space of its own, which the CSS tokenizer eats instead of this one.
      assert stringify_for_style_interpolation("a< b") == "a\\00003C  b"
    end

    test "hex digit after an escaped char is not absorbed" do
      assert stringify_for_style_interpolation("<a") == "\\00003C a"
    end

    test "non-ASCII text travels as itself" do
      assert stringify_for_style_interpolation("全息图") == "全息图"
    end

    test "text around escaped chars is kept" do
      assert stringify_for_style_interpolation(~s(say "hi" <b>)) == ~S(say \"hi\" \00003C b>)
    end
  end

  describe "boot_data_element/2" do
    test "a JSON data block carrying the CSP nonce" do
      assert Renderer.boot_data_element(%{csrfToken: "abc"}, @csp_nonce) ==
               ~s(<script nonce="#{@csp_nonce}" type="application/json" id="hologram-boot-data">) <>
                 ~s({"csrfToken":"abc"}</script>)
    end

    test "no nonce when there is none" do
      assert Renderer.boot_data_element(%{csrfToken: "abc"}, nil) ==
               ~s(<script type="application/json" id="hologram-boot-data">{"csrfToken":"abc"}</script>)
    end

    test "escapes every < so the text cannot end the element or open a comment in it" do
      text = "</script><!--<script>"

      result = Renderer.boot_data_element(%{text: text}, @csp_nonce)

      assert result ==
               ~s(<script nonce="#{@csp_nonce}" type="application/json" id="hologram-boot-data">) <>
                 ~S({"text":"\u003C/script>\u003C!--\u003Cscript>"}</script>)

      [_full_match, json] = Regex.run(~r'id="hologram-boot-data">(.*)</script>$', result)

      assert Jason.decode!(json) == %{"text" => text}
    end

    test "escapes every < inside a serialized term nested as a JSON value" do
      term = %{text: "</script>"}

      fragment =
        term
        |> Serializer.serialize!()
        |> Jason.Fragment.new()

      result = Renderer.boot_data_element(%{pageParams: fragment}, @csp_nonce)

      assert result ==
               ~s(<script nonce="#{@csp_nonce}" type="application/json" id="hologram-boot-data">) <>
                 ~S({"pageParams":[4,{"t":"m","d":[["atext","s\u003C/script>"]]}]}</script>)

      [_full_match, json] = Regex.run(~r'id="hologram-boot-data">(.*)</script>$', result)

      assert json
             |> Jason.decode!()
             |> Map.fetch!("pageParams")
             |> Jason.encode!()
             |> Deserializer.deserialize() == term
    end

    test "leaves a $ as it is" do
      assert Renderer.boot_data_element(%{text: "$BOOT_DATA_PLACEHOLDER"}, nil) ==
               ~s(<script type="application/json" id="hologram-boot-data">) <>
                 ~s({"text":"$BOOT_DATA_PLACEHOLDER"}</script>)
    end

    test "escapes a < that follows a backslash" do
      text = ~S(\</script>)

      result = Renderer.boot_data_element(%{text: text}, @csp_nonce)

      assert result ==
               ~s(<script nonce="#{@csp_nonce}" type="application/json" id="hologram-boot-data">) <>
                 ~S({"text":"\\\u003C/script>"}</script>)

      [_full_match, json] = Regex.run(~r'id="hologram-boot-data">(.*)</script>$', result)

      assert Jason.decode!(json) == %{"text" => text}
    end
  end

  describe "chunk_script_tags/2" do
    test "a script tag per chunk" do
      assert Renderer.chunk_script_tags(["AAAAAAAA", "BBBBBBBB"], nil) ==
               ~s'<script async src="/hologram/chunk-AAAAAAAA.js"></script>' <>
                 ~s'<script async src="/hologram/chunk-BBBBBBBB.js"></script>'
    end

    test "no script tag when no chunks are provided" do
      assert Renderer.chunk_script_tags([], nil) == ""
    end

    test "the CSP nonce on each chunk script tag" do
      assert Renderer.chunk_script_tags(["AAAAAAAA", "BBBBBBBB"], @csp_nonce) ==
               ~s'<script nonce="#{@csp_nonce}" async src="/hologram/chunk-AAAAAAAA.js"></script>' <>
                 ~s'<script nonce="#{@csp_nonce}" async src="/hologram/chunk-BBBBBBBB.js"></script>'
    end
  end

  describe "data_model_script_tag/2" do
    test "the script tag of the data model bundle" do
      assert Renderer.data_model_script_tag("/hologram/data-model-AAAAAAAA.js", nil) ==
               ~s'<script async src="/hologram/data-model-AAAAAAAA.js"></script>'
    end

    test "the CSP nonce on the script tag" do
      assert Renderer.data_model_script_tag("/hologram/data-model-AAAAAAAA.js", @csp_nonce) ==
               ~s'<script nonce="#{@csp_nonce}" async src="/hologram/data-model-AAAAAAAA.js"></script>'
    end

    test "no script tag for a build with no data model bundle" do
      assert Renderer.data_model_script_tag(nil, @csp_nonce) == ""
    end
  end

  describe "encode_tree/1" do
    test "text node" do
      tree = {:text, "abc < xyz"}

      assert encode_tree(tree) == ["abc < xyz"]
    end

    test "doctype node" do
      tree = {:doctype, "html"}

      assert encode_tree(tree) == [["d", "html"]]
    end

    test "element node, without attributes or children" do
      tree = {:element, "div", [], []}

      assert encode_tree(tree) == [["div", [], []]]
    end

    test "element node, with attribute" do
      # <div class="big"></div>
      tree = {:element, "div", [{"class", [text: "big"]}], []}

      assert encode_tree(tree) == [["div", ["class", "big"], []]]
    end

    test "element node, with boolean attribute" do
      # <input disabled />
      tree = {:element, "input", [{"disabled", []}], []}

      assert encode_tree(tree) == [["input", ["disabled", nil], []]]
    end

    test "element node, with multiple attributes" do
      # <div class="big" hidden id="abc"></div>
      tree =
        {:element, "div", [{"class", [text: "big"]}, {"hidden", []}, {"id", [text: "abc"]}], []}

      assert encode_tree(tree) == [["div", ["class", "big", "hidden", nil, "id", "abc"], []]]
    end

    test "element node, with element key" do
      # The $key attribute travels, unlike in the HTML projection: it is what carries element
      # identity across a navigation.
      tree = {:element, "div", [{"$key", [text: "k1:0"]}], []}

      assert encode_tree(tree) == [["div", ["$key", "k1:0"], []]]
    end

    test "element node, with children" do
      # <div>abc<span></span></div>
      tree = {:element, "div", [], [{:text, "abc"}, {:element, "span", [], []}]}

      assert encode_tree(tree) == [["div", [], ["abc", ["span", [], []]]]]
    end

    test "element node, nested" do
      # <div><span><b>abc</b></span></div>
      tree =
        {:element, "div", [], [{:element, "span", [], [{:element, "b", [], [{:text, "abc"}]}]}]}

      assert encode_tree(tree) == [["div", [], [["span", [], [["b", [], ["abc"]]]]]]]
    end

    test "element node, void with children" do
      # A void element keeps the children the tree gave it, unlike in the HTML projection.
      tree = {:element, "br", [], [{:text, "abc"}]}

      assert encode_tree(tree) == [["br", [], ["abc"]]]
    end

    test "public comment node" do
      # <!--abc-->
      tree = {:public_comment, [{:text, "abc"}]}

      assert encode_tree(tree) == [["c", ["abc"]]]
    end

    test "public comment node, with multiple children" do
      # <!--abc<div></div>-->
      tree = {:public_comment, [{:text, "abc"}, {:element, "div", [], []}]}

      assert encode_tree(tree) == [["c", ["abc", ["div", [], []]]]]
    end

    test "trusted HTML node" do
      # {trust_html("<b>bold")}
      tree = {:trusted_html, "<b>bold"}

      assert encode_tree(tree) == [["h", "<b>bold"]]
    end

    test "node list" do
      tree = [{:text, "abc"}, {:element, "div", [], []}, {:doctype, "html"}]

      assert encode_tree(tree) == ["abc", ["div", [], []], ["d", "html"]]
    end

    test "empty node list" do
      assert encode_tree([]) == []
    end

    test "single node is wrapped in a list" do
      # The result is always a list, so the client never has to tell a node apart from a list.
      assert encode_tree({:text, "abc"}) == ["abc"]
    end

    test "nil tree" do
      # A <window> or <document> tag renders to no node at all.
      assert encode_tree(nil) == []
    end

    test "text that isn't valid UTF-8" do
      tree = {:text, <<"a", 0xFF, "b">>}

      assert encode_tree(tree) == ["a\uFFFDb"]
    end

    test "text with a cut-off character" do
      # The two bytes left of the three-byte character make one replacement, as in a browser.
      tree = {:text, <<"a", 0xE2, 0x82, "b">>}

      assert encode_tree(tree) == ["a\uFFFDb"]
    end

    test "valid text with multi-byte characters" do
      tree = {:text, "ą€😀\uFFFD"}

      assert encode_tree(tree) == ["ą€😀\uFFFD"]
    end

    test "doctype content that isn't valid UTF-8" do
      tree = {:doctype, <<"html", 0xFF>>}

      assert encode_tree(tree) == [["d", "html\uFFFD"]]
    end

    test "tag name that isn't valid UTF-8" do
      tree = {:element, <<"my-", 0xFF>>, [], []}

      assert encode_tree(tree) == [["my-\uFFFD", [], []]]
    end

    test "attribute name that isn't valid UTF-8" do
      tree = {:element, "div", [{<<"a", 0xFF>>, [text: "x"]}, {<<"b", 0xFF>>, []}], []}

      assert encode_tree(tree) == [["div", ["a\uFFFD", "x", "b\uFFFD", nil], []]]
    end

    test "attribute value that isn't valid UTF-8" do
      tree = {:element, "div", [{"title", [text: <<"a", 0xFF, "b">>]}], []}

      assert encode_tree(tree) == [["div", ["title", "a\uFFFDb"], []]]
    end

    test "text in a public comment that isn't valid UTF-8" do
      tree = {:public_comment, [{:text, <<"a", 0xFF, "b">>}]}

      assert encode_tree(tree) == [["c", ["a\uFFFDb"]]]
    end

    test "trusted HTML that isn't valid UTF-8" do
      tree = {:trusted_html, <<"<b>", 0xFF, "</b>">>}

      assert encode_tree(tree) == [["h", "<b>\uFFFD</b>"]]
    end

    test "result survives JSON encoding" do
      tree = [
        {:doctype, "html"},
        {:element, "div", [{"class", [text: "big"]}, {"hidden", []}],
         [{:text, "abc"}, {:public_comment, [{:text, " x "}]}]}
      ]

      encoded =
        tree
        |> encode_tree()
        |> JSON.encode!()

      assert encoded ==
               ~s([["d","html"],["div",["class","big","hidden",null],["abc",["c",[" x "]]]]])
    end
  end

  describe "print_dom/1" do
    test "text node" do
      dom = {:text, "abc < xyz"}

      assert print_dom(dom) == "abc &lt; xyz"
    end

    test "text node, inside script element" do
      # <script>abc < xyz</script>
      dom = {:element, "script", [], [{:text, "abc < xyz"}]}

      assert print_dom(dom) == "<script>abc < xyz</script>"
    end

    test "text node, inside style element" do
      # <style>a > b & c</style>
      dom = {:element, "style", [], [{:text, "a > b & c"}]}

      assert print_dom(dom) == "<style>a > b & c</style>"
    end

    for tag_name <- ["script", "style"] do
      test "text node, inside #{tag_name} element in SVG" do
        # <svg><g><style>a < b > c & "d" 'e'</style></g></svg>
        dom =
          {:element, "svg", [],
           [
             {:element, "g", [],
              [{:element, unquote(tag_name), [], [{:text, ~s(a < b > c & "d" 'e')}]}]}
           ]}

        assert print_dom(dom) ==
                 ~s(<svg><g><#{unquote(tag_name)}>a &lt; b > c &amp; "d" 'e'</#{unquote(tag_name)}></g></svg>)
      end

      test "text node with a carriage return, inside #{tag_name} element in SVG" do
        # <svg><style>a&#13;b</style></svg>
        dom = {:element, "svg", [], [{:element, unquote(tag_name), [], [{:text, "a\rb"}]}]}

        assert print_dom(dom) ==
                 "<svg><#{unquote(tag_name)}>a&#13;b</#{unquote(tag_name)}></svg>"
      end

      test "text node, inside #{tag_name} element in MathML" do
        # <math><style>a < b & c</style></math>
        dom =
          {:element, "math", [], [{:element, unquote(tag_name), [], [{:text, "a < b & c"}]}]}

        assert print_dom(dom) ==
                 "<math><#{unquote(tag_name)}>a &lt; b &amp; c</#{unquote(tag_name)}></math>"
      end

      test "text node, inside #{tag_name} element in foreignObject" do
        # <svg><foreignObject><style>a < b & c</style></foreignObject></svg>
        dom =
          {:element, "svg", [],
           [
             {:element, "foreignObject", [],
              [{:element, unquote(tag_name), [], [{:text, "a < b & c"}]}]}
           ]}

        assert print_dom(dom) ==
                 "<svg><foreignObject><#{unquote(tag_name)}>a < b & c</#{unquote(tag_name)}></foreignObject></svg>"
      end

      test "text node, inside #{tag_name} element in a MathML text integration point" do
        # <math><mi><style>a < b & c</style></mi></math>
        dom =
          {:element, "math", [],
           [
             {:element, "mi", [], [{:element, unquote(tag_name), [], [{:text, "a < b & c"}]}]}
           ]}

        assert print_dom(dom) ==
                 "<math><mi><#{unquote(tag_name)}>a < b & c</#{unquote(tag_name)}></mi></math>"
      end
    end

    # The HTML parser drops one line feed right after the start tag of these elements.
    for tag_name <- ["listing", "pre", "textarea"] do
      test "text node starting with a line feed, inside #{tag_name} element" do
        # <pre>{"\nx"}</pre>
        dom = {:element, unquote(tag_name), [], [{:text, "\nx"}]}

        assert print_dom(dom) == "<#{unquote(tag_name)}>\n\nx</#{unquote(tag_name)}>"
      end

      test "text node starting with a carriage return and a line feed, inside #{tag_name} element" do
        # <pre>{"\r\nx"}</pre>
        dom = {:element, unquote(tag_name), [], [{:text, "\r\nx"}]}

        assert print_dom(dom) == "<#{unquote(tag_name)}>\n\r\nx</#{unquote(tag_name)}>"
      end

      test "text node starting with a carriage return, inside #{tag_name} element" do
        # <pre>{"\rx"}</pre>
        dom = {:element, unquote(tag_name), [], [{:text, "\rx"}]}

        assert print_dom(dom) == "<#{unquote(tag_name)}>\n\rx</#{unquote(tag_name)}>"
      end
    end

    test "text node starting with two line feeds, inside pre element" do
      # <pre>{"\n\nx"}</pre>
      dom = {:element, "pre", [], [{:text, "\n\nx"}]}

      assert print_dom(dom) == "<pre>\n\n\nx</pre>"
    end

    test "text node with a line feed that isn't its first character, inside pre element" do
      # <pre>{" \nx\n"}</pre>
      dom = {:element, "pre", [], [{:text, " \nx\n"}]}

      assert print_dom(dom) == "<pre> \nx\n</pre>"
    end

    test "text node starting with a line feed, after an empty text node, inside pre element" do
      # <pre>{""}{"\nx"}</pre>
      dom = {:element, "pre", [], [{:text, ""}, {:text, "\nx"}]}

      assert print_dom(dom) == "<pre>\n\nx</pre>"
    end

    test "text node starting with a line feed, after a node that prints nothing, inside pre element" do
      # <pre><window />{"\nx"}</pre>
      dom = {:element, "pre", [], [nil, {:text, "\nx"}]}

      assert print_dom(dom) == "<pre>\n\nx</pre>"
    end

    test "text node starting with a line feed, after a comment, inside pre element" do
      # <pre><!--a-->{"\nx"}</pre>
      dom = {:element, "pre", [], [{:public_comment, [{:text, "a"}]}, {:text, "\nx"}]}

      assert print_dom(dom) == "<pre><!--a-->\nx</pre>"
    end

    test "text node starting with a line feed, inside an element in pre element" do
      # <pre><b>{"\nx"}</b></pre>
      dom = {:element, "pre", [], [{:element, "b", [], [{:text, "\nx"}]}]}

      assert print_dom(dom) == "<pre><b>\nx</b></pre>"
    end

    test "trusted HTML node starting with a line feed, inside pre element" do
      # <pre>{trust_html("\nx")}</pre>
      dom = {:element, "pre", [], [{:trusted_html, "\nx"}]}

      assert print_dom(dom) == "<pre><!--hologram-html-->\nx<!--/hologram-html--></pre>"
    end

    for tag_name <- ["math", "svg"] do
      test "text node starting with a line feed, inside textarea element in #{tag_name}" do
        # <svg><textarea>{"\nx"}</textarea></svg>
        dom =
          {:element, unquote(tag_name), [], [{:element, "textarea", [], [{:text, "\nx"}]}]}

        assert print_dom(dom) ==
                 "<#{unquote(tag_name)}><textarea>\nx</textarea></#{unquote(tag_name)}>"
      end
    end

    test "text node starting with a line feed, inside textarea element in foreignObject" do
      # <svg><foreignObject><textarea>{"\nx"}</textarea></foreignObject></svg>
      dom =
        {:element, "svg", [],
         [
           {:element, "foreignObject", [], [{:element, "textarea", [], [{:text, "\nx"}]}]}
         ]}

      assert print_dom(dom) ==
               "<svg><foreignObject><textarea>\n\nx</textarea></foreignObject></svg>"
    end

    test "text node starting with a line feed, inside div element" do
      # <div>{"\nx"}</div>
      dom = {:element, "div", [], [{:text, "\nx"}]}

      assert print_dom(dom) == "<div>\nx</div>"
    end

    test "doctype node" do
      dom = {:doctype, "html"}

      assert print_dom(dom) == "<!DOCTYPE html>"
    end

    test "element node, without attributes or children" do
      dom = {:element, "div", [], []}

      assert print_dom(dom) == "<div></div>"
    end

    test "element node, with children" do
      # <div>abc<span></span></div>
      dom = {:element, "div", [], [{:text, "abc"}, {:element, "span", [], []}]}

      assert print_dom(dom) == "<div>abc<span></span></div>"
    end

    test "element node, nested" do
      # <div><span><b>abc</b></span></div>
      dom =
        {:element, "div", [], [{:element, "span", [], [{:element, "b", [], [{:text, "abc"}]}]}]}

      assert print_dom(dom) == "<div><span><b>abc</b></span></div>"
    end

    test "element node, void" do
      # <img src="abc.jpg" />
      dom = {:element, "img", [{"src", [text: "abc.jpg"]}], []}

      assert print_dom(dom) == ~s(<img src="abc.jpg" />)
    end

    test "element node, void with children" do
      # A void element renders no children, whatever it was given.
      dom = {:element, "br", [], [{:text, "abc"}]}

      assert print_dom(dom) == "<br />"
    end

    test "public comment node" do
      # <!--abc < xyz<div></div>-->
      dom = {:public_comment, [{:text, "abc < xyz"}, {:element, "div", [], []}]}

      assert print_dom(dom) == "<!--abc &lt; xyz<div></div>-->"
    end

    test "trusted HTML node" do
      # <div>{trust_html("<b>bold")}</div>
      dom = {:element, "div", [], [{:trusted_html, "<b>bold"}]}

      assert print_dom(dom) == "<div><!--hologram-html--><b>bold</b><!--/hologram-html--></div>"
    end

    test "node list" do
      dom = [{:text, "abc"}, {:element, "div", [], []}, {:text, "xyz"}]

      assert print_dom(dom) == "abc<div></div>xyz"
    end

    test "attribute with a value" do
      dom = {:element, "div", [{"attr_1", [text: "aaa"]}, {"attr_2", [text: "bbb"]}], []}

      assert print_dom(dom) == ~s(<div attr_1="aaa" attr_2="bbb"></div>)
    end

    test "attribute with an empty value list" do
      dom = {:element, "input", [{"checked", []}], []}

      assert print_dom(dom) == "<input checked />"
    end

    test "attribute with an empty text value" do
      dom = {:element, "div", [{"class", [text: ""]}], []}

      assert print_dom(dom) == "<div class></div>"
    end

    test "attribute value is escaped" do
      dom = {:element, "div", [{"class", [text: "abc < xyz"]}], []}

      assert print_dom(dom) == ~s(<div class="abc &lt; xyz"></div>)
    end

    test "framework attributes are not printed" do
      dom =
        {:element, "div",
         [
           {"$key", [text: "a1b2c3:4"]},
           {"class", [text: "aaa"]},
           {"$click", [text: "my_action"]}
         ], []}

      assert print_dom(dom) == ~s(<div class="aaa"></div>)
    end

    test "element node, with only framework attributes" do
      dom = {:element, "div", [{"$key", [text: "a1b2c3:4"]}], []}

      assert print_dom(dom) == "<div></div>"
    end
  end

  describe "print_dom/2" do
    test "script element, stamped with the CSP nonce first" do
      # <script src="/app.js"></script>
      dom = {:element, "script", [{"src", [text: "/app.js"]}], []}

      assert print_dom(dom, csp_nonce: @csp_nonce, csp_nonced_elements: @csp_nonced_elements) ==
               ~s(<script nonce="#{@csp_nonce}" src="/app.js"></script>)
    end

    test "style element, stamped with the CSP nonce" do
      # <style>a > b</style>
      dom = {:element, "style", [], [{:text, "a > b"}]}

      assert print_dom(dom, csp_nonce: @csp_nonce, csp_nonced_elements: @csp_nonced_elements) ==
               ~s(<style nonce="#{@csp_nonce}">a > b</style>)
    end

    test "link element, stamped with the CSP nonce" do
      # <link rel="stylesheet" href="/app.css" />
      dom = {:element, "link", [{"rel", [text: "stylesheet"]}, {"href", [text: "/app.css"]}], []}

      assert print_dom(dom, csp_nonce: @csp_nonce, csp_nonced_elements: @csp_nonced_elements) ==
               ~s(<link nonce="#{@csp_nonce}" rel="stylesheet" href="/app.css" />)
    end

    test "script element nested in another element, stamped with the CSP nonce" do
      # <div><script>run()</script></div>
      dom = {:element, "div", [], [{:element, "script", [], [{:text, "run()"}]}]}

      assert print_dom(dom, csp_nonce: @csp_nonce, csp_nonced_elements: @csp_nonced_elements) ==
               ~s'<div><script nonce="#{@csp_nonce}">run()</script></div>'
    end

    test "script element with a nonce the template wrote, which the CSP nonce replaces" do
      # <script nonce="written" src="/app.js"></script>
      dom = {:element, "script", [{"nonce", [text: "written"]}, {"src", [text: "/app.js"]}], []}

      assert print_dom(dom, csp_nonce: @csp_nonce, csp_nonced_elements: @csp_nonced_elements) ==
               ~s(<script nonce="#{@csp_nonce}" src="/app.js"></script>)
    end

    test "element other than link, script or style, not stamped" do
      # <div class="big"></div>
      dom = {:element, "div", [{"class", [text: "big"]}], []}

      assert print_dom(dom, csp_nonce: @csp_nonce, csp_nonced_elements: @csp_nonced_elements) ==
               ~s(<div class="big"></div>)
    end

    test "nil CSP nonce, nothing stamped and a template nonce dropped" do
      # <script nonce="written"></script>
      dom = {:element, "script", [{"nonce", [text: "written"]}], []}

      assert print_dom(dom, csp_nonce: nil, csp_nonced_elements: @csp_nonced_elements) ==
               "<script></script>"
    end

    test "CSP nonce without element kinds, nothing stamped" do
      # <script src="/app.js"></script>
      dom = {:element, "script", [{"src", [text: "/app.js"]}], []}

      assert print_dom(dom, csp_nonce: @csp_nonce) == ~s(<script src="/app.js"></script>)
    end

    test "element of a kind not given, with a nonce the template wrote, which is dropped" do
      # <style nonce="written">a > b</style>
      dom = {:element, "style", [{"nonce", [text: "written"]}], [{:text, "a > b"}]}

      assert print_dom(dom, csp_nonce: @csp_nonce, csp_nonced_elements: ["script"]) ==
               "<style>a > b</style>"
    end

    test "element other than link, script or style, with a nonce the template wrote, which is kept" do
      # <div nonce="written"></div>
      dom = {:element, "div", [{"nonce", [text: "written"]}], []}

      assert print_dom(dom, csp_nonce: @csp_nonce, csp_nonced_elements: @csp_nonced_elements) ==
               ~s(<div nonce="written"></div>)
    end

    test "element of a kind not given, not stamped" do
      # <style>a > b</style>
      dom = {:element, "style", [], [{:text, "a > b"}]}

      assert print_dom(dom, csp_nonce: @csp_nonce, csp_nonced_elements: ["script"]) ==
               "<style>a > b</style>"
    end

    test "no element kinds, nothing stamped" do
      # <script src="/app.js"></script>
      dom = {:element, "script", [{"src", [text: "/app.js"]}], []}

      assert print_dom(dom, csp_nonce: @csp_nonce, csp_nonced_elements: []) ==
               ~s(<script src="/app.js"></script>)
    end

    test "marker, printed as the fill filed under its name" do
      # <div><hologram-fill name="boot_data" /></div>
      dom =
        {:element, "div", [], [{:element, "hologram-fill", [{"name", [text: "boot_data"]}], []}]}

      assert print_dom(dom, fills: %{"boot_data" => "<b>boot</b>"}) == "<div><b>boot</b></div>"
    end

    test "marker without a name, printed as nothing" do
      # <hologram-fill />
      dom = {:element, "hologram-fill", [], []}

      assert print_dom(dom, fills: %{"boot_data" => "<b>boot</b>"}) == ""
    end

    test "marker with children, printed as its fill alone" do
      # <hologram-fill name="boot_data"><p>child</p></hologram-fill>
      dom =
        {:element, "hologram-fill", [{"name", [text: "boot_data"]}],
         [{:element, "p", [], [{:text, "child"}]}]}

      assert print_dom(dom, fills: %{"boot_data" => "<b>boot</b>"}) == "<b>boot</b>"
    end

    test "marker the fills name nothing for, printed as nothing" do
      # <div><hologram-fill name="boot_data" /></div>
      dom =
        {:element, "div", [], [{:element, "hologram-fill", [{"name", [text: "boot_data"]}], []}]}

      assert print_dom(dom, fills: %{"other" => "<b>other</b>"}) == "<div></div>"
    end

    test "user text spelling a marker or a placeholder token, printed as text" do
      # <div title="$BOOT_DATA_PLACEHOLDER">&lt;hologram-fill name="boot_data" /&gt;</div>
      dom =
        {:element, "div", [{"title", [text: "$BOOT_DATA_PLACEHOLDER"]}],
         [{:text, ~s(<hologram-fill name="boot_data" />)}]}

      assert print_dom(dom, fills: %{"boot_data" => "<b>boot</b>"}) ==
               ~s(<div title="$BOOT_DATA_PLACEHOLDER">&lt;hologram-fill name=&quot;boot_data&quot; /&gt;</div>)
    end
  end

  describe "render_tree/3" do
    test "text node is held unescaped" do
      node = {:text, "abc < xyz"}

      assert render_tree(node, @env, @server) == {{:text, "abc < xyz"}, %{}, @server}
    end

    test "expression node evaluates to unescaped text" do
      # {"abc < xyz"}
      node = {:expression, {"abc < xyz"}}

      assert render_tree(node, @env, @server) == {{:text, "abc < xyz"}, %{}, @server}
    end

    test "expression node, trusted HTML is held as the string it was given" do
      # {trust_html("<b>bold")}
      node = {:expression, {%TrustedHTML{html: "<b>bold"}}}

      assert render_tree(node, @env, @server) == {{:trusted_html, "<b>bold"}, %{}, @server}
    end

    test "node list, text doesn't merge across trusted HTML" do
      # a{trust_html("<b>b</b>")}c
      nodes = [text: "a", expression: {%TrustedHTML{html: "<b>b</b>"}}, text: "c"]

      assert render_tree(nodes, @env, @server) ==
               {[{:text, "a"}, {:trusted_html, "<b>b</b>"}, {:text, "c"}], %{}, @server}
    end

    test "expression node inside a script element evaluates to string literal text" do
      # <script>{"abc < xyz"}</script>
      node = {:element, "script", [], [expression: {"abc < xyz"}]}

      assert render_tree(node, @env, @server) ==
               {{:element, "script", [], [{:text, "abc \\u{3C} xyz"}]}, %{}, @server}
    end

    test "doctype node" do
      node = {:doctype, "html"}

      assert render_tree(node, @env, @server) == {{:doctype, "html"}, %{}, @server}
    end

    test "public comment node" do
      # <!--abc<div></div>-->
      node = {:public_comment, [{:text, "abc"}, {:element, "div", [], []}]}

      assert render_tree(node, @env, @server) ==
               {{:public_comment, [{:text, "abc"}, {:element, "div", [], []}]}, %{}, @server}
    end

    test "element node, attribute value parts collapse to a single unescaped string" do
      # <div attr="ccc{987} < eee"></div>
      node =
        {:element, "div", [{"attr", [text: "ccc", expression: {987}, text: " < eee"]}], []}

      assert render_tree(node, @env, @server) ==
               {{:element, "div", [{"attr", [text: "ccc987 < eee"]}], []}, %{}, @server}
    end

    test "component node, prop value parts collapse to a single unescaped string" do
      # <Module64 my_prop="ccc{987} < eee" />
      node =
        {:component, Module64, [{"my_prop", [text: "ccc", expression: {987}, text: " < eee"]}],
         []}

      assert render_tree(node, @env, @server) ==
               {[{:text, ~s'my_prop = "ccc987 < eee"'}], %{}, @server}
    end

    test "element node, attribute with an empty value list stays a boolean attribute" do
      # <input checked />
      node = {:element, "input", [{"checked", []}], []}

      assert render_tree(node, @env, @server) ==
               {{:element, "input", [{"checked", []}], []}, %{}, @server}
    end

    test "element node, attribute with a nil expression value is omitted" do
      # <div class={nil}></div>
      node = {:element, "div", [{"class", [expression: {nil}]}], []}

      assert render_tree(node, @env, @server) == {{:element, "div", [], []}, %{}, @server}
    end

    test "element node, attribute with a false expression value is omitted" do
      # <div hidden={false}></div>
      node = {:element, "div", [{"hidden", [expression: {false}]}], []}

      assert render_tree(node, @env, @server) == {{:element, "div", [], []}, %{}, @server}
    end

    test "element node, $key attribute is kept" do
      node = {:element, "div", [{"$key", [text: "a1b2c3:4"]}], []}

      assert render_tree(node, @env, @server) ==
               {{:element, "div", [{"$key", [text: "a1b2c3:4"]}], []}, %{}, @server}
    end

    test "element node, $focused with a truthy expression renders autofocus" do
      # <input $focused={"yes"} />
      node = {:element, "input", [{"$focused", [expression: {"yes"}]}], []}

      assert render_tree(node, @env, @server) ==
               {{:element, "input", [{"autofocus", []}], []}, %{}, @server}
    end

    test "element node, $focused with a false expression renders nothing" do
      # <input $focused={false} />
      node = {:element, "input", [{"$focused", [expression: {false}]}], []}

      assert render_tree(node, @env, @server) == {{:element, "input", [], []}, %{}, @server}
    end

    test "element node, $focused with a nil expression renders nothing" do
      # <input $focused={nil} />
      node = {:element, "input", [{"$focused", [expression: {nil}]}], []}

      assert render_tree(node, @env, @server) == {{:element, "input", [], []}, %{}, @server}
    end

    test "element node, bare $focused renders autofocus" do
      # <input $focused />
      node = {:element, "input", [{"$focused", []}], []}

      assert render_tree(node, @env, @server) ==
               {{:element, "input", [{"autofocus", []}], []}, %{}, @server}
    end

    test "element node, $focused renders autofocus at its own position" do
      # <input id="a" $focused={true} name="b" />
      node =
        {:element, "input",
         [
           {"id", [text: "a"]},
           {"$focused", [expression: {true}]},
           {"name", [text: "b"]}
         ], []}

      assert render_tree(node, @env, @server) ==
               {{:element, "input",
                 [{"id", [text: "a"]}, {"autofocus", []}, {"name", [text: "b"]}], []}, %{},
                @server}
    end

    test "element node, the last $focused wins" do
      # <input $focused={true} $focused={false} />
      node =
        {:element, "input",
         [{"$focused", [expression: {true}]}, {"$focused", [expression: {false}]}], []}

      assert render_tree(node, @env, @server) == {{:element, "input", [], []}, %{}, @server}
    end

    test "element node, $focused next to an event binding with modifiers" do
      # <input $key_down.enter="submit" $focused={true} />
      node =
        {:element, "input",
         [
           {"$key_down", [text: "submit"], %{key: [["enter"]]}},
           {"$focused", [expression: {true}]}
         ], []}

      assert render_tree(node, @env, @server) ==
               {{:element, "input", [{"autofocus", []}], []}, %{}, @server}
    end

    test "element node, event attribute is dropped" do
      # <button $click="my_action">abc</button>
      node = {:element, "button", [{"$click", [text: "my_action"]}], [{:text, "abc"}]}

      assert render_tree(node, @env, @server) ==
               {{:element, "button", [], [{:text, "abc"}]}, %{}, @server}
    end

    test "element node, void element keeps its children in the tree" do
      node = {:element, "br", [], [{:text, "abc"}]}

      assert render_tree(node, @env, @server) ==
               {{:element, "br", [], [{:text, "abc"}]}, %{}, @server}
    end

    test "window node renders to nil" do
      node = {:element, "window", [], []}

      assert render_tree(node, @env, @server) == {nil, %{}, @server}
    end

    test "document node renders to nil" do
      node = {:element, "document", [], []}

      assert render_tree(node, @env, @server) == {nil, %{}, @server}
    end

    test "node list, nil nodes are filtered out" do
      # {%if false}abc{/if}xyz
      nodes = [nil, {:text, "xyz"}]

      assert render_tree(nodes, @env, @server) == {[{:text, "xyz"}], %{}, @server}
    end

    test "node list, adjacent text and expression nodes merge into one text node" do
      # aaa{123}zzz
      nodes = [{:text, "aaa"}, {:expression, {123}}, {:text, "zzz"}]

      assert render_tree(nodes, @env, @server) == {[{:text, "aaa123zzz"}], %{}, @server}
    end

    test "node list, text nodes separated by an element do not merge" do
      # aaa<br />zzz
      nodes = [{:text, "aaa"}, {:element, "br", [], []}, {:text, "zzz"}]

      assert render_tree(nodes, @env, @server) ==
               {[{:text, "aaa"}, {:element, "br", [], []}, {:text, "zzz"}], %{}, @server}
    end

    test "node list, text merges across a component boundary" do
      # aaa<Module88 />
      nodes = [{:text, "aaa"}, {:component, Module88, [], []}]

      assert render_tree(nodes, @env, @server) == {[{:text, "aaabbb"}], %{}, @server}
    end

    test "component node, rendered nodes are spliced into the enclosing list" do
      # aaa<Module1 />zzz
      nodes = [{:text, "aaa"}, {:component, Module1, [], []}, {:text, "zzz"}]

      assert render_tree(nodes, @env, @server) ==
               {[
                  {:text, "aaa"},
                  {:element, "div", [{"$key", [text: "kqd760:0"]}], [{:text, "abc"}]},
                  {:text, "zzz"}
                ], %{}, @server}
    end

    test "stateful component node, tree plus component registry plus mutated server struct" do
      # <Module3 cid="component_3" />
      node = {:component, Module3, [{"cid", [text: "component_3"]}], []}

      assert render_tree(node, @env, @server) ==
               {[
                  {:element, "div", [{"$key", [text: "w53jft:0"]}],
                   [{:text, "state_a = 1, state_b = 2"}]}
                ],
                %{
                  "component_3" => %{
                    module: Module3,
                    struct: %Component{
                      props: %{cid: "component_3"},
                      state: %{a: 1, b: 2}
                    }
                  }
                },
                %Server{
                  cookies: %{
                    "initial_cookie_key" => :initial_cookie_value,
                    "cookie_key_3" => :cookie_value_3
                  },
                  __meta__: %Metadata{
                    cookie_ops: %{
                      "initial_cookie_key" => %Cookie{value: :initial_cookie_value},
                      "cookie_key_3" => %Cookie{value: :cookie_value_3}
                    }
                  }
                }}
    end
  end

  describe "render_tree/3, loop item keys" do
    test "an item with an integer id adds it to the key of its element" do
      node = {:loop_item, {%{id: 1}}, [{:element, "li", [{"$key", [text: "k:0"]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#i1"]}], []}], %{}, @server}
    end

    test "an item with a string id" do
      node = {:loop_item, {%{id: "abc"}}, [{:element, "li", [{"$key", [text: "k:0"]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#sabc"]}], []}], %{}, @server}
    end

    test "an item with an atom id" do
      node = {:loop_item, {%{id: :abc}}, [{:element, "li", [{"$key", [text: "k:0"]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#aabc"]}], []}], %{}, @server}
    end

    test "an item with an identifier id" do
      node =
        {:loop_item, {%{id: {:post, 7}}}, [{:element, "li", [{"$key", [text: "k:0"]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#tapost,i7"]}], []}], %{}, @server}
    end

    test "an integer id and a string id with the same text give different keys" do
      li = {:element, "li", [{"$key", [text: "k:0"]}], []}

      assert render_tree({:loop_item, {%{id: 1}}, [li]}, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#i1"]}], []}], %{}, @server}

      assert render_tree({:loop_item, {%{id: "1"}}, [li]}, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#s1"]}], []}], %{}, @server}
    end

    test "a struct's id comes behind its module" do
      item = %{__struct__: MyApp.Comment, id: 1}
      node = {:loop_item, {item}, [{:element, "li", [{"$key", [text: "k:0"]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#mElixir.MyApp.Comment#i1"]}], []}], %{},
                @server}
    end

    test "the characters keys are delimited by are escaped" do
      node =
        {:loop_item, {%{id: "a#b:c,d\\e"}}, [{:element, "li", [{"$key", [text: "k:0"]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#sa\\#b\\:c\\,d\\\\e"]}], []}], %{},
                @server}
    end

    test "an atom id is escaped" do
      node =
        {:loop_item, {%{id: :"a#b:c,d"}}, [{:element, "li", [{"$key", [text: "k:0"]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#aa\\#b\\:c\\,d"]}], []}], %{}, @server}
    end

    test "a struct's module is escaped" do
      item = %{__struct__: :"Elixir.A#B", id: 1}
      node = {:loop_item, {item}, [{:element, "li", [{"$key", [text: "k:0"]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#mElixir.A\\#B#i1"]}], []}], %{}, @server}
    end

    test "an item whose id can't be a key keeps the plain key" do
      li = {:element, "li", [{"$key", [text: "k:0"]}], []}

      for item <- [
            %{id: nil},
            %{id: true},
            %{id: false},
            %{id: 1.5},
            %{id: <<255>>},
            %{id: [1]},
            %{id: {:post, nil}},
            %{id: {1, 2}},
            %{name: "no id"},
            5,
            [id: 1]
          ] do
        assert render_tree({:loop_item, {item}, [li]}, @env, @server) ==
                 {[{:element, "li", [{"$key", [text: "k:0"]}], []}], %{}, @server}
      end
    end

    test "an item without a source keeps the plain key" do
      node = {:loop_item, nil, [{:element, "li", [{"$key", [text: "k:0"]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0"]}], []}], %{}, @server}
    end

    test "an element's children keep their plain keys" do
      node =
        {:loop_item, {%{id: 1}},
         [
           {:element, "li", [{"$key", [text: "k:0"]}],
            [{:element, "span", [{"$key", [text: "k:1"]}], []}]}
         ]}

      assert render_tree(node, @env, @server) ==
               {[
                  {:element, "li", [{"$key", [text: "k:0#i1"]}],
                   [{:element, "span", [{"$key", [text: "k:1"]}], []}]}
                ], %{}, @server}
    end

    test "a comment's children keep their plain keys" do
      node =
        {:loop_item, {%{id: 1}},
         [{:public_comment, [{:element, "div", [{"$key", [text: "k:0"]}], []}]}]}

      assert render_tree(node, @env, @server) ==
               {[{:public_comment, [{:element, "div", [{"$key", [text: "k:0"]}], []}]}], %{},
                @server}
    end

    test "a loop directly in an item's body adds the inner item's part, then the outer one's" do
      node =
        {:loop_item, {%{id: 1}},
         [{:loop_item, {%{id: 7}}, [{:element, "li", [{"$key", [text: "k:0"]}], []}]}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#i7#i1"]}], []}], %{}, @server}
    end

    test "an outer item's part still follows an inner item that has no key" do
      node =
        {:loop_item, {%{id: 1}},
         [{:loop_item, nil, [{:element, "li", [{"$key", [text: "k:0"]}], []}]}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#i1"]}], []}], %{}, @server}
    end

    test "a loop inside an element of an item's body starts without the outer item's part" do
      node =
        {:loop_item, {%{id: 1}},
         [
           {:element, "ul", [{"$key", [text: "k:0"]}],
            [{:loop_item, {%{id: 7}}, [{:element, "li", [{"$key", [text: "k:1"]}], []}]}]}
         ]}

      assert render_tree(node, @env, @server) ==
               {[
                  {:element, "ul", [{"$key", [text: "k:0#i1"]}],
                   [{:element, "li", [{"$key", [text: "k:1#i7"]}], []}]}
                ], %{}, @server}
    end

    test "the nodes a stateless component renders take the item's key" do
      assert {[{:element, "div", [{"$key", [text: slot_key]}], _children}], %{}, @server} =
               render_tree({:component, Module1, [], []}, @env, @server)

      node = {:loop_item, {%{id: 1}}, [{:component, Module1, [], []}]}

      assert {[{:element, "div", [{"$key", [text: key]}], _children}], %{}, @server} =
               render_tree(node, @env, @server)

      assert key == slot_key <> "#i1"
    end

    test "the nodes a slot renders take the item's key" do
      node =
        {:loop_item, {%{id: 1}},
         [{:component, Module68, [], [{:element, "li", [{"$key", [text: "k:0"]}], []}]}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#i1"]}], []}], %{}, @server}
    end

    test "a negative integer id" do
      node = {:loop_item, {%{id: -5}}, [{:element, "li", [{"$key", [text: "k:0"]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#i-5"]}], []}], %{}, @server}
    end

    test "a big integer id" do
      node =
        {:loop_item, {%{id: 18_446_744_073_709_551_616}},
         [{:element, "li", [{"$key", [text: "k:0"]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#i18446744073709551616"]}], []}], %{},
                @server}
    end

    test "a non-ASCII string id" do
      node =
        {:loop_item, {%{id: "zażółć😀"}}, [{:element, "li", [{"$key", [text: "k:0"]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#szażółć😀"]}], []}], %{}, @server}
    end

    test "a non-ASCII atom id" do
      node = {:loop_item, {%{id: :zażółć}}, [{:element, "li", [{"$key", [text: "k:0"]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#azażółć"]}], []}], %{}, @server}
    end

    test "an atom id and a string id with the same text give different keys" do
      li = {:element, "li", [{"$key", [text: "k:0"]}], []}

      assert render_tree({:loop_item, {%{id: :abc}}, [li]}, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#aabc"]}], []}], %{}, @server}

      assert render_tree({:loop_item, {%{id: "abc"}}, [li]}, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#sabc"]}], []}], %{}, @server}
    end

    test "two struct types with the same id give different keys" do
      li = {:element, "li", [{"$key", [text: "k:0"]}], []}

      comment = %{__struct__: MyApp.Comment, id: 1}
      like = %{__struct__: MyApp.Like, id: 1}

      assert render_tree({:loop_item, {comment}, [li]}, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#mElixir.MyApp.Comment#i1"]}], []}], %{},
                @server}

      assert render_tree({:loop_item, {like}, [li]}, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#mElixir.MyApp.Like#i1"]}], []}], %{},
                @server}
    end

    test "a non-binary bitstring id keeps the plain key" do
      node =
        {:loop_item, {%{id: <<1::3>>}}, [{:element, "li", [{"$key", [text: "k:0"]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0"]}], []}], %{}, @server}
    end

    test "a dynamic tag resolving to an element takes the item's key" do
      node =
        {:loop_item, {%{id: 1}}, [{:dynamic_tag, {"li"}, [{"$key", [text: "k:0"]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#i1"]}], []}], %{}, @server}
    end

    test "the nodes a dynamic tag resolving to a component renders take the item's key" do
      assert {[{:element, "div", [{"$key", [text: slot_key]}], _children}], %{}, @server} =
               render_tree({:component, Module1, [], []}, @env, @server)

      node = {:loop_item, {%{id: 1}}, [{:dynamic_tag, {Module1}, [], []}]}

      assert {[{:element, "div", [{"$key", [text: key]}], _children}], %{}, @server} =
               render_tree(node, @env, @server)

      assert key == slot_key <> "#i1"
    end

    test "a compiled loop keys each item by its id" do
      items = [%{id: 1, name: "a"}, %{id: 2, name: "b"}]
      node = {:component, Module96, [{"items", [expression: {items}]}], []}

      assert {[{:element, "ul", _ul_attrs, [li_1, li_2]}], %{}, @server} =
               render_tree(node, @env, @server)

      assert {:element, "li", [{"$key", [text: key_1]}], [text: "a"]} = li_1
      assert {:element, "li", [{"$key", [text: key_2]}], [text: "b"]} = li_2

      assert [slot_key, "i1"] = String.split(key_1, "#")
      assert key_2 == slot_key <> "#i2"
    end

    test "a compiled loop over items without ids keeps the plain keys" do
      items = [%{name: "a"}, %{name: "b"}]
      node = {:component, Module96, [{"items", [expression: {items}]}], []}

      assert {[{:element, "ul", _ul_attrs, [li_1, li_2]}], %{}, @server} =
               render_tree(node, @env, @server)

      assert {:element, "li", [{"$key", [text: key]}], [text: "a"]} = li_1
      assert {:element, "li", [{"$key", [text: ^key]}], [text: "b"]} = li_2
      refute key =~ "#"
    end

    test "a compiled loop with the uniq option still drops iterations that render the same" do
      products = [
        %{id: 1, category: "books"},
        %{id: 2, category: "books"},
        %{id: 3, category: "games"}
      ]

      node = {:component, Module97, [{"products", [expression: {products}]}], []}

      assert {[{:element, "select", _select_attrs, options}], %{}, @server} =
               render_tree(node, @env, @server)

      assert [
               {:element, "option", _books_attrs, [text: "books"]},
               {:element, "option", _games_attrs, [text: "games"]}
             ] = options
    end

    test "a slot inside a loop item of forwarded slot content is expanded" do
      env = %{
        @env
        | slots: [default: [{:element, "li", [{"$key", [text: "k:0"]}], []}]]
      }

      node = {:component, Module68, [], [{:loop_item, {%{id: 1}}, [{:element, "slot", [], []}]}]}

      assert render_tree(node, env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#i1"]}], []}], %{}, @server}
    end
  end

  describe "render_tree/3, explicit keys" do
    test "a compiled loop keys each item by the $key written on its tag" do
      node = {:component, Module99, [{"words", [expression: {["a", "b"]}]}], []}

      assert {[{:element, "ul", _ul_attrs, [li_1, li_2]}], %{}, @server} =
               render_tree(node, @env, @server)

      assert {:element, "li", [{"$key", [text: key_1]}], [text: "a"]} = li_1
      assert {:element, "li", [{"$key", [text: key_2]}], [text: "b"]} = li_2

      assert [slot_key, "sa"] = String.split(key_1, "#")
      assert key_2 == slot_key <> "#sb"
    end

    test "an element's $key takes the place of the item's own part" do
      node =
        {:loop_item, {%{id: 1}},
         [{:element, "li", [{"$key", [text: "k:0", expression: {"abc"}]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#sabc"]}], []}], %{}, @server}
    end

    test "an integer $key" do
      node =
        {:loop_item, {%{id: 1}},
         [{:element, "li", [{"$key", [text: "k:0", expression: {5}]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#i5"]}], []}], %{}, @server}
    end

    test "an atom $key" do
      node =
        {:loop_item, {%{id: 1}},
         [{:element, "li", [{"$key", [text: "k:0", expression: {:abc}]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#aabc"]}], []}], %{}, @server}
    end

    test "an identifier $key" do
      node =
        {:loop_item, {%{id: 1}},
         [{:element, "li", [{"$key", [text: "k:0", expression: {:post, 7}]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#tapost,i7"]}], []}], %{}, @server}
    end

    test "an identifier $key in the one-value form gives the same key" do
      node =
        {:loop_item, {%{id: 1}},
         [{:element, "li", [{"$key", [text: "k:0", expression: {{:post, 7}}]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#tapost,i7"]}], []}], %{}, @server}
    end

    test "an identifier $key with several values" do
      node =
        {:loop_item, {%{id: 1}},
         [{:element, "li", [{"$key", [text: "k:0", expression: {:cell, 1, "b"}]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#tacell,i1,sb"]}], []}], %{}, @server}
    end

    test "a string in an identifier $key is escaped" do
      node =
        {:loop_item, {%{id: 1}},
         [{:element, "li", [{"$key", [text: "k:0", expression: {:a, "x,y"}]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#taa,sx\\,y"]}], []}], %{}, @server}
    end

    test "a string $key is escaped" do
      node =
        {:loop_item, {%{id: 1}},
         [{:element, "li", [{"$key", [text: "k:0", expression: {"x,y"}]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#sx\\,y"]}], []}], %{}, @server}
    end

    test "a map $key" do
      node =
        {:loop_item, {%{id: 1}},
         [{:element, "li", [{"$key", [text: "k:0", expression: {%{id: 7, name: "a"}}]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#i7"]}], []}], %{}, @server}
    end

    test "a struct $key" do
      item = %{__struct__: MyApp.Comment, id: 7}

      node =
        {:loop_item, {%{id: 1}},
         [{:element, "li", [{"$key", [text: "k:0", expression: {item}]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#mElixir.MyApp.Comment#i7"]}], []}], %{},
                @server}
    end

    test "an enclosing item's part follows a struct $key" do
      item = %{__struct__: MyApp.Comment, id: 7}

      node =
        {:loop_item, {%{id: 1}},
         [
           {:loop_item, {{item, 0}},
            [{:element, "li", [{"$key", [text: "k:0", expression: {item}]}], []}]}
         ]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#mElixir.MyApp.Comment#i7#i1"]}], []}],
                %{}, @server}
    end

    test "a sibling without $key keeps the item's own part" do
      node =
        {:loop_item, {%{id: 1}},
         [
           {:element, "dt", [{"$key", [text: "k:0", expression: {"abc"}]}], []},
           {:element, "dd", [{"$key", [text: "k:1"]}], []}
         ]}

      assert render_tree(node, @env, @server) ==
               {[
                  {:element, "dt", [{"$key", [text: "k:0#sabc"]}], []},
                  {:element, "dd", [{"$key", [text: "k:1#i1"]}], []}
                ], %{}, @server}
    end

    test "an enclosing item's part follows the $key" do
      node =
        {:loop_item, {%{id: 1}},
         [
           {:loop_item, {%{id: 7}},
            [{:element, "li", [{"$key", [text: "k:0", expression: {"abc"}]}], []}]}
         ]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#sabc#i1"]}], []}], %{}, @server}
    end

    test "a $key outside a loop item" do
      node = {:element, "li", [{"$key", [text: "k:0", expression: {"abc"}]}], []}

      assert render_tree(node, @env, @server) ==
               {{:element, "li", [{"$key", [text: "k:0#sabc"]}], []}, %{}, @server}
    end

    test "a dynamic tag resolving to an element takes its $key" do
      node =
        {:loop_item, {%{id: 1}},
         [{:dynamic_tag, {"li"}, [{"$key", [text: "k:0", expression: {"abc"}]}], []}]}

      assert render_tree(node, @env, @server) ==
               {[{:element, "li", [{"$key", [text: "k:0#sabc"]}], []}], %{}, @server}
    end

    test "a stateless component's $key keys every top-level node it renders" do
      assert {[
                {:element, "div", [{"$key", [text: div_key]}],
                 [{:element, "span", [{"$key", [text: span_key]}], _span_children}]},
                {:element, "p", [{"$key", [text: p_key]}], _p_children}
              ], %{}, @server} = render_tree({:component, Module98, [], []}, @env, @server)

      node =
        {:loop_item, {%{id: 1}}, [{:component, Module98, [{"$key", [expression: {"abc"}]}], []}]}

      assert {[
                {:element, "div", [{"$key", [text: keyed_div_key]}],
                 [{:element, "span", [{"$key", [text: ^span_key]}], _span_children}]},
                {:element, "p", [{"$key", [text: keyed_p_key]}], _p_children}
              ], %{}, @server} = render_tree(node, @env, @server)

      assert keyed_div_key == div_key <> "#sabc"
      assert keyed_p_key == p_key <> "#sabc"
    end

    test "a component's identifier $key" do
      assert {[{:element, "div", [{"$key", [text: slot_key]}], _children}], %{}, @server} =
               render_tree({:component, Module1, [], []}, @env, @server)

      node = {:component, Module1, [{"$key", [expression: {:post, 7}]}], []}

      assert {[{:element, "div", [{"$key", [text: key]}], _children}], %{}, @server} =
               render_tree(node, @env, @server)

      assert key == slot_key <> "#tapost,i7"
    end

    test "a component's struct $key" do
      assert {[{:element, "div", [{"$key", [text: slot_key]}], _children}], %{}, @server} =
               render_tree({:component, Module1, [], []}, @env, @server)

      item = %{__struct__: MyApp.Comment, id: 7}
      node = {:component, Module1, [{"$key", [expression: {item}]}], []}

      assert {[{:element, "div", [{"$key", [text: key]}], _children}], %{}, @server} =
               render_tree(node, @env, @server)

      assert key == slot_key <> "#mElixir.MyApp.Comment#i7"
    end

    test "a component's $key under an outer item" do
      assert {[{:element, "div", [{"$key", [text: slot_key]}], _children}], %{}, @server} =
               render_tree({:component, Module1, [], []}, @env, @server)

      node =
        {:loop_item, {%{id: 1}},
         [
           {:loop_item, {%{id: 7}},
            [{:component, Module1, [{"$key", [expression: {"abc"}]}], []}]}
         ]}

      assert {[{:element, "div", [{"$key", [text: key]}], _children}], %{}, @server} =
               render_tree(node, @env, @server)

      assert key == slot_key <> "#sabc#i1"
    end

    test "a component's $key doesn't reach the component's siblings" do
      assert {[{:element, "div", [{"$key", [text: slot_key]}], _children}], %{}, @server} =
               render_tree({:component, Module1, [], []}, @env, @server)

      node =
        {:loop_item, {%{id: 1}},
         [
           {:component, Module1, [{"$key", [expression: {"abc"}]}], []},
           {:element, "li", [{"$key", [text: "k:0"]}], []}
         ]}

      assert {[
                {:element, "div", [{"$key", [text: div_key]}], _children},
                {:element, "li", [{"$key", [text: "k:0#i1"]}], []}
              ], %{}, @server} = render_tree(node, @env, @server)

      assert div_key == slot_key <> "#sabc"
    end

    test "a stateless component's $key outside a loop item" do
      assert {[{:element, "div", [{"$key", [text: slot_key]}], _children}], %{}, @server} =
               render_tree({:component, Module1, [], []}, @env, @server)

      node = {:component, Module1, [{"$key", [expression: {"abc"}]}], []}

      assert {[{:element, "div", [{"$key", [text: key]}], _children}], %{}, @server} =
               render_tree(node, @env, @server)

      assert key == slot_key <> "#sabc"
    end

    test "a dynamic tag resolving to a component takes the $key behind the tag's place" do
      assert {[{:element, "div", [{"$key", [text: slot_key]}], _children}], %{}, @server} =
               render_tree({:component, Module1, [], []}, @env, @server)

      node =
        {:loop_item, {%{id: 1}},
         [{:dynamic_tag, {Module1}, [{"$key", [text: "k:0", expression: {"abc"}]}], []}]}

      assert {[{:element, "div", [{"$key", [text: key]}], _children}], %{}, @server} =
               render_tree(node, @env, @server)

      assert key == slot_key <> "#sabc"
    end

    test "a stateful component in a loop item is keyed by its cid" do
      assert {[{:element, "div", [{"$key", [text: slot_key]}], _children}], %{}, @server} =
               render_tree({:component, Module1, [], []}, @env, @server)

      node =
        {:loop_item, {%{id: 1}}, [{:component, Module1, [{"cid", [text: "my_component"]}], []}]}

      assert {[{:element, "div", [{"$key", [text: key]}], _children}], _registry, _server} =
               render_tree(node, @env, @server)

      assert key == slot_key <> "#smy_component"
    end

    test "a stateful component's cid doesn't reach the component's siblings" do
      node =
        {:loop_item, {%{id: 1}},
         [
           {:component, Module1, [{"cid", [text: "my_component"]}], []},
           {:element, "li", [{"$key", [text: "k:0"]}], []}
         ]}

      assert {[_div, {:element, "li", [{"$key", [text: "k:0#i1"]}], []}], _registry, _server} =
               render_tree(node, @env, @server)
    end

    test "a stateful component with an integer cid" do
      assert {[{:element, "div", [{"$key", [text: slot_key]}], _children}], %{}, @server} =
               render_tree({:component, Module1, [], []}, @env, @server)

      node = {:loop_item, {%{id: 1}}, [{:component, Module1, [{"cid", [expression: {5}]}], []}]}

      assert {[{:element, "div", [{"$key", [text: key]}], _children}], _registry, _server} =
               render_tree(node, @env, @server)

      assert key == slot_key <> "#i5"
    end

    test "a stateful component with an identifier cid" do
      assert {[{:element, "div", [{"$key", [text: slot_key]}], _children}], %{}, @server} =
               render_tree({:component, Module1, [], []}, @env, @server)

      node =
        {:loop_item, {%{id: 1}}, [{:component, Module1, [{"cid", [expression: {:post, 7}]}], []}]}

      assert {[{:element, "div", [{"$key", [text: key]}], _children}], _registry, _server} =
               render_tree(node, @env, @server)

      assert key == slot_key <> "#tapost,i7"
    end

    test "a stateful component outside a loop item keeps the plain key" do
      assert {[{:element, "div", [{"$key", [text: slot_key]}], _children}], %{}, @server} =
               render_tree({:component, Module1, [], []}, @env, @server)

      node = {:component, Module1, [{"cid", [text: "my_component"]}], []}

      assert {[{:element, "div", [{"$key", [text: ^slot_key]}], _children}], _registry, _server} =
               render_tree(node, @env, @server)
    end

    test "a stateful component's cid takes the place of the item's own part under an outer item" do
      assert {[{:element, "div", [{"$key", [text: slot_key]}], _children}], %{}, @server} =
               render_tree({:component, Module1, [], []}, @env, @server)

      node =
        {:loop_item, {%{id: 1}},
         [
           {:loop_item, {%{id: 7}},
            [{:component, Module1, [{"cid", [text: "my_component"]}], []}]}
         ]}

      assert {[{:element, "div", [{"$key", [text: key]}], _children}], _registry, _server} =
               render_tree(node, @env, @server)

      assert key == slot_key <> "#smy_component#i1"
    end

    test "a stateful component with $key raises" do
      node =
        {:component, Module1, [{"cid", [text: "my_component"]}, {"$key", [expression: {"abc"}]}],
         []}

      assert_raise ArgumentError,
                   "a stateful component is keyed by its cid, so it can't take $key",
                   fn -> render_tree(node, @env, @server) end
    end

    test "a component with $key whose cid comes from a spread raises" do
      node =
        {:component, Module1,
         [{:spread, {%{cid: "my_component"}}}, {"$key", [expression: {"abc"}]}], []}

      assert_raise ArgumentError,
                   "a stateful component is keyed by its cid, so it can't take $key",
                   fn -> render_tree(node, @env, @server) end
    end

    test "a $key that can't be a key raises" do
      for {value, text} <- [
            {1.5, "1.5"},
            {%{}, "%{} - the map has no :id that can be a key"},
            {%{name: "a"}, ~s(%{name: "a"} - the map has no :id that can be a key)},
            {%{id: nil}, "%{id: nil} - the map has no :id that can be a key"},
            {%{id: 1.5}, "%{id: 1.5} - the map has no :id that can be a key"},
            {%{__struct__: MyApp.Comment, id: nil},
             "%{id: nil, __struct__: MyApp.Comment} - the map has no :id that can be a key"},
            {[1], "[1]"},
            {nil, "nil - nil, true and false can't be in an identifier"},
            {true, "true - nil, true and false can't be in an identifier"},
            {false, "false - nil, true and false can't be in an identifier"},
            {<<255>>, "<<255>> - strings must be valid UTF-8"},
            {{:post, nil}, "{:post, nil} - nil, true and false can't be in an identifier"},
            {{"post", 1}, ~s({"post", 1} - an identifier tuple starts with an atom)},
            {{:post}, "{:post} - an identifier tuple holds an atom and at least one more value"},
            {{:post, 1.5},
             "{:post, 1.5} - an identifier tuple holds only integers, strings and atoms after its atom"},
            {{:post, <<255>>}, "{:post, <<255>>} - strings must be valid UTF-8"}
          ] do
        node = {:element, "li", [{"$key", [text: "k:0", expression: {value}]}], []}

        assert_error ArgumentError,
                     "$key takes an integer, a string, an identifier, like :search or {:message, 42}, or a map or struct with an :id that can be a key, got: #{text}",
                     fn -> render_tree(node, @env, @server) end
      end
    end

    test "a $key that can't be a key raises on an element keyed by what it loads" do
      node =
        {:element, "link",
         [{"href", [text: "/a.css"]}, {"$key", [text: "k:0", expression: {1.5}]}], []}

      assert_error ArgumentError,
                   "$key takes an integer, a string, an identifier, like :search or {:message, 42}, or a map or struct with an :id that can be a key, got: 1.5",
                   fn -> render_tree(node, @env, @server) end
    end

    test "a $key that can't be a key raises before the element's children render" do
      node =
        {:element, "textarea", [{"$key", [text: "k:0", expression: {1.5}]}],
         [expression: {%TrustedHTML{html: "<b>bold</b>"}}]}

      assert_error ArgumentError,
                   "$key takes an integer, a string, an identifier, like :search or {:message, 42}, or a map or struct with an :id that can be a key, got: 1.5",
                   fn -> render_tree(node, @env, @server) end
    end

    test "a $key that can't be a key raises in the multi-value form" do
      node = {:element, "li", [{"$key", [text: "k:0", expression: {:post, nil}]}], []}

      assert_error ArgumentError,
                   "$key takes an integer, a string, an identifier, like :search or {:message, 42}, or a map or struct with an :id that can be a key, got: {:post, nil} - nil, true and false can't be in an identifier",
                   fn -> render_tree(node, @env, @server) end
    end

    test "a component's $key that can't be a key raises" do
      node = {:component, Module1, [{"$key", [expression: {1.5}]}], []}

      assert_error ArgumentError,
                   "$key takes an integer, a string, an identifier, like :search or {:message, 42}, or a map or struct with an :id that can be a key, got: 1.5",
                   fn -> render_tree(node, @env, @server) end
    end
  end

  defp collect_script_texts({:element, "script", _attrs, children}) do
    for {:text, text} <- children, do: text
  end

  defp collect_script_texts({:element, _tag_name, _attrs, children}) do
    collect_script_texts(children)
  end

  defp collect_script_texts(nodes) when is_list(nodes) do
    Enum.flat_map(nodes, &collect_script_texts/1)
  end

  defp collect_script_texts(_node), do: []

  # <div $drop="dropped" $data_transfer={value}></div>
  defp data_transfer_element(value) do
    {:element, "div", [{"$drop", [text: "dropped"]}, {"$data_transfer", [expression: {value}]}],
     []}
  end

  # Whether a script element with the given attributes is taken for one holding JSON. Its value is
  # quoted, and a single quote travels as itself only in a JSON string.
  defp json_script?(attrs_dom) do
    case script_text(attrs_dom, text: ~s'"', expression: {"'"}, text: ~s'"') do
      ~S|"'"| -> true
      ~S|"\'"| -> false
    end
  end

  # The text of a script element holding JSON.
  defp json_script_text(children_dom) do
    script_text([{"type", [text: "application/json"]}], children_dom)
  end

  # The text a value contributes to a JSON script element between double quotes.
  defp quoted_json_script_value_text(value) do
    [text: ~s'"', expression: {value}, text: ~s'"']
    |> json_script_text()
    |> String.slice(1..-2//1)
  end

  # <div $ref={ref}></div>
  defp ref_element(ref, children \\ []) do
    {:element, "div", [{"$ref", [expression: {ref}]}], children}
  end

  # The page printed from its tree, as the controller prints a first page, here with nothing to fill
  # its markers with. Named for the tree it leaves out of what it returns.
  defp render_page_without_tree(page_module, params, server_struct, opts) do
    %{component_registry: component_registry, server_struct: mutated_server_struct, tree: tree} =
      render_page(page_module, params, server_struct, opts)

    html =
      print_dom(tree,
        csp_nonce: opts[:csp_nonce],
        csp_nonced_elements: opts[:csp_nonced_elements]
      )

    {html, component_registry, mutated_server_struct}
  end

  # The text of a script element, which has to be its only child.
  defp script_text(attrs_dom, children_dom) do
    node = {:element, "script", attrs_dom, children_dom}

    assert {{:element, "script", _attributes, [text: text]}, %{}, @server} =
             render_tree(node, @env, @server)

    text
  end

  # The text of a style element.
  defp style_text(children_dom) do
    node = {:element, "style", [], children_dom}

    assert {{:element, "style", [], [text: text]}, %{}, @server} =
             render_tree(node, @env, @server)

    text
  end
end
