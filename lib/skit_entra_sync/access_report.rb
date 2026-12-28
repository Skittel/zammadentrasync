# frozen_string_literal: true

require 'csv'

module SkitEntraSync
  # Lists who has access to each ticket group today and compares it with Entra.
  # Helps to fill the Entra groups before the first synchronization.
  class AccessReport
    Row     = Data.define(:user_id, :name, :login, :email, :object_id_entra, :access, :sources, :entra_access, :status)
    Section = Data.define(:id, :name, :mapped, :rows)

    CSV_HEADER = ['Zammad group', 'Name', 'Login', 'Email', 'Entra object ID', 'Current access', 'Assigned by', 'Access by Entra', 'Status'].freeze

    # members: { [group_id, level] => [object id, ...] }, nil if Entra was not queried
    # admin_member_ids: nil if no admin group is configured or Entra was not queried
    def initialize(members: nil, admin_member_ids: nil)
      @members          = members&.transform_values { |ids| ids.to_set(&:downcase) }
      @admin_member_ids = admin_member_ids&.to_set(&:downcase)
    end

    def sections
      @sections ||= [*Group.where(active: true).order(:name).map { |group| group_section(group) }, admin_section]
    end

    def to_csv
      # The byte order mark makes Excel detect UTF-8.
      "\uFEFF#{CSV.generate(col_sep: ';') do |csv|
        csv << CSV_HEADER
        sections.each do |section|
          section.rows.each do |row|
            csv << [section.name, row.name, row.login, row.email, row.object_id_entra, row.access, row.sources.join(', '), row.entra_access, row.status].map { |value| safe_cell(value) }
          end
        end
      end}"
    end

    def self.label(access)
      return if access.empty?

      SkitEntraSync::LEVELS.each { |level, verbs| return level.upcase if access.sort == verbs.sort }
      access.include?('full') ? 'RW' : "Custom (#{access.sort.join(', ')})"
    end

    private

    def group_section(group)
      current = access_by_user(group.id)
      wanted  = wanted_levels(group.id)
      ids     = current.keys | wanted.keys.filter_map { |object_id| user_ids_by_object_id[object_id] }

      rows = User.where(id: ids, active: true).sort_by { |user| user.fullname.downcase }.map do |user|
        entry = current[user.id] || { access: [], sources: [] }
        row(user, access: self.class.label(entry[:access].uniq), sources: entry[:sources].uniq.sort, entra_access: wanted[object_ids[user.id]]&.upcase, mapped: wanted_known?(group.id))
      end

      Section.new(id: group.id, name: group.name, mapped: wanted_known?(group.id), rows:)
    end

    def admin_section
      role    = Role.find_by(name: 'Admin')
      current = role ? role.user_ids - [1] : []
      ids     = current | @admin_member_ids.to_a.filter_map { |object_id| user_ids_by_object_id[object_id] }

      rows = User.where(id: ids, active: true).sort_by { |user| user.fullname.downcase }.map do |user|
        row(user, access: current.include?(user.id) ? 'Admin' : nil, sources: [], mapped: !@admin_member_ids.nil?,
                  entra_access: @admin_member_ids&.include?(object_ids[user.id]) ? 'Admin' : nil)
      end

      Section.new(id: nil, name: 'Administrators', mapped: !@admin_member_ids.nil?, rows:)
    end

    def row(user, access:, sources:, entra_access:, mapped:)
      Row.new(
        user_id: user.id, name: user.fullname, login: user.login, email: user.email, object_id_entra: object_ids[user.id],
        access:, sources:, entra_access:, status: status(object_ids[user.id], access, entra_access, mapped)
      )
    end

    def status(object_id, access, entra_access, mapped)
      return 'no Microsoft link' if object_id.nil?
      return 'not compared' if !mapped
      return 'matches' if access == entra_access
      return 'missing in Entra' if entra_access.nil?
      return 'only in Entra' if access.nil?

      'different access'
    end

    # { user_id => { access:, sources: } }, only for users who can work as agents
    def access_by_user(group_id)
      result = Hash.new { |hash, id| hash[id] = { access: [], sources: [] } }

      UserGroup.where(group_id:, user_id: agent_ids).pluck(:user_id, :access).each do |user_id, access|
        result[user_id][:access] << access
        result[user_id][:sources] << 'direct permission'
      end

      Role.where(active: true).joins(:users).joins("INNER JOIN roles_groups ON roles_groups.role_id = roles.id AND roles_groups.group_id = #{group_id.to_i}")
          .where(users: { id: agent_ids }).pluck('users.id', 'roles.name', 'roles_groups.access').each do |user_id, name, access|
        result[user_id][:access] << access
        result[user_id][:sources] << "role #{name}"
      end

      result.default = nil
      result.each_value { |entry| entry[:access] = ['full'] if entry[:access].include?('full') }
    end

    def agent_ids = @agent_ids ||= User.with_permissions('ticket.agent').map(&:id)

    def wanted_known?(group_id)
      !@members.nil? && @members.keys.any? { |id, _| id == group_id }
    end

    def wanted_levels(group_id)
      return {} if @members.nil?

      %w[ro rw].each_with_object({}) do |level, result|
        @members[[group_id, level]]&.each { |object_id| result[object_id] = level }
      end
    end

    # Only unique links, exactly like the synchronization.
    def object_ids
      @object_ids ||= Authorization.where(provider: ZammadAdapter::PROVIDER).pluck(:user_id, :uid).group_by(&:first)
                                   .select { |_, rows| rows.one? }.transform_values { |rows| rows.first.last.downcase }
    end

    def user_ids_by_object_id = @user_ids_by_object_id ||= object_ids.invert

    # Names are user input. Spreadsheets would execute cells starting with these characters.
    def safe_cell(value)
      value.to_s.match?(%r{\A[=+\-@\t\r]}) ? "'#{value}" : value
    end
  end
end
