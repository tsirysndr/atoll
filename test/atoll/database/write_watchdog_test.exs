defmodule Atoll.Database.WriteWatchdogTest do
  use ExUnit.Case, async: false
  require Atoll.Database
  alias Atoll.Database.WriteWatchdog
  alias Exqlite.Sqlite3

  @moduletag skip: if(Atoll.Database.sqlite?(), do: false, else: "SQLite only")

  setup do
    path = Path.expand("write_watchdog_test_#{System.unique_integer([:positive])}.sqlite3")
    {:ok, db} = Sqlite3.open(path)
    :ok = Sqlite3.execute(db, "PRAGMA journal_mode = wal")
    :ok = Sqlite3.execute(db, "CREATE TABLE probe (id INTEGER PRIMARY KEY)")
    :ok = Sqlite3.close(db)

    on_exit(fn -> Enum.each(["", "-shm", "-wal"], &File.rm(path <> &1)) end)
    %{path: path}
  end

  # A handle the pool knows nothing about, holding the writer lock.
  defp hold_lock(path) do
    {:ok, db} = Sqlite3.open(path)
    :ok = Sqlite3.execute(db, "BEGIN IMMEDIATE")
    db
  end

  defp release_lock(db) do
    :ok = Sqlite3.execute(db, "ROLLBACK")
    :ok = Sqlite3.close(db)
  end

  defp watchdog(path, opts) do
    owner = self()

    start_supervised!(
      {WriteWatchdog,
       [
         name: WriteWatchdog,
         database: path,
         interval_ms: 20,
         start_after_ms: 0,
         busy_timeout_ms: 10,
         halt: fn -> send(owner, :halted) end
       ] ++ opts}
    )
  end

  test "a free writer lock is reported as unlocked", %{path: path} do
    watchdog(path, halt_after_ms: 100)
    Process.sleep(60)
    refute WriteWatchdog.locked?()
    refute_received :halted
  end

  test "a lock nobody releases halts the node after the grace period", %{path: path} do
    holder = hold_lock(path)
    watchdog(path, halt_after_ms: 100)

    assert_receive :halted, 2_000
    assert WriteWatchdog.locked?()
    assert Atoll.Readiness.check() == :unavailable

    release_lock(holder)
    Process.sleep(60)
    refute WriteWatchdog.locked?()
  end

  test "a lock released within the grace period does not halt", %{path: path} do
    holder = hold_lock(path)
    watchdog(path, halt_after_ms: 1_000)

    Process.sleep(100)
    assert WriteWatchdog.locked?()
    release_lock(holder)

    refute_receive :halted, 1_200
    refute WriteWatchdog.locked?()
  end

  test "readiness ignores a watchdog that is not running" do
    refute WriteWatchdog.locked?()
  end
end
