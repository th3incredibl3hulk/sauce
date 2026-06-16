# This configuration file will be evaluated by Puma. The top-level methods that
# are invoked here are part of Puma's configuration DSL. For more information
# about methods provided by the DSL, see https://puma.io/puma/Puma/DSL.html.
#
# Puma starts a configurable number of processes (workers) and each process
# serves each request in a thread from an internal thread pool.
#
# You can control the number of workers using ENV["WEB_CONCURRENCY"]. You
# should only set this value when you want to run 2 or more workers. The
# default is already 1. You can set it to `auto` to automatically start a worker
# for each available processor.
#
# The ideal number of threads per worker depends both on how much time the
# application spends waiting for IO operations and on how much you wish to
# prioritize throughput over latency.
#
# As a rule of thumb, increasing the number of threads will increase how much
# traffic a given process can handle (throughput), but due to CRuby's
# Global VM Lock (GVL) it has diminishing returns and will degrade the
# response time (latency) of the application.
#
# The default is set to 3 threads as it's deemed a decent compromise between
# throughput and latency for the average Rails application.
#
# Any libraries that use a connection pool or another resource pool should
# be configured to provide at least as many connections as the number of
# threads. This includes Active Record's `pool` parameter in `database.yml`.
threads_count = ENV.fetch("RAILS_MAX_THREADS", 3)
threads threads_count, threads_count

# Specifies the `port` that Puma will listen on to receive requests; default is 3000.
port ENV.fetch("PORT", 3000)

# MCP streamable HTTP holds POST sessions open for SSE event streams that can
# idle between events. Puma's default persistent_timeout (20s) would close the
# connection mid-stream. Bumped to 120s; override via PUMA_PERSISTENT_TIMEOUT.
persistent_timeout ENV.fetch("PUMA_PERSISTENT_TIMEOUT", 120).to_i

# Allow puma to be restarted by `bin/rails restart` command.
plugin :tmp_restart

# Run the Solid Queue supervisor inside Puma for single-worker deployments.
# If WEB_CONCURRENCY > 1 (or "auto"), each Puma worker would fork its own
# supervisor and contend for the same solid_queue_processes rows — suppress
# in that case and require operators to run a dedicated worker process
# instead. Note: "auto".to_i == 0, so a literal string check
# is needed before the numeric comparison.
# Solid Queue in-Puma requires solid_queue_* tables to remain non-RLS-protected.
# Queue supervisor connections have no tenant GUC set and would see zero jobs
# if those tables had RLS policies.
if ENV["SOLID_QUEUE_IN_PUMA"]
  wc_raw = ENV["WEB_CONCURRENCY"].to_s
  multi_worker = wc_raw == "auto" || wc_raw.to_i > 1
  if multi_worker
    warn "[puma] SOLID_QUEUE_IN_PUMA=1 ignored: WEB_CONCURRENCY=#{wc_raw.inspect} would fork " \
         "multiple supervisors. Run a dedicated worker process instead."
  else
    plugin :solid_queue
  end
end

# Specify the PID file. Defaults to tmp/pids/server.pid in development.
# In other environments, only set the PID file if requested.
pidfile ENV["PIDFILE"] if ENV["PIDFILE"]
