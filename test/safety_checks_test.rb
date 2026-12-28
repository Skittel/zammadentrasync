# frozen_string_literal: true

require_relative 'test_helper'

class SafetyChecksTest < Minitest::Test
  ADMIN, AGENT, CUSTOMER = 1, 2, 3

  def item(id, before, after, active: true, protected: false)
    SkitEntraSync::RolePlanner::UserPlan.new(user_id: id, active:, protected:, before:, after:, sources: {}, notices: [])
  end

  def emergency_admin = item(1, [ADMIN], [ADMIN], protected: true)
  def revoked(count) = Array.new(count) { |index| item(index + 10, [AGENT], [CUSTOMER]) }

  def codes(plans, managed)
    SkitEntraSync::SafetyChecks.new(admin_role_ids: [ADMIN]).violations(plans, managed_user_count: managed).map(&:code)
  end

  def test_t10_single_revocation_passes_and_mass_revocation_stops
    assert_empty codes([emergency_admin, *revoked(1)], 30)
    assert_equal [:mass_revocation], codes([emergency_admin, *revoked(5)], 100)
  end

  def test_percentage_applies_only_from_ten_managed_accounts
    assert_equal [:mass_revocation], codes([emergency_admin, *revoked(2)], 10)
    assert_empty codes([emergency_admin, *revoked(2)], 9)
  end

  def test_t11_plan_without_admin_is_blocked_and_not_approvable
    result = SkitEntraSync::SafetyChecks.new(admin_role_ids: [ADMIN])
                                        .violations([item(1, [ADMIN], [CUSTOMER])], managed_user_count: 5)

    assert_equal [:no_admin_left], result.map(&:code)
    refute result.first.approvable
  end

  def test_inactive_admin_does_not_count
    assert_equal [:no_admin_left], codes([item(1, [ADMIN], [ADMIN], active: false, protected: true)], 5)
  end

  def test_protected_admin_is_required
    assert_equal [:no_protected_admin], codes([item(1, [ADMIN], [ADMIN])], 5)
  end
end
