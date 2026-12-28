# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../lib/skit_entra_sync'
%w[certificate graph_client planner safety_checks].each { |name| require_relative "../lib/skit_entra_sync/#{name}" }
