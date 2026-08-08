'use strict';
'require view';
'require ui';
'require easytier-pro.api as api';

function valueOrDash(value) {
	return value == null || value === '' ? '—' : String(value);
}

function textChildren(value) {
	return [ value == null ? '' : String(value) ];
}

function detailRow(label, value) {
	return E('tr', { 'class': 'tr' }, [
		E('td', { 'class': 'td' }, label),
		E('td', { 'class': 'td' }, value)
	]);
}

function networkName(network) {
	return network.name || network.network_name || network.id;
}

function enrollmentKeyName(key) {
	var name = key && (key.display_name || key.key_code || key.id);
	if (key && key.key_code && key.key_code !== name)
		return _('%s · %s').format(name, key.key_code);
	return name || _('Unnamed key');
}

function enrollmentKeyUsage(key) {
	var count = Math.max(0, Number(key && key.used_count || 0));
	return _('Used %s times').format(count);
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
	connectionChangeTimer: null,
	connectionChangeInBackground: false,
	connectionChangePageHost: null,
	connectionChangeStatusWarning: false,
	networkActionTimer: null,
	setupInBackground: false,
	setupPageHost: null,

	renderUnavailable: function() {
		return E('div', { 'class': 'cbi-map' }, [
			E('div', { 'class': 'cbi-section' }, [
				E('p', { 'class': 'cbi-section-descr' }, _('EasyTier Pro')),
				E('h2', _('EasyTier Pro is unavailable')),
				E('p', { 'class': 'cbi-map-descr' }, _('LuCI could not read the EasyTier Pro state from this router. No connection settings were changed.'))
			]),
			E('section', { 'class': 'cbi-section' }, [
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
		return E('div', { 'class': 'cbi-map' }, [
			E('div', { 'class': 'cbi-section' }, [
				E('p', { 'class': 'cbi-section-descr' }, _('Private networking for this router')),
				E('h2', _('Connect this router to your EasyTier network')),
				E('p', { 'class': 'cbi-map-descr' }, _('Sign in once. EasyTier Pro will prepare this router and guide you to a network.'))
			]),
			E('section', { 'class': 'cbi-section' }, [
				E('ol', [
					E('li', [ E('strong', _('Sign in')), E('br'), _('Use your EasyTier Console account.') ]),
					E('li', [ E('strong', _('Prepare')), E('br'), _('The required runtime is installed automatically.') ]),
					E('li', [ E('strong', _('Connect')), E('br'), _('Choose the private network for this router.') ])
				]),
				E('button', {
					'class': 'btn cbi-button cbi-button-positive',
					'click': ui.createHandlerFn(this, 'handleConsoleLogin')
				}, _('Get started')),
				E('details', { 'class': 'cbi-section' }, [
					E('summary', _('Advanced setup')),
					E('p', _('Already have a device enrollment token? You can connect without signing in.')),
					E('button', {
						'class': 'btn cbi-button',
						'click': ui.createHandlerFn(this, 'handleDirectConnect')
					}, _('Use a device token'))
				])
			])
		]);
	},

	renderWorkspaceSetup: function() {
		return E('div', { 'class': 'cbi-map' }, [
			E('div', { 'class': 'cbi-section' }, [
				E('p', { 'class': 'cbi-section-descr' }, _('Account connected')),
				E('h2', _('Finish setting up this router')),
				E('p', { 'class': 'cbi-map-descr' }, _('Choose where this router belongs. EasyTier Pro will handle the remaining setup.'))
			]),
			E('section', { 'class': 'cbi-section' }, [
				E('p', { 'class': 'alert-message notice' }, [
					_('Signed in to EasyTier Console')
				]),
				E('button', {
					'class': 'btn cbi-button cbi-button-positive',
					'click': ui.createHandlerFn(this, 'handleWorkspace')
				}, _('Continue setup')),
				E('button', {
					'class': 'btn cbi-button',
					'click': ui.createHandlerFn(this, 'handleLogout')
				}, _('Use a different account'))
			])
		]);
	},

	renderRuntimeSetup: function(download) {
		var running = download.state === 'running';
		var failed = download.state === 'failed';
		var percent = Math.max(0, Math.min(100, Number(download.percent || 0)));
		return E('div', { 'class': 'cbi-map' }, [
			E('div', { 'class': 'cbi-section' }, [
				E('p', { 'class': 'cbi-section-descr' }, _('Router preparation')),
				E('h2', running ? _('Preparing EasyTier') : _('Install EasyTier on this router')),
				E('p', { 'class': 'cbi-map-descr' }, running
					? _('EasyTier Pro is downloading and verifying the connection service. You can keep using LuCI while this finishes.')
					: _('The connection service is required once. EasyTier Pro downloads the correct version and verifies it before installation.'))
			]),
			E('section', { 'class': 'cbi-section' }, [
				running ? E('div', { 'class': 'cbi-section-node' }, [
					E('div', { 'class': 'cbi-value' }, [
						E('strong', downloadMessage(download) || _('Preparing the router…')),
						E('span', _('%s%%').format(percent))
					]),
					E('progress', { 'max': '100', 'value': String(percent), 'aria-label': _('Installation progress') })
				]) : '',
				running ? E('p', { 'class': 'alert-message notice' }, [
					_('Progress updates automatically. You can safely leave this page and come back.')
				]) : '',
				failed ? E('p', { 'class': 'alert-message warning' }, downloadMessage(download) || _('Installation did not finish. Your existing connection settings were kept.')) : '',
				!running ? E('button', {
					'class': 'btn cbi-button cbi-button-positive',
					'click': ui.createHandlerFn(this, 'handleGuidedInstall')
				}, failed ? _('Try installation again') : _('Install and continue')) : ''
			].filter(Boolean))
		]);
	},

	renderServiceStopped: function() {
		return E('div', { 'class': 'cbi-map' }, [
			E('div', { 'class': 'cbi-section' }, [
				E('p', { 'class': 'cbi-section-descr' }, _('Router prepared')),
				E('h2', _('Ready to connect')),
				E('p', { 'class': 'cbi-map-descr' }, _('EasyTier is installed and this router is linked to your account. Start the connection to continue.'))
			]),
			E('section', { 'class': 'cbi-section' }, [
				E('button', {
					'class': 'btn cbi-button cbi-button-positive',
					'click': ui.createHandlerFn(this, 'handleServiceAction', 'start')
				}, _('Start connection')),
				E('button', {
					'class': 'btn cbi-button',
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
			L.resolveDefault(api.localSummary(), { ok: false }),
			L.resolveDefault(api.connectionChangeStatus(''), { ok: true, state: 'idle' })
		]);
	},

	notifyError: function(error) {
		ui.addNotification(null, E('p', textChildren(error.message || String(error))), 'error');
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
			E('div', { 'class': 'cbi-section-node' }, [
				E('div', { 'class': 'cbi-value' }, [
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
					E('p', textChildren(error.message || String(error))),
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
					if (auth.logged_in && !this.setupInBackground)
						return this.continueGuidedNetworkSetup(0);
					if (!this.setupInBackground)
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

	startGuidedInstall: function(inBackground, host) {
		var initial = { state: 'running', phase: 'queued', percent: 1 };
		if (this.setupTimer != null)
			window.clearTimeout(this.setupTimer);
		this.setupTimer = null;
		this.setupInBackground = inBackground === true;
		this.setupPageHost = host || null;
		if (this.setupPageHost)
			replaceView(this.setupPageHost, this.renderRuntimeSetup(initial));
		else if (!this.setupInBackground)
			ui.showModal(_('Preparing this router'), [
				E('p', { 'class': 'spinning' }, _('Starting the verified EasyTier installation…'))
			]);
		return api.downloadStart().then(L.bind(function(result) {
			if (!result || (result.ok === false && result.error !== 'download_busy'))
				api.requireOk(result);
			if (this.setupPageHost)
				replaceView(this.setupPageHost, this.renderRuntimeSetup(initial));
			else if (!this.setupInBackground)
				this.showGuidedInstallProgress(initial);
			this.scheduleGuidedInstallPoll(1000);
		}, this));
	},

	showSetupComplete: function(network) {
		ui.hideModal();
		ui.addNotification(null, E('p', textChildren(_('This router is connecting to %s.').format(networkName(network)))), 'info');
		this.reloadSoon();
	},

	handleGuidedNetworkChoice: function(network) {
		return this.runNetworkAction(network, true);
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
					'class': 'btn cbi-button cbi-button-action',
					'click': ui.createHandlerFn(this, 'handleGuidedNetworkChoice', network)
				}, textChildren(networkName(network))));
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

	pollNetworkMembership: function(network, joined, attempt) {
		return api.networkList().then(api.requireOk).then(L.bind(function(data) {
			var attached = data.machine && Array.isArray(data.machine.networks) ? data.machine.networks : [];
			var membershipFound = attached.some(function(item) { return item.id === network.id; });
			if (membershipFound === joined) {
				this.networkActionTimer = null;
				ui.hideModal();
				ui.addNotification(null, E('p', textChildren(joined
					? _('This router joined %s.').format(networkName(network))
					: _('This router left %s.').format(networkName(network)))), 'info');
				window.location.reload();
				return;
			}
			if (attempt >= 60) {
				this.networkActionTimer = null;
				ui.hideModal();
				this.notifyError(new Error(_('Console is still applying the network change. Check again in a moment.')));
				return;
			}
			this.networkActionTimer = window.setTimeout(
				L.bind(this.pollNetworkMembership, this, network, joined, attempt + 1),
				1000
			);
		}, this)).catch(L.bind(function(error) {
			this.networkActionTimer = null;
			ui.hideModal();
			this.notifyError(error);
		}, this));
	},

	runNetworkAction: function(network, joined) {
		if (this.networkActionTimer != null)
			window.clearTimeout(this.networkActionTimer);
		this.networkActionTimer = null;
		ui.showModal(textChildren(joined
			? _('Joining %s').format(networkName(network))
			: _('Leaving %s').format(networkName(network))), [
			E('p', { 'class': 'spinning' }, joined
				? _('Waiting for Console to add this router…')
				: _('Waiting for Console to remove this router…'))
		]);
		var request = joined ? api.networkJoin(network.id) : api.networkLeave(network.id);
		return request.then(api.requireOk).then(L.bind(function() {
			return this.pollNetworkMembership(network, joined, 0);
		}, this)).catch(L.bind(function(error) {
			ui.hideModal();
			this.notifyError(error);
		}, this));
	},

	handleNetworkConnect: function(network) {
		return this.runNetworkAction(network, true);
	},

	handleNetworkLeave: function(network) {
		ui.showModal(textChildren(_('Leave %s?').format(networkName(network))), [
			E('p', _('This router will leave this network. Other network connections will not be changed.')),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Cancel')), ' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-negative important',
					'click': L.bind(function() {
						return this.runNetworkAction(network, false);
					}, this)
				}, textChildren(_('Leave %s').format(networkName(network))))
			])
		]);
	},

	closeAuthModal: function() {
		if (this.authTimer != null) {
			window.clearTimeout(this.authTimer);
			this.authTimer = null;
		}
		ui.hideModal();
	},

	connectionChangeMessage: function(change) {
		var messages = {
			queued: _('Starting secure router setup…'),
			console: _('Checking your Console account and enrollment key…'),
			release: _('Reading the EasyTier connection settings…'),
			service: _('Starting EasyTier Pro and checking the connection…'),
			complete: _('Router setup completed.')
		};
		return messages[change && change.phase] || messages.queued;
	},

	renderConnectionChangeProgress: function(change) {
		return E('div', { 'class': 'cbi-map' }, [
			E('div', { 'class': 'cbi-section' }, [
				E('p', { 'class': 'cbi-section-descr' }, _('Router setup')),
				E('h2', _('Preparing this router')),
				E('p', { 'class': 'cbi-map-descr' }, _('EasyTier Pro is completing setup in the background.'))
			]),
			E('section', { 'class': 'cbi-section' }, [
				E('p', {
					'id': 'easytier-pro-connection-change-progress',
					'class': 'spinning alert-message notice',
					'role': 'status'
				}, textChildren(this.connectionChangeMessage(change))),
				E('p', _('You can safely leave this page and come back. Setup will continue on the router.'))
			])
		]);
	},

	renderConnectionChangeFailure: function(change) {
		var error = this.connectionChangeError(change);
		return E('div', { 'class': 'cbi-map' }, [
			E('div', { 'class': 'cbi-section' }, [
				E('p', { 'class': 'cbi-section-descr' }, _('Router setup')),
				E('h2', _('Setup needs attention')),
				E('p', { 'class': 'cbi-map-descr' }, textChildren(
					error && error.message || _('EasyTier Pro could not finish preparing this router.')))
			]),
			E('section', { 'class': 'cbi-section' }, [
				E('p', { 'class': 'alert-message warning' }, _('Your previous connection settings were restored.')),
				E('button', {
					'class': 'btn cbi-button cbi-button-positive',
					'click': ui.createHandlerFn(this,
						change.kind === 'token' ? 'handleDirectConnect' : 'handleWorkspace')
				}, change.kind === 'token' ? _('Try device token again') : _('Try setup again')), ' ',
				E('button', {
					'class': 'btn cbi-button',
					'click': function() {
						window.location.href = L.url('admin/vpn/easytier-pro/logs');
					}
				}, _('Open Diagnostics'))
			])
		]);
	},

	showConnectionChangeProgress: function(change) {
		if (this.connectionChangeInBackground)
			return;
		ui.showModal(_('Preparing this router'), [
			E('p', {
				'id': 'easytier-pro-connection-change-progress',
				'class': 'spinning',
				'role': 'status'
			}, textChildren(this.connectionChangeMessage(change))),
			E('p', _('Setup now runs on the router and will continue if this page is closed.')),
			E('div', { 'class': 'right' }, [
				E('button', {
					'class': 'btn',
					'click': L.bind(function() {
						this.connectionChangeInBackground = true;
						ui.hideModal();
					}, this)
				}, _('Continue in background'))
			])
		]);
	},

	connectionChangeError: function(change) {
		try {
			api.requireOk({ ok: false, error: change.error, message: change.message });
		} catch (error) {
			return error;
		}
		return new Error(_('Router setup failed.'));
	},

	finishConnectionChange: function(change) {
		var inBackground = this.connectionChangeInBackground;
		var pageHost = this.connectionChangePageHost;
		this.connectionChangeTimer = null;
		this.connectionChangePageHost = null;
		this.connectionChangeInBackground = false;
		this.connectionChangeStatusWarning = false;
		if (change.kind === 'workspace') {
			if (inBackground) {
				if (change.needs_download) {
					return this.startGuidedInstall(true, pageHost).then(function() {
						ui.addNotification(null, E('p', _('Downloading and verifying EasyTier. No additional input is needed.')), 'info');
					}).catch(L.bind(function(error) {
						if (pageHost)
							replaceView(pageHost, this.renderRuntimeSetup({ state: 'failed', phase: 'queued' }));
						this.notifyError(error);
					}, this));
				}
				ui.addNotification(null, E('p', _('EasyTier Pro is starting.')), 'info');
				this.reloadSoon();
				return;
			}
			if (change.needs_download) {
				return this.startGuidedInstall().catch(L.bind(function(error) {
					ui.hideModal();
					this.notifyError(error);
				}, this));
			}
			return this.continueGuidedNetworkSetup(0).catch(L.bind(function(error) {
				ui.hideModal();
				this.notifyError(error);
			}, this));
		}
		if (!inBackground)
			ui.hideModal();
		ui.addNotification(null, E('p', change.needs_download
			? _('Device token saved. Install EasyTier to finish connecting this router.')
			: _('Device token saved. EasyTier Pro is starting.')), 'info');
		this.reloadSoon();
	},

	pollConnectionChange: function(operationId) {
		return api.connectionChangeStatus(operationId).then(api.requireOk).then(L.bind(function(change) {
			this.connectionChangeStatusWarning = false;
			if (change.state === 'queued' || change.state === 'running') {
				if (this.connectionChangePageHost)
					replaceView(this.connectionChangePageHost, this.renderConnectionChangeProgress(change));
				else
					this.showConnectionChangeProgress(change);
				this.connectionChangeTimer = window.setTimeout(
					L.bind(this.pollConnectionChange, this, operationId), 1000);
				return;
			}
			if (change.state === 'failed') {
				this.connectionChangeTimer = null;
				if (this.connectionChangePageHost) {
					replaceView(this.connectionChangePageHost, this.renderConnectionChangeFailure(change));
					return;
				}
				ui.hideModal();
				this.notifyError(this.connectionChangeError(change));
				return;
			}
			if (change.state !== 'completed')
				throw new Error(_('Router setup returned an unknown state.'));
			return this.finishConnectionChange(change);
		}, this), L.bind(function(error) {
			this.connectionChangeTimer = null;
			if (!this.connectionChangeStatusWarning) {
				this.connectionChangeStatusWarning = true;
				ui.addNotification(null, E('p', _('Router setup status is temporarily unavailable. Retrying automatically.')), 'warning');
			}
			this.connectionChangeTimer = window.setTimeout(
				L.bind(this.pollConnectionChange, this, operationId), 2000);
		}, this));
	},

	beginConnectionChange: function(result) {
		this.connectionChangeInBackground = false;
		this.connectionChangePageHost = null;
		this.connectionChangeStatusWarning = false;
		this.showConnectionChangeProgress({ state: 'queued', phase: 'queued' });
		return this.pollConnectionChange(result.operation_id);
	},

	resumeConnectionChange: function(change, host) {
		this.connectionChangeInBackground = true;
		this.connectionChangePageHost = host;
		if (change.state === 'queued' || change.state === 'running') {
			this.connectionChangeTimer = window.setTimeout(
				L.bind(this.pollConnectionChange, this, change.operation_id), 500);
		}
	},

	activateWorkspace: function(workspace, enrollmentMode, enrollmentKeyId) {
		var mode = enrollmentMode || 'auto';
		this.showConnectionChangeProgress({ state: 'queued', phase: 'queued' });
		return api.workspaceActivate(workspace.id, mode, enrollmentKeyId || '')
			.then(api.requireOk)
			.then(L.bind(this.beginConnectionChange, this))
			.catch(L.bind(function(error) {
				ui.hideModal();
				this.notifyError(error);
			}, this));
	},

	showWorkspaceEnrollmentOptions: function(workspace, data) {
		var options = [];
		if (data.local_connection) {
			options.push({
				value: 'local:',
				label: _('Keep the key already stored on this router')
			});
		}
		if (data.current_key) {
			options.push({
				value: 'recover:' + data.current_key.id,
				label: _('Restore this router\'s key: %s').format(enrollmentKeyName(data.current_key))
			});
		}
		var reusableKeys = Array.isArray(data.reusable_keys) ? data.reusable_keys.slice() : [];
		reusableKeys.sort(function(left, right) {
			return Number(Boolean(right.pre_approved)) - Number(Boolean(left.pre_approved));
		});
		reusableKeys.forEach(function(key) {
			var approval = key.pre_approved ? '' : _(' · approval required');
			options.push({
				value: 'existing:' + key.id,
				label: _('Use shared key: %s (%s)%s').format(
					enrollmentKeyName(key), enrollmentKeyUsage(key), approval)
			});
		});
		options.push({
			value: 'shared:',
			label: _('Create a reusable key for OpenWrt routers')
		});
		options.push({
			value: 'dedicated:',
			label: _('Create a key for only this router')
		});

		var selector = E('select', {
			'id': 'easytier-pro-enrollment-choice',
			'class': 'cbi-input-select'
		}, options.map(function(option, index) {
			return E('option', {
				'value': option.value,
				'selected': index === 0 ? '' : null
			}, textChildren(option.label));
		}));
		var body = [
			E('p', textChildren(_('Choose an enrollment key for this router in %s.').format(workspace.name || workspace.id))),
			data.current_key_unavailable ? E('div', { 'class': 'alert-message warning' },
				_('This router\'s previous key is no longer available. Choose another key below.')) : '',
			E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title', 'for': 'easytier-pro-enrollment-choice' }, _('Enrollment key')),
				E('div', { 'class': 'cbi-value-field' }, [
					selector,
					E('div', { 'class': 'cbi-value-description' },
						_('Reusable keys avoid creating one key per router. A dedicated key affects only this router.'))
				])
			]),
			E('div', { 'class': 'alert-message notice' },
				_('Revoking a reusable key disconnects every router that uses it.')),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Cancel')), ' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-positive',
					'click': L.bind(function() {
						var choice = String(selector.value || '');
						var separator = choice.indexOf(':');
						var mode = separator >= 0 ? choice.slice(0, separator) : choice;
						var keyId = separator >= 0 ? choice.slice(separator + 1) : '';
						return this.activateWorkspace(workspace, mode, keyId);
					}, this)
				}, _('Continue'))
			])
		].filter(Boolean);
		ui.showModal(_('Choose an enrollment key'), body);
	},

	prepareWorkspaceEnrollment: function(workspace) {
		ui.showModal(_('Loading enrollment keys'), [
			E('p', { 'class': 'spinning' }, _('Checking this router and the reusable keys in this workspace…'))
		]);
		return api.workspaceEnrollmentOptions(workspace.id).then(api.requireOk).then(L.bind(function(data) {
			this.showWorkspaceEnrollmentOptions(workspace, data);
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
			return this.prepareWorkspaceEnrollment(tenants[0]);
		}

		var items = [ E('p', _('Choose the workspace that should own this router.')) ];
		tenants.forEach(L.bind(function(tenant) {
			items.push(E('p', [
				E('button', {
					'class': 'btn cbi-button cbi-button-action',
					'click': L.bind(function() { return this.prepareWorkspaceEnrollment(tenant); }, this)
				}, textChildren(tenant.name || tenant.id)),
				' ', E('small', textChildren(tenant.role || ''))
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
				E('p', { 'class': 'alert-message notice' }, E('strong', textChildren(result.user_code))),
				E('p', [ E('a', { 'href': target, 'target': '_blank', 'rel': 'noreferrer noopener' }, textChildren(result.verification_uri)) ]),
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
		var tokenInput = E('input', { 'class': 'cbi-input-password', 'type': 'password', 'autocomplete': 'off' });
		var serverInput = E('input', { 'class': 'cbi-input-text', 'type': 'text', 'placeholder': _('Optional; loaded from Console when empty') });
		ui.showModal(_('Connect with device token'), [
			E('p', _('Paste a device enrollment token. It is written to a root-only file and is never stored in UCI.')),
			E('label', [ _('Device token'), E('br'), tokenInput ]),
			E('p', [ E('label', [ _('Configuration server'), E('br'), serverInput ]) ]),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Cancel')), ' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-positive',
					'click': L.bind(function() {
						return api.connectToken(tokenInput.value, serverInput.value.trim())
							.then(api.requireOk)
							.then(L.bind(function(result) {
								tokenInput.value = '';
								return this.beginConnectionChange(result);
							}, this))
							.catch(L.bind(this.notifyError, this));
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
		return E('div', { 'class': 'cbi-map' }, [
			E('div', { 'class': 'cbi-section' }, [
				E('p', { 'class': 'cbi-section-descr' }, _('Router prepared')),
				E('h2', _('Checking connection')),
				E('p', { 'class': 'cbi-map-descr' }, _('EasyTier Pro is checking the local tunnel and your network assignment before showing the result.'))
			]),
			E('section', { 'class': 'cbi-section' }, [
				E('p', { 'class': 'spinning alert-message notice', 'role': 'status' }, _('Reading connection details…'))
			])
		]);
	},

	renderConnectionProblem: function(status, auth, summary) {
		var tunnelInterfaces = summary && Array.isArray(summary.interfaces)
			? summary.interfaces.filter(Boolean).join(', ')
			: '';
		return E('div', { 'class': 'cbi-map' }, [
			E('div', { 'class': 'cbi-section' }, [
				E('p', { 'class': 'cbi-section-descr' }, _('Connection needs attention')),
				E('h2', _('EasyTier is not connected yet')),
				E('p', { 'class': 'cbi-map-descr' }, _('The connection service is running, but this router has no active EasyTier tunnel.'))
			]),
			E('section', { 'class': 'cbi-section' }, [
				E('div', { 'class': 'alert-message warning' }, [
					E('div', [
						E('strong', _('No active EasyTier tunnel was found')),
						E('p', _('Restart the connection first. If it still does not connect, open Diagnostics for the exact error.'))
					])
				]),
				E('div', { 'class': 'cbi-page-actions' }, [
					E('button', {
						'class': 'btn cbi-button cbi-button-positive',
						'click': ui.createHandlerFn(this, 'handleServiceAction', 'restart')
					}, _('Restart connection')),
					E('button', {
						'class': 'btn cbi-button',
						'click': function() { window.location.href = L.url('admin/vpn/easytier-pro/logs'); }
					}, _('Open Diagnostics'))
				])
			]),
			E('details', { 'class': 'cbi-section' }, [
				E('summary', _('Technical details and maintenance')),
				E('dl', { 'class': 'cbi-section-node' }, [
				E('div', [ E('dt', _('Core version')), E('dd', textChildren(valueOrDash(status.core_version))) ]),
				E('div', [ E('dt', _('Tunnel interface')), E('dd', textChildren(valueOrDash(tunnelInterfaces))) ]),
					E('div', [ E('dt', _('Console account')), E('dd', auth.logged_in ? _('Signed in') : _('Not signed in')) ])
				])
			])
		]);
	},

	renderConsoleUnavailable: function(status, auth, summary) {
		var tunnelInterfaces = Array.isArray(summary.interfaces) ? summary.interfaces.filter(Boolean).join(', ') : '';
		var visiblePeers = peerCount(summary.peers);
		var peerLabel = visiblePeers === 1 ? _('1 device reachable') : _('%s devices reachable').format(visiblePeers);
		return E('div', { 'class': 'cbi-map' }, [
			E('div', { 'class': 'cbi-section' }, [
				E('p', { 'class': 'cbi-section-descr' }, _('EasyTier Pro')),
				E('h2', _('Connection details unavailable')),
				E('p', { 'class': 'cbi-map-descr' }, _('The local tunnel is active, but EasyTier Console did not answer. Your running tunnel was not changed.'))
			]),
			E('section', { 'class': 'cbi-section' }, [
				E('div', { 'class': 'alert-message notice' }, [
					E('div', [
						E('strong', _('Tunnel is active')),
						E('p', _('Network name and router address will appear after Console responds.'))
					])
				]),
				E('div', { 'class': 'cbi-section-node' }, [
					E('div', [ E('span', _('Tunnel interface')), E('strong', textChildren(valueOrDash(tunnelInterfaces))) ]),
					E('div', [ E('span', _('Reachability')), E('strong', peerLabel) ])
				]),
				E('div', { 'class': 'cbi-page-actions' }, [
					E('button', {
						'class': 'btn cbi-button cbi-button-action',
						'click': function() { window.location.reload(); }
					}, _('Try Console again')),
					E('button', {
						'class': 'btn cbi-button',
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

		if (!networkData.enrolled)
			return this.renderNetworkSetup(networkData);
		return this.renderOverview(status, auth, download, summary, networkData);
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

	renderNetworkSetup: function() {
		return E('div', { 'class': 'cbi-map' }, [
			E('div', { 'class': 'cbi-section' }, [
				E('p', { 'class': 'cbi-section-descr' }, _('Connection started')),
				E('h2', _('Finishing router registration')),
				E('p', { 'class': 'cbi-map-descr' }, _('EasyTier Console is registering this router. This normally takes less than a minute.'))
			]),
			E('section', { 'class': 'cbi-section' }, [
				E('p', { 'class': 'spinning alert-message notice' }, _('Waiting for the router to appear…')),
				E('button', {
					'class': 'btn cbi-button',
					'click': function() { window.location.reload(); }
				}, _('Check again'))
			])
		]);
	},

	renderOverview: function(status, auth, download, summary, networkData) {
		var attached = networkData.machine && Array.isArray(networkData.machine.networks) ? networkData.machine.networks : [];
		var catalog = Array.isArray(networkData.networks) ? networkData.networks : [];
		var memberships = {};
		var networks = catalog.slice();
		attached.forEach(function(network) {
			memberships[network.id] = network;
			if (!catalog.some(function(candidate) { return candidate.id === network.id; }))
				networks.push(network);
		});
		var tunnelInterfaces = Array.isArray(summary.interfaces) ? summary.interfaces.filter(Boolean).join(', ') : '';
		var visiblePeers = peerCount(summary.peers);
		var peerLabel = visiblePeers === 1 ? _('1 device reachable') : _('%s devices reachable').format(visiblePeers);
		var updating = download.state === 'running';
		var tunnelHealthy = hasHealthyTunnel(summary);
		var statusTitle = attached.length === 0
			? _('No networks joined')
			: (tunnelHealthy ? _('Connected') : _('Connection needs attention'));
		var statusText = attached.length === 0
			? _('Choose one or more networks below.')
			: (tunnelHealthy
				? (attached.length === 1
					? _('1 network joined; %s').format(peerLabel)
					: _('%s networks joined; %s').format(attached.length, peerLabel))
				: _('The router has network assignments, but no active EasyTier tunnel was found.'));
		var statusClass = attached.length === 0 ? 'notice' : (tunnelHealthy ? 'success' : 'warning');
		var rows = networks.map(L.bind(function(network) {
			var membership = memberships[network.id];
			var address = membership && (membership.node_ipv4 || membership.ipv4_addr || membership.virtual_ip);
			return E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td', 'data-title': _('Network') }, E('strong', textChildren(networkName(network)))),
				E('td', { 'class': 'td', 'data-title': _('Network range') }, textChildren(network.ipv4_cidr || '—')),
				E('td', { 'class': 'td', 'data-title': _('Router address') }, textChildren(address || '—')),
				E('td', { 'class': 'td', 'data-title': _('Status') }, membership ? _('Joined') : _('Not joined')),
				E('td', { 'data-title': _('Actions'), 'class': 'td cbi-section-actions' }, membership
					? E('button', {
						'class': 'btn cbi-button cbi-button-negative',
						'click': ui.createHandlerFn(this, 'handleNetworkLeave', network)
					}, textChildren(_('Leave %s').format(networkName(network))))
					: E('button', {
						'class': 'btn cbi-button cbi-button-action',
						'click': ui.createHandlerFn(this, 'handleNetworkConnect', network)
					}, textChildren(_('Join %s').format(networkName(network)))))
			]);
		}, this));

		return E('div', [
			E('h2', _('EasyTier Pro')),
			E('div', { 'class': 'alert-message ' + statusClass }, [
				E('strong', statusTitle), E('br'),
				statusText
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', _('Networks')),
				E('div', { 'class': 'cbi-section-descr' }, _('Join or leave networks independently. Other active networks are not affected.')),
				networks.length ? E('table', { 'id': 'easytier-pro-network-table', 'class': 'table' }, [
					E('tr', { 'class': 'tr table-titles' }, [
						E('th', { 'class': 'th' }, _('Network')),
						E('th', { 'class': 'th' }, _('Network range')),
						E('th', { 'class': 'th' }, _('Router address')),
						E('th', { 'class': 'th' }, _('Status')),
						E('th', { 'class': 'th' }, _('Actions'))
					])
				].concat(rows)) : E('div', { 'class': 'alert-message notice' }, _('This workspace has no networks yet.'))
			]),
			updating ? E('div', { 'class': 'alert-message notice' }, [
				E('strong', downloadMessage(download) || _('Updating EasyTier…')),
				E('br'), E('progress', { 'max': '100', 'value': String(Number(download.percent || 0)), 'aria-label': _('Update progress') })
			]) : '',
			E('details', { 'class': 'cbi-section' }, [
				E('summary', _('Technical details and maintenance')),
				E('div', { 'class': 'cbi-section-node' }, [
					E('table', { 'class': 'table' }, [
						detailRow(_('Core version'), textChildren(valueOrDash(status.core_version))),
						detailRow(_('Machine ID'), textChildren(valueOrDash(status.machine_id))),
						detailRow(_('Tunnel interface'), textChildren(valueOrDash(tunnelInterfaces))),
						detailRow(_('Console account'), auth.logged_in ? _('Signed in') : _('Not signed in'))
					]),
					E('div', { 'class': 'cbi-page-actions' }, [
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

	renderDirectConnection: function(status, summary) {
		var tunnelInterfaces = Array.isArray(summary.interfaces) ? summary.interfaces.filter(Boolean).join(', ') : '';
		return E('div', { 'class': 'cbi-map' }, [
			E('h2', _('EasyTier Pro')),
			E('div', { 'class': 'alert-message success' }, [
				E('strong', _('Tunnel is active')), E('br'),
				_('This router is connected with a device token. Sign in to Console to manage networks.')
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('table', { 'class': 'table' }, [
					detailRow(_('Core version'), textChildren(valueOrDash(status.core_version))),
					detailRow(_('Tunnel interface'), textChildren(valueOrDash(tunnelInterfaces)))
				]),
				E('div', { 'class': 'cbi-page-actions' }, [
					E('button', {
						'class': 'btn cbi-button cbi-button-action',
						'click': ui.createHandlerFn(this, 'handleConsoleLogin')
					}, _('Sign in to Console to manage networks')),
					E('button', {
						'class': 'btn cbi-button',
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

	render: function(data) {
		var status = data[0] || {}, auth = data[1] || {}, download = data[2] || {};
		var summary = data[3] || {}, connectionChange = data[4] || { state: 'idle' };
		if (connectionChange.state === 'queued' || connectionChange.state === 'running') {
			var connectionChangeHost = E('div', {}, [
				this.renderConnectionChangeProgress(connectionChange)
			]);
			this.resumeConnectionChange(connectionChange, connectionChangeHost);
			return connectionChangeHost;
		}
		if (connectionChange.state === 'failed')
			return this.renderConnectionChangeFailure(connectionChange);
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
			var runtimeHost = E('div', { 'class': 'cbi-map' }, [ runtimeView ]);
			this.resumeGuidedInstallPolling(runtimeHost);
			return runtimeHost;
		}
		if (status.token_present && status.core_installed && !status.running)
			return this.renderServiceStopped();
		if (auth.logged_in && status.running) {
			var runningHost = E('div', { 'class': 'cbi-map' }, [ this.renderCheckingConnection() ]);
			this.loadRunningState(runningHost, status, auth, download, summary);
			return runningHost;
		}
		if (!hasHealthyTunnel(summary))
			return this.renderConnectionProblem(status, auth, summary);
		return this.renderDirectConnection(status, summary);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
