#!/usr/bin/env nu
use docker-bridge.nu
use rulemap.nu
use sandbox.nu
use tools.nu [run-nu verbosity]
use config.nu [load-config "path relpath"]

# Locking is the project config's: an inherited MISE_LOCKED neither unlocks
# nor locks what sayt runs.
hide-env -i MISE_LOCKED

def --wrapped main [
	--help (-h),              # show this help message
	--directory (-d) = ".",   # directory where to run the command
	--install,                # install sayt binary for local user
	--global (-g),            # expands with --install for all users
	--commit,                 # install wrapper scripts to current directory
	--platform (-w): string,  # select verb platform (bare, repo, host, compose, preview, production, lts)
	--verb: string,           # explicit verb selection (positional argument is sugar for this)
	--sandbox: string,        # mise|docker|qemu [--input DIR] [--output DIR] [--home NAME] [--cache-home NAME] [--pass-env NAME]
	--script: string,         # run an engine module directly (sayt's own or a project path), bypassing verb dispatch
	--verbose (-v),           # stream every command's output live (the default on a terminal or in CI)
	--quiet (-q),             # print nothing unless a command fails
	...rest
] {
	# Decided once, where stdout is still the caller's: every nested sayt
	# process inherits SAYT_VERBOSITY and the run's one log directory.
	if $verbose and $quiet { print -e "Error: --verbose and --quiet are exclusive"; exit 1 }
	let level = if $verbose { "verbose" } else if $quiet { "quiet" } else { verbosity }
	$env.SAYT_VERBOSITY = $level
	if $level != "verbose" and ($env.SAYT_LOG_DIR? | is-empty) { $env.SAYT_LOG_DIR = (mktemp -d -t sayt.XXXXXX) }

	let json_dirs = if ($directory | str starts-with "[") {
		try {
			let parsed = ($directory | from json)
			if ($parsed | describe -d).type == "list" and ($parsed | all { |x| ($x | describe) == "string" }) {
				$parsed
			} else { null }
		} catch { null }
	} else { null }
	let dirs = if $json_dirs != null {
		$json_dirs
	} else if (not ($directory | path exists)) and ($directory | str contains ",") {
		$directory | split row "," | where ($it | is-not-empty)
	} else {
		[$directory]
	}
	if ($dirs | is-empty) { return }
	if ($dirs | length) > 1 {
		let flags = (
			(if $help { ["--help"] } else { [] })
			++ (if $install { ["--install"] } else { [] })
			++ (if $global { ["--global"] } else { [] })
			++ (if $commit { ["--commit"] } else { [] })
			++ (if ($platform | is-not-empty) { ["--platform" $platform] } else { [] })
			++ (if ($verb | is-not-empty) { ["--verb" $verb] } else { [] })
			++ (if ($sandbox | is-not-empty) { ["--sandbox" $sandbox] } else { [] })
			++ (if ($script | is-not-empty) { ["--script" $script] } else { [] })
			++ (if $verbose { ["--verbose"] } else { [] })
			++ (if $quiet { ["--quiet"] } else { [] })
		)
		for d in $dirs {
			let child_d = if ($d | str starts-with "[") or ($d | str contains ",") { [$d] | to json -r } else { $d }
			run-nu ($env.FILE_PWD | path join "sayt.nu") -d $child_d ...$flags ...$rest
		}
		return
	}
	cd ($dirs | first)

	if ($sandbox | is-not-empty) {
		if $install or $global or $commit or ($script | is-not-empty) {
			error make {msg: "--sandbox requires a verb"}
		}
		let flags = (
			(if $help { ["--help"] } else { [] })
			++ (if ($platform | is-not-empty) { ["--platform" $platform] } else { [] })
			++ (if ($verb | is-not-empty) { ["--verb" $verb] } else { [] })
			++ (if $verbose { ["--verbose"] } else { [] })
			++ (if $quiet { ["--quiet"] } else { [] })
		)
		sandbox launch $sandbox $flags $rest
	}
	if $script == "sandbox.nu" {
		let args = if ($rest | first 1) == ["--"] { $rest | skip 1 } else { $rest }
		sandbox ...$args
	}

	# Engine entry: no config load, no verb dispatch — verb-level
	# config (args, rules) never applies.
	if ($script | is-not-empty) {
		run-script $script ...$rest
		return
	}

	if $install {
		install-sayt --global=$global
		return
	}

	if $global and not $install {
		print -e "Error: --global requires --install"
		exit 1
	}

	if $commit {
		commit-wrappers
		return
	}

	let config = load-config
	let builtin_verbs = (scope commands | where name =~ "^main " | get name | each { |cmd| $cmd | str replace "main " "" })
	let custom_verbs = $config.say?.self?.verbs? | default []
	let subcommands = $builtin_verbs | append $custom_verbs | uniq

	# Resolve verb: --verb flag > first positional arg
	let subcommand_raw = if ($verb | is-not-empty) { $verb } else if ($rest | is-not-empty) { $rest | first } else { null }
	let args = if ($verb | is-not-empty) { $rest } else { $rest | skip 1 }

	if ($subcommand_raw == null) {
		print (help main)
		return
	}

	let at_parts = $subcommand_raw | split row "@"
	let subcommand = $at_parts | first
	let at_platform = if ($at_parts | length) > 1 { $at_parts | last } else { null }

	if $help {
		run-nu $"($env.FILE_PWD)/sayt.nu" help $subcommand
		return
	}

	if not ($subcommand in $subcommands) {
		print -e $"Unknown subcommand: ($subcommand)"
		print ""
		print (help main)
		return
	}

	# CLI platform (--platform / verb@platform) rides SAYT_CLI_PLATFORM; as a
	# dispatch arg, --wrapped would swallow it into the verb's args.
	let cli_platform = if ($platform | is-not-empty) { $platform } else { $at_platform }
	let platform_env = if ($cli_platform | is-not-empty) { {SAYT_CLI_PLATFORM: $cli_platform} } else { {} }

	with-env $platform_env {
		dispatch $config $subcommand ...$args
	}
}

# Shows help information for subcommands
export def "main help" [
	subcommand?: string  # Subcommand to show help for
] {
	if ($subcommand | is-empty) {
		help main
		return
	}

	# Builtin verbs dispatch through thin `main <verb> [...args]` wrappers whose
	# help shows only `...args`; render the engine module's own per-flag help
	# (resolve-engine gives the {module, command} rulemap executes). No engine
	# module (config `do:` verbs, nops) → the wrapper help.
	let engine = (try { rulemap resolve-engine (load-config) $subcommand } catch { null })
	if ($engine != null) {
		run-nu -I $engine.libs -c $"use (($engine.module | to nuon)); help ($engine.command)"
	} else {
		let module_name = ($env.CURRENT_FILE | path basename | path parse | get stem)
		run-nu -c $"use (($env.CURRENT_FILE | to nuon)); help ($module_name) main ($subcommand)"
	}
}

# Installs runtimes and tools for the project (configurable via say.setup)
export def --wrapped "main setup" [...args] { dispatch (load-config) setup ...$args }

# Runs environment diagnostics for required tooling (configurable via say.doctor)
export def --wrapped "main doctor" [...args] { dispatch (load-config) doctor ...$args }

# Generates files according to SAY config rules (configurable via say.generate)
export def --wrapped "main generate" [...args] { dispatch (load-config) generate ...$args }

# Runs lint rules from the SAY configuration (configurable via say.lint)
export def --wrapped "main lint" [...args] { dispatch (load-config) lint ...$args }

# Runs the configured build task (configurable via say.build)
export def --wrapped "main build" [...args] { dispatch (load-config) build ...$args }

# Runs the configured test task (configurable via say.test)
export def --wrapped "main test" [...args] { dispatch (load-config) test ...$args }

# Launches the containerized environment (configurable via say.launch)
export def --wrapped "main launch" [...args] { dispatch (load-config) launch ...$args }

# Runs integration tests (configurable via say.integrate)
export def --wrapped "main integrate" [...args] { dispatch (load-config) integrate ...$args }

# Prints a host.env payload suitable for docker-bridge.sh (used in CI builds)
export def "main docker-bridge-env-file" [
	--socat
] {
	docker-bridge env-file --socat=$socat
}

# Releases artifacts (configurable via say.release)
export def --wrapped "main release" [...args] { dispatch (load-config) release ...$args }

# Runs post-deploy verification (configurable via say.verify, default: nop)
export def --wrapped "main verify" [...args] { dispatch (load-config) verify ...$args }

# Installs sayt binary to user or system directory
def install-sayt [
	--global (-g)  # install system-wide for all users
] {
	let cache_dir = get-cache-dir
	let sayt_link = $cache_dir | path join "sayt"
	let sayt_bin = if ($sayt_link | path exists) {
		$sayt_link
	} else {
		let bins = if ($cache_dir | path exists) {
			do { cd $cache_dir; glob "sayt-*" } | where { |f| ($f | path parse | get extension) == "" or ($f | str ends-with ".exe") }
		} else { [] }
		if ($bins | is-empty) {
			print -e "No sayt binary found in cache. Run saytw first to download it."
			exit 1
		}
		$bins | first
	}

	let is_windows = $nu.os-info.name == 'windows'
	let target_dir = match [$global, $is_windows] {
		[true, true] => 'C:\Program Files\sayt'
		[true, false] => "/usr/local/bin"
		[false, true] => ($env.LOCALAPPDATA | path join "Programs" "sayt")
		[false, false] => ($env.HOME | path join ".local" "bin")
	}

	mkdir $target_dir
	let bin_name = if $is_windows { "sayt.exe" } else { "sayt" }
	let target = $target_dir | path join $bin_name
	cp $sayt_bin $target

	print $"sayt installed to ($target)"
	print ""

	if $global {
		if $is_windows {
			print $"Add ($target_dir) to your system PATH if not already present."
		} else {
			print "/usr/local/bin is typically already in PATH."
		}
	} else {
		print $"Ensure ($target_dir) is in your PATH."
		if not $is_windows {
			print "Add this to your shell profile:"
			print $"  export PATH=\"($target_dir):$PATH\""
		}
	}
}

def get-cache-dir [] {
	# Match saytw behavior: use XDG_CACHE_HOME or ~/.cache on Unix, LOCALAPPDATA on Windows
	if ($nu.os-info.name == 'windows') {
		if ($env.LOCALAPPDATA? | is-not-empty) {
			$env.LOCALAPPDATA | path join "sayt"
		} else {
			"C:\\Temp\\sayt"
		}
	} else {
		if ($env.XDG_CACHE_HOME? | is-not-empty) {
			$env.XDG_CACHE_HOME | path join "sayt"
		} else {
			$env.HOME | path join ".cache" "sayt"
		}
	}
}

# Re-exec through saytw with a pinned version
def re-exec-with-version [target_version: string, rest: list<string>] {
	let saytw_name = if ($nu.os-info.name == 'windows') { "saytw.ps1" } else { "saytw" }
	let saytw_path = $env.FILE_PWD | path join $saytw_name
	if not ($saytw_path | path exists) {
		print -e $"Error: version pin requires ($saytw_name) colocated with sayt.nu at ($env.FILE_PWD)"
		exit 1
	}

	with-env { SAYT_VERSION: $target_version } {
		if $nu.os-info.name == 'windows' {
			^pwsh -NoProfile -File $saytw_path ...$rest
		} else {
			^$saytw_path ...$rest
		}
	}
}

# Downloads saytw and saytw.ps1 wrapper scripts to current directory and commits them
def commit-wrappers [] {
	let version = $env.SAYT_VERSION? | default (open ($env.FILE_PWD | path join "VERSION") | str trim)
	let base_url = $"https://raw.githubusercontent.com/bonisoft3/sayt/($version)"

	if not (".git" | path exists) and (do { git rev-parse --git-dir } | complete | get exit_code) != 0 {
		print -e "Error: Not in a git repository. Run this from a git-tracked directory."
		exit 1
	}

	print $"Downloading wrapper scripts \(($version)\)..."

	let saytw_url = $"($base_url)/saytw"
	http get $saytw_url | save -f saytw
	if ($nu.os-info.name != 'windows') {
		chmod +x saytw
	}
	print "  Downloaded saytw"

	let saytw_ps1_url = $"($base_url)/saytw.ps1"
	http get $saytw_ps1_url | save -f saytw.ps1
	print "  Downloaded saytw.ps1"

	# Commit only these two files (--only ignores other staged changes)
	git add saytw saytw.ps1
	git commit --only saytw saytw.ps1 -m "chore: add sayt wrapper scripts

saytw: POSIX shell wrapper for macOS/Linux
saytw.ps1: PowerShell wrapper for Windows

These scripts auto-download and cache the sayt binary on first run,
enabling zero-install bootstrap for contributors."

	print ""
	print "Wrapper scripts committed successfully."
	print "Contributors can now run ./saytw (Unix) or .\\saytw.ps1 (Windows) without installing sayt globally."
}

# The default version a project wrapper falls back to when SAYT_VERSION is unset.
def wrapper-default-version [wrapper: string]: nothing -> string {
	let pattern = if ($wrapper | str ends-with ".ps1") { 'else \{ "(?<v>[^"]+)" \}' } else { 'SAYT_VERSION="\$\{SAYT_VERSION:-(?<v>[^}]+)\}"' }
	let found = open --raw $wrapper | parse --regex $pattern | get -o v.0
	if $found == null {
		print -e $"Error: ($wrapper) has no SAYT_VERSION default to compare against the pin"
		exit 1
	}
	if ($found | str starts-with "v") { $found } else { $"v($found)" }
}

# A `say.self.version` bump leaves the project's committed wrappers defaulting to
# the old release, and the pin can only re-exec once a wrapper is colocated with
# sayt.nu — so the pinned distribution hands its own copies over on generate.
def refresh-wrappers [dist_version: string] {
	for wrapper in ["saytw", "saytw.ps1"] {
		if not ($wrapper | path exists) { continue }
		let current = wrapper-default-version $wrapper
		if $current == $dist_version { continue }
		let source = $env.FILE_PWD | path join $wrapper
		if (not ($source | path exists)) or ((wrapper-default-version $source) != $dist_version) {
			print $"($wrapper): pinned ($current), running ($dist_version); refresh it with `sayt --commit`"
			continue
		}
		cp $source $wrapper
		print $"($wrapper): ($current) → ($dist_version)"
	}
}



# sayt's own dir, forward-slashed for use as a module search path on Windows.
def self-libdir []: nothing -> string {
	$env.FILE_PWD | str replace --all '\' '/'
}

# Run an engine module with sayt's include path, without verb dispatch.
# Bare names (integrate.nu, launch.nu, ...) resolve against sayt's own
# directory; path-ish names (containing a separator or starting with a
# dot) resolve against the project cwd, covering `.sayt.<verb>.nu`-style
# scripts. A leading `--` in args is the conventional separator between
# the flag and the module's own flags — strip it.
def --wrapped run-script [script: string, ...args] {
	let args = if (($args | length) > 0) and (($args | first) == "--") { $args | skip 1 } else { $args }
	let pathish = ($script | str contains "/") or ($script | str contains "\\") or ($script | str starts-with ".")
	let resolved = if $pathish { $script } else { $env.FILE_PWD | path join $script }
	if not ($resolved | path exists) {
		print -e $"sayt --script: ($resolved) not found"
		exit 1
	}
	run-nu -I (self-libdir) $resolved ...$args
}

# Resolve config flags + platform to env, then run the verb. `flags:` are
# env-only (SAY_<VERB>_ARGS_<FLAG>) so a repo's config never leaks flags into the
# tool; `args:` and CLI args pass through, and CLI `--flags` also mirror to env,
# `--flag=value` carrying its value and a bare `--flag` carrying "true".
# Callers pass the loaded config so it's read once.
def --wrapped dispatch [config: record, verb: string, ...args] {
	let args = ($args | each { |a| $a | into string })
	let verb_config = $config.say? | default {} | get -o $verb | default {}
	let verb_flags = $verb_config.flags? | default ""
	let self_flags = $config.say?.self?.flags? | default ""

	# Platform filters which rulemap entry runs, via SAYT_PLATFORM.
	let cli_platform = $env.SAYT_CLI_PLATFORM?
	let verb_flags_platform = $verb_flags | parse --regex '--platform\s+(\S+)' | get -o capture0.0
	let self_flags_platform = $self_flags | parse --regex '--platform\s+(\S+)' | get -o capture0.0
	let resolved_platform = [$cli_platform, $verb_flags_platform, $self_flags_platform, ($verb_config.platform? | default "host")] | where { |p| $p != null } | first

	# --platform is excluded (own SAYT_PLATFORM); upsert collapses a flag set in
	# both config and CLI to one key.
	let flags = ($verb_flags | split row " ") | append ($self_flags | split row " ") | append $args
	let flag_env = (rulemap flag-env $verb $flags)
	with-env ({SAYT_PLATFORM: $resolved_platform} | merge $flag_env) {
		run-verb $config $verb ...$args
	}
}

# Dispatch a verb through the override chain:
# 1. .sayt.<verb>.nu script (per-verb file)
# 2. .sayt.nu script (if it defines "main <verb>")
# 3. Config-driven rules from say.<verb> in .say.* files / config.cue
def --wrapped run-verb [config: record, verb: string, ...args] {
	if ("--help" in $args) or ("-h" in $args) {
		run-nu $"($env.FILE_PWD)/sayt.nu" help $verb
		return
	}

	# Version pin: `say.self.version` overrides the invoked distribution unless
	# mise.local.toml points github:bonisoft3/sayt at a local source tree;
	# re-exec through saytw and stop — the pinned version runs the verb.
	let local_override = ("mise.local.toml" | path exists) and ((open mise.local.toml | get -o tools."github:bonisoft3/sayt" | default "") | str starts-with "path:")
	let dist_version = open ($env.FILE_PWD | path join "VERSION") | str trim
	let target_version = $config.say?.self?.version? | default $dist_version
	if (not $local_override) and ($target_version != $dist_version) {
		re-exec-with-version $target_version ([$verb] ++ $args)
		return
	}
	if ($verb == "generate") and (not $local_override) {
		refresh-wrappers $dist_version
	}

	# Layer 1: Per-verb script override
	if ($".sayt.($verb).nu" | path exists) {
		run-nu -I (self-libdir) $".sayt.($verb).nu" ...$args
		return
	}

	# Layer 2: General .sayt.nu script (only if it defines this verb)
	if ('.sayt.nu' | path exists) {
		# Carry sayt's dir as a const NU_LIB_DIRS so `.sayt.nu`'s `use tools.nu`
		# resolves against it.
		let libdirs = ([(self-libdir)] | to nuon)
		let count = (run-nu -c $"const NU_LIB_DIRS = ($libdirs); use .sayt.nu; scope commands | where name == '.sayt main ($verb)' | length" | str trim | into int)
		if ($count > 0) {
			# Import and call so the const NU_LIB_DIRS covers `.sayt.nu`'s import.
			run-nu -c $"const NU_LIB_DIRS = ($libdirs); use .sayt.nu *; main ($verb) ...($args | to nuon)"
			return
		}
	}

	# Layer 3: config-driven rules (rulemap.nu).
	rulemap run-rules $config $verb ...$args
}
