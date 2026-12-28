# frozen_string_literal: true

module SkitEntraSync
  # Evaluates a complete plan before anything is written.
  class SafetyChecks
    # approvable: an administrator may release the plan despite this violation.
    Violation = Data.define(:code, :approvable, :details)

    # admin_role_ids: all roles that grant administrator permissions
    def initialize(admin_role_ids:, max_revoked_users: 5, max_revoked_percent: 20, percent_min_users: 10)
      @admin_role_ids      = admin_role_ids
      @max_revoked_users   = max_revoked_users
      @max_revoked_percent = max_revoked_percent
      @percent_min_users   = percent_min_users
    end

    # plans:              result of RolePlanner#plan for ALL users with relevant roles
    # managed_user_count: number of accounts managed before this run
    def violations(plans, managed_user_count:)
      [mass_revocation(plans, managed_user_count), *admin_violations(plans)].compact
    end

    private

    def mass_revocation(plans, managed_user_count)
      revoked = plans.count { |plan| plan.removed.any? }
      return if revoked.zero?

      percent = managed_user_count.positive? ? (revoked * 100.0 / managed_user_count) : 100.0
      by_percent = managed_user_count >= @percent_min_users && percent >= @max_revoked_percent
      return if revoked < @max_revoked_users && !by_percent

      Violation.new(code: :mass_revocation, approvable: true, details: { revoked:, managed_user_count: })
    end

    def admin_violations(plans)
      admins = plans.select { |plan| plan.active && (plan.after & @admin_role_ids).any? }
      return [Violation.new(code: :no_admin_left, approvable: false, details: {})] if admins.empty?
      return [] if admins.any?(&:protected)

      [Violation.new(code: :no_protected_admin, approvable: false, details: {})]
    end
  end
end
