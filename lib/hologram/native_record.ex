defmodule Hologram.NativeRecord do
  @moduledoc false

  # OTP 28 has no native records: no :records module and no is_record/1 guard. Everything but
  # supported?/0 is defined only on OTP 29 and later, and so are the record clauses of callers,
  # which wrap them in `if NativeRecord.supported?() do ... end`.
  @supported String.to_integer(System.otp_release()) >= 29

  @doc """
  Expands to whether the OTP release the code is compiled on has native records.
  """
  defmacro supported? do
    @supported
  end

  if @supported do
    @doc """
    Returns the record's defining module, its name, whether it is exported and its field-value
    pairs in declaration order.
    """
    @spec to_parts(term) :: {module, atom, boolean, [{atom, any}]}
    def to_parts(record) do
      pairs =
        record
        |> :records.get_field_names()
        |> Enum.map(&{&1, :records.get(&1, record)})

      module = :records.get_module(record)
      name = :records.get_name(record)
      exported? = :records.is_exported(record)

      {module, name, exported?, pairs}
    end

    @doc """
    Builds a record from its defining module, its name, whether it is exported and its field-value
    pairs, which give the declaration order.
    """
    @spec from_parts(module, atom, boolean, [{atom, any}]) :: term
    def from_parts(module, name, exported?, pairs) do
      :records.create(module, name, pairs, %{is_exported: exported?})
    end

    @doc """
    Returns the record with each value mapped by the given function, keeping its definition.
    """
    @spec map_values(term, (any -> any)) :: term
    def map_values(record, fun) do
      {module, name, exported?, pairs} = to_parts(record)
      mapped_pairs = Enum.map(pairs, fn {field, value} -> {field, fun.(value)} end)

      from_parts(module, name, exported?, mapped_pairs)
    end
  end
end
