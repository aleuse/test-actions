#!/usr/bin/env bash
# Keep the runner's resolver unchanged; only recover Ubuntu archive names when
# its system DNS cannot resolve them. APT still verifies signed repositories.
set -euo pipefail

hosts=(azure.archive.ubuntu.com archive.ubuntu.com security.ubuntu.com)
# D-14: en runners arm64 los paquetes salen de ports.ubuntu.com; en x64 la lista no cambia.
case "${UNAME_M:-$(uname -m)}" in aarch64 | arm64) hosts+=(ports.ubuntu.com) ;; esac
if [ "${LIBVIPS_PRINT_HOSTS:-0}" = 1 ]; then printf '%s\n' "${hosts[@]}"; exit 0; fi

backup=$(mktemp)
apt_log=$(mktemp)
sudo cp /etc/hosts "$backup"
cleanup() {
  status=$?
  trap - EXIT
  if ! sudo cp "$backup" /etc/hosts || ! sudo cmp -s "$backup" /etc/hosts; then
    echo '::error::Could not restore /etc/hosts after installing libvips.'
    status=1
  fi
  rm -f "$backup" "$apt_log"
  exit "$status"
}
trap cleanup EXIT

for host in "${hosts[@]}"; do
  if timeout 5s getent ahostsv4 "$host" >/dev/null 2>&1; then
    continue
  fi
  echo "::warning::System DNS could not resolve $host; trying authenticated DNS over HTTPS."
  if ! address=$(curl --fail --silent --connect-timeout 10 --max-time 20 -H 'accept: application/dns-json' "https://cloudflare-dns.com/dns-query?name=$host&type=A" | python3 -c 'import ipaddress,json,sys; d=json.load(sys.stdin); a=[ipaddress.ip_address(x["data"]) for x in d.get("Answer", []) if x.get("type") == 1]; print(next(str(x) for x in a if x.version == 4 and x.is_global))' 2>/dev/null); then
    echo "::error::Could not obtain a public IPv4 address for $host."
    exit 1
  fi
  printf '%s %s\n' "$address" "$host" | sudo tee -a /etc/hosts >/dev/null
done

if ! sudo apt-get update >"$apt_log" 2>&1; then
  echo '::error::Failed to update APT package indexes.'
  sed -E 's/([0-9]{1,3}\.){3}[0-9]{1,3}/[IP]/g' "$apt_log" | tail -n 40
  exit 1
fi
if ! sudo apt-get install -y --no-install-recommends libvips >"$apt_log" 2>&1; then
  echo '::error::Failed to install libvips.'
  sed -E 's/([0-9]{1,3}\.){3}[0-9]{1,3}/[IP]/g' "$apt_log" | tail -n 40
  exit 1
fi
echo 'libvips installed successfully.'
