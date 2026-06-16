# frozen_string_literal: true

# action_policy configuration
#
# Bird uses `account` as the authorization context (not `user`).
# Disable the default `authorize :user, through: :current_user` registration
# that the Railtie would otherwise add to ActionController::Base —
# it would cause NoMethodError since we have no `current_user` method.
Rails.application.config.action_policy.controller_authorize_current_user = false
