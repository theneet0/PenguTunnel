#!/usr/bin/env bash
# PenguTunnel v10.0.7 Linux amd64 / menu 10.0.7
BUNDLE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P || echo "/root/pengutunnel")"
OFFLINE_SHA256="edd265f3508ca691765b171d748416cc032797b217fc4babdcb18d53de32bf27"
[[ "$(uname -s)" == "Linux" && "$(uname -m)" == "x86_64" ]] || { echo "Linux amd64 is required." >&2; exit 1; }
command -v sha256sum >/dev/null 2>&1 || { echo "sha256sum is required." >&2; exit 1; }
set -o pipefail

SCRIPT_VERSION="10.0.7"
INSTALL_DIR="/root/pengutunnel"          # core + configs + logs all live here
BIN_PATH="/root/pengutunnel/pengutunnel" # the core binary
SERVICE_DIR="/etc/systemd/system"
if [[ -t 1 ]]; then
  R=$'\e[31m'; G=$'\e[32m'; Y=$'\e[33m'; B=$'\e[36m'; M=$'\e[35m'; W=$'\e[1;37m'; D=$'\e[2m'; N=$'\e[0m'
else R=""; G=""; Y=""; B=""; M=""; W=""; D=""; N=""; fi
ok(){ echo "${G}[ok]${N} $*"; }
warn(){ echo "${Y}[!]${N} $*" >&2; }
err(){ echo "${R}[x]${N} $*" >&2; }
hr(){ echo "${D}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${N}"; }
pause(){ read -rp "$(echo "${D}press enter...${N}")" _; }
ask(){ local p="$1" d="${2:-}" a; if [[ -n "$d" ]]; then read -rp "${B}${p}${N} [${d}]: " a; echo "${a:-$d}"; else read -rp "${B}${p}${N}: " a; echo "$a"; fi; }

ask_req(){ local p="$1" a; while :; do read -rp "${B}${p}${N}: " a; if [[ -n "${a// }" ]]; then echo "$a"; return; fi; echo "${R}[x]${N} this field is required — please enter a value" >&2; done; }
strip_block(){ local f="$1" tmp; tmp="$(mktemp)"; awk -v sec="[$2]" 'BEGIN{skip=0} $0==sec{skip=1;next} skip==1&&/^\[/{skip=0} skip==0{print}' "$f" > "$tmp" && mv "$tmp" "$f"; }
_ipl_block(){ awk '/^\[xui_iplimit\]/{f=1;next} f&&/^\[/{f=0} f{print}' "$1" 2>/dev/null; }
_ipl_enabled(){ _ipl_block "$1" | grep -q 'enabled *= *true'; }
_ipl_field(){ _ipl_block "$1" | sed -n "s/^ *$2 *= *\"\{0,1\}\([^\"]*\)\"\{0,1\} *\$/\1/p" | head -1; }
# [transport] type for a config ("" if unset).
_tr_type(){ sed -n 's/^ *type *= *"\{0,1\}\([A-Za-z0-9_]*\)"\{0,1\}.*/\1/p' "$1" 2>/dev/null | head -1; }
# true when the config is a no-tun L4 forward (tcpfwd and its wrapped tls/ws/wss/xhttp[s]
# variants): its ban sync rides in-band, with no tun device and no public port.
_is_l4(){ case "$(_tr_type "$1")" in tcpfwd|tcpmux|tls|ws|wss|xhttp|xhttps) return 0;; *) return 1;; esac; }
# the peer's IP as the config knows it: ipx dst_ip, else transport remote (port stripped).
# Accept ss endpoints, remote host:port and bare dst_ip literals.
# A bare IPv6 address may end in a decimal hextet. Never strip it.
_peer_host(){
  sed -E -e 's/^\[([^]]+)\](:[0-9]+)?$/\1/' -e 't mapped' \
    -e 's/^([^:]+):[0-9]+$/\1/' -e ':mapped' \
    -e 's/^::[fF]{4}:(([0-9]{1,3}\.){3}[0-9]{1,3})$/\1/'
}
_peer_ip(){ sed -n -e 's/^ *dst_ip *= *"\([^"]*\)".*/\1/p' -e 's/^ *remote *= *"\([^"]*\)".*/\1/p' "$1" 2>/dev/null | head -1 | _peer_host; }
# an IPv6 address, without brackets: hex groups and colons (an IPv4 tail is allowed), two colons at least
is_ipv6(){ [[ ${#1} -le 45 && "$1" == *:*:* && "$1" != *:::* && "$1" =~ ^[0-9A-Fa-f:.]+$ ]]; }
# what was typed for an address, without the brackets some put around an IPv6 address
unbracket(){ local v="$1"; v="${v#[}"; v="${v%]}"; printf '%s' "$v"; }
# host:port as the core reads it: an IPv6 address goes in brackets
hostport(){ if is_ipv6 "$1"; then printf '[%s]:%s' "$1" "$2"; else printf '%s:%s' "$1" "$2"; fi; }
# said once after an IPv6 address was given for the other server
ipv6_note(){
  echo "  ${D}IPv6 between the two servers: the license is still checked for the Iran server's public${N}"
  echo "  ${D}IPv4, so the Iran server must also reach the internet over IPv4. Needs core v6.3.0 or${N}"
  echo "  ${D}newer on BOTH servers.${N}"
  core_at_least v6.3.0 || echo "  ${Y}[!]${N} the core on THIS server is older than v6.3.0 - update it (menu: update core) before using IPv6"
  # a tun tunnel: the IPv6 header is 20 bytes bigger than the IPv4 one
  if [[ "${1:-}" == tun && "${mtu:-1380}" =~ ^[0-9]+$ ]] && (( ${mtu:-1380} > 1420 )); then
    echo "  ${Y}[!]${N} tun MTU ${mtu} is too big over IPv6 (20 bytes less fit: 1420 at most) - type b to go back and lower it"
  fi
}

ask_yn(){
  local p="$1" d="${2:-}" a
  while true; do
    a="$(ask "$p" "$d")"
    case "${a,,}" in
      y|yes) echo "y"; return 0;;
      n|no)  echo "n"; return 0;;
      *) err "invalid answer '${a}' — please enter y or n";;
    esac
  done
}

WIZ_VAL=""; WIZ_BACK=0
wask(){   # $1 prompt  $2 default
  local p="$1" d="${2:-}" a
  if [[ -n "$d" ]]; then read -rp "${B}${p}${N} ${D}(b=back)${N} [${d}]: " a; a="${a:-$d}"
  else read -rp "${B}${p}${N} ${D}(b=back)${N}: " a; fi
  case "$a" in b|B|back|BACK) WIZ_BACK=1; WIZ_VAL=""; return 0;; esac
  WIZ_BACK=0; WIZ_VAL="$a"
}
wask_req(){   # $1 prompt (required; blank re-asks)
  local p="$1" a
  while :; do
    read -rp "${B}${p}${N} ${D}(b=back)${N}: " a
    case "$a" in b|B|back|BACK) WIZ_BACK=1; WIZ_VAL=""; return 0;; esac
    if [[ -n "${a// }" ]]; then WIZ_BACK=0; WIZ_VAL="$a"; return 0; fi
    echo "${R}[x]${N} this field is required — please enter a value (or b = back)" >&2
  done
}
wyn(){   # $1 prompt  $2 default  -> WIZ_VAL = y|n
  local p="$1" d="${2:-}" a
  while :; do
    if [[ -n "$d" ]]; then read -rp "${B}${p}${N} ${D}(b=back)${N} [${d}]: " a; a="${a:-$d}"
    else read -rp "${B}${p}${N} ${D}(b=back)${N}: " a; fi
    case "$a" in y|Y|yes) WIZ_BACK=0; WIZ_VAL="y"; return 0;; n|N|no) WIZ_BACK=0; WIZ_VAL="n"; return 0;; b|B|back|BACK) WIZ_BACK=1; WIZ_VAL=""; return 0;; *) err "please enter y / n / b";; esac
  done
}

detect_cpu_mem(){
  local cpus mem_kb
  cpus="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)"
  mem_kb="$(awk '/^MemTotal:/{print $2}' /proc/meminfo 2>/dev/null)"
  [[ -n "$mem_kb" ]] || mem_kb=$((512*1024))
  echo "$cpus $((mem_kb/1024))"
}

need_root(){ [[ $EUID -eq 0 ]] || { err "run as root"; exit 1; }; }

SYS_IP=""; SYS_IP6=""; SYS_LOC=""; SYS_DC=""; CORE_LATEST=""
core_version(){
  local line bin="${1:-$BIN_PATH}"
  [[ -x "$bin" ]] || return 1
  line="$(timeout 5 "$bin" -version 2>/dev/null)" || return 1
  [[ "$line" =~ ^pengutunnel[[:space:]]+([a-zA-Z0-9._+-]+)$ ]] || return 1
  printf '%s\n' "${BASH_REMATCH[1]}"
}
CORE_VER=""; CORE_VER_KEY="-"; SYS_CORE_PID=""; CORE_FAILED_KEY=""
refresh_core_version(){
  local fingerprint
  if [[ ! -x "$BIN_PATH" ]] || ! fingerprint="$(stat -Lc '%d:%i:%s:%y:%z' "$BIN_PATH" 2>/dev/null)"; then
    CORE_VER=""; CORE_VER_KEY="-"; return 0
  fi
  if [[ "$fingerprint" == "$CORE_VER_KEY" && -n "$CORE_VER" ]]; then return 0; fi
  if [[ "$fingerprint" != "$CORE_VER_KEY" ]]; then CORE_VER=""; fi
  CORE_VER_KEY="$fingerprint"
  if [[ "${1:-}" == banner && -d "$SYS_SESSION" ]]; then
    [[ -z "$SYS_CORE_PID" ]] || return 0
    [[ "$CORE_FAILED_KEY" != "$fingerprint" ]] || return 0
    CORE_VER=""
    (umask 077; refresh_core_version; printf '%s|%s\n' "$CORE_VER_KEY" "$CORE_VER" > "$SYS_SESSION/checked") </dev/null >/dev/null 2>&1 &
    SYS_CORE_PID=$!
    return 0
  fi
  CORE_VER="$(core_version)" || { CORE_VER=""; return 0; }
}
core_at_least(){ refresh_core_version; [[ -n "$CORE_VER" && "$(printf '%s\n%s\n' "$1" "$CORE_VER" | sort -V | head -1)" == "$1" ]]; }

display_value(){
  case "$1" in ""|null) echo "Unavailable" ;; *) printf '%s\n' "$1" ;; esac
}
# Resolve the local source without sending packets. A public address on the
# selected route takes precedence over the address seen by an outbound proxy.
SYS_SESSION=""
SYS_GEO_PID=""; SYS_VERSION_PID=""
route_source(){
  ip -o "-$1" route get "$2" 2>/dev/null | awk '{for(i=1;i<NF;i++) if($i=="src"){print $(i+1);exit}}'
}
collect_sysinfo(){
  local checked version
  if [[ -n "$SYS_CORE_PID" ]] && ! kill -0 "$SYS_CORE_PID" 2>/dev/null; then
    SYS_CORE_PID=""
    if [[ -s "$SYS_SESSION/checked" ]] && IFS='|' read -r checked version < "$SYS_SESSION/checked" && [[ "$checked" == "$CORE_VER_KEY" ]]; then
      if [[ -n "$version" ]]; then CORE_VER="$version"; else CORE_FAILED_KEY="$checked"; fi
    fi
  fi
}
cleanup_sysinfo(){
  [[ -n "$SYS_SESSION" ]] || return 0
  rm -f -- "$SYS_SESSION/public" "$SYS_SESSION/version" "$SYS_SESSION/checked" "$SYS_SESSION/network"
  rmdir -- "$SYS_SESSION" 2>/dev/null || :
}
load_sysinfo(){
  SYS_IP="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<NF;i++) if($i=="src") {print $(i+1);exit}}')"
  SYS_IP6="$(ip -6 -o addr show scope global 2>/dev/null | awk 'NR==1 {split($4,a,"/");print a[1]}')"
  SYS_LOC="local"; SYS_DC="offline"; CORE_LATEST="v10.0.7"
  SYS_SESSION="$(mktemp -d "${TMPDIR:-/tmp}/pengu-info.XXXXXXXX")" || return 0
  trap cleanup_sysinfo EXIT
}

# Measure the visible cells of a menu line, including in a byte-oriented locale.
menu_text(){
  local sgr=$'\e''\[[0-9;]*m'
  plain="${1//═/=}"
  while [[ "$plain" =~ $sgr ]]; do plain="${plain/"${BASH_REMATCH[0]}"/}"; done
}

banner_info(){
  local ci="$CORE_VER" cols="${1:-0}" i plain
  local cver="not installed" state="${R}Not installed${N}"
  if [[ -n "$SYS_CORE_PID" ]]; then
    cver="Checking..."; state="${Y}Checking...${N}"
  elif [[ -e "$BIN_PATH" ]]; then
    cver="unavailable"
    state="${R}Cannot run core. Use menu 6 to reinstall.${N}"
  fi
  if [[ -n "$ci" ]]; then
    cver="$ci"; state="${G}Installed${N}"
    if [[ "$CORE_LATEST" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] && ! core_at_least "$CORE_LATEST"; then
      cver="${ci} ${Y}(update: ${CORE_LATEST})${N}"
      if (( cols > 0 && cols <= 29 + ${#ci} + ${#CORE_LATEST} )); then cver="${ci} ${Y}-> ${CORE_LATEST}${N}"; fi
    fi
  fi

  BANNER_INFO=(
    "  ${G}Core Version:${N}   ${B}${cver}${N}"
    "${Y}═══════════════════════════════════════════${N}"
    "  ${B}IPv4:${N}       ${M}$(display_value "$SYS_IP")${N}"
    "  ${B}IPv6:${N}       ${M}$(display_value "$SYS_IP6")${N}"
    "  ${B}Location:${N}   ${M}$(display_value "${SYS_LOC:-${SYS_GEO_PID:+Loading...}}")${N}"
    "  ${B}Datacenter:${N} ${M}$(display_value "${SYS_DC:-${SYS_GEO_PID:+Loading...}}")${N}"
    "  ${B}pengutunnel Core:${N} $state"
  )
  # Keep changing lines on one row. The fixed IPv6 and separator may wrap.
  if (( cols >= 30 )); then
    for i in 0 2 4 5 6; do
      menu_text "${BANNER_INFO[i]}"
      if (( ${#plain} >= cols )); then BANNER_INFO[i]="${plain:0:cols-4}..."; fi
    done
  fi
}

banner(){
  collect_sysinfo
  refresh_core_version banner
  banner_info "${1:-0}"
  local sep="${Y}═══════════════════════════════════════════${N}"
  BANNER_TAIL=(
    "  ${B}Auto core update:${N} ${2:-$(au_status)}"
    "  ${B}Tunnels:${N} ${W}$(count_tunnels)${N}"
    "$sep"
  )
  clear 2>/dev/null || true
  echo "${B}${W}"
  cat <<'ART'
    ____  ____________                       __
   / __ \/ ____/_  __/_  ______  ____  ___  / /
  / /_/ / / __  / / / / / / __ \/ __ \/ _ \/ /
 / ____/ /_/ / / / / /_/ / / / / / / /  __/ /
/_/    \____/ /_/  \__,_/_/ /_/_/ /_/\___/_/
ART
  echo "${N}"
  echo "  ${G}Script Version:${N} ${B}v${SCRIPT_VERSION}${N}"
  printf '%s\n' "${BANNER_INFO[@]}" "${BANNER_TAIL[@]}"
}

count_tunnels(){ ls "${SERVICE_DIR}"/pengutunnel-*.service 2>/dev/null | wc -l; }
list_ids(){ for f in "${SERVICE_DIR}"/pengutunnel-*.service; do [[ -e "$f" ]] || continue; basename "$f" | sed 's/^pengutunnel-\(.*\)\.service$/\1/'; done; }
conf_of(){ [[ -f "${INSTALL_DIR}/$1.toml" ]] && echo "${INSTALL_DIR}/$1.toml" || echo "${INSTALL_DIR}/$1.yaml"; }
log_of(){ echo "${INSTALL_DIR}/$1.log"; }
svc_of(){ echo "pengutunnel-$1"; }
rm_icmp_rule(){
  local id="$1" tool rules line i failed=0
  local -a args
  for tool in iptables ip6tables; do
    command -v "$tool" >/dev/null 2>&1 || continue
    if ! rules="$("$tool" -w 5 -S OUTPUT 2>/dev/null)"; then
      warn "Could not read $tool OUTPUT rules for $id. Check firewall permissions."
      failed=1
      continue
    fi
    # The core normally removes its own guard on exit. No match is success.
    while IFS= read -r line; do
      [[ "$line" == '-A OUTPUT '* ]] || continue
      [[ " $line " == *" --comment pengutunnel-icmp:$id "* || " $line " == *" --comment \"pengutunnel-icmp:$id\" "* ]] || continue
      # The core creates single-word arguments. Never evaluate firewall text.
      read -r -a args <<< "$line"
      for i in "${!args[@]}"; do
        args[i]="${args[i]%\"}"
        args[i]="${args[i]#\"}"
      done
      if ! "$tool" -w 5 -D "${args[@]:1}" 2>/dev/null; then
        warn "Could not remove an ICMP rule for $id. Check $tool -S OUTPUT."
        failed=1
      fi
    done <<< "$rules"
  done
  return "$failed"
}

view_logs(){
  local id="$1" svc="$2" lf; lf="$(log_of "$id")"
  banner
  echo "${B}live log — ${W}${id}${N}${B}   (press ${W}Ctrl-C${N}${B} to return)${N}"; hr
  if [[ -f "$lf" ]]; then
    trap : INT
    tail -n 100 -F "$lf" 2>/dev/null
    trap - INT
  else
    journalctl -u "$svc" -n 80 --no-pager 2>/dev/null || warn "Could not read the journal. Check the service name and journal permissions."
    pause
  fi
}

install_prereqs(){
  if command -v apt-get >/dev/null 2>&1; then
    local miss=()
    command -v curl >/dev/null 2>&1 || miss+=(curl)
    command -v tar  >/dev/null 2>&1 || miss+=(tar)
    command -v ip   >/dev/null 2>&1 || miss+=(iproute2)
    command -v nft  >/dev/null 2>&1 || miss+=(nftables)
    { dpkg -s ca-certificates >/dev/null 2>&1 || [ -f /etc/ssl/certs/ca-certificates.crt ]; } || miss+=(ca-certificates)
    if [ ${#miss[@]} -eq 0 ]; then echo "prerequisites already present"; return; fi
    echo "installing prerequisites: ${miss[*]}"
    DEBIAN_FRONTEND=noninteractive apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${miss[@]}" >/dev/null
  elif command -v yum >/dev/null 2>&1; then
    local miss=()
    command -v curl >/dev/null 2>&1 || miss+=(curl)
    command -v tar  >/dev/null 2>&1 || miss+=(tar)
    command -v ip   >/dev/null 2>&1 || miss+=(iproute)
    command -v nft  >/dev/null 2>&1 || miss+=(nftables)
    if [ ${#miss[@]} -eq 0 ]; then echo "prerequisites already present"; return; fi
    yum install -y -q "${miss[@]}" >/dev/null
  fi
}


# ensure_nft: the core (5.3.0+) forwards UDP ports in the kernel through nft, and falls
# back to its slower userspace relay without it. Installing the package changes nothing
# else: the nftables service stays disabled and no rules are loaded or flushed.
ensure_nft(){
  command -v nft >/dev/null 2>&1 && return 0
  echo "installing nftables (kernel UDP forward)..."
  if command -v apt-get >/dev/null 2>&1; then
    DEBIAN_FRONTEND=noninteractive timeout 300 apt-get install -y -qq nftables >/dev/null 2>&1 \
      || { DEBIAN_FRONTEND=noninteractive timeout 300 apt-get update -qq >/dev/null 2>&1; DEBIAN_FRONTEND=noninteractive timeout 300 apt-get install -y -qq nftables >/dev/null 2>&1; }
  elif command -v yum >/dev/null 2>&1; then
    timeout 300 yum install -y -q nftables >/dev/null 2>&1
  fi
  if command -v nft >/dev/null 2>&1; then ok "nftables installed"; else warn "could not install nftables — UDP forwards still work, through the slower userspace relay"; fi
}
any_udp_forward(){ local id; for id in $(list_ids); do grep -q "\"udp/" "$(conf_of "$id")" 2>/dev/null && return 0; done; return 1; }

# Probe a candidate on the target filesystem before replacing a working core.
replace_bin(){
  local candidate version expected="${2:-}"
  mkdir -p "$INSTALL_DIR" || return 1
  candidate="$(mktemp "$INSTALL_DIR/.pengutunnel.XXXXXX")" || return 1
  if cp -f "$1" "$candidate" && chmod 755 "$candidate" &&
     version="$(core_version "$candidate")" &&
     [[ -z "$expected" || "$version" == "$expected" ]] &&
     mv -fT "$candidate" "$BIN_PATH"; then
    CORE_VER_KEY="$(stat -Lc '%d:%i:%s:%y:%z' "$BIN_PATH" 2>/dev/null)" || CORE_VER_KEY="-"
    CORE_VER="$version"
    return 0
  fi
  rm -f -- "$candidate"
  return 1
}

verify_core(){
  [[ -f "$1" && "$(sha256sum "$1" | awk '{print $1}')" == "$OFFLINE_SHA256" ]]
}

# A standalone installer can recover the matching core from this repository.
fetch_bundle_core(){
  local raw="https://raw.githubusercontent.com/theneet0/PenguTunnel/v10.0.7"
  local cdn="https://cdn.jsdelivr.net/gh/theneet0/PenguTunnel@v10.0.7"
  local rel="https://github.com/theneet0/PenguTunnel/releases/download/v10.0.7"
  local proxy="https://gh-proxy.com/$raw" mirror="${PENGU_MIRROR:-}" base tmp
  local -a urls
  if [[ -z "$mirror" && -r "$INSTALL_DIR/.mirror" ]]; then read -r mirror < "$INSTALL_DIR/.mirror"; fi
  case "$mirror" in
    iran|ghproxy) urls=("$proxy" "$cdn" "$rel" "$raw") ;;
    cdn|jsdelivr) urls=("$cdn" "$proxy" "$rel" "$raw") ;;
    *) urls=("$rel" "$raw" "$cdn" "$proxy") ;;
  esac
  tmp="$(mktemp -d)" || return 1
  for base in "${urls[@]}"; do
    if curl -fsSL --connect-timeout 6 --max-time 300 "$base/pengutunnel.gz" -o "$tmp/core.gz" &&
       gzip -dc "$tmp/core.gz" > "$tmp/core" && verify_core "$tmp/core" && install_core "$tmp/core"; then
      rm -f "$tmp/core" "$tmp/core.gz"; rmdir "$tmp"; return 0
    fi
  done
  rm -f "$tmp/core" "$tmp/core.gz"; rmdir "$tmp"
  err "No verified download. Place the v10.0.7 binary beside install.sh or rerun run.sh."
  return 1
}


install_core(){
  local source="${1:-$BUNDLE_DIR/pengutunnel}"
  if ! verify_core "$source"; then
    if verify_core "$BIN_PATH"; then chmod 755 "$BIN_PATH"; return; fi
    err "Missing or incorrect bundle. Keep install.sh next to the v10.0.7 core or rerun run.sh."
    return 1
  fi
  if [[ -f "$BIN_PATH" ]] && ! verify_core "$BIN_PATH"; then
    cp -p "$BIN_PATH" "${BIN_PATH}.backup-$(date -u +%Y%m%dT%H%M%SZ)" || return 1
  fi
  replace_bin "$source" v10.0.7 || { err "Cannot install the bundled v10.0.7 core."; return 1; }
  ok "Core installed: $CORE_VER"
}

install_shortcuts(){
  local bin_dir
  for bin_dir in /usr/local/bin /usr/bin; do
    [[ -d "$bin_dir" && -w "$bin_dir" ]] || continue
    printf '%s\n' '#!/usr/bin/env bash' 'cd /root/pengutunnel && exec bash install.sh "$@"' > "$bin_dir/pengu" || continue
    chmod 755 "$bin_dir/pengu" && ln -sf "$bin_dir/pengu" "$bin_dir/pengutunnel" && return 0
  done
  warn "Cannot create shortcuts. Run bash $INSTALL_DIR/install.sh directly."
}

ensure_core(){
  if verify_core "$BIN_PATH"; then [[ -x "$BIN_PATH" ]] || chmod 755 "$BIN_PATH"; return; fi
  if [[ ! -e "$BUNDLE_DIR/pengutunnel" ]]; then fetch_bundle_core; else install_core; fi
}

# Upgrade managed active/failed services without rewriting their configuration.
repair_existing(){
  local id svc state result exec_info rc=0 restarted=0 skipped=0
  local -a restart_units=()
  while IFS= read -r id; do
    [[ "$id" =~ ^[A-Za-z0-9_-]+$ ]] || { warn "Skipped an invalid service label."; continue; }
    svc="$(svc_of "$id").service"
    exec_info="$(systemctl show --property=ExecStart --value "$svc" 2>/dev/null)" || { err "Cannot inspect $svc"; rc=1; continue; }
    [[ "$exec_info" == *"path=${BIN_PATH} ;"* ]] || { warn "Skipped $svc: it uses a different executable."; skipped=$((skipped+1)); continue; }
    state="$(systemctl show --property=ActiveState --value "$svc" 2>/dev/null)" || { rc=1; continue; }
    result="$(systemctl show --property=Result --value "$svc" 2>/dev/null)" || { rc=1; continue; }
    case "$state" in
      active|activating|reloading|failed) restart_units+=("$svc");;
      inactive)
        if [[ -n "$result" && "$result" != success ]]; then restart_units+=("$svc")
        else warn "Preserved intentionally stopped service: $svc"; skipped=$((skipped+1)); fi;;
      *) warn "Skipped $svc in state $state"; skipped=$((skipped+1));;
    esac
  done < <(list_ids)
  ensure_core || return 1
  if any_udp_forward; then ensure_nft; fi
  for svc in "${restart_units[@]}"; do
    if systemctl restart "$svc"; then
      sleep 1
      if systemctl is-active --quiet "$svc"; then ok "$svc is running"; restarted=$((restarted+1))
      else err "$svc did not remain active; inspect journalctl -u $svc"; rc=1; fi
    else err "Could not restart $svc"; rc=1; fi
  done
  if (( rc == 0 )); then ok "Core v10.0.7 installed; restarted=$restarted skipped=$skipped"
  else err "Build installed, but one or more service operations failed; restarted=$restarted skipped=$skipped"; fi
  return "$rc"
}

valid_ipv4(){
  local value="$1" octet
  local -a octets=()
  [[ "$value" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
  IFS=. read -r -a octets <<< "$value"
  for octet in "${octets[@]}"; do
    [[ "$octet" == 0 || "$octet" != 0* ]] || return 1
    (( 10#$octet <= 255 )) || return 1
  done
}

diagnose_target(){
  local host="${1:-}" port="${2:-}" route
  valid_ipv4 "$host" && [[ "$port" =~ ^[0-9]{1,5}$ ]] || {
    err "Usage: bash install.sh --diagnose-target IPV4 PORT"
    return 2
  }
  port=$((10#$port))
  (( port >= 1 && port <= 65535 )) || { err "Port must be between 1 and 65535."; return 2; }
  local command_name
  for command_name in ip ss timeout bash; do
    command -v "$command_name" >/dev/null 2>&1 || { err "Required command is missing: $command_name"; return 1; }
  done
  printf '\nTarget %s port %s\n' "$host" "$port"
  if ! route=$(ip -4 route get "$host" 2>&1); then
    printf '%s\n' "$route"
    err "No route to the target. Check the tunnel addresses and route on this server."
    return 1
  fi
  printf '%s\n' "$route"
  printf '\nLocal TCP listeners on this port\n'
  ss -H -ltn "sport = :$port" || return 1
  printf '\nOpening a TCP connection to the exact target\n'
  if timeout 6 bash -c 'exec 3<>"/dev/tcp/$1/$2"' bash "$host" "$port" 2>/dev/null; then
    ok "TCP target accepts connections. Application login, protocol and UDP require their own checks."
    return 0
  fi
  err "Target does not accept TCP connections from this server."
  printf '%s\n' \
    'Run this same check on the foreign server.' \
    'Verify that the destination TUN address is assigned there and the destination service is running.' \
    'For a TUN target, its TCP listener must accept that address. A listener bound only to 127.0.0.1 cannot accept the TUN address.' \
    'Check the exact destination port, local routing and firewall rules.'
  return 1
}


gen_psk(){ head -c 32 /dev/urandom | base64; }


wiz_run(){
  local -a _st=("$@") _stk=(); local _i=0 _n=$# _rc
  while (( _i < _n )); do
    WIZ_BACK=0
    "${_st[$_i]}"; _rc=$?
    if (( _rc == 3 )); then _i=$((_i+1)); continue; fi
    if (( _rc == 4 )); then return 0; fi
    if (( WIZ_BACK == 1 )); then
      if (( ${#_stk[@]} > 0 )); then _i=${_stk[$((${#_stk[@]}-1))]}; unset '_stk[$((${#_stk[@]}-1))]'; else return 1; fi
      continue
    fi
    _stk+=("$_i"); _i=$((_i+1))
  done
  return 0
}

_cn_role(){
  if   [[ "$dir" == "3" ]]; then role="dualway"
  elif [[ "$side" == "1" && "$dir" == "1" ]]; then role="server"
  elif [[ "$side" == "1" && "$dir" == "2" ]]; then role="client"
  elif [[ "$side" == "2" && "$dir" == "1" ]]; then role="client"
  else role="server"; fi
}

cn_side(){
  banner
  echo "Which server is THIS host?"
  echo "   ${W}1${N}) Iran   (origin — users connect here)"
  echo "   ${W}2${N}) Kharej (exit/foreign — runs xray etc.)"
  echo "  ${D}(tip: type ${W}b${N}${D} at any question to go back one step)${N}"
  while :; do
    wask 'select' "${_r_side:-1}"
    if (( WIZ_BACK )); then warn "this is the first step"; continue; fi
    [[ "$WIZ_VAL" == 1 || "$WIZ_VAL" == 2 ]] && break
    err "Choose 1 for Iran or 2 for the foreign server."
  done
  _r_side="$WIZ_VAL"; side="$WIZ_VAL"
}
cn_cat(){
  echo; echo "Transport:"
  echo "   ${W}1${N}) no-tun    ${D}— port forward: tcpfwd / tls / ws / wss${N}"
  echo "   ${W}2${N}) tun       ${D}— L3 tunnel (TCP / UDP / IPX / PG / FakeTCP)${N}"
  echo "   ${W}3${N}) dns       ${D}— DNS mimicry        (UDP/53)${N}"
  echo "   ${W}4${N}) ssh       ${D}— SSH mimicry        (TCP/22)${N}"
  echo "   ${W}5${N}) tls       ${D}— port forward over real TLS (no tun)${N}"
  wask 'select' "${_r_cat:-2}"; (( WIZ_BACK )) && return 0
  _r_cat="$WIZ_VAL"; cat="$WIZ_VAL"
  if [[ "$cat" == "5" ]]; then GO_L4=1; l4_kind=tls; return 4; fi
  case "$cat" in 2) cat=3;; 3) cat=4;; 4) cat=5;; esac
  if [[ "$cat" == "1" ]]; then GO_L4=1; l4_kind=tcpfwd; return 4; fi
  is_ipx=0; no_mux=0; no_pool=0; transport=tcp
  if [[ "$cat" == "4" ]]; then transport=dns; no_mux=1; no_pool=1
  elif [[ "$cat" == "5" ]]; then transport=ssh; no_mux=1; no_pool=1; fi
}
cn_ensure(){
  [[ "$cat" != "1" ]] && { ensure_core || { CN_ABORT=1; return 4; }; }
  return 3
}
cn_tuntype(){
  [[ "$cat" == "3" ]] || return 3
  echo; echo "tun type:"
  echo "   ${W}1${N}) tcp    ${D}— plain TCP over the tun (scaled by pool)${N}"
  echo "   ${W}2${N}) udp    ${D}— plain UDP over the tun (scaled by pool)${N}"
  echo "   ${W}3${N}) ipx    ${D}— raw IP (icmp / ipip / ospf / gre / ah / esp / IL / XTP)${N}"
  echo "   ${W}4${N}) PGprotocol-NUM1 ${D}— custom header (scaled by pool)${N}"
  echo "   ${W}5${N}) PGprotocol-NUM2 ${D}— custom header 2 (scaled by pool)${N}"
  echo "   ${W}6${N}) PGprotocol-NUM3 ${D}— custom header 3 (scaled by pool)${N}"
  echo "   ${W}7${N}) FakeTCP ${D}— reverse over IPv4 (scaled by pool)${N}"
  while :; do
    wask 'select' "${_r_tt:-1}"; (( WIZ_BACK )) && return 0
    [[ "$WIZ_VAL" =~ ^[1-7]$ ]] && break
    err "Choose a TUN type from 1 to 7."
  done
  if [[ "${_r_tt:-}" != "$WIZ_VAL" && ( "$WIZ_VAL" == 7 || "${_r_tt:-}" == 7 ) ]]; then
    port=""; pool_conn=""; mtu=""; tune_profile=""; src_ip=""; bind_if=""
    use_spoof=n; spoof_src=""; spoof_dst=""
  fi
  _r_tt="$WIZ_VAL"
  is_ipx=0; no_mux=1; no_pool=0
  case "$_r_tt" in
    3) is_ipx=1; no_mux=1; no_pool=1; transport=icmp ;;
    2) transport=udp ;;
    4) transport=PGprotocol-NUM1 ;;
    5) transport=PGprotocol-NUM2 ;;
    6) transport=PGprotocol-NUM3 ;;
    7)
      if ! core_at_least v10.0.7; then
        err "FakeTCP requires core v10.0.7 or newer on both servers. This bundle provides v10.0.7."
        CN_ABORT=1; return 4
      fi
      transport=faketcp
      echo "  ${D}Reverse: Kharej connects to Iran. Use the same port and pool size on both servers.${N}"
      ;;
    *) transport=tcp ;;
  esac
}
# Single encrypted data packet on wire v2, no outer IP options.
ipx_max_mtu(){
  local header outer=20
  case "$1" in
    icmp|ah) header=8 ;; ipip) header=20 ;; ospf) header=24 ;;
    gre|xtp|faketcp) header=32 ;; esp) header=6 ;; il) header=22 ;;
    *) return 1 ;;
  esac
  if [[ "${2:-4}" == 6 ]]; then
    case "$1" in il|xtp|faketcp) printf '%s' '-'; return 0 ;; esac
    outer=40
  fi
  printf '%d' "$((1500-outer-header-31))"
}
cn_ipxproto(){
  [[ "$is_ipx" == "1" ]] || return 3
  local proto label idx=0
  echo; echo "ipx protocol:"
  echo "   Protocol       Max MTU (path 1500, wire v2)"
  echo "                    IPv4    IPv6"
  for proto in icmp ipip ospf gre ah esp il xtp; do
    label="${proto^^}"
    ((idx+=1))
    printf '   %s%d%s) %-13s %4s    %4s\n' "$W" "$idx" "$N" "$label" "$(ipx_max_mtu "$proto" 4)" "$(ipx_max_mtu "$proto" 6)"
  done
  echo "  ${D}IL and XTP require IPv4 and core v10.0.4+ on both servers.${N}"
  while :; do
    wask 'select' "${_r_ipx:-1}"; (( WIZ_BACK )) && return 0
    case "$WIZ_VAL" in
      1) transport=icmp;; 2) transport=ipip;; 3) transport=ospf;;
      4) transport=gre;; 5) transport=ah;; 6) transport=esp;;
      7|8)
        if ! core_at_least v10.0.4; then
          err "IL and XTP require core v10.0.4 or newer on both servers. This bundle provides v10.0.7."
          CN_ABORT=1; return 4
        fi
        if [[ "$WIZ_VAL" == 7 ]]; then transport=il; else transport=xtp; fi
        echo "  ${D}Use the same IPX profile on both servers. Enter 0 for automatic TUN MTU on both peers.${N}"
        ;;
      *) err "Choose an IPX protocol from 1 to 8."; continue;;
    esac
    if [[ "${_r_ipx:-}" != "$WIZ_VAL" ]]; then
      mtu=""; tune_profile=""; src_ip=""; bind_if=""
      use_spoof=n; spoof_src=""; spoof_dst=""
    fi
    _r_ipx="$WIZ_VAL"
    return 0
  done
}
ipx_il_xtp(){ [[ "${is_ipx:-0}" == 1 && ( "$transport" == il || "$transport" == xtp ) ]]; }
ipx_unicast4(){
  local addr="$1"
  l4_is_ipv4 "$addr" && [[ ! "$addr" =~ (^|\.)0[0-9] && "$addr" != 127.* && "$addr" != 169.254.* && "$addr" != 0.0.0.0 ]] &&
    (( 10#${addr%%.*} < 224 ))
}
cn_icmp(){
  [[ "$is_ipx" == "1" && "$transport" == "icmp" ]] || return 3
  echo "  ${D}ICMP type: 0=Echo Reply · 8=Echo Request · 3=Dest Unreachable · 11=Time Exceeded${N}"
  echo "  ${D}each server may use a different type (both on core 3.21.5+). If 0 does not connect"
  echo "  (a firewall drops unasked replies): ${W}8${D} on Kharej + ${W}0${D} on Iran = a real ping + its answer${N}"
  wask 'ICMP type' "${icmp_type:-0}"; (( WIZ_BACK )) && return 0; icmp_type="$WIZ_VAL"
  wask 'ICMP code' "${icmp_code:-0}"; (( WIZ_BACK )) && return 0; icmp_code="$WIZ_VAL"
}
cn_dir(){
  if [[ "$is_ipx" == "1" || "$transport" == faketcp ]]; then dir=1; _cn_role; return 3; fi
  echo; echo "Direction:"
  echo "   ${W}1${N}) reverse ${G}(recommended)${N} — Kharej dials Iran; Iran listens"
  echo "   ${W}2${N}) direct            — Iran dials Kharej"
  if [[ "$transport" == "tcp" || "$transport" == "udp" ]]; then
    echo "   ${W}3${N}) dualway           — both ends dial+listen; upload & download each ride their own fast carrier"
  fi
  wask 'select' "${_r_dir:-1}"; (( WIZ_BACK )) && return 0
  _r_dir="$WIZ_VAL"; dir="$WIZ_VAL"; _cn_role
}
cn_tunname(){ wask 'tun interface name' "${tun_name:-pengutun}"; (( WIZ_BACK )) && return 0; tun_name="$WIZ_VAL"; }
cn_mtu(){
  local max=65535 preset=1380 low=1 prompt="tun MTU (0 = Auto)"
  if [[ "${is_ipx:-0}" == 1 || "$transport" == faketcp ]]; then
    local max4
    max4="$(ipx_max_mtu "$transport")" || return 1
    prompt="tun MTU (0 = Auto, IPv4 max $max4 on path 1500)"
    if ipx_il_xtp; then preset=1400; low=68; max="$max4"; fi
    if [[ "$transport" == faketcp ]]; then preset=0; low=68; max="$max4"; fi
  fi
  while :; do
    wask "$prompt" "${mtu:-$preset}"; (( WIZ_BACK )) && return 0
    if [[ "$WIZ_VAL" =~ ^[0-9]{1,5}$ ]] && (( 10#$WIZ_VAL == 0 || (10#$WIZ_VAL >= low && 10#$WIZ_VAL <= max) )); then
      mtu="$((10#$WIZ_VAL))"
      if [[ "$mtu" == 0 ]]; then
        echo "  ${D}Use Auto on both updated peers. Menu 3 shows the applied TUN MTU.${N}"
      fi
      return 0
    fi
    err "Enter 0 for Auto or a TUN MTU between $low and $max."
  done
}
cn_profile(){ wask 'tuning profile (fast | balance | resource | gaming)' "${tune_profile:-fast}"; (( WIZ_BACK )) && return 0; tune_profile="$WIZ_VAL"; }
cn_workers(){
  local _cm cpus mem_mb; _cm="$(detect_cpu_mem)"; cpus="${_cm% *}"; mem_mb="${_cm#* }"
  echo "  ${D}workers = max CPU cores the tunnel may use (GOMAXPROCS). 0 = auto —${N}"
  echo "  ${D}scales to this box (cores=${cpus}, ram=${mem_mb}MB) and respects cgroup CPU limits;${N}"
  echo "  ${D}RAM is handled separately via an auto memory limit. Set >0 only to cap CPU.${N}"
  wask 'workers (0 = auto)' "${workers:-0}"; (( WIZ_BACK )) && return 0; workers="$WIZ_VAL"; [[ "$workers" =~ ^[0-9]+$ ]] || workers=0
}
cn_tunaddr(){
  if [[ "$side" == "1" ]]; then wask 'local tun IP (Iran)' "${tun_addr:-10.20.0.1/24}"
  else wask 'local tun IP (Kharej)' "${tun_addr:-10.20.0.2/24}"; fi
  (( WIZ_BACK )) && return 0; tun_addr="$WIZ_VAL"
}
cn_peer(){
  [[ "$is_ipx" == "1" || "$transport" == faketcp || "$role" == "client" || "$role" == "dualway" ]] || return 3
  while :; do
    if [[ "$transport" == faketcp ]]; then
      if [[ "$role" == server ]]; then wask_req 'peer public IPv4'; else wask_req 'Iran public IPv4'; fi
    elif [[ "$is_ipx" == "1" ]]; then wask_req 'peer public IP (the OTHER server)'
    else wask_req 'peer public IP (the OTHER server; IPv4 or IPv6)'; fi
    (( WIZ_BACK )) && return 0
    peer="$(unbracket "$WIZ_VAL")"
    if [[ "$transport" == faketcp ]] && ! ipx_unicast4 "$peer"; then
      err "FakeTCP needs the other server's IPv4 address."; continue
    fi
    if ipx_il_xtp && ! ipx_unicast4 "$peer"; then
      err "IL and XTP require the other server's IPv4 address."; continue
    fi
    if is_ipv6 "$peer"; then
      if [[ "$is_ipx" == 1 ]]; then
        local max6
        max6="$(ipx_max_mtu "$transport" 6)"
        if [[ "$mtu" =~ ^[0-9]{1,5}$ ]] && (( 10#$mtu > max6 )); then
          warn "IPv6 path MTU 1500 allows up to $max6 for ${transport^^}. Go back to lower the tunnel MTU if needed."
        fi
        ipv6_note ipx
      else
        ipv6_note tun
      fi
      [[ "$is_ipx" == "1" ]] && echo "  ${D}ipx over IPv6: icmp becomes ICMPv6 (type 0/8 = Echo Reply/Request 129/128); source-IP spoof is not available.${N}"
    fi
    break
  done
}
cn_ftlocal(){
  [[ "$transport" == faketcp ]] || return 3
  local route asked=0
  use_spoof=n; spoof_src=""; spoof_dst=""
  route="$(ip -o -4 route get "$peer" 2>/dev/null)" || route=""
  src_ip="$(awk '{for(i=1;i<NF;i++) if($i=="src"){print $(i+1);exit}}' <<< "$route")"
  bind_if="$(awk '{for(i=1;i<NF;i++) if($i=="dev"){print $(i+1);exit}}' <<< "$route")"
  while ! ipx_unicast4 "$src_ip" || [[ "$src_ip" == "$peer" ]]; do
    asked=1
    wask_req 'local IPv4 address'; (( WIZ_BACK )) && return 0
    src_ip="$WIZ_VAL"
  done
  while [[ ! "$bind_if" =~ ^[a-zA-Z0-9_.:-]{1,15}$ || "$bind_if" == lo ]]; do
    asked=1
    wask_req 'bind interface'; (( WIZ_BACK )) && return 0
    bind_if="$WIZ_VAL"
  done
  (( asked )) && return 0
  return 3
}
cn_ipxextra(){
  [[ "$is_ipx" == "1" ]] || return 3
  local def_ip def_if
  if ipx_il_xtp; then
    use_spoof=n; spoof_src=""; spoof_dst=""
    def_ip="$(route_source 4 "$peer")" || def_ip=""
    def_if="$(ip -o -4 route get "$peer" 2>/dev/null | awk '{for(i=1;i<NF;i++) if($i=="dev"){print $(i+1);exit}}')" || def_if=""
    while :; do
      wask 'local IPv4 address' "${src_ip:-$def_ip}"; (( WIZ_BACK )) && return 0
      if ipx_unicast4 "$WIZ_VAL" && [[ "$WIZ_VAL" != "$peer" ]]; then src_ip="$WIZ_VAL"; break; fi
      err "Use this server's local IPv4 address, different from the peer."
      src_ip=""; def_ip=""
    done
    wask 'bind interface' "${bind_if:-$def_if}"; (( WIZ_BACK )) && return 0; bind_if="$WIZ_VAL"
    return 0
  fi
  if is_ipv6 "$peer"; then
    def_if="$(ip -6 route get "$peer" 2>/dev/null | grep -oP 'dev \K\S+' | head -1)"
    def_ip="$(ip -6 route get "$peer" 2>/dev/null | grep -oP 'src \K\S+' | head -1)"
  else
    def_if="$(ip route get 1.1.1.1 2>/dev/null | grep -oP 'dev \K\S+' | head -1)"
    def_ip="$(ip route get 1.1.1.1 2>/dev/null | grep -oP 'src \K\S+' | head -1)"
    [[ -n "$def_ip" ]] || def_ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
  fi
  wask 'source IP (this server — packets leave FROM it)' "${src_ip:-$def_ip}"; (( WIZ_BACK )) && return 0; src_ip="$WIZ_VAL"
  wask 'bind interface' "${bind_if:-$def_if}"; (( WIZ_BACK )) && return 0; bind_if="$WIZ_VAL"
  echo
  echo "  ${D}Source-IP spoof: forge the source address of carrier packets (helps evade${N}"
  echo "  ${D}a per-source egress policer). Set matching values on BOTH servers:${N}"
  echo "  ${D}this box's SRC = the other box's DST, and vice-versa.${N}"
  if is_ipv6 "$peer"; then use_spoof=n; echo "  ${D}(source-IP spoof works over IPv4 only - skipped)${N}"
  else wyn 'use source-IP spoof? (y/N)' 'n'; (( WIZ_BACK )) && return 0; use_spoof="$WIZ_VAL"; fi
  if [[ "$use_spoof" == "y" ]]; then
    wask_req 'spoof SRC (the fake source THIS server stamps on its packets)'; (( WIZ_BACK )) && return 0; spoof_src="$WIZ_VAL"
    wask_req 'spoof DST (the fake source you EXPECT from the peer)'; (( WIZ_BACK )) && return 0; spoof_dst="$WIZ_VAL"
  else spoof_src=""; spoof_dst=""; fi
}
wask_port(){
  while :; do
    wask "$1" "$2"
    (( WIZ_BACK )) && return 0
    if valid_forward_port "$WIZ_VAL"; then WIZ_VAL="$((10#$WIZ_VAL))"; return 0; fi
    err "Invalid port. Enter a number from 1 to 65535."
  done
}
cn_portblock(){
  if [[ "$transport" == faketcp ]]; then
    local prompt="Iran port" busy
    [[ "$role" != server ]] || prompt="listen port"
    while :; do
      wask_port "$prompt" "${port:-443}"; (( WIZ_BACK )) && return 0
      port="$WIZ_VAL"
      if [[ "$role" == server ]] && busy="$(ss -H -ltn4 "sport = :$port" 2>/dev/null)" &&
         awk -v ip="$src_ip" '$4 ~ /^0[.]0[.]0[.]0:|^[*]:/ || index($4,ip ":")==1 {found=1} END{exit !found}' <<< "$busy"; then
        err "TCP port $port is already in use on this address. Choose another port."
        continue
      fi
      return 0
    done
  fi
  [[ "$is_ipx" == "1" ]] && return 3
  if [[ "$transport" == "dns" ]]; then
    wask_port 'DNS UDP port' "${port:-53}"; (( WIZ_BACK )) && return 0; port="$WIZ_VAL"
  elif [[ "$transport" == "ssh" ]]; then
    wask_port 'SSH port (any port — the SSH banner does the mimicry)' "${port:-2020}"; (( WIZ_BACK )) && return 0; port="$WIZ_VAL"
  elif [[ "$role" == "dualway" ]]; then
    echo "  ${D}dualway uses TWO ports: THIS side's LISTEN port (the peer dials in) and the${N}"
    echo "  ${D}PEER's port (we dial out). Same or different is fine — just make sure each${N}"
    echo "  ${D}side's peer-port equals the OTHER side's listen port. Open both on the firewall.${N}"
    wask_port 'this side LISTEN port (peer dials in here)' "${dw_lport:-443}"; (( WIZ_BACK )) && return 0; dw_lport="$WIZ_VAL"
    wask_port 'peer port (we dial out to — the peer LISTEN port)' "${dw_rport:-$dw_lport}"; (( WIZ_BACK )) && return 0; dw_rport="$WIZ_VAL"
  elif [[ "$role" == "server" ]]; then
    wask_port 'listener port (all connections use this one port)' "${port:-443}"; (( WIZ_BACK )) && return 0; port="$WIZ_VAL"
  else
    wask_port 'peer port (all connections use this one port)' "${port:-443}"; (( WIZ_BACK )) && return 0; port="$WIZ_VAL"
  fi
}
cn_pool(){
  if [[ "$transport" == faketcp ]]; then
    while :; do
      wask 'pool connections (1-16)' "${pool_conn:-8}"; (( WIZ_BACK )) && return 0
      if [[ "$WIZ_VAL" =~ ^[0-9]{1,2}$ ]] && (( 10#$WIZ_VAL >= 1 && 10#$WIZ_VAL <= 16 )); then
        pool_conn=$((10#$WIZ_VAL)); return 0
      fi
      err "Choose 1 to 16 connections."
    done
  fi
  [[ "$no_pool" == "1" ]] && { pool_conn=1; return 3; }
  echo "  ${D}pool connections = independent parallel carriers, each on its own CPU core.${N}"
  echo "  ${D}For dualway this is carriers PER DIRECTION. Set the SAME value on both servers.${N}"
  echo "  ${D}More carriers = smoother through a per-flow rate policer (decorrelated buckets).${N}"
  wask 'pool connections' "${pool_conn:-8}"; (( WIZ_BACK )) && return 0; pool_conn="$WIZ_VAL"
  [[ "$pool_conn" =~ ^[0-9]+$ && "$pool_conn" -ge 1 ]] || pool_conn=8
}
cn_algo(){
  wask 'encryption (aes-256-gcm | chacha20-poly1305)' "${algo:-aes-256-gcm}"; (( WIZ_BACK )) && return 0; algo="$WIZ_VAL"
  case "$algo" in aes-256-gcm|chacha20-poly1305) ;; *) algo="aes-256-gcm";; esac
}
cn_health(){
  local sidename LC_ALL=C IFS=''
  [[ "$side" == "1" ]] && sidename="iran" || sidename="kharej"
  while :; do
    wask 'health port (1-65535, also names the service)' "${health:-1234}"
    (( WIZ_BACK )) && return 0
    if [[ "$WIZ_VAL" =~ ^[0-9]{1,5}$ ]] && (( 10#$WIZ_VAL >= 1 && 10#$WIZ_VAL <= 65535 )); then
      if [[ "${transport:-}" == faketcp && "${role:-}" == server ]] && (( 10#$WIZ_VAL == port )); then
        err "Choose a health port different from the FakeTCP listen port."; continue
      fi
      health=$((10#$WIZ_VAL))
      id="${sidename}${health}"
      return 0
    fi
    err "Invalid health port. Enter a number from 1 to 65535."
  done
}
cn_psk(){
  if [[ "$transport" == faketcp ]]; then
    while :; do
      wask 'pre-shared key (16+ characters, blank = auto)' ""; (( WIZ_BACK )) && return 0
      psk="$WIZ_VAL"
      [[ -z "$psk" || ${#psk} -ge 16 ]] && break
      err "FakeTCP needs a shared key of at least 16 characters."
    done
    [[ -n "$psk" ]] || { psk="$(gen_psk)"; warn "Copy the generated key to the other server and keep it private."; echo "   ${W}${psk}${N}"; }
    return 0
  fi
  wask 'pre-shared key (use the same key on both servers)' 'free'
  (( WIZ_BACK )) && return 0
  psk="$WIZ_VAL"
  if [[ "$psk" == free ]]; then warn "The default PSK 'free' is public. Use a unique private key on both peers for production."; fi
}
cn_license(){
  [[ "$side" == "2" ]] || { lic_enabled="false"; return 3; }
  lic_enabled="true"
  wask 'license key' "${lic_key:-pengucloud}"; (( WIZ_BACK )) && return 0; lic_key="$WIZ_VAL"
}
valid_forward_port(){
  [[ "$1" =~ ^[0-9]{1,5}$ ]] && (( 10#$1 >= 1 && 10#$1 <= 65535 ))
}

valid_forward_spec(){
  local LC_ALL=C body opt src dst="" lo hi ip
  local -a fields
  read -ra fields <<< "$1"
  body="${fields[0]}"
  for opt in "${fields[@]:1}"; do
    [[ "$opt" =~ ^(proxy_protocol|pp)=(true|false|1|0|t|f|T|F|TRUE|FALSE|True|False)$ ]] || return 1
  done
  case "$body" in tcp/*|udp/*) body="${body#*/}" ;; esac
  src="$body"
  if [[ "$body" == *=* ]]; then
    src="${body%%=*}"; dst="${body#*=}"
    [[ -n "$dst" ]] || return 1
  elif [[ "$body" == *:* ]] && ! l4_is_ipv4 "${body%%:*}"; then
    src="${body%%:*}"; dst="${body#*:}"
    [[ -n "$dst" ]] || return 1
  fi
  if [[ "$src" == *:* ]]; then
    ip="${src%:*}"; src="${src##*:}"
    l4_is_ipv4 "$ip" || is_ipv6 "$ip" || return 1
  fi
  if [[ -n "$dst" ]]; then
    if [[ "$dst" == *:* ]]; then
      ip="${dst%:*}"; dst="${dst##*:}"
      l4_is_ipv4 "$ip" || is_ipv6 "$ip" || return 1
    fi
    valid_forward_port "$dst" || return 1
  fi
  lo="${src%%-*}"; hi="${src#*-}"
  valid_forward_port "$lo" && valid_forward_port "$hi" &&
    (( 10#$hi >= 10#$lo && 10#$hi - 10#$lo < 1024 ))
}

# Append only complete, valid lines. Blank ends a list, never the whole
# Iran configuration unless at least one TCP or UDP rule was collected.
read_forward_list(){
  local proto="$1" line spec lpp
  local -a parts
  while :; do
    read -rp "  $proto ports (blank = done, b = back): " line || return 1
    case "${line,,}" in b|back) WIZ_BACK=1; return 0 ;; esac
    [[ -n "${line//[[:space:]]/}" ]] || return 0
    if [[ "$line" == *, ]]; then err "Remove the trailing comma or enter another port."; continue; fi
    IFS=',' read -ra parts <<< "$line"
    local i
    for i in "${!parts[@]}"; do
      spec="${parts[i]}"
      spec="${spec#"${spec%%[![:space:]]*}"}"
      spec="${spec%"${spec##*[![:space:]]}"}"
      if [[ "$proto" == UDP ]]; then spec="udp/${spec#udp/}"; fi
      if ! valid_forward_spec "$spec"; then
        err "Invalid $proto port. Use 1-65535, a range, or a mapping such as 443=10006. Re-enter this line."
        continue 2
      fi
      parts[i]="$spec"
    done
    lpp=n
    if [[ "$proto" == TCP && "$pp_gate" == y ]]; then
      wyn '    proxy_protocol for these? (y/n)' n
      (( WIZ_BACK )) && return 0
      lpp="$WIZ_VAL"
    fi
    for spec in "${parts[@]}"; do
      if [[ "$lpp" == y && "$spec" != udp/* && "$spec" != *pp=* && "$spec" != *proxy_protocol=* ]]; then spec+=" proxy_protocol=true"; fi
      fspecs+="  \"${spec}\","
      fspecs+=$'\n'
      echo "  Pending validation: $spec"
    done
  done
}

read_forward_ports(){
  local layer="$1" allow_udp="$2" pp_gate fspecs tcp
  fwd_block=""
  WIZ_BACK=0
  echo "  Enter at least one forwarding port. Examples: 443,8080 or 200-300 or 443=10006."
  while :; do
    fspecs=""; pp_gate=n; tcp=y
    if [[ "$layer" == L3 ]]; then
      wyn 'Add TCP port forwards? (y/n)' y
      (( WIZ_BACK )) && return 0
      tcp="$WIZ_VAL"
    fi
    if [[ "$tcp" == y ]]; then
      wyn '  proxy_protocol — send real client IP? (y/n)' n
      (( WIZ_BACK )) && return 0
      pp_gate="$WIZ_VAL"
      read_forward_list TCP || return 1
      (( WIZ_BACK )) && return 0
    fi
    if [[ "$allow_udp" == y ]]; then
      wyn 'Add UDP port forwards? (y/n)' n
      (( WIZ_BACK )) && return 0
      if [[ "$WIZ_VAL" == y ]]; then
        read_forward_list UDP || return 1
        (( WIZ_BACK )) && return 0
      fi
    fi
    if [[ -z "$fspecs" ]]; then
      err "No forwarding ports entered. Add at least one port on the Iran server or press b to go back."
      continue
    fi
    fwd_block="[forward]
proxy_protocol = false
ports = [
${fspecs}]
"
    return 0
  done
}

cn_forward(){
  fwd_block=""
  [[ "$side" == "1" ]] || return 3
  local allow_udp=y
  if [[ "$transport" == dns || "$transport" == ssh ]]; then allow_udp=n; fi
  echo "  Forward local ports to the other server through the tunnel."
  read_forward_ports L3 "$allow_udp" || { err "Input ended. No configuration saved."; CN_ABORT=1; return 4; }
  (( WIZ_BACK )) && return 0
  if [[ "$fwd_block" == *'"udp/'* ]]; then ensure_nft; fi
  return 0
}

# Validate the complete file with the same parser that will start this tunnel.
# Older cores have no check mode. Do not start a second tunnel to validate it.
save_config(){
  local tmp="$1" conf="$2" usage
  if [[ ! -s "$tmp" ]]; then
    err "Configuration is empty. Check disk space and permissions."
    return 1
  fi
  usage="$(timeout 5 "$BIN_PATH" -h 2>&1)" || { err "Cannot run the core. Check menu 6."; return 1; }
  if [[ "$usage" == *"-check-config"* ]]; then
    if ! timeout 10 "$BIN_PATH" -check-config -config "$tmp" >/dev/null; then
      err "Configuration check failed. The previous file was not replaced."
      return 1
    fi
  else
    warn "This core checks configuration at startup. Verify the service in menu 3."
  fi
  mv -fT "$tmp" "$conf" || { err "Could not save $conf. Check disk space and permissions."; return 1; }
  ok "Configuration saved: $conf"
}

start_configured_service(){
  local id="$1" desc="$2" svc state
  svc="$(svc_of "$id")"
  if ! systemctl daemon-reload || ! systemctl enable --now "$svc" >/dev/null 2>&1; then
    err "Could not start $id. Check systemctl status $svc and the logs in menu 2."
    return 1
  fi
  sleep 2
  state="$(systemctl is-active "$svc" 2>/dev/null)" || :
  case "$state" in
    active) ok "Service $id ($desc) is running. Check the peer connection in menu 3." ;;
    activating) warn "Service $id is still starting. Check menu 3 again shortly." ;;
    *) err "Service $id is ${state:-unavailable}. Check the logs in menu 2."; return 1 ;;
  esac
}

prepare_dns_port(){
  local dns_listeners
  if ! dns_listeners="$(ss -ulnH 'sport = :53' 2>/dev/null)"; then
    warn "Could not check UDP port 53. Check the DNS tunnel logs in menu 2."
  elif [[ -n "$dns_listeners" ]]; then
    if systemctl is-active --quiet systemd-resolved; then
      mkdir -p /etc/systemd/resolved.conf.d
      printf '[Resolve]\nDNSStubListener=no\n' > /etc/systemd/resolved.conf.d/pengu-nostub.conf
      [[ -e /run/systemd/resolve/resolv.conf ]] && ln -sf /run/systemd/resolve/resolv.conf /etc/resolv.conf
      systemctl restart systemd-resolved; sleep 1
    fi
    if ! dns_listeners="$(ss -ulnH 'sport = :53' 2>/dev/null)"; then
      warn "Could not confirm whether UDP port 53 is free."
    elif [[ -n "$dns_listeners" ]]; then
      warn "UDP/53 still in use — free it manually before the DNS tunnel can bind it"
    else
      ok "UDP port 53 is now available."
    fi
  fi
}

configure_new(){
  local side cat transport="tcp" icmp_type=0 icmp_code=0 is_ipx=0 no_mux=1 no_pool=0 dir role
  local tun_addr tun_name mtu mux=1 pool_conn=1 algo port peer id health psk tune_profile workers src_ip bind_if spoof_src="" spoof_dst="" use_spoof
  local dw_lport="" dw_rport="" lic_enabled="false" lic_key="" fwd_block="" GO_L4=0 CN_ABORT=0
  local l4_kind=tcpfwd
  local _r_side _r_cat _r_tt _r_ipx _r_dir
  wiz_run cn_side cn_cat cn_ensure cn_tuntype cn_ipxproto cn_icmp cn_dir cn_tunname cn_mtu cn_profile cn_workers cn_tunaddr cn_peer cn_ftlocal cn_ipxextra cn_portblock cn_pool cn_algo cn_health cn_psk cn_license cn_forward || return
  [[ "$CN_ABORT" == "1" ]] && { pause; return; }
  [[ "$GO_L4" == "1" ]] && { configure_l4 "$side" "$l4_kind"; return; }
  mkdir -p "$INSTALL_DIR"
  local conf; conf="${INSTALL_DIR}/${id}.toml"
  if [[ "$side" == 1 && -z "$fwd_block" ]]; then err "No forwarding ports. Configuration not saved."; pause; return 1; fi
  local tmpconf
  tmpconf="$(mktemp "$INSTALL_DIR/.config.XXXXXX")" || { err "Cannot create a configuration in $INSTALL_DIR."; pause; return 1; }
  {
    echo "[transport]"
    if [[ "$is_ipx" == "1" ]]; then echo "type = \"ipx\""; else echo "type = \"${transport}\""; fi
    echo "mode = \"${role}\""
    if [[ "$transport" == faketcp ]]; then
      echo "listen = \"${src_ip}\""
      echo "remote = \"${peer}\""
      echo "port = ${port}"
      echo "pool_connection = ${pool_conn}"
      [[ -n "$bind_if" ]] && echo "bind_interface = \"${bind_if}\""
    elif [[ "$is_ipx" == "1" ]]; then
      echo "rekey_interval = 200"
    else
      if [[ "$role" == "dualway" ]]; then
        echo "listen = \"0.0.0.0:${dw_lport}\""
        echo "remote = \"$(hostport "$peer" "$dw_rport")\""
      elif [[ "$role" == "server" ]]; then echo "listen = \"0.0.0.0:${port}\""
      else echo "remote = \"$(hostport "$peer" "$port")\""; fi
      echo "pool_connection = ${pool_conn}"
    fi
    echo ""
    if [[ "$is_ipx" == "1" ]]; then
      echo "[ipx]"
      echo "mode = \"${role}\""
      echo "profile = \"${transport}\""
      echo "listen_ip = \"${src_ip}\""
      echo "dst_ip = \"${peer}\""
      [[ -n "$bind_if" ]] && echo "interface = \"${bind_if}\""
      [[ -n "$spoof_src" ]] && echo "spoof_source = \"${spoof_src}\""
      [[ -n "$spoof_dst" ]] && echo "spoof_peer = \"${spoof_dst}\""
      if [[ "$transport" == "icmp" ]]; then echo "icmp_type = ${icmp_type}"; echo "icmp_code = ${icmp_code}"; fi
      echo ""
    fi
    echo "[tun]"
    echo "name = \"${tun_name}\""
    echo "address = \"${tun_addr}\""
    echo "mtu = ${mtu}"
    echo "health_port = ${health}"
    echo ""
    echo "[security]"
    echo "enable_encryption = true"
    echo "algorithm = \"${algo}\""
    echo "psk = \"${psk}\""
    if [[ "$lic_enabled" == "true" ]]; then
      echo ""
      echo "[license]"
      echo "key = \"${lic_key}\""
    fi
    echo ""
    echo "[health]"
    echo "# heartbeat_interval: how often (seconds) to check the tunnel is alive"
    echo "# heartbeat_timeout: restart the tunnel if it stays down this long (seconds)"
    echo "heartbeat_interval = 10"
    echo "heartbeat_timeout = 25"
    echo ""
    echo "[tuning]"
    echo "auto_tuning = true"
    echo "profile = \"${tune_profile}\""
    echo "workers = ${workers}"
    echo "channel_size = 0"
    echo "so_sndbuf = 0"
    echo "batch_size = 0"
    echo ""
    echo "[logging]"
    echo "level = \"info\""
    if [[ -n "$fwd_block" ]]; then
      printf '%s\n' "$fwd_block"
    fi
    echo "# End of configuration"
  } > "$tmpconf" || { rm -f "$tmpconf"; err "Cannot write configuration. Check disk space and permissions."; pause; return 1; }
  save_config "$tmpconf" "$conf" || { rm -f "$tmpconf"; pause; return 1; }

  cat > "${SERVICE_DIR}/$(svc_of "$id").service" <<EOF || { err "Could not write the service file. Check $SERVICE_DIR permissions and disk space."; pause; return 1; }
[Unit]
Description=pengutunnel ${id} (${role})
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=0
[Service]
Type=simple
ExecStartPre=-/bin/sh -c 'truncate -s 0 $(log_of "$id")'
ExecStart=${BIN_PATH} -config ${conf}
Restart=on-failure
RestartSec=2
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_RAW
LimitNOFILE=1048576
StandardOutput=append:$(log_of "$id")
StandardError=append:$(log_of "$id")
[Install]
WantedBy=multi-user.target
EOF
  if [[ "$transport" == "dns" && "$role" == "server" && "$port" == "53" ]]; then
    prepare_dns_port
  fi
  start_configured_service "$id" "${role}/${transport}"
  echo "  ${D}config: ${conf}   log: $(log_of "$id")${N}"
  pause
}

# configure_l4 wizard predicates; they read configure_l4's locals (bash dynamic scope).
# reach = how the side that dials reaches the other one in a tls/ws/wss tunnel: simple |
# cdn | spoof | cdnspoof. Direct (the Iran edge dials) offers all of them; reverse (the exit
# dials) only a CDN in front of the Iran server, from core v5.0.2 (any CDN; v5.0.1 knew only Cloudflare).
l4_has_reach(){
  [[ "$listens" != "1" && "$transport" != "tcpfwd" ]] || return 1
  [[ "$ldir" == "direct" ]] || [[ "$cdn_rev" == "1" && "$transport" != "tls" ]]
}
l4_cdn(){ l4_has_reach && [[ "$reach" == cdn || "$reach" == cdnspoof ]]; }
l4_spoof(){ l4_has_reach && [[ "$reach" == spoof || "$reach" == cdnspoof ]]; }
l4_tlsopt(){ [[ "$listens" != "1" && ( "$transport" == tls || "$transport" == wss || "$transport" == xhttps ) ]]; }
l4_http(){ [[ "$transport" == ws || "$transport" == wss || "$transport" == xhttp || "$transport" == xhttps ]]; }   # speaks HTTP: a CDN can proxy it
l4_xhttp(){ [[ "$transport" == xhttp || "$transport" == xhttps ]]; }
l4_is_ipv4(){
  [[ "$1" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
  local o; for o in "${BASH_REMATCH[@]:1}"; do (( 10#$o <= 255 )) || return 1; done
}
l4_is_domain(){ [[ "$1" =~ ^([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z][A-Za-z0-9-]*[A-Za-z0-9]$ ]]; }

configure_l4(){
  local side="$1" transport="${2:-tcpfwd}"   # the no-tun type: tcpfwd | tls | ws | wss
  local tls_sni="" tls_fp="chrome" _r_fp="" ws_path="" xh_path="" xh_cdn="" _r_kind="" reach="simple" cdn_domain="" cdn_rev=0
  local role; [[ "$side" == "1" ]] && role="server" || role="client"
  ensure_core || { pause; return; }
  core_at_least v5.0.2 && cdn_rev=1   # reverse through any CDN: the exit asks the Iran server its IP (v5.0.2)
  echo "  ${D}(tip: type ${W}b${N}${D} at any question to go back one step)${N}"
  local ldir listens=0 port peer pool algo health psk tune_profile workers swin l4hdr="" id lic_key lic_block="" fwd_block=""
  local _r_dir="" _r_hdr="" spoof_names="" spoof_ttl=0 spoof_strict="n" edge_ip=""
  case "$transport" in tls) _r_kind=2;; ws) _r_kind=3;; wss) _r_kind=4;; xhttp) _r_kind=5;; xhttps) _r_kind=6;; *) _r_kind=1;; esac
  local step=kind
  while :; do
    case "$step" in
    kind)
      echo; echo "No-tun type (set the SAME on both servers):"
      echo "   ${W}1${N}) tcpfwd ${D}— plain tcp carriers (optional custom header)${N}"
      echo "   ${W}2${N}) tls    ${D}— carriers inside a real TLS session${N}"
      echo "   ${W}3${N}) ws     ${D}— carriers as a WebSocket over plain HTTP${N}"
      echo "   ${W}4${N}) wss    ${D}— carriers as a WebSocket inside TLS (HTTPS, CDN-friendly)${N}"
      echo "   ${W}5${N}) xhttp  ${D}— carriers as one long HTTP POST over plain HTTP (no WebSocket)${N}"
      echo "   ${W}6${N}) xhttps ${D}— the same POST inside TLS (looks like a plain HTTPS upload, CDN-friendly)${N}"
      wask 'select' "${_r_kind:-1}"; (( WIZ_BACK )) && { warn "this is the first step"; continue; }; _r_kind="$WIZ_VAL"
      case "$_r_kind" in 2) transport=tls;; 3) transport=ws;; 4) transport=wss;; 5) transport=xhttp;; 6) transport=xhttps;; *) transport=tcpfwd;; esac
      if [[ "$transport" != "tcpfwd" ]] && ! core_at_least v4.2.3; then
        err "type ${transport} needs core v4.2.3 or newer (this server runs ${CORE_VER:-unknown}) - update the core first"
        continue
      fi
      if l4_xhttp && ! core_at_least v5.0.3; then
        err "type ${transport} needs core v5.0.3 or newer on BOTH servers (this server runs ${CORE_VER:-unknown}) - update the core first"
        continue
      fi
      hr; step=dir ;;
    dir)
      # tcpfwd: reverse is recommended; tls / ws / wss: direct (a CDN and sni_spoof live
      # there). The numbers stay the same either way, so both servers read alike.
      local _rec_r=" ${G}(recommended)${N}" _rec_d="              " _dir_def=1
      if [[ "$transport" != "tcpfwd" ]]; then _rec_r="              "; _rec_d=" ${G}(recommended)${N}"; _dir_def=2; fi
      echo; echo "Direction:"
      echo "   ${W}1${N}) reverse${_rec_r} — Kharej dials Iran; Iran listens"
      echo "   ${W}2${N}) direct ${_rec_d} — Iran dials Kharej; Kharej listens"
      echo "  ${D}Set the SAME direction on both servers.${N}"
      if [[ "$transport" != "tcpfwd" && "$cdn_rev" == "1" ]]; then
        echo "  ${D}A CDN or sni_spoof is chosen on the side that dials: direct = the Iran server,${N}"
        echo "  ${D}reverse = the Kharej server (a CDN only; sni_spoof needs direct).${N}"
      elif [[ "$transport" != "tcpfwd" ]]; then
        echo "  ${D}A CDN or sni_spoof needs direct; both are chosen on the Iran server.${N}"
      fi
      wask 'select' "${_r_dir:-$_dir_def}"; (( WIZ_BACK )) && { step=kind; continue; }
      _r_dir="$WIZ_VAL"; [[ "$WIZ_VAL" == "2" ]] && ldir="direct" || ldir="reverse"
      listens=0
      if [[ "$role" == "server" && "$ldir" == "reverse" ]] || [[ "$role" == "client" && "$ldir" == "direct" ]]; then listens=1; fi
      hr
      if l4_has_reach; then step=reach; else reach=simple; step=peerport; fi ;;
    reach)
      # How the side that dials reaches the other one. A CDN proxies HTTP only (ws / wss, not
      # the raw tls type); only the Iran edge can inject, so sni_spoof is direct-only.
      local _opts=(simple) _o _i=0 _def=1 _other=Kharej
      [[ "$ldir" == "direct" ]] || _other=Iran
      [[ "$transport" != "tls" ]] && _opts+=(cdn)
      if [[ "$ldir" == "direct" ]]; then _opts+=(spoof); [[ "$transport" != "tls" ]] && _opts+=(cdnspoof); fi
      echo "How does this server reach the ${_other} server?"
      for _o in "${_opts[@]}"; do
        _i=$((_i+1)); [[ "$_o" == "$reach" ]] && _def=$_i
        case "$_o" in
          simple)   echo "   ${W}${_i}${N}) simple ${G}(recommended)${N} ${D}— straight to the ${_other} server's IP${N}";;
          cdn)      echo "   ${W}${_i}${N}) CDN                ${D}— the ${_other} server is behind a CDN (Cloudflare, ArvanCloud, ...), reached by its domain${N}";;
          spoof)    echo "   ${W}${_i}${N}) sni_spoof          ${D}— to the Kharej IP, plus a fake allowed site name to fool the filter${N}";;
          cdnspoof) echo "   ${W}${_i}${N}) CDN + sni_spoof    ${D}— through the CDN, plus a fake allowed site name to fool the filter${N}";;
        esac
      done
      [[ "$ldir" == "direct" ]] && echo "  ${D}sni_spoof is only for internet shutdowns (when just a few sites stay open). Normal tunnel: pick 1.${N}"
      wask 'select' "$_def"; (( WIZ_BACK )) && { step=dir; continue; }
      if [[ "$WIZ_VAL" =~ ^[0-9]+$ ]] && (( WIZ_VAL >= 1 && WIZ_VAL <= ${#_opts[@]} )); then reach="${_opts[WIZ_VAL-1]}"; else reach=simple; fi
      hr; step=peerport ;;
    peerport)
      if [[ "$listens" == "1" ]]; then
        l4_http && echo "  ${D}Behind a CDN use a port it proxies (Cloudflare HTTPS: 443 2053 2083 2087 2096 8443; plain HTTP: 80 8080 8880 2052 2082 2086 2095).${N}"
        if [[ "$role" == "server" ]]; then wask_port 'carrier listen port (Kharej dials this)' "${port:-443}"; else wask_port 'carrier listen port (the Iran edge dials this)' "${port:-443}"; fi
        (( WIZ_BACK )) && { step=dir; continue; }; port="$WIZ_VAL"
      elif l4_cdn; then
        local _other=Kharej _who='the Kharej exit'
        [[ "$ldir" == "direct" ]] || { _other=Iran; _who='the Iran edge'; }
        echo "  ${D}CDN: point a PROXIED (orange cloud) record of your domain at the ${_other} server's${N}"
        echo "  ${D}IP. The domain is sent as the SNI and the Host header.${N}"
        if [[ -n "$cdn_domain" ]]; then wask 'your domain on the CDN' "$cdn_domain"; else wask_req 'your domain on the CDN (e.g. tunnel.example.com)'; fi
        (( WIZ_BACK )) && { step=reach; continue; }
        l4_is_domain "$WIZ_VAL" || { err "'${WIZ_VAL}' is not a domain name - the CDN routes by your domain"; continue; }
        cdn_domain="$WIZ_VAL"
        echo "  ${D}Optional: a clean CDN edge IP to dial instead of resolving the domain on this server.${N}"
        while :; do
          wask 'CDN edge IP to dial (blank = resolve the domain)' ""
          WIZ_VAL="$(unbracket "$WIZ_VAL")"
          (( WIZ_BACK )) || [[ -z "$WIZ_VAL" ]] || l4_is_ipv4 "$WIZ_VAL" || is_ipv6 "$WIZ_VAL" && break
          err "'${WIZ_VAL}' is not an IP address"
        done
        (( WIZ_BACK )) && continue; edge_ip="$WIZ_VAL"
        local _cdn_ports="443 2053 2083 2087 2096 8443" _cdn_def=443
        [[ "$transport" == "ws" || "$transport" == "xhttp" ]] && { _cdn_ports="80 8080 8880 2052 2082 2086 2095"; _cdn_def=80; }
        echo "  ${D}Use a port your CDN proxies (Cloudflare ${transport}: ${_cdn_ports}); the ${_other} server listens on the SAME port.${N}"
        wask_port "carrier port (${_who} listens on)" "${port:-$_cdn_def}"; (( WIZ_BACK )) && continue; port="$WIZ_VAL"
      else
        local _peer_q='peer public IP (the Iran edge; IPv4 or IPv6)' _port_q='carrier port (the Iran edge listens on)'
        [[ "$role" == "server" ]] && { _peer_q='peer public IP (the Kharej exit; IPv4 or IPv6)'; _port_q='carrier port (the Kharej exit listens on)'; }
        wask_req "$_peer_q"; (( WIZ_BACK )) && { l4_has_reach && step=reach || step=dir; continue; }
        WIZ_VAL="$(unbracket "$WIZ_VAL")"
        l4_is_ipv4 "$WIZ_VAL" || is_ipv6 "$WIZ_VAL" || l4_is_domain "$WIZ_VAL" || { err "'${WIZ_VAL}' is not an IP address (IPv4 or IPv6) or a domain name"; continue; }
        peer="$WIZ_VAL"
        is_ipv6 "$peer" && ipv6_note
        wask_port "$_port_q" "${port:-443}"; (( WIZ_BACK )) && { continue; }; port="$WIZ_VAL"
      fi
      step=profile ;;
    profile)
      wask 'tuning profile (fast | balance | resource | gaming)' "${tune_profile:-fast}"; (( WIZ_BACK )) && { step=peerport; continue; }; tune_profile="$WIZ_VAL"
      step=workers ;;
    workers)
      wask 'workers (0 = auto)' "${workers:-0}"; (( WIZ_BACK )) && { step=profile; continue; }; workers="$WIZ_VAL"; [[ "$workers" =~ ^[0-9]+$ ]] || workers=0
      step=swin ;;
    swin)
      core_at_least v4.1.0 || { step=pool; continue; }   # older cores have no stream window
      local _cm _mem; _cm="$(detect_cpu_mem)"; _mem="${_cm#* }"
      echo "  ${D}stream window = how fast ONE user connection may go (MB): speed = window / ping.${N}"
      echo "  ${D}0 = auto from this box's RAM (${_mem}MB): 1GB=8, 2GB=16, 4GB=32, 8GB+=64.${N}"
      echo "  ${D}This server's value sets the speed TOWARD it (Iran = download, Kharej = upload).${N}"
      wask 'stream window MB (0 = auto)' "${swin:-0}"; (( WIZ_BACK )) && { step=workers; continue; }; swin="$WIZ_VAL"
      [[ "$swin" =~ ^[0-9]+$ && "$swin" -le 256 ]] || swin=0
      step=pool ;;
    pool)
      echo "  ${D}pool = the fixed number of carrier connections; every user is multiplexed${N}"
      echo "  ${D}over them. Set the SAME value on both servers.${N}"
      wask 'pool (carrier connections)' "${pool:-2}"; (( WIZ_BACK )) && { core_at_least v4.1.0 && step=swin || step=workers; continue; }; pool="$WIZ_VAL"; [[ "$pool" =~ ^[0-9]+$ && "$pool" -ge 1 ]] || pool=2
      step=header ;;
    header)
      if [[ "$transport" != "tcpfwd" ]]; then
        # tls / ws / wss / xhttp / xhttps open with their own handshake, never a custom header.
        l4hdr=""; [[ "$transport" == "tls" ]] && step=tlsopt || step=ws; continue
      fi
      echo "  ${D}header = how each carrier opens on the wire. Set the SAME on both servers.${N}"
      echo "   ${W}0${N}) none            ${D}— plain tcp${N}"
      echo "   ${W}1${N}) PGprotocol-NUM1 ${D}— custom header${N}"
      echo "   ${W}2${N}) PGprotocol-NUM2 ${D}— custom header 2${N}"
      echo "   ${W}3${N}) PGprotocol-NUM3 ${D}— custom header 3${N}"
      wask 'header' "${_r_hdr:-3}"; (( WIZ_BACK )) && { step=pool; continue; }; _r_hdr="$WIZ_VAL"
      case "$_r_hdr" in 1) l4hdr="PGprotocol-NUM1";; 2) l4hdr="PGprotocol-NUM2";; 3) l4hdr="PGprotocol-NUM3";; *) l4hdr="";; esac
      step=algo ;;
    ws)
      # The HTTP wraps' request path (ws / wss: the upgrade, xhttp / xhttps: the POST).
      if l4_xhttp; then
        echo "  ${D}xhttp: each carrier is one long  POST <path>  whose body streams the data both ways.${N}"
        echo "  ${D}Set the SAME path on both servers. Anything else gets a plain 404.${N}"
        wask 'HTTP POST path' "${xh_path:-/xhttp}"; (( WIZ_BACK )) && { step=pool; continue; }; xh_path="$WIZ_VAL"
        [[ "$xh_path" == /* ]] || xh_path="/${xh_path}"
        # CDN-compatible (xhttp_cdn): a CDN buffers one endless chunked POST, so through a CDN
        # each carrier must instead be a long GET download + short bounded POST uploads. BOTH
        # servers must agree. Needs core v5.0.3+ (xhttp itself is already gated there).
        if l4_cdn; then
          xh_cdn=y
          echo "  ${D}Through a CDN, xhttp uses the two-connection CDN-compatible mode automatically (xhttp_cdn).${N}"
        elif [[ "$listens" == "1" ]]; then
          echo "  ${D}CDN-compatible mode — turn ON if the OTHER server reaches this one through a CDN${N}"
          echo "  ${D}(Cloudflare, ArvanCloud…). It MUST match the other server's choice.${N}"
          wyn 'xhttp CDN-compatible mode (the other side is behind a CDN)? (y/N)' "${xh_cdn:-n}"; (( WIZ_BACK )) && continue; xh_cdn="$WIZ_VAL"
        else
          echo "  ${D}CDN-compatible mode — a long GET download + short POST uploads instead of one endless${N}"
          echo "  ${D}POST. Only needed through a CDN; leave off for a direct xhttp tunnel. Match both servers.${N}"
          wyn 'xhttp CDN-compatible mode? (y/N)' "${xh_cdn:-n}"; (( WIZ_BACK )) && continue; xh_cdn="$WIZ_VAL"
        fi
      else
        echo "  ${D}WebSocket: each carrier opens with  GET <path>  + Upgrade: websocket.${N}"
        echo "  ${D}Set the SAME path on both servers. Anything else gets a plain 404.${N}"
        wask 'WebSocket path' "${ws_path:-/ws}"; (( WIZ_BACK )) && { step=pool; continue; }; ws_path="$WIZ_VAL"
        [[ "$ws_path" == /* ]] || ws_path="/${ws_path}"
      fi
      step=tlsopt ;;
    tlsopt)
      # The SNI and the fingerprint are read only by the side that dials: the listening side
      # answers with its own certificate. Through a CDN the SNI is the domain, so only the
      # fingerprint is left to ask.
      if ! l4_tlsopt; then
        [[ "$listens" == "1" ]] && echo "  ${D}The SNI, the Host, a CDN and sni_spoof are set on the other server (the side that dials).${N}"
        step=spoofopt; continue
      fi
      if ! l4_cdn; then
        echo "  ${D}SNI = the site name inside the REAL connection. The other server ignores it, so any${N}"
        echo "  ${D}name works - just press Enter.$(l4_spoof && echo " (The fake name for sni_spoof is asked next.)")${N}"
        wask 'SNI of the real connection' "${tls_sni:-www.cloudflare.com}"; (( WIZ_BACK )) && { l4_http && step=ws || step=pool; continue; }; tls_sni="$WIZ_VAL"
      fi
      echo "  uTLS fingerprint (the browser this server's TLS hello copies):"
      echo "   ${W}1${N}) chrome ${G}(recommended)${N}   ${W}2${N}) firefox   ${W}3${N}) safari   ${W}4${N}) edge   ${W}5${N}) ios"
      wask 'select' "${_r_fp:-1}"; (( WIZ_BACK )) && { l4_cdn && step=ws; continue; }; _r_fp="$WIZ_VAL"
      case "$_r_fp" in 2) tls_fp=firefox;; 3) tls_fp=safari;; 4) tls_fp=edge;; 5) tls_fp=ios;; *) tls_fp=chrome;; esac
      step=spoofopt ;;
    spoofopt)
      # sni_spoof: the Iran edge (the dialing side of a direct tunnel) sends one forged opening
      # carrying an ALLOWED domain before each carrier's real handshake.
      l4_spoof || { step=algo; continue; }
      echo "  ${B}sni_spoof - the FAKE name${N}"
      echo "  ${D}Before each connection this server first sends a fake packet with an ALLOWED site name.${N}"
      echo "  ${D}The filter reads that name and lets the connection through; your server throws the${N}"
      echo "  ${D}fake packet away, and the real connection then follows as usual.${N}"
      echo "  ${D}Give sites that stay OPEN during a shutdown$(l4_cdn && echo " and are on the SAME CDN as your domain").${N}"
      echo "  ${D}Several: comma separated - each connection takes the next one.${N}"
      wask 'fake allowed site name(s)' "${spoof_names:-www.speedtest.net}"
      (( WIZ_BACK )) && { l4_tlsopt && step=tlsopt || step=ws; continue; }; spoof_names="$WIZ_VAL"
      echo "  ${D}TTL of the fake packet. 0 = normal (recommended). 6-12 = it dies on the way, before${N}"
      echo "  ${D}reaching your server (only if the filter sits close to this server).${N}"
      wask 'fake packet TTL' "${spoof_ttl:-0}"; (( WIZ_BACK )) && { continue; }; spoof_ttl="$WIZ_VAL"; [[ "$spoof_ttl" =~ ^[0-9]+$ && "$spoof_ttl" -ge 0 && "$spoof_ttl" -le 255 ]] || spoof_ttl=0
      echo "  ${D}If sending the fake packet fails: n = connect without it (recommended), y = drop that connection.${N}"
      wyn 'strict: drop a connection whose fake packet failed? (y/N)' "${spoof_strict:-n}"; (( WIZ_BACK )) && { continue; }; spoof_strict="$WIZ_VAL"
      step=algo ;;
    algo)
      # tls / wss / xhttps: the TLS already protects the wire, so the default is none (the PSK
      # still authenticates the carriers and the license). tcpfwd / ws / xhttp: aes-256-gcm.
      local algo_def="aes-256-gcm"
      if [[ "$transport" == "tls" || "$transport" == "wss" || "$transport" == "xhttps" ]]; then
        algo_def="none"
        echo "  ${D}none = no second encryption on the data (the TLS already covers it). The PSK${N}"
        echo "  ${D}still authenticates the carriers and the license. Set the SAME on both servers.${N}"
      else
        echo "  ${D}none = the user data crosses the wire unencrypted (the PSK still authenticates${N}"
        echo "  ${D}the carriers and the license). Set the SAME on both servers.${N}"
      fi
      wask 'encryption (aes-256-gcm | chacha20-poly1305 | none)' "${algo:-$algo_def}"
      if (( WIZ_BACK )); then
        if l4_spoof; then step=spoofopt
        elif l4_tlsopt; then step=tlsopt
        elif l4_http; then step=ws
        elif [[ "$transport" == "tcpfwd" ]]; then step=header
        else step=pool; fi
        continue
      fi
      algo="$WIZ_VAL"
      case "$algo" in aes-256-gcm|chacha20-poly1305|none) ;; *) algo="$algo_def";; esac
      if [[ "$algo" == "none" ]] && ! core_at_least v4.2.3; then
        err "encryption none needs core v4.2.3 or newer - update the core first"; algo=""; continue
      fi
      step=health ;;
    health)
      cn_health; (( WIZ_BACK )) && { step=algo; continue; }
      step=psk ;;
    psk)
      cn_psk; (( WIZ_BACK )) && { step=health; continue; }
      step=fwdlic ;;
    fwdlic)
      if [[ "$role" == "server" ]]; then
        local allow_udp=n
        if core_at_least v6.2.0; then allow_udp=y; fi
        echo "  Forward local ports to the foreign server. Default destination: 127.0.0.1."
        read_forward_ports L4 "$allow_udp" || { err "Input ended. No configuration saved."; return 1; }
        (( WIZ_BACK )) && { step=psk; continue; }
      else
        wask 'license key' "${lic_key:-pengucloud}"; (( WIZ_BACK )) && { step=psk; continue; }; lic_key="$WIZ_VAL"
        lic_block="[license]
key = \"${lic_key}\"
"
      fi
      break ;;
    esac
  done

  mkdir -p "$INSTALL_DIR"
  local conf="${INSTALL_DIR}/${id}.toml"
  if [[ "$side" == 1 && -z "$fwd_block" ]]; then err "No forwarding ports. Configuration not saved."; pause; return 1; fi
  local tmpconf
  tmpconf="$(mktemp "$INSTALL_DIR/.config.XXXXXX")" || { err "Cannot create a configuration in $INSTALL_DIR."; pause; return 1; }
  {
    echo "[transport]"
    echo "type = \"${transport}\""
    echo "mode = \"${role}\""
    # Through a CDN the edge dials the clean edge IP (or the domain, resolved here) and sends
    # the domain as the SNI and the Host; otherwise the Host is left to the core (= the SNI).
    if [[ "$listens" == "1" ]]; then echo "listen = \"0.0.0.0:${port}\""
    elif l4_cdn; then echo "remote = \"$(hostport "${edge_ip:-$cdn_domain}" "$port")\""
    else echo "remote = \"$(hostport "$peer" "$port")\""; fi
    echo "pool_connection = ${pool}"
    [[ -n "$l4hdr" ]] && echo "l4_header = \"${l4hdr}\""
    if l4_tlsopt; then
      if l4_cdn; then echo "sni = \"${cdn_domain}\""; else echo "sni = \"${tls_sni:-www.cloudflare.com}\""; fi
      echo "tls_fingerprint = \"${tls_fp:-chrome}\""
    fi
    if [[ "$transport" == "ws" || "$transport" == "wss" ]]; then
      echo "ws_path = \"${ws_path:-/ws}\""
      l4_cdn && echo "ws_host = \"${cdn_domain}\""
    fi
    if l4_xhttp; then
      echo "xhttp_path = \"${xh_path:-/xhttp}\""
      l4_cdn && echo "xhttp_host = \"${cdn_domain}\""
      [[ "$xh_cdn" == "y" ]] && echo "xhttp_cdn = true"
    fi
    [[ "$ldir" == "direct" ]] && echo "l4_direction = \"direct\""
    if l4_spoof; then
      echo "sni_spoof = true"
      echo "sni_spoof_names = \"${spoof_names}\""
      [[ "${spoof_ttl:-0}" != "0" ]] && echo "sni_spoof_ttl = ${spoof_ttl}"
      [[ "$spoof_strict" == "y" ]] && echo "sni_spoof_strict = true"
    fi
    echo ""
    echo "[tun]"
    echo "health_port = ${health}"
    echo ""
    echo "[security]"
    if [[ "$algo" == "none" ]]; then
      echo "# encryption none: the user data is not sealed again; the PSK below still"
      echo "# authenticates the carriers and the license."
      echo "enable_encryption = false"
    else
      echo "enable_encryption = true"
      echo "algorithm = \"${algo}\""
    fi
    echo "psk = \"${psk}\""
    echo ""
    if [[ -n "$lic_block" ]]; then printf '%s\n' "$lic_block"; fi
    echo "[health]"
    echo "heartbeat_interval = 10"
    echo "heartbeat_timeout = 25"
    echo ""
    echo "[tuning]"
    echo "auto_tuning = true"
    echo "profile = \"${tune_profile}\""
    echo "workers = ${workers}"
    echo "stream_window = ${swin:-0}"
    echo ""
    echo "[logging]"
    echo "level = \"info\""
    if [[ -n "$fwd_block" ]]; then echo ""; printf '%s\n' "$fwd_block"; fi
    echo "# End of configuration"
  } > "$tmpconf" || { rm -f "$tmpconf"; err "Cannot write configuration. Check disk space and permissions."; pause; return 1; }
  save_config "$tmpconf" "$conf" || { rm -f "$tmpconf"; pause; return 1; }

  cat > "${SERVICE_DIR}/$(svc_of "$id").service" <<EOF || { err "Could not write the service file. Check $SERVICE_DIR permissions and disk space."; pause; return 1; }
[Unit]
Description=pengutunnel ${id} (${transport}/${role})
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=0
[Service]
Type=simple
ExecStartPre=-/bin/sh -c 'truncate -s 0 $(log_of "$id")'
ExecStart=${BIN_PATH} -config ${conf}
Restart=on-failure
RestartSec=2
TimeoutStopSec=10
LimitNOFILE=1048576
StandardOutput=append:$(log_of "$id")
StandardError=append:$(log_of "$id")
[Install]
WantedBy=multi-user.target
EOF
  start_configured_service "$id" "${role}/${transport}, ${ldir}"
  echo "  ${D}config: ${conf}   log: $(log_of "$id")${N}"
  if [[ "$ldir" == "direct" ]]; then
    echo "  ${D}Direct mode requires port ${port} to be reachable on the foreign server.${N}"
  fi
  pause
}

pick_tunnel(){
  local ids=(); mapfile -t ids < <(list_ids)
  [[ ${#ids[@]} -gt 0 ]] || { warn "no tunnels installed"; pause; return 1; }
  echo "Existing tunnels:"; local i=1
  for id in "${ids[@]}"; do
    local cf; cf="$(conf_of "$id")"
    local role; role="$(sed -n -e 's/^role: *//p' -e 's/^mode *= *"\([^"]*\)".*/\1/p' "$cf" 2>/dev/null | head -1)"
    [[ -n "$role" ]] || { grep -q '^auth' "$cf" 2>/dev/null && role="hysteria"; }
    echo "  ${W}${i}${N}) ${role:-?} (id: ${id})  $(systemctl is-active "$(svc_of "$id")" 2>/dev/null)"
    ((i++))
  done
  local ch; ch="$(ask 'select (0 to return)' '0')"
  [[ "$ch" =~ ^[0-9]+$ && "$ch" -ge 1 && "$ch" -le ${#ids[@]} ]] || return 1
  PICKED="${ids[$((ch-1))]}"; return 0
}

manage_menu(){
  banner
  pick_tunnel || return
  local id="$PICKED" svc; svc="$(svc_of "$id")"
  while true; do
    banner
    echo "Manage tunnel ${W}${id}${N}  (${G}$(systemctl is-active "$svc")${N})"; hr
    echo "  ${W}1${N}) Remove this tunnel"
    echo "  ${W}2${N}) Restart this tunnel"
    echo "  ${W}3${N}) View service logs"
    echo "  ${W}4${N}) View service status"
    echo "  ${W}0${N}) Back"
    hr
    case "$(ask 'choose' '')" in
      1) if remove_unit "$id" && find "$INSTALL_DIR" -maxdepth 1 \( -name "${id}.toml" -o -name "${id}.yaml" -o -name "${id}.log" \) -delete && systemctl daemon-reload; then
           ok "Removed service and files for ${id}."
         else
           err "Removal incomplete for $id. Check systemctl status $svc and files in $INSTALL_DIR."
         fi
         pause; return ;;
      2) if systemctl restart "$svc" && systemctl is-active --quiet "$svc"; then ok "Restart requested. Check the connection in menu 3."; else err "Could not restart $id. Check the service logs in menu 2."; fi; pause ;;
      3) view_logs "$id" "$svc" ;;
      4) systemctl status "$svc" --no-pager -l 2>&1 | head -20; pause ;;
      0) return ;;
    esac
  done
}

fmt_dur(){
  local s=$1 d h m; d=$((s/86400)); h=$((s%86400/3600)); m=$((s%3600/60)); s=$((s%60))
  if ((d)); then echo "${d}d ${h}h"; elif ((h)); then echo "${h}h ${m}m"; elif ((m)); then echo "${m}m ${s}s"; else echo "${s}s"; fi
}
stop_reason(){
  local lf line
  lf="$(systemctl cat "$1" 2>/dev/null | sed -n 's/^StandardOutput=[a-z]*://p' | tail -1)"
  if [[ -f "$lf" ]]; then line="$(tail -n 500 "$lf" | awk '/──────/{s=""} /⛔/{s=$0} END{print s}')"
  else line="$(journalctl -u "$1" -n 500 --no-pager -o cat 2>/dev/null | awk '/──────/{s=""} /⛔/{s=$0} END{print s}')"; fi
  [[ -n "$line" ]] || return 0
  line="${line#*⛔}"; line="${line%% — *}"
  echo "${line# }"
}
print_tun_mtu(){
  local js="$1" val mode wg path label
  val="$(sed -n 's/.*"tun_mtu":[[:space:]]*\([0-9][0-9]*\).*/\1/p' <<<"$js")"
  [[ -n "$val" ]] || return 0
  mode="$(sed -n 's/.*"mtu_status":[[:space:]]*"\([a-z]*\)".*/\1/p' <<<"$js")"
  wg="$(sed -n 's/.*"wireguard_ipv4_mtu":[[:space:]]*\([0-9][0-9]*\).*/\1/p' <<<"$js")"
  path="$(sed -n 's/.*"path_mtu":[[:space:]]*\([0-9][0-9]*\).*/\1/p' <<<"$js")"
  case "$mode" in
    verified) label="Auto"; [[ -z "$path" ]] || label+=", path $path" ;;
    pending)  label="Auto, path unconfirmed" ;;
    stream)   label="Auto, stream" ;;
    local)    label="Auto, local estimate" ;;
    *)        label="Manual" ;;
  esac
  printf '      %-12s %s\n' "TUN MTU" "$val ($label)"
  if [[ -n "$wg" ]]; then printf '      %-12s %s\n' "WG IPv4 max" "$wg"; fi
}
status_all(){
  banner
  local ids=(); mapfile -t ids < <(list_ids)
  [[ ${#ids[@]} -gt 0 ]] || { warn "no tunnels"; pause; return; }
  echo "${W}Tunnel status${N}"; hr
  local id
  for id in "${ids[@]}"; do
    local carriers reported_peers svc cf tn tunip h js st alive peers transport up why iface peer lport
    svc="$(svc_of "$id")"; cf="$(conf_of "$id")"
    tn="$(sed -n -e 's/^ *name *= *"\([^"]*\)".*/\1/p' -e 's/.*name: *\([A-Za-z0-9_-]*\).*/\1/p' "$cf" 2>/dev/null | head -1)"
    tunip="$(ip -br addr show "${tn:-peng$id}" 2>/dev/null | awk '{print $3}')"
    h="$(sed -n -e 's/^health_port *= *\([0-9][0-9]*\).*/127.0.0.1:\1/p' -e 's/.*listen: *"\(127[^"]*\)".*/\1/p' "$cf" 2>/dev/null | head -1)"
    st="$(systemctl is-active "$svc" 2>/dev/null)"
    js=""; [[ "$st" == "active" && -n "$h" ]] && js="$(curl -s --max-time 2 "http://${h}/health" 2>/dev/null)"
    alive="$(sed -n 's/.*"alive":\([a-z]*\).*/\1/p' <<<"$js")"
    peers="$(sed -n 's/.*"peers":\([0-9]*\).*/\1/p' <<<"$js")"
    carriers="$(sed -n 's/.*"connected_carriers":\([0-9][0-9]*\).*/\1/p' <<<"$js")"
    reported_peers="$peers"
    if [[ -n "$carriers" ]]; then peers="$carriers"; fi
    transport="$(sed -n 's/.*"transport":"\([^"]*\)".*/\1/p' <<<"$js")"
    up="$(sed -n 's/.*"uptime_s":\([0-9]*\).*/\1/p' <<<"$js")"
    case "$st" in
      active)
        printf '  %s%-14s%s %s● running%s   %s\n' "$W" "$id" "$N" "$G" "$N" "${D}${transport}${N}"
        if [[ "$h" == "127.0.0.1:0" ]]; then
          printf '      %-12s %s\n' "connection" "Health check disabled. See the service logs in menu 2."
        elif [[ -z "$js" ]]; then
          # Core v5.0.1+: a failed license / core check holds the next start (it never stops
          # for good); the reason is the last ⛔ line since the last full start.
          why="$(stop_reason "$svc")"
          if [[ -n "$why" ]]; then printf '      %-12s %s\n' "connection" "${Y}Last reported issue${N} — ${why}"
          else printf '      %-12s %s\n' "connection" "${Y}Health check unavailable. Check health_port and the service logs in menu 2.${N}"; fi
        elif [[ "$alive" == "false" && "$js" == *'"no_peer_traffic":true'* ]]; then
          printf '      %-12s %s\n' "connection" "${R}Not connected. No traffic received from the peer. Check both services, firewalls and the protocol on both servers.${N}"
        elif [[ "$js" == *'"proof_rejected":true'* ]]; then
          printf '      %-12s %s\n' "connection" "${R}License proof rejected. Check both servers' logs and clocks.${N}"
        elif [[ "$js" == *'"tun_mismatch":true'* ]]; then
          printf '      %-12s %s\n' "connection" "${R}Tunnel address mismatch. Check [tun] on both servers.${N}"
        elif [[ "$js" == *'"link_stale":true'* ]]; then
          printf '      %-12s %s\n' "connection" "${R}No reply from the peer. Check traffic in both directions.${N}"
        elif [[ "$carriers" == 0 && ( "$alive" == "true" || ( "$alive" == "false" && "$reported_peers" -gt 0 ) ) ]]; then
          printf '      %-12s %s\n' "connection" "${Y}Reconnecting. No active peer links.${N}"
        elif [[ "$alive" == "true" && ( "$js" == *'"data_blocked":true'* || "$js" == *'"handshake_pending":true'* ) ]]; then
          # Older cores can set data_blocked on a silent datagram socket.
          printf '      %-12s %s\n' "connection" "${Y}Waiting for tunnel handshake. Check traffic in both directions and both servers' logs.${N}"
        elif [[ "$alive" == "true" && "$peers" -gt 0 && "$js" == *'"link_monitored":true'* && "$js" != *'"link_confirmed":true'* ]]; then
          printf '      %-12s %s\n' "connection" "${Y}Waiting for peer confirmation. Check both servers' logs if this continues.${N}"
        elif [[ "$alive" == "true" && -n "$peers" && "$peers" -gt 0 ]]; then
          local label="${peers} open link"
          [[ "$peers" == 1 ]] || label+="s"
          if [[ "$js" == *'"link_confirmed":true'* ]]; then
            label="Connected · $label"
          fi
          printf '      %-12s %s\n' "connection" "${G}${label}${N}"
        elif [[ "$alive" == "false" && ( "$js" == *'"starting":true'* || ( "$js" != *'"starting":'* && -n "$up" && "$up" -lt 30 ) ) ]]; then
          printf '      %-12s %s\n' "connection" "${Y}Waiting for the peer. Check again shortly.${N}"
        elif [[ "$alive" != "false" ]]; then
          printf '      %-12s %s\n' "connection" "${Y}Unexpected health response. Check health_port and the installed core.${N}"
        else
          printf '      %-12s %s\n' "connection" "${R}Not connected${N}. Check both services and firewalls. If this continues, try a different protocol on both servers."
        fi
        print_tun_mtu "$js"
        [[ -n "$up" ]] && printf '      %-12s %s\n' "uptime" "$(fmt_dur "$up")"
        ;;
      activating)
        printf '  %s%-14s%s %s◌ starting%s\n' "$W" "$id" "$N" "$Y" "$N" ;;
      *)
        printf '  %s%-14s%s %s○ stopped%s\n' "$W" "$id" "$N" "$R" "$N"
        why="$(stop_reason "$svc")"
        [[ -n "$why" ]] && printf '      %-12s %s\n' "reason" "$why"
        case "$why" in
          *"times in a row"*|*"the proof is for"*)
            printf '      %-12s %s\n' "fix" "correct the license, then menu 2 → Restart this tunnel" ;;
          *)
            if systemctl is-active --quiet "${KP_UNIT}.timer" 2>/dev/null; then printf '      %-12s %s\n' "" "${D}Keepalive timer active. Check menu 2 if the service stays stopped.${N}"
            elif [[ "$why" == *"older than the required minimum"* ]]; then printf '      %-12s %s\n' "fix" "update the core on the other server, then menu 2 → Restart this tunnel"
            else printf '      %-12s %s\n' "fix" "menu 2 → Restart this tunnel"; fi ;;
        esac
        ;;
    esac
    local peerlabel="peer IP" streams
    if [[ "$js" == *'"peer_ips":'* ]]; then
      peer="$(sed -n 's/.*"peer_ips":"\([0-9a-fA-F:.,]*\)".*/\1/p' <<<"$js")"
      streams="$(sed -n 's/.*"open_streams":\([0-9][0-9]*\).*/\1/p' <<<"$js")"
      [[ -z "$peer" ]] || printf '      %-12s %s\n' "peer IP" "$peer"
      [[ -z "$streams" ]] || printf '      %-12s %s\n' "streams" "$streams"
    else
    peer="$(_peer_ip "$cf")"
    if [[ -z "$peer" ]]; then
      # A listener with no configured remote: show whoever is actually connected to the
      # carrier listen port (an established TCP carrier: tcp tun / tcpfwd / tls / ws / wss /
      # xhttp). Raw icmp/ipip/gre carry dst_ip in the config, so they never reach here.
      peerlabel="TCP address"
      lport="$(sed -n 's/^ *listen *= *"[^"]*:\([0-9][0-9]*\)".*/\1/p' "$cf" 2>/dev/null | head -1)"
      [[ -n "$lport" ]] && peer="$(ss -tnH "sport = :${lport}" 2>/dev/null | awk '$1=="ESTAB"{print $5}' | _peer_host | sort -u | paste -sd, -)"
    fi
    [[ -n "$peer" ]] && printf '      %-12s %s\n' "$peerlabel" "$peer"
    fi
    # The tun device name — only for an L3 (tun) tunnel, where the interface exists.
    iface="${tn:-peng$id}"
    ip link show "$iface" &>/dev/null && printf '      %-12s %s\n' "interface" "$iface"
    [[ -n "$tunip" ]] && printf '      %-12s %s\n' "tunnel IP" "$tunip"
    echo
  done
  pause
}

bundle_update(){
  banner
  echo "This bundle pins core v10.0.7 and menu v$SCRIPT_VERSION."
  echo "Run the latest run.sh from theneet0/PenguTunnel on both peers or install a new release ZIP."
  pause
}
update_core(){ bundle_update; }
update_script(){ bundle_update; }

AU_UNIT="pengu-core-autoupdate"
AU_SCRIPT="${INSTALL_DIR}/autoupdate.sh"
AU_LOG="${INSTALL_DIR}/autoupdate.log"
KP_UNIT="pengu-tunnel-keeper"
KP_SCRIPT="${INSTALL_DIR}/keeper.sh"
KP_LOG="${INSTALL_DIR}/keeper.log"
au_enabled(){ systemctl is-enabled "${AU_UNIT}.timer" >/dev/null 2>&1; }
au_disable(){
  rm -f /run/systemd/system/pengu-core-autoupdate.{service,timer}.d/60-pengu-sync.conf
  systemctl disable --now "${AU_UNIT}.timer" "${KP_UNIT}.timer" >/dev/null 2>&1
  rm -f "${SERVICE_DIR}/${AU_UNIT}.timer" "${SERVICE_DIR}/${AU_UNIT}.service" "$AU_SCRIPT" "${INSTALL_DIR}/autoupdate.failed" \
        "${SERVICE_DIR}/${KP_UNIT}.timer" "${SERVICE_DIR}/${KP_UNIT}.service" "$KP_SCRIPT"
  systemctl daemon-reload
}
au_running(){ systemctl is-active --quiet "${AU_UNIT}.timer" 2>/dev/null; }
au_status(){
  if au_enabled; then
    if au_running; then echo "${G}ON${N}"
    else echo "${Y}Enabled, timer stopped${N}"; fi
  elif au_running; then echo "${Y}Running until reboot${N}"
  else echo "${R}OFF${N}"; fi
}
auto_update_menu(){ bundle_update; }

remove_unit(){
  local id="$1" svc
  svc="$(svc_of "$id")"
  if ! systemctl disable --now "$svc" 2>/dev/null; then
    [[ ! -e "$SERVICE_DIR/$svc.service" ]] && ! systemctl is-active --quiet "$svc" || return 1
  fi
  rm_icmp_rule "$id" || :  # reports firewall failures separately from service removal
  find "$SERVICE_DIR" -maxdepth 1 -name "$svc.service" -delete
}
remove_core(){
  local id failed=0
  banner
  if [[ "$(ask_yn 'remove ALL tunnels + core? (y/n)' 'n')" == "y" ]]; then
    au_disable || failed=1
    for id in $(list_ids); do
      remove_unit "$id" || { err "Could not remove the service for $id."; failed=1; }
    done
    systemctl daemon-reload || failed=1
    if (( ! failed )) && find "$INSTALL_DIR" -mindepth 1 -delete; then
      ok "Removed the core and tunnel files."
    else
      err "Removal incomplete. Check systemd services and files in $INSTALL_DIR before retrying."
    fi
  fi
  pause
}

_ipl_enable(){
  local id="$1" conf="$2" mode peerip port
  if systemctl is-active x-ui >/dev/null 2>&1; then mode="watcher"; ok "x-ui detected on THIS server → role WATCHER (reads fail2ban, pushes bans)";
  else mode="enforcer"; ok "x-ui is not running here → role ENFORCER (applies iptables bans at the ingress)"; fi
  if [[ "$(ask_yn "  use role '${mode}' for this server? (y/n)" 'y')" != "y" ]]; then
    [[ "$mode" == "watcher" ]] && mode="enforcer" || mode="watcher"
  fi
  peerip="$(_peer_ip "$conf")"
  wask_port 'control port' 1055
  (( WIZ_BACK )) && return 0
  port="$WIZ_VAL"
  strip_block "$conf" "xui_iplimit" || { err "Could not edit $conf. Check file permissions and disk space."; pause; return 1; }
  {
    echo ""
    echo "[xui_iplimit]"
    echo "enabled = true"
    echo "mode = \"${mode}\""
    echo "control_port = ${port}"
    if [[ "$mode" == "watcher" ]]; then
      local jail sa; jail="$(ask 'fail2ban jail to mirror' '3x-ipl')"
      sa="$peerip"; [[ -n "$sa" ]] || sa="$(ask_req 'ingress (Iran) public IP')"
      echo "jail = \"${jail}\""
      echo "poll_interval = 3"
      echo "server_addr = \"$(hostport "$(unbracket "$sa")" "$port")\""
      systemctl is-active fail2ban >/dev/null 2>&1 || warn "fail2ban is not active here — the watcher needs it (x-ui installs it)"
    else
      [[ -n "$peerip" ]] && echo "peer_ip = \"${peerip}\""
      echo "max_ban_minutes = 45"
      command -v iptables >/dev/null 2>&1 || warn "iptables not found — the enforcer needs it"
    fi
  } >> "$conf" || { err "Could not save $conf. Check disk space and review the file before restarting."; pause; return 1; }
  _ipl_restart "$id" || { pause; return 1; }
  ok "x-ui ip-limit ${W}${mode}${N} enabled on ${id} — $(systemctl is-active "$(svc_of "$id")")"
  echo "  ${D}Now enable the OTHER role on the other server (x-ui side = watcher, ingress = enforcer).${N}"
  pause
}
_ipl_restart(){
  local svc
  svc="$(svc_of "$1")"
  if ! systemctl restart "$svc" || ! systemctl is-active --quiet "$svc"; then
    err "Settings saved, but $1 did not restart successfully. Check the service logs in menu 2."
    return 1
  fi
}
_ipl_disable(){
  local id="$1" conf="$2"
  _ipl_enabled "$conf" || { warn "already disabled for ${id}"; pause; return; }
  strip_block "$conf" "xui_iplimit" || { err "Could not edit $conf. Check file permissions and disk space."; pause; return 1; }
  _ipl_restart "$id" || { pause; return 1; }
  ok "x-ui ip-limit disabled on ${id} — $(systemctl is-active "$(svc_of "$id")")"
  pause
}
_ipl_status(){
  local id="$1" conf="$2"
  banner
  echo "  ${B}x-ui IP-limit status — ${W}${id}${N}"; echo
  if ! _ipl_enabled "$conf"; then echo "  ${D}disabled for this tunnel${N}"; pause; return; fi
  local mode port; mode="$(_ipl_field "$conf" mode)"; port="$(_ipl_field "$conf" control_port)"
  echo "  mode         : ${W}${mode}${N}"
  echo "  control_port : ${port}"
  if [[ "$mode" == "watcher" ]]; then
    echo "  jail         : $(_ipl_field "$conf" jail)"
    echo "  server_addr  : $(_ipl_field "$conf" server_addr)"
    echo; echo "  ${B}fail2ban jail banned (source of truth):${N}"
    fail2ban-client status "$(_ipl_field "$conf" jail)" 2>/dev/null | sed -n 's/.*Banned IP list:[[:space:]]*/    /p' || warn "Could not read the fail2ban jail. Check the jail name and service."
  else
    echo "  peer_ip      : $(_ipl_field "$conf" peer_ip)"
    echo; echo "  ${B}currently blocked at ingress (iptables ${W}PENGU-BANSYNC${N}${B}):${N}"
    local rules listeners
    if rules="$(iptables -S PENGU-BANSYNC 2>/dev/null)"; then
      awk '$1=="-A" && / -j DROP( |$)/ { for(i=3;i<NF;i++) if($i=="-s"){ print "    " $(i+1); n++; break } }
           END {print "  total blocked: " n+0}' <<< "$rules"
    else
      warn "Blocked IP count unavailable. Check the PENGU-BANSYNC chain and iptables permissions."
    fi
    if ! listeners="$(ss -tlnH "sport = :${port}" 2>/dev/null)"; then
      warn "Could not check TCP control port ${port}."
    elif [[ -n "$listeners" ]]; then
      echo "  TCP listener : $(awk 'NR==1{print $4}' <<< "$listeners")"
    elif _is_l4 "$conf"; then
      echo "  No TCP control listener. L4 normally sends bans inside the tunnel."
    else
      warn "No listener on TCP control port ${port}. Check the tunnel and IP-limit service."
    fi
  fi
  echo; echo "  ${B}recent bansync log:${N}"
  grep -aE 'bansync|ip-limit|🛡|👁' "${INSTALL_DIR}/${id}.log" 2>/dev/null | tail -n 12 | sed 's/^/    /' || true
  pause
}
xui_iplimit_menu(){
  banner
  local ids=(); mapfile -t ids < <(list_ids)
  [[ ${#ids[@]} -gt 0 ]] || { warn "no tunnels — configure one first"; pause; return; }
  echo "  ${B}x-ui IP-limit ban sync${N}"
  echo "  ${D}Blocks a user on the INGRESS when x-ui's per-user IP limit bans them on the exit${N}"
  echo "  ${D}side — otherwise the ban is useless because traffic arrives via the tunnel.${N}"; echo
  local i=1 id
  for id in "${ids[@]}"; do
    local c st; c="$(conf_of "$id")"; st="${D}off${N}"; _ipl_enabled "$c" && st="${G}on ($(_ipl_field "$c" mode))${N}"
    echo "  ${W}${i}${N}) ${id}   [${st}]   $(systemctl is-active "$(svc_of "$id")" 2>/dev/null)"
    i=$((i+1))
  done
  local sel; sel="$(ask 'select tunnel #' '1')"
  [[ "$sel" =~ ^[1-9][0-9]{0,8}$ && "$sel" -le ${#ids[@]} ]] || return 1
  id="${ids[$((sel-1))]}"
  local conf; conf="$(conf_of "$id")"; [[ -f "$conf" ]] || { err "config not found for ${id}"; pause; return; }
  while true; do
    banner
    local cur="${D}disabled${N}"; _ipl_enabled "$conf" && cur="${G}enabled (mode: $(_ipl_field "$conf" mode))${N}"
    echo "  ${B}x-ui IP-limit — tunnel ${W}${id}${N}   [${cur}]"; echo
    echo "  ${G}1) Enable / reconfigure${N}"
    echo "  ${R}2) Disable${N}"
    echo "  ${B}3) Status & log${N}"
    echo "  ${G}0) Back${N}"
    case "$(ask 'choose' '')" in
      1) _ipl_enable "$id" "$conf" ;;
      2) _ipl_disable "$id" "$conf" ;;
      3) _ipl_status "$id" "$conf" ;;
      0) return ;;
    esac
  done
}
FOREIGN_MIRRORS="http://archive.ubuntu.com/ubuntu http://de.archive.ubuntu.com/ubuntu http://nl.archive.ubuntu.com/ubuntu http://fr.archive.ubuntu.com/ubuntu http://mirror.hetzner.com/ubuntu/packages"
IRAN_MIRRORS="http://mirror.arvancloud.ir/ubuntu http://ir.archive.ubuntu.com/ubuntu http://mirror.aminidc.com/ubuntu http://repo.iut.ac.ir/ubuntu http://mirror.faraso.org/ubuntu http://mirror.iranserver.com/ubuntu http://ubuntu.hostiran.ir/ubuntu http://mirrors.pardisco.co/ubuntu"
MIRROR_GOOD=1.5
FOREIGN_DNS="1.1.1.1,1.0.0.1:cloudflare 8.8.8.8,8.8.4.4:google 9.9.9.9,149.112.112.112:quad9"
IRAN_DNS="178.22.122.100,185.51.200.2:shecan 10.202.10.10,10.202.10.11:radar 78.157.42.100,78.157.42.101:electro 185.55.226.26,185.55.225.25:begzar"
DNS_GOOD=150
APT_SRC="/etc/apt/sources.list.d/ubuntu.sources"
APT_BAK="/etc/apt/pengu-ubuntu-sources.bak"

_apt_code(){ . /etc/os-release 2>/dev/null; echo "${VERSION_CODENAME:-noble}"; }
_bench_mirrors(){ local m t; for m in $1; do t="$(curl -fL -o /dev/null -s -w '%{time_total}' --max-time 5 "${m}/dists/${2}/Release" 2>/dev/null)" || continue; [[ -n "$t" && "$t" != 0.000000 ]] && echo "$t $m"; done; }
_bench_dns(){ local e pair ip name t0 t1; for e in $1; do pair="${e%%:*}"; ip="${pair%%,*}"; name="${e##*:}"; t0=$(date +%s%3N); if timeout 2 bash -c "exec 3<>/dev/tcp/${ip}/53" 2>/dev/null; then t1=$(date +%s%3N); echo "$((t1-t0)) $pair $name"; fi; done; }

_set_mirror(){
  [[ -f "$APT_BAK" ]] || cp -a "$APT_SRC" "$APT_BAK" 2>/dev/null || { err "Could not back up $APT_SRC. Mirror unchanged."; return 1; }
  cat > "$APT_SRC" <<EOF || { err "Could not write $APT_SRC. Check disk space and restore the backup."; return 1; }
Types: deb
URIs: ${1}/
Suites: ${2} ${2}-updates ${2}-backports
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg

Types: deb
URIs: ${1}/
Suites: ${2}-security
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
EOF
  ok "mirror set to ${1}  (run 'apt-get update' yourself when you want)"
}
_mirror_auto(){
  local code; code="$(_apt_code)"
  echo "testing famous foreign mirrors first (${code})..."
  local tmp; tmp="$(mktemp)"
  _bench_mirrors "$FOREIGN_MIRRORS" "$code" | sort -n > "$tmp"
  local bt=""; [[ -s "$tmp" ]] && bt="$(head -1 "$tmp" | awk '{print $1}')"
  if [[ -n "$bt" ]] && awk "BEGIN{exit !($bt <= $MIRROR_GOOD)}"; then
    :
  else
    echo "no fast-enough foreign mirror (best=${bt:-none}s) - testing Iranian mirrors..."
    _bench_mirrors "$IRAN_MIRRORS" "$code" >> "$tmp"; sort -n "$tmp" -o "$tmp"
  fi
  if [[ ! -s "$tmp" ]]; then err "No apt mirror responded. Check DNS and outbound access."; rm -f "$tmp"; return; fi
  head -6 "$tmp" | awk '{printf "   %8ss  %s\n",$1,$2}'
  local best; best="$(head -1 "$tmp" | awk '{print $2}')"; rm -f "$tmp"
  ok "fastest: $best"; _set_mirror "$best" "$code"
}
_mirror_manual(){
  local code; code="$(_apt_code)"
  local -a urls=(); local i=0 m
  for m in $FOREIGN_MIRRORS $IRAN_MIRRORS; do i=$((i+1)); urls[$i]="$m"; printf "  ${W}%2d${N}) %s\n" "$i" "$m"; done
  local n; n="$(ask 'pick mirror #' '1')"
  [[ "$n" =~ ^[0-9]+$ && -n "${urls[$n]}" ]] || { err "Choose a number from the list."; return; }
  ok "selected: ${urls[$n]}"; _set_mirror "${urls[$n]}" "$code"
}
_mirror_restore(){ if [[ -f "$APT_BAK" ]]; then cp -a "$APT_BAK" "$APT_SRC" && ok "Restored saved Ubuntu sources." || err "Could not restore $APT_SRC from $APT_BAK."; else warn "no pengu backup found"; fi; }
best_mirror(){
  while true; do
    banner
    echo "  ${B}Best apt mirror (repos)${N}"; echo
    echo "  ${W}1) Auto (foreign first, then Iranian)${N}"
    echo "  ${W}2) Manual pick from list${N}"
    echo "  ${Y}3) Restore Ubuntu default${N}"
    echo "  ${G}0) Back${N}"
    case "$(ask 'choose' '')" in
      1) _mirror_auto; pause ;;
      2) _mirror_manual; pause ;;
      3) _mirror_restore; pause ;;
      0) return ;;
    esac
  done
}

_set_dns(){
  [[ -f /etc/resolv.conf.pengu-orig ]] || cp -aL /etc/resolv.conf /etc/resolv.conf.pengu-orig 2>/dev/null || { err "Could not back up /etc/resolv.conf. DNS unchanged."; return 1; }
  local tmp
  tmp="$(mktemp /etc/resolv.conf.XXXXXX)" || { err "Cannot create a DNS configuration in /etc."; return 1; }
  if ! printf '%s\n' "# set by pengutunnel installer" "nameserver $1" ${2:+"nameserver $2"} > "$tmp" ||
      ! chmod 644 "$tmp" || ! mv -fT "$tmp" /etc/resolv.conf; then
    rm -f "$tmp"
    err "Could not save DNS settings. Check permissions and disk space in /etc."
    return 1
  fi
  ok "DNS set: $1${2:+, $2}"
}
_dns_auto(){
  echo "Testing international DNS servers..."
  local tmp; tmp="$(mktemp)"
  _bench_dns "$FOREIGN_DNS" | sort -n > "$tmp"
  local bt=""; [[ -s "$tmp" ]] && bt="$(head -1 "$tmp" | awk '{print $1}')"
  if [[ -n "$bt" && "$bt" -le "$DNS_GOOD" ]]; then
    :
  else
    echo "No fast response yet. Testing Iranian DNS servers..."
    _bench_dns "$IRAN_DNS" >> "$tmp"; sort -n "$tmp" -o "$tmp"
  fi
  if [[ ! -s "$tmp" ]]; then err "No DNS server responded. Check network access to DNS port 53."; rm -f "$tmp"; return; fi
  head -6 "$tmp" | awk '{split($2,p,","); printf "   %5sms  %-11s %s + %s\n",$1,$3,p[1],p[2]}'
  local best nm; best="$(sed -n '1p' "$tmp" | awk '{print $2}')"; nm="$(sed -n '1p' "$tmp" | awk '{print $3}')"; rm -f "$tmp"
  ok "fastest: $nm"; _set_dns "${best%%,*}" "${best#*,}"
}
_dns_manual(){
  local -a pairs=() names=(); local i=0 e pair
  for e in $FOREIGN_DNS $IRAN_DNS; do pair="${e%%:*}"; i=$((i+1)); pairs[$i]="$pair"; names[$i]="${e##*:}"; printf "  ${W}%2d${N}) %-11s %s + %s\n" "$i" "${names[$i]}" "${pair%%,*}" "${pair#*,}"; done
  local n; n="$(ask 'pick DNS #' '1')"
  [[ "$n" =~ ^[0-9]+$ && -n "${pairs[$n]}" ]] || { err "Choose a number from the list."; return; }
  ok "selected: ${names[$n]}"; _set_dns "${pairs[$n]%%,*}" "${pairs[$n]#*,}"
}
_dns_restore(){ if [[ -f /etc/resolv.conf.pengu-orig ]]; then cp -a --remove-destination /etc/resolv.conf.pengu-orig /etc/resolv.conf && ok "resolv.conf restored" || err "DNS restore failed. Check /etc/resolv.conf."; else ln -sfT /run/systemd/resolve/stub-resolv.conf /etc/resolv.conf 2>/dev/null && systemctl restart systemd-resolved 2>/dev/null && ok "restored to systemd-resolved default" || err "DNS restore failed. Check systemd-resolved and /etc/resolv.conf."; fi; }
best_dns(){
  while true; do
    banner
    echo "  ${B}Best DNS${N}"; echo
    echo "  ${W}1) Auto (foreign first, then Iranian)${N}"
    echo "  ${W}2) Manual pick from list${N}"
    echo "  ${Y}3) Restore default${N}"
    echo "  ${G}0) Back${N}"
    case "$(ask 'choose' '')" in
      1) _dns_auto; pause ;;
      2) _dns_manual; pause ;;
      3) _dns_restore; pause ;;
      0) return ;;
    esac
  done
}

ip_probe_both(){
  banner
  ensure_core || { pause; return; }
  echo "${W}IP probe${N}"
  echo
  local peer; peer="$(ask 'Peer IP (the other server)' '')"
  [[ -z "$peer" ]] && { err 'Enter the IP address of the other server.'; pause; return; }
  echo
  echo "${D}Source IPs — any mix of single, CIDR (1.2.3.0/28), range (1.2.3.5-1.2.3.10):${N}"
  local ranges; ranges="$(ask 'My source IPs' '')"
  [[ -z "$ranges" ]] && { err 'Enter a source IP, CIDR or IP range.'; pause; return; }
  echo
  echo "  ${G}1${N}) icmp   ${G}2${N}) ipip   ${G}3${N}) gre   ${G}4${N}) ah   ${G}5${N}) esp   ${G}6${N}) all"
  local protos
  case "$(ask 'Protocol' '6')" in
    1) protos=icmp ;;
    2) protos=ipip ;;
    3) protos=gre ;;
    4) protos=ah ;;
    5) protos=esp ;;
    *) protos="icmp,ipip,gre,ah,esp" ;;
  esac
  local rounds; rounds="$(ask 'How many rounds (how many times each source IP is sent)' '5')"
  rounds="${rounds//[^0-9]/}"
  [[ -z "$rounds" || "$rounds" -lt 1 ]] && rounds=5
  echo
  echo "${D}running: ${BIN_PATH} probe both -peer ${peer} -ranges \"${ranges}\" -proto ${protos} -rounds ${rounds}${N}"
  echo "${W}Start the SAME thing on the other server now (menu 11); they sync on their own.${N}"
  echo
  "$BIN_PATH" probe both -peer "$peer" -ranges "$ranges" -proto "$protos" -rounds "$rounds"
  echo
  pause
}

refresh_menu_info(){
  local rows="$1" cols="$2" i up=0 line updates="" plain
  local -a before=("${BANNER_INFO[@]}" "${BANNER_TAIL[@]}" "${options[@]}")
  # Never position the cursor using the old layout after a resize.
  [[ "$(stty size 2>/dev/null)" == "$rows $cols" ]] || return 0
  banner_info "$cols"
  # Count actual rows up from the prompt, including wraps on narrow terminals.
  for ((i=${#before[@]}-1; i>=0; i--)); do
    menu_text "${before[i]}"
    ((up+=1+(${#plain}-1)/cols))
    (( up < rows )) || break
    (( i < ${#BANNER_INFO[@]} )) || continue
    [[ "${before[i]}" != "${BANNER_INFO[i]}" ]] || continue
    printf -v line '\e7\e[%dA\r%s\e[K\e8' "$up" "${BANNER_INFO[i]}"
    updates+="$line"
  done
  if [[ -n "$updates" ]]; then printf '\e[?25l%s\e[?25h' "$updates"; fi
}

menu(){
  local rows cols auto choice first shown next
  local -a BANNER_INFO BANNER_TAIL options
  while true; do
    rows=0; cols=0
    if [[ -t 0 && -t 1 && "${TERM:-dumb}" != dumb ]]; then
      read -r rows cols < <(stty size 2>/dev/null) || { rows=0; cols=0; }
    fi
    auto="$(au_status)"
    banner "$cols" "$auto"
    options=(
      "  ${G}1. Configure a new tunnel${N}"
      "  ${R}2. Tunnel management${N}"
      "  ${B}3. Check tunnel status${N}"
      "  ${B}4. x-ui IP-limit ban sync${N}"
      "  ${B}5. Auto core update (pinned)${N} [$auto]"
      "  ${G}6. Core upgrade instructions${N}"
      "  ${G}7. Script upgrade instructions${N}"
      "  ${G}8. Remove core${N}"
      "  ${B}9. Best apt mirror${N}"
      "  ${B}10. Best DNS${N}"
      "  ${B}11. IP probe${N}"
      "  ${G}0. Exit${N}"
      "${G}═══════════════════════════════════════════${N}"
    )
    printf '%s\n' "${options[@]}"
    choice=""; first=""; shown="$SYS_GEO_PID/$SYS_CORE_PID/$SYS_VERSION_PID"
    if (( cols >= 30 && rows > 17 )) && [[ "$shown" != "//" ]]; then
      # Only the foreground reader writes to the terminal. Stop updating when typing starts.
      printf '%sEnter your choice [0-11]%s: ' "$B" "$N"
      while [[ "$shown" != "//" ]]; do
        if IFS= read -rsn1 -t 0.2 first; then
          break
        elif (( $? <= 128 )); then
          return 0
        fi
        collect_sysinfo
        next="$SYS_GEO_PID/$SYS_CORE_PID/$SYS_VERSION_PID"
        if [[ "$shown" != "$next" ]]; then
          refresh_menu_info "$rows" "$cols"
          shown="$next"
        fi
      done
      if [[ -n "$first" ]]; then
        IFS= read -re -i "$first" choice || return 0
      elif [[ "$shown" == "//" ]]; then
        read -r choice || return 0
      else
        printf '\n'
        continue
      fi
    else
      read -rp "${B}Enter your choice [0-11]${N}: " choice || return 0
    fi
    collect_sysinfo
    case "$choice" in
      1) configure_new ;;
      2) manage_menu ;;
      3) status_all ;;
      4) xui_iplimit_menu ;;
      5) auto_update_menu ;;
      6) update_core ;;
      7) update_script ;;
      8) remove_core ;;
      9) best_mirror ;;
      10) best_dns ;;
      11) ip_probe_both ;;
      0) exit 0 ;;
    esac
  done
}

if [[ "${1:-}" == --check ]]; then
  (( $# == 1 )) || { err "Usage: bash install.sh --check"; exit 2; }
  chk_src="$BUNDLE_DIR/pengutunnel"
  [[ -f "$chk_src" ]] || chk_src="$BIN_PATH"
  [[ -f "$chk_src" && "$(sha256sum "$chk_src" 2>/dev/null | awk '{print $1}')" == "$OFFLINE_SHA256" ]] || {
    err "Bundled binary checksum mismatch; nothing changed."; exit 1;
  }
  bash -n "${BASH_SOURCE[0]}" || exit 1
  ok "Package verification passed: core v10.0.7 / installer v10.0.7"
  exit 0
fi

if [[ "${1:-}" == --diagnose-target ]]; then
  (( $# == 3 )) || { err "Usage: bash install.sh --diagnose-target IPV4 PORT"; exit 2; }
  diagnose_target "$2" "$3"
  exit $?
fi

need_root
if (( $# > 1 )) || { (( $# == 1 )) && [[ "$1" != --repair-existing ]]; }; then
  err "Usage: bash install.sh [--repair-existing]"; exit 2
fi
if [[ -f "$BUNDLE_DIR/pengutunnel" ]] && ! verify_core "$BUNDLE_DIR/pengutunnel" && ! verify_core "$BIN_PATH"; then
  err "Bundled binary checksum mismatch. Existing installation unchanged."
  exit 1
fi
if au_enabled || au_running || systemctl is-active --quiet "${AU_UNIT}.service"; then
  warn "Disabling the previous core updater to keep this release pinned."
  systemctl disable --now "${AU_UNIT}.timer" >/dev/null 2>&1 || exit 1
  systemctl stop "${AU_UNIT}.service" >/dev/null 2>&1 || exit 1
fi
mkdir -p "$INSTALL_DIR" || exit 1
if [[ ! -x "$BIN_PATH" || ! "$BUNDLE_DIR/pengutunnel" -ef "$BIN_PATH" ]]; then
  install_prereqs || exit 1
fi
if [[ "${1:-}" == --repair-existing ]]; then
  repair_existing || exit 1
else
  ensure_core || exit 1
fi
if [[ ! "${BASH_SOURCE[0]}" -ef "$INSTALL_DIR/install.sh" ]]; then
  install -m 755 "${BASH_SOURCE[0]}" "$INSTALL_DIR/install.sh" || exit 1
fi
install_shortcuts
if [[ "${1:-}" == --repair-existing ]]; then exit 0; fi
load_sysinfo
menu
