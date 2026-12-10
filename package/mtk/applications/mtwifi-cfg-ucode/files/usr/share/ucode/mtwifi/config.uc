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

import * as datconf from 'datconf';
import * as fs from 'fs';
import { log } from 'mtwifi.utils';
import * as driver from 'mtwifi.driver';
import * as converter from 'mtwifi.converter';

/**
 * Generate a locally administered unicast MAC address.
 *
 * @returns {string|null} A MAC address, or null if /dev/urandom could not supply six bytes.
 */
function macaddr_random() {
	let f = fs.open("/dev/urandom", "r");
	if (!f)
		return null;

	let bytes = f.read(6);
	f.close();
	if (length(bytes) != 6)
		return null;

	let addr = map(split(bytes, ""), v => ord(v));
	addr[0] = (addr[0] & ~1) | 2;

	return join(":", map(addr, v => sprintf("%02x", v)));
}

/**
 * Resolve each "random" MAC once per full setup. Update the AP and STA
 * configs in place so DAT and wpad use the same address for each interface.
 *
 * @param {Object} interfaces - Active interfaces with assigned mtwifi_ifname values.
 * @returns {boolean} false if an address could not be generated.
 */
export function prepare_macaddrs(interfaces) {
	for (let idx, vif in interfaces) {
		if (!vif.mtwifi_ifname || vif.config.macaddr != "random")
			continue;

		let macaddr = macaddr_random();
		if (!macaddr) {
			log.error(`[Setup] Unable to generate random MAC for ${vif.mtwifi_ifname}`);
			return false;
		}

		log.info(`[Setup] Generated random MAC for ${vif.mtwifi_ifname}: ${macaddr}`);
		vif.config.macaddr = macaddr;
	}

	return true;
};

/**
 * Decide whether to initialize the main VIF before wpad setup.
 * Call this before updating the DAT so the previous override is still visible.
 *
 * @param {Object} cur_dev - L1 device for the current band.
 * @param {datconf.context} ctx - Open context for the current band DAT.
 * @param {Object} values - New DAT values for this band.
 * @returns {boolean|null} Whether to open the VIF after commit, or null on MAC read failure.
 */
function main_vif_needs_init(cur_dev, ctx, values) {
	let cur_macaddr = driver.get_vif_macaddr(cur_dev.main_ifname);
	if (cur_macaddr == null)
		return null;

	// The main VIF needs its first open even with the driver default.
	if (!driver.is_macaddr_assigned(cur_macaddr))
		return true;

	// The netdev may still have the old MAC even if the DAT already matches.
	if (values.MacAddress)
		return cur_macaddr != lc(values.MacAddress);

	// Removing an override requires another open to restore the driver default.
	return !!ctx.get("MacAddress");
}

/**
 * Apply one radio's UCI settings to its band DAT and prepare the main VIF
 * before wpad attaches to the driver-created interfaces.
 *
 * @param {Object} uci_cfg - netifd wireless payload for current radio.
 * @param {Object} all_devs - L1 device map.
 * @returns {boolean} true when DAT/runtime setup completed.
 */
export function setup(uci_cfg, all_devs) {
	// check prerequisites for driver setup
	if (!driver.is_kmod()) return false;

	// get current dev name
	let cur_devname = uci_cfg.device;
	// get current dev object by dev name
	let cur_dev = all_devs[cur_devname];

	/*****    UCI CFG => DAT CFG   *******/
	if (!cur_dev.profile_path) {
		log.error(`[Main] Profile not found for ${cur_devname}`);
		return false;
	}

	let dat_update = converter.convert(uci_cfg);
	let ctx = datconf.open(cur_dev.profile_path);
	if (!ctx) {
		log.error(`[Main] Unable to open profile path for ${cur_devname}`);
		return false;
	}

	let need_init = main_vif_needs_init(cur_dev, ctx, dat_update.values);
	if (need_init == null) {
		ctx.close();
		return false;
	}

	/*****       SETTING VIFS     *******/

	let vifs = driver.scan_related_vifs(cur_dev);
	log.debug(`[Main] UP vifs related to ${cur_devname}: ${vifs}`);
	for (let vif in vifs) driver.ifdown(vif);

	// Apply explicit deletions first; keys absent from both lists stay untouched.
	for (let key in dat_update.unset)
		ctx.unset(key);
	let saved = ctx.merge(dat_update.values) && ctx.commit();
	ctx.close();
	system("sync");
	if (!saved) {
		log.error(`[Main] Could not save wireless profile ${cur_dev.profile_path}`);
		return false;
	}

	// Initialize the main VIF so the driver reads the committed DAT and
	// creates the configured ApCli interfaces before wpad attaches.
	if (need_init)
		driver.init_main_vif(cur_dev.main_ifname);

	return true;
};

/**
 * Bring down mtwifi runtime interfaces for one radio or all radios.
 *
 * @param {string|null} cur_devname - L1 device name; null tears down all.
 * @param {Object} all_devs - L1 device map.
 */
export function down(cur_devname, all_devs) {
	if(cur_devname) {
		let cur_dev = all_devs[cur_devname];
		let vifs = driver.scan_related_vifs(cur_dev);
		for (let vif in vifs) driver.ifdown(vif);
	} else {
		// loop to DOWN all
		for (let devname, dev in all_devs){
			let vifs = driver.scan_related_vifs(dev);
			for (let vif in vifs) driver.ifdown(vif);
		}
	}
};
