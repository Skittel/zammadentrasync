# The interface of this package is English by design, so texts are not translated.
class SkitEntraSync extends App.Controller
  tabs: [
    { key: 'connection', name: 'Connection' }
    { key: 'mapping',    name: 'Mapping' }
    { key: 'access',     name: 'Current access' }
    { key: 'synchronize', name: 'Synchronize' }
    { key: 'log',        name: 'Log' }
  ]

  events:
    'click .js-tab': 'switchTab'

  constructor: ->
    super
    @title 'Microsoft Entra ID Sync', true
    @load()

  load: =>
    @request('GET', '', undefined, (data) =>
      @state = data
      @render()
    )

  render: =>
    @html App.view('integration/skit_entra_sync/index')(tabs: @tabs, version: @state.version)
    @controllers =
      connection: new ConnectionTab(el: @$('.js-pane-connection'), parent: @)
      mapping:    new MappingTab(el: @$('.js-pane-mapping'), parent: @)
      access:     new AccessTab(el: @$('.js-pane-access'), parent: @)
      synchronize: new SynchronizeTab(el: @$('.js-pane-synchronize'), parent: @)
      log:        new LogTab(el: @$('.js-pane-log'), parent: @)
    @show('connection')

  switchTab: (e) =>
    e.preventDefault()
    @show($(e.currentTarget).data('key'))

  show: (key) =>
    return if !@controllers
    return if !key || !@controllers[key]
    @$('.js-tab').parent().removeClass('active')
    @$(".js-tab[data-key='#{key}']").parent().addClass('active')
    @$('.tab-pane').removeClass('active')
    @$(".js-pane-#{key}").addClass('active')
    @controllers[key].shown?()

  request: (type, path, data, success, always) =>
    @ajax(
      id:          "skit_entra_sync_#{type}_#{path}"
      type:        type
      url:         "#{@apiPath}/integration/skit_entra_sync#{path}"
      data:        if data then JSON.stringify(data) else undefined
      processData: true
      success:     (result) ->
        success(result)
        always?()
      error:       (xhr, status) =>
        always?()
        return if status is 'abort'
        details = xhr.responseJSON || {}
        @showError(details.error_human || details.error || 'The request failed.')
    )

  showError: (message) =>
    new App.ControllerErrorModal(
      message:   message
      container: @el.closest('.content')
    )

  success: (message) ->
    App.Event.trigger('notify', { type: 'success', msg: message })

  # Disables a button while its request is running.
  busy: (button, text) ->
    label = button.text()
    button.prop('disabled', true).text(text)
    -> button.prop('disabled', false).text(label)

class ConnectionTab extends App.Controller
  events:
    'submit form':           'save'
    'click .js-certificate': 'createCertificate'
    'click .js-test':        'test'

  constructor: ->
    super
    @render()

  render: =>
    @html App.view('integration/skit_entra_sync/connection')(
      connection:  @parent.state.connection
      downloadUrl: "#{@apiPath}/integration/skit_entra_sync/certificate"
      guideUrl:    'https://wiki.skit.center/books/zammad-entrasync-pub/page/setup-guide'
    )

  save: (e) =>
    e.preventDefault()
    @parent.request('PUT', '/connection', @formParam(e.target), (data) =>
      @parent.state = data
      @parent.entraGroups = undefined
      @render()
      @parent.success('Connection saved.')
    )

  createCertificate: (e) =>
    e.preventDefault()
    create = =>
      @parent.request('POST', '/certificate', {}, (data) =>
        @parent.state = data
        @render()
      )
    return create() if !@parent.state.connection.certificate
    new App.ControllerConfirm(
      message:   'The current certificate stops working immediately. The new one has to be uploaded to Entra. Continue?'
      callback:  create
      container: @el.closest('.content')
    )

  test: (e) =>
    e.preventDefault()
    done = @parent.busy($(e.currentTarget), 'Testing…')
    @$('.js-testResult').empty()
    @parent.request('GET', '/entra_groups', undefined, (groups) =>
      @parent.entraGroups = groups
      @$('.js-testResult').html App.view('integration/skit_entra_sync/test_result')(count: groups.length)
    , done)

class MappingTab extends App.Controller
  events:
    'submit form':             'save'
    'click .js-reload':        'reload'
    'input .js-filter':        'applyFilter'
    'keydown .js-filter':      'ignoreEnter'

  constructor: ->
    super
    @render()

  shown: =>
    @loadGroups() if !@parent.entraGroups && @parent.state.connection.certificate && @parent.state.connection.client_id
    @render() if @renderedGroups isnt @parent.entraGroups

  loadGroups: =>
    return if @loading
    @loading = true
    @parent.request('GET', '/entra_groups', undefined, (groups) =>
      @parent.entraGroups = groups
      @render()
    , => @loading = false)

  reload: (e) =>
    e.preventDefault()
    @loadGroups()

  render: =>
    @renderedGroups = @parent.entraGroups
    connection = @parent.state.connection
    admin = { id: connection.admin_group_id, name: connection.admin_group_name } if connection.admin_group_id
    @html App.view('integration/skit_entra_sync/mapping')(
      state:        @parent.state
      admin:        admin
      groupsLoaded: !!@parent.entraGroups
      filter:       @filter || ''
      entraOptions:  @entraOptions
    )
    @showFilterCount()

  matchesFilter: (group) =>
    group.name.toLowerCase().indexOf((@filter || '').trim().toLowerCase()) isnt -1

  # A selected group stays visible, even if it does not match the filter or is missing in Entra.
  entraOptions: (selected) =>
    all    = @parent.entraGroups || []
    groups = _.filter(all, (group) => group.id is selected?.id || @matchesFilter(group))
    return groups if !selected || _.findWhere(all, id: selected.id)
    name  = selected.name || selected.id
    label = if @parent.entraGroups then "#{name} (not found in Entra)" else name
    [{ id: selected.id, name: name, label: label }].concat(groups)

  # Only replaces the options, so selections that are not saved yet are kept.
  applyFilter: (e) =>
    @filter = $(e.currentTarget).val()
    @$('.js-rw, .js-ro, [name=admin_group]').each((index, element) =>
      select   = $(element)
      selected = @selected(select)
      options  = App.view('integration/skit_entra_sync/select')(css: '', name: undefined, selected: selected, groups: @entraOptions(selected))
      select.html($(options).html())
      select.val(selected?.id || '')
    )
    @showFilterCount()

  showFilterCount: =>
    all = @parent.entraGroups || []
    @$('.js-filterCount').text("#{_.filter(all, @matchesFilter).length} of #{all.length} groups shown.")

  # Enter in the filter must not save the mapping.
  ignoreEnter: (e) ->
    e.preventDefault() if e.key is 'Enter'

  selected: (select) =>
    id = select.val()
    return null if !id
    known = _.findWhere(@parent.entraGroups || [], id: id)
    { id: id, name: known?.name || select.find('option:selected').data('name') }

  save: (e) =>
    e.preventDefault()
    data =
      admin_group:      @selected(@$('[name=admin_group]'))
      groups:           _.map(@$('.js-group'), (row) =>
        id: $(row).data('id')
        rw: @selected($(row).find('.js-rw'))
        ro: @selected($(row).find('.js-ro'))
      )
    @parent.request('PUT', '/mappings', data, (result) =>
      @parent.state = result
      @render()
      @parent.success('Mapping saved.')
    )

class AccessTab extends App.Controller
  events:
    'click .js-refresh':  'refresh'
    'change .js-section': 'filter'
    'change .js-open':    'filter'

  shown: =>
    @load() if !@data

  refresh: (e) =>
    e.preventDefault()
    @load()

  load: =>
    @html('<p>Loading…</p>')
    @parent.request('GET', '/access', undefined, (data) =>
      @data = data
      @render()
    )

  filter: =>
    @section  = @$('.js-section').val()
    @openOnly = @$('.js-open').prop('checked')
    @render()

  render: =>
    sections = _.map(@data.sections, (section, index) =>
      rows = section.rows
      rows = _.reject(rows, (row) -> row.status is 'matches') if @openOnly
      { index: "#{index}", name: section.name, mapped: section.mapped, total: section.rows.length, rows: rows }
    )
    @html App.view('integration/skit_entra_sync/access')(
      error:     @data.error_message
      all:       sections
      sections:  if @section then _.where(sections, index: @section) else sections
      section:   @section
      openOnly:  @openOnly
      csvUrl:    "#{@apiPath}/integration/skit_entra_sync/access?csv=true"
    )

# Shows the changes first. Only a plan that was shown can be applied.
class SynchronizeTab extends App.Controller
  events:
    'change .js-switch input':        'toggle'
    'change [name=interval_minutes]': 'saveInterval'
    'click .js-check':                'check'
    'click .js-apply':                'confirm'

  constructor: ->
    super
    @render()

  # The mapping or the switch may have been changed on another tab.
  shown: =>
    @result = undefined
    @render()

  render: =>
    # Users who lose something come first.
    users = _.sortBy(@result?.users || [], (user) -> "#{if user.revoked then 0 else 1}#{user.name.toLowerCase()}")
    @html App.view('integration/skit_entra_sync/synchronize')(
      result:    @result
      changed:   _.filter(users, (user) -> user.access_changed || _.contains(user.notices, 'ambiguous_identity'))
      converted: _.filter(users, (user) -> !user.access_changed && !_.isEmpty(user.transitions))
      enabled:   @parent.state.enabled
      intervals: @parent.state.intervals
      interval:  @parent.state.connection.interval_minutes
      intervalLabel: @intervalLabel
      blocked:   @result && _.some(@result.violations, (item) -> !item.approvable)
      summary:   @summary
    )

  intervalLabel: (minutes) ->
    return "#{minutes} minutes" if minutes < 60
    return '1 hour' if minutes is 60
    "#{minutes / 60} hours"

  toggle: (e) =>
    @saveState({ enabled: $(e.currentTarget).prop('checked') }, (data) ->
      if data.enabled then 'Synchronization activated.' else 'Synchronization deactivated. Existing access is kept.'
    )

  saveInterval: (e) =>
    @saveState({ interval_minutes: $(e.currentTarget).val() }, -> 'Interval saved.')

  # Rendering again also restores the shown values if the request has failed.
  saveState: (params, message) =>
    @parent.request('PUT', '/state', params, (data) =>
      @parent.state = data
      @parent.success(message(data))
    , @render)

  summary: (user) ->
    items = []
    for item in user.transitions when item.type isnt 'group'
      loss = item.effect is 'loses'
      items.push { loss: loss, text: "#{if loss then 'loses' else 'gets'} the #{item.name}" }
    for effect, text of { loses: 'less access in', gains: 'more access in' }
      count = _.where(user.transitions, type: 'group', effect: effect).length
      items.push { loss: effect is 'loses', text: "#{text} #{count} #{if count is 1 then 'group' else 'groups'}" } if count
    items.push { loss: false, text: 'no change in access' } if _.isEmpty(items) && !_.isEmpty(user.transitions)
    items

  check: (e) =>
    e.preventDefault()
    done = @parent.busy($(e.currentTarget), 'Checking…')
    @parent.request('POST', '/preview', {}, (result) =>
      @result = result
      @render()
    , done)

  confirm: (e) =>
    e.preventDefault()
    users   = _.filter(@result.users, (user) -> !_.isEmpty(user.transitions))
    revoked = _.where(users, revoked: true)
    new App.ControllerConfirm(
      message:   "Apply the changes now? Users changed: #{users.length}. Users losing access: #{revoked.length}."
      callback:  @apply
      container: @el.closest('.content')
    )

  apply: =>
    done = @parent.busy(@$('.js-apply'), 'Applying…')
    @parent.request('POST', '/sync', { digest: @result.digest }, (run) =>
      @result = undefined
      @render()
      if run.status is 'ok'
        @parent.success("Synchronization finished, #{run.changed_users} users changed.")
      else
        @parent.showError(run.message)
    , done)

class LogTab extends App.Controller
  events:
    'click .js-refresh': 'refresh'
    'change .js-all':    'refresh'

  shown: =>
    @load()

  refresh: (e) =>
    e.preventDefault()
    @all = @$('.js-all').prop('checked')
    @load()

  load: =>
    @parent.request('GET', "/runs?all=#{!!@all}", undefined, (runs) =>
      @html App.view('integration/skit_entra_sync/log')(runs: runs, all: @all, describe: SkitEntraSync.describe)
    )

# Only for log entries written before version 0.0.8.
SkitEntraSync.describe = (change) ->
  add = change.action is 'add'
  switch change.type
    when 'admin' then text = 'Admin role'
    when 'agent' then text = 'Agent role'
    when 'group' then text = "#{change.group}: #{change.level.toUpperCase()}"
    when 'direct' then text = "#{change.group}: direct permission (#{change.access.join(', ')})"
  text += " via #{change.entra_group}" if change.entra_group
  { add: add, text: text }

class State
  @current: ->
    App.Setting.get('skit_entra_sync_integration')

App.Config.set(
  'IntegrationSkitEntraSync'
  {
    name: 'Microsoft Entra ID Sync'
    target: '#system/integration/skit_entra_sync'
    description: 'Assign permissions based on Microsoft Entra ID security groups.'
    controller: SkitEntraSync
    state: State
    permission: ['admin.integration.skit_entra_sync']
  }
  'NavBarIntegrations'
)
