#!/usr/bin/env nu

def get-credential-helper [] {
    let os = (uname | get kernel-name)
    # Check if running in WSL
    let is_wsl = (uname | get kernel-release | str contains "WSL")
    if $is_wsl {
        # We're on WSL, use the Windows credential helper
        "docker-credential-wincred.exe"
    } else {
        # Not on WSL, use the appropriate helper for the OS
        match $os {
            'Darwin' => { "docker-credential-osxkeychain" }
            'Windows_NT' => { "docker-credential-wincred.exe" }
            'Linux' => { "docker-credential-secretservice" }
            _ => { error make {msg: $"Unsupported operating system: ($os)"} }
        }
    }
}

def "main credentials" [] { credentials }
export def credentials [] {
	if ("DOCKER_AUTH_CONFIG" in $env) { return $env.DOCKER_AUTH_CONFIG }
	if ("SECRETS_ENV" in $env) {
		let $docker_auth_config = $env.SECRETS_ENV|rg DOCKER_AUTH_CONFIG| from toml |get "DOCKER_AUTH_CONFIG"
		return $docker_auth_config
	}

	let helper = (get-credential-helper)

	# Helper path (Mac/Windows + Linux dev with secretservice): build a
	# config from the keychain. When the helper binary is missing
	# (typical on GHA Linux runners), fall through to reading
	# config.json directly.
	if (which $helper | is-not-empty) {
		let registries = (do { ^$helper list } | complete
			| if $in.exit_code != 0 {
				error make {msg: $"Failed to list credentials: ($in.stderr)"}
			} else {
				$in.stdout
			}
			| from json
			| transpose key value                  # Convert record to table
			| where key !~ 'token'                # Filter out token entries
			| each {|row|
				let creds = ($row.key | ^$helper get | from json)
				{
					$row.key: {
						auth: ($"($creds.Username):($creds.Secret)" | encode base64)
					}
				}
			}
			| reduce --fold {} {|it, acc| $acc | merge $it})

		return ({auths: $registries} | to json)
	}

	# CI fallback: docker/login-action writes inline base64 auths to
	# ~/.docker/config.json (no credsStore reference). Forward only the
	# auths map: strict DOCKER_AUTH_CONFIG parsers (testcontainers-go
	# dockercfg) reject the extra top-level fields runner CLIs and
	# `depot configure-docker` add (e.g. "aliases"), dropping all
	# registry auth. Sanitizing config.json downstream doesn't stick —
	# the depot action chain rewrites it after consumer-side steps.
	let home = ($env.HOME? | default "/root")
	let config_path = $"($home)/.docker/config.json"
	if ($config_path | path exists) {
		return ({auths: (open $config_path | get --optional auths | default {})} | to json --raw)
	}

	"{}"
}

export def pinned-images [dockerfile: path] {
    open $dockerfile
    | lines
    | where { |line| $line =~ '^FROM ' and $line =~ '@sha256:' }
    | each { |line|
        $line | str replace --regex '^FROM ([^ ]+).*$' '$1'
    }
}

def "main buildx-instance" [builder?: string] { buildx-instance $builder }
# Returns the verbatim content of `~/.docker/buildx/instances/<builder>`
# on the host. Used to ferry the host's docker-container builder into
# bake sandboxes (RUN containers, inner-bake CLIs) so the inner bake
# uses a driver that supports cache-to=type=registry,mode=max — the
# default `docker` driver inside a sandbox can't push registry cache.
#
# Empty string when no builder name is given or the file doesn't
# exist (local dev without a named builder, or first invocation
# before setup-buildx-action runs in CI).
export def buildx-instance [builder?: string] {
	if ($builder | is-empty) { return "" }
	let home = ($env.HOME? | default "/root")
	let path = $"($home)/.docker/buildx/instances/($builder)"
	if ($path | path exists) { open --raw $path } else { "" }
}

def "main buildx-instance-rewritten" [builder?: string, --docker-host: string = ""] { buildx-instance-rewritten $builder --docker-host=$docker_host }
# Returns the host's buildx instance file with every `"Endpoint":"..."`
# rewritten to point at `--docker-host`. Lets the host pre-bake a
# ready-to-place blob: the sandbox just writes it to
# /root/.docker/buildx/instances/<builder> via env-sourced secret, no
# sandbox-side sed. Empty `--docker-host` returns the raw content;
# missing instance file returns empty string. Docker Desktop stores
# named endpoints like `desktop-linux` and Linux CI usually stores
# `unix:///var/run/docker.sock`; neither is reachable from inside a
# bake RUN sandbox, so this rewrite is what makes the inner bake see
# the same builder identity as the host.
export def buildx-instance-rewritten [builder?: string, --docker-host: string = ""] {
	instance-for-sandbox (buildx-instance $builder) $docker_host
}

# A docker-container builder's endpoint is the daemon hosting its container,
# which the sandbox reaches only through the bridge. A remote builder's is
# BuildKit itself, already dialed over the network: pointed at the bridge, its
# gRPC would wait on the Docker API for a handshake that never comes.
export def instance-for-sandbox [raw: string, docker_host: string]: nothing -> string {
	if ($raw | is-empty) { return "" }
	let inst = ($raw | from json)
	if ($docker_host | is-empty) or (($inst | get -o Driver) == "remote") { return $raw }
	let inst = if ("Endpoint" in $inst) { $inst | update Endpoint $docker_host } else { $inst }
	let inst = if ("Nodes" in $inst) {
		$inst | update Nodes ($inst.Nodes | each { |n| if ("Endpoint" in $n) { $n | update Endpoint $docker_host } else { $n } })
	} else { $inst }
	$inst | to json -r
}

# The builder name a sandbox may select. A docker-driver builder (Docker
# Desktop's `desktop-linux`) has no instance file: it is the daemon itself,
# which the bridge already reaches as the sandbox's default builder, while its
# name resolves to nothing there and buildx refuses to run.
export def transported-builder [builder: string, instance: string]: nothing -> string {
	if ($instance | is-empty) { "" } else { $builder }
}

def "main kubeconfig" [] { kubeconfig }
export def kubeconfig [] {
	if (which kubectl | is-not-empty) {
	  kubectl config view --raw -o json
	} else {
		""
	}
}

def "main gateway-ip" [] { gateway-ip }
def "main parse-gateway-ip" [raw: string] { parse-gateway-ip $raw }

# Host-gateway address from a probe container's /etc/hosts, keyed on the
# `gateway.docker.internal` name — never on line position, which carries
# loopback and the container's own address. "" when the name is absent.
export def parse-gateway-ip [raw: string]: nothing -> string {
	let ips = ($raw
		| lines
		| each {|l| $l | split row -r '\s+' | where {|f| $f | is-not-empty} }
		| where {|fields| "gateway.docker.internal" in ($fields | skip 1) }
		| each {|fields| $fields | first })
	if ($ips | is-empty) { "" } else { $ips | first }
}

# A sandbox dialing its own loopback never reaches the host daemon.
export def loopback-addr [ip: string]: nothing -> bool {
	($ip == "::1") or ($ip | str starts-with "127.")
}

# Materialize `ref` in the local daemon via BuildKit (which honours buildkitd's
# registry mirror) so `docker run` never pulls from Docker Hub directly.
def load-image [ref: string, --builder: string = ""]: nothing -> string {
	let parts = ($ref | split row "@sha256:")
	let tag = if ($parts | length) > 1 {
		let sep = if (($parts.0 | split row "/" | last) | str contains ":") { "-" } else { ":" }
		$"($parts.0)($sep)($parts.1 | str substring 0..<12)"
	} else { $ref }
	if ((do { ^docker image inspect $tag } | complete).exit_code != 0) {
		let b = if ($builder | is-empty) { [] } else { ["--builder" $builder] }
		$"FROM ($ref)\n" | ^docker buildx build ...$b --quiet --load -t $tag - | ignore
	}
	$tag
}

# The probe container reads the --add-host mapping docker itself resolved —
# the in-container view of the host gateway. --rm so repeated bridge opens
# don't accumulate exited containers. Fail loud when it can't run: this
# address is what a build RUN dials to reach the host daemon, and a
# plausible-but-wrong one (the bridge IPAM gateway, right only on stock
# topologies) surfaces much later as an unreachable daemon.
export def gateway-ip [--builder: string = ""] {
	let img = (load-image --builder=$builder "busybox:musl@sha256:03db190ed4c1ceb1c55d179a0940e2d71d42130636a780272629735893292223")
	let probe = (do { docker run --rm --pull=never --add-host=gateway.docker.internal:host-gateway $img cat /etc/hosts } | complete)
	if $probe.exit_code != 0 {
		error make {msg: $"docker-bridge: host-gateway probe failed — cannot resolve the in-container host address.\n($probe.stderr | str trim)"}
	}
	let ip = (parse-gateway-ip $probe.stdout)
	if ($ip | is-empty) {
		error make {msg: $"docker-bridge: no gateway.docker.internal entry in the probe's /etc/hosts: ($probe.stdout | to nuon)"}
	}
	# Reject at the probe: downstream this only surfaces inside a build, where
	# a cached RUN can replay green over it.
	if (loopback-addr $ip) {
		error make {msg: $"docker-bridge: host-gateway resolved to ($ip) — a sandbox dialing its own loopback cannot reach the host daemon."}
	}
	$ip
}

# Frontend dimension of the cache scope: df<digest12> (df<tag> for
# digestless refs) when $BUILDKIT_SYNTAX pins an external
# dockerfile frontend, `builtin` otherwise. The frontend generates the
# LLB that chain IDs hash, so pinned and built-in caches must not
# share a namespace.
def frontend-dim []: nothing -> string {
	let syntax = ($env.BUILDKIT_SYNTAX? | default "")
	if ($syntax | is-empty) { return "builtin" }
	let m = ($syntax | parse -r '@sha256:(?P<d>[0-9a-f]{12})')
	if ($m | is-not-empty) {
		$"df($m.0.d)"
	} else {
		let tag = ($syntax | split row "@" | first | split row ":" | last)
		$"df($tag | str replace -ar '[^a-zA-Z0-9._-]' '-')"
	}
}

# CACHE_SCOPE's length ceiling: bayt's #cacheTagSeg budgets per-target segments
# against it, so exceeding it pushes composed tags past Docker's 128-char cap.
export const cache_scope_max = 64

# Bound `s` to `max` UTF-8 bytes, keeping whole codepoints and staying collision-free.
export def bounded-slug [s: string, max: int]: nothing -> string {
	if $max < 0 { error make {msg: $"bounded-slug: max must be non-negative, got ($max)"} }
	if ($s | str length) <= $max { return $s }
	let digest = ($s | hash sha256)
	if $max <= 9 { return ($digest | str substring 0..<$max) }
	let budget = $max - 9
	mut used = 0
	mut head = ""
	for ch in ($s | split chars) {
		let n = ($ch | str length)
		if ($used + $n) > $budget { break }
		$used += $n
		$head += $ch
	}
	$"($head)-($digest | str substring 0..<8)"
}

# Fold a branch name to the OCI tag charset. cache-scope owns the length bound.
def sanitize-branch [branch: string]: nothing -> string {
	let b = ($branch
		| str replace -r '^refs/heads/' ''
		| str replace -ar '[^a-zA-Z0-9._-]' '-')
	if ($b | is-empty) { "main" } else { $b }
}

# The branch-scoped cache namespace and its trunk fallback for a builder
# identified by `engine`. Branches read trunk's cache through the fallback.
export def cache-scope [engine: string, branch: string]: nothing -> record {
	{
		scope: (bounded-slug $"(sanitize-branch $branch)-($engine)" $cache_scope_max)
		fallback: (bounded-slug $"main-($engine)" $cache_scope_max)
	}
}

# Appends `scope=` and `fallback=` lines to `out` (a GITHUB_OUTPUT), not stdout:
# the sayt launcher can print a line of its own first.
def "main depot-cache-scope" [project: string, out: string] {
	let ns = (depot-cache-scope $project)
	$"scope=($ns.scope)\nfallback=($ns.fallback)\n" | save --append $out
}
# The scope of depot project `project`, composed from declared inputs only:
# depot's fleet rolls mid-run, so a probed engine would split one run's bakes
# across cache namespaces.
export def depot-cache-scope [project: string]: nothing -> record {
	cache-scope $"depot-($project)-(frontend-dim)" ($env.BRANCH? | default "main")
}

def "main buildx-fingerprint" [builder?: string] { buildx-fingerprint $builder }
# "bk<version>-<frontend>-<os>-<arch>" identity of a LOCAL buildx
# builder — every dimension feeds chain-ID computation. Pure nushell:
# docker-bridge.nu also runs on native Windows, so no POSIX sh on the host
# path. Probing via `buildx inspect` is sound only for builders the
# repo controls (CI pins the buildkit image digest); depot's fleet
# versions drift mid-rollout, so depot flows get a declared scope from
# depot-cache-scope instead — never probe a remote fleet.
export def buildx-fingerprint [builder?: string] {
	let args = if ($builder | is-empty) { [] } else { [$builder] }
	let info = (^docker buildx inspect --bootstrap ...$args | lines)
	let bk_version = ($info
		| where { |l| $l =~ "(?i)buildkit" and $l =~ "v?[0-9]+\\.[0-9]+" }
		| get 0?
		| default ""
		| parse -r "v?(?P<v>[0-9]+\\.[0-9]+\\.[0-9]+)"
		| get v?
		| first
		| default "unknown")
	let platform = ($info
		| where { |l| $l =~ "Platforms:" }
		| get 0?
		| default ""
		| parse -r "(?P<p>linux/[a-z0-9]+)"
		| get p?
		| first
		| default "linux/amd64"
		| str replace "/" "-")
	$"bk($bk_version)-(frontend-dim)-($platform)"
}

def "main parse-buildx-name" [inspect_output: string] { parse-buildx-name $inspect_output }
# The builder-level `Name:` from `docker buildx inspect` output — the
# FIRST such line; a `Nodes:` section further down repeats `Name:` per
# node, always after the builder's own. Pure + total ("" when absent).
export def parse-buildx-name [inspect_output: string]: nothing -> string {
	$inspect_output
	| lines
	| where { |l| $l | str starts-with "Name:" }
	| get 0?
	| default ""
	| str replace "Name:" ""
	| str trim
}

def "main current-builder" [] { current-builder }
# Consumed as a lookup key into ~/.docker/buildx/instances/<name> — never
# optional metadata (see buildx-instance).
export def current-builder []: nothing -> string {
	let result = (do -i { ^docker buildx inspect --bootstrap } | complete)
	if $result.exit_code != 0 { "" } else { parse-buildx-name $result.stdout }
}

# The HOST_ENV projection: `set -a; . file` text for graphs that env-source it
# as a secret. JSON members are compacted onto one line; single-quote wrapping
# with `'\''` escaping keeps every character literal, single quotes included.
export def to-env-file [rec: record]: nothing -> string {
	let json_keys = ["DOCKER_AUTH_CONFIG" "KUBECONFIG_DATA" "BUILDX_INSTANCE"]
	let lines = ($rec
		| transpose key value
		| where { |r| $r.value | is-not-empty }
		| each { |r|
			let v = if ($r.key in $json_keys) { $r.value | from json | to json -r } else { $r.value }
			let escaped = ($v | str replace -a "'" "'\\''")
			$"($r.key)='($escaped)'"
		})
	($lines | str join "\n") + "\n"
}

# The in-container IP for the host-network socat bridge. Docker Desktop runs the
# daemon inside a Linux VM where socat binds docker0 (172.17.0.1); host-gateway
# points to the macOS host (192.168.65.254) outside the VM where nothing listens.
# When gateway-ip resolves to Docker Desktop's VM gateway (192.168.65.*) or the
# host OS is Darwin, the in-VM bridge is at 172.17.0.1. On native Linux,
# gateway-ip already resolves docker0.
export def resolve-bridge-ip [gateway: string, os: string]: nothing -> string {
	if ($gateway | str starts-with "192.168.65.") or ($os == "Darwin") {
		"172.17.0.1"
	} else {
		$gateway
	}
}

export def bridge-ip [--builder: string = ""]: nothing -> string {
	resolve-bridge-ip (gateway-ip --builder=$builder) (uname | get kernel-name)
}

# Host networking shares the socket table with other sessions. Only PID 1
# in this container owns the listener this session may hand to a bake.
def listener-port [id: string] {
	for _ in 1..30 {
		let probe = (do { ^docker exec $id netstat -lntp } | complete)
		if $probe.exit_code != 0 { error make {msg: ($probe.stderr | str trim)} }
		let sockets = ($probe.stdout | lines | parse -r ':(?<port>[0-9]+)\s+\S+\s+LISTEN\s+1/socat\s*$')
		if ($sockets | is-not-empty) { return ($sockets | first | get port | into int) }
		sleep 100ms
	}
	error make {msg: $"docker bridge ($id) did not start listening"}
}

# Open a docker bridge, collecting only the explicitly requested facilities —
# one boolean flag per capability, no inference (this is the mechanism layer;
# policy lives in the caller). The one implication is `builder ⇒ socat`: the
# transported buildx instance is rewritten to the socat tcp endpoint, so a
# builder without the bridge is dead. `env` is always the complete sandbox ABI,
# unrequested facilities empty, so Bayt's secret + RUN shape stay cache-stable
# across capability sets. Pair with `down`. Not `open`/`close`: a command of
# that name would shadow nushell's `open` in this module.
export def up [
	--auth                  # host registry creds          → DOCKER_AUTH_CONFIG
	--builder: string = ""  # host buildx builder name      → BUILDX_*/CACHE_SCOPE* (implies --socat)
	--socat                 # bridge host docker sock → tcp  → DOCKER_HOST_TCP
	--port: int = 0         # force the tcp listener onto this port; 0 = kernel-assigned
	--kube                  # host kubeconfig               → KUBECONFIG_DATA
	--testcontainers        # testcontainers host override   → TESTCONTAINERS_HOST_OVERRIDE
	--gha                   # forward GHA cache env          → ACTIONS_*
	--frontend              # forward dockerfile frontend    → BUILDKIT_SYNTAX
	--depot                 # forward depot creds (+ DEPOT_DISABLE_OTEL) → DEPOT_*
]: nothing -> record {
	let socat_on = ($socat or ($builder | is-not-empty))
	let caller_tc = if $testcontainers { ($env.TESTCONTAINERS_HOST_OVERRIDE? | default "") } else { "" }
	let gw = if $socat_on or ($testcontainers and ($caller_tc | is-empty)) {
		gateway-ip --builder=$builder
	} else { "" }
	let bridge = if $socat_on {
		# Build containers dial the Docker gateway from their own network namespace.
		let b_ip = (resolve-bridge-ip $gw (uname | get kernel-name))
		let socat_img = (load-image --builder=$builder "alpine/socat:1.8.0.0@sha256:a6be4c0262b339c53ddad723cdd178a1a13271e1137c65e27f90a08c16de02b8")
		# -t: a hijacked exec stream half-closes while its other half still
		# carries buildx's session; socat's 0.5s default would cut it.
		let id = (docker run -d --pull=never -v //var/run/docker.sock:/var/run/docker.sock --network=host $socat_img -d0 -t 86400 $"TCP-LISTEN:($port),bind=($b_ip),fork,backlog=1024,reuseaddr" UNIX-CONNECT:/var/run/docker.sock)
		let bridge_port = try { listener-port $id } catch {|err|
			^docker logs $id | print -e
			^docker rm -f $id | ignore
			error make $err.raw
		}
		{id: $id, docker_host: $"tcp://($b_ip):($bridge_port)"}
	} else {
		{id: "", docker_host: "unix:///var/run/docker.sock"}
	}
	# Caller wins; else the docker gateway — the one address that routes to
	# published ports from every sandbox topology (host-netns builders, where
	# the bridge host may not loop back, and bridged builders, where loopback
	# is wrong). Mirrors the runtime services' extra_hosts: host-gateway.
	let tc_host = if $testcontainers {
		if ($caller_tc | is-not-empty) { $caller_tc } else { $gw }
	} else { "" }
	# kind's kubeconfig points the API server at 127.0.0.1; from inside the
	# sandbox that must resolve to the testcontainers host when one is set.
	let kube_data = if $kube { kubeconfig } else { "" }
	let kube_data = if ($tc_host | is-not-empty) { $kube_data | str replace -a "127.0.0.1" $tc_host } else { $kube_data }
	let bx = if ($builder | is-not-empty) {
		let ns = (cache-scope (buildx-fingerprint $builder) ($env.BRANCH? | default "main"))
		let instance = (buildx-instance-rewritten $builder --docker-host $bridge.docker_host)
		{
			builder: (transported-builder $builder $instance)
			instance: $instance
			scope: $ns.scope
			fallback: $ns.fallback
		}
	} else {
		{builder: "", instance: "", scope: "", fallback: ""}
	}
	{
		env: {
			DOCKER_HOST_TCP: (if $socat_on { $bridge.docker_host } else { "" })
			DOCKER_AUTH_CONFIG: (if $auth { credentials } else { "" })
			BUILDX_BUILDER: $bx.builder
			BUILDX_INSTANCE: $bx.instance
			CACHE_SCOPE: $bx.scope
			CACHE_SCOPE_FALLBACK: $bx.fallback
			KUBECONFIG_DATA: $kube_data
			TESTCONTAINERS_HOST_OVERRIDE: $tc_host
			ACTIONS_RESULTS_URL: (if $gha { $env.ACTIONS_RESULTS_URL? | default "" } else { "" })
			ACTIONS_RUNTIME_TOKEN: (if $gha { $env.ACTIONS_RUNTIME_TOKEN? | default "" } else { "" })
			DEPOT_TOKEN: (if $depot { $env.DEPOT_TOKEN? | default "" } else { "" })
			DEPOT_PROJECT_ID: (if $depot { $env.DEPOT_PROJECT_ID? | default "" } else { "" })
			DEPOT_ORG_ID: (if $depot { $env.DEPOT_ORG_ID? | default "" } else { "" })
			# DEPOT_DISABLE_OTEL is depot's own switch for the buildx/depot OTEL
			# clash (docker/setup-buildx-action#356) — no OTEL_* unsetting by hand.
			DEPOT_DISABLE_OTEL: (if $depot { "1" } else { "" })
			BUILDKIT_SYNTAX: (if $frontend { $env.BUILDKIT_SYNTAX? | default "" } else { "" })
		}
		socat_container_id: $bridge.id
	}
}

# Close a bridge opened by `up`. The ownership token stays out of the
# sandbox environment, so callers never need to parse a dotenv payload.
# Null-tolerant: plain compose-mode integrate opens no bridge and passes null.
export def down [session: any = null] {
	if $session == null { return }
	let id = ($session.socat_container_id? | default "")
	if ($id | is-not-empty) {
		do { docker rm -f $id } | complete | ignore
	}
}

def "main env-file" [--socat, --builder: string = ""] { env-file --socat=$socat --builder=$builder }
# Legacy env-file blob for `set -a; . file` consumers. Thin wrapper over `up`: it
# leaves the socat bridge open (the caller tears it down via the trailing
# SOCAT_CONTAINER_ID). gha/frontend auto-forward from host env.
export def env-file [--socat, --builder: string = ""] {
	let want_gha = (("ACTIONS_RESULTS_URL" in $env) and ("ACTIONS_RUNTIME_TOKEN" in $env))
	let want_frontend = ($env.BUILDKIT_SYNTAX? | default "" | is-not-empty)
	let session = (up --socat=$socat --auth --kube --builder=$builder --gha=$want_gha --frontend=$want_frontend)
	let socat_line = if ($session.socat_container_id | is-empty) { "" } else { $"SOCAT_CONTAINER_ID='($session.socat_container_id)'\n" }
	(to-env-file $session.env) + $socat_line
}

def main [] { }
