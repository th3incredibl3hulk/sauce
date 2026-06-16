require_relative "../spec_helper"
require "flow"

RSpec.describe QA::Harness::Flow do
  # Define a fresh subclass for each example group to avoid state bleed
  let(:flow_class) do
    Class.new(described_class)
  end

  describe "DSL class methods" do
    describe ".name" do
      it "stores and retrieves a name" do
        flow_class.name("My Flow")
        expect(flow_class.name).to eq("My Flow")
      end

      it "returns nil when not set" do
        expect(flow_class.name).to be_nil
      end
    end

    describe ".paths" do
      it "stores variadic paths and returns them as an array" do
        flow_class.paths("app/views/settings/team/**", "app/controllers/settings/team_*")
        expect(flow_class.paths).to eq([ "app/views/settings/team/**", "app/controllers/settings/team_*" ])
      end

      it "returns empty array when not set" do
        expect(flow_class.paths).to eq([])
      end
    end

    describe ".timeout" do
      it "stores and retrieves an integer timeout" do
        flow_class.timeout(60)
        expect(flow_class.timeout).to eq(60)
      end

      it "defaults to 120 when not set" do
        expect(flow_class.timeout).to eq(120)
      end

      it "coerces string values to integer" do
        flow_class.timeout("45")
        expect(flow_class.timeout).to eq(45)
      end
    end
  end

  describe ".match?" do
    before do
      flow_class.paths("app/views/settings/team/**", "app/controllers/settings/team_*")
    end

    it "returns true for a path matching a glob pattern" do
      expect(flow_class.match?("app/views/settings/team/index.html.erb")).to be true
    end

    it "returns false for a nested path (FNM_PATHNAME: ** does not cross into subdirs)" do
      # With FNM_PATHNAME, `**` does not match across directory separators.
      # app/views/settings/team/** matches files directly in that dir, not deeper.
      expect(flow_class.match?("app/views/settings/team/partials/_row.html.erb")).to be false
    end

    it "returns true for a controller matching the second pattern" do
      expect(flow_class.match?("app/controllers/settings/team_invites_controller.rb")).to be true
    end

    it "returns false for a path that does not match any pattern" do
      expect(flow_class.match?("app/views/projects/index.html.erb")).to be false
    end

    it "uses FNM_PATHNAME semantics (** only matches at the directory level it appears)" do
      # app/views/settings/team/** with FNM_PATHNAME matches shallow files in that dir.
      expect(flow_class.match?("app/views/settings/team/index.html.erb")).to be true
      # But does NOT match files nested further.
      expect(flow_class.match?("app/views/settings/team/sub/dir/file.erb")).to be false
    end

    it "returns false for empty paths" do
      klass = Class.new(described_class)
      expect(klass.match?("app/views/settings/team/index.html.erb")).to be false
    end
  end

  describe "#run" do
    it "raises NotImplementedError on the base class" do
      instance = described_class.new
      expect { instance.run(double) }.to raise_error(NotImplementedError)
    end
  end
end
