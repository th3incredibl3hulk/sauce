# frozen_string_literal: true

# Pins the contract that the Makefile exposes a `test-system` target that runs
# only spec/system/ specs. This is a Ruby spec that inspects the Makefile text
# and the shell exit code — not a system spec.
require "rails_helper"

RSpec.describe "Makefile test-system target", type: :unit do
  let(:makefile_path) { Rails.root.join("Makefile") }
  let(:makefile_content) { File.read(makefile_path) }

  it "Makefile exists at Rails.root/Makefile" do
    expect(File).to exist(makefile_path)
  end

  it "defines a `test-system` target" do
    expect(makefile_content).to match(/^test-system\s*:/)
  end

  it "test-system target runs bundle exec rspec spec/system/" do
    expect(makefile_content).to match(/bundle exec rspec spec\/system\//)
  end

  it "`make test` still runs `bundle exec rspec` (not restricted to system/)" do
    # The existing `test` target must NOT be narrowed to spec/system/ only.
    # We verify it invokes `bundle exec rspec` without a spec/system/ path
    # restriction (it may pass flags, but must not scope to spec/system/).
    test_target_block = makefile_content[/^test\s*:.*?\n(?=\S|\z)/m]
    expect(test_target_block).not_to be_nil, "No `test` target found in Makefile"
    expect(test_target_block).to include("bundle exec rspec")
    expect(test_target_block).not_to include("spec/system/")
  end

  it "test-system target exits 0 when spec/system/ specs pass" do
    # Runs `make test-system` as a subprocess. Requires:
    #   1. The target is present in the Makefile
    #   2. Capybara + Cuprite are installed
    #   3. A working Chrome binary is available
    output = `cd #{Rails.root} && make test-system 2>&1`
    expect($CHILD_STATUS.exitstatus).to eq(0), "make test-system failed:\n#{output}"
  end
end
