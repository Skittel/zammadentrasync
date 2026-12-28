# frozen_string_literal: true

class Integration::SkitEntraSyncController < ApplicationController
  prepend_before_action :authenticate_and_authorize!

  rescue_from SkitEntraSync::Error, ActiveRecord::RecordInvalid do |e|
    render json: { error: e.message, error_human: e.message }, status: :unprocessable_entity
  end

  def show
    connection = SkitEntraSync::Connection.current
    mappings   = SkitEntraSync::Mapping.existing.index_by { |item| [item.group_id, item.level] }

    render json: {
      version:    SkitEntraSync::VERSION,
      enabled:    Setting.get('skit_entra_sync_integration'),
      intervals:  SkitEntraSync::INTERVALS,
      connection: connection.as_json,
      groups:     Group.where(active: true).order(:name).map do |group|
        {
          id:   group.id,
          name: group.name,
          rw:   entra_group(mappings[[group.id, 'rw']]),
          ro:   entra_group(mappings[[group.id, 'ro']]),
        }
      end,
    }
  end

  # Switch and interval of the automatic synchronization, both are optional.
  def update_state
    SkitEntraSync::Connection.transaction do
      update_interval(params[:interval_minutes].to_i) if params.key?(:interval_minutes)
      update_enabled(ActiveModel::Type::Boolean.new.cast(params[:enabled]) == true) if params.key?(:enabled)
    end
    show
  end

  def update_connection
    SkitEntraSync::Connection.current.update!(tenant_id: params[:tenant_id].to_s.strip.downcase, client_id: params[:client_id].to_s.strip.downcase)
    show
  end

  def create_certificate
    SkitEntraSync::Connection.current.generate_certificate!
    show
  end

  def download_certificate
    certificate = SkitEntraSync::Connection.current.certificate
    raise SkitEntraSync::Error, 'Please create a certificate first.' if certificate.blank?

    send_data certificate, filename: 'zammad-entrasync.cer', type: 'application/x-x509-ca-cert', disposition: 'attachment'
  end

  # Also used as connection test.
  def entra_groups
    render json: SkitEntraSync::Connection.current.graph_client.groups.map(&:to_h)
  end

  def update_mappings
    SkitEntraSync::Connection.transaction do
      update_admin_group
      params.fetch(:groups, []).each do |row|
        group = Group.find(row[:id])
        SkitEntraSync::LEVELS.each_key { |level| update_mapping(group, level, row[level]) }
      end
    end
    show
  end

  # Still useful without Entra, so connection problems do not hide the list.
  def access
    report = load_access_report

    if params[:csv] == 'true'
      return send_data report.to_csv, filename: "zammad-access-#{Time.zone.today.iso8601}.csv", type: 'text/csv; charset=utf-8', disposition: 'attachment'
    end

    render json: { error_message: @report_error, sections: report.sections.map { |section| section.to_h.merge(rows: section.rows.map(&:to_h)) } }
  end

  def preview
    result = SkitEntraSync::Synchronizer.new.preview

    render json: {
      digest:        result.digest,
      violations:    result.violations.map(&:to_h),
      pending_count: result.pending_count,
      user_count:    result.plans.count(&:linked),
      users:         named(result.plans.select { |plan| plan.changed? || plan.notices.include?('ambiguous_identity') }) do |plan|
        { transitions: SkitEntraSync::Synchronizer.name_transitions(plan.transitions), notices: plan.notices, revoked: plan.revoked?, access_changed: plan.access_changed? }
      end,
    }
  end

  # Applies a checked plan once, independent of the automatic synchronization.
  def sync
    raise SkitEntraSync::Error, 'Please check the changes first.' if params[:digest].blank?

    run = SkitEntraSync::Synchronizer.new.run(trigger: 'manual', approved_digest: params[:digest].to_s, user_id: current_user.id)
    render json: run_attributes(run)
  end

  def runs
    runs  = SkitEntraSync::Run.order(id: :desc)
    runs  = runs.where("changed_users > 0 OR status != 'ok'") if params[:all] != 'true'
    runs  = runs.limit(50).includes(:events).to_a

    render json: runs.map { |run| run_attributes(run).merge(events: named(run.events) { |event| { status: event.status, **event.data.symbolize_keys } }) }
  end

  private

  def load_access_report
    SkitEntraSync::Synchronizer.new.access_report
  rescue SkitEntraSync::Error => e
    @report_error = e.message
    SkitEntraSync::AccessReport.new
  end

  def scheduler
    Scheduler.find_by!(method: 'SkitEntraSync::Synchronizer.scheduled_run')
  end

  def update_enabled(enabled)
    Setting.set('skit_entra_sync_integration', enabled)
    scheduler.update!(active: enabled, status: nil, error_message: nil)
  end

  def update_interval(minutes)
    SkitEntraSync::Connection.current.update!(interval_minutes: minutes)
    scheduler.update!(period: minutes.minutes)
  end

  def update_admin_group
    SkitEntraSync::Connection.current.update!(admin_group_id: params.dig(:admin_group, :id).presence, admin_group_name: params.dig(:admin_group, :name).presence)
  end

  def update_mapping(group, level, entra_group)
    mapping = SkitEntraSync::Mapping.find_or_initialize_by(group_id: group.id, level:)
    return if mapping.new_record? && entra_group&.dig(:id).blank?

    mapping.update!(entra_group_id: entra_group&.dig(:id).presence, entra_group_name: entra_group&.dig(:name).presence)
  end

  def entra_group(mapping)
    return if mapping.nil? || mapping.entra_group_id.blank?

    { id: mapping.entra_group_id, name: mapping.entra_group_name }
  end

  def run_attributes(run)
    run.attributes.slice('id', 'trigger', 'status', 'message', 'changed_users', 'created_at', 'finished_at')
  end

  def named(items)
    users = User.where(id: items.map(&:user_id)).index_by(&:id)
    items.map do |item|
      user = users[item.user_id]
      { user_id: item.user_id, name: user&.fullname || "User #{item.user_id}", login: user&.login, **yield(item) }
    end
  end
end
