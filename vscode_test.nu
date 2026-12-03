use std/assert

const source = (path self | path dirname)

def main [] {
	let fixture = mktemp -d
	mkdir ($fixture | path join ".vscode")
	{version: "2.0.0", tasks: [{label: "test", type: "shell", command: "echo", args: ["MODULE_PATH_OK"]}]} | to json | save ($fixture | path join ".vscode/tasks.json")
	$'use ($source)/vscode.nu [vtr]
vtr test' | save ($fixture | path join "caller.nu")
	let result = (do {
		cd $fixture
		^nu caller.nu
	} | complete)
	rm -rf $fixture
	assert equal $result.exit_code 0 $result.stderr
	assert ($result.stdout | str contains "MODULE_PATH_OK") $result.stdout
	let fixture = mktemp -d
	mkdir ($fixture | path join .vscode)
	{env: {SAYT_ENV_PROBE: "project"}} | to toml | save ($fixture | path join .mise.toml)
	{version: "2.0.0", tasks: [
		{label: "dependency", type: "shell", command: $nu.current-exe, args: ["-c", "print $env.SAYT_ENV_PROBE"], options: {env: {SAYT_ENV_PROBE: "dependency"}}},
		{label: "test", type: "shell", command: $nu.current-exe, args: ["-c", "print $env.SAYT_ENV_PROBE"], dependsOn: ["dependency"], options: {env: {SAYT_ENV_PROBE: "task"}}}
	]} | to json | save ($fixture | path join .vscode/tasks.json)
	$'use ($source)/vscode.nu [vtr]
vtr test' | save ($fixture | path join caller.nu)
	let result = (do {
		cd $fixture
		with-env {MISE_TRUSTED_CONFIG_PATHS: $fixture} { ^nu caller.nu }
	} | complete)
	rm -rf $fixture
	assert equal $result.exit_code 0 $result.stderr
	assert equal ($result.stdout | lines) [dependency task]

	# Fallback `nu -c` branch (Nushell builtin, no external binary) must preserve
	# metacharacters, empty args, multi-space runs, and multiword builtin commands.
	let tricky = ["a|b" "foo(bar)" "$env.HOME" "{\"a\":1}" "#foo" "a;id" "" "hello   world"]
	let fb = (^$nu.current-exe -c $"use (($source | path join 'vscode.nu') | to nuon) [fallback-cmd]; let cmd = \(fallback-cmd ['echo'] ($tricky | to nuon)\); ^($nu.current-exe | to nuon) -c $\"\($cmd\) | to json -r\"" | complete)
	assert equal $fb.exit_code 0 $fb.stderr
	assert equal ($fb.stdout | str trim | from json) $tricky
	let mw = (^$nu.current-exe -c $"use (($source | path join 'vscode.nu') | to nuon) [fallback-cmd]; let cmd = \(fallback-cmd ['path' 'basename'] ['--help']\); ^($nu.current-exe | to nuon) -c $cmd" | complete)
	assert equal $mw.exit_code 0 $mw.stderr
	assert ($mw.stdout | str contains "path basename") $mw.stdout

	let fixture = mktemp -d
	mkdir ($fixture | path join .vscode)
	{version: "2.0.0", tasks: [
		{label: "multi", type: "shell", command: "path basename", args: ["--help"]},
		{label: "arg-sub", type: "shell", command: "str", args: ["length", "--help"]}
	]} | to json | save ($fixture | path join .vscode/tasks.json)
	$'use ($source)/vscode.nu [vtr]
vtr multi
vtr arg-sub' | save ($fixture | path join caller.nu)
	let mw_vtr = (do {
		cd $fixture
		^$nu.current-exe caller.nu
	} | complete)
	rm -rf $fixture
	assert equal $mw_vtr.exit_code 0 $mw_vtr.stderr
	assert ($mw_vtr.stdout | str contains "path basename") $mw_vtr.stdout
	assert ($mw_vtr.stdout | str contains "str length") $mw_vtr.stdout

	if $nu.os-info.name == "windows" { return }
	let spaced = mktemp -d
	mkdir ($spaced | path join .vscode) ($spaced | path join "tools/bin")
	"#!/bin/sh\nprintf '%s\\n' \"$1\"\n" | save ($spaced | path join "tools/bin/my tool")
	^chmod +x ($spaced | path join "tools/bin/my tool")
	{version: "2.0.0", tasks: [
		{label: "dep-spaced", type: "shell", command: "./bin/my tool", args: ["DEP_OK"], options: {cwd: "${workspaceFolder}/tools"}},
		{label: "main-spaced", type: "shell", command: "./bin/my tool", args: ["MAIN_OK"], dependsOn: ["dep-spaced"], options: {cwd: "${workspaceFolder}/tools"}}
	]} | to json | save ($spaced | path join .vscode/tasks.json)
	$'use ($source)/vscode.nu [vtr]
vtr main-spaced' | save ($spaced | path join caller.nu)
	let spaced_res = (do { cd $spaced; ^$nu.current-exe caller.nu } | complete)
	rm -rf $spaced
	assert equal $spaced_res.exit_code 0 $spaced_res.stderr
	assert equal ($spaced_res.stdout | lines) ["DEP_OK" "MAIN_OK"]
	let pinned = (open ($source | path join ../../.mise.toml) | get tools."github:cue-lang/cue")
	let fixture = mktemp -d
	mkdir ($fixture | path join .vscode) ($fixture | path join bin)
	{settings: {locked: true, lockfile: true, github_attestations: false, slsa: false}, tools: {"github:cue-lang/cue": $pinned}} | to toml | save ($fixture | path join .mise.toml)
	cp ($source | path join ../../mise.lock) ($fixture | path join mise.lock)
	{version: "2.0.0", tasks: [
		{label: "test", type: "shell", command: "cue", args: ["version"]},
		{label: "nested", type: "shell", command: $nu.current-exe, args: ["-c", "^cue version"]}
	]} | to json | save ($fixture | path join .vscode/tasks.json)
	"#!/bin/sh\necho AMBIENT_CUE >&2\nexit 73\n" | save ($fixture | path join bin/cue)
	^chmod +x ($fixture | path join bin/cue)
	$'use ($source)/vscode.nu [vtr]
vtr test
vtr nested' | save ($fixture | path join caller.nu)
	let result = (do {
		cd $fixture
		with-env {MISE_TRUSTED_CONFIG_PATHS: $fixture, PATH: ([($fixture | path join bin)] ++ $env.PATH)} { ^nu caller.nu }
	} | complete)
	rm -rf $fixture
	assert equal $result.exit_code 0 $result.stderr
	assert ($result.stdout | str contains $"cue version v($pinned)") $result.stdout
	assert equal ($result.stdout | lines | where {str starts-with $"cue version v($pinned)"} | length) 2
}
