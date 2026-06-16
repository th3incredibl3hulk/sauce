# frozen_string_literal: true

# ClipboardStub — system-spec helper for stubbing `navigator.clipboard`.
#
# Headless Chrome (Cuprite) may deny clipboard permissions, and
# `navigator.clipboard` is non-configurable in that environment — direct
# assignment is silently ignored. Use `Object.defineProperty` to actually
# replace it.
#
# Usage from a `type: :system` spec:
#   stub_navigator_clipboard            # writeText resolves
#   stub_navigator_clipboard(:reject)   # writeText rejects with an Error
module ClipboardStub
  # @param outcome [Symbol] :resolve (default) or :reject
  # @param error_message [String] message for the rejected Error
  def stub_navigator_clipboard(outcome = :resolve, error_message: "denied")
    write_text_body =
      case outcome
      when :resolve then "return Promise.resolve();"
      when :reject  then "return Promise.reject(new Error(#{error_message.to_json}));"
      else raise ArgumentError, "outcome must be :resolve or :reject (got #{outcome.inspect})"
      end

    page.execute_script(<<~JS)
      Object.defineProperty(navigator, 'clipboard', {
        configurable: true,
        value: { writeText: function(v) { #{write_text_body} } }
      });
    JS
  end
end

RSpec.configure do |config|
  config.include ClipboardStub, type: :system
end
