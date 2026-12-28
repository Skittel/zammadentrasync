# frozen_string_literal: true

require_relative 'test_helper'

# T-numbers refer to the acceptance tests of the concept.
class RolePlannerTest < Minitest::Test
  Planner = SkitEntraSync::RolePlanner
  ADMIN, AGENT, CUSTOMER, SALES, ACCOUNTING, FOREIGN = 1, 2, 3, 10, 11, 99

  def rule(id, kind, role_id, *members) = Planner::Rule.new(id:, kind:, role_id:, member_ids: members)

  def user(id: 5, oid: 'u1', active: true, roles: [CUSTOMER])
    Planner::User.new(id:, object_id_entra: oid, active:, role_ids: roles)
  end

  def planner(*rules, **options)
    Planner.new(rules:, managed_role_ids: [ADMIN, AGENT, SALES, ACCOUNTING], fallback_role_ids: [CUSTOMER], **options)
  end

  def plan(rules, user, **options) = planner(*rules, **options).plan([user]).first

  def test_t01_no_membership_changes_nothing
    refute_predicate plan([rule(1, :agent, AGENT)], user), :changed?
  end

  def test_t02_agent_and_functional_role
    result = plan([rule(1, :agent, AGENT, 'u1'), rule(2, :functional, SALES, 'u1'), rule(3, :functional, ACCOUNTING)], user)

    assert_equal [CUSTOMER, AGENT, SALES], result.after
    assert_equal({ AGENT => [1], SALES => [2] }, result.sources)
  end

  def test_t03_functional_without_agent_is_reported
    result = plan([rule(1, :agent, AGENT), rule(2, :functional, SALES, 'u1')], user)

    refute_predicate result, :changed?
    assert_includes result.notices, :agent_membership_missing
  end

  def test_admin_is_independent_and_does_not_unlock_functional_roles
    result = plan([rule(1, :admin, ADMIN, 'u1'), rule(2, :functional, SALES, 'u1')], user)

    assert_equal [ADMIN], result.added
  end

  def test_t05_losing_agent_removes_functional_roles_but_keeps_foreign_roles
    result = plan([rule(1, :agent, AGENT), rule(2, :functional, SALES, 'u1')], user(roles: [AGENT, SALES, FOREIGN]))

    assert_equal [FOREIGN], result.after
    assert_equal [AGENT, SALES], result.removed
  end

  def test_t06_role_from_two_groups_survives_until_the_last_one
    agent = rule(1, :agent, AGENT, 'u1')
    both  = user(roles: [AGENT, SALES])
    one_left = plan([agent, rule(2, :functional, SALES), rule(3, :functional, SALES, 'u1')], both)
    none_left = plan([agent, rule(2, :functional, SALES), rule(3, :functional, SALES)], both)

    refute_predicate one_left, :changed?
    assert_equal [3], one_left.sources[SALES]
    assert_equal [SALES], none_left.removed
  end

  def test_t07_user_without_any_group_gets_fallback_role
    result = plan([rule(1, :agent, AGENT)], user(roles: [AGENT]))

    assert_equal [CUSTOMER], result.after
    assert_includes result.notices, :fallback_role
  end

  def test_t11_protected_account_is_untouched
    refute_predicate plan([rule(1, :admin, ADMIN)], user(roles: [ADMIN]), protected_user_ids: [5]), :changed?
  end

  def test_t12_second_run_is_idempotent
    rules = [rule(1, :agent, AGENT, 'u1'), rule(2, :functional, SALES, 'u1')]
    first = plan(rules, user)

    refute_predicate plan(rules, user(roles: first.after)), :changed?
  end

  def test_t18_inactive_account_gains_nothing_but_can_lose_roles
    result = plan([rule(1, :agent, AGENT, 'u1'), rule(2, :functional, SALES, 'u1')], user(active: false, roles: [AGENT, ACCOUNTING]))

    assert_equal [AGENT], result.after
    assert_equal({ AGENT => [1] }, result.sources)
  end

  def test_t18_ambiguous_or_missing_identity_changes_nothing
    rules = [rule(1, :agent, AGENT, 'u1')]
    twins = planner(*rules).plan([user(id: 5), user(id: 6, oid: 'U1')])

    assert(twins.none?(&:changed?))
    assert(twins.all? { |item| item.notices == [:ambiguous_identity] })
    assert_equal [:not_linked], plan(rules, user(oid: nil, roles: [AGENT])).notices
  end

  def test_object_ids_are_compared_case_insensitively
    assert_equal [AGENT], plan([rule(1, :agent, AGENT, 'ABC')], user(oid: 'abc')).added
  end

  def test_invalid_configuration_is_rejected
    assert_raises(Planner::ConfigurationError) { planner(rule(1, :functional, FOREIGN)) }
    assert_raises(Planner::ConfigurationError) { planner(rule(1, :other, AGENT)) }
    assert_raises(Planner::ConfigurationError) { planner(rule(1, :agent, AGENT), rule(2, :functional, AGENT)) }
    assert_raises(Planner::ConfigurationError) { planner(rule(1, :agent, AGENT), rule(1, :admin, ADMIN)) }
    assert_raises(Planner::ConfigurationError) { planner(fallback_role_ids: [AGENT]) }
  end
end
