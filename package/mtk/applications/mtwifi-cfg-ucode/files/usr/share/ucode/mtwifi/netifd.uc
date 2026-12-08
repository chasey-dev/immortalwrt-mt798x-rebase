'use strict';
import * as libubus from 'ubus';
import * as fs from 'fs';

import { log } from 'mtwifi.utils';

const CMD_UP = 0;
const CMD_SET_DATA = 1;
const CMD_PROCESS_ADD = 2;
const CMD_PROCESS_KILL_ALL = 3;
const CMD_SET_RETRY = 4;

global.ubus = libubus.connect();

export function notify(command, params, data) {
	params ??= {};
	data ??= {};

	global.ubus.call('network.wireless', 'notify', { command, device: global.radio, ...params, data });
};

export function set_up() {
	notify(CMD_UP);
};

// Store device-level setup data in netifd.
// Propagate a failed notification before the handler reports the radio up.
export function set_data(data) {
	notify(CMD_SET_DATA, null, data);
	let err = libubus.error();
	if (err)
		die(`Could not store netifd wireless device data: ${err}`);
};

export function add_process(exe, pid, required, keep) {
	exe = fs.realpath(exe);

	notify(CMD_PROCESS_ADD, null, { pid, exe, required, keep });
};

export function set_retry(retry) {
	notify(CMD_SET_RETRY, null, { retry });
};

export function set_vif(interface, ifname) {
	notify(CMD_SET_DATA, { interface }, { ifname });
};

export function set_vlan(interface, ifname, vlan) {
	notify(CMD_SET_DATA, { interface, vlan }, { ifname });
};

export function setup_failed(reason) {
	log.error(`[Netifd] Device setup failed: ${reason}`);
	printf('%s\n', reason);
	set_retry(false);
};
