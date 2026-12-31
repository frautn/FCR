#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -f -- "$tmp/iptables" "$tmp/active" "$tmp/active.new" "$tmp/rules" "$tmp/link" "$tmp/calls" "$tmp/stderr"; rmdir "$tmp"' EXIT

cat > "$tmp/iptables" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$1" == "-S" && "$2" == "INPUT" ]]; then
  cat "$FIXTURE/active"
elif [[ "$1" == "-I" && "$2" == "INPUT" ]]; then
  printf '%s\n' "$*" >> "$FIXTURE/calls"
  awk -v pos="$3" '
    /^-A INPUT / { n++ }
    n == pos && !inserted {
      print "-A INPUT -p tcp -m state --state NEW -m multiport --dports 80,443 -j ACCEPT"
      inserted = 1
    }
    { print }
  ' "$FIXTURE/active" > "$FIXTURE/active.new"
  mv "$FIXTURE/active.new" "$FIXTURE/active"
else
  exit 1
fi
MOCK
chmod +x "$tmp/iptables"
export FIXTURE="$tmp" PATH="$tmp:$PATH"

reject='-A INPUT -j REJECT --reject-with icmp-host-prohibited'
allow='-A INPUT -p tcp -m state --state NEW -m multiport --dports 80,443 -j ACCEPT'
helper="$root/docker/configure-oci-firewall.sh"

cat > "$tmp/rules" <<EOF
*filter
:INPUT ACCEPT [0:0]
-A INPUT -p tcp -m tcp --dport 22 -j ACCEPT
$reject
COMMIT
EOF
chmod 640 "$tmp/rules"
printf '%s\n' '-P INPUT DROP' '-A INPUT -p tcp -m tcp --dport 22 -j ACCEPT' "$reject" > "$tmp/active"
bash "$helper" "$tmp/rules"
[[ "$(sed -n '4p' "$tmp/rules")" == "$allow" ]]
[[ "$(sed -n '5p' "$tmp/rules")" == "$reject" ]]
[[ "$(stat -c '%a' "$tmp/rules")" == 640 ]]
[[ "$(sed -n '3p' "$tmp/active")" == "$allow" ]]
[[ "$(cat "$tmp/calls")" == '-I INPUT 2 -p tcp -m state --state NEW -m multiport --dports 80,443 -j ACCEPT' ]]

bash "$helper" "$tmp/rules"
[[ "$(grep -Fxc -- "$allow" "$tmp/rules")" == 1 ]]
[[ "$(wc -l < "$tmp/calls")" == 1 ]]

printf '%s\n' '*filter' "$reject" "$allow" 'COMMIT' > "$tmp/rules"
printf '%s\n' '-P INPUT DROP' "$reject" "$allow" > "$tmp/active"
bash "$helper" "$tmp/rules"
[[ "$(sed -n '2p' "$tmp/rules")" == "$allow" ]]
[[ "$(sed -n '2p' "$tmp/active")" == "$allow" ]]

printf '%s\n' '*filter' 'COMMIT' > "$tmp/rules"
printf '%s\n' '-P INPUT DROP' '-A INPUT -j ufw-before-input' > "$tmp/active"
rm "$tmp/calls"
bash "$helper" "$tmp/rules"
[[ ! -e "$tmp/calls" ]]
[[ "$(wc -l < "$tmp/rules")" == 2 ]]

printf '%s\n' '-P INPUT DROP' "$reject" > "$tmp/active"
bash "$helper" "$tmp/rules" 2> "$tmp/stderr"
grep -Fq 'check how it is restored at boot' "$tmp/stderr"

printf '%s\n' '*filter' "$reject" 'COMMIT' > "$tmp/rules"
ln -s "$tmp/rules" "$tmp/link"
if bash "$helper" "$tmp/link" 2> "$tmp/stderr"; then
  printf 'Expected symlinked firewall rules to be rejected\n' >&2
  exit 1
fi
grep -Fq 'refusing to replace symlinked firewall rules' "$tmp/stderr"

printf 'Firewall installer tests passed.\n'
