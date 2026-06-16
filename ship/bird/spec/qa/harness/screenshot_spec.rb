require_relative "../spec_helper"
require "ferrum"
require "screenshot"
require "tmpdir"

RSpec.describe QA::Harness::Screenshot do
  subject(:screenshot) { described_class.new(run_dir) }

  let(:run_dir) { Dir.mktmpdir("qa-screenshot-spec-") }
  let(:browser_double) { instance_double(Ferrum::Browser) }


  after { FileUtils.rm_rf(run_dir) }

  describe "#capture" do
    before do
      allow(browser_double).to receive(:screenshot)
    end

    it "zero-pads sequence numbers to two digits" do
      path = screenshot.capture(browser_double, "step")
      expect(File.basename(path)).to start_with("01-")
    end

    it "increments monotonically" do
      paths = (1..3).map { |i| screenshot.capture(browser_double, "step#{i}") }
      prefixes = paths.map { |p| File.basename(p).split("-").first }
      expect(prefixes).to eq(%w[01 02 03])
    end

    it "does not collide within a single Screenshot instance" do
      paths = (1..5).map { |i| screenshot.capture(browser_double, "label#{i}") }
      expect(paths.uniq.size).to eq(5)
    end

    it "sanitizes label to filesystem-safe characters" do
      path = screenshot.capture(browser_double, "step one/two:three")
      filename = File.basename(path)
      expect(filename).not_to match(/[\/:]/)
      expect(filename).to match(/^01-step-one-two-three\.png$/)
    end

    it "calls browser.screenshot with path: and full: true" do
      screenshot.capture(browser_double, "check")
      expect(browser_double).to have_received(:screenshot).with(
        path: anything,
        full: true
      )
    end

    it "returns the full path to the file" do
      path = screenshot.capture(browser_double, "result")
      expect(path).to start_with(run_dir)
      expect(path).to end_with(".png")
    end
  end
end
