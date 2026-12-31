#!/usr/bin/env bash
# Allow web traffic before the unconditional reject in OCI Ubuntu images.
set -euo pipefail

rules_file="$1"
reject='-A INPUT -j REJECT --reject-with icmp-host-prohibited'
allow='-A INPUT -p tcp -m state --state NEW -m multiport --dports 80,443 -j ACCEPT'

if [[ -f "$rules_file" ]] && grep -Fxq -- "$reject" "$rules_file"; then
  if [[ -L "$rules_file" ]]; then
    printf 'Error: refusing to replace symlinked firewall rules: %s\n' "$rules_file" >&2
    exit 1
  fi
  temporary="$(mktemp "${rules_file}.XXXXXX")"
  trap 'rm -f -- "$temporary"' EXIT
  cp -p -- "$rules_file" "$temporary"
  awk -v reject="$reject" -v allow="$allow" '
    $0 == reject && !seen_reject {
      if (!seen_allow) print allow
      seen_reject = 1
    }
    $0 == allow && !seen_reject { seen_allow = 1 }
    { print }
  ' "$rules_file" > "$temporary"
  if ! cmp -s -- "$rules_file" "$temporary"; then
    mv -f -- "$temporary" "$rules_file"
    printf 'Updated %s to allow HTTP and HTTPS before the legacy reject rule.\n' "$rules_file"
  fi
fi

input_rules="$(iptables -S INPUT)"
position="$(printf '%s\n' "$input_rules" | awk -v reject="$reject" -v allow="$allow" '
  /^-A INPUT / { position++ }
  $0 == allow { seen_allow = 1 }
  $0 == reject {
    if (!seen_allow) print position
    exit
  }
')"
if [[ -n "$position" ]]; then
  iptables -I INPUT "$position" -p tcp -m state --state NEW -m multiport --dports 80,443 -j ACCEPT
  printf 'Allowed HTTP and HTTPS before the active legacy reject rule.\n'
  if [[ ! -f "$rules_file" ]] || ! grep -Fxq -- "$reject" "$rules_file"; then
    printf 'Warning: the active reject rule is not in %s; check how it is restored at boot.\n' "$rules_file" >&2
  fi
fi
