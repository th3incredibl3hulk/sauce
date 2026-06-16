module QA
  module Harness
    class DeadlineExceeded < StandardError
      attr_reader :limit, :selector

      def initialize(limit:, selector: nil)
        @limit = limit
        @selector = selector
        msg = "deadline exceeded (#{limit})"
        msg += " waiting for selector #{selector.inspect}" if selector
        super(msg)
      end
    end
  end
end
