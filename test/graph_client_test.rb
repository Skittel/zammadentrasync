# frozen_string_literal: true

require_relative 'test_helper'

class GraphClientTest < Minitest::Test
  Client = SkitEntraSync::GraphClient
  TENANT, APP, GROUP = %w[1 2 3].map { |digit| "#{digit * 8}-0000-0000-0000-000000000000" }
  CERTIFICATE = SkitEntraSync::Certificate.generate

  # Answers requests in order and records them.
  class FakeTransport
    attr_reader :calls

    def initialize(*answers)
      @answers = answers
      @calls   = []
    end

    def call(method, url, headers, form)
      @calls << { method:, url:, headers:, form: }
      if url.include?('login.microsoftonline.com')
        return Client::Response.new(code: 200, body: '{"access_token":"secret","expires_in":3600}', headers: {})
      end

      code, body, headers = @answers.shift || raise("Unexpected request #{url}")
      Client::Response.new(code:, body: body.is_a?(String) ? body : JSON.generate(body), headers: headers || {})
    end

    def graph_calls = calls.select { |call| call[:url].start_with?(Client::GRAPH_URL) }
  end

  SECURITY_GROUP = [200, { displayName: 'Sales', securityEnabled: true }].freeze

  def user(id) = { '@odata.type' => '#microsoft.graph.user', 'id' => id }

  def client(*answers)
    @waits     = []
    @transport = FakeTransport.new(*answers)
    Client.new(tenant_id: TENANT, client_id: APP, certificate: CERTIFICATE, transport: @transport, sleeper: ->(seconds) { @waits << seconds })
  end

  def test_signs_in_with_a_verifiable_assertion
    client([200, { value: [] }]).groups
    form = @transport.calls.first[:form]
    claims, header = JWT.decode(form['client_assertion'], CERTIFICATE.certificate.public_key, true, algorithm: 'PS256')

    assert_equal APP, claims['iss']
    assert_equal "https://login.microsoftonline.com/#{TENANT}/oauth2/v2.0/token", claims['aud']
    assert_equal CERTIFICATE.thumbprint_sha256, header['x5t#S256']
  end

  def test_t09_follows_all_pages_and_ignores_other_object_types
    pages = [
      [200, { value: [user('A'), { '@odata.type' => '#microsoft.graph.device', id: 'D' }], '@odata.nextLink' => 'https://graph.microsoft.com/v1.0/next' }],
      [200, { value: [user('B'), user('a')] }],
    ]

    assert_equal %w[a b], client(SECURITY_GROUP, *pages).member_ids(GROUP)
  end

  def test_t09_failing_second_page_raises
    first = [200, { value: [user('A')], '@odata.nextLink' => 'https://graph.microsoft.com/v1.0/next' }]

    assert_raises(Client::RequestError) { client(SECURITY_GROUP, first, *([[503, '']] * 4)).member_ids(GROUP) }
  end

  def test_token_is_never_sent_to_another_host
    %w[https://evil.example/x http://graph.microsoft.com/x https://graph.microsoft.com:444/x https://graph.microsoft.com.evil.example/x].each do |link|
      assert_raises(Client::RequestError) { client(SECURITY_GROUP, [200, { value: [], '@odata.nextLink' => link }]).member_ids(GROUP) }
      assert_equal 2, @transport.graph_calls.size
    end
  end

  def test_incomplete_member_raises
    assert_raises(Client::RequestError) { client(SECURITY_GROUP, [200, { value: [{ id: 'A' }] }]).member_ids(GROUP) }
  end

  def test_empty_group_is_read_twice
    assert_equal ['a'], client(SECURITY_GROUP, [200, { value: [] }], [200, { value: [user('A')] }]).member_ids(GROUP)
  end

  def test_direct_members_only
    client(SECURITY_GROUP, [200, { value: [user('A')] }]).member_ids(GROUP, nested: false)

    assert_includes @transport.calls.last[:url], '/members?'
  end

  def test_waits_as_requested_when_throttled
    client([429, '', { 'retry-after' => '7' }], [200, { value: [] }]).groups

    assert_equal [7], @waits
  end

  def test_expired_token_is_renewed_once
    assert_raises(Client::RequestError) { client([401, '{}'], [401, '{}']).groups }
    assert_equal 2, @transport.graph_calls.size
  end

  def test_unusable_groups_are_rejected
    assert_raises(SkitEntraSync::Error) { client([200, { securityEnabled: false }]).member_ids(GROUP) }
    assert_raises(SkitEntraSync::Error) { client([200, { securityEnabled: true, visibility: 'HiddenMembership' }]).member_ids(GROUP) }
    assert_raises(SkitEntraSync::Error) { client.member_ids('../users') }
  end

  def test_error_message_contains_no_token
    error = assert_raises(Client::RequestError) { client([403, { error: { code: 'Denied', message: 'Insufficient privileges' } }]).groups }

    assert_equal 'Microsoft Graph answered with HTTP 403: Denied - Insufficient privileges', error.message
  end

  def test_groups_are_sorted
    result = client([200, { value: [{ id: '1', displayName: 'b' }, { id: '2', displayName: 'A' }] }]).groups

    assert_equal %w[A b], result.map(&:name)
  end
end
