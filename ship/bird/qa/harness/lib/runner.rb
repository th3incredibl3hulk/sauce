require "fileutils"
require "ferrum"
require_relative "errors"
require_relative "flow"
require_relative "session"
require_relative "dom_redactor"

module QA
  module Harness
    class Runner
      FLOWS_DIR = File.expand_path("../../flows", __FILE__)
      TMP_DIR   = File.expand_path("../../../../tmp/qa-screenshots", __FILE__)

      def initialize(run_id: nil)
        @run_id_override = run_id
      end

      def list!
        flow_files = Dir.glob(File.join(FLOWS_DIR, "*.rb")).sort

        if flow_files.empty?
          puts "(no flows defined)"
          exit 0
        end

        flow_files.each do |file|
          klass = load_flow_file!(file)
          next unless klass
          puts "#{klass.name}\t#{klass.paths.join(", ")}"
        end
      end

      def run!(flow_name)
        flow_file = File.join(FLOWS_DIR, "#{flow_name}.rb")

        unless File.exist?(flow_file)
          warn "Error: no flow file found for #{flow_name.inspect} (expected #{flow_file})"
          exit 1
        end

        klass = load_flow_file!(flow_file)

        run_id = @run_id_override || generate_run_id
        run_dir = File.join(TMP_DIR, run_id)
        FileUtils.mkdir_p(run_dir)

        browser = Ferrum::Browser.new(headless: true, timeout: 15, process_timeout: 15)
        session = Session.new(browser, run_dir: run_dir)
        session.deadline = Time.now + klass.timeout

        flow = klass.new

        begin
          flow.run(session)
        rescue => e
          # Failure-capture: dump redacted body to HTML artifact
          begin
            raw_body = browser.body
            redacted = DomRedactor.redact(raw_body)
            label = e.class.name.gsub("::", "-")
            dump_path = File.join(run_dir, "FAIL-#{label}.html")
            File.write(dump_path, redacted)
          rescue => capture_error
            warn "Warning: failure-capture itself failed: #{capture_error.class}: #{capture_error.message}"
          end
          warn "Flow #{flow_name} failed: #{e.class}: #{e.message}"
          warn DomRedactor.redact_url_tokens(e.backtrace.join("\n"))
          raise
        ensure
          browser.quit
        end
      end

      private

      def load_flow_file!(file)
        # Ensure the Flows namespace exists so the constants-diff below works
        # even on the very first flow file loaded in a fresh process.
        QA::Harness.const_set(:Flows, Module.new) unless QA::Harness.const_defined?(:Flows, false)

        expected = filename_to_class_name(File.basename(file, ".rb"))
        before = QA::Harness::Flows.constants

        begin
          require File.expand_path(file)
        rescue SyntaxError, LoadError => e
          warn "Error: failed to load flow file #{file} (expected class #{expected}): #{e.class}: #{e.message}"
          exit 1
        end

        after = QA::Harness::Flows.constants
        new_consts = after - before

        unless new_consts.include?(expected.to_sym)
          warn "Error: flow file #{file} did not define QA::Harness::Flows::#{expected}. New constants from this file: #{new_consts.inspect}"
          exit 1
        end

        QA::Harness::Flows.const_get(expected)
      end

      def filename_to_class_name(basename)
        basename.split("_").map(&:capitalize).join
      end

      def generate_run_id
        Time.now.utc.strftime("%Y%m%dT%H%M%S")
      end
    end
  end
end
