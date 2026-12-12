# config.nu — Shared config-loading for sayt verbs and built-in lint rules
use tools.nu [run-cue vrun verbosity]

const _self_dir = (path self | path dirname)

# A .say.nu's last value is the config, handed to cue as JSON on stdout.
const say_nu_loader = r#'const NU_LIB_DIRS = LIBDIRS
let config = do { source SAY_NU }
if ($config | describe -d).type != "record" { error make {msg: $"(SAY_NU) must end with a record, got ($config | describe)"} }
$config | to json'#

# A path relative-to that works with sibling directories like python relpath.
export def "path relpath" [base: string] {
	let target_exp = ($in | path expand)
	let target_parts = ($target_exp | path split)
	let start_parts = ($base | path expand | path split)

	let common_len = ($target_parts | zip $start_parts | take while { $in.0 == $in.1 } | length)
	if $common_len == 0 { return $target_exp }
	let ups = ($start_parts | length) - $common_len

	let result = (if $ups > 0 { 1..$ups | each { ".." } } else { [] }) | append ($target_parts | skip
		$common_len)

	if ($result | is-empty) { "." } else { $result | path join }
}

def say-nu [file: string, trail: string]: nothing -> string {
	let loader = $say_nu_loader | str replace --all SAY_NU ($file | to nuon) | str replace LIBDIRS ([$_self_dir] | to nuon)
	vrun --trail=$trail nu -n -c $loader
}

def cue-stdin [...args]: any -> any {
	if (verbosity) != "quiet" { print -e -n "echo | " }
	$in | run-cue export ...$args --out json | from json
}

# The data layers, lowest first, folded into one: a generator's .say.json,
# then .say.nu, then the files a person writes as data. The fold is JSON Merge
# Patch (RFC 7396) with null kept as a value, for the schema to act on.
def fold-layers [layers: list<record>]: nothing -> record {
	$layers | each { |layer|
		match $layer.kind {
			"nu" => (say-nu $layer.files.0 "\n" | from json)
			_ => (null | cue-stdin ...$layer.files -)
		}
	} | reduce { |layer, below| $below | merge deep --strategy overwrite $layer }
}

# An explicit selector loads the files it names as peers. Without one the
# .say.* data files are layers, each replacing what it names in the one below,
# and the result meets config.cue and .say.cue once, as concrete data.
export def load-config [--config: string] {
	let selector = $config | default $env.SAYT_CONFIG?
	let default = $_self_dir | path join "config.cue" | path relpath $env.PWD
	if $selector == null {
		let layers = [[kind exts]; [generated [json]] [nu [nu]] [authored [yaml yml toml]]]
			| each { |l| {kind: $l.kind, files: ($l.exts | each { |e| $".say.($e)" } | where { |f| ($f | path expand | path type) == "file" })} }
			| where { |l| $l.files | is-not-empty }
		if ($layers | length) > 1 {
			let schema = [.say.cue] | where { |f| ($f | path expand | path type) == "file" } | append $default
			return (fold-layers $layers | to json | cue-stdin ...$schema "json:" -)
		}
	}
	let config = $selector | default ".say.{cue,yaml,yml,json,toml,nu}"
	let found = if ($config | path exists) and (($config | path expand | path type) == "file") {
		[($config | path expand)]
	} else {
		glob $config
	}
	let config_files = $found | each { |f| $f | path relpath $env.PWD } | append $default
	let nu_file = $config_files | where { |it| $it | str ends-with ".nu" } | get 0?
	let cue_files = $config_files | where { |it| not ($it | str ends-with ".nu") }
	let nu_result = if ($nu_file | is-empty) {
		if (verbosity) != "quiet" { print -e -n $"echo | " }
		$in
	} else {
		let loader = $say_nu_loader | str replace --all SAY_NU ($nu_file | to nuon) | str replace LIBDIRS ([$_self_dir] | to nuon)
		vrun --trail="| " nu -n -c $loader
	}
	let stdin = if ($nu_file | is-empty) { [-] } else { [json: -] }
	$nu_result | run-cue export ...$cue_files --out json ...$stdin | from json
}
