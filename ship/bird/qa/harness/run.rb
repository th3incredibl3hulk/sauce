#!/usr/bin/env ruby
# frozen_string_literal: true

#
# QA Harness entry point.
#
# Usage:
#   bundle exec ruby ship/bird/qa/harness/run.rb --list
#   bundle exec ruby ship/bird/qa/harness/run.rb [--run-id <id>] <flow_name>
#
# Environment:
#   BIRD_PUBLIC_URL     — base URL of the Bird instance under test (required at flow runtime)
#   HARNESS_EMAIL       — login email for sign_in (required at flow runtime)
#   HARNESS_PASSWORD    — login password for sign_in (required at flow runtime)
#   QA_RUN_ID           — override generated run ID (CLI --run-id wins on conflict)

$LOAD_PATH.unshift(File.expand_path("lib", __dir__))
require_relative "lib/runner"

def usage!
  warn "Usage: run.rb --list"
  warn "       run.rb [--run-id <id>] <flow_name>"
  exit 2
end

args = ARGV.dup
run_id = ENV["QA_RUN_ID"]
list_mode = false

# Parse flags
while args.first&.start_with?("-")
  flag = args.shift
  case flag
  when "--list"
    list_mode = true
  when "--run-id"
    run_id = args.shift
    if run_id.nil? || run_id.start_with?("-")
      warn "Error: --run-id requires an argument"
      usage!
    end
  else
    warn "Error: unknown flag #{flag.inspect}"
    usage!
  end
end

if list_mode
  QA::Harness::Runner.new.list!
else
  flow_name = args.shift
  if flow_name.nil?
    warn "Error: flow name required"
    usage!
  end

  unless args.empty?
    warn "Error: unexpected arguments: #{args.inspect}"
    usage!
  end

  begin
    QA::Harness::Runner.new(run_id: run_id).run!(flow_name)
  rescue => _e
    exit 1
  end
end
