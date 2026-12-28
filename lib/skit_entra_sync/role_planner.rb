# frozen_string_literal: true

module SkitEntraSync
  # Calculates which roles each user should have. Never writes anything and has
  # no dependency on Rails, so the rules can be tested in isolation.
  #
  #   result = (current - managed) | desired
  class RolePlanner
    KINDS = %i[agent admin functional].freeze

    class ConfigurationError < StandardError; end

    # member_ids: Entra object IDs that belong to the group of this rule.
    Rule = Data.define(:id, :kind, :role_id, :member_ids)

    # object_id_entra: verified Entra object ID, or nil if the account is not linked.
    User = Data.define(:id, :object_id_entra, :active, :role_ids)

    # sources: { role_id => [rule_id, ...] }, the reasons for each desired role.
    UserPlan = Data.define(:user_id, :active, :protected, :before, :after, :sources, :notices) do
      def added = after - before
      def removed = before - after
      def changed? = before.sort != after.sort
    end

    # managed_role_ids:   roles this module may assign and revoke
    # protected_user_ids: accounts that are never changed (e.g. emergency admin)
    # fallback_role_ids:  roles for active users who would otherwise have none left
    def initialize(rules:, managed_role_ids:, protected_user_ids: [], fallback_role_ids: [])
      @rules              = rules
      @managed_role_ids   = managed_role_ids.uniq
      @protected_user_ids = protected_user_ids
      @fallback_role_ids  = fallback_role_ids.uniq
      validate!
    end

    def plan(users)
      ambiguous = users.filter_map { |user| normalize(user.object_id_entra) }.tally.select { |_, count| count > 1 }

      users.map { |user| plan_user(user, ambiguous) }
    end

    private

    def plan_user(user, ambiguous)
      object_id = normalize(user.object_id_entra)

      return unchanged(user, :protected) if @protected_user_ids.include?(user.id)
      return unchanged(user, :not_linked) if object_id.nil?
      return unchanged(user, :ambiguous_identity) if ambiguous.key?(object_id)

      sources, notices = desired_roles(object_id)
      before = user.role_ids.uniq
      after  = (before - @managed_role_ids) | sources.keys

      if !user.active
        # Inactive accounts may lose roles but never gain any.
        notices << :inactive if (after - before).any?
        after &= before
      elsif after.empty? && before.any?
        after = @fallback_role_ids
        notices << :fallback_role
      end

      build(user, after:, sources: sources.slice(*after), notices:)
    end

    # Functional roles carry ticket.agent themselves, so they are only granted
    # together with a valid agent membership.
    def desired_roles(object_id)
      matching = @rules.select { |rule| members_of(rule).include?(object_id) }
      agent    = matching.any? { |rule| rule.kind == :agent }
      notices  = []

      if !agent && matching.any? { |rule| rule.kind == :functional }
        matching = matching.reject { |rule| rule.kind == :functional }
        notices << :agent_membership_missing
      end

      [matching.group_by(&:role_id).transform_values { |rules| rules.map(&:id) }, notices]
    end

    def members_of(rule)
      @members ||= @rules.to_h { |item| [item.id, item.member_ids.to_set { |id| normalize(id) }] }
      @members.fetch(rule.id)
    end

    def unchanged(user, notice)
      build(user, after: user.role_ids.uniq, sources: {}, notices: [notice])
    end

    def build(user, after:, sources:, notices:)
      UserPlan.new(
        user_id:   user.id,
        active:    user.active,
        protected: @protected_user_ids.include?(user.id),
        before:    user.role_ids.uniq,
        after:, sources:, notices:
      )
    end

    def normalize(object_id)
      value = object_id.to_s.strip.downcase
      value.empty? ? nil : value
    end

    def validate!
      raise ConfigurationError, 'Rule IDs must be unique' if @rules.map(&:id).uniq.size != @rules.size

      @rules.each do |rule|
        raise ConfigurationError, "Rule #{rule.id}: unknown kind #{rule.kind.inspect}" if !KINDS.include?(rule.kind)
        raise ConfigurationError, "Rule #{rule.id}: role #{rule.role_id} is not managed" if !@managed_role_ids.include?(rule.role_id)
      end

      @rules.group_by(&:role_id).each do |role_id, rules|
        raise ConfigurationError, "Role #{role_id} is used by rules of different kinds" if rules.map(&:kind).uniq.size > 1
      end

      overlap = @fallback_role_ids & @managed_role_ids
      raise ConfigurationError, "Fallback roles must not be managed: #{overlap.join(', ')}" if overlap.any?
    end
  end
end
