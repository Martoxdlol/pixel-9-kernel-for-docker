#!/usr/bin/env python3
"""Redirect hardcoded /run/* paths in the Docker binaries to /tmp/*.

Android's / is a read-only ext4 with no /run, and dockerd/containerd/runc
hardcode /run/docker, /run/containerd and /run/runc with no flag to override.
/tmp IS a writable tmpfs on Android, and each replacement is byte-identical in
length, so the strings can be patched in place without relocating anything.

    /run/docker     -> /tmp/docker       (11 bytes)
    /run/containerd -> /tmp/containerd   (15 bytes)
    /run/runc       -> /tmp/runc         (9 bytes)

Usage: patch-run-paths.py <dir-with-extracted-docker-binaries>
Writes <name>.patched beside each modified binary.
"""
import sys, os

PAIRS = [(b'/run/containerd', b'/tmp/containerd'),
         (b'/run/docker',     b'/tmp/docker'),
         (b'/run/runc',       b'/tmp/runc')]
TARGETS = ['dockerd', 'containerd', 'containerd-shim-runc-v2', 'runc',
           'docker', 'docker-proxy', 'ctr']

def main(d):
    for name in TARGETS:
        p = os.path.join(d, name)
        if not os.path.exists(p):
            continue
        blob = open(p, 'rb').read()
        size = len(blob)
        hits = []
        for old, new in PAIRS:
            assert len(old) == len(new), 'replacement must not change length'
            n = blob.count(old)
            if n:
                blob = blob.replace(old, new)
                hits.append(f'{old.decode()}x{n}')
        assert len(blob) == size, f'{name}: size changed, refusing to write'
        if hits:
            open(p + '.patched', 'wb').write(blob)
            print(f'{name:26s} patched: {", ".join(hits)}')
        else:
            print(f'{name:26s} no /run paths')

if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    main(sys.argv[1])
