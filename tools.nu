# Secrets must never reach stdout/stderr/CI logs. vrun's export echo is purely
# diagnostic (the real env is applied via `with-env`, not these lines), so
# redacting the value here has no functional effect — it only stops the
# HOST_ENV projection (DOCKER_AUTH_CONFIG registry creds, KUBECONFIG_DATA
# client keys, DEPOT_TOKEN, …) from being printed verbatim.
export def is-secret-key [name: string]: nothing -> bool {
  let n = ($name | str uppercase)
  let exact = ["HOST_ENV" "DOCKER_AUTH_CONFIG" "KUBECONFIG_DATA"]
  ($n in $exact) or ($n =~ "TOKEN|SECRET|PASSWORD|CREDENTIAL|PRIVATE_KEY|_AUTH|AUTH_")
}

def format-export [name: string, value: string] {
  let is_windows = $nu.os-info.name == 'windows'
  let has_newline = $value | str contains (char nl)

  if $is_windows {
    if $has_newline {
      let escaped = $value | str replace -a "'" "''"
      return $"$env:($name) = @'
($escaped)
'@"
    } else {
      return $"$env:($name) = ($value)"
    }
  }

  if $has_newline {
    let escaped = $value
      | str replace -a "\\" "\\\\"
      | str replace -a "\"" "\\\""
      | str replace -a "$" "\\$"
      | str replace -a (char nl) "\\n"
    return $"export ($name)=$(printf '%s' ($escaped))"
  } else {
    return $"export ($name)=($value)"
  }
}

# How much a long command prints. `verbose` streams its output live, `normal`
# shows the command, a heartbeat and a verdict and keeps the output in a log,
# `quiet` prints nothing unless it fails. `sayt -v`/`-q` sets SAYT_VERBOSITY
# once and every nested sayt process inherits it; unset, a terminal or CI
# (whose log is the only record once the job ends) is verbose and anything
# else (an agent's tool call, whose whole output becomes context) is normal.
export def verbosity []: nothing -> string {
	let level = ($env.SAYT_VERBOSITY? | default "")
	if $level in ["quiet" "normal" "verbose"] { return $level }
	if ($level | is-not-empty) { error make {msg: $"SAYT_VERBOSITY is quiet, normal or verbose, not ($level)"} }
	if (is-terminal --stdout) or ($env.CI? | is-not-empty) { "verbose" } else { "normal" }
}

# Run an external command and return its exit code. Verbose streams it
# straight through: bare `^cmd` raises mid-block on non-zero exit, and
# `do { ^cmd } | complete` buffers everything until the command exits, so
# try/catch is the unbuffered equivalent of `complete`. Below verbose,
# run-logged keeps the output.
export def --wrapped run-live [cmd, ...args] {
	run-named (command-name $cmd $args) $cmd $args
}

# run-live with the verdict's name given. Not --wrapped, so the command's own
# flags (a `--name`, say) stay its own.
export def run-named [name: string, cmd, args: list]: nothing -> int {
	if (verbosity) == "verbose" {
		try { ^$cmd ...$args; 0 } catch { |err|
			if $err.exit_code? != null {
				$err.exit_code
			} else {
				print -e --raw ($err.rendered? | default $"($err.msg)\n")
				127
			}
		}
	} else {
		run-logged $name $cmd $args
	}
}

# What a verdict calls a command: the tool under a mise wrapper and its first
# two words that are neither flags nor a flag's value, so `mise exec -- task
# -t .bayt/Taskfile.yml bayt:test` reads `task bayt:test`.
def command-name [cmd, args: list]: nothing -> string {
	let given = ([$cmd ...$args] | each { into string })
	# A tool by its name, not its file: Windows runs mise as mise.exe or a .cmd shim.
	let tool = { |w| $w | path basename | str replace -r '(?i)\.(exe|cmd|bat)$' '' }
	let inner = if (do $tool $given.0) != "mise" { [] } else {
		match $given.1? {
			"exec" => ($given | skip 2 | skip while { |w| $w != "--" } | skip 1)
			"tool-stub" => ($given | skip 3 | prepend ($given.2? | default "" | path basename | str replace -r '(\.musl)?\.toml$' ''))
			_ => ($given | skip 1)
		}
	}
	let words = if ($inner | is-empty) { $given } else { $inner }
	# In `$words | skip 1`, the word before item i is $words.i.
	let rest = ($words | skip 1 | enumerate | where { |w|
		not ($w.item | str starts-with "-") and not ($words | get $w.index | str starts-with "-")
	} | get item | first 2 | each { path basename })
	[(do $tool $words.0) ...$rest] | str join " "
}

# run-live's contract over vrun: the env/cmd preamble, then run-live under
# the env overlay. Callers that need the external's stdout keep plain vrun
# (its pipeline output is the command's output — a capture wrapper would
# discard it).
export def --wrapped vrun-live [--envs: record = {}, cmd, ...args] {
	vrun-named (command-name $cmd $args) $envs $cmd $args
}

def vrun-named [name: string, envs: record, cmd, args: list]: nothing -> int {
	if (verbosity) != "quiet" { print-preamble $envs $cmd $args "\n" }
	with-env $envs { run-named $name $cmd $args }
}

# The log lives in SAYT_LOG_DIR, one private temp directory per sayt run. A
# failure prints all of it: sayt does not guess which lines name the failure.
def run-logged [name: string, cmd, args: list]: nothing -> int {
	let normal = ((verbosity) == "normal")
	let dir = ($env.SAYT_LOG_DIR? | default (mktemp -d -t sayt.XXXXXX))
	mkdir $dir
	let log = (mktemp -p $dir --suffix .log $"($cmd | path basename).XXXXXX")
	let started = (date now)
	let elapsed = {|| (date now) - $started | format duration sec | str replace -r '\.\d+' '' }
	let hb = ($env.SAYT_HEARTBEAT_SECS? | default "" | into string | str trim)
	let every = ((if ($hb | is-empty) { "60" } else { $hb }) | into int | into duration --unit sec)
	let beat = if $normal {
		job spawn { loop { sleep $every; print -e $"… ($name) still running \((do $elapsed), log: ($log)\)" } }
	}
	let outcome = try {
		^$cmd ...$args o+e> $log
		{code: 0, msg: null}
	} catch { |err|
		{
			code: ($err.exit_code? | default 127)
			msg: (if $err.exit_code? == null { $err.rendered? | default $"($err.msg)\n" } else { null })
		}
	}
	if $beat != null { job kill $beat }
	if $outcome.msg != null { $outcome.msg | save --append $log }
	let code = $outcome.code
	if $code != 0 {
		open --raw $log | print --raw
		print -e $"✗ ($name) exit ($code) after (do $elapsed), log: ($log)"
	} else if $normal {
		print -e $"✓ ($name) \((open --raw $log | lines | length) lines, (do $elapsed), log: ($log)\)"
	}
	$code
}

def is-unquoted-nu-literal [s: string]: nothing -> bool {
	if ($s | is-empty) or ($s =~ '[\s#;''"\\]') or ($s =~ '^_|_$') { return false }
	let src = $"let _ = ($s)"
	if (ast $src).error != "None" { return false }
	let toks = (ast --flatten $src | skip 2)
	if (($toks | get content | str join "") != $s) { return false }
	let n = ($toks | length)
	let valid_num = { |t: record|
		if $t.shape == "shape_int" {
			not ($t.content =~ '^[+-]?0[0-9_]|^_|_$')
		} else {
			($t.shape == "shape_float") and not ($t.content =~ '^_|_$')
		}
	}
	if $n == 1 {
		if $toks.0.shape in ["shape_int" "shape_float"] {
			do $valid_num $toks.0
		} else {
			$toks.0.shape in ["shape_bool" "shape_datetime"]
		}
	} else if $n == 2 and ($toks.1.shape == "shape_string") {
		(do $valid_num $toks.0) and ($toks.0.span.end == $toks.1.span.start)
	} else if ($n >= 2) and ($toks | any { |t| ($t.shape == "shape_operator") and ($t.content in [".." "..<" "..="]) }) {
		$toks | all { |t| (($t.shape == "shape_operator") and ($t.content in [".." "..<" "..="])) or (do $valid_num $t) }
	} else {
		false
	}
}

# Render a discrete argv token for `nu -c`: bare flags and canonical bool,
# numeric, duration, and filesize literals stay unquoted so Nushell custom
# commands bind declared switches, typed flags, and typed positional parameters,
# while every other value is quoted via `to nuon` so metacharacters, empty
# strings, and multi-space runs survive.
export def quote-nu-arg [s: string]: nothing -> string {
	if ($s =~ '^--?$|^--[A-Za-z0-9_-]+$|^-[A-Za-z_][A-Za-z0-9_-]*$') or (is-unquoted-nu-literal $s) {
		$s
	} else if ($s =~ '^--[A-Za-z0-9_-]+=') {
		let parts = ($s | split row '=')
		let val = ($parts | skip 1 | str join '=')
		if (is-unquoted-nu-literal $val) {
			$s
		} else {
			$"($parts.0)=($val | to nuon)"
		}
	} else {
		$s | to nuon
	}
}

# Reversible single-line token encoding for SAYT_VERB_ARGS: non-empty words
# without whitespace, quotes, or backslashes keep their plain spelling, while
# empty, spaced, quoted, or escaped values are JSON-quoted.
export def quote-env-arg [s: string]: nothing -> string {
	if ($s != "") and not ($s =~ '[\s"''\\]') {
		$s
	} else {
		$s | to json --raw
	}
}

export def split-env-args [s: string]: nothing -> list<string> {
	$s
	| parse --regex '(?<tok>"(?:\\.|[^"\\])*"|\S+)'
	| get tok
	| each { |t| if ($t | str starts-with '"') { $t | from json } else { $t } }
}

export def tokenize-configured-args [s: string]: nothing -> list<record> {
	let chars = ($s | split chars)
	let n = ($chars | length)
	mut out = []
	mut cur = ""
	mut cur_quoted = false
	mut flag_eq = false
	mut in_tok = false
	mut mode = "none"
	mut i = 0
	while $i < $n {
		let ch = ($chars | get $i)
		if $mode == "none" {
			if ($ch =~ '^\s$') {
				if $in_tok {
					$out = ($out | append {val: $cur, quoted: $cur_quoted, flag_eq: $flag_eq})
					$cur = ""
					$cur_quoted = false
					$flag_eq = false
					$in_tok = false
				}
			} else if $ch == "'" {
				$mode = "single"
				$cur_quoted = true
				$in_tok = true
			} else if $ch == '"' {
				$mode = "double"
				$cur_quoted = true
				$in_tok = true
			} else {
				if $ch == "=" and (not $cur_quoted) and (not $flag_eq) and ($cur =~ '^--[A-Za-z0-9_-]+$') {
					$flag_eq = true
				}
				$cur = ($cur + $ch)
				$in_tok = true
			}
		} else if $mode == "single" {
			if $ch == "'" {
				if (($i + 1) < $n) and (($chars | get ($i + 1)) == "'") {
					$cur = ($cur + "'")
					$i = $i + 1
				} else {
					$mode = "none"
				}
			} else {
				$cur = ($cur + $ch)
			}
		} else {
			if $ch == (char -u 5c) and (($i + 1) < $n) {
				let nx = ($chars | get ($i + 1))
				let mapped = match $nx {
					"n" => (char nl),
					"r" => (char cr),
					"t" => (char tab),
					'"' => '"',
					_ => (if $nx == (char -u 5c) { (char -u 5c) } else { $"($ch)($nx)" }),
				}
				$cur = ($cur + $mapped)
				$i = $i + 1
			} else if $ch == '"' {
				$mode = "none"
			} else {
				$cur = ($cur + $ch)
			}
		}
		$i = $i + 1
	}
	if $mode != "none" {
		error make {msg: $"unterminated ($mode) quote in configured args: ($s)"}
	}
	if $in_tok { $out = ($out | append {val: $cur, quoted: $cur_quoted, flag_eq: $flag_eq}) }
	$out
}

export def render-rule-token [tok: record]: nothing -> string {
	if not $tok.quoted {
		quote-nu-arg $tok.val
	} else if ($tok.flag_eq? | default false) {
		let parts = ($tok.val | split row '=')
		let val = ($parts | skip 1 | str join '=')
		$"($parts.0)=($val | to nuon)"
	} else {
		$tok.val | to nuon
	}
}

def print-preamble [envs: record, cmd, args: list, trail: string] {
  let quoted_args = $args | each { |arg|
    if ($arg | into string | str contains ' ') { $arg | to nuon } else { $arg } }
  let env_pairs = if ($envs | is-empty) { [] } else { $envs | transpose name value }
  if ($env_pairs | is-not-empty) {
    $env_pairs | each { |row|
      let shown = if (is-secret-key $row.name) { "***redacted***" } else { $row.value }
      print -e (format-export $row.name $shown)
    }
  }
  print -e -n $"($cmd) ($quoted_args | str join ' ')($trail)"
}

# A progress or success line, which `quiet` drops; failures print at every level.
export def note [--stdout, msg: string] {
	if (verbosity) == "quiet" { return }
	if $stdout { print $msg } else { print -e $msg }
}

# Diagnostics go to stderr: callers capture stdout for the command's output alone.
export def --wrapped vrun [--trail="\n", --envs: record = {}, cmd, ...args] {
  let input = $in
  if (verbosity) != "quiet" { print-preamble $envs $cmd $args $trail }
  with-env $envs {
    $input | ^$cmd ...$args
  }
}

const path_self = path self

def is-glibc [] {
  ["/lib64/ld-linux-x86-64.so.2" "/lib/ld-linux-aarch64.so.1" "/lib/ld-linux-armhf.so.3"] | any { |p| $p | path exists }
}

def stub-path [name: string] {
  let dir = ($path_self | path dirname)
  let musl = ($dir | path join $"($name).musl.toml")
  let glibc = ($dir | path join $"($name).toml")
  if (is-glibc) or not ($musl | path exists) { $glibc } else { $musl }
}

# sayt.sh's MISE_VERSION, which sayt.zig pins alike.
def pinned-mise []: nothing -> string {
  open --raw ($path_self | path dirname | path join "sayt.sh") | parse -r 'MISE_VERSION="(?<v>[^"]+)"' | get 0.v
}

export def mise-bin [] {
  let bootstrapped = $env.SAYT_MISE_BIN? | default ""
  if ($bootstrapped | is-not-empty) {
    if not ($bootstrapped | path exists) { error make {msg: $"Sayt's Mise executable is missing: ($bootstrapped)"} }
    return $bootstrapped
  }
  let is_windows = $nu.os-info.name == 'windows'
  let exe = if $is_windows { "mise.exe" } else { "mise" }
  let base = $path_self | path dirname
  # 1. Check for mise binary next to tools.nu
  let local = $base | path join $exe
  if ($local | path exists) { return $local }
  # 2. The launchers' pinned mise, next to tools.nu or in their caches: sayt.zig
  # caches under ~/Library/Caches on macOS, sayt.sh under XDG's everywhere.
  let pinned = $"mise-(pinned-mise)"
  let xdg = $env.XDG_CACHE_HOME? | default ($env.HOME? | default "" | path join ".cache") | path join "sayt"
  let caches = if $is_windows {
    [($env.LOCALAPPDATA? | default "" | path join "sayt")]
  } else if ((uname | get kernel-name) == "Darwin") {
    [($env.HOME | path join "Library" "Caches" "sayt") $xdg]
  } else {
    [$xdg]
  }
  let candidates = [$base ...$caches] | each { |d| $d | path join $pinned $exe } | where { path exists }
  if ($candidates | is-not-empty) { return ($candidates | first) }
  # 3. Fall back to PATH
  let found = which mise
  if ($found | is-empty) { error make {msg: "Mise is unavailable; start Sayt through saytw or sayt.sh"} }
  $found | first | get path
}

export def mise-env []: nothing -> record {
  let mise = mise-bin
  let shims = if $nu.os-info.name == "windows" {
    $env.MISE_DATA_DIR? | default ($env.LOCALAPPDATA? | default "" | path join "mise") | path join "shims"
  } else {
    $env.MISE_DATA_DIR? | default ($env.XDG_DATA_HOME? | default ($env.HOME? | default "" | path join ".local" "share") | path join "mise") | path join "shims"
  }
  let searched = [$shims ($mise | path dirname)] ++ $env.PATH
  let paths = if $nu.os-info.name == "windows" {
    {Path: ($searched | str join (char esep))}
  } else {
    {PATH: $searched}
  }
  # The stubs' lock sits beside sayt's own .mise.toml, and mise reads it only
  # from a trusted config; the project sayt runs in need not be sayt's tree.
  let trusted = ([($path_self | path dirname)] ++ ($env.MISE_TRUSTED_CONFIG_PATHS? | default "" | split row (char esep) | where $it != "")) | uniq | str join (char esep)
  {SAYT_MISE_BIN: $mise, MISE_TRUSTED_CONFIG_PATHS: $trusted} | merge $paths
}

# `mise lock` without `--local` still reads `mise.local.toml` and tries to lock
# its `path:` overrides into `mise.local.lock`; ignoring the local files keeps
# project locks resolving against `.mise.toml`.
def mise-lock-env [args: list]: nothing -> record {
  let pre = ($args | take while { |a| ($a | into string) != "--" } | each { into string })
  mut i = 0
  mut dir = $env.PWD
  mut envs = ($env.MISE_ENV? | default "" | split row "," | where $it != "")
  mut subcmd = ""
  while $i < ($pre | length) {
    let a = ($pre | get $i)
    if $a in ["-C" "--cd"] {
      $dir = ($pre | get -o ($i + 1) | default $dir)
      $i += 2
    } else if ($a | str starts-with "--cd=") {
      $dir = ($a | str replace "--cd=" "")
      $i += 1
    } else if $a in ["-E" "--env"] {
      $envs = ($envs ++ (($pre | get -o ($i + 1) | default "") | split row "," | where $it != ""))
      $i += 2
    } else if ($a | str starts-with "--env=") {
      $envs = ($envs ++ (($a | str replace "--env=" "") | split row "," | where $it != ""))
      $i += 1
    } else if ($a | str starts-with "-") {
      $i += 1
    } else {
      $subcmd = $a
      break
    }
  }
  if $subcmd != "lock" { return {} }
  let rest = ($pre | skip ($i + 1))
  if "--local" in $rest { return {} }
  let base = ($dir | path expand)
  let names = (["mise.local.toml" ".mise.local.toml"] ++ ($envs | uniq | each { |e| [$"mise.($e).local.toml" $".mise.($e).local.toml"] } | flatten))
  let locals = ($names | each { |n| $base | path join $n } | where { path exists })
  if ($locals | is-empty) { return {} }
  let existing = ($env.MISE_IGNORED_CONFIG_PATHS? | default "" | split row (char esep) | where $it != "")
  {MISE_IGNORED_CONFIG_PATHS: ($locals ++ $existing | uniq | str join (char esep))}
}

export def --wrapped run-mise [...args] {
  let input = $in
  with-env ((mise-env) | merge (mise-lock-env $args)) {
    hide-env -i MISE_LOCKED
    mise-trust $env.SAYT_MISE_BIN
    $input | vrun $env.SAYT_MISE_BIN ...$args
  }
}

# run-mise's trust handling with vrun-live's contract, plus an env overlay.
export def --wrapped run-mise-live [--envs: record = {}, ...args] {
  mise-live (command-name mise $args) $envs $args
}

def mise-live [name: string, envs: record, args: list]: nothing -> int {
  with-env ((mise-env) | merge (mise-lock-env $args)) {
    hide-env -i MISE_LOCKED
    mise-trust $env.SAYT_MISE_BIN
    vrun-named $name $envs $env.SAYT_MISE_BIN $args
  }
}

# mise reads the cwd's config, so an untrusted .mise.toml blocks any
# invocation — including a tool-stub, whose own path is not the config. A
# trusted path that already covers the cwd, as CI's workspace does, needs
# nothing more.
def mise-trust [mise: string] {
  let here = ($env.PWD | path expand)
  let covered = ($env.MISE_TRUSTED_CONFIG_PATHS? | default "" | split row (char esep) | where $it != "" | any {|t|
    let exp = ($t | path expand)
    $here == $exp or ($here | str starts-with (if ($exp | str ends-with (char psep)) { $exp } else { $"($exp)(char psep)" }))
  })
  if ((".mise.toml" | path exists) or ("mise.toml" | path exists)) and not $covered {
    ^$mise trust -y -a -q
  }
}

export def --wrapped run-cue [...args] {
  $in | run-mise tool-stub (stub-path "cue") ...$args
}

export def --wrapped run-buildx [...args] {
  $in | run-mise tool-stub (stub-path "buildx") ...$args
}

export def --wrapped run-docker [...args] {
  let stub = stub-path "docker"
  run-mise tool-stub $stub ...$args
}

# See compose.toml for why compose is pinned rather than reached through
# `docker compose`.
export def compose-stub []: nothing -> string {
  stub-path "compose"
}

export def --wrapped run-docker-compose [...args] {
  # COMPOSE_BAKE=true → compose builds via `buildx bake`: parallel
  # cross-service builds + better cache sharing.
  with-env { COMPOSE_BAKE: "true" } { run-mise tool-stub (compose-stub) ...$args }
}

export def --wrapped run-git-cliff [...args] {
  let stub = stub-path "git-cliff"
  run-mise tool-stub $stub ...$args
}

# Resolve once so child processes keep the host PATH and binary streams.
def stub-executable [name: string] {
  let stub = stub-path $name
  run-mise tool-stub $stub --version | ignore
  let tool = (open --raw $stub | from toml)
  run-mise which $tool.bin --tool $"http:($stub | path basename)@($tool.version)" | str trim
}

def check-qemu [exe: string] {
  let probe = do { ^$exe --version } | complete
  if $probe.exit_code != 0 {
    error make {msg: $"($exe) could not start with exit code ($probe.exit_code). ($probe.stderr | str trim)"}
  }
}

export def system-qemu []: nothing -> bool {
  # The Apple Silicon bundle links Hypervisor.framework symbols introduced in macOS 15.
  match $nu.os-info.name {
    macos => ($nu.os-info.arch == x86_64 or (^sw_vers -productVersion | split row '.' | first | into int) < 15)
    linux => (not (is-glibc))
    _ => false
  }
}

export def --env qemu-lima []: nothing -> string {
  use std/util "path add"
  let emulator = $"qemu-system-($nu.os-info.arch)"
  if (system-qemu) {
    for bin in [qemu-img $emulator] {
      if (which $bin | is-empty) {
        let reason = if $nu.os-info.name == macos { "Automatic QEMU setup requires Apple Silicon and macOS 15 or newer." } else { "Automatic QEMU setup requires glibc." }
        error make {msg: $"($reason) Install QEMU with firmware and put ($bin) on PATH."}
      }
      check-qemu $bin
    }
  } else {
    let image = stub-executable qemu
    let dir = $image | path dirname
    let exe = if $nu.os-info.name == windows { $"($emulator).exe" } else { $emulator }
    check-qemu $image
    check-qemu ($dir | path join $exe)
    path add $dir
  }
  stub-executable "lima"
}

# GoReleaser's hooks need the project's toolchain.
export def --wrapped run-goreleaser [...args] {
  let executable = stub-executable "goreleaser"
  let project = (run-mise env --json | from json)
  # Windows names it Path.
  let path_key = ($project | columns | where { |c| ($c | str lowercase) == "path" } | first)
  with-env ($project | update $path_key { split row (char esep) }) { vrun $executable ...$args }
}

# run-nu with run-live's contract, named by the caller: a `nu -c` script's
# words say nothing about what it is.
export def run-nu-named [name: string, args: list]: nothing -> int {
	mise-live $name {} ["tool-stub" (stub-path "nu") ...$args]
}

export def --wrapped run-nu [...args] {
	let stub = stub-path "nu"
	run-mise tool-stub $stub ...$args
}

export def --wrapped main [tool: string, ...args] {
	let input = $in
	match $tool {
		"cue" => { run-cue ...$args }
		"docker" => { run-docker ...$args }
		"buildx" => { $input | run-buildx ...$args }
		"compose" => { run-docker-compose ...$args }
		"git-cliff" => { run-git-cliff ...$args }
		"goreleaser" => { run-goreleaser ...$args }
		"nu" => { run-nu ...$args }
		"mise" => { run-mise ...$args }
		_ => { error make {msg: $"sayt tools: unsupported tool ($tool)"} }
	}
}
