import Config

config :atoll, :stream_bounds_cache_enabled, false

config :atoll, :opentelemetry_enabled, true
config :opentelemetry, span_processor: :simple, traces_exporter: :none, sampler: :always_on

config :opentelemetry_experimental,
  readers: [
    %{
      module: :otel_metric_reader,
      config: %{exporter: {Atoll.TestTelemetryExporter, :metrics}, export_interval_ms: 3_600_000}
    }
  ]

config :atoll, :development_identity, true
config :atoll, :metrics_database_polling_enabled, false

# A cache shared by every test leaks one test's delegate answer into the next.
# The tests that cover caching start their own.
config :atoll, :delegate_cache_ttl_seconds, 0

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
if System.get_env("ATOLL_DATABASE", "postgres") in ["postgres", "postgresql"] do
  config :atoll, Atoll.Repo,
    username: "postgres",
    password: "postgres",
    hostname: System.get_env("PGHOST") || "localhost",
    # A second server on this machine may already hold the default port.
    port: String.to_integer(System.get_env("PGPORT") || "5432"),
    database: "atoll_test#{System.get_env("MIX_TEST_PARTITION")}",
    pool: Ecto.Adapters.SQL.Sandbox,
    pool_size: System.schedulers_online() * 2
else
  config :atoll, Atoll.Repo,
    database: Path.expand("atoll_test#{System.get_env("MIX_TEST_PARTITION")}.sqlite3"),
    pool: Ecto.Adapters.SQL.Sandbox,
    pool_size: 1

  # Tests start the watchdog explicitly with a fake halt.
  config :atoll, :sqlite_write_watchdog, enabled: false
end

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :atoll, AtollWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "8Zry3p5Zr5ZDjP+GyQBn7awto3P+9QhfbYDpfPgJYkJNXGw4U1bZGWt22FUghTDK",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Reduced hashing work is confined to tests. Production uses the library defaults.
config :argon2_elixir, t_cost: 1, m_cost: 8

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

config :atoll, :pds,
  did: "did:web:pds.example.test",
  available_user_domains: [".example.test"]
