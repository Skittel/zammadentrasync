# frozen_string_literal: true

module SkitEntraSync
  # All access to users, roles and permissions of Zammad.
  class ZammadAdapter
    PROVIDER = 'microsoft_office365'

    class Conflict < SkitEntraSync::Error; end

    def agent_role = @agent_role ||= role_by_name('Agent')
    def admin_role = @admin_role ||= role_by_name('Admin')

    # Users with a Microsoft link and everybody who currently has relevant roles.
    def planner_users(user_ids = nil)
      identities = Authorization.where(provider: PROVIDER).pluck(:user_id, :uid).group_by(&:first).transform_values { |rows| rows.map(&:last) }
      user_ids ||= identities.keys | users_with_roles([agent_role.id, admin_role.id, *grants_by_role.keys])

      records = ::User.where(id: user_ids).where.not(id: 1).includes(:roles).to_a
      direct  = UserGroup.where(user_id: records.map(&:id)).pluck(:user_id, :group_id, :access).group_by(&:first)

      records.map { |user| planner_user(user, identities[user.id], direct[user.id].to_a) }
    end

    # Writes the plan of one user. Raises Conflict if the user was changed meanwhile.
    def apply(plan)
      ::User.transaction do
        user    = ::User.lock.find(plan.user_id)
        current = planner_users([user.id]).first
        state   = Planner::State.new(agent: current.agent, admin: current.admin, grants: current.grants.sort, direct: current.direct)
        raise Conflict, 'The user was changed during the synchronization.' if state != plan.before || current.active != plan.active

        apply_direct(user, plan)
        apply_roles(user, plan)
        user.updated_by_id = 1
        user.save!
        user.touch # rubocop:disable Rails/SkipsModelValidations

        verify!(plan)
      end
    end

    # Creates missing roles and restores their permissions if they were edited.
    def ensure_roles!
      Mapping.active.includes(:group).find_each do |mapping|
        role = Role.find_by(id: mapping.role_id) || Role.new(created_by_id: 1)
        role.assign_attributes(
          name:          unique_role_name(mapping, role),
          note:          'Managed by Microsoft Entra ID Sync. Do not edit.',
          active:        true,
          updated_by_id: 1
        )
        role.permission_ids = [ticket_agent_permission.id] if role.permission_ids != [ticket_agent_permission.id]

        access = LEVELS.fetch(mapping.level)
        role.group_ids_access_map = { mapping.group_id => access } if role_access(role) != access.map { |item| [mapping.group_id, item] }.sort
        role.save!
        mapping.update!(role_id: role.id) if mapping.role_id != role.id
      end
      reset
    end

    def reset
      @grants_by_role = nil
    end

    private

    def planner_user(user, identities, direct)
      role_ids = user.roles.map(&:id)
      others   = role_ids - grants_by_role.keys

      Planner::User.new(
        id:              user.id,
        # Several Microsoft accounts on one user are not a unique identity.
        object_id_entra: identities&.one? ? identities.first : nil,
        active:          user.active,
        agent:           role_ids.include?(agent_role.id),
        admin:           role_ids.include?(admin_role.id),
        grants:          role_ids.filter_map { |id| grants_by_role[id] },
        direct:          direct.group_by(&:second).transform_values { |rows| rows.map(&:third).sort },
        other_access:    others.intersect?(roles_with_group_access),
        other_agent:     (others - [agent_role.id]).intersect?(roles_for_agents)
      )
    end

    # { role_id => [group_id, level] } of all roles created by this module
    def grants_by_role
      @grants_by_role ||= Mapping.where.not(role_id: nil).pluck(:role_id, :group_id, :level).to_h { |role_id, group_id, level| [role_id, [group_id, level]] }
    end

    def roles_with_group_access
      @roles_with_group_access ||= RoleGroup.distinct.pluck(:role_id)
    end

    def roles_for_agents
      @roles_for_agents ||= Role.with_permissions('ticket.agent').map(&:id)
    end

    def users_with_roles(role_ids)
      ::User.joins(:roles).where(roles: { id: role_ids }).distinct.pluck(:id)
    end

    def apply_direct(user, plan)
      group_ids = plan.before.direct.keys - plan.after.direct.keys
      UserGroup.where(user_id: user.id, group_id: group_ids).in_batches.each_record(&:destroy!)
    end

    def apply_roles(user, plan)
      role_by_grant = grants_by_role.invert
      managed       = grants_by_role.keys + [agent_role.id, admin_role.id]
      wanted        = plan.after.grants.map { |grant| role_by_grant.fetch(grant) }
      wanted << agent_role.id if plan.after.agent
      wanted << admin_role.id if plan.after.admin

      target = (user.role_ids - managed) | wanted
      target = Role.signup_role_ids if target.empty?
      user.role_ids = target
    end

    def verify!(plan)
      current = planner_users([plan.user_id]).first
      state   = Planner::State.new(agent: current.agent, admin: current.admin, grants: current.grants.sort, direct: current.direct)
      raise SkitEntraSync::Error, 'The change could not be verified.' if state != plan.after
    end

    def role_access(role)
      RoleGroup.where(role_id: role.id).pluck(:group_id, :access).sort
    end

    def unique_role_name(mapping, role)
      name = "EntraSync: #{mapping.group.name} (#{mapping.level.upcase})"
      Role.where.not(id: role.id).exists?(name:) ? "#{name} ##{mapping.id}" : name
    end

    def ticket_agent_permission = @ticket_agent_permission ||= Permission.find_by!(name: 'ticket.agent')

    def role_by_name(name)
      Role.find_by(name:, active: true) || raise(SkitEntraSync::Error, "The Zammad role \"#{name}\" does not exist or is inactive.")
    end
  end
end
