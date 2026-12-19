// Declarative configuration for an OpenWrt box, from nixfiles (`openwrt/config`). It lives on the
// box as /etc/nixfiles/apply.uc next to the declared config.json, both copied there by the
// deployment, and runs under OpenWrt's own `ucode`: `ucode /etc/nixfiles/apply.uc <mode>`.
//
//   diff               show what applying config.json would change; secrets are masked
//   apply              show and install the changes and reload services; restores the previous
//                      configuration unless confirmed in time, even across a restart
//   confirm            keep an applied configuration; run it over a new connection, which proves
//                      the box is still reachable
//   status             show what is applied and whether an apply is waiting for confirmation
//   secret-from-uci <name> <uci path>...
//                      save values from the current configuration as secrets, without printing them
//   watch, boot        internal: the rollback watcher, and finishing an apply at boot
'use strict';

let fs = require('fs');
let uci = require('uci');

// Must match config.json's, which comes from the same build
const VERSION = '@version@';

const DIR = '/etc/nixfiles';
const CONFIG_FILE = `${DIR}/config.json`;
const APPLIED_FILE = `${DIR}/applied.json`;
const SECRET_DIR = `${DIR}/secrets`;
// An apply waiting for confirmation, and the last one rolled back. On flash, so a restart can't
// lose the way back.
const STATE = `${DIR}/state`;
const ROLLED_BACK = `${DIR}/rolled-back`;

const STAGE = '/tmp/nixfiles-config';
const PIDFILE = '/tmp/nixfiles-config.pid';
const INIT_SCRIPT = '/etc/init.d/nixfiles-config';
const TAG = 'nixfiles-config';

// Finishes an apply interrupted by a restart, before the services that read the configuration
// start: S12 is the log daemon, S19 the firewall and S20 the network.
const INIT = `#!/bin/sh /etc/rc.common
# Installed by nixfiles' OpenWrt config (openwrt/config): finishes an apply that was waiting for
# confirmation when the box restarted, restoring the previous configuration unless it was confirmed.

START=15

boot() {
	[ -d ${STATE} ] && /usr/bin/ucode ${DIR}/apply.uc boot
	return 0
}
`;

// Directories this run owns, removed if it fails
let cleanup = [];

function log(msg) {
	warn(`${TAG}: ${msg}\n`);
}

function die(msg) {
	log(msg);
	for (let dir in cleanup)
		system(['rm', '-rf', dir]);
	exit(1);
}

function syslog(msg) {
	system(['logger', '-t', TAG, msg]);
}

function run(argv) {
	if (system(argv) != 0)
		die(`${join(' ', argv)} failed`);
}

function read_json(path) {
	let data = fs.readfile(path);
	try {
		return data ? json(data) : null;
	} catch (e) {
		return null;
	}
}

function load_config() {
	let config = read_json(CONFIG_FILE);
	if (!config)
		die(`can't read ${CONFIG_FILE}`);
	if (config.version != VERSION)
		die(`${CONFIG_FILE} and ${sourcepath()} are from different builds; copy both`);

	return config;
}

function check_box(config) {
	let board = trim(fs.readfile('/tmp/sysinfo/board_name') ?? '');
	let hostname = uci.cursor().get_first('system', 'system', 'hostname');

	if (board != config.board)
		die(`this is a ${board}, not ${config.name}'s ${config.board}`);
	if (hostname != config.hostname)
		die(`this box is called ${hostname}, not ${config.hostname}`);
}

function read_secret(name) {
	let value = fs.readfile(`${SECRET_DIR}/${name}`);
	return value == null ? null : rtrim(value, '\n');
}

function load_secrets(config) {
	let secrets = {};
	for (let name in config.secrets) {
		secrets[name] = read_secret(name);
		if (!secrets[name])
			die(`missing secret ${SECRET_DIR}/${name} (see secret-from-uci)`);
	}

	return secrets;
}

function resolve(value, secrets) {
	if (type(value) == 'array')
		return map(value, v => resolve(v, secrets));
	if (type(value) == 'object')
		return secrets[value.secret];

	return value;
}

// Write a file through a temporary one next to it, so it is replaced in one step.
function write_file(path, data, mode) {
	let tmp = `${path}.nixfiles-new`;
	if (fs.writefile(tmp, data) == null || !fs.chmod(tmp, mode) || !fs.rename(tmp, path)) {
		log(`can't write ${path}: ${fs.error()}`);
		return false;
	}

	return true;
}

// Build the declared packages, with secrets, through UCI in $dir/config, which also checks that
// UCI accepts them.
function stage(config, dir, secrets) {
	run(['rm', '-rf', dir]);
	for (let d in [dir, `${dir}/config`, `${dir}/delta`])
		if (!fs.mkdir(d, 0700))
			die(`can't create ${d}: ${fs.error()}`);

	let cur = uci.cursor(`${dir}/config`, `${dir}/delta`);
	for (let pkg, sections in config.packages) {
		if (fs.writefile(`${dir}/config/${pkg}`, '') == null || !cur.load(pkg))
			die(`can't stage ${pkg}: ${cur.error() ?? fs.error()}`);

		for (let s in sections) {
			let name = s.name ?? cur.add(pkg, s.type);
			if (name == null || (s.name != null && !cur.set(pkg, name, s.type)))
				die(`UCI rejected a ${pkg} ${s.type} section: ${cur.error()}`);

			for (let option, value in s.options)
				if (!cur.set(pkg, name, option, resolve(value, secrets)))
					die(`UCI rejected ${pkg}.${name}.${option}: ${cur.error()}`);
		}

		if (!cur.commit(pkg))
			die(`UCI can't write ${pkg}: ${cur.error()}`);
	}

	// Read back through a new cursor, as the box will
	let staged = uci.cursor(`${dir}/config`, `${dir}/delta`);
	for (let pkg, sections in config.packages)
		if (length(staged.get_all(pkg) ?? {}) != length(sections))
			die(`UCI dropped sections of ${pkg}`);

	return staged;
}

function quote(value) {
	if (type(value) == 'array')
		return join(' ', map(value, quote));

	return "'" + replace(value, "'", "'\\''") + "'";
}

// A package as `uci show` prints it, numbering anonymous sections by type.
function show(cur, pkg) {
	let sections = sort(values(cur.get_all(pkg) ?? {}), (a, b) => a['.index'] - b['.index']);
	let counts = {};
	let lines = [];

	for (let s in sections) {
		let stype = s['.type'];
		let id = s['.anonymous'] ? `@${stype}[${counts[stype] ?? 0}]` : s['.name'];
		counts[stype] = (counts[stype] ?? 0) + 1;

		push(lines, `${pkg}.${id}=${stype}`);
		for (let option in sort(keys(s)))
			if (substr(option, 0, 1) != '.')
				push(lines, `${pkg}.${id}.${option}=${quote(s[option])}`);
	}

	return lines;
}

// Lines only in `old` as `-` and those only in `wanted` as `+`, sorted by their text.
function line_diff(old, wanted) {
	let count = {};
	let out = [];

	for (let line in old)
		count[line] = (count[line] ?? 0) + 1;
	for (let line in wanted) {
		if (count[line] > 0)
			count[line]--;
		else
			push(out, `+${line}`);
	}
	for (let line in old) {
		if (count[line] > 0) {
			count[line]--;
			push(out, `-${line}`);
		}
	}

	return sort(out, (a, b) => {
		let x = substr(a, 1), y = substr(b, 1);
		return x < y ? -1 : x > y ? 1 : 0;
	});
}

function file_lines(data) {
	return data == null ? [] : split(rtrim(data, '\n'), '\n');
}

// Compare the staged configuration with the box's, by parsed content rather than formatting.
function compare(config, staged) {
	let live = uci.cursor();
	let changes = [];

	for (let pkg in sort(keys(config.packages))) {
		let lines = line_diff(show(live, pkg), show(staged, pkg));
		if (length(lines))
			push(changes, { title: `uci ${pkg}`, path: `/etc/config/${pkg}`, lines });
	}

	for (let path in sort(keys(config.files))) {
		let file = config.files[path];
		let current = fs.stat(path);
		let lines = line_diff(file_lines(fs.readfile(path)), file_lines(file.text));
		if (current && current.mode != file.mode)
			push(lines, sprintf('-mode %04o', current.mode), sprintf('+mode %04o', file.mode));
		if (length(lines))
			push(changes, { title: `file ${path}`, path, lines, file });
	}

	return changes;
}

// Hide secrets in diff output: their values, and anything in an option named like a secret.
function mask(line, secrets) {
	for (let name, value in secrets) {
		line = replace(line, quote(value), `'<secret:${name}>'`);
		line = replace(line, value, `<secret:${name}>`);
	}

	if (index(line, '<secret:') < 0 &&
	    match(line, /^[-+][^=]*\.(key|password|auth_secret|acct_secret|sae_password|psk)=/))
		line = replace(line, /=.*/, '=<redacted>');

	return line;
}

function show_changes(changes, secrets) {
	for (let change in changes) {
		print(`--- ${change.title}\n`);
		for (let line in change.lines)
			print(mask(line, secrets), '\n');
	}
}

function do_diff() {
	let config = load_config();
	check_box(config);

	let dir = `${STAGE}.diff`;
	push(cleanup, dir);
	let secrets = load_secrets(config);
	let changes = compare(config, stage(config, dir, secrets));
	run(['rm', '-rf', dir]);

	show_changes(changes, secrets);
	if (!length(changes))
		log('no changes');
}

// Copy what the changes replace to $STATE/prev, returning how to restore it.
function snapshot(changes) {
	let restore = [];
	if (!fs.mkdir(`${STATE}/prev`, 0700))
		die(`can't create ${STATE}/prev: ${fs.error()}`);

	for (let i, change in changes) {
		let current = fs.stat(change.path);
		let saved = null;
		if (current) {
			saved = `${STATE}/prev/${i}`;
			if (fs.writefile(saved, fs.readfile(change.path)) == null)
				die(`can't save ${change.path}: ${fs.error()}`);
		}

		push(restore, { path: change.path, saved, mode: current?.mode });
	}

	return restore;
}

// Install what changed, carrying on past failures so as much as possible is consistent.
function install(changes) {
	let ok = true;
	for (let change in changes) {
		if (change.file) {
			system(['mkdir', '-p', fs.dirname(change.path)]);
			ok = write_file(change.path, change.file.text, change.file.mode) && ok;
		} else {
			let pkg = substr(change.path, length('/etc/config/'));
			let mode = fs.stat(change.path)?.mode ?? 0644;
			ok = write_file(change.path, fs.readfile(`${STAGE}/config/${pkg}`), mode) && ok;
		}
	}

	return ok;
}

// Keep the secrets, config and any pending apply across sysupgrade, and finish a pending apply at
// boot.
function prepare_box() {
	let conf = '/etc/sysupgrade.conf';
	if (index(split(fs.readfile(conf) ?? '', '\n'), `${DIR}/`) < 0) {
		let f = fs.open(conf, 'a');
		if (!f || f.write(`${DIR}/\n`) == null)
			die(`can't update ${conf}: ${fs.error()}`);
		f.close();
	}

	if (fs.readfile(INIT_SCRIPT) != INIT && !write_file(INIT_SCRIPT, INIT, 0755))
		die(`can't install ${INIT_SCRIPT}`);
	run([INIT_SCRIPT, 'enable']);
}

function watcher_running() {
	let pid = trim(fs.readfile(PIDFILE) ?? '');
	return pid != '' && index(fs.readfile(`/proc/${pid}/cmdline`) ?? '', 'watch') >= 0;
}

function do_apply() {
	let config = load_config();
	check_box(config);
	if (system('command -v start-stop-daemon > /dev/null') != 0)
		die('start-stop-daemon is missing, so there would be no rollback');

	if (!fs.mkdir(STATE, 0700))
		die(fs.access(STATE) ?
			'an earlier apply is still waiting for confirmation (see status)' :
			`can't create ${STATE}: ${fs.error()}`);
	push(cleanup, STATE, STAGE);
	prepare_box();

	let secrets = load_secrets(config);
	let changes = compare(config, stage(config, STAGE, secrets));
	if (!length(changes)) {
		run(['rm', '-rf', STATE, STAGE, ROLLED_BACK]);
		write_file(APPLIED_FILE, fs.readfile(CONFIG_FILE), 0644);
		log('no changes');
		return;
	}
	show_changes(changes, secrets);

	run(['rm', '-rf', ROLLED_BACK]);
	let restore = snapshot(changes);
	if (!write_file(`${STATE}/config.json`, fs.readfile(CONFIG_FILE), 0644) ||
	    !write_file(`${STATE}/state.json`, sprintf('%J', { timeout: config.timeout, restore }), 0600))
		die(`can't save the apply's state`);
	system('sync');

	// Start the watcher before touching anything, so nothing changes without a rollback. It waits
	// for $STATE/installed, and rolls back anyway if that never comes. The pidfile stops
	// start-stop-daemon from matching other `ucode` processes, including this one.
	run(['start-stop-daemon', '-S', '-b', '-m', '-p', PIDFILE,
		'-x', '/usr/bin/ucode', '--', sourcepath(), 'watch']);
	cleanup = [STAGE];

	let ok = install(changes);
	fs.writefile(`${STATE}/installed`, '');
	system('sync');
	if (!ok)
		die(`installing failed; the previous configuration comes back within ${config.timeout}s`);
	run(['rm', '-rf', STAGE]);

	syslog(`applied ${join(', ', map(changes, c => c.title))} from ${config.rev}; waiting ${config.timeout}s for confirmation`);
	log(`applied; services reload in 2s. Confirm within ${config.timeout}s over a new connection, or the previous configuration comes back.`);
}

function finish_confirmed() {
	fs.rename(`${STATE}/config.json`, APPLIED_FILE);
	system(['rm', '-rf', ROLLED_BACK, STATE]);
	system('sync');
	syslog('configuration confirmed');
}

// Put back what $STATE/state.json lists and keep the attempt in $ROLLED_BACK.
function roll_back(state) {
	for (let r in state.restore) {
		if (r.saved == null)
			fs.unlink(r.path);
		else if (!write_file(r.path, fs.readfile(r.saved), r.mode))
			syslog(`can't restore ${r.path}`);
	}

	system(['rm', '-rf', ROLLED_BACK]);
	fs.rename(STATE, ROLLED_BACK);
	system('sync');
}

function read_state() {
	return read_json(`${STATE}/state.json`);
}

function do_watch() {
	let state = read_state();
	if (!state)
		die(`can't read ${STATE}/state.json`);

	// `apply` starts this before installing anything; give it time to finish, but roll back even if
	// it never does.
	for (let i = 0; i < 30 && !fs.access(`${STATE}/installed`); i++)
		sleep(1000);

	// Let `apply` report before services reload, in case that cuts its connection
	sleep(2000);
	system('reload_config');

	for (let i = 0; i < state.timeout; i++) {
		if (fs.access(`${STATE}/confirmed`)) {
			finish_confirmed();
			return;
		}
		sleep(1000);
	}

	syslog(`not confirmed within ${state.timeout}s, restoring the previous configuration`);
	roll_back(state);
	system('reload_config');
	syslog('previous configuration restored');
}

// At boot, before services start, so a restore needs no reload
function do_boot() {
	if (!fs.access(STATE))
		return;

	if (fs.access(`${STATE}/confirmed`)) {
		finish_confirmed();
		return;
	}

	let state = read_state();
	if (!state) {
		// Interrupted before anything was installed
		system(['rm', '-rf', STATE]);
		return;
	}

	roll_back(state);
	syslog('restarted before the configuration was confirmed; previous configuration restored');
}

function do_confirm() {
	if (!watcher_running())
		die('nothing is waiting for confirmation (see status)');
	fs.writefile(`${STATE}/confirmed`, '');

	// The watcher only looks once services have reloaded
	for (let i = 0; i < 30 && fs.access(STATE); i++)
		sleep(1000);
	if (fs.access(STATE))
		die(`the watcher didn't pick up the confirmation; check logread -e ${TAG}`);

	log('confirmed');
}

function rev_of(path) {
	return read_json(path)?.rev ?? 'unknown';
}

function do_status() {
	if (fs.access(STATE) && !watcher_running())
		log(`${STATE} is left from an apply whose watcher isn't running; check the configuration and remove it`);
	else if (fs.access(STATE))
		log(`an apply of ${rev_of(`${STATE}/config.json`)} is waiting for confirmation`);
	else if (fs.access(ROLLED_BACK))
		log(`the last apply, of ${rev_of(`${ROLLED_BACK}/config.json`)}, was rolled back; what it replaced is listed in ${ROLLED_BACK}/state.json`);

	let applied = fs.readfile(APPLIED_FILE);
	if (applied == null)
		log('nothing applied yet');
	else if (applied == fs.readfile(CONFIG_FILE))
		log(`${CONFIG_FILE} (${rev_of(CONFIG_FILE)}) is applied`);
	else
		log(`${rev_of(APPLIED_FILE)} is applied; ${CONFIG_FILE} (${rev_of(CONFIG_FILE)}) is not`);

	system(`logread -e ${TAG} | tail -n 5`);
}

function do_secret_from_uci(args) {
	if (length(args) < 2 || length(args) % 2)
		die('usage: secret-from-uci <name> <uci path>...');
	check_box(load_config());

	for (let d in [DIR, SECRET_DIR]) {
		fs.mkdir(d, 0700);
		fs.chmod(d, 0700);
	}

	let cur = uci.cursor();
	for (let i = 0; i < length(args); i += 2) {
		let name = args[i], path = args[i + 1];
		let parts = match(path, /^([^.]+)\.([^.]+)\.(.+)$/);
		if (!match(name, /^[A-Za-z0-9_-]+$/))
			die(`${name} isn't a valid secret name`);

		let value = parts ? cur.get(parts[1], parts[2], parts[3]) : null;
		if (type(value) != 'string')
			die(`${path} is not set`);

		let tmp = `${SECRET_DIR}/.${name}.new`;
		let f = fs.open(tmp, 'w', 0600);
		if (!f || f.write(`${value}\n`) == null)
			die(`can't write ${tmp}: ${fs.error()}`);
		f.close();
		fs.chmod(tmp, 0600);
		if (!fs.rename(tmp, `${SECRET_DIR}/${name}`))
			die(`can't save secret ${name}: ${fs.error()}`);

		log(`saved ${path} as secret ${name}`);
	}
}

switch (ARGV[0]) {
case 'diff': do_diff(); break;
case 'apply': do_apply(); break;
case 'confirm': do_confirm(); break;
case 'status': do_status(); break;
case 'secret-from-uci': do_secret_from_uci(slice(ARGV, 1)); break;
case 'watch': do_watch(); break;
case 'boot': do_boot(); break;
default: die(`usage: ucode ${sourcepath()} diff|apply|confirm|status|secret-from-uci`);
}
