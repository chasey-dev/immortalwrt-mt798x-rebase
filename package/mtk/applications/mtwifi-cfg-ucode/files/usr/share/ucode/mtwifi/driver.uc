/*
 * Copyright (C) 2025  chasey-dev <ellenyoung0912@gmail.com>
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation; either version 2 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program; if not, write to the Free Software
 * Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA  02110-1301, USA.
 */
'use strict';

import { log } from 'mtwifi.utils';
import { defs } from 'mtwifi.defaults';
import * as fs from 'fs';

// ==========================================
// iface Operations
// ==========================================

// timeout waiting for iface
export function wait_for_iface(ifname) {
	if (!ifname) return false;
	let max_retries = 20;

	let sys_path = `/sys/class/net/${ifname}`;

	for (let i = 0; i < max_retries; i++) {
		if (fs.access(sys_path)) {
			return true;
		}
		sleep(100);
	}
    log.error(`[Driver] Timeout waiting for ${ifname}`);
	return false;
};

// set vif up
export function ifup(ifname) {
	if (wait_for_iface(ifname)) {
		system(`ifconfig ${ifname} up`);
		log.notice(`[Driver] ifconfig up ${ifname}`);
	}
};

// set vif down
export function ifdown(ifname) {
	if (wait_for_iface(ifname)) {
		system(`ifconfig ${ifname} down`);
		log.notice(`[Driver] ifconfig down ${ifname}`);
	}
};

// get port status
export function get_vif_status(ifname) {
	let flags = fs.readfile(`/sys/class/net/${ifname}/flags`);
	// return 1:UP, 0:DOWN / not exist
	return (flags & 0x1);
};

// check if vif is inited
export function is_vif_inited(ifname){
	let vif_path = `/sys/class/net/${ifname}/address`;
	if (!fs.access(vif_path)) {
		// stay true if not exist, to prevent later operations
		log.error(`[Driver] is_vif_inited: ${ifname} not found!!!`);
		return true;
	}

	let mac = trim(fs.readfile(vif_path));
	let is_inited = mac && mac != "00:00:00:00:00:00";

	log.debug(`[Driver] is_vif_inited: ${ifname}, mac: ${mac}, is_inited: ${is_inited}`);
	return is_inited;
};

// scan all active vifs belongs to current device
// use to find vifs needed to be DOWN
export function scan_related_vifs(dev) {
	let sys_ifs = fs.lsdir("/sys/class/net");
	let targets = [];

	// regex expressions:
	// main_ifname (ra0) -> ^ra0$
	// ext_ifname (ra)   -> ^ra[0-9]+$
	// apcli_ifname (apcli) -> ^apcli[0-9]+$

	let patterns = [];

	if (dev.main_ifname)
		push(patterns, regexp(`^${dev.main_ifname}$`));

	if (dev.ext_ifname)
		push(patterns, regexp(`^${dev.ext_ifname}[0-9]+$`));

	if (dev.apcli_ifname) 
		push(patterns, regexp(`^${dev.apcli_ifname}[0-9]+$`));

	for (let ifname in sys_ifs) {
		if (get_vif_status(ifname)) {
			for (let pat in patterns) {
				if (match(ifname, pat)) {
					push(targets, ifname);
					break;
				}
			}
		}
	}
	return targets;
};

// ==========================================
// Driver Operations (modules / iwpriv)
// ==========================================

// ! this is DOWN sequence !
const DRIVERS = ["mtk_warp_proxy", "mtk_warp", "mt_wifi"];

// check if drivers were installed as modules
export function is_kmod() {
	if (!fs.access(`/sys/module/mt_wifi`)) {
		log.error(`[Driver] mt_wifi is buit-in. Install as kmod(s)!!`);
		return false;
	}

	return true;
};

// hard reset driver modules
export function reload() {	
	// uninstall
	for (let drv in DRIVERS) system(`rmmod ${drv}`);
	log.notice("[Driver] Removing Kernel Modules...");

	sleep(2000);

	// install
	for (let drv in reverse(DRIVERS)) system(`modprobe ${drv}`);
	log.notice("[Driver] Installing Kernel Modules...");

	sleep(1000);
};

// Set one driver field with iwpriv and report whether the command succeeded.
// Pass key=value as one argument to preserve literal SSIDs and passphrases.
// Omit the value from the log because WPAPSK carries the AP's key.
export function exec_iwpriv(ifname, key, val) {
	log.debug(`[iwpriv] ${ifname} set ${key}`);
	return system(["iwpriv", ifname, "set", `${key}=${val}`]) === 0;
};

// trigger ApCli reconnect
export function trigger_apcli(ifname) {
	exec_iwpriv(ifname, "ApCliEnable", "1");
	exec_iwpriv(ifname, "ApCliAutoConnect", "3");
};

// ==========================================
// Special HW Logics
// ==========================================

// init DBDC main card
// in DBDC cards, init main card first,
// set main iface DOWN and UP
export function init_dbdc_card(ifname) {
	log.notice(`[Driver] Init main vif of DBDC main card: ${ifname}...`);
	ifup(ifname);
	sleep(1000);
	ifdown(ifname);
	log.notice(`[Driver] Init main vif of DBDC main card done!!!`);
};

// Get the AP's RSSI thresholds keyed by iwpriv command.
// netifd keeps these values per interface so the next setup can tell which
// thresholds changed even though the DAT has no corresponding fields.
export function get_ap_runtime_settings(config) {
	let settings = {};
	for (let option, def in defs.IWPRIV_AP_CFGS)
		settings[def[0]] = '' + (config[option] || def[1]);
	return settings;
};

// Apply AP RSSI thresholds or trigger the APCLI connection after interface setup.
export function apply_runtime_hooks(iface_cfg, mtwifi_ifname) {
	switch(iface_cfg.mode) {
		case "ap":
			for (let key, val in get_ap_runtime_settings(iface_cfg))
				exec_iwpriv(mtwifi_ifname, key, val);
			break;
		case "sta":
			trigger_apcli(mtwifi_ifname);
			break;
	}
};
