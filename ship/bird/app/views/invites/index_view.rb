# frozen_string_literal: true

module Invites
  class IndexView < ApplicationView
    include SharedClasses

    SHELL      = INVITE_SHELL
    EYEBROW    = INVITE_EYEBROW
    TITLE      = INVITE_TITLE
    # Table primitives promoted to SharedClasses for reuse across future
    # pending-resource tables. Aliased locally to keep this view's template
    # readable.
    TABLE      = TABLE_FRAME
    TH         = TABLE_TH
    TD         = TABLE_TD
    EMPTY      = TABLE_EMPTY
    NEW_LINK   = "inline-flex items-center justify-center bg-accent text-background font-medium px-5 py-2.5 rounded text-sm tracking-wide hover:bg-accent/90 focus:outline-none transition-colors mb-6"

    def initialize(invites:)
      @invites = invites
    end

    def view_template
      div(class: SHELL) do
        p(class: EYEBROW) { "Settings" }
        h1(class: TITLE) { "Pending invites" }

        a(href: "/settings/invites/new", class: NEW_LINK) { "New invite" }

        if @invites.empty?
          p(class: EMPTY) { "No pending invites." }
        else
          table(class: TABLE) do
            thead do
              tr do
                th(class: TH) { "Email" }
                th(class: TH) { "Role" }
                th(class: TH) { "Expires" }
                th(class: TH) { "Issued by" }
              end
            end
            tbody do
              @invites.each do |invite|
                tr do
                  td(class: TD) { invite.email }
                  td(class: TD) { invite.role.to_s.capitalize }
                  td(class: TD) { invite.expires_at.strftime("%Y-%m-%d %H:%M %Z") }
                  td(class: TD) { invite.invited_by&.email || "deleted" }
                end
              end
            end
          end
        end
      end
    end
  end
end
