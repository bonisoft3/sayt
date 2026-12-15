# A missing match, unreadable file or symlink makes the rule uncacheable.
def fingerprint [rule: record, args: list, platform: string] {
	try {
		mut paths = []
		for pattern in $rule.incremental.inputs {
			let matches = glob --no-dir $pattern
			if ($matches | is-empty) { return null }
			$paths = ($paths | append $matches)
		}
		for pin in [mise.lock mise.toml .mise.toml .tool-versions] {
			if ($pin | path exists) { $paths = ($paths | append ($pin | path expand --no-symlink)) }
		}
		mut files = []
		for file in ($paths | uniq | sort) {
			if ($file | path type) != 'file' { return null }
			$files = ($files | append {path: $file, hash: (open --raw $file | hash sha256)})
		}
		let vars = $rule.incremental.env? | default [] | each { |name| {name: $name, value: ($env | get -o $name)} }
		let version = open --raw ($env.FILE_PWD | path join VERSION)
		{version: $version, nu: (version).version, os: $nu.os-info, platform: $platform, rule: $rule, args: $args, env: $vars, files: $files}
			| to json -r | hash sha256
	} catch { null }
}

export def incremental-test [rule: record, args: list, platform: string, run: closure] {
	let dir = $nu.cache-dir | path join sayt test-v1 ($env.PWD | hash sha256)
	let marker = $dir | path join ($rule.name | hash sha256)
	let before = fingerprint $rule $args $platform
	let previous = try { open --raw $marker } catch { null }
	let forced = ($env.SAYT_TEST_FORCE? == '1')
	if not $forced and $before != null and $before == $previous {
		print -e $"sayt: test ($rule.name) cached"
		return 0
	}
	let reason = if $forced { 'forced' } else if $before == null { 'inputs unavailable' } else if $previous == null { 'no result' } else { 'changed' }
	print -e $"sayt: test ($rule.name) running: ($reason)"

	# Invalidate before execution, including on an exception or interruption.
	let pending = random uuid
	let writable = try { mkdir $dir; $pending | save -f $marker; true } catch { false }
	let code = do $run
	if $writable and $code == 0 and $before != null and $before == (fingerprint $rule $args $platform) {
		try {
			if (open --raw $marker) == $pending { $before | save -f $marker }
		} catch { null }
	}
	$code
}
