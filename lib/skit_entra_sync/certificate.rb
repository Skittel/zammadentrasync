# frozen_string_literal: true

require 'openssl'
require 'base64'

module SkitEntraSync
  # Key pair used to authenticate against Microsoft Entra ID.
  class Certificate
    VALID_DAYS = 730

    attr_reader :certificate, :private_key

    def self.generate(now: Time.now)
      key  = OpenSSL::PKey::RSA.new(3072)
      name = OpenSSL::X509::Name.new([['CN', 'Zammad EntraSync']])

      cert = OpenSSL::X509::Certificate.new
      cert.version    = 2
      cert.serial     = OpenSSL::BN.rand(127)
      cert.subject    = name
      cert.issuer     = name
      cert.public_key = key.public_key
      cert.not_before = now - 300
      cert.not_after  = now + (VALID_DAYS * 86_400)
      cert.sign(key, OpenSSL::Digest.new('SHA256'))

      new(cert.to_pem, key.to_pem)
    end

    def initialize(certificate_pem, private_key_pem)
      @certificate = OpenSSL::X509::Certificate.new(certificate_pem)
      @private_key = OpenSSL::PKey::RSA.new(private_key_pem)
      raise Error, 'Certificate and private key do not match.' if !@certificate.check_private_key(@private_key)
    end

    def expires_at = certificate.not_after

    # Shown as "Thumbprint" in the Entra admin center.
    def thumbprint = OpenSSL::Digest::SHA1.hexdigest(certificate.to_der).upcase

    def thumbprint_sha256 = Base64.urlsafe_encode64(OpenSSL::Digest::SHA256.digest(certificate.to_der), padding: false)
  end
end
