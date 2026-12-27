defmodule Hologram.Test.PolicyValues do
  @moduledoc """
  Policy rules and allow declarations that compare attributes with values of every form, for the
  tests that check that no such value reaches the client.
  """

  alias Hologram.Entity.ServerOnly

  @doc """
  Returns the source of a policy module with allow lines with and without a condition and a role, and
  of the given module, which holds a copy of its declarations in a module attribute, along with the
  name of the policy module.
  """
  @spec declarations_code(module) :: {String.t(), String.t()}
  def declarations_code(caller) do
    module = "#{inspect(caller)}.Declared"

    code = """
    defmodule #{module} do
      use Hologram.Policy

      role :admin, extends: :editor

      allow :read
      allow :read, when: code == "secret-1" or (logged_in() and rank in [7001, 7002])
      allow :update, to: :admin, as: :rename, only: [label], when: ^[code: "secret-2", label: {:attribute, :code}]
      allow {:grant_role, [:editor]}, to: :admin, when: starts_with(code, "secret-3", mode: :exact)
      allow :cancel, when: parent.code != "secret-4"
    end

    defmodule #{inspect(caller)} do
      @declarations #{module}.__declarations__()

      def body, do: @declarations

      def head(@declarations), do: 1
    end
    """

    {code, module}
  end

  @doc """
  Returns the declarations of the given policy module of declarations_code/1, as the client may have
  them.
  """
  @spec hidden_declarations(module) :: [tuple]
  def hidden_declarations(module) do
    hidden = %ServerOnly{}

    expected_conditions = [
      nil,
      [or: [[code: {:==, hidden}], [{:logged_in}, {:rank, {:in, hidden}}]]],
      [code: hidden, label: {:attribute, :code}],
      [code: {:starts_with, hidden, [mode: :exact]}],
      [{[:parent, :code], {:!=, hidden}}]
    ]

    [role | allows] = module.__declarations__()

    hidden_allows =
      Enum.zip_with(allows, expected_conditions, fn
        allow, nil ->
          allow

        {:allow, operation, spec}, condition ->
          {:allow, operation, Keyword.replace!(spec, :when, condition)}
      end)

    [role | hidden_allows]
  end

  @doc """
  Returns the rules of the entity type of rules_code/2, as the client may have them.
  """
  @spec hidden_policies() :: [tuple]
  def hidden_policies do
    hidden = %ServerOnly{}

    [
      {:read, nil, nil, [code: {:==, hidden}], nil, nil},
      {:read, nil, nil, [label: {:!=, hidden}, code: {:in, hidden}], nil, nil},
      {:read, nil, nil, [code: hidden, label: hidden, rank: hidden], nil, nil},
      {:read, nil, nil, [code: {:==, hidden}], nil, nil},
      {:read, nil, nil,
       [code: {:starts_with, hidden, [mode: :exact]}, label: {:contains, hidden}], nil, nil},
      {:read, nil, nil, [{[:parent, :code], {:==, hidden}}], nil, nil},
      {:read, nil, nil, [or: [[code: {:==, hidden}], [{:logged_in}, {:rank, {:>, hidden}}]]], nil,
       nil},
      {:read, nil, nil, [any: {[:children], [code: {:==, hidden}]}], nil, nil},
      {:read, nil, nil,
       [
         none:
           {[:children],
            [
              any:
                {[:children],
                 [
                   {{:outer, 1, :code}, {:==, hidden}},
                   {:code, {:==, {:attribute, {:outer, 2, :code}}}}
                 ]}
            ]}
       ], nil, nil},
      {:read, nil, nil,
       [
         all:
           {[:children],
            [
              any:
                {{:outer, 1, [:children]},
                 [{:code, {:==, hidden}}, {{:outer, 1, :rank}, {:>, hidden}}]}
            ]}
       ], nil, nil},
      {:read, nil, nil, [any: {:in, hidden}, none: {:not_in, hidden}, or: hidden], nil, nil},
      {:read, nil, nil, [id: {:==, {:actor}}, code: {:==, {:attribute, :label}}], nil, nil},
      {:read, nil, nil, [id: {:actor}, code: {:attribute, :label}], nil, nil},
      {{:grant_role, :admin}, :admin, nil, [code: {:==, hidden}], nil, nil},
      {:update, nil, nil, [rank: {:>=, hidden}], :rename, {:only, [:label]}},
      {:update, nil, nil,
       [
         {{:can, :update}, [:parent]},
         {{:has_role, :admin}, [:parent]},
         {{:outer, 1, :code}, {:==, hidden}}
       ], nil, nil},
      {:update, nil, nil, [label: {:==, hidden}], nil, {:except, [:label]}},
      {:delete, :admin, {:update, :parent}, [], nil, nil}
    ]
  end

  @doc """
  Returns the source of an entity type with a rule of each form a condition is stored in, and of the
  given module, which holds a copy of the rules in a module attribute and has the given functions,
  along with the name of the entity type.
  """
  @spec rules_code(module, String.t()) :: {String.t(), String.t()}
  def rules_code(caller, functions \\ "") do
    module = "#{inspect(caller)}.Declared"

    code = """
    defmodule #{module} do
      use Hologram.Entity

      attribute :any, :string, server_only: true
      attribute :code, :string, server_only: true
      attribute :label, :string
      attribute :none, :string, server_only: true
      attribute :or, :string, server_only: true
      attribute :rank, :integer, server_only: true

      relationship :children, [__MODULE__]
      relationship :parent, __MODULE__, optional: true

      role :admin

      allow :read, when: code == "secret-1"
      allow :read, when: label != "secret-2" and code in ["secret-3", "secret-4"]
      allow :read, when: ^[code: "secret-5", label: nil, rank: [{:>, 7001}, {:<, 7002}]]
      allow :read, when: code == nil
      allow :read, when: starts_with(code, "secret-6", mode: :exact) and contains(label, "secret-7")
      allow :read, when: parent.code == "secret-8"
      allow :read, when: code == "secret-9" or (logged_in() and rank > 7003)
      allow :read, when: any(child <- children, child.code == "secret-10")

      allow :read,
        when: none(c <- children, any(g <- c.children, c.code == "secret-11" and g.code == code))

      allow :read, when: all(c <- children, any(g <- children, g.code == "secret-17" and c.rank > 7005))

      allow :read, when: ^[any: {:in, ["secret-12"]}, none: {:not_in, ["secret-13"]}, or: ["secret-14"]]
      allow :read, when: id == user_id() and code == label
      allow :read, when: ^[id: {:actor}, code: {:attribute, :label}]
      allow {:grant_role, :admin}, to: :admin, when: code == "secret-15"
      allow :update, as: :rename, only: [label], when: rank >= 7004
      allow :update, when: can(:update, new(parent)) and has_role(:admin, new(parent)) and new(code) == "secret-16"
      allow :update, except: [label], when: label == "secret-18"
      allow :delete, to: :admin, via: {:update, parent}
    end

    defmodule #{inspect(caller)} do
      @policies #{module}.__policies__()

      #{functions}
    end
    """

    {code, module}
  end
end
