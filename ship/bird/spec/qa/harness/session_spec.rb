require_relative "../spec_helper"
require "ferrum"
require "session"
require "tmpdir"

RSpec.describe QA::Harness::Session do
  subject(:session) { described_class.new(browser, run_dir: run_dir) }

  let(:run_dir) { Dir.mktmpdir("qa-session-spec-") }
  let(:browser) { instance_double(Ferrum::Browser) }


  after { FileUtils.rm_rf(run_dir) }

  describe "#await" do
    context "when deadline expires before element found" do
      before do
        allow(browser).to receive(:at_css).and_return(nil)
        session.deadline = Time.now - 1  # already expired
      end

      it "raises DeadlineExceeded" do
        expect {
          session.await("div.missing")
        }.to raise_error(QA::Harness::DeadlineExceeded)
      end

      it "includes the selector in the error" do
        expect {
          session.await("div.missing")
        }.to raise_error(QA::Harness::DeadlineExceeded, /div\.missing/)
      end
    end

    context "when per-call timeout expires before element found (no flow deadline)" do
      before do
        allow(browser).to receive(:at_css).and_return(nil)
        session.deadline = Time.now + 3600  # far future flow deadline
      end

      it "raises DeadlineExceeded when per-call timeout is very short" do
        expect {
          session.await("div.missing", timeout: 0.01)
        }.to raise_error(QA::Harness::DeadlineExceeded)
      end
    end

    context "when element is found immediately" do
      let(:node) { instance_double(Ferrum::Node) }

      before do
        allow(browser).to receive(:at_css).and_return(node)
      end

      it "returns the node" do
        expect(session.await("div.present")).to eq(node)
      end
    end

    context "when per-call timeout is shorter than flow deadline" do
      before do
        allow(browser).to receive(:at_css).and_return(nil)
        session.deadline = Time.now + 3600
      end

      it "raises before flow deadline" do
        start = Time.now
        expect {
          session.await("div.gone", timeout: 0.05)
        }.to raise_error(QA::Harness::DeadlineExceeded)
        elapsed = Time.now - start
        expect(elapsed).to be < 1.0
      end
    end
  end

  describe "#await_predicate" do
    context "when block flips truthy mid-poll" do
      it "returns the truthy block value" do
        calls = 0
        result = session.await_predicate(timeout: 2) do
          calls += 1
          calls >= 3 ? "done" : nil
        end
        expect(result).to eq("done")
      end
    end

    context "when deadline expires" do
      before do
        session.deadline = Time.now - 1
      end

      it "raises DeadlineExceeded" do
        expect {
          session.await_predicate { false }
        }.to raise_error(QA::Harness::DeadlineExceeded)
      end
    end

    context "when per-call timeout shorter than flow deadline fires first" do
      before do
        session.deadline = Time.now + 3600
      end

      it "raises DeadlineExceeded within the per-call timeout window" do
        start = Time.now
        expect {
          session.await_predicate(timeout: 0.05) { false }
        }.to raise_error(QA::Harness::DeadlineExceeded)
        elapsed = Time.now - start
        expect(elapsed).to be < 1.0
      end
    end
  end

  describe "#evaluate" do
    it "delegates directly to browser.evaluate" do
      allow(browser).to receive(:evaluate).with("1+1").and_return(2)
      expect(session.evaluate("1+1")).to eq(2)
    end
  end

  describe "#screenshot" do
    before do
      allow(browser).to receive(:screenshot)
    end

    it "delegates to Screenshot and returns path" do
      path = session.screenshot("my-label")
      expect(path).to end_with(".png")
    end
  end
end
