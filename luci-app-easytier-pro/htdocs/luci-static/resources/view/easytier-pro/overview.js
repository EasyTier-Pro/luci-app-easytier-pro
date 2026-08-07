'use strict';
'require view';
'require ui';
'require easytier-pro.api as api';

function yesNo(value) {
	return value ? _('Yes') : _('No');
}

function stateLabel(running) {
	return E('span', { 'class': running ? 'label success' : 'label warning' }, running ? _('Running') : _('Stopped'));
}

function valueOrDash(value) {
	return value == null || value === '' ? '—' : String(value);
}

function unwrapNode(value) {
	if (Array.isArray(value))
		value = value.length ? value[0] : null;
	return value && value.result ? value.result : value;
}

function nodeResults(value) {
	if (!Array.isArray(value))
		return value ? [ unwrapNode(value) ] : [];
	return value.map(function(item) { return item && item.result ? item.result : item; }).filter(Boolean);
}

function peerCount(value) {
	if (!Array.isArray(value)) {
		if (value && Array.isArray(value.result))
			return value.result.length;
		return value && typeof value === 'object' ? Object.keys(value).length : 0;
	}
	return value.reduce(function(total, item) {
		return total + (item && Array.isArray(item.result) ? item.result.length : 1);
	}, 0);
}

var downloadStates = {
	idle: _('Idle'),
	running: _('Running'),
	completed: _('Completed'),
	failed: _('Failed')
};

var downloadPhases = {
	queued: _('Waiting to start.'),
	release: _('Reading the stable release channel.'),
	metadata: _('Verifying release metadata.'),
	architecture: _('Checking the CPU architecture.'),
	storage: _('Checking available storage.'),
	download: _('Downloading the runtime archive.'),
	verify: _('Verifying the runtime archive.'),
	extract: _('Extracting the runtime binaries.'),
	validate: _('Validating the runtime binaries.'),
	install: _('Installing the runtime binaries.'),
	restart: _('Verifying the updated service.'),
	done: _('Runtime installed successfully.')
};

function downloadMessage(download) {
	var message = downloadPhases[download.phase] || '';
	return download.state === 'failed' && message ? _('Update failed: %s').format(message) : message;
}

return view.extend({
	authTimer: null,

	load: function() {
		return Promise.all([
			L.resolveDefault(api.status(), { ok: false }),
			L.resolveDefault(api.authStatus(), { ok: false }),
			L.resolveDefault(api.downloadStatus(), { state: 'idle', percent: 0 }),
			L.resolveDefault(api.localSummary(), { ok: false })
		]);
	},

	notifyError: function(error) {
		ui.addNotification(null, E('p', error.message || String(error)), 'error');
	},

	reloadSoon: function() {
		window.setTimeout(function() { window.location.reload(); }, 600);
	},

	handleServiceAction: function(action) {
		return api.serviceAction(action).then(api.requireOk).then(L.bind(function() {
			ui.addNotification(null, E('p', _('Service action completed.')), 'info');
			this.reloadSoon();
		}, this)).catch(L.bind(this.notifyError, this));
	},

	handleDownload: function() {
		return api.downloadStart().then(api.requireOk).then(L.bind(function() {
			ui.addNotification(null, E('p', _('The stable runtime update has started in the background.')), 'info');
			this.reloadSoon();
		}, this)).catch(L.bind(this.notifyError, this));
	},

	closeAuthModal: function() {
		if (this.authTimer != null) {
			window.clearTimeout(this.authTimer);
			this.authTimer = null;
		}
		ui.hideModal();
	},

	activateWorkspace: function(workspace) {
		ui.showModal(_('Preparing this router'), [
			E('p', { 'class': 'spinning' }, _('Creating a single-use, pre-approved enrollment key for %s…').format(workspace.name || workspace.id))
		]);
		return api.workspaceActivate(workspace.id).then(api.requireOk).then(L.bind(function(result) {
			ui.hideModal();
			if (result.needs_download)
				ui.addNotification(null, E('p', _('The router is enrolled. Install the EasyTier runtime to start it.')), 'info');
			else
				ui.addNotification(null, E('p', _('The router is enrolled and EasyTier Pro is starting.')), 'info');
			this.reloadSoon();
		}, this)).catch(L.bind(function(error) {
			ui.hideModal();
			this.notifyError(error);
		}, this));
	},

	chooseWorkspace: function(account) {
		var tenants = account && Array.isArray(account.tenants) ? account.tenants : [];
		if (tenants.length === 0) {
			this.closeAuthModal();
			this.notifyError(new Error(_('This account has no available workspaces.')));
			return;
		}
		if (tenants.length === 1) {
			this.activateWorkspace(tenants[0]);
			return;
		}

		var items = [ E('p', _('Choose the workspace that should own this router.')) ];
		tenants.forEach(L.bind(function(tenant) {
			items.push(E('p', [
				E('button', {
					'class': 'btn cbi-button cbi-button-action',
					'click': L.bind(function() { return this.activateWorkspace(tenant); }, this)
				}, tenant.name || tenant.id),
				' ', E('small', tenant.role || '')
			]));
		}, this));
		items.push(E('div', { 'class': 'right' }, E('button', {
			'class': 'btn',
			'click': L.bind(this.closeAuthModal, this)
		}, _('Cancel'))));
		ui.showModal(_('Select Console workspace'), items);
	},

	pollAuthorization: function() {
		return api.authPoll().then(api.requireOk).then(L.bind(function(result) {
			if (result.authenticated) {
				this.authTimer = null;
				this.chooseWorkspace(result.account);
				return;
			}
			var delay = Math.max(3, Number(result.retry_after || 5));
			this.authTimer = window.setTimeout(L.bind(this.pollAuthorization, this), delay * 1000);
		}, this)).catch(L.bind(function(error) {
			this.authTimer = null;
			this.closeAuthModal();
			this.notifyError(error);
		}, this));
	},

	handleConsoleLogin: function() {
		ui.showModal(_('Sign in to EasyTier Console'), [ E('p', { 'class': 'spinning' }, _('Requesting a device code…')) ]);
		return api.authStart().then(api.requireOk).then(L.bind(function(result) {
			var target = result.verification_uri_complete || result.verification_uri;
			ui.showModal(_('Sign in to EasyTier Console'), [
				E('p', _('Open the authorization page and enter this code:')),
				E('p', { 'style': 'font-size:1.8em;font-weight:600;letter-spacing:.08em' }, result.user_code),
				E('p', [ E('a', { 'href': target, 'target': '_blank', 'rel': 'noreferrer noopener' }, result.verification_uri) ]),
				E('p', _('This router polls Console directly. OAuth tokens are never returned to the browser.')),
				E('div', { 'class': 'right' }, [
					E('button', { 'class': 'btn', 'click': L.bind(this.closeAuthModal, this) }, _('Cancel')), ' ',
					E('button', {
						'class': 'btn cbi-button cbi-button-positive',
						'click': function() { window.open(target, '_blank', 'noopener'); }
					}, _('Open authorization page'))
				])
			]);
			this.authTimer = window.setTimeout(L.bind(this.pollAuthorization, this), Math.max(3, Number(result.interval || 5)) * 1000);
		}, this)).catch(L.bind(function(error) {
			ui.hideModal();
			this.notifyError(error);
		}, this));
	},

	handleWorkspace: function() {
		return api.authMe().then(api.requireOk).then(L.bind(function(result) {
			this.chooseWorkspace(result.account);
		}, this)).catch(L.bind(this.notifyError, this));
	},

	handleLogout: function() {
		return api.authLogout().then(api.requireOk).then(L.bind(function() {
			ui.addNotification(null, E('p', _('Console session cleared. The running tunnel was not changed.')), 'info');
			this.reloadSoon();
		}, this)).catch(L.bind(this.notifyError, this));
	},

	handleDirectConnect: function() {
		var tokenInput = E('input', { 'class': 'cbi-input-password', 'type': 'password', 'autocomplete': 'off', 'style': 'width:100%' });
		var serverInput = E('input', { 'class': 'cbi-input-text', 'type': 'text', 'placeholder': _('Optional; loaded from Console when empty'), 'style': 'width:100%' });
		ui.showModal(_('Connect with device token'), [
			E('p', _('Paste a device enrollment token. It is written to a root-only file and is never stored in UCI.')),
			E('label', [ _('Device token'), E('br'), tokenInput ]),
			E('p', [ E('label', [ _('Configuration server'), E('br'), serverInput ]) ]),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Cancel')), ' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-positive',
					'click': L.bind(function() {
						return api.connectToken(tokenInput.value, serverInput.value.trim()).then(api.requireOk).then(L.bind(function(result) {
							ui.hideModal();
							if (result.needs_download)
								ui.addNotification(null, E('p', _('Token saved. Install the runtime before starting EasyTier Pro.')), 'info');
							this.reloadSoon();
						}, this)).catch(L.bind(this.notifyError, this));
					}, this)
				}, _('Connect'))
			])
		]);
	},

	handleDisconnect: function() {
		ui.showModal(_('Disconnect this router?'), [
			E('p', _('The service will stop and its device token will be deleted. Your Console sign-in will remain available.')),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Cancel')), ' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-negative important',
					'click': L.bind(function() {
						return api.disconnect().then(api.requireOk).then(L.bind(function() { ui.hideModal(); this.reloadSoon(); }, this)).catch(L.bind(this.notifyError, this));
					}, this)
				}, _('Disconnect'))
			])
		]);
	},

	render: function(data) {
		var status = data[0] || {}, auth = data[1] || {}, download = data[2] || {}, summary = data[3] || {};
		var nodes = nodeResults(summary.node);
		var tunnelInterfaces = Array.isArray(summary.interfaces)
			? summary.interfaces.filter(Boolean).join(', ')
			: nodes.map(function(node) { return node.dev_name; }).filter(Boolean).join(', ');
		var visiblePeers = peerCount(summary.peers);
		var updateMessage = downloadMessage(download);
		var serviceButtons = [];

		serviceButtons.push(E('button', {
			'class': 'btn cbi-button ' + (status.running ? 'cbi-button-negative' : 'cbi-button-positive'),
			'click': ui.createHandlerFn(this, 'handleServiceAction', status.running ? 'stop' : 'start')
		}, status.running ? _('Stop') : _('Start')));
		if (status.running)
			serviceButtons.push(' ', E('button', { 'class': 'btn cbi-button cbi-button-action', 'click': ui.createHandlerFn(this, 'handleServiceAction', 'restart') }, _('Restart')));

		var authButtons = auth.logged_in ? [
			E('button', { 'class': 'btn cbi-button cbi-button-action', 'click': ui.createHandlerFn(this, 'handleWorkspace') }, _('Select workspace')), ' ',
			E('button', { 'class': 'btn', 'click': ui.createHandlerFn(this, 'handleLogout') }, _('Sign out of Console'))
		] : [
			E('button', { 'class': 'btn cbi-button cbi-button-positive', 'click': ui.createHandlerFn(this, 'handleConsoleLogin') }, _('Sign in with Console'))
		];

		return E([
			E('h2', _('EasyTier Pro')),
			E('p', _('A router-native client for EasyTier Pro. Runtime secrets stay outside UCI and the browser.')),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', _('Service')),
				E('table', { 'class': 'table' }, [
					E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td left', 'width': '35%' }, _('State')), E('td', { 'class': 'td left' }, stateLabel(status.running)) ]),
					E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td left' }, _('Core version')), E('td', { 'class': 'td left' }, valueOrDash(status.core_version)) ]),
					E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td left' }, _('Machine ID')), E('td', { 'class': 'td left' }, valueOrDash(status.machine_id)) ]),
					E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td left' }, _('Tunnel interface')), E('td', { 'class': 'td left' }, valueOrDash(tunnelInterfaces)) ]),
					E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td left' }, _('Peers visible locally')), E('td', { 'class': 'td left' }, String(visiblePeers)) ])
				]),
				E('p', serviceButtons),
				!status.core_installed ? E('p', { 'class': 'alert-message warning' }, _('The EasyTier runtime is not installed yet.')) : ''
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', _('Console management')),
				E('p', [ _('Signed in: '), E('strong', yesNo(auth.logged_in)), auth.workspace_id ? ' · ' + _('Workspace: %s').format(auth.workspace_id) : '' ]),
				E('p', authButtons),
				E('p', [ E('button', { 'class': 'btn cbi-button cbi-button-action', 'click': ui.createHandlerFn(this, 'handleDirectConnect') }, _('Use device token instead')) ])
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', _('Runtime update')),
				E('p', _('State: %s · Progress: %s%%').format(downloadStates[download.state] || downloadStates.idle, Number(download.percent || 0))),
				updateMessage ? E('p', updateMessage) : '',
				E('button', { 'class': 'btn cbi-button cbi-button-action', 'disabled': download.state === 'running' ? '' : null, 'click': ui.createHandlerFn(this, 'handleDownload') }, _('Install latest stable runtime'))
			]),
			status.token_present ? E('div', { 'class': 'cbi-section' }, [
				E('h3', _('Local connection')),
				E('p', _('Disconnecting deletes only this router’s device token. Console sign-in is independent.')),
				E('button', { 'class': 'btn cbi-button cbi-button-negative', 'click': ui.createHandlerFn(this, 'handleDisconnect') }, _('Disconnect router'))
			]) : ''
		].filter(Boolean));
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
