# frozen_string_literal: true

module SkitEntraSync
  # Evaluates a complete plan before anything is written.
  class SafetyChecks
    # approvable: an administrator may release the plan despite this violation.
    Violation = Data.define(:code, :approvable, :message)

    MAX_REVOKED_USERS   = 5
    MAX_REVOKED_PERCENT = 20
    PERCENT_MIN_USERS   = 10

    # admin_managed:     an admin group is configured
    # mapping_approved:  the current mapping was already released in the preview
    def initialize(admin_managed:, mapping_approved:)
      @admin_managed    = admin_managed
      @mapping_approved = mapping_approved
    end

    def violations(plans)
      [mapping_changed(plans), mass_revocation(plans), admin_violation(plans)].compact
    end

    private

    def mapping_changed(plans)
      return if @mapping_approved || plans.none?(&:changed?)

      Violation.new(code: 'approval_required', approvable: true, message: 'The mapping is new or was changed. Please check and apply the changes once on the Synchronize tab.')
    end

    def mass_revocation(plans)
      managed = plans.count { |plan| plan.linked && (plan.before.agent || plan.before.admin || plan.before.grants.any?) }
      revoked = plans.count(&:revoked?)
      return if revoked.zero?
      return if revoked < MAX_REVOKED_USERS && (managed < PERCENT_MIN_USERS || revoked * 100 < managed * MAX_REVOKED_PERCENT)

      Violation.new(code: 'mass_revocation', approvable: true, message: "#{revoked} of #{managed} managed users would lose access.")
    end

    def admin_violation(plans)
      return if !@admin_managed
      return if plans.any? { |plan| plan.active && !plan.linked && plan.after.admin }

      Violation.new(
        code: 'no_emergency_admin', approvable: false,
        message: 'There is no active administrator without a Microsoft link. Create a local emergency account with the Admin role first.'
      )
    end
  end
end
