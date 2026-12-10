"""Hold a POSIX lock until the owning OTP listener closes its port."""
import fcntl
import os
import sys

with open(os.path.join(sys.argv[1], ".writer.lock"), "a+b") as journal:
    try:
        fcntl.flock(journal, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        sys.exit(1)
    sys.stdout.buffer.write(b"ready\n")
    sys.stdout.buffer.flush()
    sys.stdin.buffer.read(1)
