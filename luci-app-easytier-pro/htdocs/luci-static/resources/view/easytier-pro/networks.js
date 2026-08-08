'use strict';
'require view';
'require ui';
'require easytier-pro.api as api';

function networkName(network) {
	return network.name || network.network_name || network.id;
}

function nodeName(node) {
	return node.display_name || node.hostname || node.id;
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

function nodeStatus(node) {
	if (node.status === 'online' || node.connectivity_state === 'online')
		return _('Online');
	if (node.status === 'offline' || node.connectivity_state === 'offline')
		return _('Offline');
	return _('Unknown');
}

function nodeRole(node) {
	var roles = [];
	if (node.is_exit_node)
		roles.push(_('Exit node'));
	if (node.is_subnet_router)
		roles.push(_('Subnet router'));
	return roles.join(', ') || '—';
}

function runtimeHealth(node) {
	if (node.runtime_health_status === 'healthy')
		return _('Healthy');
	if (node.runtime_health_status === 'unhealthy')
		return _('Needs attention');
	return _('Unknown');
}

function configStatus(node) {
	if (node.config_apply_status === 'applied')
		return _('Applied');
	if (node.config_apply_status === 'pending')
		return _('Pending');
	if (node.config_apply_status === 'failed')
		return _('Failed');
	return node.config_apply_status || '—';
}

return view.extend({
	networkData: null,
	nodeHost: null,

	load: function() {
		return L.resolveDefault(api.networkList(), { ok: false, error: 'network_lookup_failed' }).then(function(networkData) {
			if (!networkData || networkData.ok === false)
				return [ networkData, { ok: false, error: 'network_lookup_failed' } ];
			var networks = Array.isArray(networkData.networks) ? networkData.networks : [];
			var attached = networkData.machine && Array.isArray(networkData.machine.networks)
				? networkData.machine.networks
				: [];
			var selected = null;
			for (var i = 0; i < attached.length && !selected; i++)
				selected = networks.find(function(network) { return network.id === attached[i].id; });
			selected = selected || networks[0];
			if (!selected)
				return [ networkData, { ok: true, network_id: '', nodes: [] } ];
			return L.resolveDefault(api.networkNodes(selected.id), {
				ok: false,
				error: 'node_lookup_failed',
				network_id: selected.id,
				nodes: []
			}).then(function(nodeData) { return [ networkData, nodeData ]; });
		});
	},

	notifyError: function(error) {
		ui.addNotification(null, E('p', error.message || String(error)), 'error');
	},

	findNetwork: function(networkId) {
		var networks = this.networkData && Array.isArray(this.networkData.networks)
			? this.networkData.networks
			: [];
		return networks.find(function(network) { return network.id === networkId; }) || null;
	},

	handleNetworkChange: function(event) {
		var networkId = event && event.target ? event.target.value : '';
		var network = this.findNetwork(networkId);
		if (!network)
			return;
		replaceView(this.nodeHost, E('p', { 'class': 'spinning' }, _('Loading nodes…')));
		return api.networkNodes(networkId).then(api.requireOk).then(L.bind(function(nodeData) {
			replaceView(this.nodeHost, this.renderNodes(network, nodeData));
		}, this)).catch(L.bind(function(error) {
			replaceView(this.nodeHost, this.renderNodeError(network));
			this.notifyError(error);
		}, this));
	},

	renderNodeError: function(network) {
		return E('div', { 'class': 'alert-message warning' },
			_('Unable to load nodes for %s.').format(networkName(network)));
	},

	showNodeDetails: function(node) {
		var system = [ node.os_distribution || node.os, node.os_version ].filter(Boolean).join(' ') || '—';
		ui.showModal(nodeName(node), [
			E('table', { 'class': 'table' }, [
				E('tr', [ E('td', _('Hostname')), E('td', node.hostname || '—') ]),
				E('tr', [ E('td', _('IP address')), E('td', node.ipv4_addr || '—') ]),
				E('tr', [ E('td', _('DNS name')), E('td', node.dns_name || '—') ]),
				E('tr', [ E('td', _('Status')), E('td', nodeStatus(node)) ]),
				E('tr', [ E('td', _('Runtime health')), E('td', runtimeHealth(node)) ]),
				E('tr', [ E('td', _('System')), E('td', system) ]),
				E('tr', [ E('td', _('EasyTier version')), E('td', node.version || '—') ]),
				E('tr', [ E('td', _('Role')), E('td', nodeRole(node)) ]),
				E('tr', [ E('td', _('Configuration')), E('td', configStatus(node)) ]),
				E('tr', [ E('td', _('Machine ID')), E('td', node.machine_id || '—') ]),
				E('tr', [ E('td', _('Last seen')), E('td', node.last_seen || '—') ])
			]),
			E('div', { 'class': 'right' }, E('button', {
				'class': 'btn',
				'click': ui.hideModal
			}, _('Close')))
		]);
	},

	renderNodes: function(network, data) {
		if (!data || data.ok === false)
			return this.renderNodeError(network);
		var nodes = Array.isArray(data.nodes) ? data.nodes : [];
		if (nodes.length === 0)
			return E('div', { 'class': 'alert-message notice' }, _('This network has no nodes.'));

		return E('table', { 'id': 'easytier-pro-node-table', 'class': 'table cbi-section-table' }, [
			E('thead', [ E('tr', { 'class': 'cbi-section-table-titles' }, [
				E('th', { 'class': 'cbi-section-table-cell' }, _('Node')),
				E('th', { 'class': 'cbi-section-table-cell' }, _('IP address')),
				E('th', { 'class': 'cbi-section-table-cell' }, _('Status')),
				E('th', { 'class': 'cbi-section-table-cell' }, _('Role')),
				E('th', { 'class': 'cbi-section-table-cell' }, _('Actions'))
			]) ]),
			E('tbody', nodes.map(L.bind(function(node) {
				return E('tr', { 'class': 'cbi-section-table-row' }, [
					E('td', { 'data-title': _('Node') }, [
						E('strong', nodeName(node)),
						node.display_name && node.hostname ? E('small', [ E('br'), node.hostname ]) : ''
					]),
					E('td', { 'data-title': _('IP address') }, node.ipv4_addr || '—'),
					E('td', { 'data-title': _('Status') }, nodeStatus(node)),
					E('td', { 'data-title': _('Role') }, nodeRole(node)),
					E('td', { 'data-title': _('Actions'), 'class': 'cbi-section-actions' }, E('button', {
						'class': 'btn cbi-button cbi-button-action',
						'click': ui.createHandlerFn(this, 'showNodeDetails', node)
					}, _('View details')))
				]);
			}, this)))
		]);
	},

	render: function(data) {
		var networkData = data && data[0] ? data[0] : {};
		var nodeData = data && data[1] ? data[1] : {};
		if (!networkData || networkData.ok === false) {
			return E('div', [
				E('h2', _('Network nodes')),
				E('div', { 'class': 'alert-message warning' }, _('Unable to load networks from EasyTier Console.')),
				E('div', { 'class': 'cbi-page-actions' }, E('button', {
					'class': 'btn cbi-button cbi-button-action',
					'click': function() { window.location.reload(); }
				}, _('Try again')))
			]);
		}

		this.networkData = networkData;
		var networks = Array.isArray(networkData.networks) ? networkData.networks : [];
		var selectedId = nodeData.network_id || (networks[0] && networks[0].id) || '';
		var selected = this.findNetwork(selectedId) || networks[0] || null;
		var selector = E('select', {
			'id': 'easytier-pro-network-select',
			'class': 'cbi-input-select',
			'change': ui.createHandlerFn(this, 'handleNetworkChange')
		}, networks.map(function(network) {
			return E('option', {
				'value': network.id,
				'selected': network.id === selectedId ? '' : null
			}, networkName(network));
		}));
		this.nodeHost = E('div', { 'id': 'easytier-pro-node-host' }, [
			selected ? this.renderNodes(selected, nodeData) : E('div', { 'class': 'alert-message notice' }, _('This workspace has no networks yet.'))
		]);

		return E('div', [
			E('h2', _('Network nodes')),
			E('div', { 'class': 'cbi-map-descr' }, _('Select a network to inspect its nodes. Join and leave networks from the Overview page.')),
			networks.length ? E('div', { 'class': 'cbi-section' }, [
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title', 'for': 'easytier-pro-network-select' }, _('Network')),
					E('div', { 'class': 'cbi-value-field' }, selector)
				]),
				this.nodeHost
			]) : this.nodeHost
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
