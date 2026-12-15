use std/assert

const source = (path self | path dirname)

def --wrapped check [expected: string, code: int = 0, ...args] {
	let result = do { ^$nu.current-exe ($source | path join sayt.nu) test ...$args } | complete
	assert equal $result.exit_code $code $result.stderr
	assert equal (open --raw calls) $expected $result.stderr
}

def main [] {
	let root = mktemp -d
	cd $root
	mkdir src
	'a' | save src/a
	let rule = {
		incremental: {inputs: ['src/**'], env: [TEST_MODE]}
		cmds: [{do: "'x' | save -a calls"} {do: "if ('fail' | path exists) { exit 3 }"}]
	}
	{say: {test: {rulemap: {builtin: null, unit: $rule}}}} | to yaml | save .say.yaml
	check x
	check x
	'b' | save -f src/a
	check xx
	mv src/a src/b
	check xxx
	'c' | save src/c
	check xxxx
	rm src/c
	check xxxxx
	$env.TEST_MODE = 'strict'
	check xxxxxx
	check xxxxxxx 0 --filter
	check xxxxxxx 0 --filter
	'# pin' | save mise.lock
	check xxxxxxxx 0 --filter
	touch fail
	with-env {SAYT_TEST_FORCE: '1'} { check xxxxxxxxx 3 --filter }
	rm fail
	check xxxxxxxxxx 0 --filter
	check xxxxxxxxxx 0 --filter

	# Parallel hits must leave non-incremental rules and priority barriers intact.
	let always = {priority: 1, cmds: [{do: "'y' | save -a calls"} {do: 'true'}]}
	let changed = $rule | update cmds.0.do "'z' | save -a calls"
	{say: {test: {jobs: 2, rulemap: {builtin: null, unit: $changed, always: $always}}}} | to yaml | save -f .say.yaml
	'' | save -f calls
	check zy 0 --filter
	check zyy 0 --filter
	rm src/b
	check zyyzy
	check zyyzyzy

	# A rule that edits an input must not publish either snapshot as green.
	let edits = $rule | update cmds [{do: "'e' | save -a calls; 'more' | save -a src/a"}]
	'a' | save src/a
	{say: {test: {rulemap: {builtin: null, unit: $edits}}}} | to yaml | save -f .say.yaml
	'' | save -f calls
	check e
	check ee
	'a' | save -f src/a
	check eee
	cd $source
	rm -rf $root
}
