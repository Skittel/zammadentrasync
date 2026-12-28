# frozen_string_literal: true

require 'json'
require 'jwt'
require 'securerandom'
require 'uri'

module SkitEntraSync
  # Read-only access to the groups of one Microsoft Entra tenant.
  class GraphClient
    LOGIN_HOST   = 'https://login.microsoftonline.com'
    GRAPH_HOST   = 'graph.microsoft.com'
    GRAPH_URL    = "https://#{GRAPH_HOST}/v1.0".freeze
    MAX_TRIES    = 4
    MAX_WAIT     = 30
    MAX_PAGES    = 500
    RETRY_CODES  = [0, 429, 500, 502, 503, 504].freeze

    class RequestError < SkitEntraSync::Error; end

    Response = Data.define(:code, :body, :headers)
    Group    = Data.define(:id, :name)

    # transport: callable (method, url, headers, form) returning a Response
    def initialize(tenant_id:, client_id:, certificate:, transport: UserAgentTransport.new, sleeper: ->(seconds) { sleep seconds })
      raise Error, 'Directory (tenant) ID is missing or invalid.'   if !GUID.match?(tenant_id.to_s)
      raise Error, 'Application (client) ID is missing or invalid.' if !GUID.match?(client_id.to_s)

      @tenant_id   = tenant_id
      @client_id   = client_id
      @certificate = certificate
      @transport   = transport
      @sleeper     = sleeper
    end

    # All security groups, sorted by name.
    def groups
      query = URI.encode_www_form('$filter' => 'securityEnabled eq true', '$select' => 'id,displayName', '$top' => 999)

      all_pages("#{GRAPH_URL}/groups?#{query}")
        .map { |item| Group.new(id: item.fetch('id'), name: item['displayName'].to_s) }
        .sort_by { |group| [group.name.downcase, group.id] }
    end

    # Object IDs of all users in the group. Raises if the answer is incomplete.
    # nested: include members of groups inside the group
    def member_ids(group_id, nested: true)
      ensure_usable_group!(group_id)

      ids = fetch_member_ids(group_id, nested)
      # An empty group may revoke access for everybody, so it is confirmed once.
      ids = fetch_member_ids(group_id, nested) if ids.empty?
      ids
    end

    private

    def ensure_usable_group!(group_id)
      raise Error, "Invalid Entra group ID: #{group_id}" if !GUID.match?(group_id.to_s)

      group = get("#{GRAPH_URL}/groups/#{group_id}?$select=id,displayName,securityEnabled,visibility")
      raise Error, "Entra group \"#{group['displayName']}\" is not a security group." if group['securityEnabled'] != true
      raise Error, "Entra group \"#{group['displayName']}\" has a hidden membership." if group['visibility'] == 'HiddenMembership'
    end

    def fetch_member_ids(group_id, nested)
      relation = nested ? 'transitiveMembers' : 'members'

      all_pages("#{GRAPH_URL}/groups/#{group_id}/#{relation}?$select=id&$top=999").filter_map do |item|
        type = item['@odata.type']
        id   = item['id']
        raise RequestError, 'Microsoft Graph returned an incomplete member list.' if type.to_s.empty? || id.to_s.empty?

        id.downcase if type == '#microsoft.graph.user'
      end.uniq
    end

    def all_pages(url)
      items = []
      MAX_PAGES.times do
        page = get(url)
        raise RequestError, 'Microsoft Graph returned an unexpected answer.' if !page['value'].is_a?(Array)

        items.concat(page['value'])
        url = page['@odata.nextLink']
        return items if url.nil?

        ensure_graph_url!(url)
      end
      raise RequestError, 'Microsoft Graph returned too many pages.'
    end

    # The access token is sent to this address, so it must be Microsoft Graph.
    def ensure_graph_url!(url)
      uri = URI.parse(url)
      return if uri.is_a?(URI::HTTPS) && uri.host == GRAPH_HOST && uri.port == 443

      raise RequestError, 'Microsoft Graph returned an unexpected link.'
    rescue URI::InvalidURIError
      raise RequestError, 'Microsoft Graph returned an invalid link.'
    end

    def get(url)
      response = request(:get, url, { 'Authorization' => "Bearer #{token}" })

      if response.code == 401
        @token   = nil
        response = request(:get, url, { 'Authorization' => "Bearer #{token}" })
      end

      parse(response, 'Microsoft Graph')
    end

    def token
      return @token if @token && Time.now < @token_expires_at

      form = {
        'client_id'             => @client_id,
        'scope'                 => "https://#{GRAPH_HOST}/.default",
        'grant_type'            => 'client_credentials',
        'client_assertion_type' => 'urn:ietf:params:oauth:client-assertion-type:jwt-bearer',
        'client_assertion'      => client_assertion,
      }
      data = parse(request(:post, token_url, {}, form), 'Microsoft sign-in')

      @token_expires_at = Time.now + data['expires_in'].to_i - 120
      @token            = data['access_token'] || raise(RequestError, 'Microsoft sign-in returned no access token.')
    end

    def token_url = "#{LOGIN_HOST}/#{@tenant_id}/oauth2/v2.0/token"

    def client_assertion
      now    = Time.now.to_i
      claims = { aud: token_url, iss: @client_id, sub: @client_id, jti: SecureRandom.uuid, nbf: now - 60, iat: now, exp: now + 540 }

      JWT.encode(claims, @certificate.private_key, 'PS256', { 'x5t#S256' => @certificate.thumbprint_sha256 })
    end

    def request(method, url, headers, form = nil)
      tries = 0
      loop do
        tries   += 1
        response = @transport.call(method, url, headers, form)
        return response if !RETRY_CODES.include?(response.code) || tries >= MAX_TRIES

        wait = response.headers['retry-after'].to_i
        wait = 2**tries if !wait.positive?
        return response if wait > MAX_WAIT

        @sleeper.call(wait)
      end
    end

    def parse(response, source)
      data = JSON.parse(response.body.to_s)
      return data if response.code == 200

      raise RequestError, "#{source} answered with HTTP #{response.code}: #{error_text(data)}"
    rescue JSON::ParserError
      raise RequestError, "#{source} could not be reached." if response.code.zero?

      raise RequestError, "#{source} answered with HTTP #{response.code}."
    end

    def error_text(data)
      text = data['error'].is_a?(Hash) ? [data['error']['code'], data['error']['message']].compact.join(' - ') : data['error_description']
      text.to_s.lines.first.to_s.strip[0, 300]
    end

    # Uses the HTTP client of Zammad, which respects the configured proxy.
    class UserAgentTransport
      def call(method, url, headers, form)
        result = UserAgent.public_send(method, url, form || {}, { headers:, do_not_follow_redirects: true, open_timeout: 10, read_timeout: 30, total_timeout: 45 })

        Response.new(code: result.code.to_i, body: result.body, headers: result.header || {})
      end
    end
  end
end
