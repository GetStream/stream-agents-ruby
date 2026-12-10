# frozen_string_literal: true

require_relative "agents/version"
require_relative "agents/errors"
require_relative "agents/generated/spec"
require_relative "agents/backend"
require_relative "agents/socket"
require_relative "agents/client"
require_relative "agents/tool_call"
require_relative "agents/tools"
require_relative "agents/responses"
require_relative "agents/session"
require_relative "agents/folder"
require_relative "agents/inbound"
require_relative "agents/edge"
require_relative "agents/knowledge"
require_relative "agents/agent"
require_relative "agents/dispatch"
require_relative "agents/router"
require_relative "agents/simulations"
require_relative "agents/usd"
require_relative "agents/spend_limits"
require_relative "agents/connections"

module GetStream
  # Server-side Ruby SDK for Stream's agents backend.
  module Agents
  end
end
