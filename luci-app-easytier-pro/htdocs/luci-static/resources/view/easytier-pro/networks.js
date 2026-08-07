'use strict';
'require view';
'require ui';
'require easytier-pro.api as api';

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
			ui.addNotification(null, E('p', _('Join request queued for %s.').format(networkName(network))), 'info');
			window.setTimeout(function() { window.location.reload(); }, 800);
		}).catch(L.bind(this.notifyError, this));
	},

	handleLeave: function(network) {
		ui.showModal(_('Leave network?'), [
			E('p', _('Remove this router from %s?').format(networkName(network))),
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
				}, _('Leave'))
			])
		]);
	},

	render: function(data) {
		if (!data || data.ok === false) {
			var error;
			try { api.requireOk(data); } catch (e) { error = e; }
			return E([
				E('h2', _('EasyTier Pro networks')),
				E('p', { 'class': 'alert-message warning' }, error ? error.message : _('Unable to load networks.'))
			]);
		}

		var memberships = {};
		var attached = data.machine && Array.isArray(data.machine.networks) ? data.machine.networks : [];
		attached.forEach(function(network) { memberships[network.id] = network; });
		var rows = (Array.isArray(data.networks) ? data.networks : []).map(L.bind(function(network) {
			var member = memberships[network.id];
			var button = member ? E('button', {
				'class': 'btn cbi-button cbi-button-negative',
				'click': ui.createHandlerFn(this, 'handleLeave', network)
			}, _('Leave')) : E('button', {
				'class': 'btn cbi-button cbi-button-positive',
				'disabled': data.enrolled ? null : '',
				'click': ui.createHandlerFn(this, 'handleJoin', network)
			}, _('Join'));
			return [
				networkName(network),
				network.ipv4_cidr || '—',
				member ? (member.node_ipv4 || member.ipv4_addr || _('Joined')) : _('Not joined'),
				button
			];
		}, this));

		var table = E('table', { 'class': 'table cbi-section-table' }, [
			E('tr', { 'class': 'tr table-titles' }, [
				E('th', { 'class': 'th' }, _('Network')),
				E('th', { 'class': 'th' }, _('IPv4 CIDR')),
				E('th', { 'class': 'th' }, _('Router state')),
				E('th', { 'class': 'th' }, _('Action'))
			])
		]);
		cbi_update_table(table, rows, E('em', _('No networks are available in this workspace.')));

		return E([
			E('h2', _('EasyTier Pro networks')),
			E('p', _('This page only manages membership for the current router. Create or edit networks in EasyTier Console.')),
			!data.enrolled ? E('p', { 'class': 'alert-message warning' }, _('This router has not appeared in Console yet. Start the service and wait for enrollment before joining a network.')) : '',
			E('div', { 'class': 'cbi-section' }, [
				E('p', [ E('strong', _('Machine ID: ')), data.machine_id || '—' ]),
				table
			])
		].filter(Boolean));
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
