# frozen_string_literal: true

module Settings
  module Team
    # Empty-state frame for the "Pending invites" section. Rendered both
    # in TeamView (initial GET, hidden via CSS when any invites exist) and
    # as a turbo_stream.replace target when the LAST pending invite is
    # revoked, so the "No pending invites." copy reappears without a full
    # page reload (PR #136 critique finding #36).
    class InvitesEmptyStateComponent < ApplicationView
      include SharedClasses

      EMPTY = "text-muted text-sm py-8 text-center"

      def initialize(hidden: false)
        @hidden = hidden
      end

      def view_template
        div(id: "team_invites_empty", class: ("hidden" if @hidden)) do
          p(class: EMPTY) { "No pending invites." }
        end
      end
    end
  end
end
