#!/usr/bin/env ucode
// SPDX-License-Identifier: GPL-2.0-only
// AmneziaWG modifications: Copyright (C) 2026 Karen Khachatryan <karen0734@gmail.com>
'use strict';

import * as fs from 'fs';

const AWG = '/usr/bin/awg';
const AWG_WATCHDOG = '/usr/bin/amneziawg_watchdog';

function watchdog_service(iface) {
	return sprintf('amneziawg_watchdog_%s', iface);
}

function watchdog_start(iface) {
	let msg = {
		name: watchdog_service(iface),
		instances: {
			main: {
				command: [ AWG_WATCHDOG, iface ],
				respawn: [ '3600', '1', '10' ],
				stdout: true,
				stderr: true
			}
		}
	};

	system([ 'ubus', 'call', 'service', 'set', sprintf('%J', msg) ]);
}

function watchdog_stop(iface) {
	system([ 'ubus', '-S', 'call', 'service', 'delete', sprintf('%J', { name: watchdog_service(iface) }) ]);
}

// A peer using an IP address directly has nothing to re-resolve.
function has_named_endpoint(peers) {
	for (let peer in peers) {
		let host = peer.endpoint_host;
		if (host && !match(host, /^[0-9]{1,3}(\.[0-9]{1,3}){3}$/) && index(host, ':') < 0)
			return true;
	}

	return false;
}

function awg_exists() {
	return fs.access(AWG, fs.F_OK);
}

// The commands below run without a shell, so their errors reach the log.
// Checking for the link keeps a renew and the teardown of a link that is
// already gone from logging one.
function link_exists(iface) {
	return fs.access(`/sys/class/net/${iface}`);
}

function ensure_key_is_generated(cursor, section_name) {
	let private_key = cursor.get('network', section_name, 'private_key');

	if (!private_key || private_key == 'generate') {
		let proc = fs.popen([ AWG, 'genkey' ]);
		if (!proc)
			return null;

		let generated_key = rtrim(proc.read('all'));
		proc.close();

		if (generated_key) {
			cursor.set('network', section_name, 'private_key', generated_key);
			cursor.commit('network');
			return generated_key;
		}
	}

	return private_key;
}

function to_array(val) {
	return type(val) == 'array' ? val : split(trim(val), /\s+/);
}

function parse_address(addr) {
	if (index(addr, ':') >= 0) {
		if (index(addr, '/') >= 0) {
			let parts = split(addr, '/');
			return { family: 6, address: parts[0], mask: int(parts[1]) };
		}
		return { family: 6, address: addr, mask: 128 };
	}

	if (index(addr, '/') >= 0) {
		let parts = split(addr, '/');
		return { family: 4, address: parts[0], mask: int(parts[1]) };
	}

	return { family: 4, address: addr, mask: 32 };
}

function load_peers(cursor, iface) {
	let peers = [];
	let peer_type = sprintf('amneziawg_%s', iface);

	cursor.foreach('network', peer_type, (peer_section) => {
		let disabled = peer_section.disabled;
		if (disabled == '1')
			return;

		let route_allowed_ips = peer_section.route_allowed_ips;
		let peer_key = peer_section.public_key;
		let peer_eph = peer_section.endpoint_host;
		let peer_port = peer_section.endpoint_port ?? '51820';
		let peer_a_ips = peer_section.allowed_ips;
		let peer_p_ka = peer_section.persistent_keepalive;
		let peer_psk = peer_section.preshared_key;

		if (!peer_key) {
			warn('amneziawg: ', iface, ', peer section ', peer_section['.name'], ': no public_key, skipping the peer\n');
			return;
		}

		let peer_data = {
			section: peer_section['.name'],
			public_key: peer_key,
			preshared_key: peer_psk,
			endpoint_host: peer_eph,
			endpoint_port: peer_port,
			allowed_ips: peer_a_ips,
			persistent_keepalive: peer_p_ka,
			route_allowed_ips: route_allowed_ips == '1'
		};

		push(peers, peer_data);
	});

	return peers;
}

const AWG_KEY_RE = /^[A-Za-z0-9+/]{43}=$/;

// awg's config parser refuses the whole configuration for one bad value, so a
// peer section that uci holds broken takes the interface down with it. Each
// value is checked against awg's own grammar here, and a refused one costs its
// line instead of the tunnel. Every refusal is logged with the interface and
// the peer's uci section, so the operator can find the offending section.
function warn_peer(iface, peer, what) {
	warn('amneziawg: ', iface, ', peer ', peer.section, ' (', peer.public_key, '): omitting ', what, '\n');
}

function valid_awg_key(v) {
	return type(v) == 'string' && match(v, AWG_KEY_RE);
}

function valid_keepalive(v) {
	if (type(v) != 'string' || v == '')
		return false;
	if (lc(v) == 'off')
		return true;
	let parts = split(v, '-');

	if (length(parts) > 2)
		return false;

	for (let part in parts)
		if (!match(part, /^0*[0-9]{1,5}$/))
			return false;

	if (int(parts[0]) > 65535)
		return false;

	if (length(parts) == 1)
		return true;

	return int(parts[1]) <= 65535 && int(parts[1]) >= int(parts[0]);
}

// awg resolves a port name through /etc/services; the digits go to the config
// as they are, because awg takes them either way and the config grammar wants a
// number. Returns null for a port that awg would refuse.
function port_number(v) {
	if (type(v) != 'string' || v == '')
		return null;
	if (match(v, /^[0-9]+$/))
		return (int(v) >= 1 && int(v) <= 65535) ? v : null;

	let services = fs.readfile('/etc/services');
	if (!services)
		return null;

	for (let line in split(services, '\n')) {
		let fields = split(trim(line), /\s+/);
		if (length(fields) >= 2 && fields[0] == v && match(fields[1], /\/udp$/))
			return substr(fields[1], 0, index(fields[1], '/'));
	}

	return null;
}

// An address literal goes to awg as it is. A name resolves through nslookup,
// the resolver busybox ships: ucode has no getaddrinfo, and the exit code
// alone is not reliable across busybox versions, so the answer decides.
function resolves(host) {
	if (match(host, /^[0-9.]+$/) || index(host, ':') >= 0)
		return true;

	let proc = fs.popen([ 'nslookup', host ], 'r');
	if (!proc)
		return false;

	let out = proc.read('all');
	proc.close();

	return index(out, 'Name:') >= 0;
}

function proto_setup(proto) {
	if (!awg_exists()) {
		warn('AmneziaWG tools not found at ', AWG, '\n');
		proto.setup_failed();
		return;
	}

	let iface = proto.iface;
	let config = proto.config;

	if (!link_exists(iface))
		system([ 'ip', 'link', 'add', 'dev', iface, 'type', 'amneziawg' ]);

	if (config.mtu)
		system([ 'ip', 'link', 'set', 'mtu', int(config.mtu), 'dev', iface ]);

	let awg_config = '[Interface]\n';
	awg_config += sprintf('PrivateKey=%s\n', config.private_key);

	if (config.listen_port)
		awg_config += sprintf('ListenPort=%d\n', int(config.listen_port));

	if (config.fwmark)
		awg_config += sprintf('FwMark=%s\n', config.fwmark);

	// AmneziaWG specific parameters
	let awg_options = {
		awg_jc: 'Jc',
		awg_jmin: 'Jmin',
		awg_jmax: 'Jmax',
		awg_s1: 'S1',
		awg_s2: 'S2',
		awg_s3: 'S3',
		awg_s4: 'S4',
		awg_h1: 'H1',
		awg_h2: 'H2',
		awg_h3: 'H3',
		awg_h4: 'H4',
		awg_i1: 'I1',
		awg_i2: 'I2',
		awg_i3: 'I3',
		awg_i4: 'I4',
		awg_i5: 'I5',
		awg_header_protection_key: 'HeaderProtectionKey',
		awg_content_padding_addition: 'ContentPaddingAddition',
		awg_rekey_after_time: 'RekeyAfterTime',
		awg_rekey_timeout: 'RekeyTimeout',
		awg_reject_after_time: 'RejectAfterTime',
		awg_keepalive_timeout: 'KeepaliveTimeout',
		awg_max_handshake_attempts: 'MaxHandshakeAttempts'
	};

	for (let awg_key, awg_name in awg_options) {
		let awg_value = config[awg_key];

		if (awg_value != null && awg_value != '')
			awg_config += sprintf('%s=%s\n', awg_name, awg_value);
	}

	let awg_bool_options = {
		awg_random_trailers: 'RandomTrailers',
		awg_disable_cookies: 'DisableCookies'
	};

	for (let awg_bool_key, awg_bool_name in awg_bool_options) {
		let awg_bool_value = config[awg_bool_key];

		if (awg_bool_value == null || awg_bool_value == '')
			continue;

		awg_bool_value = lc(sprintf('%s', awg_bool_value));

		if (awg_bool_value == '1' || awg_bool_value == 'on' || awg_bool_value == 'true' || awg_bool_value == 'yes' || awg_bool_value == 'enabled')
			awg_config += sprintf('%s=1\n', awg_bool_name);
		else if (awg_bool_value == '0' || awg_bool_value == 'off' || awg_bool_value == 'false' || awg_bool_value == 'no' || awg_bool_value == 'disabled')
			awg_config += sprintf('%s=0\n', awg_bool_name);
	}

	let metric = int(config.metric);

	let ipv4_routes = [];
	let ipv6_routes = [];

	for (let peer in config.peers) {
		if (!valid_awg_key(peer.public_key)) {
			warn_peer(iface, peer, 'the peer: the public key is not an AmneziaWG key');
			continue;
		}

		awg_config += '\n[Peer]\n';
		awg_config += sprintf('PublicKey=%s\n', peer.public_key);

		if (peer.preshared_key) {
			if (valid_awg_key(peer.preshared_key))
				awg_config += sprintf('PresharedKey=%s\n', peer.preshared_key);
			else
				warn_peer(iface, peer, 'PresharedKey: the value is not an AmneziaWG key');
		}

		if (peer.endpoint_host) {
			let port = port_number(peer.endpoint_port);
			if (port == null)
				warn_peer(iface, peer, sprintf('Endpoint: the port %s of host %s is neither a number nor a service name', peer.endpoint_port, peer.endpoint_host));
			else if (!resolves(peer.endpoint_host))
				warn_peer(iface, peer, sprintf('Endpoint: the host %s (port %s) does not resolve', peer.endpoint_host, port));
			else {
				let eph = peer.endpoint_host;
				if (index(eph, ':') >= 0 && substr(eph, 0, 1) != '[')
					eph = sprintf('[%s]', eph);
				awg_config += sprintf('Endpoint=%s:%s\n', eph, port);
			}
		}

		if (peer.allowed_ips) {
			let allowed_list = to_array(peer.allowed_ips);
			awg_config += sprintf('AllowedIPs=%s\n', join(', ', allowed_list));

			if (peer.route_allowed_ips) {
				for (let allowed_ip in allowed_list) {
					let addr_info = parse_address(allowed_ip);
					let route = { target: addr_info.address, netmask: '' + addr_info.mask };
					if (metric)
						route.metric = metric;
					if (addr_info.family == 6)
						push(ipv6_routes, route);
					else
						push(ipv4_routes, route);
				}
			}
		}

		if (peer.persistent_keepalive) {
			if (valid_keepalive(peer.persistent_keepalive))
				awg_config += sprintf('PersistentKeepalive=%s\n', peer.persistent_keepalive);
			else
				warn_peer(iface, peer, sprintf('PersistentKeepalive: the value %s is neither 0-65535 nor off', peer.persistent_keepalive));
		}
	}

	let awg_proc = fs.popen([ AWG, 'syncconf', iface, '/dev/stdin' ], 'w');
	if (!awg_proc) {
		warn('Failed to run awg syncconf for ', iface, '\n');
		proto.setup_failed();
		return;
	}

	awg_proc.write(awg_config);
	let awg_result = awg_proc.close();

	if (awg_result != 0) {
		warn('awg syncconf failed for ', iface, '\n');
		proto.setup_failed();
		return;
	}

	system([ 'ip', 'link', 'set', 'up', 'dev', iface ]);

	let ipv4_addrs = [];
	let ipv6_addrs = [];

	if (config.addresses) {
		let addr_list = to_array(config.addresses);
		for (let address in addr_list) {
			let addr_info = parse_address(address);
			let addr = { ipaddr: addr_info.address, mask: '' + addr_info.mask };
			if (addr_info.family == 6)
				push(ipv6_addrs, addr);
			else
				push(ipv4_addrs, addr);
		}
	}

	let link_data = {
		ifname: iface
	};

	if (length(ipv4_addrs) > 0)
		link_data.ipaddr = ipv4_addrs;

	if (length(ipv6_addrs) > 0)
		link_data.ip6addr = ipv6_addrs;

	if (length(ipv4_routes) > 0)
		link_data.routes = ipv4_routes;

	if (length(ipv6_routes) > 0)
		link_data.routes6 = ipv6_routes;

	if (config.ip6prefix) {
		let prefix_list = to_array(config.ip6prefix);
		if (length(prefix_list) > 0)
			link_data.ip6prefix = prefix_list;
	}

	if (config.nohostroute != '1') {
		let endpoints_proc = fs.popen([ AWG, 'show', iface, 'endpoints' ]);
		if (endpoints_proc) {
			let endpoints_data = endpoints_proc.read('all');
			endpoints_proc.close();

			let endpoint_lines = split(endpoints_data, '\n');
			for (let line in endpoint_lines) {
				if (!line)
					continue;

				let parts = split(rtrim(line), '\t');
				if (length(parts) < 2)
					continue;

				let endpoint = parts[1];
				let addr_match = match(endpoint, /\[?([0-9.:a-f]+)\]?:([0-9]+)/);
				if (addr_match && length(addr_match) > 1) {
					for (let peer in config.peers) {
						if (peer.public_key == parts[0]) {
							proto.add_host_dependency(addr_match[1], config.tunlink, peer.section);
							break;
						}
					}
				}
			}
		}
	}

	proto.update_link(true, link_data);

	watchdog_stop(iface);
	if (config.watchdog == '1' && has_named_endpoint(config.peers))
		watchdog_start(iface);
}

function proto_teardown(proto) {
	let iface = proto.iface;
	watchdog_stop(iface);
	if (link_exists(iface))
		system([ 'ip', 'link', 'del', 'dev', iface ]);
	proto.update_link(false);
}

function proto_renew(proto) {
	proto_setup(proto);
}

netifd.add_proto({
	available: true,
	no_proto_task: true,
	'renew-handler': true,
	name: 'amneziawg',

	config: function(ctx) {
		return {
			...ctx.data,
			private_key: ensure_key_is_generated(ctx.uci, ctx.section),
			peers: load_peers(ctx.uci, ctx.section)
		};
	},

	setup: proto_setup,
	teardown: proto_teardown,
	renew: proto_renew
});
