require "nokogiri"

module QA
  module Harness
    module DomRedactor
      # Covers token-like query-parameter names in URLs and plain strings.
      # Names matched (case-insensitive):
      #   token, reset_token, invitation_token, confirmation_token,
      #   api_key, apikey,
      #   access_token, refresh_token, id_token, auth_token,
      #   jwt,
      #   password,
      #   client_secret, secret,
      #   sig, signature
      TOKEN_PARAM_RE = /(\b(?:api_?key|access_token|refresh_token|id_token|auth_token|jwt|password|client_secret|secret|sig(?:nature)?|token|reset_token|invitation_token|confirmation_token)=)[^&"'\s]+/i

      module_function

      # Redact token query-param values from a plain string (no HTML parsing).
      # Safe to call on backtraces, log lines, or any string that may contain URLs.
      def redact_url_tokens(str)
        return str if str.nil?
        str.to_s.gsub(TOKEN_PARAM_RE, '\1[REDACTED]')
      end

      def redact(html_string)
        doc = Nokogiri::HTML(html_string)

        # 1. Remove value from password inputs
        doc.css('input[type="password"]').each do |node|
          node.remove_attribute("value")
        end

        # 2. Redact token query params in URL attributes and text nodes
        url_attrs = %w[href src action]
        doc.traverse do |node|
          if node.element?
            # Named URL attributes
            url_attrs.each do |attr|
              val = node[attr]
              next unless val
              node[attr] = val.gsub(TOKEN_PARAM_RE, '\1[REDACTED]')
            end
            # data-* attributes ending in -url or -href
            node.attributes.each do |name, attr|
              next unless name.start_with?("data-") && (name.end_with?("-url") || name.end_with?("-href"))
              attr.value = attr.value.gsub(TOKEN_PARAM_RE, '\1[REDACTED]')
            end
          elsif node.text?
            content = node.content
            if content.match?(TOKEN_PARAM_RE)
              node.content = content.gsub(TOKEN_PARAM_RE, '\1[REDACTED]')
            end
          end
        end

        # 3. Redact csrf-token meta tag
        doc.css('meta[name="csrf-token"]').each do |node|
          node["content"] = "[REDACTED]"
        end

        # 4. Redact authenticity_token hidden input
        doc.css('input[type="hidden"][name="authenticity_token"]').each do |node|
          node["value"] = "[REDACTED]"
        end

        doc.to_html
      rescue StandardError
        "[redactor: parse failed, body suppressed]"
      end
    end
  end
end
