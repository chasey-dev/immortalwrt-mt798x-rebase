// SPDX-License-Identifier: GPL-2.0-or-later
'use strict';

import { sha256, sha256_file } from 'digest';
import * as datconf from 'datconf';
import { defs } from 'mtwifi.defaults';
import * as driver from 'mtwifi.driver';
import { log } from 'mtwifi.utils';

// Build the radio state that netifd passes back on the next setup.
// The hash covers settings that require full setup, including interface networks
// and disabled AP slots. apply() compares live fields against the DAT and uses
// the per-AP thresholds in hooks for RSSI options that have no DAT fields.
export function get_state(data, dev) {
	let radio = { ...data.config };
	for (let field, rule in defs.QUICK_DEVICE_CFGS)
		delete radio[rule.option];

	let interfaces = [];
	let hooks = {};
	for (let idx, iface in data.interfaces) {
		let config = { ...iface.config };
		if (config.mode == 'ap' && iface.mtwifi_ifname && !config.disabled) {
			// An entry in hooks also identifies an enabled AP for iwpriv.
			hooks[iface.mtwifi_ifname] = driver.get_ap_runtime_settings(config);
			for (let option in keys(defs.IWPRIV_AP_CFGS))
				delete config[option];
			for (let field, rule in defs.QUICK_AP_CFGS)
				delete config[rule.option];
		}
		push(interfaces, { ...iface, config });
	}
	return { config_hash: sha256(sprintf('%J', [dev, radio, interfaces])), hooks };
};

// Check whether the AP ioctl can apply this DAT value to the selected BSS.
// Fall back to full setup when the ioctl would change its meaning or scope.
function validate(field, value, old, dat, slot) {
	switch (field) {
	case 'WPAPSK':
		let auth = datconf.get_indexed_value(dat.AuthMode, slot);
		if (length(value) < 8 || index(value, "\0") >= 0 || match(value, /[\r\n]/))
			return false;
		if (auth == 'WPA3PSK' || auth == 'WPA2PSKWPA3PSK')
			return length(value) <= 63;
		return index(['WPAPSK', 'WPA2PSK', 'WPAPSKWPA2PSK'], auth) >= 0 &&
		       (length(value) <= 63 || match(value, /^[[:xdigit:]]{64}$/));

	case 'RekeyInterval':
		// The ioctl switches the BSS to time-based rekeying.
		return datconf.get_indexed_value(dat.RekeyMethod, slot) == 'TIME' &&
		       +value >= 10 && +value < 0x3ffffff;

	case 'RTSThreshold':
		// Non-DBDC profiles share the first BSS's RTS threshold.
		return (dat.BssidNum == 1 || old.DBDC_MODE == '1') && +value >= 1 && +value <= 0xfffff;
	}
	return true;
}

// Check whether U-APSD can be updated on one AP.
// The converter writes APSDCapable, but the driver reads UAPSDCapable first.
// An enabled APCLI can also inherit the main AP's setting during full setup.
function validate_uapsd(dev, old, devices) {
	if (exists(old, 'UAPSDCapable') || +old.ApCliEnable)
		return false;
	if (old.DBDC_MODE != '1')
		return true;
	for (let name, sibling in devices) {
		if (sibling.INDEX != dev.INDEX || sibling.mainidx != dev.mainidx ||
		    sibling.profile_path == dev.profile_path)
			continue;
		let ctx = datconf.open(sibling.profile_path);
		if (!ctx)
			return false;

		// DBDC only merges APSDCapable when both profiles contain it.
		let legacy_ap_only = ctx.get('APSDCapable') != null &&
		                     ctx.get('UAPSDCapable') == null &&
		                     !+ctx.get('ApCliEnable');
		ctx.close();
		if (!legacy_ap_only)
			return false;
	}
	return true;
}

// Queue the ACL changes for one BSS.
// Each ioctl rechecks associated stations. Apply new restrictions before
// lifting old ones, and populate the list before enabling its policy.
function add_acl_commands(commands, vif, old, dat, slot, handled) {
	let list_key = 'AccessControlList' + slot;
	let policy_key = 'AccessPolicy' + slot;
	let policy = dat[policy_key];
	let list_changed = old[list_key] !== dat[list_key];
	let policy_changed = old[policy_key] !== policy;

	if (!list_changed && !policy_changed)
		return true;
	if (!vif)
		return false;

	if (policy_changed && policy == '0')
		push(commands, [vif, 'AccessPolicy', policy]);

	if (list_changed) {
		// Replacing entries while switching between allow and deny needs full setup.
		if (policy_changed && +old[policy_key] && policy != '0')
			return false;

		let before = old[list_key] ? split(lc(old[list_key]), ';') : [];
		let after = dat[list_key] ? split(lc(dat[list_key]), ';') : [];
		let added = filter(after, mac => index(before, mac) < 0);
		let removed = filter(before, mac => index(after, mac) < 0);
		let deny = policy == '2';

		// mt_wifi's oid.h sets MAX_NUMBER_OF_ACL to 129 with MT7986, MT7916
		// or MT7981 defined, and 64 otherwise. Use the common limit because
		// ACLAddEntry can stop mid-batch when the table fills.
		const acl_limit = 64;
		if (length(before) > acl_limit || length(after) > acl_limit ||
		    (deny && length(before) + length(added) > acl_limit))
			return false;

		// Both setters skip malformed addresses. ACLDelEntry uses all-zero as a deletion marker.
		for (let mac in [...before, ...after]) {
			if (!match(mac, /^([[:xdigit:]]{2}:){5}[[:xdigit:]]{2}$/) || mac == '00:00:00:00:00:00')
				return false;
		}

		if (deny && length(added))
			push(commands, [vif, 'ACLAddEntry', join(';', added)]);
		if (length(removed))
			push(commands, [vif, 'ACLDelEntry', join(';', removed)]);
		if (!deny && length(added))
			push(commands, [vif, 'ACLAddEntry', join(';', added)]);
		handled[list_key] = true;
	}

	if (policy_changed) {
		if (policy != '0')
			push(commands, [vif, 'AccessPolicy', policy]);
		handled[policy_key] = true;
	}
	return true;
}

// Apply live changes to a running radio, or return false to request full setup.
// Compare the DAT on disk with the profile generated from the netifd request.
// All changed keys must be accounted for before issuing the first ioctl.
export function apply(data, devices, old, dat, changed, state) {
	let dev = devices[data.device];
	let previous = data.data;

	// A first setup or a change outside the live fields requires full setup.
	if (previous?.config_hash !== state.config_hash)
		return false;

	let active = driver.scan_related_vifs(dev);
	let enabled = filter(values(data.interfaces), iface => !iface.config.disabled);
	if (length(active) != length(enabled))
		return false;
	for (let iface in enabled)
		if (index(active, iface.mtwifi_ifname) < 0)
			return false;

	let commands = [];
	for (let vif, settings in state.hooks) {
		for (let key, value in settings) {
			if (value !== previous.hooks[vif][key])
				push(commands, [vif, key, value]);
		}
	}

	let handled = {};
	for (let field, rule in defs.QUICK_DEVICE_CFGS) {
		if (index(changed, field) < 0)
			continue;
		if (!state.hooks[dev.main_ifname])
			return false;

		// An associated APCLI can determine the operating channel.
		if (field == 'Channel' && (length(state.hooks) != length(active) ||
		    dat.AutoChannelSelect != '0' || !match(dat.Channel, /^[1-9][0-9]*$/) || +dat.Channel > 255))
			return false;
		if (field == 'TxPower' && (+dat.TxPower < 1 || +dat.TxPower > 100))
			return false;
		push(commands, [dev.main_ifname, rule.command ?? field, dat[field]]);
		handled[field] = true;
	}

	if (index(changed, 'APSDCapable') >= 0 && !validate_uapsd(dev, old, devices))
		return false;

	for (let slot = 0; slot < dat.BssidNum; slot++) {
		let vif = dev.ext_ifname + slot;
		let refresh_ssid = false;

		// For example, ra1 uses AccessPolicy1, SSID2 and the second token
		// in HideSSID. A disabled ra0 still occupies the first slot.
		if (!add_acl_commands(commands, state.hooks[vif] ? vif : null, old, dat, slot, handled))
			return false;

		for (let field, rule in defs.QUICK_AP_CFGS) {
			if (exists(defs.VIF_ACL, field))
				continue;
			let numbered = exists(defs.VIF_CFGS_IDX, field);
			let key = numbered ? field + (slot + 1) : field;
			if (index(changed, key) < 0)
				continue;
			let before = numbered ? old[key] : datconf.get_indexed_value(old[key], slot);
			let value = numbered ? dat[key] : datconf.get_indexed_value(dat[key], slot);
			if (value === before)
				continue;
			if (!state.hooks[vif] || !validate(field, value, old, dat, slot))
				return false;
			handled[key] = true;
			if (field != 'SSID')
				push(commands, [vif, rule.command ?? field, value]);
			if (rule.refresh_ssid)
				refresh_ssid = true;
		}

		// The SSID ioctl restarts this BSS. Send it once after its key and beacon changes.
		if (refresh_ssid) {
			let ssid = dat['SSID' + (slot + 1)];
			if (!length(ssid) || length(ssid) > 32 || index(ssid, "\0") >= 0 || match(ssid, /[\r\n]/))
				return false;
			push(commands, [vif, 'SSID', ssid]);
		}
	}

	if (length(handled) != length(changed))
		return false;
	// An explicit reconf with no changes runs the regular setup. Reordering
	// an ACL changes the DAT even though the driver needs no ioctl.
	if (!length(changed) && !length(commands))
		return false;

	// An external DAT edit invalidates the comparison with the running driver,
	// even when an ACL reorder needs only a DAT write.
	if (previous.profile_hash !== sha256_file(dev.profile_path))
		return false;

	for (let cmd in commands) {
		if (!driver.exec_iwpriv(...cmd)) {
			log.warn(`[Quick settings] ${cmd[0]}: ${cmd[1]} failed, applying full profile`);
			return false;
		}
	}

	let iwpriv = map(commands, cmd => cmd[0] + '/' + cmd[1]);
	log.debug(`[Quick settings] ${data.device} matched DAT=[${join(', ', changed)}] iwpriv=[${join(', ', iwpriv)}]`);
	return true;
};
