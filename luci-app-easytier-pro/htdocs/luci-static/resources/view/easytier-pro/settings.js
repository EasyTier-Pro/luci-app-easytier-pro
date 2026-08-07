'use strict';
'require view';
'require form';
'require ui';
'require easytier-pro.api as api';

return view.extend({
	render: function() {
		var m = new form.Map('easytier-pro', _('EasyTier Pro settings'),
			_('Only non-secret settings are stored in UCI. Device and OAuth tokens live in root-only files.'));
		var s = m.section(form.NamedSection, 'main', 'main', _('Runtime'));
		var o;

		s.anonymous = true;
		o = s.option(form.Flag, 'enabled', _('Start at boot'));
		o.default = '0';
		o.rmempty = false;

		o = s.option(form.Value, 'console_url', _('Console API URL'));
		o.default = 'https://api.console.easytier.net';
		o.rmempty = false;
		o.validate = function(sectionId, value) {
			if (/^https:\/\/[^\s/]+/.test(value) || /^http:\/\/[^\s/]+/.test(value))
				return true;
			return _('Enter an HTTP or HTTPS URL. HTTP also requires the insecure toggle below.');
		};

		o = s.option(form.Flag, 'allow_insecure_console', _('Allow insecure HTTP Console'));
		o.default = '0';
		o.rmempty = false;
		o.description = _('Keep disabled in production. This does not disable TLS certificate verification for HTTPS.');

		o = s.option(form.Value, 'config_server', _('Configuration server'));
		o.placeholder = 'tcp://example.com:22020';
		o.description = _('Normally populated from the Console stable-release response.');

		o = s.option(form.Value, 'install_dir', _('Runtime install directory'));
		o.default = '/usr/lib/easytier-pro';
		o.rmempty = false;
		o.validate = function(sectionId, value) {
			if (/^\/(?!$)(?!.*\.\.)[^\r\n]+$/.test(value))
				return true;
			return _('Enter a safe absolute directory path.');
		};

		s = m.section(form.NamedSection, 'main', 'main', _('Firewall'));
		s.anonymous = true;
		o = s.option(form.Flag, 'allow_router_access', _('Allow EasyTier peers to access this router'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Flag, 'forward_to_lan', _('Allow EasyTier peers to access LAN'));
		o.default = '0';
		o.rmempty = false;
		o.description = _('Off by default. Enables forwarding from the EasyTier zone to the selected LAN zone.');

		o = s.option(form.Flag, 'forward_from_lan', _('Allow LAN devices to access EasyTier'));
		o.default = '0';
		o.rmempty = false;
		o.description = _('Off by default. Enables forwarding from the selected LAN zone to EasyTier.');

		o = s.option(form.Value, 'lan_zone', _('LAN firewall zone'));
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
