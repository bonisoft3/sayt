#!/usr/bin/env nu
# Tests for generate and lint verb dispatch through run-verb
# Covers: run-all mode, force flag, file filtering, output validation,
#         script overrides for generate/lint, multi-cmd SAYT_VERB_ARGS
# Run with: nu generate_lint_test.nu (from plugins/sayt directory)

use std/assert

def main [] {
	# These read a rule's output to tell which rule ran; below verbose it goes to a log.
	$env.SAYT_VERBOSITY = "verbose"
	print "Running generate and lint verb tests...\n"

	test_generate_runs_all_rules
	test_generate_force_flag
	test_generate_flag_is_not_a_selector
	test_generate_flag_value
	test_config_flags_default_forwards_to_verb
	test_generate_file_filtering
	test_generate_output_validation_fails
	test_generate_script_override
	test_lint_runs_all_rules
	test_lint_script_override
	test_multi_cmd_passes_args_as_env
	test_program_does_not_select_a_terminal

	print "\nAll generate and lint verb tests passed!"
}

def test_program_does_not_select_a_terminal [] {
	let root = mktemp -d
	"package fixture" | save ($root | path join "program.cue")
	{say: {generate: {rulemap: {"auto-cue": null, "auto-gomplate": null}}}}
		| to yaml | save ($root | path join ".say.yaml")
	let result = do { ^$nu.current-exe sayt.nu -d $root generate } | complete
	assert equal $result.exit_code 0 $result.stderr
	assert (not ($root | path join "program_terminal.cue" | path exists))
	rm -rf $root
}

def test_generate_runs_all_rules [] {
	print "test generate executes all matching rules (run-all mode)..."
	let tmpdir = (mktemp -d)
	'say:
  generate:
    rulemap:
      auto-gomplate: null
      auto-cue: null
      rule-a:
        cmds:
          - do: "print RULE_A"
      rule-b:
        cmds:
          - do: "print RULE_B"
' | save ($tmpdir | path join ".say.yaml")
	let result = (do { nu sayt.nu -d $tmpdir generate } | complete)
	assert ($result.exit_code == 0) $"generate should exit 0, got: ($result.exit_code) ($result.stderr)"
	assert ($result.stdout | str contains "RULE_A") $"expected RULE_A in output, got: ($result.stdout)"
	assert ($result.stdout | str contains "RULE_B") $"expected RULE_B in output, got: ($result.stdout)"
	rm -rf $tmpdir
}

def test_generate_force_flag [] {
	print "test generate --force sets SAY_GENERATE_ARGS_FORCE env..."
	let tmpdir = (mktemp -d)
	'say:
  generate:
    rulemap:
      auto-gomplate: null
      auto-cue: null
      check-force:
        cmds:
          - do: "print $env.SAY_GENERATE_ARGS_FORCE?"
' | save ($tmpdir | path join ".say.yaml")
	let with_force = (do { nu sayt.nu -d $tmpdir generate --force } | complete)
	assert ($with_force.stdout | str contains "true") $"expected 'true' with --force, got: ($with_force.stdout)"
	let without_force = (do { nu sayt.nu -d $tmpdir generate } | complete)
	assert (not ($without_force.stdout | str contains "true")) $"expected FORCE unset without --force, got: ($without_force.stdout)"
	rm -rf $tmpdir
}

# generate's positional args are output files checked to exist after the
# rules run; a mirrored `--flag` checked that way failed the verb with
# "Failed to generate --force" after every rule had succeeded.
def test_generate_flag_is_not_a_selector [] {
	print "test generate --force is not an output selector..."
	let tmpdir = (mktemp -d)
	'say:
  generate:
    rulemap:
      auto-gomplate: null
      auto-cue: null
      gen-a:
        cmds:
          - do: "\"a\" | save --force a.txt"
            outputs:
              - a.txt
' | save ($tmpdir | path join ".say.yaml")
	let bare = (do { nu sayt.nu -d $tmpdir generate --force } | complete)
	assert equal $bare.exit_code 0 $bare.stderr
	let selected = (do { nu sayt.nu -d $tmpdir generate --force a.txt } | complete)
	assert equal $selected.exit_code 0 $selected.stderr
	let missing = (do { nu sayt.nu -d $tmpdir generate --force missing.txt } | complete)
	assert ($missing.exit_code != 0) "a missing selector must still fail with --force"
	assert ($missing.stderr | str contains "Failed to generate missing.txt") $missing.stderr
	rm -rf $tmpdir
}

def test_generate_flag_value [] {
	print "test generate --flag=value carries the value into SAY_GENERATE_ARGS_FLAG..."
	# A rule that needs a value, such as the browser release's Pages prefix,
	# reads it from this variable; a bare flag still reads "true".
	let tmpdir = (mktemp -d)
	'say:
  generate:
    rulemap:
      auto-gomplate: null
      auto-cue: null
      check-base:
        cmds:
          - do: "print $env.SAY_GENERATE_ARGS_BASE?"
' | save ($tmpdir | path join ".say.yaml")
	let result = (do { nu sayt.nu -d $tmpdir generate --base=/truco } | complete)
	assert equal $result.exit_code 0 $result.stderr
	let direct = (do { nu sayt.nu -d $tmpdir --script rulemap.nu -- generate --base=/direct } | complete)
	assert equal $direct.exit_code 0 $direct.stderr
	assert ($direct.stdout | str contains "/direct") $direct.stdout
	assert ($result.stdout | str contains "/truco") $"expected /truco from --base=/truco, got: ($result.stdout) ($result.stderr)"
	rm -rf $tmpdir
}

def test_config_flags_default_forwards_to_verb [] {
	print "test say.<verb>.flags forwards a default flag to the builtin verb..."
	# `flags:` sets defaults for the sayt verb *command* (`main generate`), so
	# `--force` here becomes SAY_GENERATE_ARGS_FORCE without the CLI passing it.
	# Contrast `args:`, which feeds the verb's leaf command / generate selectors
	# and can't reach a wrapper flag like --force. This is what devserver's
	# `generate: flags: "--force"` relies on.
	let tmpdir = (mktemp -d)
	'say:
  generate:
    flags: "--force"
    rulemap:
      auto-gomplate: null
      auto-cue: null
      check-force:
        cmds:
          - do: "print $env.SAY_GENERATE_ARGS_FORCE?"
' | save ($tmpdir | path join ".say.yaml")
	let result = (do { nu sayt.nu -d $tmpdir generate } | complete)
	assert ($result.stdout | str contains "true") $"expected 'true' from flags: --force default, got: ($result.stdout) ($result.stderr)"
	rm -rf $tmpdir
}

def test_generate_file_filtering [] {
	print "test generate filters rules by output files..."
	let tmpdir = (mktemp -d)
	'say:
  generate:
    rulemap:
      auto-gomplate: null
      auto-cue: null
      gen-a:
        cmds:
          - do: "print GEN_A; \"a\" | save a.txt"
            outputs:
              - a.txt
      gen-b:
        cmds:
          - do: "print GEN_B; \"b\" | save b.txt"
            outputs:
              - b.txt
' | save ($tmpdir | path join ".say.yaml")
	let result = (do { nu sayt.nu -d $tmpdir generate a.txt } | complete)
	assert ($result.exit_code == 0) $"generate should exit 0, got: ($result.exit_code) ($result.stderr)"
	assert ($result.stdout | str contains "GEN_A") $"expected GEN_A, got: ($result.stdout)"
	assert (not ($result.stdout | str contains "GEN_B")) $"unexpected GEN_B in output, should be filtered: ($result.stdout)"
	assert ($tmpdir | path join "a.txt" | path exists) "a.txt should be created"
	assert (not ($tmpdir | path join "b.txt" | path exists)) "b.txt should not be created"
	rm -rf $tmpdir
}

def test_generate_output_validation_fails [] {
	print "test generate fails when requested output file not created..."
	let tmpdir = (mktemp -d)
	'say:
  generate:
    rulemap:
      auto-gomplate: null
      auto-cue: null
      noop:
        cmds:
          - do: "print NOOP"
            outputs:
              - missing.txt
' | save ($tmpdir | path join ".say.yaml")
	let result = (do { nu sayt.nu -d $tmpdir generate missing.txt } | complete)
	assert ($result.exit_code != 0) $"generate should fail when output missing, got exit: ($result.exit_code)"
	rm -rf $tmpdir
}

def test_generate_script_override [] {
	print "test .sayt.generate.nu overrides generate config rules..."
	let tmpdir = (mktemp -d)
	'say:
  generate:
    rulemap:
      auto-gomplate: null
      auto-cue: null
      should-not-run:
        cmds:
          - do: "print SHOULD_NOT_RUN"
' | save ($tmpdir | path join ".say.yaml")
	'def main [...args] { print "GENERATE_SCRIPT_OVERRIDE" }
' | save ($tmpdir | path join ".sayt.generate.nu")
	let result = (do { nu sayt.nu -d $tmpdir generate } | complete)
	assert ($result.stdout | str contains "GENERATE_SCRIPT_OVERRIDE") $"expected GENERATE_SCRIPT_OVERRIDE, got: ($result.stdout)"
	assert (not ($result.stdout | str contains "SHOULD_NOT_RUN")) $"config rule should not run when script overrides, got: ($result.stdout)"
	rm -rf $tmpdir
}

def test_lint_runs_all_rules [] {
	print "test lint executes all matching rules (run-all mode)..."
	let tmpdir = (mktemp -d)
	'say:
  lint:
    rulemap:
      auto-cue: null
      lint-a:
        cmds:
          - do: "print LINT_A"
      lint-b:
        cmds:
          - do: "print LINT_B"
' | save ($tmpdir | path join ".say.yaml")
	let result = (do { nu sayt.nu -d $tmpdir lint } | complete)
	assert ($result.exit_code == 0) $"lint should exit 0, got: ($result.exit_code) ($result.stderr)"
	assert ($result.stdout | str contains "LINT_A") $"expected LINT_A, got: ($result.stdout)"
	assert ($result.stdout | str contains "LINT_B") $"expected LINT_B, got: ($result.stdout)"
	rm -rf $tmpdir
}

def test_lint_script_override [] {
	print "test .sayt.lint.nu overrides lint config rules..."
	let tmpdir = (mktemp -d)
	'def main [...args] { print "LINT_SCRIPT_OVERRIDE" }
' | save ($tmpdir | path join ".sayt.lint.nu")
	let result = (do { nu sayt.nu -d $tmpdir lint } | complete)
	assert ($result.stdout | str contains "LINT_SCRIPT_OVERRIDE") $"expected LINT_SCRIPT_OVERRIDE, got: ($result.stdout)"
	rm -rf $tmpdir
}

def test_multi_cmd_passes_args_as_env [] {
	print "test multi-cmd rule passes args via SAYT_VERB_ARGS env..."
	let tmpdir = (mktemp -d)
	let sink = ($tmpdir | path join "sink.nu")
	$"say:
  verify:
    rulemap:
      custom:
        priority: -1
        stop: true
        cmds:
          - do: \"print CMD1\"
          - do: 'use tools.nu [split-env-args]; print \({raw: $env.SAYT_VERB_ARGS, parsed: \(split-env-args $env.SAYT_VERB_ARGS\)} | to json -r\)'
          - use: ($sink | to json -r)
            do: \"sink\"
" | save ($tmpdir | path join ".say.yaml")
	'export def --wrapped main [...xs] { print ({dispatched: $xs} | to json -r) }' | save $sink
	let simple = (do { ^$nu.current-exe sayt.nu -d $tmpdir verify --my-arg value } | complete)
	assert equal $simple.exit_code 0 $simple.stderr
	let simple_lines = ($simple.stdout | lines)
	assert equal $simple_lines.0 "CMD1"
	assert equal ($simple_lines.1 | from json) {raw: "--my-arg value", parsed: ["--my-arg" "value"]}
	assert equal ($simple_lines.2 | from json) {dispatched: ["--my-arg" "value"]}

	let one_spaced = (do { ^$nu.current-exe sayt.nu -d $tmpdir verify "a b" } | complete | get stdout | lines | get 1 | from json)
	let two_plain = (do { ^$nu.current-exe sayt.nu -d $tmpdir verify a b } | complete | get stdout | lines | get 1 | from json)
	assert ($one_spaced.raw != $two_plain.raw) $"single 'a b' and two 'a' 'b' must stay distinct: ($one_spaced.raw)"
	assert equal $one_spaced.parsed ["a b"]
	assert equal $two_plain.parsed ["a" "b"]

	let tricky = ["a b" "" "a\"b" "x\\y" "hello   world" "--my-arg" "value"]
	let full = (do { ^$nu.current-exe sayt.nu -d $tmpdir verify ...$tricky } | complete)
	assert equal $full.exit_code 0 $full.stderr
	let full_lines = ($full.stdout | lines)
	assert equal (($full_lines.1 | from json).parsed) $tricky
	assert equal (($full_lines.2 | from json).dispatched) $tricky

	# Configured verb/rule args with double- and single-quoted spaces must decode
	# identically in SAYT_VERB_ARGS and in module dispatch, including subcommands.
	'export def --wrapped check [...xs] { print ({dispatched: $xs} | to json -r) }' | save -f $sink
	$"say:
  verify:
    args: 'check --verb-opt=\"two words\"'
    rulemap:
      custom:
        priority: -1
        stop: true
        args: \"--rule-opt 'three separate words'\"
        cmds:
          - do: 'use tools.nu [split-env-args]; print \({parsed: \(split-env-args $env.SAYT_VERB_ARGS\)} | to json -r\)'
          - use: ($sink | to json -r)
            do: \"sink\"
" | save -f ($tmpdir | path join ".say.yaml")
	let cfg_default = (do { ^$nu.current-exe sayt.nu -d $tmpdir verify } | complete)
	rm -rf $tmpdir
	assert equal $cfg_default.exit_code 0 $cfg_default.stderr
	let cfg_lines = ($cfg_default.stdout | lines)
	assert equal (($cfg_lines.0 | from json).parsed) ["check" "--verb-opt=two words" "--rule-opt" "three separate words"]
	assert equal (($cfg_lines.1 | from json).dispatched) ["--verb-opt=two words" "--rule-opt" "three separate words"]
}
