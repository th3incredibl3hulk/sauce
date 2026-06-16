# frozen_string_literal: true

class OauthGrant < ApplicationRecord
  # rodauth-oauth uses the `type` column to record the grant_type
  # (e.g. "client_credentials"), which collides with ActiveRecord STI.
  #
  # Setting inheritance_column to nil disables STI for this model. This is
  # explicit and stable across Rails versions: AR consults
  # `self.class.inheritance_column` on instantiation, and a nil value tells
  # AR to skip the STI lookup entirely. A future Rails bump cannot silently
  # re-enable STI here without removing this assignment — guarded by
  # spec/requests/oauth_token_spec.rb (token issuance writes a row whose
  # `type` is "client_credentials", not a class name).
  self.inheritance_column = nil
end
