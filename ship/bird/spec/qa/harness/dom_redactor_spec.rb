require_relative "../spec_helper"
require "dom_redactor"

RSpec.describe QA::Harness::DomRedactor do
  subject(:redact) { described_class.redact(html) }

  describe ".redact" do
    context "when target 1 is a password input value" do
      let(:html) do
        '<html><body><input type="password" value="s3cr3t"></body></html>'
      end

      it "removes the value attribute from password inputs" do
        doc = Nokogiri::HTML(redact)
        node = doc.at_css('input[type="password"]')
        expect(node["value"]).to be_nil
      end
    end

    context "when target 2 has token query params in URL attributes" do
      let(:html) do
        '<html><body>' \
          '<a href="/accept?invitation_token=abc123&foo=bar">link</a>' \
          '<img src="/img?reset_token=xyz">' \
          '<form action="/confirm?token=tok&other=1"></form>' \
          '</body></html>'
      end

      it "redacts token param values in href, src, action" do
        doc = Nokogiri::HTML(redact)
        expect(doc.at_css("a")["href"]).to eq("/accept?invitation_token=[REDACTED]&foo=bar")
        expect(doc.at_css("img")["src"]).to eq("/img?reset_token=[REDACTED]")
        expect(doc.at_css("form")["action"]).to eq("/confirm?token=[REDACTED]&other=1")
      end
    end

    context "when target 3 is a csrf-token meta tag" do
      let(:html) do
        '<html><head><meta name="csrf-token" content="realtoken123"></head><body></body></html>'
      end

      it "sets csrf-token meta content to [REDACTED]" do
        doc = Nokogiri::HTML(redact)
        node = doc.at_css('meta[name="csrf-token"]')
        expect(node["content"]).to eq("[REDACTED]")
      end
    end

    context "when target 4 is an authenticity_token hidden input" do
      let(:html) do
        '<html><body>' \
          '<input type="hidden" name="authenticity_token" value="genuine_token">' \
          '</body></html>'
      end

      it "sets authenticity_token value to [REDACTED]" do
        doc = Nokogiri::HTML(redact)
        node = doc.at_css('input[type="hidden"][name="authenticity_token"]')
        expect(node["value"]).to eq("[REDACTED]")
      end
    end

    context "when all four targets are present" do
      let(:html) do
        <<~HTML
          <html>
            <head>
              <meta name="csrf-token" content="csrf_abc">
            </head>
            <body>
              <form action="/confirm?confirmation_token=tok123" method="post">
                <input type="hidden" name="authenticity_token" value="at_val">
                <input type="password" value="pw">
                <a href="/x?token=tkn&ok=1">click</a>
                <button type="submit">Go</button>
              </form>
            </body>
          </html>
        HTML
      end

      it "redacts all four targets simultaneously" do
        doc = Nokogiri::HTML(redact)

        expect(doc.at_css('meta[name="csrf-token"]')["content"]).to eq("[REDACTED]")
        expect(doc.at_css('input[type="hidden"][name="authenticity_token"]')["value"]).to eq("[REDACTED]")
        expect(doc.at_css('input[type="password"]')["value"]).to be_nil
        expect(doc.at_css("form")["action"]).to include("confirmation_token=[REDACTED]")
        expect(doc.at_css("a")["href"]).to eq("/x?token=[REDACTED]&ok=1")
      end
    end

    context "when URL contains expanded token params (api_key, etc.)" do
      let(:html) do
        '<html><body><a href="/v1/data?api_key=BAD_KEY&keep=ok">link</a></body></html>'
      end

      it "redacts api_key value" do
        doc = Nokogiri::HTML(redact)
        href = doc.at_css("a")["href"]
        expect(href).to include("[REDACTED]")
        expect(href).not_to include("BAD_KEY")
        expect(href).to include("keep=ok")
      end
    end

    context "when parse fails" do
      it "returns suppressed placeholder and does not raise" do
        allow(Nokogiri).to receive(:HTML).and_raise(StandardError, "boom")
        result = described_class.redact("<html></html>")
        expect(result).to eq("[redactor: parse failed, body suppressed]")
      end
    end
  end

  describe ".redact_url_tokens" do
    it "redacts token params from a plain string (backtrace line)" do
      input  = "https://example.com/foo?invitation_token=BAD&keep=ok"
      output = described_class.redact_url_tokens(input)
      expect(output).to include("[REDACTED]")
      expect(output).not_to include("BAD")
      expect(output).to include("keep=ok")
    end

    it "returns nil unchanged" do
      expect(described_class.redact_url_tokens(nil)).to be_nil
    end
  end
end
