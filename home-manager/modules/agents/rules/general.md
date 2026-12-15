# General

- Prefer Python (e.g. `pkgs.writers.writePython3` in Nix) over shell once a script starts getting
  unwieldy (branching, parsing, state or tricky quoting); keep shell for tiny wrappers and minimal
  remote targets where only POSIX `/bin/sh` is guaranteed.
