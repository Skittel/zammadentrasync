# frozen_string_literal: true

class Controllers::Integration::SkitEntraSyncControllerPolicy < Controllers::ApplicationControllerPolicy
  default_permit!('admin.integration.skit_entra_sync')
end
