'use strict';
'require view';
'require ui';
'require easytier-pro.api as api';
'require easytier-pro.ui as etui';

return view.extend({
	lineCount: 200,

	load: function() {
		return Promise.all([
			L.resolveDefault(api.status(), { ok: false }),
			L.resolveDefault(api.localSummary(), { ok: false, interfaces: [] }),
			L.resolveDefault(api.logs(this.lineCount), { ok: false, logs: '' })
		]);
	},

	handleRefresh: function() {
		var select = document.getElementById('easytier-pro-log-lines');
		this.lineCount = select ? Number(select.value) : 200;
		return api.logs(this.lineCount).then(api.requireOk).then(function(result) {
			document.getElementById('easytier-pro-log-output').textContent = result.logs || '';
		}).catch(function(error) {
			ui.addNotification(null, E('p', error.message || String(error)), 'error');
		});
	},

	handleRestart: function() {
		return api.serviceAction('restart').then(api.requireOk).then(function() {
			ui.addNotification(null, E('p', _('The connection restarted successfully.')), 'info');
			window.setTimeout(function() { window.location.reload(); }, 800);
		}).catch(function(error) {
			ui.addNotification(null, E('p', error.message || String(error)), 'error');
		});
	},

	render: function(data) {
		etui.ensureStyles();
		var status = data[0] || {};
		var summary = data[1] || {};
		var logResult = data[2] || {};
		var logs = logResult.ok !== false ? (logResult.logs || '') : '';
		var interfaces = Array.isArray(summary.interfaces) ? summary.interfaces.filter(Boolean) : [];
		var healthy = status.running && interfaces.length > 0;

		return E('div', { 'class': 'etp-page etp-diagnostics' }, [
			E('header', { 'class': 'etp-page-header' }, [
				E('p', { 'class': 'etp-eyebrow' }, _('EasyTier Pro')),
				E('h2', _('Diagnostics')),
				E('p', { 'class': 'etp-lead' }, _('Check the connection and review recent activity when something does not work as expected.'))
			]),
			E('section', { 'class': 'etp-health-card' + (healthy ? ' is-healthy' : ' needs-attention') }, [
				E('div', { 'class': 'etp-connection-state' }, [
					E('span', { 'class': 'etp-state-dot ' + (healthy ? 'is-connected' : 'is-warning'), 'aria-hidden': 'true' }),
					E('div', [
						E('h3', healthy ? _('Connection looks healthy') : _('Connection needs attention')),
						E('p', healthy
							? _('EasyTier is running and the tunnel interface is available.')
							: _('Review the checks below, then restart the connection if needed.'))
					])
				]),
				E('dl', { 'class': 'etp-detail-list' }, [
					E('div', [ E('dt', _('Connection service')), E('dd', status.running ? _('Running') : _('Stopped')) ]),
					E('div', [ E('dt', _('Tunnel interface')), E('dd', { 'class': 'etp-mono' }, interfaces.join(', ') || _('Not available')) ])
				]),
				status.token_present ? E('button', {
					'class': 'btn cbi-button cbi-button-action',
					'click': ui.createHandlerFn(this, 'handleRestart')
				}, _('Restart connection')) : ''
			].filter(Boolean)),
			E('section', { 'class': 'etp-activity-card' }, [
				E('div', { 'class': 'etp-section-heading' }, [
					E('div', [
						E('h3', _('Recent activity')),
						E('p', _('Use these messages when diagnosing a connection problem.'))
					]),
					E('div', { 'class': 'etp-log-controls' }, [
					E('label', { 'for': 'easytier-pro-log-lines' }, _('Lines: ')),
					E('select', { 'id': 'easytier-pro-log-lines', 'class': 'cbi-input-select' }, [
						E('option', { 'value': '100' }, '100'),
						E('option', { 'value': '200', 'selected': '' }, '200'),
						E('option', { 'value': '500' }, '500')
					]), ' ',
					E('button', { 'class': 'btn cbi-button cbi-button-action', 'click': ui.createHandlerFn(this, 'handleRefresh') }, _('Refresh'))
					])
				]),
				E('pre', {
					'id': 'easytier-pro-log-output',
					'class': 'etp-log-output'
				}, logs || _('No matching log entries.'))
			]),
			E('details', { 'class': 'etp-technical-details' }, [
				E('summary', _('About diagnostic data')),
				E('p', _('Recent entries are limited to 64 KiB. Enrollment tokens, authorization headers, and token-shaped values are removed before logs reach the browser.'))
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
