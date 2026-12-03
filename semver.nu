#!/usr/bin/env nu
use tools.nu [run-git-cliff]

const _self_dir = (path self | path dirname)

# Returns { root, rel, prefix } for monorepo tag detection.
# prefix is "" at repo root, "services/tracker/" in a subdirectory.
export def monorepo-context []: nothing -> record {
	# git answers in forward slashes, matching how tags are named, and agrees
	# with itself where $env.PWD and the toplevel disagree on spelling —
	# separator direction and 8.3 short names on Windows. Empty at the root.
	let root = (git rev-parse --show-toplevel | str trim)
	let rel = (git rev-parse --show-prefix | str trim | str trim -r -c '/')
	{ root: $root, rel: $rel, prefix: (if ($rel | is-not-empty) { $"($rel)/" } else { "" }) }
}

const semver_core_re = '(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)(?:-(?:0|[1-9][0-9]*|[0-9]*[a-zA-Z-][0-9a-zA-Z-]*)(?:\.(?:0|[1-9][0-9]*|[0-9]*[a-zA-Z-][0-9a-zA-Z-]*))*)?(?:\+[0-9a-zA-Z-]+(?:\.[0-9a-zA-Z-]+)*)?'

export def tag-pattern [prefix: string]: nothing -> string {
	let rx_prefix = ($prefix | str replace -a -r '([.\\+*?\[\]^$(){}|])' '\$1')
	'^' + $rx_prefix + 'v' + $semver_core_re + '$'
}

def strip-prefix [tag: string, prefix: string]: nothing -> string {
	$tag | str substring ($prefix | str length)..
}

def is-component-tag [tag: string, prefix: string]: nothing -> bool {
	let bare = (strip-prefix $tag $prefix)
	(not ($bare | str contains "/")) and ($bare =~ ('^v' + $semver_core_re + '$'))
}

# The release tag on HEAD under this component's prefix, or "".
export def tag-on-head []: nothing -> string {
	let ctx = (monorepo-context)
	let tags = (git tag -l $"($ctx.prefix)v[0-9]*" --points-at HEAD | lines | where { |t| ($t | is-not-empty) and (is-component-tag $t $ctx.prefix) })
	if ($tags | is-empty) { "" } else { $tags | first }
}

# Computes the next semver version using git-cliff and conventional commits.
# Returns { tag, plain_version } or null if no version can be determined.
export def compute-version []: nothing -> any {
	let ctx = (monorepo-context)

	let pattern = (tag-pattern $ctx.prefix)
	let existing_tags = (git tag -l $"($ctx.prefix)v*" --sort=-version:refname | lines | where { |t| ($t | is-not-empty) and (is-component-tag $t $ctx.prefix) })

	if ($existing_tags | is-empty) {
		let tag = $"($ctx.prefix)v0.1.0"
		return { tag: $tag, plain_version: "v0.1.0" }
	}

	let cliff_config = if ("cliff.toml" | path exists) {
		"cliff.toml" | path expand
	} else {
		$_self_dir | path join "cliff.toml"
	}

	let cliff_args = [
		"--config" $cliff_config
		"--repository" $ctx.root
		"--tag-pattern" $pattern
		"--bumped-version"
	]

	let result = do { run-git-cliff ...$cliff_args } | complete
	if $result.exit_code != 0 { return null }
	mut version = ($result.stdout | str trim)

	if ($version | str starts-with $ctx.prefix) {
		$version = (strip-prefix $version $ctx.prefix)
	}

	# No conventional commits or same as latest → fall back to patch bump
	let latest = (strip-prefix ($existing_tags | first) $ctx.prefix)
	if ($version | is-empty) or ($version == $latest) {
		let parts = ($latest | parse -r '^v?(?<maj>\d+)\.(?<min>\d+)\.(?<pat>\d+)' | first)
		$version = $"v($parts.maj).($parts.min).((($parts.pat | into int) + 1))"
		print $"No conventional commits found — patch bump to ($version)"
	}

	let tag = $"($ctx.prefix)($version)"
	{ tag: $tag, plain_version: $version }
}

# Wraps a plain version string into { tag, plain_version } with monorepo prefix.
export def wrap-version [plain_version: string]: nothing -> record {
	let ctx = (monorepo-context)
	mut v = ($plain_version | str trim)
	if not ($v | str starts-with "v") { $v = $"v($v)" }
	if ($v | str contains "/") or not ($v =~ ('^v' + $semver_core_re + '$')) {
		error make {msg: $"invalid semver version '($plain_version)' (expected v<major>.<minor>.<patch>)"}
	}
	{ tag: $"($ctx.prefix)($v)", plain_version: $v }
}

# VERSION gate: if VERSION file exists, it must match the computed version.
# Returns true if ok (no file, or matches). Prints error and returns false if mismatched.
export def validate-version [plain_version: string]: nothing -> bool {
	if not ("VERSION" | path exists) { return true }
	let current = (open VERSION | str trim)
	if $current == $plain_version { return true }
	print -e $"VERSION says ($current) but next version is ($plain_version)."
	print -e $"Update VERSION and all references to ($plain_version), then run lint to verify."
	false
}

# Resolves the current and previous version tags for the monorepo subdirectory.
# Strips the directory prefix so callers get plain semver (e.g. "v0.1.0").
# Returns { current, previous } — previous is omitted when only one tag exists.
# At repo root (no prefix), returns empty.
export def resolve-version-tags []: nothing -> record {
	let ctx = (monorepo-context)
	if ($ctx.prefix | is-empty) { return {} }

	let tags = (git tag -l $"($ctx.prefix)v*" --sort=-version:refname | lines | where { |t| ($t | is-not-empty) and (is-component-tag $t $ctx.prefix) })

	if ($tags | is-empty) { return {} }

	mut result = { current: (strip-prefix ($tags | first) $ctx.prefix) }
	if ($tags | length) > 1 {
		$result = ($result | merge { previous: (strip-prefix ($tags | get 1) $ctx.prefix) })
	}
	$result
}
