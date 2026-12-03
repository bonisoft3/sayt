#!/usr/bin/env nu
# Tests for verb dispatch: config overrides, script overrides, parameter flow
# Run with: nu verb_dispatch_test.nu (from plugins/sayt directory)

use std/assert

def main [] {
	# These read a rule's output to tell which rule ran; below verbose it goes to a log.
	$env.SAYT_VERBOSITY = "verbose"
	print "Running verb dispatch tests...\n"

	test_verify_default_is_nop
	test_simple_do_override
	test_script_override_via_sayt_verb_nu
	test_script_override_via_sayt_nu_with_verb
	test_sayt_nu_without_verb_falls_through
	test_single_cmd_passes_args_as_passthrough
	test_args_with_cmdless_rule
	test_sayt_nu_can_import_sayt_modules
	test_failing_do_propagates_exit_code
	test_passing_do_exits_zero
	test_failing_do_stops_subsequent_cmds
	test_numeric_flag_value_does_not_crash_dispatch
	test_bool_flag_value_does_not_crash_dispatch
	test_rulemap_keeps_project_locking
	test_metacharacter_and_multispace_args_survive_rulemap
	test_typed_module_flags_survive_rulemap

	print "\nAll verb dispatch tests passed!"
}

# Locking is the project config's: an inherited MISE_LOCKED=0, from an older
# wrapper or a shell, must not unlock the rules' commands, in either branch.
def test_rulemap_keeps_project_locking [] {
	let root = make-test-dir
	'[settings]
locked = true
' | save ($root | path join ".mise.toml")
	"" | save ($root | path join "global.mise.toml")
	for count in [1 2] {
		let cmds = 1..$count | each { {do: "mise exec -- mise settings get locked"} }
		{say: {verify: {rulemap: {locked: {priority: -1, stop: true, cmds: $cmds}}}}}
			| to yaml | save -f ($root | path join ".say.yaml")
		let result = with-env {
			MISE_LOCKED: "0",
			MISE_GLOBAL_CONFIG_FILE: ($root | path join "global.mise.toml"),
			MISE_TRUSTED_CONFIG_PATHS: $root
		} {
			do { ^$nu.current-exe --no-config-file sayt.nu -d $root verify } | complete
		}
		assert equal $result.exit_code 0 $result.stderr
		assert equal ($result.stdout | lines | where $it == "true" | length) $count $result.stdout
	}
	rm -rf $root
}

def make-test-dir [] {
	let tmpdir = (mktemp -d)
	# Copy config.cue so load-config can find it via FILE_PWD resolution
	# The test runs sayt.nu which sets FILE_PWD to its own directory,
	# so config.cue is already found. We just need the tmpdir for -d flag.
	$tmpdir
}

def test_verify_default_is_nop [] {
	print "test verify with no config is a nop (exit 0)..."
	let tmpdir = (make-test-dir)
	# verify should succeed silently — no skaffold.yaml required
	let result = (do { nu sayt.nu -d $tmpdir verify } | complete)
	assert ($result.exit_code == 0) $"verify should exit 0 as nop, got exit code ($result.exit_code): ($result.stderr)"
	rm -rf $tmpdir
}

def test_simple_do_override [] {
	print "test say.verify custom rule overrides builtin..."
	let tmpdir = (make-test-dir)
	# Add a custom rule with higher priority (-1 < 0) so it runs before builtin
	'say:
  verify:
    rulemap:
      custom:
        priority: -1
        cmds:
          - do: "echo CUSTOM_VERIFY"
' | save ($tmpdir | path join ".say.yaml")
	let result = (do { nu sayt.nu -d $tmpdir verify } | complete)
	assert ($result.stdout | str contains "CUSTOM_VERIFY") $"expected CUSTOM_VERIFY in output, got: ($result.stdout)"
	rm -rf $tmpdir
}

def test_script_override_via_sayt_verb_nu [] {
	print "test .sayt.verify.nu overrides verify..."
	let tmpdir = (make-test-dir)
	'def --wrapped main [...args] { let a = ($args | str join " "); print $"SCRIPT_VERIFY ($a)" }
' | save ($tmpdir | path join ".sayt.verify.nu")
	let result = (do { nu sayt.nu -d $tmpdir verify --flag1 } | complete)
	assert ($result.stdout | str contains "SCRIPT_VERIFY") $"expected SCRIPT_VERIFY, got: ($result.stdout)($result.stderr)"
	assert ($result.stdout | str contains "--flag1") $"expected --flag1 passthrough, got: ($result.stdout)"
	rm -rf $tmpdir
}

def test_script_override_via_sayt_nu_with_verb [] {
	print "test .sayt.nu with 'main verify' overrides verify..."
	let tmpdir = (make-test-dir)
	'def main [] {}
export def --wrapped "main verify" [...args] { let a = ($args | str join " "); print $"SAYT_NU_VERIFY ($a)" }
export def "main build" [...args] { print "SAYT_NU_BUILD" }
' | save ($tmpdir | path join ".sayt.nu")
	let result = (do { nu sayt.nu -d $tmpdir verify --extra-flag } | complete)
	assert ($result.stdout | str contains "SAYT_NU_VERIFY") $"expected SAYT_NU_VERIFY, got: ($result.stdout)($result.stderr)"
	assert ($result.stdout | str contains "--extra-flag") $"expected --extra-flag passthrough, got: ($result.stdout)"
	rm -rf $tmpdir
}

def test_sayt_nu_without_verb_falls_through [] {
	print "test .sayt.nu without 'main verify' falls through to config/builtin..."
	let tmpdir = (make-test-dir)
	# .sayt.nu defines build but NOT verify
	'def main [] {}
export def "main build" [...args] { print "SAYT_NU_BUILD" }
' | save ($tmpdir | path join ".sayt.nu")
	# verify should still work (nop default), not error
	let result = (do { nu sayt.nu -d $tmpdir verify } | complete)
	assert ($result.exit_code == 0) $"verify should fall through to nop, got: ($result.exit_code) ($result.stderr)"
	rm -rf $tmpdir
}

def test_single_cmd_passes_args_as_passthrough [] {
	print "test single-cmd rule appends args to command..."
	let tmpdir = (make-test-dir)
	# Add a custom rule with higher priority so it runs before builtin
	'say:
  verify:
    rulemap:
      custom:
        priority: -1
        cmds:
          - do: "^echo VERIFY_WITH"
' | save ($tmpdir | path join ".say.yaml")
	let result = (do { nu sayt.nu -d $tmpdir verify --extra } | complete)
	assert ($result.stdout | str contains "VERIFY_WITH") $"expected VERIFY_WITH, got: ($result.stdout)"
	# Args should be appended to the echo command
	assert ($result.stdout | str contains "--extra") $"expected --extra appended, got: ($result.stdout)"
	rm -rf $tmpdir
}

# Every pronto app declares `integrate: rulemap: builtin: stop: false`, a rule
# with no cmds; the arg-selector filter read `$rule.cmds` unguarded, so any
# argument to integrate (sayt/ci passes `--target ci`) died on a missing column.
def test_args_with_cmdless_rule [] {
	print "test args beside a rule without cmds..."
	let tmpdir = (make-test-dir)
	'say:
  verify:
    rulemap:
      builtin:
        stop: false
      custom:
        priority: -1
        cmds:
          - do: "^echo VERIFY_WITH"
' | save ($tmpdir | path join ".say.yaml")
	let result = (do { nu sayt.nu -d $tmpdir verify --extra } | complete)
	assert ($result.exit_code == 0) $"expected exit 0, got ($result.exit_code): ($result.stderr)"
	assert ($result.stdout | str contains "--extra") $"expected --extra appended, got: ($result.stdout)"
	rm -rf $tmpdir
}

def test_failing_do_propagates_exit_code [] {
	print "test a failing verb cmd propagates its non-zero exit..."
	let tmpdir = (make-test-dir)
	# A lint/build that always exits 0 is worse than none. A `do:` whose
	# command fails MUST fail the verb — nushell does not `set -e`, so
	# run-verb has to check LAST_EXIT_CODE explicitly.
	'say:
  verify:
    rulemap:
      custom:
        priority: -1
        cmds:
          - do: "^sh -c \"exit 5\""
' | save ($tmpdir | path join ".say.yaml")
	let result = (do { nu sayt.nu -d $tmpdir verify } | complete)
	assert ($result.exit_code == 5) $"failing do must propagate exit 5, got: ($result.exit_code)"
	rm -rf $tmpdir
}

def test_passing_do_exits_zero [] {
	print "test a passing verb cmd still exits 0 (no false failures)..."
	let tmpdir = (make-test-dir)
	'say:
  verify:
    rulemap:
      custom:
        priority: -1
        cmds:
          - do: "^sh -c true"
' | save ($tmpdir | path join ".say.yaml")
	let result = (do { nu sayt.nu -d $tmpdir verify } | complete)
	assert ($result.exit_code == 0) $"passing do must exit 0, got: ($result.exit_code) ($result.stderr)"
	rm -rf $tmpdir
}

def test_failing_do_stops_subsequent_cmds [] {
	print "test fail-fast: a failing cmd stops later cmds in the rule..."
	let tmpdir = (make-test-dir)
	# First cmd fails; the second must never run (fail-fast).
	'say:
  verify:
    rulemap:
      custom:
        priority: -1
        cmds:
          - do: "^sh -c \"exit 4\""
          - do: "^sh -c \"touch should-not-exist\""
' | save ($tmpdir | path join ".say.yaml")
	let result = (do { nu sayt.nu -d $tmpdir verify } | complete)
	assert ($result.exit_code == 4) $"first-cmd failure must propagate exit 4, got: ($result.exit_code)"
	assert (not ($tmpdir | path join "should-not-exist" | path exists)) "second cmd ran despite the first failing — not fail-fast"
	rm -rf $tmpdir
}

# A bare numeric-looking arg value (e.g. a --some-port 2375-style flag) is a
# nu integer literal to the CLI's own tokenizer, not a string, regardless of
# how the flag it follows is typed downstream — dispatch's own arg handling
# must not assume every element is a string.
def test_numeric_flag_value_does_not_crash_dispatch [] {
	print "test a bare numeric flag value does not crash dispatch..."
	let tmpdir = (make-test-dir)
	'say:
  verify:
    rulemap:
      custom:
        priority: -1
        cmds:
          - do: "^echo NUMERIC_OK"
' | save ($tmpdir | path join ".say.yaml")
	let result = (do { nu sayt.nu -d $tmpdir verify --some-port 2375 } | complete)
	assert ($result.exit_code == 0) $"expected exit 0, got: ($result.exit_code) ($result.stderr)"
	assert ($result.stdout | str contains "NUMERIC_OK") $"expected NUMERIC_OK, got: ($result.stdout)"
	rm -rf $tmpdir
}

# A bare `true`/`false` arg value is a nu bool literal to the CLI's own
# tokenizer, same as the numeric case — but nu's parser rejects a bool
# literal outright against a string-typed rest param, so a type
# constraint alone can't be the fix here.
def test_bool_flag_value_does_not_crash_dispatch [] {
	print "test a bare bool flag value does not crash dispatch..."
	let tmpdir = (make-test-dir)
	'say:
  verify:
    rulemap:
      custom:
        priority: -1
        cmds:
          - do: "^echo BOOL_OK"
' | save ($tmpdir | path join ".say.yaml")
	let result = (do { nu sayt.nu -d $tmpdir verify --some-flag true --other-flag false } | complete)
	assert ($result.exit_code == 0) $"expected exit 0, got: ($result.exit_code) ($result.stderr)"
	assert ($result.stdout | str contains "BOOL_OK") $"expected BOOL_OK, got: ($result.stdout)"
	rm -rf $tmpdir
}

# Guards nushell 0.115 on Windows, where an `-I` search path does not resolve a
# relative `use` from an entry script — sayt must import .sayt.nu under a const
# NU_LIB_DIRS instead for its `use tools.nu` to find sayt's own tools.nu.
def test_sayt_nu_can_import_sayt_modules [] {
	print "test .sayt.nu can import tools.nu from sayt..."
	let tmpdir = (make-test-dir)
	'use tools.nu
def main [] {}
export def "main verify" [...args] { print "TOOLS_IMPORTED_OK" }
' | save ($tmpdir | path join ".sayt.nu")
	let result = (do { nu sayt.nu -d $tmpdir verify } | complete)
	assert ($result.exit_code == 0) $"should succeed, got: ($result.exit_code) ($result.stderr)"
	assert ($result.stdout | str contains "TOOLS_IMPORTED_OK") $"expected TOOLS_IMPORTED_OK, got: ($result.stdout)"
	rm -rf $tmpdir
}

# `str join " " | split row " "` collapsed runs of spaces inside quoted args and
# dropped `""`, while unquoted non-space args let `|`, `()`, `$`, `#`, `;`, `{}`
# execute in `nu -c`.
def test_metacharacter_and_multispace_args_survive_rulemap [] {
	print "test metacharacter, empty, and multi-space args survive rulemap intact..."
	let tmpdir = (make-test-dir)
	'export def --wrapped main [...xs] { print ($xs | to json -r) }' | save ($tmpdir | path join "dump.nu")
	'say:
  verify:
    rulemap:
      custom:
        priority: -1
        stop: true
        cmds:
          - do: "use ./dump.nu; dump"
' | save ($tmpdir | path join ".say.yaml")
	let tricky = ["a|b" "foo(bar)" "$env.HOME" "{\"a\":1}" "#foo" "a;id" "" "hello   world"]
	let result = (do { ^$nu.current-exe sayt.nu -d $tmpdir verify ...$tricky } | complete)
	rm -rf $tmpdir
	assert equal $result.exit_code 0 $result.stderr
	assert equal ($result.stdout | str trim | from json) $tricky
}

# Typed custom-command flags (`duration`, `float`, `filesize`, 19-digit `int`)
# must stay unquoted so Nushell's parser binds them to their declared types.
def test_typed_module_flags_survive_rulemap [] {
	print "test typed custom-command flags and bool/datetime positionals survive rulemap dispatch..."
	let tmpdir = (make-test-dir)
	'export def main [pos_bool: bool, pos_dt: datetime, --timeout: duration, --ratio: float, --limit: int, --hex: int, --size: filesize, --since: datetime, --label: string, --enabled] {
	print ([$pos_bool ($pos_dt | format date "%Y-%m-%d") ($timeout / 1sec) $ratio $limit $hex ($size / 1mb) ($since | format date "%Y-%m-%dT%H:%M:%SZ") $label $enabled] | to json -r)
}' | save ($tmpdir | path join "typed.nu")
	'say:
  verify:
    rulemap:
      custom:
        priority: -1
        stop: true
        cmds:
          - do: "use ./typed.nu; typed"
' | save ($tmpdir | path join ".say.yaml")
	let result = (do { ^$nu.current-exe sayt.nu -d $tmpdir verify false 2026-12-02 --timeout 5sec --ratio=1e3 --limit 9223372036854775807 --hex 0x10 --size 10mb --since=2026-12-02T12:30:00Z --label "a|b" --enabled=true } | complete)
	assert equal $result.exit_code 0 $result.stderr
	assert equal ($result.stdout | str trim | from json) [false "2026-12-02" 5 1000.0 9223372036854775807 16 10 "2026-12-02T12:30:00Z" "a|b" true]

	'export def main [] { print "ROOT" }
export def check [--label: string] { print $"SUB:($label)" }' | save ($tmpdir | path join "submod.nu")
	'say:
  verify:
    rulemap:
      custom:
        priority: -1
        stop: true
        cmds:
          - do: "use ./submod.nu; submod"
' | save -f ($tmpdir | path join ".say.yaml")
	let sub_res = (do { ^$nu.current-exe sayt.nu -d $tmpdir verify check --label "two words" } | complete)
	assert equal $sub_res.exit_code 0 $sub_res.stderr
	assert equal ($sub_res.stdout | str trim) "SUB:two words"

	'say:
  verify:
    rulemap:
      custom:
        priority: -1
        stop: true
        args: "basename"
        cmds:
          - do: "alias p = path; pwd | p"
' | save -f ($tmpdir | path join ".say.yaml")
	let pipe_res = (do { ^$nu.current-exe sayt.nu -d $tmpdir verify } | complete)
	assert equal $pipe_res.exit_code 0 $pipe_res.stderr
	assert equal ($pipe_res.stdout | str trim) ($tmpdir | path expand | path basename)

	'export def main [s: string, p: string, b: bool, n: int, plus: int, dot_lead: float, dot_trail: float, rng: range, --opt: string] { print ([$s $p $b $n $plus $dot_lead $dot_trail ($rng | each { $in }) $opt] | to json -r) }' | save ($tmpdir | path join "qstr.nu")
	'say:
  verify:
    rulemap:
      custom:
        priority: -1
        stop: true
        args: "\"false\" \"--opt=false\" false 1_000 +7 .5 1. 1..3 --opt=\"2026-12-02\""
        cmds:
          - do: "use ./qstr.nu; qstr"
' | save -f ($tmpdir | path join ".say.yaml")
	let qstr_res = (do { ^$nu.current-exe sayt.nu -d $tmpdir verify } | complete)
	assert equal $qstr_res.exit_code 0 $qstr_res.stderr
	assert equal ($qstr_res.stdout | str trim | from json) ["false" "--opt=false" false 1000 7 0.5 1.0 [1 2 3] "2026-12-02"]

	'export def "v1.0" [target: string] { print $"REL:($target)" }
export def main [v: string] { print $"MAIN:($v)" }
export def "sub deep leaf" [x: string] { print $"LEAF:($x)" }
export def sub [...xs] { print $"SUB_FALLBACK:($xs | to json -r)" }
export def untyped [id, pos: string, --bool] { print ([($id | describe) $id $pos $bool] | to json -r) }' | save ($tmpdir | path join "rel.nu")
	'say:
  verify:
    rulemap:
      custom:
        priority: -1
        stop: true
        args: "v1.0 prod"
        cmds:
          - do: "use ./rel.nu; rel"
' | save -f ($tmpdir | path join ".say.yaml")
	let rel_res = (do { ^$nu.current-exe sayt.nu -d $tmpdir verify } | complete)
	assert equal $rel_res.exit_code 0 $rel_res.stderr
	assert equal ($rel_res.stdout | str trim) "REL:prod"

	'say:
  verify:
    rulemap:
      custom:
        priority: -1
        stop: true
        args: "leaf ok"
        cmds:
          - do: "use ./rel.nu; rel sub deep"
' | save -f ($tmpdir | path join ".say.yaml")
	let deep_res = (do { ^$nu.current-exe sayt.nu -d $tmpdir verify } | complete)
	assert equal $deep_res.exit_code 0 $deep_res.stderr
	assert equal ($deep_res.stdout | str trim) "LEAF:ok"

	'say:
  verify:
    rulemap:
      custom:
        priority: -1
        stop: true
        args: "001 -- --bool"
        cmds:
          - do: "use ./rel.nu; rel untyped"
' | save -f ($tmpdir | path join ".say.yaml")
	let sep_res = (do { ^$nu.current-exe sayt.nu -d $tmpdir verify } | complete)
	rm -rf $tmpdir
	assert equal $sep_res.exit_code 0 $sep_res.stderr
	assert equal ($sep_res.stdout | str trim | from json) ["string" "001" "--bool" false]
}
