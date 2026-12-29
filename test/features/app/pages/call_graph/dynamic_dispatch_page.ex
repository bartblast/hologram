defmodule HologramFeatureTests.CallGraph.DynamicDispatchPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  alias Hologram.UI.Link
  alias HologramFeatureTests.CallGraph.DynamicDispatchTargetPage
  alias HologramFeatureTests.TimeZoneDatabaseFixture

  route "/call-graph/dynamic-dispatch"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="date_new"> Date.new </button>
    </p>
    <p>
      <button $click="datetime_add_utc"> DateTime.add/2 (Etc/UTC) </button>
      <button $click="datetime_from_naive_utc"> DateTime.from_naive/2 (Etc/UTC) </button>
      <button $click="datetime_new_utc"> DateTime.new/3 (Etc/UTC) </button>
      <button $click="datetime_now_utc"> DateTime.now/1 (Etc/UTC) </button>
      <button $click="datetime_shift_utc"> DateTime.shift/2 (Etc/UTC) </button>
      <button $click="datetime_shift_zone_utc"> DateTime.shift_zone/2 (Etc/UTC) </button>
    </p>
    <p>
      <button $click="datetime_add_warsaw"> DateTime.add/2 (Europe/Warsaw) </button>
      <button $click="datetime_from_naive_warsaw"> DateTime.from_naive/2 (Europe/Warsaw) </button>
      <button $click="datetime_from_naive_bang_warsaw"> DateTime.from_naive!/2 (Europe/Warsaw) </button>
      <button $click="datetime_new_warsaw"> DateTime.new/3 (Europe/Warsaw) </button>
      <button $click="datetime_new_bang_warsaw"> DateTime.new!/3 (Europe/Warsaw) </button>
      <button $click="datetime_now_warsaw"> DateTime.now/1 (Europe/Warsaw) </button>
      <button $click="datetime_now_bang_warsaw"> DateTime.now!/1 (Europe/Warsaw) </button>
      <button $click="datetime_shift_zone_warsaw"> DateTime.shift_zone/2 (Europe/Warsaw) </button>
      <button $click="datetime_shift_zone_bang_warsaw"> DateTime.shift_zone!/2 (Europe/Warsaw) </button>
    </p>
    <p>
      <button $click="datetime_add_explicit_database"> DateTime.add/4 (explicit database) </button>
      <button $click="datetime_shift_zone_explicit_database"> DateTime.shift_zone/3 (explicit database) </button>
    </p>
    <p>
      <button $click="put_time_zone_database"> Calendar.put_time_zone_database/1 </button>
      <button $click="datetime_shift_zone_explicit_custom_database"> DateTime.shift_zone/3 (explicit custom database) </button>
      <Link to={DynamicDispatchTargetPage}>Target page</Link>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:date_new, _params, component) do
    result = Date.new(2024, 6, 15)

    put_state(component, :result, result)
  end

  def action(:datetime_add_explicit_database, _params, component) do
    result =
      DateTime.add(~U[2024-06-15 12:00:00Z], 3600, :second, Calendar.UTCOnlyTimeZoneDatabase)

    put_state(component, :result, result)
  end

  def action(:datetime_add_utc, _params, component) do
    result = DateTime.add(~U[2024-06-15 12:00:00Z], 3600)

    put_state(component, :result, result)
  end

  def action(:datetime_add_warsaw, _params, component) do
    datetime = %DateTime{
      calendar: Calendar.ISO,
      day: 15,
      hour: 12,
      microsecond: {0, 0},
      minute: 0,
      month: 6,
      second: 0,
      std_offset: 3600,
      time_zone: "Europe/Warsaw",
      utc_offset: 3600,
      year: 2024,
      zone_abbr: "CEST"
    }

    result = error_info(fn -> DateTime.add(datetime, 3600) end)

    put_state(component, :result, result)
  end

  def action(:datetime_from_naive_bang_warsaw, _params, component) do
    result = error_info(fn -> DateTime.from_naive!(~N[2024-06-15 12:00:00], "Europe/Warsaw") end)

    put_state(component, :result, result)
  end

  def action(:datetime_from_naive_utc, _params, component) do
    result = DateTime.from_naive(~N[2024-06-15 12:00:00], "Etc/UTC")

    put_state(component, :result, result)
  end

  def action(:datetime_from_naive_warsaw, _params, component) do
    result = DateTime.from_naive(~N[2024-06-15 12:00:00], "Europe/Warsaw")

    put_state(component, :result, result)
  end

  def action(:datetime_new_bang_warsaw, _params, component) do
    result = error_info(fn -> DateTime.new!(~D[2024-06-15], ~T[12:00:00], "Europe/Warsaw") end)

    put_state(component, :result, result)
  end

  def action(:datetime_new_utc, _params, component) do
    result = DateTime.new(~D[2024-06-15], ~T[12:00:00], "Etc/UTC")

    put_state(component, :result, result)
  end

  def action(:datetime_new_warsaw, _params, component) do
    result = DateTime.new(~D[2024-06-15], ~T[12:00:00], "Europe/Warsaw")

    put_state(component, :result, result)
  end

  def action(:datetime_now_bang_warsaw, _params, component) do
    result = error_info(fn -> DateTime.now!("Europe/Warsaw") end)

    put_state(component, :result, result)
  end

  def action(:datetime_now_utc, _params, component) do
    {:ok, datetime} = DateTime.now("Etc/UTC")
    result = datetime.time_zone

    put_state(component, :result, result)
  end

  def action(:datetime_now_warsaw, _params, component) do
    result = DateTime.now("Europe/Warsaw")

    put_state(component, :result, result)
  end

  def action(:datetime_shift_utc, _params, component) do
    result = DateTime.shift(~U[2024-06-15 12:00:00Z], hour: 1)

    put_state(component, :result, result)
  end

  def action(:datetime_shift_zone_bang_warsaw, _params, component) do
    result = error_info(fn -> DateTime.shift_zone!(~U[2024-06-15 12:00:00Z], "Europe/Warsaw") end)

    put_state(component, :result, result)
  end

  def action(:datetime_shift_zone_explicit_custom_database, _params, component) do
    result =
      DateTime.shift_zone(~U[2024-06-15 12:00:00Z], "Europe/Warsaw", TimeZoneDatabaseFixture)

    put_state(component, :result, result)
  end

  def action(:datetime_shift_zone_explicit_database, _params, component) do
    result =
      DateTime.shift_zone(
        ~U[2024-06-15 12:00:00Z],
        "Europe/Warsaw",
        Calendar.UTCOnlyTimeZoneDatabase
      )

    put_state(component, :result, result)
  end

  def action(:datetime_shift_zone_utc, _params, component) do
    result = DateTime.shift_zone(~U[2024-06-15 12:00:00Z], "Etc/UTC")

    put_state(component, :result, result)
  end

  def action(:datetime_shift_zone_warsaw, _params, component) do
    result = DateTime.shift_zone(~U[2024-06-15 12:00:00Z], "Europe/Warsaw")

    put_state(component, :result, result)
  end

  def action(:put_time_zone_database, _params, component) do
    :ok = Calendar.put_time_zone_database(TimeZoneDatabaseFixture)

    put_state(component, :result, :time_zone_database_put)
  end

  defp error_info(fun) do
    fun.()
  rescue
    exception -> {exception.__struct__, Exception.message(exception)}
  end
end
