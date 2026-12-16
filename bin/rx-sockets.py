#!/usr/bin/env python3
# rx-sockets.py <dir>: removes the rx control sockets in <dir> whose ssh
# master is gone (connect refused). A dead socket left on disk makes ssh stop
# sharing its connection ("already exists, disabling multiplexing"), so every
# call opens its own until Railway's per-service limit refuses them. A
# master's temporary socket has a dot in its name and is left alone.
import glob
import os
import socket
import sys

for path in glob.glob(os.path.join(sys.argv[1], "cm-*")):
    if "." in os.path.basename(path):
        continue
    s = socket.socket(socket.AF_UNIX)
    try:
        s.connect(path)
    except ConnectionRefusedError:
        os.remove(path)
    except OSError:
        pass
    finally:
        s.close()
