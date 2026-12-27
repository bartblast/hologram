defmodule Hologram.Entity.ServerOnly do
  @moduledoc """
  The value of an attribute declared `server_only: true` where the real value isn't available,
  because the server never sends it to the browser.

  Hologram removes server-only values from the entities it sends to the browser, on its own. That
  covers the HTML the server renders, page and component state, props, context, and every row the
  data layer syncs: wherever such a value would leave the server, Hologram puts `%ServerOnly{}` in
  its place. So in the browser, and in any template, even one rendered on the server, a
  server-only attribute holds `%ServerOnly{}`.

  This works on entities. A value you copy out of one, like
  `put_state(component, :token, user.api_token)`, is a plain value, and Hologram sends it to the
  browser like any other. A value copied out while the app compiles, like into a module attribute,
  is a plain value too. Keep server-only values in server code, and put the entity in state, not the
  value.

  Your server code works with the real value. An entity that `init/3`, a command or a job reads
  through `DB` holds it, and you don't need to remove it yourself before putting the entity in
  state or passing it as a prop. A prop holds `%ServerOnly{}` in a component's `init/3` too, so
  when `init/3` needs the real value, read the entity through `DB`. A prop's `default:` and the props
  a page's `layout` line spells out hold `%ServerOnly{}` too.

  While a template or a derived function runs, or the `to_string/1` of a value a template prints,
  `DB` hides server-only values on the server too:

    * `DB.read` returns `%ServerOnly{}` in their place, and raises `Hologram.MisuseError` for a query
      that filters or sorts on a server-only attribute, even a trusted one
    * `DB.create` and `Job.create` return `%ServerOnly{}` in their place
    * `DB.sql` raises `Hologram.MisuseError`

  That includes a process the template starts, and a function it wraps with
  `Hologram.Auth.as_current_user/1`.

  Hologram can't hide a value in these cases:

    * a struct a template builds itself, like `%Account{}` or `Account.new()`, holds the declared
      defaults on the server, and the HTML shows them when the template prints them
    * a trusted read in a process that was already running, or in a `Task.Supervisor` task, unless
      the template wraps the function with `Hologram.Auth.as_current_user/1`
    * the result of a write made in a template, like an error saying that a value is taken or that
      a number passes its bound
    * `can?/3` on the server, which checks the stored values, and an `allow :read` rule that checks
      a server-only attribute, since the rows a read returns show what the rule found

  Browser code can't write a server-only attribute. Set it in a command or a job.

  A declared `default:` stays on the server too. A struct built in the browser holds
  `%ServerOnly{}` in every server-only attribute it was given no value for, whether the attribute
  declares a default or not, and the server fills in the default when it creates the row. An entity
  type's `__attributes__/0` called in the browser gives `%ServerOnly{}` as that default too, and
  leaves out the attribute's validation options, except the `values:` of an enum. Its
  `__policies__/0` gives `%ServerOnly{}` there in place of every value a rule compares an attribute
  with, server-only or not, and so does a policy module's `__declarations__/0`. There it only means
  that the list leaves the value out: the browser still gets the values compared with other
  attributes, since `can?/3` needs them to check a rule there.

  In a create, `%ServerOnly{}` in a server-only attribute means that nobody set it. The server
  writes the declared default, or nil with none, and refuses a required attribute that has no
  default. So a command can create an entity built in the browser, and a copy of an entity loaded
  in the browser gets the default, not the original's value.

  `Hologram.DB` raises `Hologram.MisuseError` for an update that names a server-only attribute with
  `%ServerOnly{}`, and for a create or an update that writes it to any other declared attribute or
  to a to-one reference field. One that an entity holds in a field the update doesn't change is
  left alone.

  `NotIncluded` means the query didn't ask for a field, and adding it to the query's `include`
  fixes that. `ServerOnly` means the value lives on the server and is never sent to the browser,
  whatever the query.

  Tell a placeholder from a value with `Hologram.Entity.server_only?/1`, which pages and
  components import, or by matching on the struct alone. The struct's `__meta__` key is internal
  and may change, so don't read it or match on it.

  ## Examples

  In a template:

      {%if server_only?(@user.api_token)}
        <p>Token hidden</p>
      {/if}

  Matching on the struct works too, in a `case` or a function head in browser code:

      alias Hologram.Entity.ServerOnly

      case user.api_token do
        %ServerOnly{} -> :hidden
        token -> token
      end
  """

  # Sibling of NotIncluded. The internal __meta__ map names the attribute, as %{field: name}, so
  # that a misuse error inspecting the placeholder names the attribute that is hidden.

  defstruct __meta__: %{}

  @typedoc """
  A server-only attribute's value, hidden. Match on the struct alone, `__meta__` is internal.
  """
  @type t :: %__MODULE__{__meta__: map}
end
