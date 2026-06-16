require_relative "../spec_helper"
require "tmpdir"
require "fileutils"

# Load runner without triggering ferrum at require time
require "runner"

RSpec.describe QA::Harness::Runner do
  let(:tmp_flows_dir) { Dir.mktmpdir("qa-runner-spec-flows-") }

  after { FileUtils.rm_rf(tmp_flows_dir) }

  # ──────────────────────────────────────────────
  # list!
  # ──────────────────────────────────────────────

  describe "#list!" do
    context "with no flows defined" do
      it "prints (no flows defined) and exits 0" do
        stub_const("QA::Harness::Runner::FLOWS_DIR", tmp_flows_dir)
        expect { described_class.new.list! }
          .to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
          .and output(a_string_including("(no flows defined)")).to_stdout
      end
    end

    context "with a valid flow file" do
      before do
        File.write(File.join(tmp_flows_dir, "sample_flow.rb"), <<~RUBY)
          module QA
            module Harness
              module Flows
                class SampleFlow < QA::Harness::Flow
                  name "Sample Flow"
                  paths "app/views/sample/**", "app/controllers/sample_*"
                  timeout 60
                end
              end
            end
          end
        RUBY
      end

      it "prints flow name and paths" do
        stub_const("QA::Harness::Runner::FLOWS_DIR", tmp_flows_dir)
        expect { described_class.new.list! }
          .to output(a_string_including("Sample Flow").and(a_string_including("app/views/sample/**"))).to_stdout
      end
    end
  end

  # ──────────────────────────────────────────────
  # run! — SyntaxError in flow file
  # ──────────────────────────────────────────────

  describe "#run! — SyntaxError in flow file" do
    let(:flow_file) { File.join(tmp_flows_dir, "broken_flow.rb") }

    before do
      File.write(flow_file, "def this is invalid ruby ::::")
    end

    it "exits 1 and includes file path in error message" do
      stub_const("QA::Harness::Runner::FLOWS_DIR", tmp_flows_dir)
      expect { described_class.new.run!("broken_flow") }
        .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
        .and output(a_string_including("broken_flow.rb")).to_stderr
    end
  end

  # ──────────────────────────────────────────────
  # run! — filename/class mismatch
  # ──────────────────────────────────────────────

  describe "#run! — filename/class mismatch" do
    before do
      # File is named correctly but defines a differently-named class
      File.write(File.join(tmp_flows_dir, "good_name.rb"), <<~RUBY)
        module QA
          module Harness
            module Flows
              class WrongName < QA::Harness::Flow
                name "Wrong"
              end
            end
          end
        end
      RUBY
    end

    it "exits 1 with a message naming both the file and expected class" do
      stub_const("QA::Harness::Runner::FLOWS_DIR", tmp_flows_dir)
      expect { described_class.new.run!("good_name") }
        .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
        .and output(a_string_including("good_name.rb").and(a_string_including("GoodName"))).to_stderr
    end
  end

  # ──────────────────────────────────────────────
  # run! — flow file defines no class at all
  # ──────────────────────────────────────────────

  describe "#run! — flow file defines no class" do
    before do
      File.write(File.join(tmp_flows_dir, "empty_flow.rb"), "# no class defined here\n")
    end

    it "exits 1 with a message naming the expected class" do
      stub_const("QA::Harness::Runner::FLOWS_DIR", tmp_flows_dir)
      expect { described_class.new.run!("empty_flow") }
        .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
        .and output(a_string_including("empty_flow.rb").and(a_string_including("EmptyFlow"))).to_stderr
    end
  end

  # ──────────────────────────────────────────────
  # run! — two flow files defining the same class
  # ──────────────────────────────────────────────

  # ──────────────────────────────────────────────
  # run! — happy path
  # ──────────────────────────────────────────────

  describe "#run! — happy path" do
    let(:tmp_runs_dir) { Dir.mktmpdir("qa-runner-spec-tmp-") }

    after { FileUtils.rm_rf(tmp_runs_dir) }

    it "instantiates the browser, runs the flow, quits the browser, and returns cleanly" do
      File.write(File.join(tmp_flows_dir, "happy_flow.rb"), <<~RUBY)
        module QA
          module Harness
            module Flows
              class HappyFlow < QA::Harness::Flow
                name "happy_flow"
                paths "app/views/**/*"
                def run(session); end
              end
            end
          end
        end
      RUBY

      stub_const("QA::Harness::Runner::FLOWS_DIR", tmp_flows_dir)
      stub_const("QA::Harness::Runner::TMP_DIR", tmp_runs_dir)

      browser = instance_double(Ferrum::Browser, quit: nil)
      allow(Ferrum::Browser).to receive(:new).and_return(browser)

      runner = described_class.new
      expect { runner.run!("happy_flow") }.not_to raise_error

      expect(Ferrum::Browser).to have_received(:new).once
      expect(browser).to have_received(:quit).once

      created_dirs = Dir.children(tmp_runs_dir).select { |d| File.directory?(File.join(tmp_runs_dir, d)) }
      expect(created_dirs.size).to eq(1)
    end
  end

  # ──────────────────────────────────────────────
  # run! — failure-capture rescue path
  # ──────────────────────────────────────────────

  describe "#run! — failure capture" do
    let(:tmp_runs_dir) { Dir.mktmpdir("qa-runner-spec-tmp-") }

    after { FileUtils.rm_rf(tmp_runs_dir) }

    it "writes a redacted FAIL-*.html artifact and re-raises" do
      File.write(File.join(tmp_flows_dir, "broken_run_flow.rb"), <<~RUBY)
        module QA
          module Harness
            module Flows
              class BrokenRunFlow < QA::Harness::Flow
                name "broken_run_flow"
                paths "app/**"
                def run(session)
                  raise "synthetic boom"
                end
              end
            end
          end
        end
      RUBY

      stub_const("QA::Harness::Runner::FLOWS_DIR", tmp_flows_dir)
      stub_const("QA::Harness::Runner::TMP_DIR", tmp_runs_dir)

      body_with_secrets = <<~HTML
        <html><head><meta name="csrf-token" content="SECRET123"></head>
        <body><form><input type="hidden" name="authenticity_token" value="AUTH456"></form></body></html>
      HTML
      browser = instance_double(Ferrum::Browser, body: body_with_secrets, quit: nil)
      allow(Ferrum::Browser).to receive(:new).and_return(browser)

      runner = described_class.new
      # The runner warns and re-raises; capture stderr noise via output matcher.
      expect {
        expect { runner.run!("broken_run_flow") }
          .to raise_error(RuntimeError, /synthetic boom/)
      }.to output.to_stderr

      run_dir = File.join(tmp_runs_dir, Dir.children(tmp_runs_dir).first)
      fail_files = Dir.glob(File.join(run_dir, "FAIL-*.html"))
      expect(fail_files.size).to eq(1)

      contents = File.read(fail_files.first)
      expect(contents).not_to include("SECRET123")
      expect(contents).not_to include("AUTH456")
      expect(contents).to include("[REDACTED]")
    end
  end

  describe "#run! — duplicate class across flow files" do
    before do
      # First file's class name matches its filename so it loads cleanly.
      File.write(File.join(tmp_flows_dir, "shared_name.rb"), <<~RUBY)
        module QA
          module Harness
            module Flows
              class SharedName < QA::Harness::Flow
                name "First"
              end
            end
          end
        end
      RUBY
      # Second file claims SharedName but its filename maps to SecondFlow.
      File.write(File.join(tmp_flows_dir, "second_flow.rb"), <<~RUBY)
        module QA
          module Harness
            module Flows
              class SharedName < QA::Harness::Flow
                name "Second"
              end
            end
          end
        end
      RUBY
    end

    it "errors on the second file because no new constant is defined" do
      stub_const("QA::Harness::Runner::FLOWS_DIR", tmp_flows_dir)
      runner = described_class.new
      # Load first file directly so SharedName is already in the namespace.
      runner.send(:load_flow_file!, File.join(tmp_flows_dir, "shared_name.rb"))

      expect { runner.run!("second_flow") }
        .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
        .and output(a_string_including("second_flow.rb").and(a_string_including("SecondFlow"))).to_stderr
    end
  end
end
