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
	layers
}

def load [fixture: path]: nothing -> record {
	do { cd $fixture; ^nu -c $"use (($source | path join 'config.nu') | to nuon) [load-config]; load-config | to json --raw" } | complete
}

# The .say.* data files were peers, so a person could not change what a
# generator wrote without a conflict. Resolving a layer through config.cue
# before the next one would hand its `do` and `jobs` to the schema's defaults.
def layers [] {
	let fixture = mktemp -d
	{say: {
		build: {do: "print GENERATED", jobs: 2}
		lint: {rulemap: {gen: {do: "print GEN"}, keep: {do: "print KEEP"}}}
		test: {rulemap: {a: {do: "print A"}, listed: {cmds: [{use: "./old.nu", do: "run"}]}}}
	}} | to json | save ($fixture | path join ".say.json")
	'{say: {build: {jobs: 3}, test: {rulemap: {b: {do: "print B"}}}}}' | save ($fixture | path join ".say.nu")
	{say: {build: {do: "print MINE"}, lint: {rulemap: {gen: null, mine: {do: "print MINE"}}}, test: {rulemap: {listed: {cmds: [{do: "run"}]}}}}} | to yaml | save ($fixture | path join ".say.yaml")
	let folded = load $fixture
	assert equal $folded.exit_code 0 $folded.stderr
	let say = $folded.stdout | from json | get say
	assert equal ($say.build | select do jobs) {do: "print MINE", jobs: 3}
	assert equal ($say.lint.rules | get name | where $it in [gen keep mine]) [keep mine]
	assert equal ($say.test.rules | get name | where $it in [a b]) [a b]
	# A list is replaced whole: unified, the lower element's `use` would stay
	# on a command that left it out.
	assert equal ($say.test.rules | where name == listed | get 0.cmds.0.use?) null

	# .say.cue is schema: it adds beside the layers and constrains them.
	"package say\nsay: lint: rulemap: fromcue: do: \"print CUE\"\n" | save ($fixture | path join ".say.cue")
	let extended = load $fixture
	assert equal $extended.exit_code 0 $extended.stderr
	assert ("fromcue" in ($extended.stdout | from json | get say.lint.rules.name))
	"package say\nsay: build: jobs: 7\n" | save -f ($fixture | path join ".say.cue")
	let constrained = load $fixture
	assert ($constrained.exit_code != 0) $constrained.stdout
	assert ($constrained.stderr | str contains "conflicting values") $constrained.stderr

	# A symlinked layer is a layer: `path type` alone calls it a symlink.
	if $nu.os-info.name != "windows" {
		rm ($fixture | path join ".say.cue")
		mv ($fixture | path join ".say.yaml") ($fixture | path join "mine.yaml")
		^ln -s mine.yaml ($fixture | path join ".say.yaml")
		let linked = load $fixture
		assert equal $linked.exit_code 0 $linked.stderr
		assert equal ($linked.stdout | from json | get say.build.do) "print MINE"
		rm ($fixture | path join ".say.yaml") ($fixture | path join "mine.yaml")
		"" | save ($fixture | path join ".say.cue")
	}

	# A layer's typo reaches the schema.
	rm ($fixture | path join ".say.cue")
	{say: {build: {doo: "print MINE"}}} | to yaml | save -f ($fixture | path join ".say.yaml")
	let typo = load $fixture
	assert ($typo.exit_code != 0) $typo.stdout
	assert ($typo.stderr | str contains "doo") $typo.stderr
	rm -rf $fixture
	print "config_generation_test: data layers fold by replacement and meet the schema once"
}
