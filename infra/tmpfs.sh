#!/usr/bin/env bash
# On the VM: put ~/.murmur (records, timeline) and the run folder on tmpfs, or take them off again.
#   infra/tmpfs.sh on | off     keeps ~/.murmur's config and installed artifacts, moves nothing else
# The run folder is ~/swarm/runs/tmp-work, which the runs write into when RUN=runs/tmp-work/...
set -euo pipefail
case "${1:-}" in
  on)
    mountpoint -q ~/.murmur && { echo "already on"; exit 0; }
    K=$(mktemp -d); for x in $(ls -A ~/.murmur); do case $x in records|sessions|running|conversations) ;; *) cp -a ~/.murmur/$x "$K"/;; esac; done
    sudo mount -t tmpfs -o size=24g,uid=$(id -u),gid=$(id -g),mode=700 tmpfs ~/.murmur; cp -a "$K"/. ~/.murmur/
    mkdir -p ~/swarm/runs/tmp-work; sudo mount -t tmpfs -o size=24g,uid=$(id -u),gid=$(id -g),mode=755 tmpfs ~/swarm/runs/tmp-work
    echo "tmpfs on";;
  off)
    sudo umount ~/swarm/runs/tmp-work 2>/dev/null || true; sudo umount ~/.murmur 2>/dev/null || true; echo "tmpfs off";;
  *) echo "usage: infra/tmpfs.sh on|off"; exit 2;;
esac
