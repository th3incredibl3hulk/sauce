# frozen_string_literal: true

class InviteService
  EXPIRY = 7.days
  PENDING_EMAIL_INDEX = "index_invites_one_pending_per_email_per_tenant"
  Issued = Data.define(:invite, :raw_token, :accept_url)

  def self.create_invite(tenant:, inviter:, email:, role:)
    raise ArgumentError, "inviter tenant mismatch: inviter=#{inviter.id} inviter_tenant=#{inviter.tenant_id} target_tenant=#{tenant.id}" if inviter.tenant_id != tenant.id

    raw_token = SecureRandom.urlsafe_base64(32)
    digest    = Digest::SHA256.hexdigest(raw_token)
    normalized_email = email.to_s.strip.downcase

    # sauce-odip: emit an absolute URL (scheme + host + path) so admins can paste
    # the link directly into chat/email. Host comes from default_url_options,
    # which is configured per-environment (BIRD_PUBLIC_URL in prod).
    #
    # Subdomain-per-tenant note: when Finch moves to a `<slug>.finch.example.com`
    # routing model, this call must override `host:` per invite — the invite
    # link's host has to match the tenant's subdomain or the invitee lands on
    # the wrong tenant. Requires a per-tenant host source (env template like
    # BIRD_TENANT_HOST_TEMPLATE="%{slug}.finch.example.com", or a tenants.host
    # column) plus passing `host:` explicitly to accept_invite_url here.
    #
    # IMPORTANT: URL generation runs BEFORE the INSERT so that a missing-host
    # error (or any other routing failure) does not leave an orphan Invite row
    # that can never be accepted.
    accept_url = Rails.application.routes.url_helpers.accept_invite_url(
      tenant_slug: tenant.slug, token: raw_token
    )

    invite = begin
      Invite.create!(
        tenant:       tenant,
        invited_by:   inviter,
        email:        normalized_email,
        role:         role,
        token_digest: digest,
        expires_at:   EXPIRY.from_now
      )
    rescue ActiveRecord::RecordNotUnique => e
      # Postgres surfaces the constraint name in PG::UniqueViolation#message (the
      # `cause` of ActiveRecord::RecordNotUnique). Prefer the underlying PG error
      # message — Rails' wrapper text is derived from it, so checking the cause
      # is one layer closer to the source of truth. Fall back to e.message in
      # the (defensive) case where cause is missing.
      pg_message = e.cause&.message || e.message
      raise unless pg_message.include?(PENDING_EMAIL_INDEX)
      shadow = Invite.new(tenant: tenant, invited_by: inviter, email: normalized_email, role: role)
      shadow.errors.add(:email, :taken)
      raise ActiveRecord::RecordInvalid.new(shadow)
    end

    Rails.logger.info(
      "[invites] issued tenant=#{tenant.id} inviter=#{inviter.id} " \
      "id=#{invite.id} digest_prefix=#{digest[0, 8]} " \
      "role=#{role} expires=#{invite.expires_at.iso8601}"
    )

    Issued.new(invite: invite, raw_token: raw_token, accept_url: accept_url)
  end
end
