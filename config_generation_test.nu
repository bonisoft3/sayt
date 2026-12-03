use std/assert

const source = (path self | path dirname)

def invoke [fixture: path]: nothing -> record {
	do { ^nu ($source | path join "sayt.nu") -d $fixture verify } | complete
}

def main [] {
	let fixture = mktemp -d
	mkdir ($fixture | path join ".bayt")
	{say: {verify: {do: "print GENERATED_VERIFY"}}} | to yaml | save ($fixture | path join ".bayt/say.yaml")
	'package say
say: verify: keep_going: false
' | save ($fixture | path join ".say.cue")
	let implicit = invoke $fixture
	assert equal $implicit.exit_code 0 $implicit.stderr
	assert not ($implicit.stdout | str contains "GENERATED_VERIFY") $implicit.stdout
	cp ($fixture | path join ".bayt/say.yaml") ($fixture | path join ".say.yaml")
	let composed = invoke $fixture
	assert equal $composed.exit_code 0 $composed.stderr
	assert ($composed.stdout | str contains "GENERATED_VERIFY") $composed.stdout
	'package say
say: verify: do: "print AUTHORED_VERIFY"
' | save -f ($fixture | path join ".say.cue")
	let conflict = invoke $fixture
	assert ($conflict.exit_code != 0) $conflict.stdout
	assert ($conflict.stderr | str contains "conflicting values") $conflict.stderr
	let selected = (do {
		cd $fixture
		^nu -c $"use ($source)/config.nu [load-config]; load-config --config .say.yaml | to json --raw"
	} | complete)
	assert equal $selected.exit_code 0 $selected.stderr
	assert equal ($selected.stdout | from json | get say.verify.do) "print GENERATED_VERIFY"
	{say: {verify: {do: "print NESTED_CHECK"}}} | to yaml | save ($fixture | path join ".bayt/checks.yaml")
	let nested = (do {
		cd $fixture
		^nu -c $"use ($source)/config.nu [load-config]; load-config --config .bayt/checks.yaml | to json --raw"
	} | complete)
	assert equal $nested.exit_code 0 $nested.stderr
	assert equal ($nested.stdout | from json | get say.verify.do) "print NESTED_CHECK"

	# A bare nuon record is a valid .say.nu: the loader, not the script, turns the
	# value into JSON, so a value that needs quoting (`^`) cannot leak to cue.
	'{say: {verify: {do: "^echo NUON_VERIFY", use: ""}}}' | save ($fixture | path join ".say.nu")
	let nuon = (do {
		cd $fixture
		^nu -c $"use ($source)/config.nu [load-config]; load-config --config .say.nu | to json --raw"
	} | complete)
	assert equal $nuon.exit_code 0 $nuon.stderr
	assert equal ($nuon.stdout | from json | get say.verify.rules.0.cmds.0.do) "^echo NUON_VERIFY"
	'{say: {verify: {do: "print YAML"}}} | to yaml' | save -f ($fixture | path join ".say.nu")
	let text = (do {
		cd $fixture
		^nu -c $"use ($source)/config.nu [load-config]; load-config --config .say.nu"
	} | complete)
	assert ($text.exit_code != 0) $text.stdout
	assert ($text.stderr | str contains ".say.nu must end with a record, got string") $text.stderr
	rm ($fixture | path join ".say.nu")

	'package say
say: verify: keep_going: false
' | save -f ($fixture | path join ".say.cue")
	{say: {verify: {do: "print AUTHORED_VERIFY"}}} | to yaml | save -f ($fixture | path join ".say.yaml")
	rm ($fixture | path join ".bayt/say.yaml")
	let legacy = invoke $fixture
	assert equal $legacy.exit_code 0 $legacy.stderr
	assert ($legacy.stdout | str contains "AUTHORED_VERIFY") $legacy.stdout

	# Go's YAML emitter writes hex strings matching `^[0-9]+e[0-9]+$` (> f64::MAX)
	# unquoted, which `from yaml` parsed as float `inf` or rejected as map keys.
	'say:
  lint:
    rulemap:
      hex:
        data:
          "4512e350": "4512e350"
' | save -f ($fixture | path join ".say.yaml")
	let hex_cfg = (do {
		cd $fixture
		^nu -c $"use (($source | path join 'config.nu') | to nuon) [load-config]; load-config --config .say.yaml | get say.lint.rules | where name == hex | first | get data | to json --raw"
	} | complete)
	assert equal $hex_cfg.exit_code 0 $hex_cfg.stderr
	assert equal ($hex_cfg.stdout | from json | get "4512e350") "4512e350"

	# A literal `--config` / `SAYT_CONFIG` path inside `[locale]` must not be fed to `glob`.
	let bracket_dir = ($fixture | path join "[locale]")
	mkdir $bracket_dir
	{say: {verify: {do: "print BRACKET_CONFIG"}}} | to yaml | save ($bracket_dir | path join "checks.yaml")
	let bracket_cfg = (do {
		cd $fixture
		^nu -c $"use (($source | path join 'config.nu') | to nuon) [load-config]; load-config --config '[locale]/checks.yaml' | to json --raw"
	} | complete)
	assert equal $bracket_cfg.exit_code 0 $bracket_cfg.stderr
	assert equal ($bracket_cfg.stdout | from json | get say.verify.do) "print BRACKET_CONFIG"

	rm -rf $fixture
	print "config_generation_test: generated configuration requires explicit glue and selectors stay isolated"
}
