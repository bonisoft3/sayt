use tools.nu [mise-bin qemu-lima]

export def environment [work, stage, home, cache, bin, tmp] {
	[$"HOME=($home)" $"XDG_CACHE_HOME=($cache)" $"TMPDIR=($tmp)" LANG=C.UTF-8
	 $"SAYT_WORKSPACE=($work)" $"SAYT_OUTPUT=($stage)" $"SAYT_MISE_BIN=($bin)/mise"
	 $"MISE_TRUSTED_CONFIG_PATHS=($work)" $"PATH=($bin):($home)/.local/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/lazybox/bin"]
}

export def execute [prefix, extra, cmd] {
	let script = '
cd "$SAYT_WORKSPACE"
while [ "$1" != -- ]; do
    IFS= read -r line
    value=$(printf %s "$line" | base64 -d && printf .)
    export "$1=${value%.}"
    shift
done
shift
status=0
"$@" || status=$?
printf "%s" "$status" > "$TMPDIR/sayt-status"
'
	let payload = $extra | values | each {|v| ($v | encode base64) + (char nl) } | str join
	$payload | ^($prefix | first) ...($prefix | skip 1) /bin/sh -ec $script sandbox ...($extra | columns) -- ...$cmd
}

const dockerfile = '
FROM debian:13.7-slim@sha256:a72b4433de1cf7d6bae0c4cee74d0547f58601a643b3375f070c51600d63b6b2
COPY --from=bonitao/lazybox:0.8.7@sha256:8d791aa3c9b6ee912aac18af698703a899dc007d677fa193489959c55c592bf4 /lazybox/ /opt/lazybox/
RUN apt-get update && apt-get install -y --no-install-recommends git=1:2.47.3-0+deb13u1 libatomic1=14.2.0-19 curl=8.14.1-2+deb13u7 ca-certificates=20250419+deb13u1 nftables=1.1.3-1 procps=2:4.0.4-9 && rm -rf /var/lib/apt/lists/*
'

const hashes = {
	arm64: "fe04b14637dc1347f1dea57281bbf926470e51dce4d01c78005b0171527d9d01"
	amd64: "69e7aef59cce995cfa96bed8f0b5ae3525d152fcf81a6ade41e01d9ed6dae5d1"
}

def asset [cache, url, digest] {
	let path = $cache | path join $digest
	if not ($path | path exists) {
		let tmp = mktemp -d -p $cache
		try {
			let file = $tmp | path join download
			^curl -qfsSL $url -o $file
			if (open -r $file | hash sha256) != $digest { error make {msg: $"checksum mismatch: ($url)"} }
			mv -f $file $path
		} finally { rm -r $tmp }
	} else if (open -r $path | hash sha256) != $digest { error make {msg: $"bad cached tool: ($path)"} }
	$path
}

const engine = path self | path dirname

def bootstrap [spec, arch: string] {
	let cache = $spec.cache | path join sandbox-tools
	let bin = $spec.run | path join bin
	let modules = $spec.run | path join sayt
	mkdir $cache $bin $modules
	let slug = if $arch == arm64 { "arm64" } else { "x64" }
	let version = "v2026.12.15"
	let url = $"https://github.com/jdx/mise/releases/download/($version)/mise-($version)-linux-($slug)-musl"
	cp (asset $cache $url ($hashes | get $arch)) ($bin | path join mise)
	let tool = open ($engine | path join nu.toml) | get platforms | get $"linux-($arch)"
	let archive = asset $cache $tool.url ($tool.checksum | str replace "sha256:" "")
	let member = ^tar -tf $archive | lines | where { $in | str ends-with "/nu" } | first
	^tar -xf $archive -C $bin --strip-components=1 $member

	for file in (ls -a $engine | where type == file | get name) {
		if ($file | path basename) in [VERSION mise.lock saytw sayt.sh] or ($file | path parse | get extension) in [nu toml cue] {
			cp $file $modules
		}
	}
}

# Mise cannot confine an archive extractor on Windows. Keep the guest in
# charge of bytes only; create regular files under the empty stage ourselves.
export def windows-output [stage: string, shell: list] {
	let exe = $shell | first
	let prefix = $shell | skip 1
	let manifest = ^$exe ...$prefix find /output -mindepth 1 -printf '%y%P\0' | decode utf-8
	for item in ($manifest | split row (char nul) | where $it != "") {
		let kind = $item | str substring 0..<1
		let rel = $item | str substring 1..
		let parts = $rel | split row "/"
		if $kind not-in [d f] or ($parts | any {|p|
			($p | is-empty) or $p =~ '[\x00-\x1f\\:*?"<>|]|[. ]$' or $p =~ '(?i)^(con|prn|aux|nul|com[0-9¹²³]|lpt[0-9¹²³]) *(?:\.|$)'
		}) { error make {msg: $"unsafe Windows output: ($rel)"} }
		let file = [$stage ...$parts] | path join
		if ($file | path exists) { error make {msg: $"duplicate Windows output: ($rel)"} }
		if $kind == d {
			mkdir $file
		} else {
			^$exe ...$prefix cat $"/output/($rel)" out> $file
		}
	}
}

def guest [spec, shell] {
	let exe = $shell | first
	let prefix = $shell | skip 1
	let arch = ^$exe ...$prefix uname -m | str trim
	bootstrap $spec ({aarch64: arm64, x86_64: amd64} | get $arch)
	^$exe ...$prefix mkdir -p /workspace /output /storage/home /storage/cache
	# Staging the entire stream keeps a failed sender from launching a partial tree.
	for pair in [[$spec.source /workspace] [$spec.run /opt]] {
		let files = if $pair.1 == "/opt" { [bin sayt] } else { ["."] }
		let stream = $spec.run | path join send.tar
		let flags = if $nu.os-info.name == macos { [--no-xattrs --no-mac-metadata] } else { [] }
		^tar ...$flags -C $pair.0 -cf $stream ...$files
		open -r $stream | ^$exe ...$prefix tar -C $pair.1 --no-same-owner -xf -
		rm $stream
	}
	^$exe ...$prefix chmod 755 /opt/bin/mise /opt/bin/nu
	let vars = environment /workspace /output /storage/home /storage/cache /opt/bin /tmp
	let cmd = if $spec.verb { [nu -n /opt/sayt/sayt.nu] ++ $spec.argv } else { $spec.argv }
	let locks = if $exe == docker { volume-locks $spec } else { [] }
	execute [...$shell ...$locks env -i ...$vars] $spec.extra $cmd
	let result = ^$exe ...$prefix cat /tmp/sayt-status | into int
	if $nu.os-info.name == windows {
		windows-output $spec.stage $shell
		return $result
	}
	let archive = $spec.run | path join result.tar
	^$exe ...$prefix tar --hard-dereference -C /output -cf - . out> $archive
	let mise = mise-bin
	with-env {MISE_NO_CONFIG: "1"} {
		^$mise x --allow-read $spec.run --allow-write $spec.stage --deny-net -- tar -C $spec.stage --no-same-owner --no-same-permissions -xf $archive
	}
	$result
}

# Lock directory inodes on the daemon. No stale host-side lock survives a stopped container.
def volume-locks [spec] {
	$spec.stores | columns | each {|role| [flock -n -o -E 75 $"/storage/($role)"] } | flatten
}

# Only this short-lived helper can administer the network namespace. It
# finishes before any client input, executable or credential is staged.
const prepare = '
for dir in /workspace /output /storage/home /storage/cache; do
    if [ "$(stat -c %u "$dir")" = 0 ]; then
        chown -hRP 10001:10001 "$dir"
    fi
done
nft -f - <<RULES
table inet sayt {
    chain input {
        type filter hook input priority filter; policy drop;
        iifname "lo" accept
        ct state established,related accept
    }
    chain output {
        type filter hook output priority filter; policy drop;
        oifname "lo" ip daddr 127.0.0.1 accept
        oifname "lo" ip6 daddr ::1 accept
        ip daddr { 0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.0.0.0/24, 192.0.2.0/24, 192.88.99.0/24, 192.168.0.0/16, 198.18.0.0/15, 198.51.100.0/24, 203.0.113.0/24, 224.0.0.0/3 } reject
        ip6 daddr { 2001::/23, 2001:db8::/32, 2002::/16 } reject
        ip6 daddr 2000::/3 accept
        meta nfproto ipv4 accept
    }
}
RULES
while read -r key addr rest; do
    [ "$key" = nameserver ] || continue
    case "$addr" in *:*) family=ip6 ;; *) family=ip ;; esac
    nft insert rule inet sayt output "$family" daddr "$addr" meta l4proto "{ tcp, udp }" th dport 53 accept
done < /etc/resolv.conf
'

def docker [spec, name] {
	let image = $dockerfile | ^docker build -q - | str trim
	# Older clients hold only a host-side lock and may still own root-written data.
	for volume in ($spec.stores | values) {
		let owners = ^docker ps -q --filter $"volume=($volume)" | str trim
		if ($owners | is-not-empty) { error make {msg: $"Docker volume ($volume) is in use by ($owners). Stop its sandbox before restarting."} }
	}
	let mounts = [home cache] | each {|role|
		let volume = $spec.stores | get -o $role
		let source = if $volume == null { "" } else { $"src=($volume)," }
		[--mount $"type=volume,($source)dst=/storage/($role),volume-nocopy"]
	} | flatten
	let limits = [--read-only --cap-drop ALL --security-opt no-new-privileges --pids-limit 512 --memory 4g --cpu-shares 512]
	let tmp = "rw,nosuid,nodev,uid=10001,gid=10001,mode=0700"
	^docker run -d --rm --name $name --network bridge --init ...$limits --user 10001:10001 ...$mounts -v /workspace -v /output --tmpfs $"/tmp:($tmp),size=512m" --tmpfs $"/opt/bin:($tmp),exec" --tmpfs $"/opt/sayt:($tmp),exec" $image sleep infinity | ignore
	try {
		let locks = volume-locks $spec
		^docker run --rm ...$limits --network $"container:($name)" --volumes-from $name --cap-add NET_ADMIN --cap-add CHOWN --cap-add DAC_OVERRIDE $image ...$locks sh -ec $prepare
		guest $spec [docker exec -i $name]
	} finally { ^docker rm -fv $name | ignore }
}

const disks = {
	arm64: "d9edec26f04bb196caa6d49e351be5b2b1e34db01cfb954b4a70da605b4c64e2128b7520c8ca25e226da2c504ca56c35df186c3ee62368aa62b5a615c283135c"
	amd64: "95353a3ba8480eb3560ccbb6cff82738d9d0fb066cc30fff9ce8d6978468f8cb82d5b935b8f150d3f481f33dba62be6b2236e7a79111e33569762269867a2e42"
}

def qemu [spec, name] {
	let lima = qemu-lima
	let known = ^$lima disk list --json | lines | each { from json | get name }
	let volumes = $spec.stores | transpose role volume
	for v in $volumes {
		if $v.volume not-in $known {
			mkdir ($spec.data | path join initializing)
			touch ($spec.data | path join initializing $v.volume)
			^$lima disk create $v.volume --size 32GiB
		}
	}
	let version = "20261217-2695"
	let images = $disks | transpose slug digest | each {|d|
		{location: $"https://cloud.debian.org/images/cloud/trixie/($version)/debian-13-genericcloud-($d.slug)-($version).qcow2"
		 arch: ({arm64: aarch64, amd64: x86_64} | get $d.slug), digest: $"sha512:($d.digest)"}
	}
	{vmType: qemu, plain: true, mounts: [], images: $images, ssh: {forwardAgent: false, loadDotSSHPubKeys: false}, additionalDisks: ($spec.stores | values)} | to json -r | ^$lima create -y --name $name -
	try {
		^$lima start -y $name
		let prefix = [shell --workdir=/ $name -- sudo -n]
		# In plain mode Lima exposes no disk serials. Check the entire data disk
		# set before using attachment order for first-time initialization.
		let devices = ^$lima ...$prefix lsblk -bdnpo NAME,SIZE,TYPE | lines
			| parse -r '^(?<name>/dev/vd[a-z]+)\s+34359738368\s+disk\s*$' | get -o name | default [] | sort
		if ($devices | length) != ($volumes | length) { error make {msg: "unexpected QEMU data disk layout"} }
		for row in ($volumes | enumerate) {
			let v = $row.item
			let dev = $devices | get $row.index
			let label = $v.volume | hash sha256 | str substring 0..<16
			let pending = $spec.data | path join initializing $v.volume
			if ($pending | path exists) {
				# A failed first boot can leave a blank disk. Never reformat a signature.
				^$lima ...$prefix sh -ec 'blkid -p "$1" >/dev/null || { test "$?" -eq 2 && mkfs.ext4 -q -L "$2" "$1"; }' init $dev $label
			}
			let mount = $"/storage/($v.role)"
			^$lima ...$prefix mkdir -p $mount
			^$lima ...$prefix mount -L $label $mount
			if ($pending | path exists) { rm $pending }
		}
		try { guest $spec [$lima ...$prefix] } finally { ^$lima stop $name; null }
	} finally { ^$lima delete -f $name; null }
}

export def main [backend, spec] {
	let name = "sayt-" + (random chars --length 12 | str lowercase)
	if $backend == docker { docker $spec $name } else { qemu $spec $name }
}
