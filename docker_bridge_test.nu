use std/assert
use docker-bridge.nu [parse-gateway-ip, loopback-addr, resolve-bridge-ip, parse-buildx-name, bounded-slug, cache-scope, cache_scope_max, transported-builder, instance-for-sandbox, to-env-file]
use tools.nu [is-secret-key]

# Verbatim /etc/hosts from the probe container (see gateway-ip). The shape is
# the point: the gateway entry is neither first nor last, `127.0.0.1 localhost`
# leads, and the container's own address trails — so position cannot identify it.
const HOSTS = "127.0.0.1\tlocalhost
::1\tlocalhost ip6-localhost ip6-loopback
fe00::\tip6-localnet
ff00::\tip6-mcastprefix
ff02::1\tip6-allnodes
ff02::2\tip6-allrouters
192.168.65.254\tgateway.docker.internal
172.17.0.4\t79fc6cc22d80
"

def test_gateway_ip_is_read_by_name_not_position [] {
	assert equal (parse-gateway-ip $HOSTS) "192.168.65.254"
}

# Linux differs from the fixture only in the address (docker0 172.17.0.1).
def test_gateway_ip_linux_bridge [] {
	assert equal (parse-gateway-ip ($HOSTS | str replace "192.168.65.254" "172.17.0.1")) "172.17.0.1"
}

# Leading `127.0.0.1 localhost` must never be read as the gateway: loopback
# reaches nothing from a build RUN.
def test_gateway_ip_never_returns_the_localhost_line [] {
	assert equal (parse-gateway-ip ($HOSTS | lines | where {|l| not ($l | str contains "gateway.docker.internal")} | str join "\n")) ""
}

def test_gateway_ip_empty [] {
	assert equal (parse-gateway-ip "") ""
}

# A hostname merely containing the name is not the name.
def test_gateway_ip_requires_an_exact_name_match [] {
	assert equal (parse-gateway-ip "10.0.0.1\tnot-gateway.docker.internal.example\n") ""
}

# Ragged whitespace must not shift the fields, and nothing-to-find must be ""
# rather than an error.
def test_gateway_ip_tolerates_ragged_whitespace [] {
	assert equal (parse-gateway-ip "   192.168.65.254 \t gateway.docker.internal   \n") "192.168.65.254"
}

def test_gateway_ip_whitespace_only [] {
	assert equal (parse-gateway-ip "  \n \n") ""
}

# A CR-mangled checkout must not turn the hostname into `…internal\r` and miss.
def test_gateway_ip_survives_crlf [] {
	assert equal (parse-gateway-ip "127.0.0.1\tlocalhost\r\n192.168.65.254\tgateway.docker.internal\r\n") "192.168.65.254"
}

# Docker writes one entry per --add-host; take the first deterministically
# rather than depending on iteration order.
def test_gateway_ip_multiple_entries_takes_the_first [] {
	assert equal (parse-gateway-ip "192.168.65.254\tgateway.docker.internal\n10.0.0.9\tgateway.docker.internal\n") "192.168.65.254"
}

# One address, several names — the compose graph maps host.docker.internal to
# the same host-gateway, so the name may share a line with aliases.
def test_gateway_ip_matches_an_aliased_name [] {
	assert equal (parse-gateway-ip "192.168.65.254\thost.docker.internal gateway.docker.internal\n") "192.168.65.254"
}

def test_loopback_addr [] {
	assert equal (loopback-addr "127.0.0.1") true
	assert equal (loopback-addr "127.0.1.1") true
	assert equal (loopback-addr "::1") true
	assert equal (loopback-addr "172.17.0.1") false
	assert equal (loopback-addr "192.168.65.254") false
}

def test_resolve_bridge_ip [] {
	# Darwin host: always routes to in-VM bridge docker0
	assert equal (resolve-bridge-ip "192.168.65.254" "Darwin") "172.17.0.1"
	# Linux container on Docker Desktop: gateway resolves to macOS host, bridge is in VM
	assert equal (resolve-bridge-ip "192.168.65.254" "Linux") "172.17.0.1"
	# Native Linux runner: gateway is docker0 bridge
	assert equal (resolve-bridge-ip "172.17.0.1" "Linux") "172.17.0.1"
	# Custom Linux network gateway: preserves resolved gateway
	assert equal (resolve-bridge-ip "10.0.0.1" "Linux") "10.0.0.1"
}

# Fixture: real `docker buildx inspect` output (single-node docker driver).
def test_buildx_name_single_node [] {
	assert equal (parse-buildx-name "Name:          desktop-linux\nDriver:        docker\nLast Activity: 2026-07-30 20:29:35 +0000 UTC\n\nNodes:\nName:             desktop-linux\nEndpoint:         desktop-linux\nStatus:           running\n") "desktop-linux"
}

# The builder's own Name: line must win over a differently-named node's —
# proves the selection picks the first match, not just any match.
def test_buildx_name_multi_node_distinct_names [] {
	assert equal (parse-buildx-name "Name:   mybuilder\nDriver: docker-container\n\nNodes:\nName:      mybuilder0\nEndpoint:  unix:///var/run/docker.sock\n\nName:      mybuilder1\nEndpoint:  ssh://otherhost\n") "mybuilder"
}

def test_buildx_name_missing [] {
	assert equal (parse-buildx-name "Driver: docker\n") ""
}

def test_buildx_name_empty [] {
	assert equal (parse-buildx-name "") ""
}

# vrun echoes an `export KEY=value` diagnostic preamble, and secret values
# must be redacted so the HOST_ENV projection (DOCKER_AUTH_CONFIG registry
# creds, KUBECONFIG_DATA client keys, depot tokens) never reaches CI logs.
# is-secret-key is the redaction predicate driving that.
# A docker-driver host builder reached the sandbox by name with no instance
# behind it, and the inner bake died on `no builder "desktop-linux" found`.
def test_a_builder_travels_only_with_its_instance [] {
	assert equal (transported-builder "desktop-linux" "") ""
	assert equal (transported-builder "ci" '{"Name":"ci"}') "ci"
}

def test_a_daemon_hosted_builder_is_reached_through_the_bridge [] {
	let raw = '{"Name":"b","Driver":"docker-container","Nodes":[{"Name":"b0","Endpoint":"unix:///var/run/docker.sock"}],"Dynamic":false}'
	assert equal (instance-for-sandbox $raw "tcp://10.0.0.1:2375" | from json | get Nodes.0.Endpoint) "tcp://10.0.0.1:2375"
	# Pretty-printed JSON and `$` in docker_host must not fail regex matching or expand capture groups.
	let pretty = "{\n  \"Name\": \"b\",\n  \"Driver\": \"docker-container\",\n  \"Nodes\": [{\n    \"Name\": \"b0\",\n    \"Endpoint\": \"unix:///var/run/docker.sock\"\n  }]\n}"
	assert equal (instance-for-sandbox $pretty "ssh://u$1@10.0.0.1" | from json | get Nodes.0.Endpoint) "ssh://u$1@10.0.0.1"
}

# Regression: pointed at the bridge, a nested bake on the ARC fleet's shared
# BuildKit waited for a gRPC handshake from dockerd until its deadline.
def test_a_remote_builder_keeps_its_endpoint [] {
	let raw = '{"Name":"b","Driver":"remote","Nodes":[{"Name":"b0","Endpoint":"tcp://buildkitd.buildkit.svc.cluster.local:1234"}],"Dynamic":false}'
	assert equal (instance-for-sandbox $raw "tcp://10.0.0.1:2375") $raw
}

def test_no_instance_is_no_instance [] {
	assert equal (instance-for-sandbox "" "tcp://10.0.0.1:2375") ""
}

def test_is_secret_key [] {
	# The projection carriers + common credential name patterns → redacted.
	for k in ["HOST_ENV" "DOCKER_AUTH_CONFIG" "KUBECONFIG_DATA" "DEPOT_TOKEN" "ACTIONS_RUNTIME_TOKEN" "MY_SECRET" "REGISTRY_PASSWORD" "GH_AUTH_TOKEN"] {
		assert (is-secret-key $k) $"($k) must be treated as secret"
	}
	# Ordinary build/config vars → shown verbatim.
	for k in ["COMPOSE_BAKE" "BUILDX_INSTANCE" "CACHE_SCOPE" "DOCKER_HOST" "SAYT_PLATFORM" "PATH"] {
		assert (not (is-secret-key $k)) $"($k) must NOT be redacted"
	}
}

# CACHE_SCOPE's length ceiling is a contract, not a convention: bayt splits the
# remaining 62 chars between the project scope and the per-target segment
# assuming it holds. Every scope must honour it for any input, whether the
# engine is probed from a local builder or declared by the sayt/depot action.
const pathological_branches = [
	"main"
	"refs/heads/feat/short"
	"refs/heads/feat/a-quite-long-feature-branch-name-that-keeps-going-and-going"
	"feat/wild~^:?*[]chars"
	""
]
const pathological_engines = [
	"bk0.30.0-builtin-linux-amd64"
	"bk0.30.0-df1.24.0-labs-experimental-variant-linux-amd64"
	"depot-f5k5087x1b-df87999aa3d42b"
]

def test_bounded_slug_is_identity_when_it_fits [] {
	assert equal (bounded-slug "short" 64) "short"
	assert equal (bounded-slug ("x" | fill -c "x" -w 64) 64) ("x" | fill -c "x" -w 64)
}

def test_bounded_slug_caps_exactly_and_is_stable [] {
	let long = ("y" | fill -c "y" -w 200)
	assert equal (bounded-slug $long 64 | str length) 64
	assert equal (bounded-slug $long 64) (bounded-slug $long 64)
	# Distinct inputs sharing a prefix must not collide.
	assert ((bounded-slug $"($long)a" 64) != (bounded-slug $"($long)b" 64))
}

# `$max <= 9` previously indexed `0..($max - 10)` (negative wrap-around in nu),
# and byte-indexed `str substring` sliced mid-codepoint into 3-byte U+FFFD over cap.
def test_bounded_slug_handles_tiny_bounds_and_multibyte_utf8 [] {
	assert error { bounded-slug "abc" (-1) }
	for m in 0..12 {
		let out = (bounded-slug "abcdefghijklmnop" $m)
		assert (($out | str length) <= $m) $"max=($m) exceeded: ($out)"
	}
	for s in [(1..40 | each { "é" } | str join "") (1..20 | each { "🎉" } | str join "") "a🎉béc🎉d🎉e🎉f"] {
		for m in [0 5 9 10 11 12 15 64] {
			let out = (bounded-slug $s $m)
			assert (($out | str length) <= $m) $"utf8 max=($m) exceeded: ($out)"
			assert not ($out | str contains (char -u fffd)) $"utf8 sliced mid-codepoint at max=($m): ($out)"
		}
	}
}

# JSON values (e.g. kubeconfig cluster/user names) and plain env vars can carry
# `'`; unescaped single-quote wrapping broke POSIX `. /run/secrets/host.env`.
def test_to_env_file_escapes_single_quotes_for_posix_sh [] {
	let kube = ({clusters: [{name: "dev's-cluster"}]} | to json)
	let env_blob = (to-env-file {KUBECONFIG_DATA: $kube, NOTE: "it's $HOME `ok`", EMPTY: ""})
	assert not ($env_blob | str contains "EMPTY=")
	assert ($env_blob | str contains "'\\''") $env_blob
	if $nu.os-info.name != "windows" {
		let env_file = (mktemp)
		$env_blob | save -f $env_file
		let sourced = (^/bin/sh -c '. "$1"; printf "%s\n%s\n" "$KUBECONFIG_DATA" "$NOTE"' sh $env_file | lines)
		rm -f $env_file
		assert equal ($sourced.0 | from json | get clusters.0.name) "dev's-cluster"
		assert equal $sourced.1 "it's $HOME `ok`"
	}
}

def test_cache_scope_respects_the_ceiling [] {
	for branch in $pathological_branches {
		for engine in $pathological_engines {
			let ns = (cache-scope $engine $branch)
			assert (($ns.scope | str length) <= $cache_scope_max) $"scope over cap: ($ns.scope)"
			assert (($ns.fallback | str length) <= $cache_scope_max) $"fallback over cap: ($ns.fallback)"
		}
	}
}

# `main` must scope to exactly its own fallback, or trunk writes a cache no
# branch can read back.
def test_trunk_scope_equals_its_fallback [] {
	for engine in $pathological_engines {
		let ns = (cache-scope $engine "refs/heads/main")
		assert equal $ns.scope $ns.fallback
	}
}


def main [] {
	test_gateway_ip_is_read_by_name_not_position
	test_gateway_ip_linux_bridge
	test_gateway_ip_never_returns_the_localhost_line
	test_gateway_ip_empty
	test_gateway_ip_requires_an_exact_name_match
	test_gateway_ip_tolerates_ragged_whitespace
	test_gateway_ip_whitespace_only
	test_gateway_ip_survives_crlf
	test_gateway_ip_multiple_entries_takes_the_first
	test_gateway_ip_matches_an_aliased_name
	test_loopback_addr
	test_resolve_bridge_ip
	test_buildx_name_single_node
	test_buildx_name_multi_node_distinct_names
	test_buildx_name_missing
	test_buildx_name_empty
	test_a_builder_travels_only_with_its_instance
	test_a_daemon_hosted_builder_is_reached_through_the_bridge
	test_a_remote_builder_keeps_its_endpoint
	test_no_instance_is_no_instance
	test_is_secret_key
	test_bounded_slug_is_identity_when_it_fits
	test_bounded_slug_caps_exactly_and_is_stable
	test_bounded_slug_handles_tiny_bounds_and_multibyte_utf8
	test_to_env_file_escapes_single_quotes_for_posix_sh
	test_cache_scope_respects_the_ceiling
	test_trunk_scope_equals_its_fallback

	print "docker_bridge_test: all passed"
}
