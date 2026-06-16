# frozen_string_literal: true

# Tabs::TimestampHelper — shared MCP tab timestamp formatter.
#
# Coverage gap (PR-115 #44): every existing call-site passes today: explicitly
# (precomputed once per render to avoid Time.now.utc.to_date in a loop). The
# default kwarg branch — when callers rendering a single timestamp omit today:
# — has no unit test. This spec pins the default behavior: format_time(ts)
# without today: must compute the comparison date from the current UTC clock.
require "rails_helper"

RSpec.describe "Tabs::TimestampHelper#format_time without today: kwarg", type: :unit do
  include ActiveSupport::Testing::TimeHelpers

  # Anonymous host class — pure module-mixin, no Phlex/Capybara/render context
  # required since format_time is a plain instance method.
  let(:host) { Class.new { include Tabs::TimestampHelper }.new }

  let(:frozen_now) { Time.utc(2026, 6, 15, 14, 30, 0) }

  around do |example|
    travel_to(frozen_now) { example.run }
  end

  it "returns just HH:MM (no date) when ts is on today's UTC date and today: is omitted" do
    # Same UTC date as frozen_now (2026-06-15), different time of day.
    result = host.format_time("2026-06-15T08:42:00Z")
    expect(result).to match(/\A\d{2}:\d{2}\z/)
    expect(result).to eq("08:42")
  end

  it "returns the full '%-d %b %Y %H:%M' format when ts is on a past UTC date and today: is omitted" do
    result = host.format_time("2025-01-02T03:04:00Z")
    expect(result).to eq("2 Jan 2025 03:04")
  end

  it "returns the full date+time format when ts is on yesterday's UTC date and today: is omitted" do
    # Yesterday relative to frozen_now: 2026-06-14.
    result = host.format_time("2026-06-14T23:59:00Z")
    expect(result).to eq("14 Jun 2026 23:59")
  end

  it "returns the full date+time format when ts is on a future UTC date and today: is omitted" do
    # Tomorrow relative to frozen_now: 2026-06-16.
    result = host.format_time("2026-06-16T00:00:00Z")
    expect(result).to eq("16 Jun 2026 00:00")
  end

  it "computes today: from the current UTC clock — moving the clock forward shifts the today branch" do
    # ts is fixed; first the clock says it's 2026-06-15, so ts on 2026-06-15
    # collapses to HH:MM. Move the clock forward 1 day and the SAME ts now
    # falls on a past date and renders the full format.
    ts = "2026-06-15T08:42:00Z"
    expect(host.format_time(ts)).to eq("08:42")

    travel(1.day)
    expect(host.format_time(ts)).to eq("15 Jun 2026 08:42")
  end

  it "formats an ActiveSupport::TimeWithZone on today's UTC date as HH:MM" do
    # TimeWithZone responds to :utc, so the respond_to?(:utc) branch is taken
    # instead of Time.iso8601(). frozen_now is 2026-06-15; ts is on the same
    # UTC date so the result collapses to just HH:MM.
    ts = Time.zone.parse("2026-06-15T08:42:00Z")
    expect(ts).to be_a(ActiveSupport::TimeWithZone)
    expect(host.format_time(ts)).to eq("08:42")
  end

  it "formats an ActiveSupport::TimeWithZone on a past UTC date as full date+time" do
    ts = Time.zone.parse("2025-03-01T17:05:00Z")
    expect(host.format_time(ts)).to eq("1 Mar 2025 17:05")
  end

  it "formats a DateTime on today's UTC date as HH:MM via the respond_to?(:utc) branch" do
    # DateTime#utc returns a DateTime (responds to :utc), so the fast path is
    # taken. Same UTC date as frozen_now → HH:MM.
    ts = DateTime.new(2026, 6, 15, 8, 42, 0)
    expect(ts).to respond_to(:utc)
    expect(host.format_time(ts)).to eq("08:42")
  end
end
