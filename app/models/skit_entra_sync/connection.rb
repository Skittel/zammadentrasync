# frozen_string_literal: true

# Single record with the connection data and general options.
class SkitEntraSync::Connection < ApplicationModel
  validates :tenant_id, :client_id, :admin_group_id, format: { with: SkitEntraSync::GUID }, allow_blank: true
  validates :interval_minutes, inclusion: { in: SkitEntraSync::INTERVALS }

  def self.current
    first || create!
  end

  def generate_certificate!
    generated = SkitEntraSync::Certificate.generate
    update!(certificate: generated.certificate.to_pem, private_key: generated.private_key.to_pem)
  end

  def key_pair
    return if certificate.blank? || private_key.blank?

    @key_pair ||= SkitEntraSync::Certificate.new(certificate, private_key)
  end

  def graph_client
    raise SkitEntraSync::Error, 'Please create a certificate first.' if !key_pair

    SkitEntraSync::GraphClient.new(tenant_id:, client_id:, certificate: key_pair)
  end

  # The private key must never leave the server.
  def as_json(...)
    attributes_for_display.as_json(...)
  end

  def inspect
    "#<#{self.class.name} id: #{id}>"
  end

  private

  def attributes_for_display
    {
      tenant_id:, client_id:, admin_group_id:, admin_group_name:, interval_minutes:,
      certificate: key_pair && { thumbprint: key_pair.thumbprint, expires_at: key_pair.expires_at }
    }
  end
end
