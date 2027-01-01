set -o pipefail

SCRIPT_VERSION="11.0.3"
INSTALL_DIR="/root/pengutunnel"          # core + configs + logs all live here
BIN_PATH="/root/pengutunnel/pengutunnel" # the core binary
SERVICE_DIR="/etc/systemd/system"
DOMAIN="${DOMAIN:-pg.pengucloud.net}"
DOMAIN_MIRROR="${DOMAIN_MIRROR:-pg-ir.pengucloud.net}"
DOMAIN_OLD="validate.pengucloud.net"
DOMAIN_MIRROR_OLD="validate-ir.pengucloud.net"
DL_PORT="${DL_PORT:-2096}"
SELF_URL="https://${DOMAIN}:${DL_PORT}/install.sh"
SELF_URL_MIR="https://${DOMAIN_MIRROR}:${DL_PORT}/install.sh"
# Core file per CPU: x86_64 keeps the plain name, arm64 servers get the -arm64 file.
case "$(uname -m)" in
  x86_64|amd64) CORE_SUF="" ;;
  aarch64|arm64) CORE_SUF="-arm64" ;;
  *) CORE_SUF="unsupported" ;;
esac
CORE_URL="${CORE_URL:-https://${DOMAIN}:${DL_PORT}/pengutunnel${CORE_SUF}}"
CORE_URL_MIR="https://${DOMAIN_MIRROR}:${DL_PORT}/pengutunnel${CORE_SUF}"
LOCAL_CORE="${PENGU_LOCAL_CORE:-}"
if [[ -z "$LOCAL_CORE" ]]; then
  _offline_dir="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd)"
  for _offline_c in "$_offline_dir/pengutunnel" "$_offline_dir/pengutunnel-cracked" "$_offline_dir/pengutunnel-linux-amd64"; do
    if [[ -f "$_offline_c" ]]; then LOCAL_CORE="$_offline_c"; break; fi
  done
fi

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
_is_l4(){ case "$(_tr_type "$1")" in pgmax|pgmux|pgfast|tcpfwd|tcpmux|tls|ws|wss|xhttp|xhttps) return 0;; *) return 1;; esac; }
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

olddom(){ local u="${1//$DOMAIN_MIRROR/$DOMAIN_MIRROR_OLD}"; echo "${u//$DOMAIN/$DOMAIN_OLD}"; }
fetch2(){
  curl -fsSL --max-time 30 --connect-timeout 2 "$1" -o "$3" 2>/dev/null && return 0
  curl -fsSL --max-time 30 --connect-timeout 6 "$2" -o "$3" 2>/dev/null && return 0
  curl -fsSL --max-time 30 --connect-timeout 6 "$(olddom "$2")" -o "$3" 2>/dev/null && return 0
  curl -fsSL --max-time 30 --connect-timeout 6 "$(olddom "$1")" -o "$3"
}

VERSION_URL="https://${DOMAIN}:${DL_PORT}/version"
VERSION_URL_MIR="https://${DOMAIN_MIRROR}:${DL_PORT}/version"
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
public_v4(){
  l4_is_ipv4 "$1" || return 1
  local a b rest
  IFS=. read -r a b rest <<< "$1"
  (( a>0 && a<224 && a!=10 && a!=127 && !(a==100 && b>=64 && b<=127) &&
     !(a==169 && b==254) && !(a==172 && b>=16 && b<=31) && !(a==192 && b==168) ))
}

ripe_get(){
  curl -fsS "-$1" --connect-timeout 3 --max-time 8 --max-filesize 1048576 \
    "https://stat.ripe.net/data/$2" 2>/dev/null
}

# Query the registry for the displayed IP only. Consider the most specific
# matching allocation and route, not a parent block's country or origin.
ripe_info(){
  ripe_get "$1" "whois/data.json?resource=$2" | python3 -I -c '
import ipaddress as ip, json, re, sys
addr = ip.ip_address(sys.argv[1])
data = json.load(sys.stdin)["data"]
if ip.ip_address(data["resource"]) != addr:
    sys.exit(1)
def matches(group, keys):
    for record in data.get(group, []):
        fields = {v["key"].lower(): v["value"] for v in record}
        for key in keys:
            for val in fields.get(key, "").split(","):
                try:
                    if " - " in val:
                        lo, hi = map(ip.ip_address, val.split(" - "))
                        if lo <= addr <= hi:
                            yield int(hi)-int(lo)+1, fields
                    else:
                        net = ip.ip_network(val.strip(), strict=False)
                        if addr in net:
                            yield net.num_addresses, fields
                except (ValueError, TypeError):
                    continue
alloc = min(matches("records", ("inetnum","inet6num","cidr","netrange")), key=lambda r:r[0], default=(0,{}))[1]
country = alloc.get("country","").strip().upper()
if not re.fullmatch("[A-Z]{2}",country):
    country = ""
name = re.sub("[^A-Za-z0-9 ._()+/-]", "", alloc.get("netname",""))[:80].strip()
routes = list(matches("irr_records", ("route","route6")))
size = min((n for n,_ in routes), default=0)
origins = {str(r.get("origin","")).upper().lstrip("AS") for n,r in routes if n==size}
asn = origins.pop() if len(origins)==1 else ""
network = " ".join(filter(None, ["AS"+asn if re.fullmatch("[0-9]{1,10}",asn) else "",name]))
if not country and not network:
    sys.exit(1)
print(country+"|"+network)
' "$2"
}

refresh_geo(){
  local addr="$SYS_IP" family=4
  if [[ -z "$addr" && -n "$SYS_IP6" && -z "$SYS_LOCAL4" ]]; then
    addr="$SYS_IP6"; family=6
  elif [[ -z "$addr" ]]; then
    # Discover the external address when the local route uses NAT.
    addr="$(ripe_get 4 whats-my-ip/data.json | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["data"]["ip"])')" || return 1
    public_v4 "$addr" || return 1
    printf '%s\n' "$addr" > "$SYS_SESSION/public"
  fi
  ripe_info "$family" "$addr" | tr -d '\r' > "$SYS_SESSION/network"
}

refresh_latest(){
  return 0
  local url latest
  for url in "$VERSION_URL_MIR" "$VERSION_URL" "$(olddom "$VERSION_URL_MIR")"; do
    latest="$(curl -fsS --connect-timeout 2 --max-time 3 "$url" 2>/dev/null)" || continue
    [[ "$latest" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
    printf '%s\n' "$latest" > "$SYS_SESSION/version"
    return 0
  done
}

collect_sysinfo(){
  local addr latest checked version country network
  if [[ -n "$SYS_CORE_PID" ]] && ! kill -0 "$SYS_CORE_PID" 2>/dev/null; then
    SYS_CORE_PID=""
    if [[ -s "$SYS_SESSION/checked" ]] && IFS='|' read -r checked version < "$SYS_SESSION/checked" && [[ "$checked" == "$CORE_VER_KEY" ]]; then
      if [[ -n "$version" ]]; then CORE_VER="$version"; else CORE_FAILED_KEY="$checked"; fi
    fi
  fi
  if [[ -n "$SYS_GEO_PID" ]] && ! kill -0 "$SYS_GEO_PID" 2>/dev/null; then
    SYS_GEO_PID=""
    if [[ -s "$SYS_SESSION/public" ]] && read -r addr < "$SYS_SESSION/public" && public_v4 "$addr"; then SYS_IP="$addr"; fi
    if [[ -s "$SYS_SESSION/network" ]] &&
       IFS='|' read -r country network < "$SYS_SESSION/network" &&
       [[ ( "$country" =~ ^[A-Z]{2}$ || -z "$country" ) && "$network" != *[[:cntrl:]]* ]]; then
      SYS_LOC="$country"; SYS_DC="$network"
      [[ "$SYS_LOC" != IR ]] || SYS_LOC=Iran
    fi
  fi
  if [[ -n "$SYS_VERSION_PID" ]] && ! kill -0 "$SYS_VERSION_PID" 2>/dev/null; then
    SYS_VERSION_PID=""
    if [[ -z "$CORE_LATEST" && -s "$SYS_SESSION/version" ]] && read -r latest < "$SYS_SESSION/version" && [[ "$latest" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then CORE_LATEST="$latest"; fi
  fi
}
cleanup_sysinfo(){
  [[ -n "$SYS_SESSION" ]] || return 0
  rm -f -- "$SYS_SESSION/public" "$SYS_SESSION/version" "$SYS_SESSION/checked" "$SYS_SESSION/network"
  rmdir -- "$SYS_SESSION" 2>/dev/null || :
}
load_sysinfo(){
  local addr
  SYS_IP=""; SYS_IP6=""; SYS_LOC=""; SYS_DC=""
  SYS_LOCAL4="$(route_source 4 1.1.1.1)" || SYS_LOCAL4=""
  public_v4 "$SYS_LOCAL4" && SYS_IP="$SYS_LOCAL4"
  addr="$(route_source 6 2606:4700:4700::1111)" || addr=""
  if is_ipv6 "$addr" && [[ "$addr" == [23]* ]]; then SYS_IP6="$addr"; fi
  # This launch only. No previous session can supply these values.
  SYS_SESSION="$(mktemp -d "${TMPDIR:-/tmp}/pengu-info.XXXXXXXX")" || return 0
  trap cleanup_sysinfo EXIT
  if command -v python3 >/dev/null 2>&1; then
    (umask 077; refresh_geo) </dev/null >/dev/null 2>&1 &
    SYS_GEO_PID=$!
  fi
  (umask 077; refresh_latest) </dev/null >/dev/null 2>&1 &
  SYS_VERSION_PID=$!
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

# Keep the checksum and payload from one mirror, even during a rolling release.
download_core(){
  local url="$1" file="$2" wait="$3" rate="$4" seconds="$5" want
  want="$(curl -fsSL --connect-timeout "$wait" --max-time 8 "${url}.sha256" 2>/dev/null)" || return 1
  want="${want%%[[:space:]]*}"
  [[ "$want" =~ ^[0-9a-f]{64}$ ]] || return 1
  curl -fsSL --max-time 300 --connect-timeout "$wait" --speed-limit "$rate" --speed-time "$seconds" "$url" -o "$file" || return 1
  [[ "$(sha256sum "$file" | cut -c1-64)" == "$want" ]]
}

install_core(){
  if [[ "$CORE_SUF" == "unsupported" ]]; then err "this CPU ($(uname -m)) is not supported"; return 1; fi
  if [[ -n "$LOCAL_CORE" && -f "$LOCAL_CORE" ]]; then
    echo "Installing bundled offline core from $LOCAL_CORE ..."
    if replace_bin "$LOCAL_CORE" "${1:-}"; then ok "Core installed: $CORE_VER"; return 0; fi
    err "Could not install the bundled core from $LOCAL_CORE."; return 1
  fi
  if [[ "$CORE_SUF" == "unsupported" ]]; then err "this CPU ($(uname -m)) is not supported — the core is built for x86_64 and arm64"; return 1; fi
  local tmp src archive url downloaded=0 expected="${1:-}"
  local u1="$CORE_URL" u2="$CORE_URL_MIR"
  if [[ "$SYS_LOC" == "IR" || "$SYS_LOC" == "Iran" ]]; then u1="$CORE_URL_MIR"; u2="$CORE_URL"; fi
  tmp="$(mktemp -d)" || { err "Cannot create a temporary download directory. Check free disk space."; return 1; }
  archive="$tmp/core"
  for url in "$u1" "$u2" "$(olddom "$u1")" "$(olddom "$u2")"; do
    echo "Downloading core from $url ..."
    if [[ "$url" == "$CORE_URL_MIR" || "$url" == "$(olddom "$CORE_URL_MIR")" ]]; then
      download_core "$url" "$archive" 6 20000 30 && downloaded=1
    else
      download_core "$url" "$archive" 2 300000 3 && downloaded=1
    fi
    (( downloaded )) && break
    warn "Download or checksum verification failed for $url."
  done
  if (( ! downloaded )); then
    err "No verified download. Core unchanged. Check DNS and mirror access on port ${DL_PORT}."
    rm -f "$archive"; rmdir "$tmp"; return 1
  fi
  src="$archive"
  if tar -tzf "$archive" > "$tmp/list" 2>/dev/null; then
    local member
    member="$(awk -F/ '$NF ~ /^pengu/ {print; exit}' "$tmp/list")"
    src="$tmp/binary"
    if [[ -z "$member" ]] || ! tar -xOzf "$archive" -- "$member" > "$src"; then
      err "Cannot extract the core. Previous installation unchanged."
      rm -f "$archive" "$tmp/list" "$src"; rmdir "$tmp"; return 1
    fi
  fi
  local rc=0
  replace_bin "$src" "$expected" || rc=1
  rm -f "$archive" "$tmp/list" "$tmp/binary"; rmdir "$tmp"
  if (( rc )); then err "Core unchanged. Check the downloaded version, CPU architecture, free space and permissions."; return 1; fi
  ok "Core installed: $CORE_VER"
}

ensure_core(){
  if [[ -n "$LOCAL_CORE" && -f "$LOCAL_CORE" && "$LOCAL_CORE" != "$BIN_PATH" ]]; then
    local _offline_changed=0
    if [[ ! -x "$BIN_PATH" ]] || ! cmp -s "$LOCAL_CORE" "$BIN_PATH"; then
      install_core || return 1
      _offline_changed=1
    fi
    refresh_core_version
    if [[ -z "$CORE_VER" ]]; then err "Bundled core is not runnable on this host ($(uname -m))."; return 1; fi
    if (( _offline_changed )); then
      rm -f /run/pengutunnel/license-refused-* /run/pengutunnel/retry-at-* /run/pengutunnel/no-proof-since-* 2>/dev/null || true
      local _offline_id
      for _offline_id in $(list_ids); do systemctl restart "$(svc_of "$_offline_id")" >/dev/null 2>&1 || true; done
    fi
    return 0
  fi
  if [[ -e "$BIN_PATH" ]]; then
    refresh_core_version
    [[ -n "$CORE_VER" ]] && return 0
    err "Cannot run $BIN_PATH. Use menu 6 to reinstall the core."
    return 1
  fi
  install_prereqs
  install_core || { warn "Core unavailable. Fix the issue above and retry with menu 6 (Update core)."; return 1; }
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
  echo "   ${W}1${N}) no-tun    ${D}— port forward: tcpfwd / tls / ws / wss / pgfast / PGMax${N}"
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
  if [[ "$cat" == "4" ]]; then transport=dns; no_mux=1; no_pool=0
  elif [[ "$cat" == "5" ]]; then transport=ssh; no_mux=1; no_pool=0; fi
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
        err "Update both cores to v10.0.7 or newer (menu 6) before using FakeTCP."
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
          err "Update both cores to v10.0.4 or newer (menu 6) before using IL or XTP."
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
  [[ "$no_pool" == "1" ]] && { pool_conn=1; return 3; }
  local start=1
  [[ "$transport" == faketcp ]] && start=8
  echo "  Initial and minimum connections. The pool grows with load up to 256."
  echo "  Higher explicit starting counts are preserved. Use the same value on both ends."
  while :; do
    wask 'Starting pool connections' "${pool_conn:-$start}"; (( WIZ_BACK )) && return 0
    if [[ "$WIZ_VAL" =~ ^[0-9]+$ && "$WIZ_VAL" =~ [1-9] ]]; then
      pool_conn="${WIZ_VAL#"${WIZ_VAL%%[!0]*}"}"
      return 0
    fi
    err "Enter a positive connection count."
  done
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
  while :; do
    wask 'pre-shared key (blank = auto)' ""; (( WIZ_BACK )) && return 0; psk="$WIZ_VAL"
    if [[ "$transport" != faketcp || -z "$psk" || ${#psk} -ge 16 ]]; then break; fi
    err "FakeTCP needs a shared key of at least 16 characters."
  done
  [[ -n "$psk" ]] || { psk="$(gen_psk)"; warn "Generated a pre-shared key. Copy it to the other server and keep it private."; echo "   ${W}${psk}${N}"; }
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
      if [[ "${transport:-}" == pgfast && ( "$spec" == tcp/* || "$spec" == *"pp="* || "$spec" == *"proxy_protocol="* ) ]]; then
        err "PGFast accepts UDP ports only. Re-enter this line."
        continue 2
      fi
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

write_no_tun_unit(){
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
}

# PGFast is a no-tun carrier. Direction changes the listener, not the user-facing edge.
pgfast_direction(){
  echo '  1) Reverse — Kharej connects to Iran'
  echo '  2) Direct  — Iran connects to Kharej'
  while :; do
    wask 'Direction (same on both servers)' "$pg_dir"
    (( WIZ_BACK )) && return 0
    case "${WIZ_VAL,,}" in
      1|reverse) pg_dir=1; ldir=reverse; listener=Iran; return 0 ;;
      2|direct) pg_dir=2; ldir=direct; listener=Kharej; return 0 ;;
      *) err 'Choose 1 or 2.' ;;
    esac
  done
}
pgfast_forward(){
  [[ "$side" == 1 ]] || return 3
  local fspecs="" pp_gate=n
  fwd_block=""
  echo '  UDP only. Map ports to Kharej, e.g. 51820, 4000=5000 or 6000-6010.'
  echo '  Default target address is 127.0.0.1. Leave a blank line to finish.'
  while :; do
    read_forward_list UDP || { err 'Input ended. No configuration saved.'; CN_ABORT=1; return 4; }
    (( WIZ_BACK )) && return 0
    [[ -n "$fspecs" ]] && break
    err 'Enter at least one UDP port or press b to go back.'
  done
  fwd_block="[forward]
ports = [
${fspecs}]
"
}
pgfast_peer(){
  while :; do
    wask_req 'Peer IPv4 address' || return 4
    (( WIZ_BACK )) && return 0
    if ipx_unicast4 "$WIZ_VAL"; then peer="$WIZ_VAL"; return 0; fi
    err "Enter a unicast IPv4 address."
  done
}
pgfast_ports(){
  wask_port "First TCP carrier port on $listener" "$port"
  (( WIZ_BACK )) || port="$WIZ_VAL"
  return 0
}
pgfast_pool(){
  echo "  The pool grows automatically. Allow TCP ports $port-$((port>65280 ? 65535 : port+255)) on $listener for the full range."
  while :; do
    wask 'Starting carriers (1-256, same on both sides)' "$pool_conn"
    (( WIZ_BACK )) && return 0
    if [[ "$WIZ_VAL" =~ ^[1-9][0-9]{0,2}$ ]] && (( WIZ_VAL <= 256 && port+WIZ_VAL <= 65536 )); then
      pool_conn="$WIZ_VAL"; return 0
    fi
    err "Choose 1 to 256 starting carriers within the available port range."
  done
}
pgfast_mode(){
  echo '  UDP protection. Match both ends.'
  echo '  1) AES      AES-256-GCM (default)'
  echo '  2) ChaCha   ChaCha20-Poly1305'
  echo '  3) NONE     Authenticated UDP payloads without encryption'
  while :; do
    wask 'Select protection' "$algo"
    (( WIZ_BACK )) && return 0
    case "${WIZ_VAL,,}" in
      1|aes|aes-256-gcm) algo=AES ;;
      2|chacha|chacha20-poly1305) algo=ChaCha ;;
      3|none) algo=NONE ;;
      *) err 'Choose AES, ChaCha or NONE.'; continue ;;
    esac
    return 0
  done
}
pgfast_health(){
  while :; do
    cn_health
    (( WIZ_BACK )) && return 0
    if [[ "$role:$ldir" == server:reverse || "$role:$ldir" == client:direct ]] && (( health>=port && health<port+pool_conn )); then
      err "The health port overlaps a carrier port."; continue
    fi
    return 0
  done
}
pgfast_secret(){
  local value fallback="${3:-}" hint=""
  if [[ -n "$fallback" ]]; then
    if [[ "$fallback" == pengucloud ]]; then hint=" [pengucloud]"; else hint=" [keep previous]"; fi
  fi
  while :; do
    if ! IFS= read -rs -p "$1 (hidden, b=back)${hint}: " value; then CN_ABORT=1; return 4; fi
    echo
    case "$value" in b|B|back|BACK) WIZ_BACK=1; return 0;; esac
    if [[ -z "$value" && -n "$fallback" ]]; then value="$fallback"; fi
    if [[ -n "${value//[[:space:]]/}" && "${#value}" -ge "$2" && "$value" != *[[:cntrl:]]* ]]; then
      WIZ_VAL="$value"; return 0
    fi
    err "Enter at least $2 characters."
  done
}
pgfast_psk(){
  pgfast_secret 'Shared secret on both servers' 16 || return 4
  (( WIZ_BACK )) || psk="$WIZ_VAL"
  WIZ_VAL=""
}
pgfast_license(){
  [[ "$side" == 2 ]] || return 3
  pgfast_secret 'License key' 1 "${lic_key:-pengucloud}" || return 4
  (( WIZ_BACK )) || lic_key="$WIZ_VAL"
  WIZ_VAL=""
}
pgfast_quote(){
  local v="$1"
  v="${v//\\/\\\\}"
  printf '"%s"' "${v//\"/\\\"}"
}
pgmax_range(){
  local range lo hi
  echo "  Enter one base UDP port on both hosts. Only this port must be reachable."
  echo "  Auto starts with one port and uses confirmed neighbors up to 64 in total."
  echo "  Advanced: enter START-END to set a limit, or PORT-PORT for just one."
  echo "  Only the active subset grows with traffic. A single destination is valid."
  echo "  Authentication and link checks use the same UDP tunnel."
  while :; do
    wask "Base UDP port (advanced: range)" "$pg_range"
    (( WIZ_BACK )) && return 0
    range="$WIZ_VAL"
    if [[ "$range" =~ ^([0-9]{1,5})(-([0-9]{1,5}))?$ ]]; then
      lo=$((10#${BASH_REMATCH[1]}))
      if [[ "$range" == *-* ]]; then hi=$((10#${BASH_REMATCH[3]})); else hi=$((lo+63)); ((hi<=65535))||hi=65535; fi
      if (( lo >= 1024 && hi <= 65535 && hi >= lo && hi-lo < 64 )); then
        port=$lo; width=$((hi-lo+1)); pg_range="$range"
        echo "  PGMax base UDP $port, permitted range $port-$hi. No extra TCP control port."
        return 0
      fi
    fi
    err "Choose 1 to 64 consecutive ports in 1024–65535."
  done
}
pgmax_health(){ cn_health || return 4; }
pgmax_forward(){
  fwd_block=""
  [[ "$side" == 1 ]] || return 3
  echo "  Forward TCP, UDP or both. Leave TCP empty for UDP only."
  echo "  WireGuard uses a normal UDP mapping such as 51820 or 443=51820."
  echo "  Do not use a transport port as a UDP input."
  read_forward_ports L4 y || { err "Input ended. No configuration saved."; CN_ABORT=1; return 4; }
}
configure_pgmax(){
  local pgmax_auto=false
  local side="$1" role=server transport=pgmax peer="" health="" id=""
  local pg_dir=2 ldir=direct listener=Kharej fwd_block="" pg_range=45968 width=64 port=45968 psk="" lic_key="" conf tmpconf CN_ABORT=0
  [[ "$side" == 2 ]] && role=client
  if [[ ! -x "$BIN_PATH" ]] || [[ "$(timeout 5 "$BIN_PATH" -pgmax-capable 2>/dev/null)" != pgmax-tcp-udp ]]; then
    err "Install the PGMax core on both servers before creating this tunnel."
    pause; return 1
  fi
  if [[ "$(timeout 5 "$BIN_PATH" -pgmax-tuning 2>/dev/null || true)" == pgmax-tuning-v1 ]]; then
    pgmax_auto=true
  fi
  echo "PGMax | No-TUN | TCP + UDP forwarding"
  echo "  Direction selects the initiator. Data travels both ways."
  wiz_run pgfast_direction pgfast_peer pgmax_range pgmax_health pgfast_psk pgfast_license pgmax_forward || return 2
  [[ "$CN_ABORT" == 0 && -n "$psk" ]] || return 1
  [[ "$side" != 1 || -n "$fwd_block" ]] || return 1
  [[ "$side" != 2 || -n "$lic_key" ]] || return 1
  mkdir -p "$INSTALL_DIR" || return 1
  conf="$INSTALL_DIR/$id.toml"
  tmpconf="$(mktemp "$INSTALL_DIR/.config.XXXXXX")" || return 1
  {
    printf '[transport]\ntype = "pgmax"\nmode = "%s"\nremote = "%s"\nport = %s\n' "$role" "$peer" "$port"
    printf 'l4_direction = "%s"\n' "$ldir"
    printf '\n[pgmax]\nudp_ports = %s\n' "$width"
    if [[ "$side" == 1 ]]; then printf '\n%s\n' "$fwd_block"; fi
    printf '\n[tun]\nhealth_port = %s\n' "$health"
    printf '\n[security]\nenable_encryption = true\nalgorithm = "aes-256-gcm"\npsk = %s\n' "$(pgfast_quote "$psk")"
    if [[ "$side" == 2 ]]; then printf '\n[license]\nkey = %s\n' "$(pgfast_quote "$lic_key")"; fi
    if [[ "$pgmax_auto" == true ]]; then
      printf '\n[tuning]\nauto_tuning = true\nprofile = "pgmax"\n'
    else
      printf '\n[tuning]\nauto_tuning = false\nprofile = "fast"\n'
    fi
  } > "$tmpconf" || { rm -f "$tmpconf"; return 1; }
  save_config "$tmpconf" "$conf" || { rm -f "$tmpconf"; return 1; }
  write_no_tun_unit || return 1
  start_configured_service "$id" "$role/PGMax, $ldir" || return 1
  echo "  PGMax uses UDP $port-$((port+width-1)). Only UDP $port is required on both servers."
  if [[ "$pgmax_auto" == true ]]; then
    echo "  PGMax tuning on: memory budget, conntrack capacity and peer UDP timeouts."
  else
    echo "  Update the core to enable dedicated PGMax tuning."
  fi
  pause
}

configure_pgfast(){
  local side="$1" role=server transport=pgfast peer="" health="" id="" algo=AES
  local pg_dir=1 ldir=reverse listener=Iran fwd_block="" pool_conn=1 port=45968 psk="" lic_key="" conf tmpconf CN_ABORT=0
  [[ "$side" == 2 ]] && role=client
  if [[ ! -x "$BIN_PATH" ]] || [[ "$(timeout 5 "$BIN_PATH" -pgfast-capable 2>/dev/null)" != pgfast-udp ]]; then
    err "Install a PGFast UDP core on both servers before creating this tunnel."
    pause; return 1
  fi
  echo 'PGFast | No-TUN | UDP forwarding | IPv4 carriers'
  wiz_run pgfast_direction pgfast_peer pgfast_ports pgfast_pool pgfast_mode pgfast_health pgfast_psk pgfast_license pgfast_forward || return 2
  [[ "$CN_ABORT" == 0 && -n "$psk" ]] || return 1
  [[ "$side" != 1 || -n "$fwd_block" ]] || return 1
  mkdir -p "$INSTALL_DIR" || return 1
  conf="$INSTALL_DIR/$id.toml"
  tmpconf="$(mktemp "$INSTALL_DIR/.config.XXXXXX")" || return 1
  {
    printf '[transport]\ntype = "pgfast"\nmode = "%s"\nremote = "%s"\nport = %s\npool_connection = %s\n' "$role" "$peer" "$port" "$pool_conn"
    printf 'l4_direction = "%s"\n' "$ldir"
    printf '\n[pgfast]\nprotection = "%s"\nhold_ms = 0\n' "$algo"
    if [[ "$side" == 1 ]]; then printf '\n%s\n' "$fwd_block"; fi
    printf '\n[tun]\nhealth_port = %s\n' "$health"
    printf '\n[security]\nenable_encryption = true\nalgorithm = "aes-256-gcm"\npsk = %s\n' "$(pgfast_quote "$psk")"
    if [[ "$side" == 2 ]]; then printf '\n[license]\nkey = %s\n' "$(pgfast_quote "$lic_key")"; fi
    printf '\n[tuning]\nauto_tuning = false\nprofile = "gaming"\n'
  } > "$tmpconf" || { rm -f "$tmpconf"; return 1; }
  save_config "$tmpconf" "$conf" || { rm -f "$tmpconf"; return 1; }
  write_no_tun_unit || return 1
  start_configured_service "$id" "$role/pgfast, $ldir" || return 1
  echo "  $listener starts with $pool_conn carriers from TCP port $port. Forwarded UDP ports are on Iran."
  pause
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
      echo "   ${W}7${N}) pgfast ${D}— UDP only (Direct / Reverse, IPv4 carrier)${N}"
      echo "   ${W}8${N}) PGMax  ${D}— TCP + UDP (Direct / Reverse, adaptive UDP range)${N}"
      wask 'select' "${_r_kind:-1}"; (( WIZ_BACK )) && { warn "this is the first step"; continue; }; _r_kind="$WIZ_VAL"
      if [[ "$_r_kind" == 8 ]]; then
        local max_rc=0
        configure_pgmax "$side" || max_rc=$?
        if (( max_rc == 2 )); then continue; fi
        return "$max_rc"
      fi
      if [[ "$_r_kind" == 7 ]]; then
        local pg_rc=0
        configure_pgfast "$side" || pg_rc=$?
        if (( pg_rc == 2 )); then continue; fi
        return "$pg_rc"
      fi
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
      wask 'pre-shared key (blank = auto)' ""; (( WIZ_BACK )) && { step=health; continue; }; psk="$WIZ_VAL"
      [[ -n "$psk" ]] || { psk="$(gen_psk)"; warn "Generated a pre-shared key. Copy it to the other server and keep it private."; echo "   ${W}${psk}${N}"; }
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

  write_no_tun_unit || return 1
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
  if [[ "$js" == *'"transport":"pgmax"'* ]]; then
    local active total flows
    active="$(sed -n 's/.*"udp_ports_active":[[:space:]]*\([0-9]*\).*/\1/p' <<<"$js")"
    total="$(sed -n 's/.*"udp_ports_max":[[:space:]]*\([0-9]*\).*/\1/p' <<<"$js")"
    flows="$(sed -n 's/.*"udp_flows":[[:space:]]*\([0-9]*\).*/\1/p' <<<"$js")"
    echo "      PGMax UDP    ${active:-0}/${total:-?} active ports, ${flows:-0} flows"
    return 0
  fi
  if [[ -z "$val" && "$js" == *'"transport":"pgfast"'* ]]; then
    mode="$(sed -n 's/.*"protection":"\([A-Za-z]*\)".*/\1/p' <<<"$js")"
    printf '      %-12s %s\n' "Protection" "$mode"
    return 0
  fi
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

update_core(){
  banner
  echo "Offline cracked build: remote core updates are disabled. The installed core is already patched."
  pause
  return 0
  banner
  local latest dev pick mir="https://${DOMAIN_MIRROR}:${DL_PORT}" fgn="https://${DOMAIN}:${DL_PORT}"
  latest="$(curl -fs --connect-timeout 3 --max-time 6 "$mir/version" 2>/dev/null || curl -fs --connect-timeout 3 --max-time 6 "$fgn/version" 2>/dev/null)"
  latest="$(tr -d '\r\n ' <<<"$latest")"
  [[ "$latest" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || latest="$CORE_LATEST"
  if ! [[ "$latest" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then err "Could not check the latest core version. Check DNS and HTTPS access to both mirrors."; pause; return; fi
  CORE_LATEST="$latest"
  dev="$(curl -fs --connect-timeout 3 --max-time 6 "$mir/version-dev" 2>/dev/null || curl -fs --connect-timeout 3 --max-time 6 "$fgn/version-dev" 2>/dev/null)"
  dev="$(tr -d '\r\n ' <<<"$dev")"
  [[ "$dev" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ && "$dev" != "$latest" && "$(printf '%s\n%s\n' "$latest" "$dev" | sort -V | tail -1)" == "$dev" ]] || dev=""
  refresh_core_version
  echo "Installed core: ${W}${CORE_VER:-none}${N}"; hr
  echo "   ${W}1${N}) ${latest} ${G}(stable)${N}"
  [[ -n "$dev" ]] && echo "   ${W}2${N}) ${dev} ${Y}(dev)${N} ${D}— newest; auto core update keeps it until a newer stable${N}"
  echo "   ${W}0${N}) back"
  echo "${D}Put BOTH servers of a tunnel on the same core.${N}"
  pick="$(ask 'select' '1')"
  case "$pick" in
    1) ;;
    2) [[ -n "$dev" ]] || return; latest="$dev" ;;
    *) return ;;
  esac
  if [[ "$CORE_VER" == "$latest" ]] && [[ "$(ask_yn 'already installed — install it again? (y/n)' 'n')" != "y" ]]; then pause; return; fi
  local f="pengutunnel-${latest#v}${CORE_SUF}"
  local CORE_URL="${fgn}/${f}" CORE_URL_MIR="${mir}/${f}"
  [[ -x "$BIN_PATH" ]] || install_prereqs
  if install_core "$latest"; then
    local failed=0
    any_udp_forward && ensure_nft
    for id in $(list_ids); do
      if ! systemctl restart "$(svc_of "$id")" || ! systemctl is-active --quiet "$(svc_of "$id")"; then
        err "Core updated, but $id failed to restart. Check its logs in menu 2."
        failed=1
      fi
    done
    (( failed )) || ok "Core updated. Check tunnel connections in menu 3."
  fi
  pause
}
# Validate both plain installers and the base64/gzip wrapper made by build.py.
valid_installer(){
  local payload decoded
  [[ -s "$1" ]] && bash -n "$1" 2>/dev/null || return 1
  if grep -q '^SCRIPT_VERSION=' "$1"; then
    decoded="$(cat "$1")" || return 1
  else
    payload="$(awk -F"'" 'NR==2 {print $2}' "$1")"
    [[ -n "$payload" ]] || return 1
    decoded="$(printf '%s' "$payload" | base64 -d | gunzip 2>/dev/null)" || return 1
  fi
  grep -Eq '^SCRIPT_VERSION="[0-9]+\.[0-9]+\.[0-9]+"$' <<<"$decoded" &&
    grep -qx 'need_root' <<<"$decoded" && grep -qx 'menu' <<<"$decoded" &&
    bash -n <<<"$decoded" 2>/dev/null
}
update_script(){
  banner
  echo "Offline cracked build: remote script updates are disabled."
  pause
  return 0
  local tmp
  banner
  if mkdir -p "$INSTALL_DIR" && tmp="$(mktemp "$INSTALL_DIR/.install.XXXXXX")" &&
     fetch2 "$SELF_URL" "$SELF_URL_MIR" "$tmp" && valid_installer "$tmp" &&
     chmod 755 "$tmp" && mv -fT "$tmp" "$INSTALL_DIR/install.sh"; then
    ok "updated → run: bash $INSTALL_DIR/install.sh"
  else
    [[ -z "$tmp" ]] || rm -f -- "$tmp"
    err "Script update failed. Previous installer unchanged. Check mirror access and write permissions for $INSTALL_DIR."
  fi
  pause
}
AU_UNIT="pengu-core-autoupdate"
AU_SCRIPT="${INSTALL_DIR}/autoupdate.sh"
AU_LOG="${INSTALL_DIR}/autoupdate.log"
KP_UNIT="pengu-tunnel-keeper"
KP_SCRIPT="${INSTALL_DIR}/keeper.sh"
KP_LOG="${INSTALL_DIR}/keeper.log"
au_enabled(){ systemctl is-enabled "${AU_UNIT}.timer" >/dev/null 2>&1; }
au_write_script(){
  mkdir -p "$INSTALL_DIR"
  cat > "$AU_SCRIPT" <<'AUS'
BIN=/root/pengutunnel/pengutunnel
LOG=/root/pengutunnel/autoupdate.log
BASES="${PENGU_AU_BASES:-__BASES__}"
log(){ echo "$(date '+%F %T') $*" >> "$LOG"; tail -n 200 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG"; }
systemctl is-enabled --quiet pengu-core-autoupdate.timer || exit 0
systemctl is-active --quiet pengu-core-autoupdate.timer || exit 0
# Cores with coordinated updates perform their own signature checks,
# peer readiness exchange, lock and atomic switch. Never fall back on failure.
if [[ -x "$BIN" ]] && [[ "$("$BIN" -sync-capable 2>/dev/null)" == "sync-v1" ]]; then
  result="$("$BIN" -sync-update 2>&1)"; rc=$?
  [[ -z "$result" ]] || log "$result"
  exit "$rc"
fi
exec 9>/run/pengu-core-autoupdate.lock; flock -n 9 || exit 0
rm -f /root/pengutunnel/autoupdate.failed
[ -x "$BIN" ] || exit 0
case "$(uname -m)" in x86_64|amd64) SUF="" ;; aarch64|arm64) SUF="-arm64" ;; *) exit 0 ;; esac
get(){ for b in $BASES; do curl -fs --connect-timeout 5 --max-time "$2" "$b/$1" && return 0; done; return 1; }
latest="$(get version 15 | tr -d '\r\n ')"
case "$latest" in v[0-9]*.[0-9]*.[0-9]*) ;; *) log "could not read the published version"; exit 0;; esac
cur="$("$BIN" -version 2>/dev/null | awk '{print $2}')"
[ "$cur" = "$latest" ] && exit 0
newest="$(printf '%s\n%s\n' "$cur" "$latest" | sort -V | tail -1)"
[ "$newest" = "$latest" ] || exit 0
ver="${latest#v}"
want="$(get "pengutunnel-${ver}${SUF}.sha256" 15 | tr -dc '0-9a-f' | cut -c1-64)"
[ ${#want} -eq 64 ] || { log "no checksum published for ${latest} yet — skipped"; exit 0; }
tmp="$(mktemp)"; trap 'rm -f "$tmp"' EXIT
for b in $BASES; do
  curl -fs --connect-timeout 5 --max-time 300 "$b/pengutunnel-${ver}${SUF}" -o "$tmp" && [ "$(sha256sum "$tmp" | cut -c1-64)" = "$want" ] && break
  : > "$tmp"
done
[ "$(sha256sum "$tmp" | cut -c1-64)" = "$want" ] || { log "download of ${latest} failed or checksum mismatch — skipped"; exit 0; }
chmod +x "$tmp"
[ "$("$tmp" -version 2>/dev/null | awk '{print $2}')" = "$latest" ] || { log "downloaded core does not report ${latest} — skipped"; exit 0; }
cp -f "$BIN" "${BIN}.prev" || { log "Backup failed. Core unchanged. Check disk space and permissions."; exit 1; }
cp -f "$tmp" "${BIN}.new" && chmod +x "${BIN}.new" && mv -f "${BIN}.new" "$BIN" || { log "Core replacement failed. Check free disk space and permissions."; exit 1; }
license_stop(){
  local lf last
  lf="$(systemctl cat "$1" 2>/dev/null | sed -n 's/^StandardOutput=[a-z]*://p' | tail -1)"
  if [ -f "$lf" ]; then last="$(tail -n 500 "$lf" | awk '/──────/{s=""} /⛔/{s=$0} END{print s}')"
  else last="$(journalctl -u "$1" -n 500 --no-pager -o cat 2>/dev/null | awk '/──────/{s=""} /⛔/{s=$0} END{print s}')"; fi
  case "$last" in *"times in a row"*|*"the proof is for"*) return 0;; esac
  return 1
}
done_units=""; failed_units=""; skipped_units=""
for u in $(systemctl list-unit-files --type=service --no-legend 'pengutunnel-*.service' 2>/dev/null | awk '$2=="enabled"{print $1}'); do
  systemctl is-active --quiet "$u" || ! license_stop "$u" || { skipped_units+=" ${u%.service}"; continue; }
  systemctl reset-failed "$u" 2>/dev/null
  n="${u%.service}"; if systemctl restart "$u" && systemctl is-active --quiet "$u"; then done_units+=" ${n#pengutunnel-}"; else failed_units+=" ${n#pengutunnel-}"; fi
done
log "Core updated ${cur} -> ${latest}. Restarted:${done_units:- none}."
[[ -z "$skipped_units" ]] || log "Skipped due to license status:$skipped_units"
[[ -z "$failed_units" ]] || { log "Restart failed:$failed_units. Check service logs in menu 2."; exit 1; }
AUS
  local bases="https://${DOMAIN}:${DL_PORT} https://${DOMAIN_MIRROR}:${DL_PORT} https://${DOMAIN_OLD}:${DL_PORT} https://${DOMAIN_MIRROR_OLD}:${DL_PORT}"
  if [[ "$SYS_LOC" == "IR" || "$SYS_LOC" == "Iran" ]]; then
    bases="https://${DOMAIN_MIRROR}:${DL_PORT} https://${DOMAIN}:${DL_PORT} https://${DOMAIN_MIRROR_OLD}:${DL_PORT} https://${DOMAIN_OLD}:${DL_PORT}"
  fi
  sed -i "s#__BASES__#${bases}#" "$AU_SCRIPT"
  chmod 755 "$AU_SCRIPT"
}
kp_install(){
  mkdir -p "$INSTALL_DIR"
  cat > "$KP_SCRIPT" <<'KPS'
LOG=/root/pengutunnel/keeper.log
log(){ echo "$(date '+%F %T') $*" >> "$LOG"; tail -n 200 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG"; }
exec 9>/run/pengu-tunnel-keeper.lock; flock -n 9 || exit 0
flock -n /run/pengu-core-autoupdate.lock true 2>/dev/null || exit 0
license_stop(){
  local lf last
  lf="$(systemctl cat "$1" 2>/dev/null | sed -n 's/^StandardOutput=[a-z]*://p' | tail -1)"
  if [ -f "$lf" ]; then last="$(tail -n 500 "$lf" | awk '/──────/{s=""} /⛔/{s=$0} END{print s}')"
  else last="$(journalctl -u "$1" -n 500 --no-pager -o cat 2>/dev/null | awk '/──────/{s=""} /⛔/{s=$0} END{print s}')"; fi
  case "$last" in *"times in a row"*|*"the proof is for"*) return 0;; esac
  return 1
}
for u in $(systemctl list-unit-files --type=service --no-legend 'pengutunnel-*.service' 2>/dev/null | awk '$2=="enabled"{print $1}'); do
  case "$(systemctl show -p ActiveState --value "$u" 2>/dev/null)" in active|activating|reloading|deactivating) continue;; esac
  license_stop "$u" && continue
  systemctl reset-failed "$u" 2>/dev/null
  n="${u%.service}"; n="${n#pengutunnel-}"
  if systemctl start "$u" 2>/dev/null && systemctl is-active --quiet "$u"; then log "${n} is running again. Check the connection in menu 3."
  else log "${n} is not running and could not be started"; fi
done
KPS
  chmod 755 "$KP_SCRIPT"
  if [[ ! -f "${SERVICE_DIR}/${KP_UNIT}.service" || ! -f "${SERVICE_DIR}/${KP_UNIT}.timer" ]]; then
    cat > "${SERVICE_DIR}/${KP_UNIT}.service" <<EOF
[Unit]
Description=pengutunnel tunnel keeper (starts a stopped tunnel again)
[Service]
Type=oneshot
ExecStart=/bin/bash ${KP_SCRIPT}
EOF
    cat > "${SERVICE_DIR}/${KP_UNIT}.timer" <<EOF
[Unit]
Description=pengutunnel tunnel keeper (every minute)
[Timer]
OnBootSec=2min
OnUnitActiveSec=1min
AccuracySec=5s
[Install]
WantedBy=timers.target
EOF
    systemctl daemon-reload
  fi
  systemctl is-enabled "${KP_UNIT}.timer" >/dev/null 2>&1 || systemctl enable --now "${KP_UNIT}.timer" >/dev/null 2>&1
}
au_enable(){
  au_disable >/dev/null 2>&1 || true
  err "Auto core update is disabled in the offline cracked build."
  return 1
  au_write_script
  cat > "${SERVICE_DIR}/${AU_UNIT}.service" <<EOF
[Unit]
Description=pengutunnel auto core update
After=network-online.target
Wants=network-online.target
[Service]
Type=oneshot
TimeoutStartSec=10min
ExecStart=/bin/bash ${AU_SCRIPT}
EOF
  cat > "${SERVICE_DIR}/${AU_UNIT}.timer" <<EOF
[Unit]
Description=pengutunnel auto core update (coordinated)
[Timer]
OnBootSec=45s
OnCalendar=*-*-* *:*:00
AccuracySec=1s
RandomizedDelaySec=0
[Install]
WantedBy=timers.target
EOF
  systemctl daemon-reload && systemctl enable "${AU_UNIT}.timer" >/dev/null 2>&1 && systemctl restart "${AU_UNIT}.timer" && kp_install
}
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
auto_update_menu(){
  banner
  if au_enabled || au_running; then
    echo "Auto core update: $(au_status)"
    if ! au_running; then warn "Update timer is stopped. Check systemctl status ${AU_UNIT}.timer."
    else echo "Scheduled checks are active. Coordinated updates need support on both servers."; fi
    [[ -s "$AU_LOG" ]] && { echo; echo "${D}core updates (${AU_LOG}):${N}"; tail -n 5 "$AU_LOG"; }
    [[ -s "$KP_LOG" ]] && { echo; echo "${D}tunnels started again (${KP_LOG}):${N}"; tail -n 5 "$KP_LOG"; }
    echo
    if [[ "$(ask_yn 'turn auto core update OFF? (y/n)' 'n')" == "y" ]]; then if au_disable && ! au_enabled && ! systemctl is-active --quiet "${AU_UNIT}.timer"; then ok "auto core update OFF"; else err "Could not confirm automatic updates are off. Check systemctl status ${AU_UNIT}.timer."; fi; fi
  else
    echo "Auto core update is ${R}OFF${N}."
    echo "When ON, timers check for updates and try to start stopped tunnels."
    echo "Enable it on ${W}both${N} servers for coordinated updates."
    echo
    if [[ "$(ask_yn 'turn auto core update ON? (y/n)' 'n')" == "y" ]]; then
      refresh_core_version
      if [[ -n "$CORE_VER" ]]; then au_enable && au_enabled && au_running && ok "auto core update ON (logs: ${AU_LOG}, ${KP_LOG})" || err "Could not enable automatic updates. Check systemctl status $AU_UNIT.timer."
      else err "A working core is required. Install or repair it in menu 6."; fi
    fi
  fi
  pause
}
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
  if [[ "$(_tr_type "$conf")" == pgfast ]]; then
    warn 'PGFast is UDP only. Use tcpfwd for TCP PROXY protocol and x-ui IP limit.'
    pause
    return 0
  fi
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
      "  ${B}5. Auto core update${N} [$auto]"
      "  ${G}6. Update core${N}"
      "  ${G}7. Update script${N}"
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

_offline_disable_updates(){
  systemctl disable --now pengu-core-autoupdate.timer >/dev/null 2>&1 || true
  rm -f "${SERVICE_DIR}/pengu-core-autoupdate.timer" "${SERVICE_DIR}/pengu-core-autoupdate.service" "${INSTALL_DIR}/autoupdate.sh" "${INSTALL_DIR}/autoupdate.failed"
  rm -f /run/pengutunnel/license-refused-* /run/pengutunnel/retry-at-* /run/pengutunnel/no-proof-since-* 2>/dev/null || true
  systemctl daemon-reload >/dev/null 2>&1 || true
}
_offline_disable_updates
need_root
load_sysinfo
if [[ -n "$LOCAL_CORE" && -f "$LOCAL_CORE" ]]; then
  ensure_core || { [[ -t 0 ]] && pause; }
elif [[ ! -x "$BIN_PATH" ]] && ! ensure_core && [[ -t 0 ]]; then
  # Let the user read the download error before the menu clears the screen.
  pause
fi
menu
