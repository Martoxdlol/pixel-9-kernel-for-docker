#!/bin/bash
cd ~/shusky-kernel
while true; do
  avail=$(df --output=avail / | tail -1)          # KB
  if [ "$avail" -lt 15728640 ]; then              # < 15 GB
    date -u "+DISKGUARD TRIPPED %Y-%m-%dT%H:%M:%SZ avail_kb=$avail" >> diskguard.log
    pkill -f 'repo sync'; pkill -f 'git fetch'; pkill -f 'index-pack'
    touch sync.aborted
    exit 1
  fi
  [ -f sync.done ] && exit 0
  sleep 15
done
