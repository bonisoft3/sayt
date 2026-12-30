#!/usr/bin/env nu
use std/assert
use sandbox-guest.nu
use tools.nu system-qemu

def check-output [root] {
	let stage = $root | path join stage
	mkdir $stage
	let stub = 'if [ "$1" = find ]; then printf "%s\0" "$0"; else printf "a\000b"; fi'
	sandbox-guest windows-output $stage [sh -c $stub "dwith space"]
	sandbox-guest windows-output $stage [sh -c $stub "fwith space/report.bin"]
	assert equal (open -r ($stage | path join "with space" report.bin) | into binary) 0x[61 00 62]
	for item in ['f../outside' 'fdir/../file' 'fdir\file' 'f/absolute' 'fC:relative' 'fcon.txt' 'fdir.' 'llink' 'fwith space/report.bin'] {
		let rejected = try {
			sandbox-guest windows-output $stage [sh -c $stub $item]
			false
		} catch {|err| $err.msg =~ '(unsafe|duplicate) Windows output' }
		assert $rejected $item
	}
}

def check-docker [cli, input] {
	let store = $"test-(random chars --length 12 | str lowercase)"
	let platform = if $nu.os-info.name == macos { if $nu.os-info.arch == aarch64 { "darwin-arm64" } else { "darwin-x86_64" } } else { $"linux-($nu.os-info.arch)" }
	let home = $"sayt-docker-($platform)-home-($store)"
	let args = [$cli -d $input --script sandbox.nu -- --backend docker --home $store --]
	^docker volume create $home | ignore
	try {
		^$nu.current-exe ...$args sh -ec '
			test "$(id -u)" = 10001
			grep -Eq "^CapEff:[[:space:]]+0+$" /proc/self/status
			grep -Eq "^NoNewPrivs:[[:space:]]+1$" /proc/self/status
			grep -Eq "^Seccomp:[[:space:]]+2$" /proc/self/status
			grep -Eq " / [^ ]+ ro," /proc/mounts
			test ! -S /var/run/docker.sock
			test "$(command -v mise)" = /opt/bin/mise
			nu -n --version
			if nft flush ruleset 2>/dev/null; then exit 1; fi
			if flock -n "$HOME" true; then exit 1; fi
			touch "$HOME/kept" "$XDG_CACHE_HOME/discard"
			git init --bare -q /tmp/test.git
			git daemon --reuseaddr --export-all --base-path=/tmp --listen=0.0.0.0 --detach
			git ls-remote git://127.0.0.1/test.git
			addr=$(hostname -i | cut -d" " -f1)
			if timeout 2 git ls-remote "git://$addr/test.git"; then exit 1; fi'
		^$nu.current-exe ...$args sh -ec 'test -f "$HOME/kept"; test ! -e "$XDG_CACHE_HOME/discard"'
	} finally { ^docker volume rm $home | ignore }
}

def main [--guest: string] {
	if $nu.os-info.name == windows and $guest != qemu { return }
	let root = (mktemp -d | path expand)
	let input = ($root | path join "working dir")
	mkdir $input
	let cli = ($env.FILE_PWD | path join sayt.nu)
	let direct = [$cli -d $input --script sandbox.nu -- --backend mise]
	if $guest != null {
		assert ($guest in [docker qemu])
		if $guest == docker { check-docker $cli $input }
		if $guest == qemu and $nu.os-info.name == macos and not (system-qemu) {
			# An existing Homebrew installation must not mask a missing or misplaced bundle.
			for tool in [qemu-img qemu-system-aarch64] {
				^ln -s /usr/bin/false ($root | path join $tool)
			}
			$env.PATH = ($env.PATH | prepend $root)
		}
		let result = do {
			^$nu.current-exe $cli -d $input --script sandbox.nu -- --backend $guest -- sh -ec '
				test "$(stat -c %u .)" = "$(id -u)"
				echo report > "$SAYT_OUTPUT/diagnostic"
				exit 17'
		} | complete
		assert equal $result.exit_code 17 $result.stderr
		assert equal (open -r ($input | path join diagnostic) | str trim) report
		rm -r $root
		return
	}
	check-output $root
	let override = do { ^nu $cli -d $input --sandbox mise --backend mise help } | complete
	assert ($override.stderr | str contains "backend already selected")
	let missing = do { ^nu ...$direct --pass-env SAYT_TEST_MISSING_VAR -- true } | complete
	assert ($missing.exit_code != 0)
	"source" | save ($input | path join .original)
	let result = with-env {PRIVATE: "hidden", PASSED: "two words"} {
		do { ^nu ...$direct --pass-env PASSED -- sh -ec '
			test "$PWD" = "$SAYT_WORKSPACE"
			test -z "$PRIVATE"
			test "$PASSED" = "two words"
			test -z "$(ls -A "$SAYT_OUTPUT")"
			mv .original private
			mkdir "$SAYT_OUTPUT/reports"
			cat private > "$SAYT_OUTPUT/reports/result"
			ln -s reports/result "$SAYT_OUTPUT/latest"
			exit 17'
		} | complete
	}
	assert equal $result.exit_code 17 $result.stderr
	assert equal (open --raw ($input | path join .original)) "source"
	assert equal (open --raw ($input | path join latest)) "source"
	assert not ($input | path join private | path exists)

	# Partial overlap must not publish through a pre-existing directory link.
	mkdir ($root | path join elsewhere)
	^ln -s ../elsewhere ($input | path join escape)
	for script in [
		'mkdir "$SAYT_OUTPUT/escape"; echo bad > "$SAYT_OUTPUT/escape/file"'
		'ln -s ../elsewhere "$SAYT_OUTPUT/bad"'
	] {
		let command = 'echo bad > "$SAYT_OUTPUT/partial"; ' + $script
		let result = do { ^nu ...$direct -- sh -ec $command } | complete
		assert ($result.exit_code != 0) $script
		assert not ($input | path join partial | path exists) $script
	}
	assert not ($root | path join elsewhere file | path exists)
	# Host temp paths may be writable under Mise's platform policy.
	let probe = mktemp -p $env.HOME
	try {
		"original" | save -f $probe
		with-env {PROBE: $probe} {
			^nu ...$direct --pass-env PROBE -- sh -ec 'if echo changed 2>/dev/null > "$PROBE"; then exit 1; fi'
		}
		assert equal (open -r $probe) original
	} finally { rm $probe }
	assert equal (open --raw ($input | path join .original) | str trim) source

	with-env {XDG_DATA_HOME: ($root | path join data), XDG_CACHE_HOME: ($root | path join cache)} {
		^nu ...$direct --home demo --cache-home demo -- sh -ec 'touch "$HOME/kept" "$XDG_CACHE_HOME/cached"'
		^nu ...$direct --home demo -- sh -ec 'test -f "$HOME/kept"; test ! -e "$XDG_CACHE_HOME/cached"'
		^nu ...$direct --cache-home demo -- sh -ec 'test ! -e "$HOME/kept"; test -f "$XDG_CACHE_HOME/cached"'
	}
	^nu $cli -d $input --sandbox mise --output products help
	assert ($input | path join products | path exists)
	rm -r $root
}
