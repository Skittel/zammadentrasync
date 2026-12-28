# frozen_string_literal: true

# Assigns an Entra group to one access level of a Zammad ticket group.
class SkitEntraSync::Mapping < ApplicationModel
  belongs_to :group
  belongs_to :role, optional: true

  validates :level, inclusion: { in: SkitEntraSync::LEVELS.keys }, uniqueness: { scope: :group_id }
  validates :entra_group_id, format: { with: SkitEntraSync::GUID }, allow_blank: true

  # Rows of ticket groups that no longer exist are ignored.
  scope :existing, -> { joins(:group) }
  scope :active,   -> { existing.where.not(entra_group_id: [nil, '']) }
end
