# frozen_string_literal: true

# SystemHelper — mixin for system specs.
#
# JS errors fail specs via Cuprite's `js_errors: true` driver option (raises
# `Ferrum::JavaScriptError` on `Runtime.exceptionThrown`). No
# additional after-hook needed.
#
# Auto-included in all `type: :system` specs via the shared context below.
module SystemHelper
  # Returns the default tenant ID used for system specs.
  # Delegates to BrainStub so the value stays in one place.
  def current_tenant_id
    BrainStub::DEFAULT_TENANT_ID
  end
end

RSpec.shared_context "system spec" do
  include SystemHelper
end

RSpec.configure do |config|
  config.include_context "system spec", type: :system
end
