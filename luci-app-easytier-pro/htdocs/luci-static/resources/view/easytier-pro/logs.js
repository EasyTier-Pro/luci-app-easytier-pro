'use strict';
'require view';
'require ui';
'require easytier-pro.api as api';

return view.extend({
	lineCount: 200,

	load: function() {
		return L.resolveDefault(api.logs(this.lineCount), { ok: false, logs: '' });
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

	render: function(data) {
		var logs = data && data.ok !== false ? (data.logs || '') : '';
		return E([
			E('h2', _('EasyTier Pro logs')),
			E('p', _('Recent system-log entries are filtered and capped at 64 KiB. Enrollment tokens, bearer headers, and JWT-shaped values are redacted.')),
			E('div', { 'class': 'cbi-section' }, [
				E('p', [
					E('label', { 'for': 'easytier-pro-log-lines' }, _('Lines: ')),
					E('select', { 'id': 'easytier-pro-log-lines', 'class': 'cbi-input-select' }, [
						E('option', { 'value': '100' }, '100'),
						E('option', { 'value': '200', 'selected': '' }, '200'),
						E('option', { 'value': '500' }, '500')
					]), ' ',
					E('button', { 'class': 'btn cbi-button cbi-button-action', 'click': ui.createHandlerFn(this, 'handleRefresh') }, _('Refresh'))
				]),
				E('pre', {
					'id': 'easytier-pro-log-output',
					'style': 'max-height:60vh;overflow:auto;white-space:pre-wrap;word-break:break-word'
				}, logs || _('No matching log entries.'))
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
