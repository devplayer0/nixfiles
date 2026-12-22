"""Forced command for CI's key to Harmonia's store.

Runs only the commands that `ci/harmonia.py` sends, without a shell. Takes the
store's root, `HOME` for its commands and the directories to find them in.
"""

import os
import re
import shlex
import subprocess
import sys

store, home, path = sys.argv[1:]
profile_dir = f"{store}/nix/var/nix/profiles"

PROFILE = rf"{re.escape(profile_dir)}/[a-z][a-z0-9-]*"
STORE_PATH = r"/nix/store/[0-9a-z]{32}-[A-Za-z0-9+._?=-]+"

VALIDITY = [
    "xargs", "-r", "-0", "nix-store", "--check-validity", "--print-invalid",
]

# A pattern for each argument; `...` repeats the one before it
ALLOWED = [
    ["nix-daemon", "--stdio", "--store", re.escape(store)],
    [re.escape(word) for word in VALIDITY],
    ["nix-store", "--import"],
    ["nix-env", "-p", PROFILE, "--set", STORE_PATH],
    ["nix-env", "-p", PROFILE, "--delete-generations", "[0-9]+", ...],
    ["nix-collect-garbage"],
    ["readlink", PROFILE],
    [
        "find", re.escape(profile_dir), "-maxdepth", "1", "-type", "l",
        "-name", r"[a-z][a-z0-9-]*-\*-link", "-printf", r"%f %T@\\n",
    ],
]


def matches(command, patterns):
    if patterns[-1] is ...:
        repeats = len(command) - len(patterns) + 1
        patterns = patterns[:-1] + [patterns[-2]] * repeats

    return len(command) == len(patterns) and all(
        re.fullmatch(pattern, word)
        for pattern, word in zip(patterns, command)
    )


original = os.environ.get("SSH_ORIGINAL_COMMAND", "")
try:
    command = shlex.split(original)
except ValueError:
    sys.exit("invalid quoting")

# `nix copy` starts the daemon without these; they're set below regardless
prefix = ["env", f"HOME={home}", f"NIX_REMOTE={store}"]
if command[:len(prefix)] == prefix:
    command = command[len(prefix):]

if not any(matches(command, patterns) for patterns in ALLOWED):
    sys.exit(f"command not allowed: {original}")

env = {"HOME": home, "PATH": path}
# The daemon is given the store itself
if command[0] != "nix-daemon":
    env["NIX_REMOTE"] = store

# These become arguments, so check that they're only store paths
if command == VALIDITY:
    paths = sys.stdin.buffer.read()
    for item in paths.decode().split("\0"):
        if item and not re.fullmatch(STORE_PATH, item):
            sys.exit(f"invalid store path: {item}")

    sys.exit(subprocess.run(command, input=paths, env=env).returncode)

os.environ["PATH"] = path
os.execvpe(command[0], command, env)
