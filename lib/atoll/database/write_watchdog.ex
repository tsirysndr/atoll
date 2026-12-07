defmodule Atoll.Database.WriteWatchdog do
  @moduledoc """
  Detects a SQLite writer lock that no live connection owns, and restarts the node.

  The pool disconnects a connection whose statement overruns its timeout. If
  the native handle cannot close because that statement is still running, the
  handle lingers with the writer lock, and every later `BEGIN IMMEDIATE` fails
  with "database is locked" until the VM exits. Reads keep succeeding, so a
  `SELECT 1` readiness probe never notices.

  The probe opens its own handle, outside the pool, and takes and releases an
  immediate transaction. A lock that stays held across `halt_after_ms` of
  consecutive probes cannot be a legitimate transaction (the pool's own timeout
  would already have disconnected it), so the node halts for the supervisor
  (systemd) to start a clean VM.
  """
  use GenServer
  require Atoll.Database
  require Logger

  def children(config \\ Application.get_env(:atoll, :sqlite_write_watchdog, [])) do
    if Atoll.Database.sqlite?() and Keyword.get(config, :enabled, true) and
         not Application.get_env(:atoll, :read_only, false) do
      [{__MODULE__, config}]
    else
      []
    end
  end

  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  @doc "Whether the last probe found the writer lock held by nobody the pool knows about."
  def locked?(server \\ __MODULE__) do
    GenServer.call(server, :locked?, 1_000)
  catch
    :exit, _ -> false
  end

  @impl true
  def init(opts) do
    state = %{
      database: Keyword.get_lazy(opts, :database, fn -> Atoll.Repo.config()[:database] end),
      interval: Keyword.get(opts, :interval_ms, 10_000),
      busy_timeout: Keyword.get(opts, :busy_timeout_ms, 2_000),
      halt_after: Keyword.get(opts, :halt_after_ms, 60_000),
      halt: Keyword.get(opts, :halt, &halt/0),
      locked_since: nil,
      timer: nil
    }

    {:ok, schedule(state, Keyword.get(opts, :start_after_ms, state.interval))}
  end

  @impl true
  def handle_call(:locked?, _from, state), do: {:reply, state.locked_since != nil, state}

  @impl true
  def handle_info({:timeout, ref, :probe}, %{timer: ref} = state) do
    outcome = probe(state.database, state.busy_timeout)
    now = System.monotonic_time(:millisecond)

    :telemetry.execute([:atoll, :sqlite, :write_probe], %{count: 1}, %{outcome: outcome})

    state =
      case outcome do
        :locked ->
          since = state.locked_since || now

          if now - since >= state.halt_after do
            Logger.error(
              "SQLite writer lock held for #{now - since}ms by no pooled connection; halting for restart"
            )

            state.halt.()
          end

          %{state | locked_since: since}

        _ ->
          if state.locked_since, do: Logger.warning("SQLite writer lock released")
          %{state | locked_since: nil}
      end

    {:noreply, schedule(state, state.interval)}
  end

  def handle_info(_, state), do: {:noreply, state}

  @impl true
  def terminate(_, state) do
    if state.timer, do: Process.cancel_timer(state.timer)
    :ok
  end

  @doc false
  def probe(database, busy_timeout) do
    case Exqlite.Sqlite3.open(database, mode: :readwrite) do
      {:ok, db} ->
        try do
          :ok = Exqlite.Sqlite3.execute(db, "PRAGMA busy_timeout = #{busy_timeout}")

          case Exqlite.Sqlite3.execute(db, "BEGIN IMMEDIATE") do
            :ok ->
              Exqlite.Sqlite3.execute(db, "ROLLBACK")
              :ok

            {:error, reason} ->
              if Atoll.Database.error_code(%Exqlite.Error{message: to_string(reason)}) ==
                   :lock_not_available,
                 do: :locked,
                 else: :error
          end
        after
          Exqlite.Sqlite3.close(db)
        end

      {:error, _} ->
        :error
    end
  end

  defp halt do
    Logger.flush()
    System.halt(1)
  end

  defp schedule(state, delay) do
    if state.timer, do: Process.cancel_timer(state.timer)
    %{state | timer: :erlang.start_timer(delay, self(), :probe)}
  end
end
