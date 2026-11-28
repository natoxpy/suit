# net.sh: network modes for containers.
#   open    podman's default network: internet and host services
#   none    no network at all
#   model   only the allowed hosts, through a per-run proxy. The agent sits on a network
#           with no way out; the proxy sits on that one and on a normal one.

SUIT_NET_INTERNAL=suit-internal # no route out: model-mode containers join only this one
SUIT_NET_EGRESS=suit-egress     # normal network with internet: only the proxy joins it

# suit_net_networks   creates the two networks the first time they are needed.
suit_net_networks() {
  engine network exists "$SUIT_NET_INTERNAL" 2>/dev/null ||
    engine network create --internal "$SUIT_NET_INTERNAL" >/dev/null
  engine network exists "$SUIT_NET_EGRESS" 2>/dev/null ||
    engine network create "$SUIT_NET_EGRESS" >/dev/null
}

# suit_net_hosts   prints the allowed hosts, one per line, sorted: the runner's RUNNER_HOSTS,
# yours for every agent from SUIT_NET_ALLOW, and yours for this agent only from
# SUIT_NET_ALLOW_<agent> (all space-separated).
suit_net_hosts() {
  local var="SUIT_NET_ALLOW_${RUNNER_NAME:-}"
  local -a mine=()
  read -r -a mine <<<"${SUIT_NET_ALLOW:-} ${!var:-}" # ${!var}: the variable named in var
  ((${#RUNNER_HOSTS[@]} + ${#mine[@]})) || return 0
  printf '%s\n' "${RUNNER_HOSTS[@]}" "${mine[@]}" | sort -u
}

# suit_net_proxy RUN   starts this run's proxy, allowing the hosts in RUN/allowed-hosts.
# Sets SUIT_PROXY to its address (http://IP:8888) and SUIT_NET_FLAGS to the flags a container
# needs to use it. The proxy is removed when suit exits.
# Needs SUIT_HARDEN (suit_harden_flags) to be filled first.
suit_net_proxy() {
  local run="$1" name ip
  name="suit-proxy-${run##*.}" # run.Ab12Cd -> suit-proxy-Ab12Cd
  mkdir -p "$run/proxylog" # this run's own proxy log; suit_net_report reads it afterwards
  suit_net_networks

  SUIT_CLEANUP_CONTAINERS+=("$name")
  engine run -d --rm --name "$name" "${SUIT_HARDEN[@]}" \
    --network "$SUIT_NET_EGRESS" --network "$SUIT_NET_INTERNAL" \
    -v "$run/allowed-hosts:/etc/tinyproxy/filter:ro" \
    -v "$run/proxylog:/log" \
    "$SUIT_IMAGE_PREFIX-proxy" >/dev/null

  # Use the proxy's address on the internal network, so the agent needs no DNS.
  ip="$(engine inspect --format "{{(index .NetworkSettings.Networks \"$SUIT_NET_INTERNAL\").IPAddress}}" "$name")"
  [[ -n $ip ]] || {
    echo "suit run: could not find the proxy's address" >&2
    return 1
  }
  SUIT_PROXY="http://$ip:8888"

  # Both spellings: some tools read only the upper-case names, others (curl) only lower-case.
  # shellcheck disable=SC2034  # used by run.sh and doctor.sh
  SUIT_NET_FLAGS=(--network "$SUIT_NET_INTERNAL"
    -e "HTTP_PROXY=$SUIT_PROXY" -e "HTTPS_PROXY=$SUIT_PROXY" -e "NO_PROXY=localhost,127.0.0.1"
    -e "http_proxy=$SUIT_PROXY" -e "https_proxy=$SUIT_PROXY" -e "no_proxy=localhost,127.0.0.1")
}

# suit_net_report RUN LABEL   after a run in network mode 'model': says which hosts the proxy
# refused (on stderr, so a plan run puts it in the plan's log, a session shows it at the end),
# and adds them to $SUIT_DATA/logs/proxy.log, a short history trimmed to its last 1000 lines.
suit_net_report() {
  local run="$1" label="$2" hist="$SUIT_DATA/logs/proxy.log" h list
  local -a hosts=()
  [[ -f $run/proxylog/proxy.log ]] || return 0
  # tinyproxy writes: NOTICE ... Proxying refused on filtered domain "example.org"
  mapfile -t hosts < <(sed -n 's/.*Proxying refused on filtered domain "\([^"]*\)".*/\1/p' \
    "$run/proxylog/proxy.log" | sort -u)
  ((${#hosts[@]})) || return 0
  list="$(printf '%s, ' "${hosts[@]}")" # "a, b, " ...
  echo "suit: the proxy refused: ${list%, } (add them to SUIT_NET_ALLOW, or SUIT_NET_ALLOW_${RUNNER_NAME:-<agent>} for this agent only, in suit.env if they are needed)" >&2
  mkdir -p "${hist%/*}"
  for h in "${hosts[@]}"; do
    printf '%s %s refused %s\n' "$(date '+%F %T')" "$label" "$h" >>"$hist"
  done
  if (($(wc -l <"$hist") > 1000)); then
    tail -n 1000 -- "$hist" >"$hist.new" && mv -- "$hist.new" "$hist"
  fi
  return 0
}
