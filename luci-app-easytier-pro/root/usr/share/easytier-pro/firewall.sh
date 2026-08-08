#!/bin/sh

ETP_LIB_DIR="${ETP_LIB_DIR:-/usr/share/easytier-pro}"
. "$ETP_LIB_DIR/common.sh"

etp_firewall_devices() {
	local cli="$ETP_INSTALL_DIR/easytier-cli" info_file error_file devices_file
	[ -x "$cli" ] || return 1
	info_file="$(mktemp "$ETP_RUN_DIR/.node-info.XXXXXX")" || return 1
	error_file="$(mktemp "$ETP_RUN_DIR/.node-error.XXXXXX")" || {
		rm -f "$info_file"
		return 1
	}
	devices_file="$(mktemp "$ETP_RUN_DIR/.node-devices.XXXXXX")" || {
		rm -f "$info_file" "$error_file"
		return 1
	}
	if "$cli" -p "$ETP_RPC_PORTAL" -o json node info >"$info_file" 2>"$error_file"; then
		if ! etp_runtime_devices_from_info "$info_file" >"$devices_file"; then
			rm -f "$info_file" "$error_file" "$devices_file"
			return 1
		fi
	elif [ ! -s "$info_file" ] && \
		[ "$(cat "$error_file")" = 'Error: no running instances found' ]; then
		: >"$devices_file"
	else
		rm -f "$info_file" "$error_file" "$devices_file"
		return 1
	fi
	cat "$devices_file" || {
		rm -f "$info_file" "$error_file" "$devices_file"
		return 1
	}
	rm -f "$info_file" "$error_file" "$devices_file"
}

etp_firewall_reload() {
	/etc/init.d/firewall reload >/dev/null 2>&1
}

etp_firewall_clear() {
	local changed=0
	for section in easytier_pro easytier_pro_to_lan lan_to_easytier_pro; do
		if uci -q get "firewall.$section" >/dev/null; then
			uci -q delete "firewall.$section" || return 1
			changed=1
		fi
	done
	if [ "$changed" -eq 1 ]; then
		uci -q commit firewall || return 1
	fi
	etp_firewall_reload || return 1
}

etp_firewall_sync() {
	local devices dev input_policy
	etp_prepare_dirs || return 1
	etp_load_config
	devices="$(etp_firewall_devices)" || return 1
	if [ -z "$devices" ]; then
		etp_firewall_clear || return 1
		return 0
	fi

	input_policy='REJECT'
	[ "$ETP_ALLOW_ROUTER_ACCESS" = 1 ] && input_policy='ACCEPT'

	uci -q batch <<-EOF
		delete firewall.easytier_pro
		set firewall.easytier_pro=zone
		set firewall.easytier_pro.name='easytier_pro'
		set firewall.easytier_pro.input='$input_policy'
		set firewall.easytier_pro.output='ACCEPT'
		set firewall.easytier_pro.forward='REJECT'
		set firewall.easytier_pro.masq='0'
		delete firewall.easytier_pro_to_lan
		delete firewall.lan_to_easytier_pro
	EOF
	for dev in $devices; do
		uci -q add_list "firewall.easytier_pro.device=$dev" || return 1
	done
	if [ "$ETP_FORWARD_TO_LAN" = 1 ]; then
		uci -q set firewall.easytier_pro_to_lan=forwarding
		uci -q set firewall.easytier_pro_to_lan.src='easytier_pro'
		uci -q set "firewall.easytier_pro_to_lan.dest=$ETP_LAN_ZONE"
	fi
	if [ "$ETP_FORWARD_FROM_LAN" = 1 ]; then
		uci -q set firewall.lan_to_easytier_pro=forwarding
		uci -q set "firewall.lan_to_easytier_pro.src=$ETP_LAN_ZONE"
		uci -q set firewall.lan_to_easytier_pro.dest='easytier_pro'
	fi
	uci -q commit firewall || return 1
	/etc/init.d/firewall reload >/dev/null 2>&1 || return 1
}

case "${1:-}" in
	sync) etp_firewall_sync ;;
	clear) etp_firewall_clear ;;
esac
