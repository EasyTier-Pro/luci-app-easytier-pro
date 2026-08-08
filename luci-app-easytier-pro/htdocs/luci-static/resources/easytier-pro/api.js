'use strict';
'require baseclass';
'require rpc';

var callStatus = rpc.declare({ object: 'luci.easytier-pro', method: 'status', expect: {} });
var callLocalSummary = rpc.declare({ object: 'luci.easytier-pro', method: 'local_summary', expect: {} });
var callServiceAction = rpc.declare({ object: 'luci.easytier-pro', method: 'service_action', params: [ 'action' ], expect: {} });
var callApplySettings = rpc.declare({ object: 'luci.easytier-pro', method: 'apply_settings', expect: {} });
var callConnectToken = rpc.declare({ object: 'luci.easytier-pro', method: 'connect_token', params: [ 'bootstrap_token', 'config_server' ], expect: {} });
var callDisconnect = rpc.declare({ object: 'luci.easytier-pro', method: 'disconnect', expect: {} });
var callAuthStatus = rpc.declare({ object: 'luci.easytier-pro', method: 'auth_status', expect: {} });
var callAuthStart = rpc.declare({ object: 'luci.easytier-pro', method: 'auth_start', expect: {} });
var callAuthPoll = rpc.declare({ object: 'luci.easytier-pro', method: 'auth_poll', expect: {} });
var callAuthMe = rpc.declare({ object: 'luci.easytier-pro', method: 'auth_me', expect: {} });
var callAuthLogout = rpc.declare({ object: 'luci.easytier-pro', method: 'auth_logout', expect: {} });
var callWorkspaceEnrollmentOptions = rpc.declare({ object: 'luci.easytier-pro', method: 'workspace_enrollment_options', params: [ 'workspace_id' ], expect: {} });
var callWorkspaceActivate = rpc.declare({ object: 'luci.easytier-pro', method: 'workspace_activate', params: [ 'workspace_id', 'enrollment_mode', 'enrollment_key_id' ], expect: {} });
var callConnectionChangeStatus = rpc.declare({ object: 'luci.easytier-pro', method: 'connection_change_status', params: [ 'operation_id' ], expect: {} });
var callNetworkList = rpc.declare({ object: 'luci.easytier-pro', method: 'network_list', expect: {} });
var callNetworkNodes = rpc.declare({ object: 'luci.easytier-pro', method: 'network_nodes', params: [ 'network_id' ], expect: {} });
var callNetworkJoin = rpc.declare({ object: 'luci.easytier-pro', method: 'network_join', params: [ 'network_id' ], expect: {} });
var callNetworkLeave = rpc.declare({ object: 'luci.easytier-pro', method: 'network_leave', params: [ 'network_id' ], expect: {} });
var callDownloadStart = rpc.declare({ object: 'luci.easytier-pro', method: 'download_start', expect: {} });
var callDownloadStatus = rpc.declare({ object: 'luci.easytier-pro', method: 'download_status', expect: {} });
var callFirewallSync = rpc.declare({ object: 'luci.easytier-pro', method: 'firewall_sync', expect: {} });
var callLogs = rpc.declare({ object: 'luci.easytier-pro', method: 'logs', params: [ 'lines' ], expect: {} });

var errorMessages = {
	access_denied: _('Console denied this operation.'),
	account_lookup_failed: _('Signed in, but the Console account could not be loaded.'),
	connection_change_busy: _('Another router setup is already running.'),
	connection_change_interrupted: _('Router setup was interrupted before it finished. Try again.'),
	connection_change_not_found: _('Router setup progress is no longer available.'),
	connection_change_start_failed: _('Unable to start router setup in the background.'),
	console_unreachable: _('Unable to reach EasyTier Console.'),
	core_not_installed: _('Install the EasyTier runtime first.'),
	device_auth_failed: _('Device authorization failed.'),
	download_busy: _('An update is already running.'),
	enrollment_choice_required: _('Select an enrollment key option.'),
	enrollment_failed: _('Unable to create the router enrollment key.'),
	enrollment_key_unavailable: _('The selected enrollment key is no longer available.'),
	enrollment_lookup_failed: _('Unable to load enrollment keys from EasyTier Console.'),
	expired_token: _('The device code has expired.'),
	firewall_sync_failed: _('Unable to update the EasyTier firewall zone.'),
	invalid_action: _('The requested service action is invalid.'),
	invalid_auth_state: _('Device authorization state is invalid. Start sign-in again.'),
	invalid_bootstrap_token: _('Enter a valid device enrollment token.'),
	invalid_config_server: _('The configuration server URL is invalid.'),
	invalid_enrollment_mode: _('Select how this router should use an enrollment key.'),
	invalid_console_response: _('EasyTier Console returned an invalid response.'),
	invalid_console_url: _('The Console URL is invalid.'),
	invalid_install_dir: _('The runtime install directory is invalid.'),
	invalid_lan_zone: _('The LAN firewall zone name is invalid.'),
	invalid_network: _('Select a valid network.'),
	invalid_request: _('The router rejected the invalid request.'),
	invalid_workspace: _('Select a valid Console workspace.'),
	network_join_failed: _('Unable to join this router to the network.'),
	network_leave_failed: _('Unable to remove this router from the network.'),
	network_lookup_failed: _('Unable to load networks from EasyTier Console.'),
	node_lookup_failed: _('Unable to load network nodes from EasyTier Console.'),
	no_bootstrap_token: _('Connect this router first.'),
	no_device_auth: _('Start Console sign-in first.'),
	no_workspace: _('Select a Console workspace first.'),
	not_authenticated: _('Sign in to EasyTier Console first.'),
	release_lookup_failed: _('Unable to load the stable EasyTier release.'),
	router_not_enrolled: _('Start EasyTier Pro and wait for this router to enroll first.'),
	service_not_running: _('EasyTier Pro is not running.'),
	service_restart_failed: _('EasyTier Pro failed to restart.'),
	service_start_failed: _('EasyTier Pro failed to start.'),
	state_unavailable: _('Router state storage is unavailable.'),
	uci_write_failed: _('Unable to save the router configuration.'),
	workspace_access_denied: _('This account cannot use the selected workspace.')
};

function requireOk(result) {
	if (result && result.ok !== false)
		return result;

	var code = result && result.error ? result.error : 'unknown_error';
	var message = errorMessages[code] || (result && result.message) || _('Operation failed: %s').format(code);
	throw new Error(message);
}

return baseclass.extend({
	status: callStatus,
	localSummary: callLocalSummary,
	serviceAction: callServiceAction,
	applySettings: callApplySettings,
	connectToken: callConnectToken,
	disconnect: callDisconnect,
	authStatus: callAuthStatus,
	authStart: callAuthStart,
	authPoll: callAuthPoll,
	authMe: callAuthMe,
	authLogout: callAuthLogout,
	workspaceEnrollmentOptions: callWorkspaceEnrollmentOptions,
	workspaceActivate: callWorkspaceActivate,
	connectionChangeStatus: callConnectionChangeStatus,
	networkList: callNetworkList,
	networkNodes: callNetworkNodes,
	networkJoin: callNetworkJoin,
	networkLeave: callNetworkLeave,
	downloadStart: callDownloadStart,
	downloadStatus: callDownloadStatus,
	firewallSync: callFirewallSync,
	logs: callLogs,
	requireOk: requireOk
});
