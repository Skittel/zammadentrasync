# frozen_string_literal: true

# Synchronizes Microsoft Entra ID security group memberships to Zammad permissions.
module SkitEntraSync
  VERSION = '0.0.8'

  # Access given to a Zammad ticket group. RW wins if a user is in both groups.
  LEVELS = {
    'rw' => %w[full],
    'ro' => %w[read overview],
  }.freeze

  INTERVALS = [5, 10, 15, 30, 60, 240, 1440].freeze

  GUID = %r{\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z}

  class Error < StandardError; end

  def self.table_name_prefix
    'skit_entra_sync_'
  end

  # Short name of a list of Zammad permissions, nil if there is no access.
  def self.access_label(access)
    return if access.empty?
    return 'RW' if access.include?('full')

    LEVELS.each { |level, verbs| return level.upcase if access.sort == verbs.sort }
    "Custom (#{access.sort.join(', ')})"
  end
end
