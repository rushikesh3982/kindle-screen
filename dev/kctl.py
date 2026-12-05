#!/usr/bin/env python3
"""Run a shell command on the Kindle through the dev link and print its output.

  python3 kctl.py 'uname -a'
  python3 kctl.py -f some_script.sh
  python3 kctl.py --timeout 120 'long command'
  python3 kctl.py --status          # when did the Kindle last poll?
"""
import argparse
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
QUEUE = os.path.join(HERE, "queue")
RESULTS = os.path.join(HERE, "results")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("command", nargs="?")
    ap.add_argument("-f", "--file")
    ap.add_argument("--timeout", type=float, default=60)
    ap.add_argument("--status", action="store_true")
    args = ap.parse_args()

    if args.status:
        try:
            age = time.time() - float(open(os.path.join(HERE, "last_seen")).read())
            print(f"Kindle last polled {age:.0f}s ago")
        except FileNotFoundError:
            print("Kindle has never polled")
        return

    script = open(args.file).read() if args.file else args.command
    if not script:
        ap.error("give a command or -f FILE")

    job_id = time.strftime("%Y%m%d-%H%M%S-") + f"{time.time_ns() % 1_000_000:06d}"
    tmp = os.path.join(QUEUE, job_id + ".tmp")
    with open(tmp, "w") as f:
        f.write(script if script.endswith("\n") else script + "\n")
    os.rename(tmp, os.path.join(QUEUE, job_id + ".sh"))

    out = os.path.join(RESULTS, job_id + ".out")
    deadline = time.time() + args.timeout
    while time.time() < deadline:
        if os.path.exists(out):
            sys.stdout.write(open(out, errors="replace").read())
            return
        time.sleep(0.2)
    # Not picked up / not finished: withdraw it if it was never sent.
    pending = os.path.join(QUEUE, job_id + ".sh")
    if os.path.exists(pending):
        os.remove(pending)
        sys.exit("timed out: the Kindle never picked up the command (is the dev link running?)")
    sys.exit(f"timed out waiting for output of {job_id} (it may still be running)")


if __name__ == "__main__":
    main()
