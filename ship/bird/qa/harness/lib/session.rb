require_relative "errors"
require_relative "screenshot"

module QA
  module Harness
    class Session
      POLL_INTERVAL = 0.05

      attr_accessor :deadline

      def initialize(browser, run_dir:)
        @browser = browser
        @run_dir = run_dir
        @screenshot = Screenshot.new(run_dir)
        @deadline = nil
      end

      def goto(path)
        @browser.goto(ENV.fetch("BIRD_PUBLIC_URL") + path)
      end

      # Polls until selector is found, or per-call timeout / flow deadline expires.
      def await(selector, timeout: 5)
        per_call_deadline = Time.now + timeout
        loop do
          node = @browser.at_css(selector)
          return node if node

          check_deadline(per_call_deadline, selector: selector)
          sleep POLL_INTERVAL
        end
      end

      # Polls until block yields truthy, or per-call timeout / flow deadline expires.
      def await_predicate(timeout: 5, &block)
        per_call_deadline = Time.now + timeout
        loop do
          result = yield self
          return result if result

          check_deadline(per_call_deadline)
          sleep POLL_INTERVAL
        end
      end

      def click(selector)
        await(selector).click
      end

      def fill(selector, value)
        await(selector).focus.type(value)
      end

      def screenshot(label)
        @screenshot.capture(@browser, label)
      end

      def evaluate(js)
        @browser.evaluate(js)
      end

      def sign_in(email = ENV.fetch("HARNESS_EMAIL"), password = ENV.fetch("HARNESS_PASSWORD"))
        goto("/login")
        fill('input[name="login"]', email)
        fill('input[name="password"]', password)
        @browser.evaluate('document.querySelector(\'form[action="/login"]\').submit()')
        await_predicate(timeout: 10) { !@browser.current_url.include?("/login") }
      end

      private

      def check_deadline(per_call_deadline, selector: nil)
        # Whichever fires first — per-call deadline or flow deadline
        nearest = [ @deadline, per_call_deadline ].compact.min
        return unless nearest && Time.now >= nearest

        limit = (nearest == @deadline) ? :flow : :call
        raise QA::Harness::DeadlineExceeded.new(limit: limit, selector: selector)
      end
    end
  end
end
