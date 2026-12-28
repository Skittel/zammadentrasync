# frozen_string_literal: true

require_relative 'test_helper'

class SafetyChecksTest < Minitest::Test
  P = SkitEntraSync::Planner

  def state(agent: false, admin: false) = P::State.new(agent:, admin:, grants: [], direct: {})

  def item(before, after, linked: true, active: true)
    P::UserPlan.new(user_id: 1, active:, linked:, other_agent: false, before:, after:, notices: [])
  end

  def staying(count) = Array.new(count) { item(state(agent: true), state(agent: true)) }
  def revoked(count) = Array.new(count) { item(state(agent: true), state) }

  def codes(plans, admin_managed: false, mapping_approved: true)
    SkitEntraSync::SafetyChecks.new(admin_managed:, mapping_approved:).violations(plans).map(&:code)
  end

  def test_t10_single_revocation_passes_and_mass_revocation_stops
    assert_empty codes(staying(29) + revoked(1))
    assert_equal ['mass_revocation'], codes(staying(95) + revoked(5))
  end

  def test_percentage_applies_from_ten_managed_accounts
    assert_equal ['mass_revocation'], codes(staying(8) + revoked(2))
    assert_empty codes(staying(7) + revoked(2))
  end

  def test_changed_mapping_requires_approval_only_if_something_changes
    assert_equal ['approval_required'], codes(revoked(1), mapping_approved: false)
    assert_empty codes(staying(1), mapping_approved: false)
  end

  def test_t11_emergency_admin_is_required_when_admins_are_managed
    linked    = item(state(admin: true), state(admin: true))
    emergency = item(state(admin: true), state(admin: true), linked: false)
    inactive  = item(state(admin: true), state(admin: true), linked: false, active: false)

    assert_equal ['no_emergency_admin'], codes([linked, inactive], admin_managed: true)
    assert_empty codes([linked, emergency], admin_managed: true)
    assert_empty codes([linked])
  end
end
