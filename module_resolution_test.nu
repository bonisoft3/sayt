use std/assert
use rulemap.nu [cmd-module resolve-engine run-rules]

def main [] {
	let work = (mktemp -d)
	do {
		cd $work
		mkdir modules "tool/sub dir"
		{tools: {"github:example/fixture": "path:./tool"}} | to toml | save .mise.toml
		$env.MISE_OFFLINE = "true"
		$env.MISE_TRUSTED_CONFIG_PATHS = $work
		'export def value [] { "ready" }' | save modules/helper.nu
		'use helper.nu value
export def inspect [input: string] { [(value) $input] | to json -r | save -f observed.json }' | save "tool/sub dir/sample.nu"
		'use helper.nu value
use rulemap.nu execute-rules
def main [] {
	let request = ($in | from json)
	(value) | save -f runner.txt
	execute-rules $request.config $request.verb $request.args
}' | save "tool/sub dir/runner.nu"
		for prefix in ["project:tool/sub dir" "mise:github:example/fixture//sub dir"] {
			let config = {say: {test: {
				moduleDirs: [modules]
				runner: {module: $"($prefix)/runner.nu"}
				rules: [{name: fixture, cmds: [{use: $"($prefix)/sample.nu", do: sample}]}]
			}}}
			let engine = (resolve-engine $config test)
			assert equal $engine.module ("tool/sub dir/sample.nu" | path expand)
			run-rules $config test inspect "two words"
			assert equal (open observed.json) [ready "two words"]
			assert equal (open --raw runner.txt) ready
			rm observed.json runner.txt
		}
		assert error { cmd-module "mise:incomplete" }
	}
	rm -r $work
}
