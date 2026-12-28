# frozen_string_literal: true

require_relative 'test_helper'

# T-numbers refer to the acceptance tests of the concept.
class PlannerTest < Minitest::Test
  P = SkitEntraSync::Planner
  SALES, ACCOUNTING, UNMAPPED = 1, 2, 3

  def map(group_id, level, *members) = P::Mapping.new(group_id:, level:, member_ids: members)

  def user(id: 5, oid: 'u1', active: true, agent: false, admin: false, grants: [], direct: {}, other: false, other_agent: false)
    P::User.new(id:, object_id_entra: oid, active:, agent:, admin:, grants:, direct:, other_access: other, other_agent:)
  end

  def plan(mappings, user, admins: nil) = P.new(mappings:, admin_member_ids: admins).plan([user]).first

  def test_t01_no_membership_changes_nothing
    refute_predicate plan([map(SALES, 'rw')], user), :changed?
  end

  def test_t02_membership_makes_agent_with_access_to_this_group_only
    result = plan([map(SALES, 'rw', 'u1'), map(ACCOUNTING, 'rw')], user)

    assert result.after.agent
    assert_equal [[SALES, 'rw']], result.after.grants
  end

  def test_rw_wins_over_ro
    assert_equal [[SALES, 'rw']], plan([map(SALES, 'rw', 'u1'), map(SALES, 'ro', 'u1')], user).after.grants
    assert_equal [[SALES, 'rw']], plan([map(SALES, 'ro', 'u1'), map(SALES, 'rw', 'u1')], user).after.grants
  end

  def test_t05_losing_the_last_group_revokes_agent
    result = plan([map(SALES, 'rw')], user(agent: true, grants: [[SALES, 'rw']]))

    refute result.after.agent
    assert_empty result.after.grants
    assert_predicate result, :revoked?
  end

  def test_agent_with_direct_access_to_unmapped_group_stays_agent
    result = plan([map(SALES, 'rw')], user(agent: true, direct: { SALES => ['full'], UNMAPPED => ['full'] }))

    assert result.after.agent
    assert_equal({ UNMAPPED => ['full'] }, result.after.direct)
    assert_predicate result, :revoked?
  end

  def test_agent_without_any_mapped_access_is_untouched
    refute_predicate plan([map(SALES, 'rw')], user(agent: true)), :changed?
    refute_predicate plan([map(SALES, 'rw')], user(agent: true, direct: { UNMAPPED => ['read'] })), :changed?
  end

  def test_transitions_compare_access_per_group
    result = plan([map(SALES, 'rw', 'u1'), map(ACCOUNTING, 'ro', 'u1')], user(agent: true, direct: { SALES => ['full'] }))

    assert_equal [[SALES, 'RW', 'RW', 'same'], [ACCOUNTING, 'none', 'RO', 'gains']],
                 result.transitions.map { |item| item.values_at(:group_id, :before, :after, :effect) }
    assert_equal [%w[RW RO loses]], transitions([map(SALES, 'ro', 'u1')], ['full'])
    assert_equal [%w[RO RW gains]], transitions([map(SALES, 'rw', 'u1')], %w[read overview])
    assert_equal [['Custom (change, read)', 'RO', 'loses']], transitions([map(SALES, 'ro', 'u1')], %w[read change])
  end

  def transitions(mappings, direct)
    result = plan(mappings, user(agent: true, direct: { SALES => direct }))

    assert_equal result.transitions.any? { |item| item[:effect] == 'loses' }, result.revoked?
    result.transitions.map { |item| item.values_at(:before, :after, :effect) }
  end

  def test_transitions_show_lost_roles
    result = plan([map(SALES, 'rw')], user(agent: true, admin: true, direct: { SALES => ['full'] }), admins: [])

    assert_equal [%w[admin yes no loses], %w[agent yes no loses], %w[group RW none loses]],
                 result.transitions.map { |item| item.values_at(:type, :before, :after, :effect) }
  end

  def test_t15_access_through_other_roles_keeps_agent_and_is_reported
    result = plan([map(SALES, 'rw')], user(agent: true, grants: [[SALES, 'rw']], other: true))

    assert result.after.agent
    assert_includes result.notices, 'other_access'
  end

  def test_takeover_replaces_direct_access_without_counting_as_revocation
    result = plan([map(SALES, 'rw', 'u1')], user(agent: true, direct: { SALES => ['full'] }))

    assert_equal %w[group direct], result.changes.map { |change| change[:type] }
    refute_predicate result, :revoked?
  end

  def test_conversion_with_same_access_is_not_an_access_change
    same = plan([map(SALES, 'rw', 'u1')], user(agent: true, direct: { SALES => ['full'] }))
    ro   = plan([map(SALES, 'ro', 'u1')], user(agent: true, direct: { SALES => %w[overview read] }))
    more = plan([map(SALES, 'ro', 'u1')], user(agent: true, direct: { SALES => ['read'] }))

    assert_equal [true, false], [same.changed?, same.access_changed?]
    refute_predicate ro, :access_changed?
    assert_predicate more, :access_changed?
  end

  def test_direct_permission_without_agent_role_has_no_effect
    dormant = plan([map(SALES, 'rw')], user(direct: { SALES => ['full'] }))
    custom  = plan([map(SALES, 'rw')], user(direct: { SALES => ['full'] }, other_agent: true))

    assert_equal [true, false, false], [dormant.changed?, dormant.access_changed?, dormant.revoked?]
    assert_equal [true, true], [custom.access_changed?, custom.revoked?]
  end

  def test_takeover_to_read_only_counts_as_revocation
    assert_predicate plan([map(SALES, 'ro', 'u1')], user(agent: true, direct: { SALES => ['full'] })), :revoked?
  end

  def test_admin_is_only_managed_with_admin_group
    assert plan([], user(admin: true)).after.admin
    refute plan([], user(admin: true), admins: []).after.admin
    assert plan([], user, admins: ['U1']).after.admin
  end

  def test_admin_membership_does_not_make_agent
    refute plan([map(SALES, 'rw')], user, admins: ['u1']).after.agent
  end

  def test_t11_account_without_microsoft_link_is_untouched
    result = plan([map(SALES, 'rw')], user(oid: nil, admin: true, agent: true, direct: { SALES => ['full'] }), admins: [])

    refute_predicate result, :changed?
    refute result.linked
  end

  def test_t12_second_run_is_idempotent
    mappings = [map(SALES, 'rw', 'u1')]
    first = plan(mappings, user(direct: { SALES => ['full'] })).after

    refute_predicate plan(mappings, user(agent: first.agent, grants: first.grants, direct: first.direct)), :changed?
  end

  def test_t18_inactive_account_gains_nothing_but_can_lose
    result = plan([map(SALES, 'rw', 'u1')], user(active: false, agent: true, grants: [[ACCOUNTING, 'rw']]), admins: ['u1'])

    assert_empty result.after.grants
    refute result.after.agent
    refute result.after.admin
    assert_includes result.notices, 'inactive'
  end

  def test_t18_ambiguous_identity_changes_nothing
    plans = P.new(mappings: [map(SALES, 'rw', 'u1')]).plan([user(id: 5), user(id: 6, oid: 'U1')])

    assert(plans.none?(&:changed?))
    assert(plans.all? { |item| item.notices == ['ambiguous_identity'] })
  end

  def test_pending_members_without_account
    planner = P.new(mappings: [map(SALES, 'rw', 'u1', 'u2')], admin_member_ids: ['u3'])

    assert_equal %w[u2 u3], planner.pending_ids([user]).sort
  end

  def test_digest_depends_on_changes_only
    a = plan([map(SALES, 'rw', 'u1')], user)
    b = plan([map(SALES, 'ro', 'u1')], user)

    assert_equal P.digest([a]), P.digest([a, plan([], user(id: 9))])
    refute_equal P.digest([a]), P.digest([b])
  end
end
