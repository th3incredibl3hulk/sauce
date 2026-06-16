# frozen_string_literal: true

class BrainClient # reopen — brain_client.rb defines BrainClient as a class
  module Telemetry
    LOG_PREFIX = "[BrainClient] TenantMismatch"
    # Covers ASCII control chars (\x00-\x1f), DEL (\x7f), and Unicode line/paragraph
    # separators (U+2028, U+2029) in addition to the \s class (space, tab, CR, LF, FF, VT).
    SANITIZE_PATTERN = /[\s\x00-\x1f\x7f  ]/
    MSG_MAX = 256
    KV_MAX  = 128

    def self.log_tenant_mismatch(error:, account: nil, tenant: nil, **extra)
      msg = sanitize(error.message, MSG_MAX)
      pairs = { account: account, tenant: tenant, **extra }
              .map { |k, v| "#{k}=#{sanitize(v, KV_MAX)}" }
              .join(" ")
      Rails.logger.error("#{LOG_PREFIX}: #{msg} #{pairs}")
    end

    def self.sanitize(value, max)
      value.to_s.gsub(SANITIZE_PATTERN, "_").slice(0, max)
    end
    private_class_method :sanitize
  end
end
