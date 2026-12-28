# frozen_string_literal: true

module SkitEntraSync
  # Runs preview and synchronization. Both use the same calculation.
  class Synchronizer
    LOCK_KEY = 7_365_128_001

    Result = Data.define(:plans, :violations, :digest, :pending_count)

    # Entry point of the Zammad scheduler. Must not raise, because Zammad
    # disables jobs that fail repeatedly.
    def self.scheduled_run
      return if !Setting.get('skit_entra_sync_integration')

      new.run(trigger: 'schedule')
      Run.cleanup
    rescue => e
      Rails.logger.error "SkitEntraSync: #{e.class}: #{e.message}"
    end

    # Adds the names shown to administrators, sorted by name with real changes first.
    def self.name_transitions(transitions)
      names = Group.where(id: transitions.pluck(:group_id)).pluck(:id, :name).to_h
      transitions
        .map { |item| { name: { 'admin' => 'Admin role', 'agent' => 'Agent role' }[item[:type]] || names[item[:group_id]] || "Group #{item[:group_id]}", **item } }
        .sort_by { |item| [item[:effect] == 'same' ? 1 : 0, item[:type] == 'group' ? 1 : 0, item[:name].downcase] }
    end

    def initialize(connection: Connection.current, client: nil, adapter: ZammadAdapter.new)
      @connection = connection
      @client     = client
      @adapter    = adapter
    end

    # Changes nothing.
    def preview
      ensure_same_tenant!

      planner    = Planner.new(
        mappings:         members_by_mapping.map { |(group_id, level), member_ids| Planner::Mapping.new(group_id:, level:, member_ids:) },
        admin_member_ids:
      )
      users      = @adapter.planner_users
      plans      = planner.plan(users)
      violations = SafetyChecks.new(admin_managed: admin_managed?, mapping_approved: @connection.approved_signature == signature).violations(plans)

      Result.new(plans:, violations:, digest: Digest::SHA256.hexdigest("#{signature}#{Planner.digest(plans)}"), pending_count: planner.pending_ids(users).size)
    end

    # Current access of all users. Without Entra data if nothing is mapped yet.
    def access_report
      return AccessReport.new if !admin_managed? && Mapping.active.none?

      ensure_same_tenant!
      AccessReport.new(members: members_by_mapping, admin_member_ids:)
    end

    # approved_digest: digest of the preview an administrator has approved
    def run(trigger:, approved_digest: nil, user_id: nil)
      with_lock do
        record = Run.create!(trigger:, status: 'running', triggered_by_id: user_id)
        begin
          synchronize(record, approved_digest)
        rescue => e
          Rails.logger.error "SkitEntraSync: #{e.class}: #{e.message}"
          message = e.is_a?(SkitEntraSync::Error) ? e.message : 'Unexpected error, see the Zammad log.'
          record.update!(status: 'failed', message:, finished_at: Time.zone.now)
        end
        record
      end
    end

    private

    def client = @client ||= @connection.graph_client

    # { [group_id, level] => [object id, ...] }, every Entra group is read once
    def members_by_mapping
      members = Hash.new { |hash, id| hash[id] = client.member_ids(id) }
      Mapping.active.to_a.to_h { |item| [[item.group_id, item.level], members[item.entra_group_id]] }
    end

    def admin_member_ids
      client.member_ids(@connection.admin_group_id, nested: false) if admin_managed?
    end

    def admin_managed? = @connection.admin_group_id.present?

    def synchronize(record, approved_digest)
      result = preview
      # Never apply anything the administrator has not seen.
      if approved_digest && approved_digest != result.digest
        return record.update!(status: 'blocked', message: 'The data has changed since the check. Please check the changes again.', finished_at: Time.zone.now)
      end

      blocked = result.violations.reject { |violation| violation.approvable && approved_digest }

      if blocked.any?
        return record.update!(status: 'blocked', message: blocked.map(&:message).join(' '), finished_at: Time.zone.now)
      end

      @connection.update!(approved_signature: signature) if @connection.approved_signature != signature

      # Nothing is written to Zammad before all checks have passed.
      @adapter.ensure_roles!
      states = result.plans.select(&:changed?).map { |plan| apply(record, plan) }
      failed = states.count { |state| state != 'ok' }
      record.update!(
        status:        failed.zero? ? 'ok' : 'partial',
        message:       failed.zero? ? nil : "#{failed} users could not be changed. They are checked again in the next run.",
        changed_users: states.size - failed,
        finished_at:   Time.zone.now
      )
    end

    def apply(record, plan)
      @adapter.apply(plan)
      log(record, plan, 'ok')
    rescue ZammadAdapter::Conflict => e
      log(record, plan, 'conflict', e.message)
    rescue => e
      Rails.logger.error "SkitEntraSync: user #{plan.user_id}: #{e.class}: #{e.message}"
      log(record, plan, 'failed', e.message)
    end

    # Group names are stored, because the mapping may change later.
    def log(record, plan, status, message = nil)
      changes = plan.changes.map { |change| change.merge(group: Group.find_by(id: change[:group_id])&.name, entra_group: entra_group_name(change)) }
      sources = changes.select { |change| change[:action] == 'add' }.to_h { |change| [[change[:type], change[:group_id]], change[:entra_group]] }
      transitions = self.class.name_transitions(plan.transitions).map { |item| item.merge(entra_group: sources[[item[:type], item[:group_id]]]).compact }
      record.events.create!(user_id: plan.user_id, status:, data: { changes:, transitions:, message: })
      status
    end

    def entra_group_name(change)
      case change[:type]
      when 'admin' then @connection.admin_group_name
      when 'group' then Mapping.find_by(group_id: change[:group_id], level: change[:level])&.entra_group_name
      end
    end

    # Changes with every modification of the mapping and requires a new approval.
    def signature
      rows = Mapping.active.order(:group_id, :level).pluck(:group_id, :level, :entra_group_id)
      Digest::SHA256.hexdigest([@connection.tenant_id, @connection.admin_group_id.presence, rows].to_json)
    end

    # Object IDs of another tenant would never match, so everybody would lose access.
    def ensure_same_tenant!
      login_tenant = Setting.get('auth_microsoft_office365_credentials').to_h['app_tenant'].to_s
      return if !GUID.match?(login_tenant)
      return if login_tenant.casecmp?(@connection.tenant_id.to_s)

      raise SkitEntraSync::Error, 'The tenant differs from the one used for the Microsoft sign-in of Zammad.'
    end

    def with_lock
      ActiveRecord::Base.connection_pool.with_connection do |db|
        raise SkitEntraSync::Error, 'A synchronization is already running.' if !db.select_value("SELECT pg_try_advisory_lock(#{LOCK_KEY})")

        begin
          yield
        ensure
          db.select_value("SELECT pg_advisory_unlock(#{LOCK_KEY})")
        end
      end
    end
  end
end
