# frozen_string_literal: true

require "pg"

module Demo
  # Single seam for the demo bootstrap's direct-DB writes against Brain.
  #
  # Brain exposes PATCH /v1/projects/{pid}/mcp-servers/{server_id}
  # but this service still writes directly to avoid the round-trip during demo setup.
  # The demo driver opens a one-shot pg connection to $BRAIN_DATABASE_URL and
  # upserts the activation rows. This class is the only place that knowledge lives,
  # so swapping to a BrainClient call is mechanical when desired.
  class BrainPsql
    class MissingDsn < StandardError; end
    class PsqlFailure < StandardError; end

    SERVER_IDS = %w[explore admin].freeze
    UPSERT_SQL = <<~SQL.strip
      INSERT INTO mcp_servers (project_id, server_id, active)
      VALUES ($1, $2, true)
      ON CONFLICT (project_id, server_id)
      DO UPDATE SET active = EXCLUDED.active, updated_at = now()
    SQL

    def self.activate_mcp_servers(project_id:)
      new.activate_mcp_servers(project_id: project_id)
    end

    def initialize(dsn: ENV["BRAIN_DATABASE_URL"])
      raise MissingDsn, "BRAIN_DATABASE_URL is unset — required for demo bootstrap" if dsn.to_s.empty?
      @dsn = dsn
    end

    # Upserts (project_id, server_id, active=true) for both 'explore' and
    # 'admin' so the project's MCP routes serve immediately.
    def activate_mcp_servers(project_id:)
      validate_uuid(project_id)
      conn = PG.connect(@dsn)
      begin
        conn.transaction do |c|
          SERVER_IDS.each { |sid| c.exec_params(UPSERT_SQL, [ project_id, sid ]) }
        end
      ensure
        conn.close
      end
    rescue PG::Error => e
      raise PsqlFailure, "brain pg upsert failed: #{redact_dsn(e.message.strip)}"
    end

    private

    UUID_FORMAT = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i

    def redact_dsn(message)
      message.gsub(/(:[^@\/]+@)|password=[^&\s]*/, "[REDACTED]")
    end

    def validate_uuid(uuid)
      raise ArgumentError, "invalid project_id (not a UUID): #{uuid.inspect}" unless uuid.to_s.match?(UUID_FORMAT)
      uuid.to_s
    end
  end
end
