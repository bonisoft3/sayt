use std/assert

const source = (path self | path dirname)

def invoke [rules: record, options: record = {}] {
	let root = mktemp -d
	{say: {build: ({jobs: 2, rulemap: ({builtin: null} | merge $rules)} | merge $options)}}
		| to yaml | save ($root | path join .say.yaml)
	let result = do { ^$nu.current-exe ($source | path join sayt.nu) -d $root build } | complete
	{root: $root, result: $result}
}

def rendezvous [own: string, peer: string] {
	$"'ready' | save ($own).ready; let deadline = \(date now) + 5sec; while not \('($peer).ready' | path exists) { if \(date now) > $deadline { error make {msg: 'rules did not overlap'} }; sleep 5ms }; 'done' | save ($own).done"
}

def main [] {
	# Spare threads expose missing priority barriers instead of serializing by pool exhaustion.
	let concurrent = invoke {
		a: {priority: -1, cmds: [{do: (rendezvous a b)} {do: "open a.done | save a.second"}]}
		b: {priority: -1, cmds: [{do: (rendezvous b a)}]}
		c: {priority: 1, cmds: [{do: "open a.second; open b.done; 'done' | save barrier.done"}]}
	} {jobs: 4}
	assert equal $concurrent.result.exit_code 0 $concurrent.result.stderr
	assert ($concurrent.root | path join barrier.done | path exists)
	rm -rf $concurrent.root

	for keep in [false true] {
		let failures = invoke {
			a: {cmds: [{do: "exit 3"} {do: "'bad' | save skipped"}]}
			b: {cmds: [{use: "./test.nu", do: "error make {msg: 'second failure'}"}]}
			c: {priority: 1, cmds: [{do: "'done' | save later"}]}
		} {jobs: 4, keep_going: $keep}
		assert equal $failures.result.exit_code 1 $failures.result.stderr
		assert ($failures.result.stderr | str contains "rules failed: a, b") $failures.result.stderr
		assert ($failures.result.stderr | str contains "second failure") $failures.result.stderr
		assert not ($failures.root | path join skipped | path exists)
		assert equal ($failures.root | path join later | path exists) $keep
		rm -rf $failures.root
	}

	let stopping = invoke {a: {stop: true, cmds: [{do: "'bad' | save ran"}]}}
	assert ($stopping.result.exit_code != 0)
	assert ($stopping.result.stderr | str contains "parallel rules require stop: false") $stopping.result.stderr
	assert not ($stopping.root | path join ran | path exists)
	rm -rf $stopping.root

	let invalid = invoke {a: {cmds: [{do: "'bad' | save ran"}]}} {jobs: 0}
	assert ($invalid.result.exit_code != 0)
	assert not ($invalid.root | path join ran | path exists)
	rm -rf $invalid.root
	print "parallel_rules_test: overlap, priority barriers, command order, failures and stop validation passed"
}
