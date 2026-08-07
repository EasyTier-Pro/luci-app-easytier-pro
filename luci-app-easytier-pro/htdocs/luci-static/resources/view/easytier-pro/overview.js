'use strict';
'require view';
'require ui';
'require easytier-pro.api as api';
'require easytier-pro.ui as etui';

function valueOrDash(value) {
	return value == null || value === '' ? '—' : String(value);
}

function networkName(network) {
	return network.name || network.network_name || network.id;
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

function hasHealthyTunnel(summary) {
	return summary && summary.ok !== false && Array.isArray(summary.interfaces) &&
		summary.interfaces.some(function(name) { return Boolean(name); });
}

function replaceView(host, content) {
	if (!host)
		return;
	if (typeof host.replaceChildren === 'function') {
		host.replaceChildren(content);
		return;
	}
	while (host.firstChild)
		host.removeChild(host.firstChild);
	host.appendChild(content);
}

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
	setupTimer: null,
	setupInBackground: false,
	setupPageHost: null,

	renderUnavailable: function() {
		return E('div', { 'class': 'etp-page etp-first-use' }, [
			E('header', { 'class': 'etp-page-header' }, [
				E('p', { 'class': 'etp-eyebrow' }, _('EasyTier Pro')),
				E('h2', _('EasyTier Pro is unavailable')),
				E('p', { 'class': 'etp-lead' }, _('LuCI could not read the EasyTier Pro state from this router. No connection settings were changed.'))
			]),
			E('section', { 'class': 'etp-empty-state' }, [
				E('button', {
					'class': 'btn cbi-button cbi-button-action',
					'click': function() { window.location.reload(); }
				}, _('Try again')),
				E('p', [ E('a', {
					'href': L.url('admin/vpn/easytier-pro/logs')
				}, _('Open Diagnostics if this keeps happening.')) ])
			])
		]);
	},

	renderFirstUse: function() {
		return E('div', { 'class': 'etp-page etp-first-use' }, [
			E('header', { 'class': 'etp-page-header' }, [
				E('p', { 'class': 'etp-eyebrow' }, _('Private networking for this router')),
				E('h2', _('Connect this router to your EasyTier network')),
				E('p', { 'class': 'etp-lead' }, _('Sign in once. EasyTier Pro will prepare this router and guide you to a network.'))
			]),
			E('section', { 'class': 'etp-setup-card' }, [
				E('ol', { 'class': 'etp-setup-steps' }, [
					E('li', [ E('strong', _('Sign in')), E('span', _('Use your EasyTier Console account.')) ]),
					E('li', [ E('strong', _('Prepare')), E('span', _('The required runtime is installed automatically.')) ]),
					E('li', [ E('strong', _('Connect')), E('span', _('Choose the private network for this router.')) ])
				]),
				E('button', {
					'class': 'btn cbi-button cbi-button-positive etp-primary-action',
					'click': ui.createHandlerFn(this, 'handleConsoleLogin')
				}, _('Get started')),
				E('details', { 'class': 'etp-advanced-entry' }, [
					E('summary', _('Advanced setup')),
					E('p', _('Already have a device enrollment token? You can connect without signing in.')),
					E('button', {
						'class': 'btn cbi-button etp-secondary-action',
						'click': ui.createHandlerFn(this, 'handleDirectConnect')
					}, _('Use a device token'))
				])
			])
		]);
	},

	renderWorkspaceSetup: function() {
		return E('div', { 'class': 'etp-page etp-first-use' }, [
			E('header', { 'class': 'etp-page-header' }, [
				E('p', { 'class': 'etp-eyebrow' }, _('Account connected')),
				E('h2', _('Finish setting up this router')),
				E('p', { 'class': 'etp-lead' }, _('Choose where this router belongs. EasyTier Pro will handle the remaining setup.'))
			]),
			E('section', { 'class': 'etp-setup-card' }, [
				E('p', { 'class': 'etp-state-note' }, [
					E('span', { 'class': 'etp-state-dot is-ready', 'aria-hidden': 'true' }),
					_('Signed in to EasyTier Console')
				]),
				E('button', {
					'class': 'btn cbi-button cbi-button-positive etp-primary-action',
					'click': ui.createHandlerFn(this, 'handleWorkspace')
				}, _('Continue setup')),
				E('button', {
					'class': 'btn cbi-button etp-text-action',
					'click': ui.createHandlerFn(this, 'handleLogout')
				}, _('Use a different account'))
			])
		]);
	},

	renderRuntimeSetup: function(download) {
		var running = download.state === 'running';
		var failed = download.state === 'failed';
		var percent = Math.max(0, Math.min(100, Number(download.percent || 0)));
		return E('div', { 'class': 'etp-page etp-first-use' }, [
			E('header', { 'class': 'etp-page-header' }, [
				E('p', { 'class': 'etp-eyebrow' }, _('Router preparation')),
				E('h2', running ? _('Preparing EasyTier') : _('Install EasyTier on this router')),
				E('p', { 'class': 'etp-lead' }, running
					? _('EasyTier Pro is downloading and verifying the connection service. You can keep using LuCI while this finishes.')
					: _('The connection service is required once. EasyTier Pro downloads the correct version and verifies it before installation.'))
			]),
			E('section', { 'class': 'etp-setup-card' }, [
				running ? E('div', { 'class': 'etp-progress-block' }, [
					E('div', { 'class': 'etp-progress-copy' }, [
						E('strong', downloadMessage(download) || _('Preparing the router…')),
						E('span', _('%s%%').format(percent))
					]),
					E('progress', { 'max': '100', 'value': String(percent), 'aria-label': _('Installation progress') })
				]) : '',
				running ? E('p', { 'class': 'etp-state-note' }, [
					E('span', { 'class': 'etp-state-dot is-ready', 'aria-hidden': 'true' }),
					_('Progress updates automatically. You can safely leave this page and come back.')
				]) : '',
				failed ? E('p', { 'class': 'alert-message warning' }, downloadMessage(download) || _('Installation did not finish. Your existing connection settings were kept.')) : '',
				!running ? E('button', {
					'class': 'btn cbi-button cbi-button-positive etp-primary-action',
					'click': ui.createHandlerFn(this, 'handleGuidedInstall')
				}, failed ? _('Try installation again') : _('Install and continue')) : ''
			].filter(Boolean))
		]);
	},

	renderServiceStopped: function() {
		return E('div', { 'class': 'etp-page etp-first-use' }, [
			E('header', { 'class': 'etp-page-header' }, [
				E('p', { 'class': 'etp-eyebrow' }, _('Router prepared')),
				E('h2', _('Ready to connect')),
				E('p', { 'class': 'etp-lead' }, _('EasyTier is installed and this router is linked to your account. Start the connection to continue.'))
			]),
			E('section', { 'class': 'etp-setup-card' }, [
				E('button', {
					'class': 'btn cbi-button cbi-button-positive etp-primary-action',
					'click': ui.createHandlerFn(this, 'handleServiceAction', 'start')
				}, _('Start connection')),
				E('button', {
					'class': 'btn cbi-button etp-text-action',
					'click': ui.createHandlerFn(this, 'handleDisconnect')
				}, _('Remove this router'))
			])
		]);
	},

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
			var messages = {
				start: _('Connection started.'),
				stop: _('Connection paused.'),
				restart: _('Connection restarted.')
			};
			ui.addNotification(null, E('p', messages[action] || _('Connection updated.')), 'info');
			this.reloadSoon();
		}, this)).catch(L.bind(this.notifyError, this));
	},

	handleDownload: function() {
		return api.downloadStart().then(api.requireOk).then(L.bind(function() {
			ui.addNotification(null, E('p', _('The stable runtime update has started in the background.')), 'info');
			this.reloadSoon();
		}, this)).catch(L.bind(this.notifyError, this));
	},

	handleGuidedInstall: function() {
		return this.startGuidedInstall().catch(L.bind(function(error) {
			ui.hideModal();
			this.notifyError(error);
		}, this));
	},

	showGuidedInstallProgress: function(download) {
		var percent = Math.max(0, Math.min(100, Number(download.percent || 0)));
		ui.showModal(_('Preparing this router'), [
			E('p', _('Downloading and verifying EasyTier. No additional input is needed.')),
			E('div', { 'class': 'etp-progress-block' }, [
				E('div', { 'class': 'etp-progress-copy' }, [
					E('strong', downloadMessage(download) || _('Preparing the router…')),
					E('span', _('%s%%').format(percent))
				]),
				E('progress', { 'max': '100', 'value': String(percent), 'aria-label': _('Installation progress') })
			]),
			E('div', { 'class': 'right' }, [
				E('button', {
					'class': 'btn',
					'click': L.bind(function() {
						this.setupInBackground = true;
						ui.hideModal();
					}, this)
				}, _('Continue in background'))
			])
		]);
	},

	resumeGuidedInstallPolling: function(host) {
		this.setupInBackground = true;
		this.setupPageHost = host || this.setupPageHost;
		if (this.setupTimer == null)
			this.scheduleGuidedInstallPoll(750);
	},

	scheduleGuidedInstallPoll: function(delay) {
		this.setupTimer = window.setTimeout(L.bind(function() {
			this.setupTimer = null;
			return this.pollGuidedInstall().catch(L.bind(function(error) {
				ui.showModal(_('Unable to check installation progress'), [
					E('p', error.message || String(error)),
					E('p', _('The installation may still be running. Retry the status check or continue using LuCI.')),
					E('div', { 'class': 'right' }, [
						E('button', {
							'class': 'btn',
							'click': L.bind(function() {
								this.setupInBackground = true;
								ui.hideModal();
								this.resumeGuidedInstallPolling();
							}, this)
						}, _('Continue in background')), ' ',
						E('button', {
							'class': 'btn cbi-button cbi-button-action',
							'click': L.bind(function() {
								this.setupInBackground = false;
								this.showGuidedInstallProgress({ state: 'running', phase: 'queued', percent: 0 });
								this.scheduleGuidedInstallPoll(250);
							}, this)
						}, _('Retry status check'))
					])
				]);
			}, this));
		}, this), delay);
	},

	pollGuidedInstall: function() {
		return api.downloadStatus().then(api.requireOk).then(L.bind(function(download) {
			if (this.setupPageHost)
				replaceView(this.setupPageHost, this.renderRuntimeSetup(download));
			if (download.state === 'completed') {
				this.setupTimer = null;
				this.setupPageHost = null;
				return api.authStatus().then(api.requireOk).then(L.bind(function(auth) {
					if (auth.logged_in)
						return this.continueGuidedNetworkSetup(0);
					ui.hideModal();
					ui.addNotification(null, E('p', _('EasyTier is installed and the connection is starting.')), 'info');
					this.reloadSoon();
				}, this));
			}
			if (download.state === 'failed') {
				this.setupTimer = null;
				this.setupPageHost = null;
				ui.showModal(_('Installation needs attention'), [
					E('p', downloadMessage(download) || _('EasyTier could not be installed. Your account and router settings were kept.')),
					E('div', { 'class': 'right' }, [
						E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Close')), ' ',
						E('button', {
							'class': 'btn cbi-button cbi-button-positive',
							'click': ui.createHandlerFn(this, 'handleGuidedInstall')
						}, _('Try again'))
					])
				]);
				return;
			}
			if (!this.setupInBackground)
				this.showGuidedInstallProgress(download);
			this.scheduleGuidedInstallPoll(1500);
		}, this));
	},

	startGuidedInstall: function() {
		if (this.setupTimer != null)
			window.clearTimeout(this.setupTimer);
		this.setupTimer = null;
		this.setupInBackground = false;
		this.setupPageHost = null;
		ui.showModal(_('Preparing this router'), [
			E('p', { 'class': 'spinning' }, _('Starting the verified EasyTier installation…'))
		]);
		return api.downloadStart().then(L.bind(function(result) {
			if (!result || (result.ok === false && result.error !== 'download_busy'))
				api.requireOk(result);
			this.showGuidedInstallProgress({ state: 'running', phase: 'queued', percent: 1 });
			this.scheduleGuidedInstallPoll(1000);
		}, this));
	},

	showSetupComplete: function(network) {
		ui.hideModal();
		ui.addNotification(null, E('p', _('This router is connecting to %s.').format(networkName(network))), 'info');
		this.reloadSoon();
	},

	handleGuidedNetworkChoice: function(network) {
		ui.showModal(_('Connecting to %s').format(networkName(network)), [
			E('p', { 'class': 'spinning' }, _('Applying the network connection…'))
		]);
		return api.networkJoin(network.id).then(api.requireOk).then(L.bind(function() {
			this.showSetupComplete(network);
		}, this)).catch(L.bind(function(error) {
			ui.hideModal();
			this.notifyError(error);
		}, this));
	},

	continueGuidedNetworkSetup: function(attempt) {
		ui.showModal(_('Finding your networks'), [
			E('p', { 'class': 'spinning' }, _('Waiting for this router to appear in EasyTier Console…'))
		]);
		return api.networkList().then(api.requireOk).then(L.bind(function(data) {
			if (!data.enrolled) {
				if (attempt >= 60) {
					ui.showModal(_('Router registration is taking longer than expected'), [
						E('p', _('The router will keep trying in the background. You can return to this page later.')),
						E('div', { 'class': 'right' }, [
							E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Close')), ' ',
							E('button', {
								'class': 'btn cbi-button cbi-button-action',
								'click': ui.createHandlerFn(this, 'continueGuidedNetworkSetup', 0)
							}, _('Check again'))
						])
					]);
					return;
				}
				this.setupTimer = window.setTimeout(
					L.bind(this.continueGuidedNetworkSetup, this, attempt + 1),
					1500
				);
				return;
			}

			var attached = data.machine && Array.isArray(data.machine.networks) ? data.machine.networks : [];
			if (attached.length > 0) {
				this.showSetupComplete(attached[0]);
				return;
			}

			var networks = Array.isArray(data.networks) ? data.networks : [];
			if (networks.length === 0) {
				ui.showModal(_('Create your first network'), [
					E('p', _('This workspace has no networks yet. Create one in EasyTier Console, then check again.')),
					E('div', { 'class': 'right' }, [
						E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Close')), ' ',
						E('button', {
							'class': 'btn cbi-button cbi-button-action',
							'click': ui.createHandlerFn(this, 'continueGuidedNetworkSetup', 0)
						}, _('Check again'))
					])
				]);
				return;
			}

			if (networks.length === 1)
				return this.handleGuidedNetworkChoice(networks[0]);

			var choices = [ E('p', _('Choose the private network for this router.')) ];
			networks.forEach(L.bind(function(network) {
				choices.push(E('button', {
					'class': 'btn cbi-button cbi-button-action etp-modal-network-choice',
					'click': ui.createHandlerFn(this, 'handleGuidedNetworkChoice', network)
				}, networkName(network)));
			}, this));
			choices.push(E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Choose later'))
			]));
			ui.showModal(_('Choose a network'), choices);
		}, this)).catch(L.bind(function(error) {
			ui.hideModal();
			this.notifyError(error);
		}, this));
	},

	handleNetworkConnect: function(network) {
		return api.networkJoin(network.id).then(api.requireOk).then(L.bind(function() {
			ui.addNotification(null, E('p', _('Connecting this router to %s…').format(networkName(network))), 'info');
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
			if (result.needs_download)
				return this.startGuidedInstall();
			return this.continueGuidedNetworkSetup(0);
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

	renderCheckingConnection: function() {
		return E('div', { 'class': 'etp-page etp-first-use' }, [
			E('header', { 'class': 'etp-page-header' }, [
				E('p', { 'class': 'etp-eyebrow' }, _('Router prepared')),
				E('h2', _('Checking connection')),
				E('p', { 'class': 'etp-lead' }, _('EasyTier Pro is checking the local tunnel and your network assignment before showing the result.'))
			]),
			E('section', { 'class': 'etp-setup-card' }, [
				E('p', { 'class': 'spinning etp-state-note', 'role': 'status' }, _('Reading connection details…'))
			])
		]);
	},

	renderConnectionProblem: function(status, auth, summary) {
		var tunnelInterfaces = summary && Array.isArray(summary.interfaces)
			? summary.interfaces.filter(Boolean).join(', ')
			: '';
		return E('div', { 'class': 'etp-page etp-first-use' }, [
			E('header', { 'class': 'etp-page-header' }, [
				E('p', { 'class': 'etp-eyebrow' }, _('Connection needs attention')),
				E('h2', _('EasyTier is not connected yet')),
				E('p', { 'class': 'etp-lead' }, _('The connection service is running, but this router has no active EasyTier tunnel.'))
			]),
			E('section', { 'class': 'etp-health-card' }, [
				E('div', { 'class': 'etp-connection-state' }, [
					E('span', { 'class': 'etp-state-dot is-warning', 'aria-hidden': 'true' }),
					E('div', [
						E('strong', _('No active EasyTier tunnel was found')),
						E('p', _('Restart the connection first. If it still does not connect, open Diagnostics for the exact error.'))
					])
				]),
				E('div', { 'class': 'etp-primary-actions' }, [
					E('button', {
						'class': 'btn cbi-button cbi-button-positive etp-primary-action',
						'click': ui.createHandlerFn(this, 'handleServiceAction', 'restart')
					}, _('Restart connection')),
					E('button', {
						'class': 'btn cbi-button etp-secondary-action',
						'click': function() { window.location.href = L.url('admin/vpn/easytier-pro/logs'); }
					}, _('Open Diagnostics'))
				])
			]),
			E('details', { 'class': 'etp-technical-details' }, [
				E('summary', _('Technical details and maintenance')),
				E('dl', { 'class': 'etp-detail-list etp-technical-content' }, [
					E('div', [ E('dt', _('Core version')), E('dd', valueOrDash(status.core_version)) ]),
					E('div', [ E('dt', _('Tunnel interface')), E('dd', { 'class': 'etp-mono' }, valueOrDash(tunnelInterfaces)) ]),
					E('div', [ E('dt', _('Console account')), E('dd', auth.logged_in ? _('Signed in') : _('Not signed in')) ])
				])
			])
		]);
	},

	renderConsoleUnavailable: function(status, auth, summary) {
		var tunnelInterfaces = Array.isArray(summary.interfaces) ? summary.interfaces.filter(Boolean).join(', ') : '';
		var visiblePeers = peerCount(summary.peers);
		var peerLabel = visiblePeers === 1 ? _('1 device reachable') : _('%s devices reachable').format(visiblePeers);
		return E('div', { 'class': 'etp-page etp-first-use' }, [
			E('header', { 'class': 'etp-page-header' }, [
				E('p', { 'class': 'etp-eyebrow' }, _('EasyTier Pro')),
				E('h2', _('Connection details unavailable')),
				E('p', { 'class': 'etp-lead' }, _('The local tunnel is active, but EasyTier Console did not answer. Your running tunnel was not changed.'))
			]),
			E('section', { 'class': 'etp-health-card' }, [
				E('div', { 'class': 'etp-connection-state' }, [
					E('span', { 'class': 'etp-state-dot is-ready', 'aria-hidden': 'true' }),
					E('div', [
						E('strong', _('Tunnel is active')),
						E('p', _('Network name and router address will appear after Console responds.'))
					])
				]),
				E('div', { 'class': 'etp-summary-grid' }, [
					E('div', [ E('span', _('Tunnel interface')), E('strong', { 'class': 'etp-mono' }, valueOrDash(tunnelInterfaces)) ]),
					E('div', [ E('span', _('Reachability')), E('strong', peerLabel) ])
				]),
				E('div', { 'class': 'etp-primary-actions' }, [
					E('button', {
						'class': 'btn cbi-button cbi-button-action',
						'click': function() { window.location.reload(); }
					}, _('Try Console again')),
					E('button', {
						'class': 'btn cbi-button etp-secondary-action',
						'click': function() { window.location.href = L.url('admin/vpn/easytier-pro/logs'); }
					}, _('Open Diagnostics')),
					E('button', {
						'class': 'btn cbi-button cbi-button-negative',
						'click': ui.createHandlerFn(this, 'handleServiceAction', 'stop')
					}, _('Pause connection'))
				])
			])
		]);
	},

	renderRunningState: function(status, auth, download, summary, networkData) {
		if (!networkData || networkData.ok === false)
			return hasHealthyTunnel(summary)
				? this.renderConsoleUnavailable(status, auth, summary)
				: this.renderConnectionProblem(status, auth, summary);

		var attached = networkData.machine && Array.isArray(networkData.machine.networks)
			? networkData.machine.networks
			: [];
		if (!networkData.enrolled || attached.length === 0)
			return this.renderNetworkSetup(networkData);
		if (!hasHealthyTunnel(summary))
			return this.renderConnectionProblem(status, auth, summary);
		return this.renderConnected(status, auth, download, summary, networkData);
	},

	loadRunningState: function(host, status, auth, download, summary) {
		return Promise.resolve().then(function() {
			return api.networkList();
		}).then(L.bind(function(networkData) {
			replaceView(host, this.renderRunningState(status, auth, download, summary, networkData));
		}, this)).catch(L.bind(function() {
			replaceView(host, this.renderRunningState(status, auth, download, summary, { ok: false }));
		}, this));
	},

	renderNetworkSetup: function(data) {
		if (!data || data.ok === false || !data.enrolled) {
			return E('div', { 'class': 'etp-page etp-first-use' }, [
				E('header', { 'class': 'etp-page-header' }, [
					E('p', { 'class': 'etp-eyebrow' }, _('Connection started')),
					E('h2', _('Finishing router registration')),
					E('p', { 'class': 'etp-lead' }, _('EasyTier Console is registering this router. This normally takes less than a minute.'))
				]),
				E('section', { 'class': 'etp-setup-card' }, [
					E('p', { 'class': 'spinning etp-state-note' }, _('Waiting for the router to appear…')),
					E('button', {
						'class': 'btn cbi-button etp-secondary-action',
						'click': function() { window.location.reload(); }
					}, _('Check again'))
				])
			]);
		}

		var networks = Array.isArray(data.networks) ? data.networks : [];
		if (networks.length === 0) {
			return E('div', { 'class': 'etp-page etp-first-use' }, [
				E('header', { 'class': 'etp-page-header' }, [
					E('p', { 'class': 'etp-eyebrow' }, _('Router prepared')),
					E('h2', _('Create your first network')),
					E('p', { 'class': 'etp-lead' }, _('This workspace has no networks yet. Create one in EasyTier Console, then return here.'))
				]),
				E('button', {
					'class': 'btn cbi-button etp-secondary-action',
					'click': function() { window.location.reload(); }
				}, _('Check again'))
			]);
		}

		return E('div', { 'class': 'etp-page etp-first-use' }, [
			E('header', { 'class': 'etp-page-header' }, [
				E('p', { 'class': 'etp-eyebrow' }, _('Last step')),
				E('h2', _('Choose a network')),
				E('p', { 'class': 'etp-lead' }, networks.length === 1
					? _('Connect this router to the available private network.')
					: _('Choose which private network this router should use.'))
			]),
			E('section', { 'class': 'etp-network-choices' }, networks.map(L.bind(function(network, index) {
				return E('article', { 'class': 'etp-network-choice' }, [
					E('div', [
						E('strong', networkName(network)),
						network.ipv4_cidr ? E('span', network.ipv4_cidr) : ''
					].filter(Boolean)),
					E('button', {
						'class': 'btn cbi-button cbi-button-positive' + (networks.length === 1 && index === 0 ? ' etp-primary-action' : ''),
						'click': ui.createHandlerFn(this, 'handleNetworkConnect', network)
					}, _('Connect to %s').format(networkName(network)))
				]);
			}, this)))
		]);
	},

	renderConnected: function(status, auth, download, summary, networkData) {
		if (!hasHealthyTunnel(summary))
			return this.renderConnectionProblem(status, auth, summary);
		var attached = networkData.machine && Array.isArray(networkData.machine.networks) ? networkData.machine.networks : [];
		var membership = attached.length ? attached[0] : {};
		var catalog = Array.isArray(networkData.networks) ? networkData.networks : [];
		var network = membership;
		for (var i = 0; i < catalog.length; i++) {
			if (catalog[i].id === membership.id) {
				network = catalog[i];
				break;
			}
		}
		var activeName = networkName(membership) || networkName(network) || _('Private network');
		if ((!membership.name && !membership.network_name) && networkName(network))
			activeName = networkName(network);
		var routerAddress = membership.node_ipv4 || membership.ipv4_addr || membership.virtual_ip || '—';
		var tunnelInterfaces = Array.isArray(summary.interfaces) ? summary.interfaces.filter(Boolean).join(', ') : '';
		var visiblePeers = peerCount(summary.peers);
		var peerLabel = visiblePeers === 1 ? _('1 device reachable') : _('%s devices reachable').format(visiblePeers);
		var updating = download.state === 'running';

		return E('div', { 'class': 'etp-page etp-connected' }, [
			E('header', { 'class': 'etp-page-header' }, [
				E('p', { 'class': 'etp-eyebrow' }, _('EasyTier Pro')),
				E('h2', _('Connected')),
				E('p', { 'class': 'etp-lead' }, _('This router is connected to %s.').format(activeName))
			]),
			E('section', { 'class': 'etp-connection-card' }, [
				E('div', { 'class': 'etp-connection-state' }, [
					E('span', { 'class': 'etp-state-dot is-connected', 'aria-hidden': 'true' }),
					E('strong', _('Connection is working'))
				]),
				E('div', { 'class': 'etp-summary-grid' }, [
					E('div', [ E('span', _('Network')), E('strong', activeName) ]),
					E('div', [ E('span', _('Router address')), E('strong', { 'class': 'etp-mono' }, routerAddress) ]),
					E('div', [ E('span', _('Reachability')), E('strong', peerLabel) ])
				]),
				E('div', { 'class': 'etp-primary-actions' }, [
					E('button', {
						'class': 'btn cbi-button cbi-button-negative',
						'click': ui.createHandlerFn(this, 'handleServiceAction', 'stop')
					}, _('Pause connection')),
					E('button', {
						'class': 'btn cbi-button etp-secondary-action',
						'click': function() { window.location.href = L.url('admin/vpn/easytier-pro/networks'); }
					}, _('Change network'))
				])
			]),
			updating ? E('section', { 'class': 'etp-update-banner' }, [
				E('strong', downloadMessage(download) || _('Updating EasyTier…')),
				E('progress', { 'max': '100', 'value': String(Number(download.percent || 0)), 'aria-label': _('Update progress') })
			]) : '',
			E('details', { 'class': 'etp-technical-details' }, [
				E('summary', _('Technical details and maintenance')),
				E('div', { 'class': 'etp-technical-content' }, [
					E('dl', { 'class': 'etp-detail-list' }, [
						E('div', [ E('dt', _('Core version')), E('dd', valueOrDash(status.core_version)) ]),
						E('div', [ E('dt', _('Machine ID')), E('dd', { 'class': 'etp-mono' }, valueOrDash(status.machine_id)) ]),
						E('div', [ E('dt', _('Tunnel interface')), E('dd', { 'class': 'etp-mono' }, valueOrDash(tunnelInterfaces)) ]),
						E('div', [ E('dt', _('Console account')), E('dd', auth.logged_in ? _('Signed in') : _('Not signed in')) ])
					]),
					E('div', { 'class': 'etp-maintenance-actions' }, [
						E('button', {
							'class': 'btn cbi-button cbi-button-action',
							'click': ui.createHandlerFn(this, 'handleServiceAction', 'restart')
						}, _('Restart connection')),
						E('button', {
							'class': 'btn cbi-button cbi-button-action',
							'disabled': updating ? '' : null,
							'click': ui.createHandlerFn(this, 'handleDownload')
						}, _('Update EasyTier')),
						auth.logged_in ? E('button', {
							'class': 'btn cbi-button',
							'click': ui.createHandlerFn(this, 'handleWorkspace')
						}, _('Change workspace')) : '',
						E('button', {
							'class': 'btn cbi-button cbi-button-negative',
							'click': ui.createHandlerFn(this, 'handleDisconnect')
						}, _('Remove this router'))
					].filter(Boolean))
				])
			])
		].filter(Boolean));
	},

	render: function(data) {
		etui.ensureStyles();
		var status = data[0] || {}, auth = data[1] || {}, download = data[2] || {}, summary = data[3] || {};
		if (status.ok === false || auth.ok === false)
			return this.renderUnavailable();
		if (!auth.logged_in && !status.token_present)
			return this.renderFirstUse();
		if (auth.logged_in && !status.token_present)
			return this.renderWorkspaceSetup();
		if (status.token_present && !status.core_installed) {
			var runtimeView = this.renderRuntimeSetup(download);
			if (download.state !== 'running')
				return runtimeView;
			var runtimeHost = E('div', { 'class': 'etp-state-host' }, [ runtimeView ]);
			this.resumeGuidedInstallPolling(runtimeHost);
			return runtimeHost;
		}
		if (status.token_present && status.core_installed && !status.running)
			return this.renderServiceStopped();
		if (auth.logged_in && status.running) {
			var runningHost = E('div', { 'class': 'etp-state-host' }, [ this.renderCheckingConnection() ]);
			this.loadRunningState(runningHost, status, auth, download, summary);
			return runningHost;
		}
		if (!hasHealthyTunnel(summary))
			return this.renderConnectionProblem(status, auth, summary);
		return this.renderConnected(status, auth, download, summary, {
			ok: true,
			enrolled: true,
			machine: { networks: [] },
			networks: []
		});
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
