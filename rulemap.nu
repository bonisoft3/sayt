# rulemap.nu — the config-rule executor: run say.<verb>'s rules
# exactly as the merged config defines them (platform filter, verb-
# and rule-level args, generate's file semantics).
use tools.nu [run-nu run-nu-named quote-env-arg tokenize-configured-args render-rule-token]
use config.nu [load-config "path relpath"]

const _self_dir = (path self | path dirname)

# cmd.use (a path relative to sayt's dir) → absolute module path. Single
# resolver shared by run-rules (execution) and resolve-engine (help).
export def cmd-module [use_rel: string]: nothing -> string {
	$_self_dir | path join $use_rel
}

# A verb whose merged config is a single module-backed rule (the builtin
# `{ use: "./integrate.nu", do: "integrate" }` shape) → { module, command }
# with `module` an absolute engine path; null when the verb has no such rule
# (config-driven `do:` verbs, nops). sayt.nu's `main help` renders the engine
# module's own per-flag help through this; run-rules executes the same module
# via cmd-module, so the resolution lives in exactly one place.
export def resolve-engine [config: record, verb: string]: nothing -> any {
	let verb_config = $config.say? | default {} | get -o $verb | default {}
	let rules = $verb_config.rules? | default []
	let verb_default_platform = $verb_config.platform? | default "host"
	let resolved_platform = $env.SAYT_PLATFORM? | default $verb_default_platform
	let targeted = $rules | where { |rule|
		let rp = $rule.platform? | default null
		if ($rp == null) { $resolved_platform == $verb_default_platform } else { $rp == $resolved_platform }
	}
	let active = if ($targeted | is-empty) { $rules } else { $targeted }
	let cmd = $active
		| where { |r| ($r.cmds? | default [] | length) == 1 }
		| each { |r| $r.cmds | first }
		| where { |c| ($c.use? | is-not-empty) and ($c.do? | is-not-empty) }
		| get -o 0
	if ($cmd == null) { return null }
	let module = (cmd-module $cmd.use)
	if not ($module | path exists) { return null }
	{ module: $module, command: $cmd.do }
}

const _subcmd_probe = '
let p = ($in | from json)
let blen = ($p.base | encode utf-8 | bytes length)
if $blen == 0 {
	print 0
} else {
	let full = $"($p.base) ($p.words | str join (char space))"
	let call = (ast --flatten $full | where { |t| ($t.shape == "shape_internalcall") and ($t.span.start < $blen) and ($t.span.end > $blen) } | get 0?)
	if $call == null {
		print 0
	} else {
		mut pos = $blen
		mut k = 0
		for w in $p.words {
			$pos = $pos + 1 + ($w | encode utf-8 | bytes length)
			$k = $k + 1
			if $pos == $call.span.end { break }
		}
		print (if $pos == $call.span.end { $k } else { 0 })
	}
}
'

def format-cmd-args [use_stmt: string, cmd_do: string, tokens: list<record>]: nothing -> string {
	let cand_words = (
		$tokens
		| take while { |t| (not $t.quoted) and ($t.val != "") and (not ($t.val | str starts-with "-")) and (not ($t.val =~ '[\s|;&()#$\[\]{}''"\\`<>]')) }
		| get val
	)
	let sub_len = if ($cand_words | is-empty) {
		0
	} else {
		let base_src = ($"hide-env -i MISE_LOCKED; ($use_stmt) ($cmd_do)" | str trim --right)
		let probe = (({base: $base_src, words: $cand_words} | to json -r) | ^$nu.current-exe --no-config-file --stdin -I ($_self_dir | path relpath $env.PWD) -c $_subcmd_probe | complete)
		if $probe.exit_code != 0 {
			error make {msg: ($probe.stderr | str trim)}
		}
		$probe.stdout | str trim | into int
	}
	let sub_words = ($tokens | first $sub_len | get val)
	let rest_words = ($tokens | skip $sub_len | each { |t| render-rule-token $t })
	[...$sub_words ...$rest_words] | str join " "
}

export def flag-env [verb: string, flags: list] {
	$flags | where { |a| ($a | str starts-with "--") and (not ($a | str starts-with "--platform")) } | reduce --fold {} { |a, acc|
		let parts = ($a | str replace --regex '^--' '' | split row '=')
		let name = ($parts | first)
		let value = if ($parts | length) > 1 { $parts | skip 1 | str join '=' } else { "true" }
		if ($name | is-empty) { $acc } else { $acc | upsert ($"SAY_($verb)_ARGS_($name)" | str uppercase | str replace --all '-' '_') $value }
	}
}

export def --wrapped run-rules [config: record, verb: string, ...args] {
	let verb_config = $config.say? | default {} | get -o $verb | default {}
	let rules = $verb_config.rules? | default []

	if ($rules | is-empty) {
		return  # No rules = nop
	}

	# Filter rules by platform
	let verb_default_platform = $verb_config.platform? | default "host"
	let resolved_platform = $env.SAYT_PLATFORM? | default $verb_default_platform
	let targeted_rules = $rules | where { |rule|
		let rule_platform = $rule.platform? | default null
		if ($rule_platform == null) {
			# Rules without a platform field match only the verb's default platform
			$resolved_platform == $verb_default_platform
		} else {
			$rule_platform == $resolved_platform
		}
	}

	# If platform was explicitly set and no rules match, error
	if ($targeted_rules | is-empty) and ($resolved_platform != $verb_default_platform) {
		print -e $"Error: no rule for platform '($resolved_platform)' in verb '($verb)'"
		exit 1
	}

	let rules = if ($targeted_rules | is-empty) { $rules } else { $targeted_rules }

	# Both --flag and --flag=value travel through SAY_GENERATE_ARGS_*.
	# Only positional names narrow the run and get checked afterwards.
	let args = if $verb == "generate" { $args | where { |a| not ($a | str starts-with "--") } } else { $args }

	# Args naming declared rule outputs narrow the run to those rules
	# (no rule declares a match → all rules run).
	let rules = if ($args | is-not-empty) {
		let file_set = $args
		let filtered = $rules | where { |rule|
			$rule.cmds? | default [] | any { |cmd|
				$cmd.outputs? | default [] | any { |output| $output in $file_set }
			}
		}
		if ($filtered | is-empty) { $rules } else { $filtered }
	} else { $rules }

	let selectors = if $verb == "generate" { $args } else { [] }
	let args = if $verb == "generate" { [] } else { $args }

	# keep_going: a failed rule is reported and the loop moves on; the
	# verb fails after the last rule. Without it the first failure ends
	# the verb with that rule's error.
	let keep_going = $verb_config.keep_going? | default false
	mut failed = []
	# Rules that ran: not those skipped by an earlier `stop` or holding no cmds.
	mut ran = 0

	let keys = if ($verb in ["test", "integrate"]) {
		unit-keys $verb_config $rules $verb $resolved_platform $args
	} else { {} }
	hide-env -i BAYT_UNIT_KEYS BAYT_UNIT_GROUPS
	let jobs = $verb_config.jobs? | default 1
	if $jobs > 1 {
		if ($rules | any { |rule| $rule.stop? | default false }) {
			error make {msg: "parallel rules require stop: false; remove or override stopping rules"}
		}
		let active = $rules | where { |rule| $rule.cmds? | default [] | is-not-empty }
		let priorities = $active | each { |rule| $rule.priority? | default 0 } | uniq | sort
		for priority in $priorities {
			let group = $active | where { |rule| ($rule.priority? | default 0) == $priority }
			let results = $group | par-each --threads $jobs --keep-order { |rule|
				let failure = rule-failure {|| run-cached-rule $keys $rule $verb $args $verb_config $resolved_platform $verb_default_platform }
				{name: $rule.name, failure: $failure}
			}
			$ran = $ran + ($results | length)
			for result in $results {
				if $result.failure != null {
					print -e $"sayt: rule '($result.name)' failed \(exit ($result.failure.code))($result.failure.detail)"
					$failed = ($failed | append $result.name)
				}
			}
			if ($failed | is-not-empty) and not $keep_going { break }
		}
	} else {
		for rule in $rules {
			let cmds = $rule.cmds? | default []
			if ($cmds | is-empty) { continue }

			let run_rule = {|| run-cached-rule $keys $rule $verb $args $verb_config $resolved_platform $verb_default_platform }

			$ran = $ran + 1
			if $keep_going {
				let failure = rule-failure $run_rule
				if $failure != null {
					print -e $"sayt: rule '($rule.name)' failed \(exit ($failure.code))($failure.detail)"
					$failed = ($failed | append $rule.name)
				}
			} else {
				let code = (do $run_rule)
				if $code != 0 { exit $code }
			}

			if ($rule.stop? | default false) { break }
		}
	}

	if ($failed | is-not-empty) {
		print -e $"sayt: ($verb) failed: ($failed | length) of ($ran) rules failed: ($failed | str join ', ')"
		exit 1
	}

	for file in $selectors {
		if (not ($file | path exists)) {
			print -e $"Failed to generate ($file)"
			exit -1
		}
	}
}

# A rule's own command is an external like any other, so its output follows
# the output level through run-live and its exit code comes back. A module
# call (`use:`, sayt's verbs among them) is nu code that sets its own output,
# so it runs as is and a failure raises.
def --wrapped run-cmd [name: string, module: bool, ...args]: nothing -> int {
	if $module { run-nu ...$args; 0 } else { run-nu-named $name $args }
}

# The --script entry always runs the verb's default platform: gate
# tasks are spawned from arbitrary sayt verbs (e.g. verify@preview
# running `task bayt:integrate`) and must not inherit their platform.
export def --wrapped main [verb: string, ...args] {
	hide-env --ignore-errors SAYT_PLATFORM
	let args = ($args | each { |a| $a | into string })
	if $verb == "generate" { load-env (flag-env $verb $args) }
	run-rules (load-config) $verb ...$args
}

def unit-keys [config: record, rules: list, verb: string, platform: string, args: list] {
	let cfg = $config.unitCache?
	let leaf = ($env.SAYT_CONFIG? == ".bayt/checks.yaml") and ($env.BAYT_UNIT_KEYS? != null)
	if $cfg == null and not $leaf { return {} }
	let groups = ($rules | where {|r| ($r.cmds? | is-not-empty) and ($leaf or $r.unit? != null) })
	if ($groups | is-empty) { return {} }
	let roots = if $leaf {
		$env.BAYT_UNIT_KEYS | from json
	} else {
		let request = ($groups | each {|r|
			let files = if $cfg.entrypoints? == null { [] } else {
				$r.cmds | get do | str join " " | split row " "
				| where {|arg| $arg =~ $cfg.entrypoints }
				| each {|arg| $arg | path expand | path relative-to ($cfg.root | path expand) | str replace -a '\' '/' }
			}
			{name: $r.name, env: $r.unit.env?, seeded: ($r.unit.seeded? | default true), files: ($files ++ ($r.unit.files? | default [])), sources: ($r.unit.sources? | default [])}
		})
		let exclude = if ($cfg.exclude? | is-empty) { [] } else { ["--exclude" ($cfg.exclude | to json -r)] }
		$request | to json -r | ^$nu.current-exe --no-config-file --stdin $cfg.runtime unit-keys $cfg.root ...$exclude ...$cfg.sources | from json
	}
	$groups | where {|r| $r.name in $roots } | each {|r|
		let key = ([($roots | get $r.name) $verb $platform $args $config.args? $r] | to json -r | hash sha256)
		{$r.name: $key}
	} | into record
}

def run-cached-rule [keys: record, rule: record, verb: string, args: list, config: record, platform: string, default_platform: string] {
	let key = ($keys | get -o ([$rule.name] | into cell-path))
	let dir = ($env.PWD | path join .task bayt (if $verb == "integrate" { "integrate-units" } else { "units" }))
	let stamp = ($dir | path join ($rule.name | hash sha256))
	let shared_entry = if ($key != null) and ($env.BAYT_CACHE_DIR? | is-not-empty) {
		$env.BAYT_CACHE_DIR | path join "tests" $key "passed"
	} else { null }
	if ($verb in ["test", "integrate"]) and ($env.BAYT_CACHE_ENABLED? == "false") {
		rm -f $stamp
		if $shared_entry != null { rm -rf ($shared_entry | path dirname) }
	}
	if $key == null { return (run-rule $rule $verb $args $config $platform $default_platform) }
	let enabled = ($env.BAYT_CACHE_ENABLED? != "false")
	let local_hit = $enabled and ($stamp | path exists) and ((open --raw $stamp) == $key)
	let shared_hit = $enabled and (not $local_hit) and ($shared_entry != null) and ($shared_entry | path exists) and ((open --raw $shared_entry) == $key)
	if $local_hit or $shared_hit {
		if $shared_hit {
			mkdir $dir
			let tmp = (mktemp --tmpdir-path $dir "unit.XXXXXX")
			$key | save -f $tmp
			mv -f $tmp $stamp
		}
		print -e $"BAYT_CACHE HIT ($verb)/($rule.name)"
		return 0
	}
	let code = (run-rule $rule $verb $args $config $platform $default_platform)
	if $code == 0 and $enabled {
		mkdir $dir
		let tmp = (mktemp --tmpdir-path $dir "unit.XXXXXX")
		$key | save -f $tmp
		mv -f $tmp $stamp
		if $shared_entry != null {
			let sdir = ($shared_entry | path dirname)
			mkdir $sdir
			let stmp = (mktemp --tmpdir-path $sdir "passed.XXXXXX")
			$key | save -f $stmp
			mv -f $stmp $shared_entry
		}
	}
	$code
}

def run-rule [rule: record, verb: string, args: list, verb_config: record, resolved_platform: string, verb_default_platform: string] {
	let cmds = $rule.cmds
	# Verb-level args (`say.<verb>.args`) are all-or-nothing: applied
	# only when the CLI passed nothing. Rule-level `rule.args`
	# always apply (internal wiring).
	let verb_args = if ($args | is-empty) and ($resolved_platform == $verb_default_platform) {
		$verb_config.args? | default "" | str trim
	} else { "" }
	let rule_args = $rule.args? | default "" | str trim
	let all_tokens = [
		...(tokenize-configured-args $verb_args)
		...(tokenize-configured-args $rule_args)
		...($args | each { |a| {val: ($a | into string), quoted: false} })
	]
	let env_args = ($all_tokens | each { |t| quote-env-arg $t.val } | str join " ")

	# The rule's cmds run in order and the first failing cmd ends the
	# rule; it returns that cmd's exit code, 0 when all pass.
	if ($cmds | length) == 1 {
		# Single cmd: passthrough args
		let cmd = $cmds | first
		# cmd.use paths resolve against sayt's own dir, not the caller's CWD.
		let use_stmt = if ($cmd.use? | is-empty) { "" } else { $"use ((cmd-module $cmd.use) | to nuon);" }
		let args_str = (format-cmd-args $use_stmt $cmd.do $all_tokens)
		run-cmd $"($verb) ($rule.name)" ($cmd.use? | is-not-empty) -I ($_self_dir | path relpath $env.PWD) -c $"hide-env -i MISE_LOCKED; ($use_stmt) ($cmd.do) ($args_str)"
	} else {
		# Closed steps receive args through the environment; module calls retain argv.
		for cmd in $cmds {
			let use_stmt = if ($cmd.use? | is-empty) { "" } else { $"use ((cmd-module $cmd.use) | to nuon);" }
			let module_name = $cmd.use? | default "" | path parse | get stem
			let invokes_module = ($module_name != "") and (($cmd.do == $module_name) or ($cmd.do | str starts-with $"($module_name) "))
			let forwarded = if $invokes_module { format-cmd-args $use_stmt $cmd.do $all_tokens } else { "" }
			let code = (with-env { SAYT_VERB_ARGS: $env_args } {
				run-cmd $"($verb) ($rule.name)" ($cmd.use? | is-not-empty) -I ($_self_dir | path relpath $env.PWD) -c $"hide-env -i MISE_LOCKED; ($use_stmt) ($cmd.do) ($forwarded)"
			})
			if $code != 0 { return $code }
		}
		0
	}
}

def rule-failure [run: closure] {
	try {
		let code = do $run
		if $code == 0 { null } else { {code: $code, detail: ""} }
	} catch { |e|
		{code: ($e.exit_code? | default 1), detail: (if $e.exit_code? == null { $": ($e.msg)" } else { "" })}
	}
}
