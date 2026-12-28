# frozen_string_literal: true

# Runs inside a DISPOSABLE Zammad with this package installed:
#   rails runner test/integration/sync_test.rb
raise 'Refusing to run: the database name must end with _dev or _test.' if !ActiveRecord::Base.connection.current_database.match?(%r{_(dev|test)\z})

require 'minitest'

class SyncIntegrationTest < Minitest::Test
  TENANT = '11111111-0000-0000-0000-000000000000'
  APP    = '22222222-0000-0000-0000-000000000000'
  E      = %w[a b c d].to_h { |letter| [letter.to_sym, "#{letter * 8}-0000-0000-0000-000000000000"] }

  class FakeClient
    attr_accessor :members, :error

    def initialize = @members = {}

    def member_ids(id, nested: true)
      raise SkitEntraSync::GraphClient::RequestError, error if error

      nested ? members.fetch(id, []) : members.fetch("direct:#{id}", [])
    end
  end

  def setup
    SkitEntraSync::Event.delete_all
    SkitEntraSync::Run.delete_all
    SkitEntraSync::Mapping.delete_all
    @connection = SkitEntraSync::Connection.current
    @connection.update!(tenant_id: TENANT, client_id: APP, admin_group_id: nil, admin_group_name: nil, approved_signature: nil)
    Setting.set('skit_entra_sync_integration', true)
    @tag    = SecureRandom.hex(4)
    @sales  = group('Sales')
    @other  = group('Accounting')
    @legacy = group('Legacy')
    @client = FakeClient.new
    # Local emergency account without a Microsoft link.
    @emergency = user('emergency', roles: %w[Admin], linked: false)
  end

  def teardown
    Authorization.delete_all
    @emergency.reload.update!(active: true)
    User.where('login LIKE ?', "%-#{@tag}").find_each { |item| item.update!(active: false) if item != @emergency }
  end

  def group(name) = Group.create!(name: "#{name} #{@tag}", created_by_id: 1, updated_by_id: 1)

  def user(name, roles: %w[Customer], linked: true, access: {})
    login  = "#{name}-#{@tag}"
    record = User.create!(login:, firstname: name, lastname: 'Test', email: "#{login}@example.com", roles: Role.where(name: roles), created_by_id: 1, updated_by_id: 1)
    record.group_ids_access_map = access if access.any?
    Authorization.create!(provider: 'microsoft_office365', uid: oid(name), user: record) if linked
    record
  end

  def oid(name) = "#{Digest::MD5.hexdigest("#{name}#{@tag}")[0, 8]}-0000-0000-0000-000000000000"

  def map(group, level, entra_id, *names)
    SkitEntraSync::Mapping.find_or_initialize_by(group_id: group.id, level:).update!(entra_group_id: entra_id, entra_group_name: "SG #{level}")
    @client.members[entra_id] = names.map { |name| oid(name) }
  end

  def synchronizer = SkitEntraSync::Synchronizer.new(connection: SkitEntraSync::Connection.current, client: @client)
  def sync(digest: nil) = synchronizer.run(trigger: 'manual', approved_digest: digest)
  def approve = sync(digest: synchronizer.preview.digest)

  def access?(user, group, level) = User.find(user.id).group_access?(group, level)
  def role_names(user) = User.find(user.id).roles.map(&:name)

  def test_first_run_needs_approval_and_writes_nothing
    anna = user('anna')
    map(@sales, 'rw', E[:a], 'anna')
    roles = Role.count
    run   = sync

    assert_equal 'blocked', run.status
    assert_equal ['Customer'], role_names(anna)
    assert_equal roles, Role.count
  end

  def test_grant_read_only_and_read_write
    anna = user('anna')
    ben  = user('ben')
    map(@sales, 'rw', E[:a], 'anna')
    map(@sales, 'ro', E[:b], 'ben')

    assert_equal 'ok', approve.status
    assert access?(anna, @sales, 'full')
    refute access?(anna, @other, 'read')
    assert access?(ben, @sales, 'read')
    assert access?(ben, @sales, 'overview')
    refute access?(ben, @sales, 'change')
    refute access?(ben, @sales, 'create')
    assert_includes role_names(ben), 'Agent'
    assert_includes role_names(ben), 'Customer'
  end

  def test_leaving_the_group_revokes_access_in_the_next_automatic_run
    anna = user('anna', roles: %w[Agent])
    map(@sales, 'rw', E[:a], 'anna')
    approve
    @client.members[E[:a]] = []
    run = sync

    assert_equal ['ok', 1], [run.status, run.changed_users]
    refute access?(anna, @sales, 'read')
    assert_equal ['Customer'], role_names(anna)
  end

  def test_takeover_replaces_direct_access_and_keeps_unmapped_groups
    anna = user('anna', roles: %w[Agent], access: { @sales.id => 'full', @legacy.id => 'full' })
    ben  = user('ben', roles: %w[Agent], access: { @sales.id => 'full', @legacy.id => 'full' })
    carl = user('carl', roles: %w[Agent], access: { @sales.id => 'full' }, linked: false)
    map(@sales, 'rw', E[:a], 'anna')

    assert_equal 'ok', approve.status
    assert_equal [@legacy.id], UserGroup.where(user_id: anna.id).pluck(:group_id)
    assert access?(anna, @sales, 'full')
    refute access?(ben, @sales, 'read')
    assert access?(ben, @legacy, 'full')
    assert_includes role_names(ben), 'Agent'
    assert access?(carl, @sales, 'full')
  end

  def test_second_run_changes_nothing
    user('anna')
    map(@sales, 'rw', E[:a], 'anna')
    approve
    run = sync

    assert_equal ['ok', 0], [run.status, run.changed_users]
  end

  def test_changed_mapping_needs_a_new_approval
    user('anna')
    map(@sales, 'rw', E[:a], 'anna')
    approve
    map(@other, 'rw', E[:b], 'anna')

    assert_equal 'blocked', sync.status
    assert_equal 'ok', approve.status
  end

  def test_outdated_approval_is_rejected
    user('anna')
    ben = user('ben')
    map(@sales, 'rw', E[:a], 'anna')
    digest = synchronizer.preview.digest
    @client.members[E[:a]] << oid('ben')

    assert_equal 'blocked', sync(digest:).status
    assert_equal ['Customer'], role_names(ben)
  end

  def test_log_shows_real_changes_first
    user('anna', roles: %w[Agent], access: { @other.id => 'full' })
    map(@sales, 'rw', E[:a], 'anna')
    map(@other, 'rw', E[:b], 'anna')
    run  = approve
    rows = run.events.first.data.deep_symbolize_keys[:transitions]

    assert_equal [[@sales.name, 'none', 'RW', 'gains', 'SG rw'], [@other.name, 'RW', 'RW', 'same', 'SG rw']],
                 rows.map { |item| item.values_at(:name, :before, :after, :effect, :entra_group) }
  end

  def test_outdated_check_is_rejected_even_if_the_mapping_is_approved
    user('anna')
    ben = user('ben')
    map(@sales, 'rw', E[:a], 'anna')
    approve
    digest = synchronizer.preview.digest
    @client.members[E[:a]] << oid('ben')

    assert_equal 'blocked', sync(digest:).status
    assert_equal ['Customer'], role_names(ben)
    assert_equal 'ok', approve.status
    assert access?(ben, @sales, 'full')
  end

  def test_applied_once_the_automatic_synchronization_can_continue
    Setting.set('skit_entra_sync_integration', false)
    anna = user('anna')
    map(@sales, 'rw', E[:a], 'anna')

    assert_equal 'ok', approve.status
    assert access?(anna, @sales, 'full')
    @client.members[E[:a]] = []
    SkitEntraSync::Synchronizer.scheduled_run

    assert access?(anna, @sales, 'full')
    assert_equal 'ok', sync.status
    refute access?(anna, @sales, 'read')
  end

  def test_mass_revocation_stops_until_approved
    names = Array.new(6) { |index| "user#{index}" }
    users = names.map { |name| user(name) }
    map(@sales, 'rw', E[:a], *names)
    approve
    @client.members[E[:a]] = []

    assert_equal 'blocked', sync.status
    assert(users.all? { |item| access?(item, @sales, 'full') })
    assert_equal 'ok', approve.status
    assert(users.none? { |item| access?(item, @sales, 'read') })
  end

  def test_graph_error_changes_nothing
    anna = user('anna')
    map(@sales, 'rw', E[:a], 'anna')
    approve
    @client.error = 'Microsoft Graph answered with HTTP 503.'
    run = sync

    assert_equal 'failed', run.status
    assert_match %r{503}, run.message
    assert access?(anna, @sales, 'full')
  end

  def test_admin_group
    anna = user('anna')
    ben  = user('ben', roles: %w[Admin])
    @connection.update!(admin_group_id: E[:d], admin_group_name: 'SG Admin')
    @client.members["direct:#{E[:d]}"] = [oid('anna')]

    assert_equal 'ok', approve.status
    assert_includes role_names(anna), 'Admin'
    refute_includes role_names(anna), 'Agent'
    refute_includes role_names(ben), 'Admin'
    assert_includes role_names(@emergency), 'Admin'
  end

  def test_admin_group_without_emergency_account_is_blocked_even_with_approval
    ben = user('ben', roles: %w[Admin])
    User.joins(:roles).where(roles: { name: 'Admin' }).where.not(id: ben.id).find_each { |item| item.update!(active: false) }
    @connection.update!(admin_group_id: E[:d], admin_group_name: 'SG Admin')
    @client.members["direct:#{E[:d]}"] = [oid('ben')]

    assert_equal 'blocked', approve.status
    assert_includes role_names(ben), 'Admin'
  end

  def test_t13_concurrent_change_is_a_conflict
    anna = user('anna')
    map(@sales, 'rw', E[:a], 'anna')
    adapter = SkitEntraSync::ZammadAdapter.new
    plan    = SkitEntraSync::Synchronizer.new(client: @client, adapter:).preview.plans.find { |item| item.user_id == anna.id }
    adapter.ensure_roles!
    anna.update!(roles: Role.where(name: 'Agent'))

    assert_raises(SkitEntraSync::ZammadAdapter::Conflict) { adapter.apply(plan) }
    assert_equal ['Agent'], role_names(anna)
  end

  def test_edited_role_is_restored
    ben = user('ben')
    map(@sales, 'ro', E[:b], 'ben')
    approve
    SkitEntraSync::Mapping.find_by(group_id: @sales.id).role.update!(group_ids_access_map: { @sales.id => 'full', @other.id => 'full' })

    assert_equal 'ok', sync.status
    refute access?(ben, @sales, 'change')
    refute access?(ben, @other, 'read')
  end

  def test_deleted_zammad_group_does_not_break_the_run
    user('anna')
    map(@sales, 'rw', E[:a], 'anna')
    map(@other, 'rw', E[:b], 'anna')
    approve
    SkitEntraSync::Mapping.find_by(group_id: @other.id).update_columns(group_id: 999_999)

    refute_equal 'failed', approve.status
  end

  def section(report, group) = report.sections.find { |item| item.id == group.id }.rows.to_h { |row| [row.name.split.first, [row.access, row.entra_access, row.status]] }

  def test_access_report_without_entra
    user('anna', roles: %w[Agent], access: { @sales.id => 'full' })

    assert_equal({ 'anna' => ['RW', nil, 'not compared'] }, section(synchronizer.access_report, @sales))
  end

  def test_access_report_compares_with_entra_until_nothing_is_left
    user('anna', roles: %w[Agent], access: { @sales.id => 'full' })
    user('ben', roles: %w[Agent], access: { @sales.id => 'full' })
    user('carl', roles: %w[Agent], access: { @sales.id => 'full' }, linked: false)
    user('dora')
    user('emil', roles: %w[Agent], access: { @sales.id => %w[read change] })
    user('customer', access: { @sales.id => 'full' })
    map(@sales, 'rw', E[:a], 'anna', 'dora')
    map(@sales, 'ro', E[:b], 'emil')

    assert_equal(
      {
        'anna' => %w[RW RW matches], 'ben' => ['RW', nil, 'missing in Entra'], 'carl' => ['RW', nil, 'no Microsoft link'],
        'dora' => [nil, 'RW', 'only in Entra'], 'emil' => ['Custom (change, read)', 'RO', 'different access'],
      }, section(synchronizer.access_report, @sales)
    )

    map(@sales, 'rw', E[:a], 'anna', 'ben')
    SkitEntraSync::Mapping.find_by(group_id: @sales.id, level: 'ro').destroy!
    User.find_by(login: "emil-#{@tag}").update!(group_ids_access_map: {})
    plans = synchronizer.preview.plans

    assert(plans.none?(&:access_changed?))
    assert_equal 3, plans.count(&:changed?)
  end

  def test_csv_export_neutralizes_formulas
    user('=cmd()', roles: %w[Agent], access: { @sales.id => 'full' })
    csv = synchronizer.access_report.to_csv

    assert_includes csv, "'=cmd()"
    assert_equal SkitEntraSync::AccessReport::CSV_HEADER, CSV.parse(csv.delete_prefix("\uFEFF"), col_sep: ';').first
  end

  def test_other_tenant_is_rejected
    credentials = Setting.get('auth_microsoft_office365_credentials')
    Setting.set('auth_microsoft_office365_credentials', { app_tenant: APP })

    assert_raises(SkitEntraSync::Error) { synchronizer.preview }
  ensure
    Setting.set('auth_microsoft_office365_credentials', credentials)
  end

  def test_scheduled_run_does_nothing_when_disabled_and_never_raises
    Setting.set('skit_entra_sync_integration', false)
    SkitEntraSync::Synchronizer.scheduled_run

    assert_equal 0, SkitEntraSync::Run.count
    Setting.set('skit_entra_sync_integration', true)
    @connection.update!(certificate: nil, private_key: nil)
    map(@sales, 'rw', E[:a])
    SkitEntraSync::Synchronizer.scheduled_run

    assert_equal 'failed', SkitEntraSync::Run.last.status
  end

  def test_parallel_run_is_rejected
    blocker = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do |db|
        db.select_value("SELECT pg_advisory_lock(#{SkitEntraSync::Synchronizer::LOCK_KEY})")
        Thread.current[:locked] = true
        sleep 0.05 until Thread.current[:release]
        db.select_value("SELECT pg_advisory_unlock(#{SkitEntraSync::Synchronizer::LOCK_KEY})")
      end
    end
    sleep 0.05 until blocker[:locked]

    assert_raises(SkitEntraSync::Error) { sync }
  ensure
    blocker[:release] = true
    blocker.join
  end
end

# HTTP interface: permissions, secrets and the complete configuration round trip.
class ApiIntegrationTest < Minitest::Test
  PATH = '/api/v1/integration/skit_entra_sync'

  def setup
    @http = ActionDispatch::Integration::Session.new(Rails.application)
    @http.host! Setting.get('fqdn')
    @http.https! if Setting.get('http_type') == 'https'
    tag    = SecureRandom.hex(4)
    @admin = account("admin-#{tag}", 'Admin')
    @agent = account("agent-#{tag}", 'Agent')
    @group = Group.create!(name: "API #{tag}", created_by_id: 1, updated_by_id: 1)
  end

  def account(login, role)
    User.create!(login:, firstname: login, lastname: 'Test', email: "#{login}@example.com", password: 'Secret-1234567', roles: Role.where(name: role), created_by_id: 1, updated_by_id: 1)
  end

  def call(user, method, path, params = nil)
    auth = user && ActionController::HttpAuthentication::Basic.encode_credentials(user.login, 'Secret-1234567')
    # A separate thread keeps the execution context of the runner intact.
    Thread.new { @http.process(method, "#{PATH}#{path}", params:, as: :json, headers: { 'Authorization' => auth }.compact) }.join
    @http.response
  end

  def test_t17_only_permitted_administrators
    [[:get, ''], [:put, '/state'], [:put, '/connection'], [:get, '/certificate'], [:post, '/certificate'], [:get, '/entra_groups'],
     [:put, '/mappings'], [:get, '/access'], [:get, '/access?csv=true'], [:post, '/preview'], [:post, '/sync'], [:get, '/runs']].each do |method, path|
      assert_equal 403, call(@agent, method, path).status, "agent #{method} #{path}"
      assert_includes [401, 403], call(nil, method, path).status, "anonymous #{method} #{path}"
    end
  end

  def test_configuration_round_trip_without_leaking_the_private_key
    entra = { id: SyncIntegrationTest::E[:a], name: 'SG Test' }

    assert_equal 200, call(@admin, :put, '/connection', { tenant_id: SyncIntegrationTest::TENANT, client_id: SyncIntegrationTest::APP }).status
    assert_equal 200, call(@admin, :post, '/certificate', {}).status
    response = call(@admin, :put, '/mappings', { admin_group: nil, groups: [{ id: @group.id, rw: entra, ro: nil }] })

    assert_equal 200, response.status, response.body
    data = JSON.parse(response.body)
    row  = data['groups'].find { |item| item['id'] == @group.id }

    assert_equal [entra[:id], nil], [row.dig('rw', 'id'), row['ro']]
    assert_equal 200, call(@admin, :put, '/state', { interval_minutes: 30 }).status
    assert_equal 1800, Scheduler.find_by(method: 'SkitEntraSync::Synchronizer.scheduled_run').period
    refute_match %r{PRIVATE|private_key}, response.body
    download = call(@admin, :get, '/certificate')

    assert_includes download.body, 'BEGIN CERTIFICATE'
    refute_includes download.body, 'PRIVATE'
    assert_equal 200, call(@admin, :get, '/runs').status
  end

  def test_switch_controls_the_scheduler_and_repairs_a_failed_job
    job = Scheduler.find_by(method: 'SkitEntraSync::Synchronizer.scheduled_run')
    job.update!(active: false, status: 'error', error_message: 'failed')

    assert_equal 200, call(@admin, :put, '/state', { enabled: true }).status
    assert_equal [true, nil], job.reload.slice(:active, :status).values
    assert_equal 200, call(@admin, :put, '/state', { enabled: false }).status
    refute job.reload.active
  end

  def test_invalid_input_is_rejected
    assert_equal 422, call(@admin, :put, '/connection', { tenant_id: 'common', client_id: 'x' }).status
    assert_equal 422, call(@admin, :put, '/state', { interval_minutes: 1, enabled: true }).status
    Setting.set('skit_entra_sync_integration', true)
    assert_equal 422, call(@admin, :post, '/sync', {}).status
  end
end

puts(Minitest.run(['--seed', '1']) ? 'PASSED' : 'FAILED')
