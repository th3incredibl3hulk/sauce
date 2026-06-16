require "rails_helper"

RSpec.describe Demo::BrainPsql do
  let(:project_id) { "11111111-2222-3333-4444-555555555555" }
  let(:dsn)        { "postgres://test/test" }

  it "raises MissingDsn when BRAIN_DATABASE_URL is unset" do
    expect { described_class.new(dsn: nil) }
      .to raise_error(described_class::MissingDsn, /BRAIN_DATABASE_URL/)
  end

  it "rejects non-UUID project_ids before opening a connection" do
    instance = described_class.new(dsn: dsn)
    allow(PG).to receive(:connect)
    expect { instance.activate_mcp_servers(project_id: "not-a-uuid") }
      .to raise_error(ArgumentError, /not a UUID/)
    expect(PG).not_to have_received(:connect)
  end

  it "upserts (project_id, server_id, active=true) for explore and admin in one transaction" do
    conn = instance_double(PG::Connection, close: nil)
    allow(PG).to receive(:connect).with(dsn).and_return(conn)
    captured = []
    allow(conn).to receive(:transaction).and_yield(conn)
    allow(conn).to receive(:exec_params) { |_sql, params| captured << params }

    described_class.new(dsn: dsn).activate_mcp_servers(project_id: project_id)

    expect(captured).to eq([ [ project_id, "explore" ], [ project_id, "admin" ] ])
    expect(conn).to have_received(:close)
  end

  it "wraps PG::Error in PsqlFailure" do
    conn = instance_double(PG::Connection, close: nil)
    allow(PG).to receive(:connect).and_return(conn)
    allow(conn).to receive(:transaction).and_raise(PG::ConnectionBad.new("connection refused\n"))

    expect { described_class.new(dsn: dsn).activate_mcp_servers(project_id: project_id) }
      .to raise_error(described_class::PsqlFailure, /connection refused/)
  end

  it "calls conn.close in ensure block when PG::Error is raised" do
    conn = instance_double(PG::Connection, close: nil)
    allow(PG).to receive(:connect).and_return(conn)
    allow(conn).to receive(:transaction).and_raise(PG::ConnectionBad.new("connection failed"))

    expect { described_class.new(dsn: dsn).activate_mcp_servers(project_id: project_id) }
      .to raise_error(described_class::PsqlFailure)
    expect(conn).to have_received(:close)
  end

  it "redacts credentials from PG::Error messages before raising PsqlFailure" do
    conn = instance_double(PG::Connection, close: nil)
    allow(PG).to receive(:connect).and_return(conn)
    allow(conn).to receive(:transaction).and_raise(
      PG::ConnectionBad.new("failed to connect to postgres://user:secret@localhost/brain")
    )

    expect { described_class.new(dsn: dsn).activate_mcp_servers(project_id: project_id) }
      .to raise_error(described_class::PsqlFailure) do |error|
        expect(error.message).to include("[REDACTED]")
        expect(error.message).not_to include("secret")
        expect(error.message).not_to include("password=")
      end
  end

  it "redacts password query params from error messages" do
    conn = instance_double(PG::Connection, close: nil)
    allow(PG).to receive(:connect).and_return(conn)
    allow(conn).to receive(:transaction).and_raise(
      PG::ConnectionBad.new("connection error: password=supersecret&host=localhost")
    )

    expect { described_class.new(dsn: dsn).activate_mcp_servers(project_id: project_id) }
      .to raise_error(described_class::PsqlFailure) do |error|
        expect(error.message).to include("[REDACTED]")
        expect(error.message).not_to include("supersecret")
      end
  end
end
