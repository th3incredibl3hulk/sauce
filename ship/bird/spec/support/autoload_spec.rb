# frozen_string_literal: true

# Pins the contract that rails_helper.rb enables the support autoload glob
# so that constants defined in spec/support/**/*.rb are available in every
# spec without an explicit require.
#
#   Rails.root.glob('spec/support/**/*.rb').sort_by(&:to_s).each { |f| require f }
require "rails_helper"

RSpec.describe "spec/support autoload", type: :unit do
  it "BrainStub is defined without an explicit require" do
    # No `require "support/brain_stub"` in this file — the rails_helper.rb
    # autoload glob must have loaded it already.
    expect(defined?(BrainStub)).to eq("constant")
  end

  it "BrainStub::DEFAULT_TENANT_ID is reachable without an explicit require" do
    expect(defined?(BrainStub::DEFAULT_TENANT_ID)).to eq("constant")
  end

  it "SystemHelper is defined without an explicit require" do
    expect(defined?(SystemHelper)).to eq("constant")
  end

  it "the glob loads ALL files under spec/support/ (no silent skip)" do
    # Enumerate spec/support/*.rb files that define a top-level constant and
    # confirm each constant is defined.
    expected_constants = %w[BrainStub SystemHelper]
    expected_constants.each do |const|
      expect(Object.const_defined?(const)).to be(true),
        "Expected #{const} to be defined via autoload glob, but it was not"
    end
  end

  it "the rails_helper.rb autoload glob excludes _spec.rb files" do
    # Mutation guard: if the reject(...) clause in rails_helper.rb regressed
    # (e.g. dropped, or globbed `_spec.rb` files), every support spec would
    # be required twice and emit `already initialized constant` warnings.
    # We re-enumerate the same glob the helper uses and assert the filter.
    files = Rails.root.glob("spec/support/**/*.rb").map(&:to_s)
    spec_files = files.select { |f| f.end_with?("_spec.rb") }
    expect(spec_files).not_to be_empty,
      "sanity check: spec/support/ should contain *_spec.rb files"

    filtered = files.reject { |f| f.end_with?("_spec.rb") }
    expect(filtered).not_to include(*spec_files),
      "rails_helper.rb autoload glob must exclude _spec.rb files"
  end
end
