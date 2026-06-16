# frozen_string_literal: true

# Include ActiveSupport time helpers globally so specs can use travel_to
# without explicitly including ActiveSupport::Testing::TimeHelpers.
RSpec.configure do |config|
  config.include ActiveSupport::Testing::TimeHelpers
end
