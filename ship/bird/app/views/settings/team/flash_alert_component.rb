# frozen_string_literal: true

module Settings
  module Team
    # Renders the persistent #flash-alert slot used by turbo_stream.replace
    # responses from Settings::MembersController. Keeps FLASH_ALERT styling
    # in one place (SharedClasses) and eliminates html_safe string literals
    # in the controller.
    class FlashAlertComponent < ApplicationView
      include SharedClasses

      def initialize(message:)
        @message = message
      end

      def view_template
        div(id: "flash-alert", role: "status") do
          div(class: FLASH_ALERT) { @message }
        end
      end
    end
  end
end
