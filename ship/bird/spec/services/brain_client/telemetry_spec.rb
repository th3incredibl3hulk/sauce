# frozen_string_literal: true

require "rails_helper"

RSpec.describe BrainClient::Telemetry, type: :service do
  describe ".log_tenant_mismatch" do
    subject(:log_mismatch) { described_class.log_tenant_mismatch(**kwargs) }

    let(:error) { StandardError.new("tenant mismatch detected") }

    before { allow(Rails.logger).to receive(:error) }

    context "when called with a normal error message" do
      # Spaces in the error message are sanitized to "_" by SANITIZE_PATTERN (\s covers space).
      let(:kwargs) { { error: error, account: "a", tenant: "t" } }

      it "emits the expected structured log line with spaces replaced by underscores" do
        log_mismatch
        expect(Rails.logger).to have_received(:error).with(
          "[BrainClient] TenantMismatch: tenant_mismatch_detected account=a tenant=t"
        )
      end
    end

    context "when account and tenant are nil" do
      # Spaces in the error message are sanitized to "_".
      let(:kwargs) { { error: error, account: nil, tenant: nil } }

      it "preserves keys with empty values" do
        log_mismatch
        expect(Rails.logger).to have_received(:error).with(
          "[BrainClient] TenantMismatch: tenant_mismatch_detected account= tenant="
        )
      end
    end

    context "with extra keyword arguments" do
      # Spaces in the error message are sanitized to "_". Real IDs (sd1, p1) are unaffected.
      let(:kwargs) { { error: error, account: "a", tenant: "t", source_document: "sd1", project: "p1" } }

      it "appends extra key=value pairs after the standard ones" do
        log_mismatch
        expect(Rails.logger).to have_received(:error).with(
          "[BrainClient] TenantMismatch: tenant_mismatch_detected account=a tenant=t source_document=sd1 project=p1"
        )
      end
    end

    context "when an extra value contains an injected space (log-splitting attack)" do
      # Space is replaced with "_", preventing "abc account=evil" from masquerading
      # as two separate kv pairs in log aggregators.
      let(:error) { StandardError.new("mismatch") }
      let(:kwargs) { { error: error, account: "a", tenant: "t", note: "abc account=evil" } }

      it "replaces space with underscore so the injection cannot split kv boundaries" do
        log_mismatch
        expect(Rails.logger).to have_received(:error).with(
          "[BrainClient] TenantMismatch: mismatch account=a tenant=t note=abc_account=evil"
        )
      end
    end

    context "when an extra value contains whitespace (sanitization of **extra)" do
      # Embedded whitespace is replaced with "_" — not collapsed, not dropped.
      let(:error) { StandardError.new("mismatch") }
      let(:kwargs) { { error: error, account: "a", tenant: "t", note: "abc injected" } }

      it "sanitizes the extra value with underscore replacement" do
        log_mismatch
        expect(Rails.logger).to have_received(:error).with(
          "[BrainClient] TenantMismatch: mismatch account=a tenant=t note=abc_injected"
        )
      end
    end

    context "when the error message contains newline or carriage return characters" do
      let(:error) { StandardError.new("bad\nvalue\r injected") }
      let(:kwargs) { { error: error, account: "a", tenant: "t" } }

      # "\n", "\r", and " " are all matched by SANITIZE_PATTERN and replaced with "_".
      it "replaces \\n, \\r, and spaces with underscores" do
        log_mismatch
        expect(Rails.logger).to have_received(:error).with(
          "[BrainClient] TenantMismatch: bad_value__injected account=a tenant=t"
        )
      end
    end

    context "when the error message contains Unicode line separators (U+2028 / U+2029)" do
      let(:error) { StandardError.new("line para end") }
      let(:kwargs) { { error: error, account: "a", tenant: "t" } }

      # U+2028 and U+2029 are included in SANITIZE_PATTERN and replaced with "_".
      it "replaces Unicode line/paragraph separators with underscores" do
        log_mismatch
        expect(Rails.logger).to have_received(:error).with(
          "[BrainClient] TenantMismatch: line_para_end account=a tenant=t"
        )
      end
    end

    context "when the error message contains DEL (\\x7f)" do
      let(:error) { StandardError.new("bad\x7fvalue") }
      let(:kwargs) { { error: error, account: "a", tenant: "t" } }

      # \x7f (DEL) is included in SANITIZE_PATTERN and replaced with "_".
      it "replaces DEL with underscore" do
        log_mismatch
        expect(Rails.logger).to have_received(:error).with(
          "[BrainClient] TenantMismatch: bad_value account=a tenant=t"
        )
      end
    end

    context "when the error message exceeds 256 characters" do
      let(:long_message) { "x" * 300 }
      let(:error) { StandardError.new(long_message) }
      let(:kwargs) { { error: error, account: "a", tenant: "t" } }

      it "truncates the message to 256 characters" do
        log_mismatch
        expect(Rails.logger).to have_received(:error).with(
          satisfy { |msg|
            sanitized_msg = msg.sub(/\A\[BrainClient\] TenantMismatch: /, "").sub(/ account=a tenant=t\z/, "")
            sanitized_msg.length == 256
          }
        )
      end
    end
  end
end
