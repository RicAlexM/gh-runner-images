#!/usr/bin/env bash
# Verify the actual Sysbox nested engine and the same SSH Unix socket
# transport that GitLab Docker Autoscaler uses. No GitLab access required.
set -euo pipefail
image="${1:?usage: tests/test-gitlab-image.sh image}"
tmp=$(mktemp -d)
name="gitlab-image-test-$$"
net="$name-net"
bad="$name-bad"
cleanup() {
  status=$?
  if [[ $status -ne 0 ]]; then
    docker logs "$name" >&2 || true
    docker exec "$name" stat -c '%A %U %G %n' /var/run/docker.sock >&2 || true
    docker exec "$name" id gitlab-runner >&2 || true
  fi
  if [[ -n ${tunnel:-} ]]; then kill "$tunnel" 2>/dev/null || true; fi
  docker rm -fv "$name" "$bad" >/dev/null 2>&1 || true
  docker network rm "$net" >/dev/null 2>&1 || true
  rm -rf "$tmp"
}
trap cleanup EXIT
# Verify no host keys were baked into the published image.
docker run --rm --entrypoint bash "$image" -c '! compgen -G "/etc/ssh/ssh_host_*" && command -v dockerd && command -v sshd'
if docker run --name "$bad" --runtime runc "$image" >"$tmp/no-runtime.log" 2>&1; then
  echo 'guest accepted ordinary Docker runtime' >&2
  exit 1
fi
grep -F 'requires an isolated, non-host-root user namespace' "$tmp/no-runtime.log"
docker rm -v "$bad" >/dev/null
# Missing bootstrap keys also fails closed under the correct runtime.
if docker run --name "$bad" --runtime sysbox-runc "$image" >"$tmp/no-key.log" 2>&1; then
  echo 'guest accepted missing SSH keys' >&2
  exit 1
fi
grep -F 'missing per-instance SSH keys' "$tmp/no-key.log"

ssh-keygen -t ed25519 -N '' -f "$tmp/client" -q
ssh-keygen -t ed25519 -N '' -f "$tmp/host" -q
ssh-keygen -t ed25519 -N '' -f "$tmp/unauthorized" -q
docker network create --driver bridge --opt com.docker.network.bridge.enable_icc=false "$net" >/dev/null
docker create --name "$name" --runtime=sysbox-runc --network "$net" -p 127.0.0.1::22 "$image" >/dev/null
docker cp "$tmp/client.pub" "$name:/etc/gh-runners-gitlab/authorized_keys"
docker cp "$tmp/host" "$name:/etc/gh-runners-gitlab/ssh_host_ed25519_key"
docker start "$name" >/dev/null
ready=false
for ((i=0; i<120; i++)); do
  status=$(docker inspect --format '{{.State.Status}} {{.State.Health.Status}}' "$name")
  case "$status" in
    'running healthy') ready=true; break ;;
    exited*|dead*) docker logs "$name"; exit 1 ;;
  esac
  sleep 1
done
if [[ "$ready" != true ]]; then docker logs "$name"; echo 'guest not healthy' >&2; exit 1; fi
binding=$(docker port "$name" 22/tcp)
[[ "$binding" =~ ^127\.0\.0\.1:([0-9]+)$ ]]
port="${BASH_REMATCH[1]}"
printf '[127.0.0.1]:%s %s\n' "$port" "$(cat "$tmp/host.pub")" >"$tmp/known_hosts"
opts=(-o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$tmp/known_hosts" -o ConnectTimeout=5 -p "$port")
ssh "${opts[@]}" -i "$tmp/client" gitlab-runner@127.0.0.1 'test "$(id -gn)" = "$(stat -c %G /var/run/docker.sock)" && docker info >/dev/null'
if ssh "${opts[@]}" -i "$tmp/unauthorized" gitlab-runner@127.0.0.1 true; then
  echo 'guest accepted an unauthorized key' >&2
  exit 1
fi
# OpenSSH's local forwarding permission must still deny actual TCP targets.
if timeout 10 ssh "${opts[@]}" -i "$tmp/client" -W 127.0.0.1:22 gitlab-runner@127.0.0.1 \
  </dev/null >"$tmp/denied-tcp.log" 2>&1; then
  echo 'guest allowed TCP forwarding' >&2
  exit 1
fi
grep -F 'administratively prohibited' "$tmp/denied-tcp.log"
# The connector forwards a local Unix socket to the guest Docker socket.
ssh "${opts[@]}" -o ExitOnForwardFailure=yes -i "$tmp/client" -N \
  -L "$tmp/docker.sock:/var/run/docker.sock" gitlab-runner@127.0.0.1 &
tunnel=$!
for ((i=0; i<20; i++)); do [[ -S "$tmp/docker.sock" ]] && break; sleep 1; done
DOCKER_HOST="unix://$tmp/docker.sock" docker info >/dev/null
# Creating an actual nested container exercises mount, cgroup and namespace
# setup that an engine-info request alone cannot validate.
DOCKER_HOST="unix://$tmp/docker.sock" docker run --rm alpine:3.23 sh -c 'printf "%s\n" nested-job-ok' | grep -Fx nested-job-ok
docker inspect "$name" --format '{{.HostConfig.Privileged}} {{.HostConfig.Runtime}}' | grep -Fx 'false sysbox-runc'
printf 'GitLab image isolation and SSH forwarding checks passed\n'
