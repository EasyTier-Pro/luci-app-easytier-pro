'use strict';
'require view';
'require ui';
'require easytier-pro.api as api';
'require easytier-pro.ui as etui';

function networkName(network) {
	return network.name || network.network_name || network.id;
}

return view.extend({
	load: function() {
		return L.resolveDefault(api.networkList(), { ok: false, error: 'network_lookup_failed' });
	},

	notifyError: function(error) {
		ui.addNotification(null, E('p', error.message || String(error)), 'error');
	},

	handleJoin: function(network) {
		return api.networkJoin(network.id).then(api.requireOk).then(function() {
			ui.addNotification(null, E('p', _('Connecting this router to %s…').format(networkName(network))), 'info');
			window.setTimeout(function() { window.location.reload(); }, 800);
		}).catch(L.bind(this.notifyError, this));
	},

	handleLeave: function(network) {
		ui.showModal(_('Disconnect from %s?').format(networkName(network)), [
			E('p', _('This router will stop using this network. Your EasyTier account and other router settings will stay connected.')),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Cancel')), ' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-negative important',
					'click': L.bind(function() {
						return api.networkLeave(network.id).then(api.requireOk).then(function() {
							ui.hideModal();
							window.setTimeout(function() { window.location.reload(); }, 800);
						}).catch(L.bind(this.notifyError, this));
					}, this)
				}, _('Disconnect'))
			])
		]);
	},

	render: function(data) {
		etui.ensureStyles();
		if (!data || data.ok === false) {
			var error;
			try { api.requireOk(data); } catch (e) { error = e; }
			return E('div', { 'class': 'etp-page etp-networks' }, [
				E('header', { 'class': 'etp-page-header' }, [
					E('p', { 'class': 'etp-eyebrow' }, _('EasyTier Pro')),
					E('h2', _('Networks are unavailable')),
					E('p', { 'class': 'etp-lead' }, error ? error.message : _('EasyTier Pro could not load your networks.'))
				]),
				E('button', {
					'class': 'btn cbi-button cbi-button-action',
					'click': function() { window.location.reload(); }
				}, _('Try again'))
			]);
		}

		var memberships = {};
		var attached = data.machine && Array.isArray(data.machine.networks) ? data.machine.networks : [];
		attached.forEach(function(network) { memberships[network.id] = network; });
		var networks = Array.isArray(data.networks) ? data.networks : [];
		var connected = [];
		var available = [];
		networks.forEach(function(network) {
			(memberships[network.id] ? connected : available).push(network);
		});

		var cards = connected.concat(available).map(L.bind(function(network) {
			var member = memberships[network.id];
			var address = member && (member.node_ipv4 || member.ipv4_addr || member.virtual_ip);
			return E('article', { 'class': 'etp-network-card' + (member ? ' is-connected' : '') }, [
				E('div', { 'class': 'etp-network-card-copy' }, [
					E('p', { 'class': 'etp-card-state' }, member
						? _('Connected to %s').format(networkName(network))
						: _('Available network')),
					E('h3', networkName(network)),
					E('div', { 'class': 'etp-network-meta' }, [
						network.ipv4_cidr ? E('span', [ _('Network range'), E('strong', { 'class': 'etp-mono' }, network.ipv4_cidr) ]) : '',
						address ? E('span', [ _('Router address'), E('strong', { 'class': 'etp-mono' }, address) ]) : ''
					].filter(Boolean))
				]),
				member ? E('button', {
					'class': 'btn cbi-button cbi-button-negative',
					'click': ui.createHandlerFn(this, 'handleLeave', network)
				}, _('Disconnect')) : E('button', {
					'class': 'btn cbi-button cbi-button-positive',
					'disabled': data.enrolled ? null : '',
					'click': ui.createHandlerFn(this, 'handleJoin', network)
				}, _('Connect to %s').format(networkName(network)))
			]);
		}, this));

		return E('div', { 'class': 'etp-page etp-networks' }, [
			E('header', { 'class': 'etp-page-header' }, [
				E('p', { 'class': 'etp-eyebrow' }, _('EasyTier Pro')),
				E('h2', _('Your networks')),
				E('p', { 'class': 'etp-lead' }, _('Choose which private networks this router can use.'))
			]),
			!data.enrolled ? E('section', { 'class': 'etp-empty-state' }, [
				E('h3', _('This router is almost ready')),
				E('p', _('Keep EasyTier running while Console finishes registering it, then check again.')),
				E('button', {
					'class': 'btn cbi-button cbi-button-action',
					'click': function() { window.location.reload(); }
				}, _('Check again'))
			]) : '',
			data.enrolled && cards.length === 0 ? E('section', { 'class': 'etp-empty-state' }, [
				E('h3', _('No networks yet')),
				E('p', _('Create a network in EasyTier Console, then return here to connect this router.'))
			]) : '',
			data.enrolled && cards.length > 0 ? E('section', { 'class': 'etp-network-grid' }, cards) : ''
		].filter(Boolean));
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
