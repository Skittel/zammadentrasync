# frozen_string_literal: true

class SkitEntraSyncBase < ActiveRecord::Migration[8.0]
  PERMISSION = 'admin.integration.skit_entra_sync'
  SCHEDULER  = 'Synchronize Microsoft Entra ID groups.'

  def self.up
    create_table :skit_entra_sync_connections do |t|
      t.string  :tenant_id, :client_id, limit: 36
      t.text    :certificate, :private_key
      t.string  :admin_group_id, limit: 36
      t.string  :admin_group_name
      t.integer :interval_minutes, null: false, default: 15
      t.string  :approved_signature, limit: 64
      t.timestamps limit: 3, null: false
    end

    create_table :skit_entra_sync_mappings do |t|
      t.integer :group_id, null: false
      t.string  :level, limit: 2, null: false
      t.string  :entra_group_id, limit: 36
      t.string  :entra_group_name
      t.integer :role_id
      t.timestamps limit: 3, null: false
    end
    add_index :skit_entra_sync_mappings, %i[group_id level], unique: true

    create_table :skit_entra_sync_runs do |t|
      t.string   :trigger, :status, limit: 20, null: false
      t.text     :message
      t.integer  :changed_users, null: false, default: 0
      t.integer  :triggered_by_id
      t.datetime :finished_at, limit: 3
      t.timestamps limit: 3, null: false
    end
    add_index :skit_entra_sync_runs, :created_at

    create_table :skit_entra_sync_events do |t|
      t.references :run, null: false, index: true
      t.integer    :user_id, null: false
      t.string     :status, limit: 20, null: false
      t.text       :data
      t.timestamps limit: 3, null: false
    end

    Permission.create_if_not_exists(
      name:        PERMISSION,
      label:       'Microsoft Entra ID Sync',
      description: 'Manage Microsoft Entra ID group synchronization.',
      preferences: { prio: 1350 }
    )

    Setting.create_if_not_exists(
      title:       'Microsoft Entra ID Sync',
      name:        'skit_entra_sync_integration',
      area:        'Integration::Switch',
      description: 'Defines if the Microsoft Entra ID group synchronization is enabled or not.',
      options:     { form: [{ display: '', null: true, name: 'skit_entra_sync_integration', tag: 'boolean', options: { true => 'yes', false => 'no' } }] },
      state:       false,
      preferences: { prio: 1, authentication: true, permission: [PERMISSION] },
      frontend:    true
    )

    Scheduler.create_if_not_exists(
      name:          SCHEDULER,
      method:        'SkitEntraSync::Synchronizer.scheduled_run',
      period:        15.minutes,
      prio:          2,
      # Activated together with the synchronization. Until Zammad is restarted, the
      # running scheduler does not know this package and would disable the job.
      active:        false,
      updated_by_id: 1,
      created_by_id: 1
    )
  end

  # Users keep their access: roles created by this module stay in Zammad as normal roles.
  def self.down
    Scheduler.find_by(name: SCHEDULER)&.destroy!
    Setting.find_by(name: 'skit_entra_sync_integration')&.destroy!
    Permission.find_by(name: PERMISSION)&.destroy!
    %i[events runs mappings connections].each { |name| drop_table "skit_entra_sync_#{name}", if_exists: true }
  end
end
