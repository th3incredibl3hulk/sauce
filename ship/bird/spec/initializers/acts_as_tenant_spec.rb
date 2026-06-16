# frozen_string_literal: true

require "rails_helper"

# Pin: acts_as_tenant must run with `require_tenant = true` in EVERY Rails
# environment, including test. The initializer at config/initializers/acts_as_tenant.rb
# is the authoritative source. A previous workaround relaxed it in test
# (`!Rails.env.test?`) so factories that didn't set a current_tenant could
# save without raising NoTenantSet — but that hid the production-correct
# guard from the spec suite. With FinchTenantSetup wrapping each example in
# `ActsAsTenant.with_tenant(finch)`, specs run under a real tenant and the
# guard fires for any unscoped write that escapes the wrap.
#
# If a future change re-introduces the test-env relaxation, this spec fails.
RSpec.describe ActsAsTenant do
  describe ".configuration" do
    it "has require_tenant enabled" do
      expect(described_class.configuration.require_tenant).to be(true)
    end
  end
end
