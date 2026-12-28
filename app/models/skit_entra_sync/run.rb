# frozen_string_literal: true

# One synchronization, including blocked and failed ones.
class SkitEntraSync::Run < ApplicationModel
  RETENTION = 90.days

  has_many :events, class_name: 'SkitEntraSync::Event', dependent: :delete_all

  def self.cleanup
    where(created_at: ...RETENTION.ago).find_each(&:destroy!)
  end
end
