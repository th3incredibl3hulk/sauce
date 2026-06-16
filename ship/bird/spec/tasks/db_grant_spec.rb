# frozen_string_literal: true

require "rails_helper"
require "rake"

# Rake task spec for db:grant_app_role.
#
# Findings covered:
#   #14 — NoDatabaseError rescue + idempotency (already implemented; coverage specs below)
#   #15 — missing ENV vars raise KeyError before any DB connection (already implemented)
#   #16 — parallel-DB discovery must filter select_values results by naming pattern;
#          unrelated DB names returned by the query must not be granted (NOT YET IMPLEMENTED)
#
# RED coverage: the three failing examples under finding #16 define the Ruby-side
# filtering contract — the task currently trusts the SQL WHERE clause alone and does
# not guard against unrelated entries that `select_values` might return.
#
# Stubs:
#   - ActiveRecord::Base.establish_connection (avoid real PG connections)
#   - ActiveRecord::Base.connection (doubles satisfying quote/execute/select_values)
#   - ActiveRecord::Base.configurations (fake config set)
RSpec.describe "db:grant_app_role rake task", type: :task do
  let(:task_name) { "db:grant_app_role" }
  let(:primary_config) { fake_config(name: "primary", database: "bird_test") }
  let(:configs)        { [ primary_config ] }
  let(:conn_double) do
    instance_double(ActiveRecord::ConnectionAdapters::AbstractAdapter).tap do |c|
      allow(c).to receive(:quote_column_name).with("bird_app").and_return('"bird_app"')
      allow(c).to receive(:quote_string) { |s| s }
      allow(c).to receive(:execute)
      allow(c).to receive(:select_values).and_return([])
    end
  end

  def fake_config(name:, database:)
    instance_double(
      ActiveRecord::DatabaseConfigurations::HashConfig,
      name: name,
      database: database,
      configuration_hash: {
        adapter: "postgresql",
        host: "localhost",
        port: 5432
      }
    )
  end



  def with_env(overrides)
    saved = ENV.to_h.slice(*overrides.keys.map(&:to_s))
    overrides.each { |k, v| v.nil? ? ENV.delete(k.to_s) : ENV[k.to_s] = v.to_s }
    yield
  ensure
    overrides.each_key do |k|
      saved.key?(k.to_s) ? ENV[k.to_s] = saved[k.to_s] : ENV.delete(k.to_s)
    end
  end

  before do
    Rails.application.load_tasks if Rake::Task.tasks.empty?
    Rake::Task[task_name].reenable if Rake::Task.task_defined?(task_name)

    allow(ActiveRecord::Base.configurations).to receive(:configs_for)
      .with(env_name: Rails.env)
      .and_return(configs)

    allow(ActiveRecord::Base).to receive(:establish_connection)
    allow(ActiveRecord::Base).to receive(:connection).and_return(conn_double)
  end

  def run_task(admin_user: "finch_admin", admin_password: "s3cr3t")
    with_env("BIRD_DB_ADMIN_USER" => admin_user, "BIRD_DB_ADMIN_PASSWORD" => admin_password) do
      Rake::Task[task_name].execute
    end
  end

  # ─────────────────────────────────────────────────────────────────────────────
  # Finding #16 — parallel DB discovery must filter by naming convention
  #
  # The task builds a SQL query with LIKE + regex to return only numbered DBs,
  # but the Ruby-side iteration calls `grant_on` for every entry select_values
  # returns without a secondary guard. If the query result ever includes unrelated
  # DB names (e.g., due to a widened LIKE pattern or stale connection caching),
  # the task would silently grant bird_app on unrelated databases.
  #
  # These specs define the contract: only DB names matching the base + numeric
  # suffix pattern (`/\Abird_test\d+\z/` or equivalent) should receive grants;
  # all other entries returned by select_values must be skipped at the Ruby level.
  # ─────────────────────────────────────────────────────────────────────────────
  describe "parallel DB discovery in test env (finding #16)" do
    # select_values returns a mix of valid parallel-test DBs and unrelated names.
    let(:pg_db_result) { %w[bird_test2 bird_test3 postgres template1 some_other_db] }

    before do
      allow(conn_double).to receive(:select_values).and_return(pg_db_result)
    end

    it "does NOT grant on 'postgres' even if it appears in the select_values result" do
      run_task
      expect(ActiveRecord::Base).not_to have_received(:establish_connection).with(
        hash_including(database: "postgres")
      )
    end

    it "does NOT grant on 'template1' even if it appears in the select_values result" do
      run_task
      expect(ActiveRecord::Base).not_to have_received(:establish_connection).with(
        hash_including(database: "template1")
      )
    end

    it "does NOT grant on 'some_other_db' even if it appears in the select_values result" do
      run_task
      expect(ActiveRecord::Base).not_to have_received(:establish_connection).with(
        hash_including(database: "some_other_db")
      )
    end

    # Mutation guard: the filtering must also allow the valid parallel DBs through.
    it "DOES grant on bird_test2 (matches base + numeric suffix pattern)" do
      run_task
      expect(ActiveRecord::Base).to have_received(:establish_connection).with(
        hash_including(database: "bird_test2")
      )
    end

    it "DOES grant on bird_test3 (matches base + numeric suffix pattern)" do
      run_task
      expect(ActiveRecord::Base).to have_received(:establish_connection).with(
        hash_including(database: "bird_test3")
      )
    end
  end

  # ─────────────────────────────────────────────────────────────────────────────
  # Finding #14 — NoDatabaseError rescue: failing DB does not abort remaining DBs
  #
  # The task iterates over AR configs and calls grant_on for each. If one DB has
  # not been created yet, establish_connection succeeds but the subsequent
  # connection#execute raises ActiveRecord::NoDatabaseError. The rescue block
  # inside grant_on must swallow that error and let iteration continue so that
  # remaining databases still receive grants.
  # ─────────────────────────────────────────────────────────────────────────────
  describe "NoDatabaseError rescue (finding #14)" do
    let(:second_config) { fake_config(name: "secondary", database: "bird_secondary") }
    let(:configs)       { [ primary_config, second_config ] }

    let(:failing_conn) do
      instance_double(ActiveRecord::ConnectionAdapters::AbstractAdapter).tap do |c|
        allow(c).to receive(:quote_column_name).with("bird_app").and_return('"bird_app"')
        allow(c).to receive(:quote_string) { |s| s }
        allow(c).to receive(:execute).and_raise(ActiveRecord::NoDatabaseError.new("database not found"))
        allow(c).to receive(:select_values).and_return([])
      end
    end

    let(:success_conn) do
      instance_double(ActiveRecord::ConnectionAdapters::AbstractAdapter).tap do |c|
        allow(c).to receive(:quote_column_name).with("bird_app").and_return('"bird_app"')
        allow(c).to receive(:quote_string) { |s| s }
        allow(c).to receive(:execute)
        allow(c).to receive(:select_values).and_return([])
      end
    end

    before do
      # First establish_connection call (primary) → failing_conn
      # Second establish_connection call (secondary) → success_conn
      # Third call is the ensure block re-establishing :primary → use success_conn
      call_count = 0
      allow(ActiveRecord::Base).to receive(:connection) do
        call_count += 1
        call_count == 1 ? failing_conn : success_conn
      end
    end

    it "does not raise even when the first configured DB raises NoDatabaseError" do
      expect { run_task }.not_to raise_error
    end

    it "executes GRANT SQL on the second config after the first raises NoDatabaseError" do
      run_task
      expect(success_conn).to have_received(:execute).with(
        a_string_matching(/GRANT.*ON ALL TABLES IN SCHEMA public TO/i)
      )
    end

    it "does not execute any GRANT SQL for the DB that raised NoDatabaseError" do
      run_task
      # failing_conn#execute raised before any grant could complete — verify no
      # successful execute call on the failing connection double.
      expect(failing_conn).not_to have_received(:execute).with(
        a_string_matching(/GRANT.*ON ALL TABLES IN SCHEMA public TO/i)
      )
    end
  end

  # ─────────────────────────────────────────────────────────────────────────────
  # Finding #15 — ENV.fetch raises KeyError before any DB connection is attempted
  #
  # The task calls ENV.fetch('BIRD_DB_ADMIN_USER') and ENV.fetch('BIRD_DB_ADMIN_PASSWORD')
  # at the top of the task body, before any establish_connection. A missing var
  # must raise KeyError immediately so the developer knows exactly which env var
  # to set — and no partial DB side-effects can occur.
  # ─────────────────────────────────────────────────────────────────────────────
  describe "ENV.fetch guard (finding #15)" do
    context "when BIRD_DB_ADMIN_USER is absent" do
      it "raises KeyError" do
        expect {
          with_env("BIRD_DB_ADMIN_USER" => nil, "BIRD_DB_ADMIN_PASSWORD" => "s3cr3t") do
            Rake::Task[task_name].execute
          end
        }.to raise_error(KeyError)
      end

      it "names BIRD_DB_ADMIN_USER in the error message" do
        expect {
          with_env("BIRD_DB_ADMIN_USER" => nil, "BIRD_DB_ADMIN_PASSWORD" => "s3cr3t") do
            Rake::Task[task_name].execute
          end
        }.to raise_error(KeyError, /BIRD_DB_ADMIN_USER/)
      end

      it "does not establish any DB connection before raising" do
        allow(ActiveRecord::Base).to receive(:establish_connection).and_call_original
        begin
          with_env("BIRD_DB_ADMIN_USER" => nil, "BIRD_DB_ADMIN_PASSWORD" => "s3cr3t") do
            Rake::Task[task_name].execute
          end
        rescue KeyError
          nil
        end
        # Only the ensure block's establish_connection(:primary) is acceptable;
        # no config-iteration connections should have been established.
        expect(ActiveRecord::Base).not_to have_received(:establish_connection).with(
          hash_including(username: anything)
        )
      end
    end

    context "when BIRD_DB_ADMIN_PASSWORD is absent" do
      it "raises KeyError" do
        expect {
          with_env("BIRD_DB_ADMIN_USER" => "finch_admin", "BIRD_DB_ADMIN_PASSWORD" => nil) do
            Rake::Task[task_name].execute
          end
        }.to raise_error(KeyError)
      end

      it "names BIRD_DB_ADMIN_PASSWORD in the error message" do
        expect {
          with_env("BIRD_DB_ADMIN_USER" => "finch_admin", "BIRD_DB_ADMIN_PASSWORD" => nil) do
            Rake::Task[task_name].execute
          end
        }.to raise_error(KeyError, /BIRD_DB_ADMIN_PASSWORD/)
      end
    end
  end
end
