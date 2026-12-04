#!/usr/bin/env bash
# First process of a system unit started with Delegate=yes (see full_delegated.sh). It moves itself into a leaf cgroup so
# the unit's own cgroup holds no process, turns on the memory, pids, cpu and io controllers for the cgroups below it, and
# then runs the command it was given. Every `mur run` that command starts adopts the unit's cgroup as its delegated parent.
U=/sys/fs/cgroup$(cut -d: -f3 /proc/self/cgroup)
mkdir -p "$U/launcher" && echo $$ > "$U/launcher/cgroup.procs"
echo "+memory +pids +cpu +io" > "$U/cgroup.subtree_control" || echo "delegated_launch: enabling the controllers failed" >&2
exec "$@"
