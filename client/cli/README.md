# PushArmor command-line client

Send URLs, text, and small files to your own devices from a terminal. Everything is
end-to-end encrypted: the relay server only passes on data it cannot read.

See https://pusharmor.com for the apps and the full guide.

## Install

We recommend pipx. It installs the `cryptography` package for you:

    pipx install pusharmor

Or download `pusharmor.py` from the GitHub release, check its SHA-256 against
`pusharmor.py.sha256` from the same release, and run it with Python:

    sha256sum -c pusharmor.py.sha256
    python3 pusharmor.py --help

Also compare the hash with the one on https://pusharmor.com/download.

The single file needs the `cryptography` package. Install it from your
distribution:

    sudo apt install python3-cryptography    # Debian and Ubuntu
    sudo dnf install python3-cryptography    # RHEL, Fedora, and related

## Commands

- `pusharmor login` - log in this device (open the URL it shows, then paste the code).
  On a device that is already logged in, it does nothing and exits with 0.
- `pusharmor devices` - list your devices and their pairing status. `--json` (one object
  per line) or `--tsv` (id, added, platform, status, code, name; no header) is for scripts.
  The status is one of `this_device`, `paired`, `logged_out`, `not_listening`,
  `compare_code` (with the pairing code), `awaiting_confirmation`, `wants_to_pair`,
  `pairing`, `not_paired`, or `rejected`. A name not known yet is `null` in `--json` and
  `{UNKNOWN}` elsewhere.
- `pusharmor pair ID` - pair with a device (ID from `pusharmor devices`): compare the
  fingerprint on both devices, then confirm or reject. Without an ID, `pusharmor pair` does
  this for each device that wants to pair, then waits for more until you press Ctrl+C.
- `pusharmor send -d ID TEXT` - send a URL or text to a paired device. `-d` is needed: give
  one device ID, or several separated by commas (`-d ID1,ID2,ID3`). `--text` sends a URL as
  plain text. With `-` or piped input it reads stdin.
- `pusharmor send -d ID --file PATH` (`-f`) - send a small file to the devices given with `-d`. It is
  end-to-end encrypted and expires on the relay server at the time shown after the send.
- `pusharmor listen` - print messages as they arrive; `--json`, `--tsv`, `--quiet` (print
  nothing to stdout, for example with `--files DIR`), or
  `--exec PROG` (runs PROG ID PLATFORM TYPE NAME BODY per message; NAME and BODY are
  passed as separate arguments; quote them in shell scripts). `--json` escapes
  every non-ASCII character as `\uXXXX`. `--tsv` writes `\\`, `\t`, `\n`, and `\r` for
  backslash, tab, newline, and carriage return, and `\uXXXX` for other control
  characters, line and paragraph separators, and bidi controls.
  A received file is not downloaded unless you give `--files DIR`: then every file is
  saved in DIR (mode 0600, never replacing a file: `name (1).ext` and so on) and is never
  written to the output. `--json` carries the saved path in a `file` field (empty when
  none), `--tsv` puts it in the body column (the file name when not saved), and `--exec`
  gets the file's name in DIR as BODY. A file that cannot be saved prints one `warning:` line,
  and `--json` adds an `error` field.
- `pusharmor rename NAME` - change the name your other devices show.
- `pusharmor logout` - log out; keys and paired devices stay on this device. On a device
  that is not logged in, it does nothing and exits with 0.
- `pusharmor delete ID` - remove a device from your account. It asks
  first; without a terminal it needs `--yes`.

Only `devices` and `listen` write to stdout, and only their data. Prompts, messages,
hints, and errors go to stderr. The output of an `--exec` program passes through
unchanged. Without `--files DIR`, a received file shows `File: not downloaded`, and
listen prints one `Not saved:` line on stderr for each such file, with the steps to get it.

Run `pusharmor COMMAND --help` for details. Files live in `~/.config/pusharmor`
(or `$XDG_CONFIG_HOME/pusharmor`, `$PUSHARMOR_CONFIG`, or `--config DIR`).
On Windows they live in `%APPDATA%\PushArmor` (or `%PUSHARMOR_CONFIG%`, or `--config DIR`).

Do not restore the config directory (the one holding `keys/` and `devices.toml`) from a backup, copy it to another machine, or delete `devices.toml` alone. Your other devices will reject the messages it sends. Instead, run `pusharmor logout` and `pusharmor login`, then pair again with: pusharmor pair

## Exit codes

`pusharmor --help` lists the exit codes and their meaning.

## Needs

- Linux, macOS, or Windows.
- Python 3.9 or newer.
- The `cryptography` package (version 3.3.2 or newer). pipx installs it for you.

## Changes since 0.0.54

- `pusharmor send --file PATH` sends a small file. `pusharmor listen --files DIR` saves
  received files in DIR, and `listen --quiet` prints nothing to stdout.
- Device IDs are now 9 digits (`NNN-NNN-NNN`). `pair`, `delete`, and `send -d` take
  this form, and `listen` gives the sender in this form in every output form.
- `listen --exec` now runs `PROG ID PLATFORM TYPE NAME BODY` (before:
  `PROG ID NAME PLATFORM TYPE BODY`).
- Only `devices` and `listen` write to stdout, and only their data. Prompts, messages,
  hints, and errors now go to stderr.
- `pusharmor devices` lists ID, ADDED, PLATFORM, STATUS, and NAME, has `--json` and
  `--tsv` for scripts, and lists a rejected device last. `pusharmor pair` needs an ID;
  run `pusharmor devices` to see device IDs.

## Changes since 0.0.57

- Device names show the device ID only when two paired devices share a name.
  A device that is not paired shows its ID when any other device has its name.
- If two devices have the same Device ID, the error names both and says how to remove one:
  pusharmor delete ID
  On a terminal, `pusharmor delete` now asks which one to remove.
- A device name over 32 characters is refused with a message that says so.
- A device with no name reads {UNKNOWN}, without quotes.
- Long file names in error lines are cut in the middle.

## Changes since 0.0.59

- `pusharmor send` no longer sends to all paired devices. It needs `-d` with one device ID,
  or several separated by commas (`-d ID1,ID2`); `send --file` too.
- `pusharmor devices` does not wait. When the relay server is busy, it stops at once with
  an error that says when to try again. When the relay server cannot be reached, it tries
  once more after 1 second. Other commands say how long they wait when the relay server
  asks them to wait. A pairing request shows once per command.
- `pusharmor pair` without an ID continues each pairing request in turn, then waits for
  new ones until Ctrl+C. `pusharmor devices` only lists: it makes no pairing calls, and
  says to run `pusharmor pair` when a device wants to pair.
- `pusharmor devices` never asks a question and never reads stdin, so scripts can run it.
  On a logged-out device, the error says to run: pusharmor login
- `pusharmor devices` lists this device first, then the devices that want to pair or are
  pairing, then paired, not paired, and rejected ones. Within each, the oldest comes first,
  then by platform and ID.
- `pusharmor listen` without `--files DIR` prints a `Not saved:` line for each received file,
  with the file name, the sending device, and how to get the file.
- `pusharmor -v` shows the version, like `pusharmor --version`.
- `pusharmor listen` retries instead of exiting, and honors the relay server's wait.
- A missing `cryptography` package now names the Python and the error.

## Changes since 0.0.65

- When the relay server needs a newer version, the message says how to update for the way
  PushArmor was installed: pipx, uv, pip, or a downloaded `pusharmor.py`.

## Changes since 0.0.66

- None: 1.0.0 is the first stable release, with the same features as 0.0.66.

## Changes since 1.0.0

- Incoming pairing requests now show one clear line with the command to run.
- Messages name a device that has not sent its name yet by its Device ID, like device 547-000-234.
