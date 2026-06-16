# frozen_string_literal: true

module Settings
  module Team
    # Renders the persistent #flash-notice slot used by turbo_stream.replace
    # responses from Settings::TeamInvitesController for success notices
    # (e.g. "Invite sent."). Sibling to FlashAlertComponent.
    class FlashNoticeComponent < ApplicationView
      include SharedClasses

      FLASH_NOTICE = "rounded-md border border-foreground/10 bg-foreground/5 text-foreground text-sm px-4 py-3 mb-6"

      def initialize(message: nil)
        @message = message
      end

      def view_template
        div(id: "flash-notice", role: "status") do
          if @message.present?
            div(class: FLASH_NOTICE) { @message }
          end
        end
      end
    end
  end
end
