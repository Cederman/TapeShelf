#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Report only the local viewfinder and this project's synthetic soak test.
# macOS ps provides rolling %CPU and instantaneous resident kilobytes.
# Use parent pid to avoid counting any unrelated media tools.
set -eu
sample=0
while [ "$sample" -lt 25 ]; do
  sample=$((sample+1))
  /bin/ps -axo pid=,ppid=,%cpu=,rss=,comm= | /usr/bin/awk -v i="$sample" '
    $NF ~ /(^|\/)(evc-preview|endurance-tests|preview-stress)$/ {
      name=$NF
      sub(/^.*\//,"",name)
      kind[$1]=name; cp[name]+=$3; ram[name]+=$4; count[name]++
    }
    $NF ~ /(^|\/)(ffprobe|ffmpeg)$/ {owner[$1]=$2; cpu[$1]=$3; mem[$1]=$4}
    END {
      for (pid in owner) if (owner[pid] in kind) {
        key=kind[owner[pid]]; children[key]++; helperCpu[key]+=cpu[pid]; helperRSS[key]+=mem[pid]
      }
      for (name in count) printf "%d %s %d %.1f %d %d %.1f %d\n",i,name,count[name],cp[name],ram[name],children[name],helperCpu[name],helperRSS[name]
    }'
  if [ "$sample" -lt 25 ]; then /bin/sleep 2; fi
done
