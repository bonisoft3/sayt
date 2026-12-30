#!/usr/bin/env nu
use tools.nu [mise-bin]
use sandbox-guest.nu

const engine = path self | path dirname

def entries [base: string] {
	ls -la ($base | path expand --no-symlink) | each {|f|
		let row = $f | select -o name type target mode inode size modified
		if $f.type == dir {
			[($row | reject size modified)] ++ (entries $f.name)
		} else { [$row] }
	} | flatten
}

def inventory [base: string] {
	if not ($base | path exists) { return {} }
	let files = entries $base
	if ($files | is-empty) { return {} }
	$files | each {|row| {rel: ($row.name | path relative-to $base), meta: ($row | reject name)} } | transpose -rd
}

def publish [stage: string, dest: string, before: record] {
	let products = inventory $stage
	let current = inventory $dest
	let plan = $products | transpose rel file
	for entry in $plan {
		let rel = $entry.rel
		let file = $entry.file
		let old = $before | get -o $rel
		if ($current | get -o $rel) != $old or ($old != null and $old.type != $file.type) {
			error make {msg: $"output conflict: ($rel)"}
		}
		if $nu.os-info.name == windows and $old == null and ($dest | path join $rel | path exists) {
			error make {msg: $"output alias: ($rel)"}
		}
		if $old != null and $old.type == symlink and $old.target != $file.target { error make {msg: $"existing output link: ($rel)"} }
		if $file.type not-in [file dir symlink] or ($file.type == symlink and (
			($file.target | str starts-with "/") or (".." in ($file.target | path split))
		)) { error make {msg: $"unsafe output: ($rel)"} }
	}
	mkdir $dest
	for entry in $plan {
		let path = $dest | path join $entry.rel
		if $entry.file.type == symlink and ($before | get -o $entry.rel) != null { continue }
		let parent = $path | path dirname
		if ($parent | path expand) != $parent { error make {msg: $"output parent changed: ($parent)"} }
		if $entry.file.type == dir {
			mkdir $path
			continue
		}
		let tmp = mktemp -d -p $parent .sayt.XXXXXXXX
		try {
			let pending = $tmp | path join result
			if $entry.file.type == symlink {
				^ln -s -- $entry.file.target $pending
			} else {
				cp ($stage | path join $entry.rel) $pending
				if $nu.os-info.name != windows { ^chmod u-s,g-s $pending }
			}
			mv -f $pending $path
		} finally { rm -r $tmp }
	}
}

def store [run, base, stores, role] {
	let name = $stores | get -o $role
	let dir = if $name == null { $run | path join $role } else { $base | path join sandbox $name }
	mkdir $dir
	^chmod 700 $dir
	$dir | path expand
}

def local [spec: record] {
	let work = $spec.run | path join workspace
	let home = store $spec.run $spec.data $spec.stores home
	let cache = store $spec.run $spec.cache $spec.stores cache
	let bin = $spec.run | path join bin
	let tmp = $spec.run | path join tmp
	mkdir $bin $tmp
	^cp -RP $spec.source $work
	let mise = mise-bin | path expand
	let nu_exe = $nu.current-exe | path expand
	^ln -s $mise ($bin | path join mise)
	^ln -s $nu_exe ($bin | path join nu)
	let paths = [$work $spec.stage $home $cache $tmp]
	let darwin = if $nu.os-info.name == macos { [--allow-read /private/var/select] } else { [] }
	let allow = $paths | each {|dir| [--allow-read $dir --allow-write $dir] } | flatten
	let cmd = if $spec.verb { [$nu_exe -n ($engine | path join sayt.nu)] ++ $spec.argv } else { $spec.argv }
	cd $work
	let vars = sandbox-guest environment $work $spec.stage $home $cache $bin $tmp
	sandbox-guest execute [env -i ...$vars MISE_NO_CONFIG=1 $mise x ...$darwin ...$allow --allow-read $engine --allow-read $bin --allow-read $mise --allow-read $nu_exe -- env -u MISE_NO_CONFIG] $spec.extra $cmd
	open -r ($tmp | path join sayt-status) | into int
}

def locked [backend, spec, remaining] {
	if $backend == docker or ($remaining | is-empty) {
		if $backend == mise { local $spec } else { sandbox-guest $backend $spec }
	} else {
		let parent = $spec.data | path join locks
		mkdir $parent
		let lock = $parent | path join ($remaining | first)
		if $nu.os-info.name == windows {
			# CreateNew acquires the lock exclusively even under concurrent launches.
			with-env {SAYT_LOCK: $lock} {
				^powershell.exe -NoProfile -NonInteractive -Command '$ErrorActionPreference="Stop"; [IO.File]::Open($env:SAYT_LOCK, "CreateNew").Close()'
			}
		} else { ^mkdir -m 700 $lock }
		try { locked $backend $spec ($remaining | skip 1) } finally { rm $lock }
	}
}


export def --wrapped main [...args] {
	launch null null $args
}

export def launch [selected, flags, args: list] {
	mut opts: record = {backend: $selected, input: ".", output: ".", home: null, cache-home: null}
	mut pass = []
	mut rest = $args
	while ($rest | is-not-empty) and ($rest.0 | str starts-with "--") {
		if $rest.0 == "--" { if $flags == null { $rest = $rest | skip 1 }; break }
		let key = $rest.0 | str substring 2..
		if $key == "backend" and $opts.backend != null { error make {msg: "backend already selected"} }
		if $key not-in $opts and $key != "pass-env" and "--verb" in ($flags | default []) { break }
		if ($rest | length) < 2 { error make {msg: $"missing value for --($key)"} }
		if $key == "pass-env" {
			$pass = $pass | append $rest.1
		} else if $key in $opts {
			$opts = $opts | update $key $rest.1
		} else { error make {msg: $"unknown sandbox option --($key)"} }
		$rest = $rest | skip 2
	}
	let backend = $opts.backend
	let input = $opts.input
	let output = $opts.output
	let home = $opts.home
	let cache_home = $opts.cache-home
	if $nu.os-info.name == windows and $backend != qemu { error make {msg: "Only the QEMU sandbox supports Windows"} }
	if $backend not-in [mise docker qemu] { error make {msg: "expected --backend mise|docker|qemu"} }
	let argv = if $flags == null { $rest } else { $flags ++ $rest }
	if ($argv | is-empty) { error make {msg: "expected a command"} }
	let source = $input | path expand --strict
	let dest = $output | path expand
	if ($source | path type) != dir or (($output | path type) not-in [null dir]) {
		error make {msg: "input and output must be directories"}
	}
	let extra = $pass | reduce -f {} {|key, acc|
		if $key !~ '^[A-Za-z_][A-Za-z0-9_]*$' or $key in [PATH HOME XDG_CACHE_HOME TMPDIR SAYT_WORKSPACE SAYT_OUTPUT SAYT_MISE_BIN MISE_TRUSTED_CONFIG_PATHS LANG] {
			error make {msg: $"invalid or reserved variable ($key)"}
		}
		$acc | insert $key ($env | get $key)
	}
	let data = if $nu.os-info.name == windows { $env.LOCALAPPDATA | path join sayt } else {
		$env.XDG_DATA_HOME? | default ($env.HOME | path join .local share) | path join sayt
	}
	let cache = if $nu.os-info.name == windows { $data | path join cache } else {
		$env.XDG_CACHE_HOME? | default ($env.HOME | path join .cache) | path join sayt
	}
	let platform = if $nu.os-info.name == macos { if $nu.os-info.arch == aarch64 { "darwin-arm64" } else { "darwin-x86_64" } } else { $"($nu.os-info.name)-($nu.os-info.arch)" }
	let stores = {home: $home, cache: $cache_home} | transpose role name | where name != null | reduce -f {} {|row, acc|
		if $row.name !~ '^[A-Za-z0-9][a-zA-Z0-9_.-]{0,47}$' { error make {msg: "invalid storage name"} }
		$acc | insert $row.role $"sayt-($backend)-($platform)-($row.role)-($row.name)"
	}
	let run = mktemp -d | path expand
	let stage = $run | path join output
	let spec = {run: $run, source: $source, stage: $stage, data: $data, cache: $cache, stores: $stores, extra: $extra, argv: $argv, verb: ($flags != null)}
	let status = try {
		if ($source | path dirname) == $source or ($run | path split | take ($source | path split | length)) == ($source | path split) { error make {msg: "temporary directory inside input"} }
		mkdir $stage
		let before = inventory $dest
		let code = locked $backend $spec ($stores | values)
		publish $stage $dest $before
		$code
	} finally {
		if $nu.os-info.name != windows { ^chmod -R u+w $run }
		rm -r $run
	}
	exit $status
}
