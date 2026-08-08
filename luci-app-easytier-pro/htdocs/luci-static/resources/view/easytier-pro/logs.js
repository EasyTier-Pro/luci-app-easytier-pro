'use strict';
'require view';
'require ui';
'require easytier-pro.api as api';

function detailRow(label, value) {
	return E('tr', { 'class': 'tr' }, [
		E('td', { 'class': 'td' }, label),
		E('td', { 'class': 'td' }, value)
	]);
}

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
			ui.addNotification(null, E('p', [ error.message || String(error) ]), 'error');
		});
	},

	handleRestart: function() {
		return api.serviceAction('restart').then(api.requireOk).then(function() {
			ui.addNotification(null, E('p', _('The connection restarted successfully.')), 'info');
			window.setTimeout(function() { window.location.reload(); }, 800);
		}).catch(function(error) {
			ui.addNotification(null, E('p', [ error.message || String(error) ]), 'error');
		});
	},

	render: function(data) {
		var status = data[0] || {};
		var summary = data[1] || {};
		var logResult = data[2] || {};
		var logs = logResult.ok !== false ? (logResult.logs || '') : '';
		var interfaces = Array.isArray(summary.interfaces) ? summary.interfaces.filter(Boolean) : [];
		var healthy = status.running && interfaces.length > 0;

		return E('div', [
			E('h2', _('Diagnostics')),
			E('div', { 'class': 'cbi-map-descr' }, _('Check the connection and review recent activity when something does not work as expected.')),
			E('div', { 'class': 'alert-message ' + (healthy ? 'success' : 'warning') }, healthy
				? _('Connection looks healthy. EasyTier is running and a tunnel interface is available.')
				: _('Connection needs attention. Review the status and recent activity below.')),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', _('Connection status')),
				E('table', { 'class': 'table' }, [
					detailRow(_('Connection service'), status.running ? _('Running') : _('Stopped')),
					detailRow(_('Tunnel interface'), [ interfaces.join(', ') || _('Not available') ])
				]),
				status.token_present ? E('div', { 'class': 'cbi-page-actions' }, [
					E('button', {
						'class': 'btn cbi-button cbi-button-action',
						'click': ui.createHandlerFn(this, 'handleRestart')
					}, _('Restart connection'))
				]) : ''
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', _('Recent activity')),
				E('div', { 'class': 'cbi-section-descr' }, _('Use these messages when diagnosing a connection problem.')),
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title', 'for': 'easytier-pro-log-lines' }, _('Lines')),
					E('div', { 'class': 'cbi-value-field' }, [
						E('select', { 'id': 'easytier-pro-log-lines', 'class': 'cbi-input-select' }, [
							E('option', { 'value': '100' }, '100'),
							E('option', { 'value': '200', 'selected': '' }, '200'),
							E('option', { 'value': '500' }, '500')
						]), ' ',
						E('button', {
							'class': 'btn cbi-button cbi-button-action',
							'click': ui.createHandlerFn(this, 'handleRefresh')
						}, _('Refresh'))
					])
				]),
				E('pre', {
					'id': 'easytier-pro-log-output',
					'class': 'command-output'
				}, [ logs || _('No matching log entries.') ])
			]),
			E('details', { 'class': 'cbi-section' }, [
				E('summary', _('About diagnostic data')),
				E('p', _('Recent entries are limited to 64 KiB. Enrollment tokens, authorization headers, and token-shaped values are removed before logs reach the browser.'))
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
