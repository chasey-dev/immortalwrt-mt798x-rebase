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

import * as fs from 'fs';

import { defs, wpad_overlay } from 'mtwifi.defaults';
import * as netifd from 'mtwifi.netifd';
import * as driver from 'mtwifi.driver';
import { log } from 'mtwifi.utils';

import * as hostapd from 'wifi.hostapd';
import * as supplicant from 'wifi.supplicant';
import { validate } from 'wifi.validate';

/**
 * Shallow-clone a netifd config object while copying array values.
 *
 * wifi-scripts mutates config during validation and generation, so use a
 * separate copy for wpad input.
 *
 * @param {Object} config - Source config object.
 * @returns {Object} Cloned config object.
 */
function clone_config(config) {
    let res = {};

    for (let k, v in config)
        res[k] = (type(v) == "array") ? [ ...v ] : v;

    return res;
}

/**
 * Clone one interface object for hostapd/wpa_supplicant generation.
 *
 * @param {Object} iface - Source interface object.
 * @returns {Object} Cloned interface with a cloned config object.
 */
function clone_interface(iface) {
    return {
        ...iface,
        config: clone_config(iface.config || {})
    };
}

/**
 * Check whether hostapd and wpa_supplicant are available.
 *
 * @returns {boolean|null} true when hostapd and wpa_supplicant are both
 * available.
 */
export function enabled() {
    return fs.access('/etc/init.d/wpad', 'x') &&
        fs.access('/usr/sbin/hostapd', 'x') &&
        fs.access('/usr/sbin/wpa_supplicant', 'x');
};

/**
 * Normalize device config for wifi-scripts validation.
 *
 * Strip or normalize mtwifi/private values that are valid for UCI/DAT but not
 * for the cfg80211-style validator.
 *
 * @param {Object} config - wifi-device config passed to wifi-scripts.
 */
function normalize_device_config(config) {
    if (config.hwmode && !(config.hwmode in [ "11a", "11b", "11g", "11ad" ]))
        delete config.hwmode;
    if (config.hw_mode && !(config.hw_mode in [ "11a", "11b", "11g", "11ad" ]))
        delete config.hw_mode;

    if (config.htmode == "EHT320-2")
        config.htmode = "EHT320";

    if (config.channel == "auto")
        config.channel = 0;
    else if (config.channel != null)
        config.channel = +config.channel;

    validate("device", config);
}

/**
 * Build the iface shape expected by wifi-scripts.
 *
 * mtwifi_ifname is the real private interface selected earlier from the SDK/L1
 * prefix rules.
 *
 * @param {Object} config - wifi-iface config passed to wifi-scripts.
 * @param {string} ifname - Real mtwifi interface name.
 */
function normalize_iface_config(config, ifname) {
    config.ifname = ifname;

    /*
     * wifi-scripts' common schema does not define these driver parameters.
     * Remove them from this wpad copy to avoid unknown-option warnings.
     * Driver runtime hooks use the original interface config.
     */
    for (let key in defs.MWCTL_AP_CFGS)
        delete config[key];

    validate("iface", config);
}

/**
 * Prepare wifi-scripts input for hostapd/wpa_supplicant generation.
 *
 * Overlay keys affect only wpad config output. They are not written back to UCI
 * or DAT.
 *
 * wpad_overlay shape:
 * - device.config: hostapd-wide options.
 * - iface.config: per-BSS defaults applied before UCI/netifd values.
 *
 * @param {Object} data - netifd wireless device payload.
 * @param {Object[]} iface_items - Interfaces to include.
 * @param {string} phy - cfg80211 phy name used by wifi-scripts.
 * @returns {Object} Payload accepted by wifi-scripts.
 */
function prepare_wpad_data(data, iface_items, phy) {
    let wdata = {
        ...data,
        config: clone_config(data.config || {}),
        interfaces: {}
    };
    let device_overlay = wpad_overlay.device;
    let iface_overlay = wpad_overlay.iface;

    /*
     * Device overlay is wpad-only. Scalar keys override this clone.
     * Raw hostapd_options are additive so UCI/netifd options stay visible.
     */
    wdata.config = {
        ...wdata.config,
        ...(device_overlay?.config || {}),
        hostapd_options: [
            ...(wdata.config.hostapd_options || []),
            ...(device_overlay?.config?.hostapd_options || [])
        ]
    };

    wdata.phy = phy;
    let radio = wdata.config.radio;
    radio = (radio == null) ? null : +radio;
    wdata.phy_suffix = (radio != null && radio >= 0) ? ":" + radio : "";
    wdata.vif_phy_suffix = wdata.phy_suffix;
    wdata.ifname_prefix = "";

    normalize_device_config(wdata.config);

    for (let item in iface_items) {
        let iface = item.iface;
        let iface_key = item.key;

        wdata.interfaces[iface_key] = clone_interface(iface);

        let iface_config = wdata.interfaces[iface_key].config;
        /*
         * BSS overlay order is intentional: mtwifi defaults, then the
         * original UCI/netifd interface config.
         */
        iface_config = wdata.interfaces[iface_key].config = {
            ...(iface_overlay?.config || {}),
            ...iface_config
        };

        if (iface_config.mlo && iface_config.mode == "ap") {
            /*
             * MTK MLO AP DAT advertises GCMP-256 and SAE-EXT-KEY for SAE.
             * Set the corresponding wifi-scripts options for wpad.
             */
            if (iface_config.encryption == "sae") {
                iface_config.gcmp256 = true;
                iface_config.sae_ext_key = true;
            }

            iface_config.hostapd_bss_options = [
                ...(iface_config.hostapd_bss_options || []),
                "mtk_private_mld=1"
            ];
        }

        if (item.existing_netdev) {
            iface_config.hostapd_bss_options = [
                ...(iface_config.hostapd_bss_options || []),
                "#existing_netdev"
            ];
        }

        /*
         * The driver joins all ApCli links from DAT. wifi-scripts preserves the
         * ordered MLO device list, so only its first member runs the association.
         */
        if (iface_config.mlo && iface_config.mode == "sta" &&
            data.device != iface_config.device[0])
            iface_config.disabled = true;

        delete iface_config.mlo;
        delete iface_config.mld_addr;
        normalize_iface_config(iface_config, iface.mtwifi_ifname);
    }

    return wdata;
}

/**
 * Wait for hostapd to finish AP setup before applying private BSS parameters.
 * A netdev can exist while hostapd is still creating or initializing its BSS.
 */
function wait_for_ap(ifname) {
    let deadline = clock(true)[0] + 30;
    let status;

    while (clock(true)[0] < deadline) {
        status = global.ubus.call(`hostapd.${ifname}`, "get_status");
        if (status?.status == "ENABLED" && fs.access(`/sys/class/net/${ifname}`)) {
            log.debug(`[Setup] AP BSS ready: ${ifname}`);
            return true;
        }
        sleep(250);
    }

    log.error(`[Setup] Timeout waiting for AP BSS ${ifname} (${status?.status ?? "unavailable"})`);
    return false;
}

/**
 * Register generated configs with hostapd/wpa_supplicant.
 *
 * cfg.setup() handles DAT and the driver-created primary/ApCli interfaces.
 * wifi-scripts registers their per-PHY daemon state.
 *
 * @param {Object} data - netifd wireless device payload with mtwifi_ifname values.
 * @param {Object} cur_dev - L1 device descriptor for current radio.
 * @returns {boolean} true when all enabled AP/STA interfaces were registered.
 */
export function setup(data, cur_dev) {
    let phy = driver.phy_from_ifname(cur_dev.main_ifname);

    if (!phy) {
        netifd.setup_failed("PHY_NOT_FOUND");
        return false;
    }

    let ap_items = [];
    let sta_items = [];

    for (let idx, iface in data.interfaces) {
        let ifname = iface.mtwifi_ifname;
        let config = iface.config;

        if (!ifname)
            continue;

        let iface_key = iface.name || ifname;

        if (config.mode == "ap")
            push(ap_items, {
                iface,
                key: iface_key,
                existing_netdev: ifname == cur_dev.main_ifname
            });
        else if (config.mode == "sta")
            push(sta_items, { iface, key: iface_key });
    }

    let hostapd_data;
    if (length(ap_items)) {
        if (ap_items[0].iface.mtwifi_ifname != cur_dev.main_ifname) {
            netifd.setup_failed('AP_FIRST_BSS_NOT_MAIN');
            return false;
        }

        if (!driver.wait_for_iface(cur_dev.main_ifname)) {
            netifd.setup_failed('AP_IFACE_NOT_FOUND');
            return false;
        }

        hostapd_data = prepare_wpad_data(data, ap_items, phy);
    }

    let supplicant_configs = [];
    let supplicant_data;
    for (let item in sta_items) {
        let iface = item.iface;
        let ifname = iface.mtwifi_ifname;

        if (!driver.wait_for_iface(ifname)) {
            netifd.setup_failed('APCLI_IFACE_NOT_FOUND');
            return false;
        }

        let wdata = prepare_wpad_data(data, [ item ], phy);
        let sconf = supplicant.generate(supplicant_configs, wdata,
            wdata.interfaces[item.key]);
        if (type(sconf) != "object") {
            netifd.setup_failed('SUPPLICANT_CONFIG_FAILED');
            return false;
        }

        sconf.existing_netdev = true;
        supplicant_data = wdata;
    }

    if (length(supplicant_configs))
        supplicant.setup(supplicant_configs, supplicant_data);

    if (hostapd_data)
        hostapd.setup(hostapd_data);

    if (length(supplicant_configs))
        supplicant.start(supplicant_data);

    for (let item in ap_items) {
        let ifname = item.iface.mtwifi_ifname;

        if (!wait_for_ap(ifname)) {
            netifd.setup_failed('AP_BSS_NOT_READY');
            return false;
        }

        if (!driver.apply_runtime_hooks(item.iface.config, ifname)) {
            netifd.setup_failed('AP_RUNTIME_CONFIG_FAILED');
            return false;
        }
    }

    return true;
};

/**
 * Clear the per-PHY wpad configuration while retaining driver-created netdevs.
 *
 * @param {Object} dev - L1 device descriptor.
 */
export function teardown(dev) {
    let phy = driver.phy_from_ifname(dev.main_ifname);
    if (!phy)
        return;

    let hostapd_request = { phy, radio: -1, config: "" };
    let supplicant_request = { phy, radio: -1, config: [] };

    if (global.ubus.list('hostapd'))
        global.ubus.call('hostapd', 'config_set', hostapd_request);

    if (global.ubus.list('wpa_supplicant'))
        global.ubus.call('wpa_supplicant', 'config_set', supplicant_request);
};
