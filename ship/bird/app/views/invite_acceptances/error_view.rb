# frozen_string_literal: true

module InviteAcceptances
  # ErrorView — renders an informative error page for invite resolution failures.
  # Reasons: :expired, :already_accepted, :invalid, :email_collision, :retry.
  #
  # `mode:` selects copy tailored to the originating flow:
  #   :invite  (default) — teammate invite redemption.
  #   :signup            — seed-admin signup link redemption (operator-issued
  #                        workspace setup link; recipient is not "invited" in
  #                        the teammate sense, so "invite" language is wrong).
  class ErrorView < ApplicationView
    include SharedClasses

    BUTTON = "inline-flex items-center justify-center bg-accent text-background font-medium px-5 py-2.5 rounded text-sm tracking-wide hover:bg-accent/90 focus:outline-none focus:ring-2 focus:ring-accent focus:ring-offset-2 focus:ring-offset-background transition-colors"

    def initialize(reason:, tenant: nil, invite: nil, accept_path: nil, mode: :invite)
      @reason = reason
      @tenant = tenant
      @invite = invite
      @accept_path = accept_path
      @mode = mode
    end

    def view_template
      content_for(:title, "#{title_text} — Finch")
      div(class: INVITE_SHELL) do
        p(class: INVITE_EYEBROW) { eyebrow_text }

        case @reason
        when :expired
          h1(class: INVITE_TITLE) { "#{link_noun.capitalize} has expired." }
          p(class: "text-base text-muted mb-6") do
            expiry_date = @invite&.expires_at&.to_date&.to_s || "unknown date"
            if @mode == :signup
              "Signup links are valid for 7 days. This one expired on #{expiry_date}. Ask your Finch contact to issue a new one."
            else
              "Invite links are valid for 7 days. This one expired on #{expiry_date}. Ask your teammate to send a new one."
            end
          end
        when :already_accepted
          h1(class: INVITE_TITLE) { "You're already set up." }
          p(class: "text-base text-muted mb-6") do
            tenant_name = @tenant&.name || "this workspace"
            if @mode == :signup
              "This signup link has already been used to create an admin account. Sign in to #{tenant_name} to continue."
            else
              "This invite has already been used to create an account. Sign in to #{tenant_name} to continue."
            end
          end
          a(href: "/login", class: BUTTON) { "Sign in" }
        when :email_collision
          h1(class: INVITE_TITLE) { "Account already exists." }
          p(class: "text-base text-muted mb-6") do
            tenant_name = @tenant&.name || "this workspace"
            email_hint = @invite&.email ? " with #{@invite.email}" : ""
            "An account#{email_hint} already exists in #{tenant_name}."
          end
          a(href: "/login", class: BUTTON) { "Sign in instead" }
        when :retry
          h1(class: INVITE_TITLE) { "Something went wrong." }
          p(class: "text-base text-muted mb-6") do
            if @mode == :signup
              "Something went wrong setting up your workspace. Please try again."
            else
              "Something went wrong processing your invitation. Please try again."
            end
          end
          if @accept_path
            a(href: @accept_path, class: BUTTON) { "Try again" }
          end
        else
          # :invalid and any unknown reason
          h1(class: INVITE_TITLE) { "This link isn't valid." }
          p(class: "text-base text-muted mb-6") do
            if @mode == :signup
              "This signup link is invalid or has been revoked. If you received it recently, ask your Finch contact to issue a fresh one."
            else
              "This invite link is invalid or has been revoked. If you received it recently, ask your teammate to send a fresh one."
            end
          end
        end
      end
    end

    private

    def eyebrow_text
      @mode == :signup ? "Workspace setup" : "Invitation"
    end

    def link_noun
      @mode == :signup ? "this signup link" : "this invite"
    end

    def title_text
      case @reason
      when :expired then @mode == :signup ? "This signup link has expired" : "This invite has expired"
      when :already_accepted then "You're already set up"
      when :email_collision then "Account already exists"
      when :retry then "Something went wrong"
      else "This link isn't valid"
      end
    end
  end
end
