# frozen_string_literal: true

module Tabs
  # Shared helpers for reading Brain JSON server hashes that may arrive with
  # string OR symbol keys depending on the call path (BrainClient
  # deserialization vs. an in-memory pending_server_hash rebuilt from params
  # on a controller error). Extracted from McpServerRowComponent to eliminate
  # the duplicate definitions.
  module ServerHashAccessor
    # Read a field by name from @server, trying string key first then symbol.
    def server_field(name)
      @server[name.to_s] || @server[name.to_sym]
    end

    # Read the `active` boolean from @server.
    #
    # Must use explicit key-presence detection because `false` is a valid value
    # — a plain `||` would silently fall through when the string key is present
    # but false.
    def server_active
      return @server["active"] if @server.key?("active")
      @server[:active]
    end
  end
end
