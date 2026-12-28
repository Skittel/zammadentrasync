# frozen_string_literal: true

Zammad::Application.routes.draw do
  base = "#{Rails.configuration.api_path}/integration/skit_entra_sync"
  to   = 'integration/skit_entra_sync'

  match base,                      to: "#{to}#show",                 via: :get
  match "#{base}/state",           to: "#{to}#update_state",         via: :put
  match "#{base}/connection",      to: "#{to}#update_connection",    via: :put
  match "#{base}/certificate",     to: "#{to}#download_certificate", via: :get
  match "#{base}/certificate",     to: "#{to}#create_certificate",   via: :post
  match "#{base}/entra_groups",    to: "#{to}#entra_groups",         via: :get
  match "#{base}/mappings",        to: "#{to}#update_mappings",      via: :put
  match "#{base}/access",          to: "#{to}#access",               via: :get
  match "#{base}/preview",         to: "#{to}#preview",              via: :post
  match "#{base}/sync",            to: "#{to}#sync",                 via: :post
  match "#{base}/runs",            to: "#{to}#runs",                 via: :get
end
