# frozen_string_literal: true

require 'digest'
require 'json'
require 'set'

module SkitEntraSync
  # Calculates the target state of each user. Never writes anything and does not
  # depend on Rails, so the rules can be tested in isolation.
  #
  # Rules:
  # - Members of an RW or RO group get access to the ticket group and become agents.
  # - Direct permissions for mapped ticket groups are replaced by the mapping.
  # - Agent is only revoked together with managed access and only if nothing else needs it.
  # - Admin is only touched if an admin group is configured.
  # - Accounts without a Microsoft link are never changed.
  class Planner
    RANK = { nil => 0, 'ro' => 1, 'rw' => 2 }.freeze

    Mapping = Data.define(:group_id, :level, :member_ids)

    # agent, admin:  has the Agent / Admin role
    # grants:        [[group_id, level], ...] given by this module
    # direct:        { group_id => [access, ...] } assigned directly to the user
    # other_access:  has ticket group access through roles of others
    # other_agent:   may work as agent through roles of others
    User = Data.define(:id, :object_id_entra, :active, :agent, :admin, :grants, :direct, :other_access, :other_agent)

    State = Data.define(:agent, :admin, :grants, :direct)

    UserPlan = Data.define(:user_id, :active, :linked, :other_agent, :before, :after, :notices) do
      def changed? = before != after

      # [{ type:, action:, group_id:, level: / access: }, ...]
      def changes
        [
          *flag_change('admin', before.admin, after.admin),
          *flag_change('agent', before.agent, after.agent),
          *(before.grants - after.grants).sort.map { |id, level| { type: 'group', action: 'remove', group_id: id, level: } },
          *(after.grants - before.grants).sort.map { |id, level| { type: 'group', action: 'add', group_id: id, level: } },
          *(before.direct.keys - after.direct.keys).sort.map { |id| { type: 'direct', action: 'remove', group_id: id, access: before.direct[id].sort } },
        ]
      end

      # What the user can do before and after, one entry for each role or ticket group:
      # [{ type:, group_id:, before:, after:, effect: 'gains' / 'loses' / 'same' }, ...]
      def transitions
        flags  = [['admin', before.admin, after.admin], ['agent', before.agent, after.agent]].reject { |_, was, now| was == now }
        groups = changes.filter_map { |change| change[:group_id] }.uniq.sort

        flags.map { |type, was, now| { type:, before: was ? 'yes' : 'no', after: now ? 'yes' : 'no', effect: now ? 'gains' : 'loses' } } +
          groups.map { |id| { type: 'group', group_id: id, before: label(before, id), after: label(after, id), effect: effect(id) } }
      end

      # True if the user can do less than before, not if a direct permission
      # is merely replaced by an equal one.
      def revoked?
        return true if (before.admin && !after.admin) || (before.agent && !after.agent)

        group_ids.any? { |id| effect(id) == 'loses' }
      end

      # False if permissions are only converted, e.g. from a direct permission
      # to a role of this module with the same access.
      def access_changed?
        return true if before.admin != after.admin || before.agent != after.agent

        group_ids.any? { |id| effect(id) != 'same' }
      end

      private

      def group_ids = [before, after].flat_map { |state| state.grants.map(&:first) | state.direct.keys }.uniq

      # Permissions for ticket groups have no effect for users who are not agents.
      def effective?(state) = state.agent || state.grants.any? || other_agent

      def access(state, group_id)
        return [] if !effective?(state)

        verbs = state.direct[group_id].to_a | state.grants.select { |id, _| id == group_id }.flat_map { |_, level| LEVELS.fetch(level) }
        verbs.include?('full') ? ['full'] : verbs.sort
      end

      def effect(group_id)
        was = access(before, group_id)
        now = access(after, group_id)
        return 'same' if was == now

        now == ['full'] || (was - now).empty? ? 'gains' : 'loses'
      end

      def label(state, group_id) = SkitEntraSync.access_label(access(state, group_id)) || 'none'

      def flag_change(type, was, now)
        was == now ? [] : [{ type:, action: now ? 'add' : 'remove' }]
      end
    end

    # admin_member_ids: nil if no admin group is configured
    def initialize(mappings:, admin_member_ids: nil)
      @mapped_group_ids = mappings.to_set(&:group_id)
      @admin_member_ids = admin_member_ids&.to_set { |id| normalize(id) }
      @grants           = Hash.new { |hash, key| hash[key] = {} }

      mappings.each do |mapping|
        raise Error, "Unknown access level #{mapping.level}" if !LEVELS.key?(mapping.level)

        mapping.member_ids.each do |member_id|
          levels = @grants[normalize(member_id)]
          levels[mapping.group_id] = [levels[mapping.group_id], mapping.level].max_by { |level| RANK.fetch(level) }
        end
      end
      @grants.default = nil
    end

    def plan(users)
      ambiguous = users.filter_map { |user| normalize(user.object_id_entra) }.tally.select { |_, count| count > 1 }

      users.map { |user| plan_user(user, ambiguous) }
    end

    # Members of a configured group who have no Zammad account yet.
    def pending_ids(users)
      ((@grants.keys | @admin_member_ids.to_a) - users.map { |user| normalize(user.object_id_entra) }).compact
    end

    # Identifies a plan, so an approval is only valid for exactly this plan.
    def self.digest(plans)
      content = plans.select(&:changed?).sort_by(&:user_id).map { |plan| [plan.user_id, plan.changes] }
      Digest::SHA256.hexdigest(JSON.generate(content))
    end

    private

    def plan_user(user, ambiguous)
      object_id = normalize(user.object_id_entra)
      before    = State.new(agent: user.agent, admin: user.admin, grants: user.grants.sort, direct: user.direct)

      return build(user, before, before, ['not_linked']) if object_id.nil?
      return build(user, before, before, ['ambiguous_identity']) if ambiguous.key?(object_id)

      wanted  = (@grants[object_id] || {}).to_a.sort
      grants  = user.active ? wanted : wanted & before.grants
      direct  = before.direct.except(*@mapped_group_ids)
      notices = grants == wanted ? [] : ['inactive']

      after = State.new(agent: agent?(before, grants, direct, user), admin: admin?(user, object_id), grants:, direct:)
      notices << 'other_access' if before.agent && after.agent && grants.empty? && before.grants.any?

      build(user, before, after, notices)
    end

    def agent?(before, grants, direct, user)
      return user.active || before.agent if grants.any?
      return before.agent if direct.any? || user.other_access

      had_managed_access = before.grants.any? || before.direct.any?
      before.agent && !had_managed_access
    end

    def admin?(user, object_id)
      return user.admin if @admin_member_ids.nil?

      @admin_member_ids.include?(object_id) && (user.active || user.admin)
    end

    def build(user, before, after, notices)
      UserPlan.new(user_id: user.id, active: user.active, linked: !normalize(user.object_id_entra).nil?, other_agent: user.other_agent, before:, after:, notices:)
    end

    def normalize(object_id)
      value = object_id.to_s.strip.downcase
      value.empty? ? nil : value
    end
  end
end
