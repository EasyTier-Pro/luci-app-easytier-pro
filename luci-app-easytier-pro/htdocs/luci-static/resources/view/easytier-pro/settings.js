'use strict';
'require view';
'require form';
'require ui';
'require easytier-pro.api as api';
'require easytier-pro.ui as etui';

return view.extend({
	render: function() {
		etui.ensureStyles();
		var m = new form.Map('easytier-pro', _('EasyTier Pro settings'),
			_('Choose what this router can reach. Most people can keep the default settings.'));
		var s = m.section(form.NamedSection, 'main', 'main', _('Connection settings'));
		var o;

		s.anonymous = true;
		s.tab('everyday', _('Everyday settings'), _('Common connection and sharing options.'));
		s.tab('advanced', _('Advanced'), _('Custom Console and firewall values for managed networks.'));

		o = s.taboption('everyday', form.Flag, 'enabled', _('Connect automatically after reboot'));
		o.default = '0';
		o.rmempty = false;
		o.description = _('Reconnect this router automatically whenever OpenWrt starts.');

		o = s.taboption('everyday', form.Flag, 'allow_router_access', _('Let EasyTier devices access this router'));
		o.default = '1';
		o.rmempty = false;
		o.description = _('Allows trusted EasyTier devices to open services on this router, such as LuCI or SSH.');

		o = s.taboption('everyday', form.Flag, 'forward_to_lan', _('Let EasyTier devices access the LAN'));
		o.default = '0';
		o.rmempty = false;
		o.description = _('Allows trusted EasyTier devices to reach computers and other devices behind this router.');

		o = s.taboption('everyday', form.Flag, 'forward_from_lan', _('Let LAN devices access EasyTier'));
		o.default = '0';
		o.rmempty = false;
		o.description = _('Allows devices behind this router to initiate connections to your EasyTier network.');

		o = s.taboption('advanced', form.Value, 'console_url', _('Console API URL'));
		o.default = 'https://api.console.easytier.net';
		o.rmempty = false;
		o.validate = function(sectionId, value) {
			if (/^https:\/\/[^\s/]+/.test(value) || /^http:\/\/[^\s/]+/.test(value))
				return true;
			return _('Enter an HTTP or HTTPS URL. HTTP also requires the insecure toggle below.');
		};

		o = s.taboption('advanced', form.Flag, 'allow_insecure_console', _('Allow insecure HTTP Console'));
		o.default = '0';
		o.rmempty = false;
		o.description = _('Keep disabled in production. This does not disable TLS certificate verification for HTTPS.');

		o = s.taboption('advanced', form.Value, 'config_server', _('Configuration server'));
		o.placeholder = 'tcp://example.com:22020';
		o.description = _('Normally populated from the Console stable-release response.');

		o = s.taboption('advanced', form.Value, 'install_dir', _('Runtime install directory'));
		o.default = '/usr/lib/easytier-pro';
		o.rmempty = false;
		o.validate = function(sectionId, value) {
			if (/^\/(?!$)(?!.*\.\.)[^\r\n]+$/.test(value))
				return true;
			return _('Enter a safe absolute directory path.');
		};

		o = s.taboption('advanced', form.Value, 'lan_zone', _('LAN firewall zone'));
		o.default = 'lan';
		o.rmempty = false;
		o.validate = function(sectionId, value) {
			return /^[A-Za-z0-9_-]+$/.test(value) ? true : _('Enter a valid firewall zone name.');
		};

		m.on_after_commit = function() {
			return api.applySettings().then(api.requireOk).catch(function(error) {
				ui.addNotification(null, E('p', error.message || String(error)), 'error');
				throw error;
			});
		};
		return m.render();
	}
});
