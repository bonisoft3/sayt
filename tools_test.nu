use std/assert

const path_self = path self

def run-vrun [call: string]: nothing -> record {
	let tools = ($path_self | path dirname | path join tools.nu)
	^$nu.current-exe -c $"use ($tools) [vrun]; ($call)" | complete
}

# A mise `[env]` `exec()` takes stdout whole: a diagnostic printed ahead of the
# value became part of the variable.
def test_vrun_stdout_is_the_command_output_alone [] {
	let r = (run-vrun "vrun --envs {FOO: bar} echo hi")
	assert equal ($r.stdout | str trim) "hi" $"stdout carried more than the command: ($r.stdout)"
}

def test_vrun_diagnostics_go_to_stderr [] {
	let r = (run-vrun "vrun --envs {FOO: bar} echo hi")
	# Spans both export syntaxes: `export FOO=bar` and Windows' `$env:FOO = bar`.
	assert ($r.stderr =~ 'FOO\s*=\s*bar') $"export preamble missing from stderr: ($r.stderr)"
	assert ($r.stderr | str contains "echo hi") $"command echo missing from stderr: ($r.stderr)"
}

def test_vrun_redacts_secrets_wherever_it_prints [] {
	let r = (run-vrun "vrun --envs {MY_TOKEN: s3cr3t} echo hi")
	assert ($r.stderr | str contains "***redacted***") $"secret was not redacted: ($r.stderr)"
	assert (not ($"($r.stdout)($r.stderr)" | str contains "s3cr3t")) "the secret's value reached the output"
}

def fake-mise []: nothing -> record {
	let root = mktemp -d
	let bin = $root | path join "private tools"
	mkdir $bin
	let script = $bin | path join "fake.nu"
	' def --wrapped main [...args] {
		let input = $in
		# mise names it Path on Windows, where a PATH lookup failed every release.
		let path_key = if $nu.os-info.name == "windows" { "Path" } else { "PATH" }
		if $args.0? == "env" { print ({} | insert $path_key ($env.PATH | str join (char esep)) | to json); return }
		if $args.0? == "which" { print $env.SAYT_MISE_BIN; return }
		print ({input: $input, args: $args, locked: $env.MISE_LOCKED?, ignored: $env.MISE_IGNORED_CONFIG_PATHS?, mise: $env.SAYT_MISE_BIN, found: (which mise | first | get path), bake: $env.COMPOSE_BAKE?} | to json)
		if "__fail__" in $args { exit 23 }
	}' | save $script
	let windows = $nu.os-info.name == "windows"
	let exe = $bin | path join (if $windows { "mise.cmd" } else { "mise" })
	if $windows {
		$"@echo off\r\n\"($nu.current-exe)\" --no-config-file --stdin \"($script)\" %*\r\n" | save $exe
	} else {
		$"#!/bin/sh\nexec '($nu.current-exe)' --no-config-file --stdin '($script)' \"$@\"\n" | save $exe
		^chmod +x $exe
	}
	{root: $root, exe: $exe}
}

def --wrapped run-tool [fx: record, ...args]: nothing -> record {
	let tools = $path_self | path dirname | path join "tools.nu"
	do {
		cd $fx.root
		with-env {SAYT_MISE_BIN: $fx.exe} {
			^$nu.current-exe --no-config-file $tools ...$args
		}
	} | complete
}

def test_dispatch_preserves_stub_pins_and_arguments [] {
	let fx = fake-mise
	for tool in [cue docker compose buildx git-cliff goreleaser nu] {
		let r = run-tool $fx $tool "two words" --flag "a'b" ""
		assert equal $r.exit_code 0 $r.stderr
		let observed = $r.stdout | from json
		if $tool == "goreleaser" {
			assert equal $observed.args ["two words" "--flag" "a'b" ""]
			assert ($r.stderr | str contains "which goreleaser --tool http:goreleaser")
		} else {
			assert equal $observed.args.0 "tool-stub"
			assert (($observed.args.1 | path basename) in [$"($tool).toml" $"($tool).musl.toml"])
			assert equal ($observed.args | skip 2) ["two words" "--flag" "a'b" ""]
		}
		assert equal $observed.mise $fx.exe
		assert equal $observed.found $fx.exe
		if $tool == "compose" { assert equal $observed.bake "true" }
	}
	rm -rf $fx.root
}

# Environment setup must not consume the Compose YAML before Buildx reads it.
def test_buildx_preserves_stdin [] {
	let fx = fake-mise
	let tools = ($path_self | path dirname | path join tools.nu)
	let yaml = "services:\n  leaf: {}\n"
	let result = (do {
		cd $fx.root
		with-env {SAYT_MISE_BIN: $fx.exe} {
			$yaml | ^$nu.current-exe --stdin $tools buildx bake -f - --print
		}
	} | complete)
	assert equal $result.exit_code 0 $result.stderr
	assert equal ($result.stdout | from json | get input) $yaml
	rm -rf $fx.root
}

# Locking is the project config's: an inherited MISE_LOCKED, set either way
# by an older wrapper or a shell, reaches neither a stub nor a project
# command. Unlocked stubs once made every install rewrite the project's locks.
def test_dispatch_leaves_locking_to_the_project [] {
	let fx = fake-mise
	for args in [[nu --version] [mise install] [mise lock --platform linux-x64]] {
		for inherited in ["0" "1"] {
			let r = (with-env {MISE_LOCKED: $inherited} { run-tool $fx ...$args })
			assert equal $r.exit_code 0 $r.stderr
			assert equal ($r.stdout | from json | get locked) null
		}
	}
	rm -rf $fx.root
}

def test_dispatch_preserves_failure_and_rejects_unknown_tools [] {
	let fx = fake-mise
	let failed = run-tool $fx cue __fail__
	assert equal $failed.exit_code 23
	let unsupported = run-tool $fx arbitrary __fail__
	assert ($unsupported.exit_code != 0)
	assert equal $unsupported.stdout ""
	assert ($unsupported.stderr | str contains "unsupported tool arbitrary")
	rm -rf $fx.root
}

# ENOENT/EACCES raise an ExternalCommand error with no `exit_code` column:
# `$err.exit_code` masked the spawn failure, leaked `$beat`, and skipped caller cleanup.
def test_spawn_failure_returns_127_writes_error_and_kills_heartbeat [] {
	let tools = ($path_self | path dirname | path join tools.nu)
	let dir = (mktemp -d -t sayt-spawn.XXXXXX)
	let noexec = ($dir | path join "not-executable")
	"#!/bin/sh\necho never\n" | save $noexec
	for cmd in [($dir | path join "missing-bin") $noexec] {
		for level in [verbose normal quiet] {
			let logs = (mktemp -d -t sayt-spawn-logs.XXXXXX)
			let r = (with-env {SAYT_VERBOSITY: $level, SAYT_LOG_DIR: $logs, SAYT_HEARTBEAT_SECS: ""} {
				^$nu.current-exe -c $"use std/assert; use ($tools | to nuon) [run-live]; let code = \(run-live ($cmd | to nuon)\); assert \(job list | is-empty\); exit $code" | complete
			})
			assert equal $r.exit_code 127 $"($level) ($cmd): ($r.stderr)"
			let combined = $"($r.stdout)($r.stderr)"
			assert ($combined | str contains ($cmd | path basename)) $"($level) lost spawn diagnostic: ($combined)"
			if $level != "verbose" {
				let written = (open --raw (logs-in $logs | first))
				assert ($written | str contains ($cmd | path basename)) $"($level) log missing spawn diagnostic: ($written)"
			}
			rm -rf $logs
		}
	}
	rm -rf $dir
}

# `/path/foo-bar` starts with `/path/foo` as strings, not as paths: trusting
# `/path/foo` must cover `/path/foo` and `/path/foo/sub`, never `/path/foo-bar`.
def test_mise_trust_enforces_path_separator_boundary [] {
	let fx = fake-mise
	let foo = ($fx.root | path join "foo")
	let sub = ($foo | path join "sub")
	let sibling = ($fx.root | path join "foo-bar")
	mkdir $foo $sub $sibling
	for d in [$foo $sub $sibling] { "[tools]\n" | save ($d | path join ".mise.toml") }
	let tools = ($path_self | path dirname | path join "tools.nu")
	let invoke_in = {|dir|
		do {
			cd $dir
			with-env {SAYT_MISE_BIN: $fx.exe, MISE_TRUSTED_CONFIG_PATHS: $foo} {
				^$nu.current-exe --no-config-file $tools mise install
			}
		} | complete
	}
	let r_foo = (do $invoke_in $foo)
	let r_sub = (do $invoke_in $sub)
	let r_sib = (do $invoke_in $sibling)
	rm -rf $fx.root
	for r in [$r_foo $r_sub $r_sib] { assert equal $r.exit_code 0 $r.stderr }
	assert not ($r_foo.stdout | str contains '"trust"') $"trusted dir re-ran trust: ($r_foo.stdout)"
	assert not ($r_sub.stdout | str contains '"trust"') $"child of trusted dir re-ran trust: ($r_sub.stdout)"
	assert ($r_sib.stdout | str contains '"trust"') $"sibling prefix dir skipped trust: ($r_sib.stdout)"
}

def cached-mise [caches: list<string>]: nothing -> record {
	let home = (mktemp -d)
	let exe = if $nu.os-info.name == "windows" { "mise.exe" } else { "mise" }
	let pinned = (open --raw ($path_self | path dirname | path join sayt.sh) | parse -r 'MISE_VERSION="(?<v>[^"]+)"' | get 0.v)
	for cache in ($caches | each { |c| $home | path join $c }) {
		for v in [v2026.5.2 $pinned v2026.99.0] {
			mkdir ($cache | path join $"mise-($v)")
			touch ($cache | path join $"mise-($v)" $exe)
		}
	}
	let tools = ($path_self | path dirname | path join tools.nu)
	let r = (with-env {HOME: $home, XDG_CACHE_HOME: ($home | path join .cache), LOCALAPPDATA: $home} {
		^$nu.current-exe -c $"hide-env -i SAYT_MISE_BIN; use ($tools) [mise-bin]; mise-bin" | complete
	})
	rm -rf $home
	{r: $r, pinned: $"mise-($pinned)"}
}

# Without a launcher's SAYT_MISE_BIN, the launchers' pinned mise runs. Taking
# the newest cached one kept a CI cache's v2026.10.1 after the pin went back to
# v2026.8.11.
def test_cache_fallback_takes_the_pinned_mise [] {
	let got = (cached-mise [(["Library" "Caches" "sayt"] | path join) (".cache" | path join sayt) "sayt"])
	assert equal $got.r.exit_code 0 $got.r.stderr
	assert equal ($got.r.stdout | str trim | path dirname | path basename) $got.pinned
}

# sayt.sh caches under XDG's dir on macOS too, where sayt.zig uses
# ~/Library/Caches; a fallback that searched only the latter missed sayt.sh's.
def test_cache_fallback_finds_sayt_sh_cache_on_macos [] {
	if (uname | get kernel-name) != "Darwin" { return }
	let got = (cached-mise [(".cache" | path join sayt)])
	assert equal $got.r.exit_code 0 $got.r.stderr
	assert equal ($got.r.stdout | str trim | path dirname | path basename) $got.pinned
}

def run-live-as [level: string, call: string]: nothing -> record {
	let tools = ($path_self | path dirname | path join tools.nu)
	let logs = (mktemp -d -t sayt-test.XXXXXX)
	let r = (with-env {SAYT_VERBOSITY: $level, SAYT_LOG_DIR: $logs, SAYT_HEARTBEAT_SECS: "1"} {
		^$nu.current-exe -c $"use ($tools) [run-live vrun-live vrun note]; exit \(($call)\)" | complete
	})
	$r | insert logs $logs
}

# The logs a run left. Listed, not globbed: a glob built from a Windows path
# reads its backslashes as escapes.
def logs-in [dir: string] {
	ls $dir | where name ends-with ".log" | get name
}

const fifty = "run-live nu -c 'for i in 1..50 { print $\"line ($i)\" }'"
const failing = "run-live nu -c 'for i in 1..80 { print $\"line ($i)\" }; exit 3'"

# An agent reads a tool call's whole output as context: a build log streamed
# into it cost ~12k tokens per integrate. Normal keeps the command and verdict
# and moves the output into a log the verdict points at.
def test_normal_success_prints_a_verdict_not_the_output [] {
	let r = (run-live-as normal $fifty)
	assert equal $r.exit_code 0
	assert not ($r.stdout + $r.stderr | str contains "line 50") $"normal printed the output: ($r.stderr)"
	assert ($r.stderr =~ '✓ nu .*50 lines.*log: ') $"verdict missing: ($r.stderr)"
	assert (open --raw (logs-in $r.logs | first) | str contains "line 50") "the log lost the output"
}

def test_quiet_success_prints_nothing [] {
	let r = (run-live-as quiet $fifty)
	assert equal $r.exit_code 0
	assert equal ($r.stdout + $r.stderr | str trim) "" $"quiet printed: ($r.stderr)"
}

# A 40-line tail of a failed bake was BuildKit's Dockerfile excerpt and
# compose's teardown; the visual gate's findings sat a screen above it.
def test_failure_prints_the_whole_log_and_passes_the_exit_code_through [] {
	for level in [normal quiet] {
		let r = (run-live-as $level $failing)
		assert equal $r.exit_code 3
		assert (($r.stdout | lines | first) == "line 1") $"($level) log missing its start: ($r.stdout)"
		assert ($r.stdout | str contains "line 80") $"($level) log missing its end: ($r.stdout)"
		assert ($r.stderr =~ '✗ nu .*exit 3.*log: ') $"($level) verdict missing: ($r.stderr)"
	}
}

# A silent tool call reads as a hang, and some agent harnesses kill one.
def test_normal_heartbeats_while_a_command_runs [] {
	let r = (run-live-as normal "run-live nu -c 'sleep 2.5sec'")
	assert ($r.stderr | str contains "still running") $"no heartbeat: ($r.stderr)"
	let q = (run-live-as quiet "run-live nu -c 'sleep 2.5sec'")
	assert not ($q.stderr | str contains "still running") "quiet heartbeated"
}

def test_vrun_live_keeps_the_redacted_preamble [] {
	let r = (run-live-as normal "vrun-live --envs {MY_TOKEN: s3cret} nu -c 'print hi'")
	assert equal $r.exit_code 0
	assert not ($r.stderr | str contains "s3cret") "a secret reached the preamble"
	assert ($r.stderr =~ 'MY_TOKEN.*redacted') $"preamble missing: ($r.stderr)"
	let q = (run-live-as quiet "vrun-live --envs {MY_TOKEN: s3cret} nu -c 'print hi'")
	assert equal ($q.stdout + $q.stderr | str trim) "" $"quiet printed the preamble: ($q.stderr)"
}

# vrun's callers capture its stdout as data; quiet drops only the chatter around it.
def test_quiet_keeps_vrun_output_and_drops_its_preamble_and_notes [] {
	let call = "vrun nu -c 'print data'; note step; 0"
	let n = (run-live-as normal $call)
	assert ($n.stderr =~ "nu -c .*\nstep") $"normal lost the preamble or note: ($n.stderr)"
	let q = (run-live-as quiet $call)
	assert equal ($q.stdout | str trim) "data"
	assert equal ($q.stderr | str trim) "" $"quiet printed: ($q.stderr)"
}

# A verdict names the tool under mise and skips flags and their values: it
# read `mise exec --` for every bayt task, whatever failed.
def test_verdict_names_the_tool_under_mise [] {
	let bin = (mktemp -d -t sayt-mise.XXXXXX)
	# A mise that runs nothing: the verdict's name is read from the words.
	let mise = if $nu.os-info.name == "windows" {
		let exe = $bin | path join mise.cmd
		"@exit /b 0\r\n" | save $exe
		$exe
	} else {
		let exe = $bin | path join mise
		"#!/bin/sh\nexit 0\n" | save $exe
		^chmod +x $exe
		$exe
	}
	let r = (run-live-as normal $"run-live '($mise)' exec -- sh -c 'exit 0' bayt:test")
	assert ($r.stderr =~ '✓ sh bayt:test \(') $"wrong name: ($r.stderr)"
	# A wrapper with nothing after it names itself rather than failing the command.
	let bare = (run-live-as normal $"run-live '($mise)' exec")
	assert ($bare.stderr =~ '(✓|✗) mise exec') $"a bare wrapper broke naming: ($bare.stderr)"
}

def test_verbose_streams_and_keeps_no_log [] {
	let r = (run-live-as verbose "run-live nu -c 'print streamed'")
	assert equal $r.exit_code 0
	assert ($r.stdout | str contains "streamed") $"verbose did not stream: ($r)"
	assert equal (logs-in $r.logs | length) 0 "verbose wrote a log"
}

# Unset, a terminal or CI is verbose and an agent's pipe is normal.
def test_default_level_follows_the_terminal_and_ci [] {
	let tools = ($path_self | path dirname | path join tools.nu)
	let piped = (with-env {SAYT_VERBOSITY: ""} { hide-env -i CI; ^$nu.current-exe -c $"use ($tools) [verbosity]; verbosity" | complete })
	assert equal ($piped.stdout | str trim) "normal"
	let ci = (with-env {SAYT_VERBOSITY: "", CI: "true"} { ^$nu.current-exe -c $"use ($tools) [verbosity]; verbosity" | complete })
	assert equal ($ci.stdout | str trim) "verbose"
}

# `mise lock` without `--local` must ignore a checkout's `mise.local.toml` so
# `path:` overrides do not redirect the lock to `mise.local.lock` and fail.
def test_mise_lock_ignores_local_config_unless_local_flag [] {
	let fx = fake-mise
	let without_local = (run-tool $fx mise lock --platform linux-x64)
	assert equal $without_local.exit_code 0 $without_local.stderr
	assert equal ($without_local.stdout | from json | get ignored) null "mise lock set MISE_IGNORED_CONFIG_PATHS with no local config"

	let local = ($fx.root | path join "mise.local.toml")
	let host_local = ($fx.root | path join "mise.host.local.toml")
	"[tools]\n" | save $local
	"[tools]\n" | save $host_local

	let r = (run-tool $fx mise lock --platform linux-x64)
	assert equal $r.exit_code 0 $r.stderr
	let got = ($r.stdout | from json | get ignored | default "" | split row (char esep) | each { path expand })
	assert (($local | path expand) in $got) $"mise lock did not ignore mise.local.toml: ($r.stdout)"

	let env_lock = (run-tool $fx mise -E host lock)
	assert equal $env_lock.exit_code 0 $env_lock.stderr
	let env_got = ($env_lock.stdout | from json | get ignored | default "" | split row (char esep) | each { path expand })
	assert (($local | path expand) in $env_got) $"mise -E host lock missed mise.local.toml: ($env_lock.stdout)"
	assert (($host_local | path expand) in $env_got) $"mise -E host lock missed mise.host.local.toml: ($env_lock.stdout)"

	let sub = ($fx.root | path join "sub")
	mkdir $sub
	let sub_local = ($sub | path join "mise.local.toml")
	"[tools]\n" | save $sub_local
	let cd_lock = (run-tool $fx mise -C $sub lock)
	assert equal $cd_lock.exit_code 0 $cd_lock.stderr
	let cd_got = ($cd_lock.stdout | from json | get ignored | default "" | split row (char esep) | each { path expand })
	assert (($sub_local | path expand) in $cd_got) $"mise -C sub lock did not ignore sub/mise.local.toml: ($cd_lock.stdout)"

	let merged = (with-env {MISE_IGNORED_CONFIG_PATHS: "/already/ignored.toml"} { run-tool $fx mise lock })
	assert equal $merged.exit_code 0 $merged.stderr
	let merged_got = ($merged.stdout | from json | get ignored | default "" | split row (char esep))
	assert ("/already/ignored.toml" in $merged_got) $"mise lock dropped existing MISE_IGNORED_CONFIG_PATHS: ($merged.stdout)"

	for args in [[mise lock --local] [mise run lock] [mise install] [mise exec -- lock]] {
		let other = (run-tool $fx ...$args)
		assert equal $other.exit_code 0 $other.stderr
		assert equal ($other.stdout | from json | get ignored) null $"($args | str join ' ') unexpectedly set MISE_IGNORED_CONFIG_PATHS"
	}
	rm -rf $fx.root
}

def test_qemu_stops_before_lima_on_loader_failure [] {
	if $nu.os-info.name != macos or $nu.os-info.arch != aarch64 { return }
	let fx = fake-mise
	let tools = $path_self | path dirname | path join tools.nu
	let bin = $fx.exe | path dirname
	let version = $fx.root | path join sw_vers
	let emulator = $bin | path join qemu-system-aarch64
	'#!/bin/sh
echo "$TEST_MACOS"' | save $version
	'#!/bin/sh
echo HVGIC >&2
kill -TERM $$' | save $emulator
	^chmod +x $version $emulator
	for major in [14 15] {
		let r = do {
			with-env {SAYT_MISE_BIN: $fx.exe, TEST_MACOS: ($major | into string), PATH: [$fx.root $bin /usr/bin /bin]} {
				^$nu.current-exe --no-config-file -c $"use ($tools) qemu-lima; qemu-lima"
			}
		} | complete
		assert ($r.exit_code != 0) $r.stdout
		assert not ($r.stderr | str contains "lima.toml") $r.stderr
		if $major == 14 {
			assert ($r.stderr | str contains "Apple Silicon") $r.stderr
			assert not ($r.stderr | str contains "qemu.toml") $r.stderr
		} else {
			assert ($r.stderr | str contains "HVGIC") $r.stderr
		}
	}
	rm -r $fx.root
}

def main [] {
	test_qemu_stops_before_lima_on_loader_failure
	test_normal_success_prints_a_verdict_not_the_output
	test_quiet_success_prints_nothing
	test_failure_prints_the_whole_log_and_passes_the_exit_code_through
	test_normal_heartbeats_while_a_command_runs
	test_vrun_live_keeps_the_redacted_preamble
	test_quiet_keeps_vrun_output_and_drops_its_preamble_and_notes
	test_verdict_names_the_tool_under_mise
	test_verbose_streams_and_keeps_no_log
	test_default_level_follows_the_terminal_and_ci
	test_cache_fallback_takes_the_pinned_mise
	test_cache_fallback_finds_sayt_sh_cache_on_macos
	test_vrun_stdout_is_the_command_output_alone
	test_vrun_diagnostics_go_to_stderr
	test_vrun_redacts_secrets_wherever_it_prints
	test_dispatch_preserves_stub_pins_and_arguments
	test_dispatch_leaves_locking_to_the_project
	test_mise_lock_ignores_local_config_unless_local_flag
	test_buildx_preserves_stdin
	test_dispatch_preserves_failure_and_rejects_unknown_tools
	test_spawn_failure_returns_127_writes_error_and_kills_heartbeat
	test_mise_trust_enforces_path_separator_boundary
	test_mise_env_places_shims_before_ambient_path
	print "tools_test: all passed"
}

def test_mise_env_places_shims_before_ambient_path [] {
	let fx = fake-mise
	let data_dir = ($fx.root | path join "mise-data")
	let shims = ($data_dir | path join "shims")
	let ambient = ($fx.root | path join "ambient")
	mkdir $shims $ambient
	let tools = ($path_self | path dirname | path join "tools.nu")
	let path_key = if $nu.os-info.name == "windows" { "Path" } else { "PATH" }
	let r = (with-env {SAYT_MISE_BIN: $fx.exe, MISE_DATA_DIR: $data_dir} {
		^$nu.current-exe --no-config-file -c $"$env.($path_key) = \([($ambient | to nuon)] ++ $env.($path_key)\); use ($tools | to nuon) [mise-env]; mise-env | get ($path_key) | to json -r" | complete
	})
	rm -rf $fx.root
	assert equal $r.exit_code 0 $r.stderr
	let raw = ($r.stdout | str trim | from json)
	let entries = if ($raw | describe) == "string" { $raw | split row (char esep) } else { $raw }
	let shims_idx = ($entries | enumerate | where item == $shims | get 0.index)
	let mise_idx = ($entries | enumerate | where item == ($fx.exe | path dirname) | get 0.index)
	let amb_idx = ($entries | enumerate | where item == $ambient | get 0.index)
	assert ($shims_idx < $mise_idx and $mise_idx < $amb_idx) $"expected shims before mise dir and ambient PATH, got: ($entries)"
}
