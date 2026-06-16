# frozen_string_literal: true

module Invites
  class IssuedView < ApplicationView
    include SharedClasses

    AUTH_SHELL = INVITE_SHELL
    EYEBROW    = INVITE_EYEBROW
    TITLE      = INVITE_TITLE
    FIELD      = "mb-5"
    LABEL      = "block text-xs font-medium tracking-[0.12em] uppercase text-muted mb-2"
    INPUT      = "w-full border border-foreground/15 rounded px-3 py-2.5 bg-transparent text-foreground font-mono text-sm focus:outline-none"
    COPY_BTN   = "inline-flex items-center justify-center bg-accent text-background font-medium px-5 py-2.5 rounded text-sm tracking-wide hover:bg-accent/90 focus:outline-none focus:ring-2 focus:ring-accent focus:ring-offset-2 focus:ring-offset-background transition-colors mt-3"
    NOTICE     = "text-sm text-muted mt-4 leading-relaxed"

    def initialize(invite:, accept_url:)
      @invite     = invite
      @accept_url = accept_url
    end

    def view_template
      div(class: AUTH_SHELL) do
        p(class: EYEBROW) { "Settings" }
        h1(class: TITLE) { "Invite ready" }

        div(class: FIELD, data: { controller: "clipboard" }) do
          label(for: "accept_url", class: LABEL) { "Accept URL" }
          input(
            type: "text",
            id: "accept_url",
            name: "accept_url",
            value: @accept_url,
            class: INPUT,
            readonly: true,
            autofocus: true,
            data: { clipboard_target: "source", action: "focus->clipboard#select" }
          )
          button(
            type: "button",
            class: COPY_BTN,
            data: { action: "click->clipboard#copy" }
          ) { "Copy link" }
        end

        p(class: NOTICE) do
          plain "This link expires in 7 days. Send it to "
          strong { @invite.email }
          plain " out-of-band — we don't email it yet."
        end
      end
    end
  end
end
