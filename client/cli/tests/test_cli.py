"""Command layer: parsing, files, HTTP rules, login, pair, send, and listen through a fake relay server."""

import contextlib
import errno
import io
import json
import os
import re
import random
import shutil
import socket
import stat
import sys
import threading
import time

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
sys.path.insert(0, HERE)
import pusharmor as pa  # noqa: E402
import fake_relay  # noqa: E402
import helpers  # noqa: E402
from fake_relay import Net  # noqa: E402

PH = "123-456-789"  # a well-formed device ID that no test device has
CODE = "A" * 22 + "bcd_-0123456"


class Stdin:
    def __init__(self, tty=True, data=b""):
        self.tty, self.buffer = tty, io.BytesIO(data)

    def isatty(self):
        return self.tty


@pytest.fixture(autouse=True)
def umask_022():
    """Files the tests write get mode 0644 whatever the umask of the shell; group-writable tests set the mode."""
    old = os.umask(0o022)
    yield
    os.umask(old)


@pytest.fixture
def net(monkeypatch):
    n = Net()
    monkeypatch.setattr(pa, "http_request", n.http)
    monkeypatch.setattr(pa, "ntfy_open", n.ntfy_open)
    monkeypatch.setattr(pa, "http_open", n.http_open)
    monkeypatch.setattr(pa, "WAIT_TIMEOUT_S", 0.3)
    monkeypatch.setattr(pa, "PROBE_WAIT_S", 3)
    monkeypatch.setattr(pa, "PAIR_WAIT_S", 20)
    monkeypatch.setattr(pa, "FETCH_GAP_S", 0)
    monkeypatch.setattr(sys, "stdin", Stdin())
    monkeypatch.delenv("PUSHARMOR_CONFIG", raising=False)
    yield n
    n.stop.set()


def answers(monkeypatch, *items):
    it = iter(items)
    monkeypatch.setattr(pa, "input", lambda prompt="": next(it), raising=False)


def q(name, pid):
    """A device name as the CLI quotes it in a sentence: a device without a name is "device NNN-NNN-NNN"."""
    return "device " + pa.device_id(pid) if name == "{UNKNOWN}" else '"%s"' % name


def run(cfg, *argv):
    return pa.main(["--config", str(cfg)] + list(argv))


def state(cfg):
    with open(os.path.join(cfg, "devices.toml"), encoding="utf-8") as f:
        return pa.toml_loads(f.read())


def my_id(cfg):
    with open(os.path.join(cfg, "keys", "private.toml"), encoding="utf-8") as f:
        return pa.toml_loads(f.read())["id"]


def login(monkeypatch, cfg):
    answers(monkeypatch, "  `" + CODE + "`  ")
    assert run(cfg, "login") == 0
    with pa.Store(str(cfg)).state() as d:  # every test device has the same hostname: give each its own name
        d["name"] = "Device " + os.path.basename(str(cfg))[-20:]
    return my_id(cfg)


def pair_two(monkeypatch, net, a, b, ids=None):
    """a runs pair b; once a's commit reached b, b runs pair a. Both approve. ids: both already logged in."""
    ida, idb = ids or (login(monkeypatch, a), login(monkeypatch, b))
    monkeypatch.setattr(pa, "input", lambda prompt="": "y", raising=False)
    codes = {}
    before = net.count(idb)
    ta = threading.Thread(target=lambda: codes.__setitem__("a", run(a, "pair", pa.device_id(idb))))
    ta.start()
    end = time.time() + 10
    while net.count(idb) == before and time.time() < end:
        time.sleep(0.02)
    tb = threading.Thread(target=lambda: codes.__setitem__("b", run(b, "pair", pa.device_id(ida))))
    tb.start()
    ta.join(30)
    tb.join(30)
    assert codes == {"a": 0, "b": 0}
    return ida, idb


# ---- parsing ----

def test_command_table_is_frozen():
    assert list(pa.COMMANDS) == ["login", "logout", "devices", "pair", "send", "listen", "rename", "delete"]


@pytest.mark.parametrize("argv", [["frob"], ["rename"], ["delete"], ["send", "--bogus"], ["pair", "a", "b"],
                                  ["listen", "--json", "--tsv"], ["listen", "--tsv", "--exec", "x"], ["login", "x"],
                                  ["listen", "-q", "--json"], ["listen", "--quiet", "--exec", "x"]])
def test_bad_usage_exits_2(argv, capsys):
    with pytest.raises(SystemExit) as e:
        pa.main(argv)
    assert e.value.code == 2
    err = capsys.readouterr().err
    assert err.startswith("error: ") and err.count("\n") == 1


@pytest.mark.parametrize("name", list(pa.COMMANDS) + ["help"])
def test_help_for_every_command(name, capsys):
    with pytest.raises(SystemExit) as e:
        pa.main([name, "--help"])
    out = capsys.readouterr().out
    assert e.value.code == 0 and out.startswith("usage: pusharmor " + name)
    assert "[-h]" not in out and "and exit" not in out and "exit codes:" not in out
    assert "  -h, --help" in out and "show this help\n" in out
    others = [n for n in pa.COMMANDS if n != name]
    assert not any("usage: pusharmor " + n in out for n in others)


def test_help_command_and_no_arguments_print_the_same_as_help_option(capsys, monkeypatch):
    with pytest.raises(SystemExit):
        pa.main(["--help"])
    help_text = capsys.readouterr().out
    assert help_text.startswith("usage: pusharmor [--version] [--config DIR] COMMAND ...\n")
    assert help_text.index("--version") < help_text.index("--config DIR  ")
    assert "  --version     show the version (or -v)\n" in help_text and "and exit" not in help_text
    words = [l.split()[0] for l in help_text.split("  COMMAND\n")[1].split("\n\n")[0].splitlines()]
    assert words == ["login", "logout", "devices", "pair", "send", "listen", "rename", "delete", "help"]
    for argv in (["help"], []):
        assert pa.main(argv) == 0
        assert capsys.readouterr() == (help_text, "")
    monkeypatch.setattr(sys, "argv", ["pusharmor"])
    assert pa.main() == 0
    assert capsys.readouterr() == (help_text, "")


def test_command_help_texts(capsys, monkeypatch):
    monkeypatch.setenv("COLUMNS", "200")
    def help_of(name):
        with pytest.raises(SystemExit):
            pa.main([name, "--help"])
        return capsys.readouterr().out
    out = help_of("send")
    assert out.startswith("usage: pusharmor send --id ID[,ID...] [--file PATH] [--text] [MESSAGE")
    assert "Send a URL, text, or a file to one or more paired devices.\n" in out and "--to" not in out
    assert re.search(r"-d( ID)?, --id ID +device ID \(NNN-NNN-NNN\) from `pusharmor devices`; for several, use commas: ID1,ID2\n", out)
    assert "send this file (up to 100 MB)\n" in out
    assert "--text  " in out and "force sending as plain text, not as any detected URL or phone number\n" in out
    out = help_of("pair")
    assert out.startswith("usage: pusharmor pair [ID]\n")
    assert re.search(r"\n  ID +device ID \(NNN-NNN-NNN\) from `pusharmor devices`; none: every device that wants to pair, until Ctrl\+C\n", out)
    assert help_of("listen").startswith("usage: pusharmor listen [--json | --tsv | --exec PROG | --quiet] [--files DIR]\n")
    assert "Change the name shown on your other devices for this device.\n" in help_of("rename")
    out = help_of("delete")
    assert "Remove a device from your account.\n" in out and "this device too" not in out


WAITING = "info: Waiting for any incoming pairing requests for this device (%s), Ctrl+C to end.\n"


def test_pair_without_an_id_continues_every_request_then_waits_for_more(net, tmp_path, monkeypatch, capsys):
    a, b, c = tmp_path / "a", tmp_path / "b", tmp_path / "c"
    ida, idb, idc = login(monkeypatch, a), login(monkeypatch, b), login(monkeypatch, c)
    with monkeypatch.context() as m:
        m.setattr(pa, "PAIR_WAIT_S", 0.3)
        assert run(b, "pair", pa.device_id(ida)) == 1  # b's request waits for a
    prompts = []
    monkeypatch.setattr(pa, "input", lambda prompt="": "y", raising=False)
    monkeypatch.setattr(pa, "ask", lambda prompt: prompts.append(prompt) or "y")
    capsys.readouterr()
    codes = {}
    ta = threading.Thread(target=lambda: codes.__setitem__("a", run(a, "pair")))
    ta.start()
    assert run(b, "pair", pa.device_id(ida)) == 0  # a continues b's request
    end, err = time.time() + 10, ""
    while WAITING % pa.device_id(ida) not in err and time.time() < end:
        err += capsys.readouterr().err
        time.sleep(0.02)
    assert WAITING % pa.device_id(ida) in err
    assert run(c, "pair", pa.device_id(ida)) == 0  # a new request while a waits
    end, err = time.time() + 10, ""
    while WAITING % pa.device_id(ida) not in err and time.time() < end:  # a waits again: c is done
        err += capsys.readouterr().err  # not devices.toml: on Windows a read can block a's write
        time.sleep(0.02)
    assert WAITING % pa.device_id(ida) in err
    net.stop.set()
    ta.join(30)
    assert codes == {"a": 130}
    da = state(a)
    assert pa.is_paired(da["peers"][idb]) and pa.is_paired(da["peers"][idc])
    assert sum(p.startswith("Does ") for p in prompts) == 4  # every code was compared, on both sides


def test_pair_without_an_id_needs_a_terminal(net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    monkeypatch.setattr(sys, "stdin", Stdin(tty=False))
    capsys.readouterr()
    assert run(tmp_path, "pair") == 2
    assert capsys.readouterr() == ("", "error: Unable to refresh the device list. `pusharmor pair` needs a terminal "
                                       "to compare the pairing code. Run it in a terminal window.\n")


class NoStdin:
    """A terminal stdin that fails the test when anything reads it."""

    def isatty(self):
        return True

    def __getattr__(self, name):
        raise AssertionError("stdin was used: " + name)


def test_devices_is_safe_in_scripts(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = login(monkeypatch, a), login(monkeypatch, b)
    monkeypatch.setattr(pa, "PAIR_WAIT_S", 0.3)
    assert run(a, "pair", pa.device_id(idb)) == 1  # b gets a notice for a's request
    monkeypatch.setattr(sys, "stdin", NoStdin())
    monkeypatch.setattr(pa, "input", lambda prompt="": NoStdin().readline(), raising=False)
    capsys.readouterr()
    assert run(b, "devices") == 0
    out, err = capsys.readouterr()
    lines = out.splitlines()
    assert lines[0].split() == ["ID", "ADDED", "PLATFORM", "STATUS", "NAME"]
    assert [x.split()[0] for x in lines[1:]] == [pa.device_id(idb), pa.device_id(ida)]
    assert "wants to pair, run this to proceed:  pusharmor pair " in err and "Run: `pusharmor pair` to continue" in err
    assert all(x.startswith("info: ") for x in err.splitlines()), err
    for fmt in ("--tsv", "--json"):
        assert run(b, "devices", fmt) == 0
        out, err = capsys.readouterr()
        assert len(out.splitlines()) == 2 and pa.device_id(ida) not in err
    with pa.Store(str(b)).state() as d:
        d["reg"] = "logged_out"
    assert run(b, "devices") == pa.EXIT_LOGIN
    assert capsys.readouterr() == ("", "error: Unable to refresh the device list. This device is logged out. "
                                       "Run: pusharmor login\n")


def test_devices_makes_no_pairing_call_and_points_to_pair(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = login(monkeypatch, a), login(monkeypatch, b)
    monkeypatch.setattr(pa, "PAIR_WAIT_S", 0.3)
    assert run(a, "pair", pa.device_id(idb)) == 1  # a's request waits in b's push cache
    before = len(net.log)
    capsys.readouterr()
    assert run(b, "devices") == 0
    calls = net.log[before:]
    assert not [c for c in calls if c[1].startswith(("/v1/pair/", "/v1/approve/"))], calls
    out, err = capsys.readouterr()
    assert pa.device_id(ida) in out and "wants to pair" in out
    assert err.endswith("info: Run: `pusharmor pair` to continue pairing.\n")


def test_device_id_must_match_exactly():
    one = pa.b64e(bytes(9) + bytes.fromhex("0102030405") + bytes(16))
    two = pa.b64e(bytes(9) + bytes.fromhex("0102030405") + b"\x01" * 16)
    other = pa.b64e(bytes(9) + bytes.fromhex("0a0b0c0d0e") + bytes(16))
    cx = type("Cx", (), {"me": other})()
    d = {"name": "laptop", "peers": {i: {"name": n} for i, n in ((one, "one"), (two, "two"), (other, "x"))}}
    assert pa.match_device(cx, d, pa.device_id(other), [one, other]) == other
    for text in (pa.device_id(other).replace("-", ""), pa.b64d(other)[9:].hex()[:6], other, " " + pa.device_id(other)):
        with pytest.raises(pa.Fail) as e:
            pa.match_device(cx, d, text, [one, other])
        assert str(e.value) == 'No device matches "%s". Run `pusharmor devices` to see device IDs.' % text
    with pytest.raises(pa.Fail) as e:
        pa.match_device(cx, d, pa.device_id(one), [one, two, other])
    assert str(e.value) == ('Two devices have the Device ID %s: "one" and "two"\n'
                            'Remove one of them with `pusharmor delete %s` or in the PushArmor app' % (pa.device_id(one), pa.device_id(one)))
    assert e.value.code == 2
    three = pa.b64e(bytes(9) + bytes.fromhex("0102030405") + b"\x02" * 16)
    d["peers"][three] = {"name": None}
    with pytest.raises(pa.Fail) as e:
        pa.match_device(cx, d, pa.device_id(one), [one, two, three])
    assert e.value.args[0].splitlines()[0].startswith("3 devices have the Device ID ")
    assert e.value.args[0].splitlines()[0].endswith('"one", "two", and device %s' % pa.device_id(three))


def _dup_ids():
    one = pa.b64e(bytes(9) + bytes.fromhex("0102030405") + bytes(16))
    two = pa.b64e(bytes(9) + bytes.fromhex("0102030405") + b"\x01" * 16)
    cx = type("Cx", (), {"me": "me"})()
    d = {"name": "laptop", "peers": {one: {"name": "one", "platform": "ios"}, two: {"name": "two", "platform": "android"}}}
    return cx, d, one, two


class _TtyErr(io.StringIO):
    def isatty(self):
        return True


def test_delete_picker_lists_the_devices_and_takes_a_number(monkeypatch):
    cx, d, one, two = _dup_ids()
    err = _TtyErr()
    monkeypatch.setattr(sys, "stdin", Stdin())
    monkeypatch.setattr(sys, "stderr", err)
    answers(monkeypatch, "x", "3", "2")
    assert pa.match_device(cx, d, pa.device_id(one), [one, two], pick=True) == two
    out = err.getvalue()
    assert out.count("Remove which device? [1-2, or Enter to cancel] ") == 3
    assert "1  %s  iOS      one\n" % pa.device_id(one) in out
    assert "2  %s  Android  two\n" % pa.device_id(one) in out


@pytest.mark.parametrize("reply", ["", None])
def test_delete_picker_cancels_on_enter_or_end_of_input(monkeypatch, reply):
    cx, d, one, two = _dup_ids()
    monkeypatch.setattr(sys, "stdin", Stdin())
    monkeypatch.setattr(sys, "stderr", _TtyErr())

    def inp(prompt=""):
        if reply is None:
            raise EOFError
        return reply
    monkeypatch.setattr(pa, "input", inp, raising=False)
    assert pa.match_device(cx, d, pa.device_id(one), [one, two], pick=True) is None


def test_delete_picker_not_offered_without_a_terminal(monkeypatch):
    cx, d, one, two = _dup_ids()
    monkeypatch.setattr(sys, "stdin", Stdin(tty=False))
    with pytest.raises(pa.Fail) as e:
        pa.match_device(cx, d, pa.device_id(one), [one, two], pick=True)
    assert e.value.code == 2 and "Remove one of them with `pusharmor delete %s` or in the PushArmor app" % pa.device_id(one) in str(e.value)


def test_file_name_in_an_error_is_cut_in_the_middle():
    assert pa.NAME_CUT == 24
    assert pa.short_name("a" * 24) == "a" * 24
    cut = pa.short_name("0123456789" * 5 + ".pdf")
    assert len(cut) == 24 and "..." in cut and cut.endswith(".pdf")
    assert cut == "01234567890123...789.pdf"


def test_damaged_and_too_large_texts_cut_a_long_file_name(tmp_path):
    long = "0123456789" * 5 + ".pdf"
    assert pa.FILE_DAMAGED % pa.short_name(long) == 'Unable to open "01234567890123...789.pdf". It is not valid or was damaged.'
    big = tmp_path / long
    big.write_bytes(b"x" * 6)
    old, pa.MAX_FILE = pa.MAX_FILE, 5
    try:
        with pytest.raises(pa.Fail) as e:
            pa.prepare_file(str(big))
    finally:
        pa.MAX_FILE = old
    assert str(e.value) == '"01234567890123...789.pdf" is too large to send.'


def test_device_id_needs_30_id_bytes():
    assert pa.device_id(pa.b64e(bytes(9) + bytes.fromhex("0000000001") + bytes(16))) == "000-000-001"
    for n in (0, 29, 31):
        with pytest.raises(ValueError):
            pa.device_id(pa.b64e(bytes(n)))


def test_parse_args_per_command():
    p = pa.build_parser()
    a = p.parse_args(["--config", "/x", "send", "-d", "abcdef", "--to", "123456", "--id", "7", "-d", "8", "--text", "hi",
                      "there"])
    assert (a.config, a.command, a.to, a.text, a.message) == ("/x", "send", ["abcdef", "123456", "7", "8"], True,
                                                              ["hi", "there"])
    assert p.parse_args(["pair"]).id is None and p.parse_args(["pair", "abcdef"]).id == "abcdef"
    a = p.parse_args(["listen", "--exec", "notify"])
    assert (a.exec, a.json, a.tsv) == ("notify", False, False)
    assert p.parse_args(["rename", "My laptop"]).name == "My laptop"
    assert p.parse_args(["delete", "abcdef"]).id == "abcdef"


@pytest.fixture
def as_windows(monkeypatch):
    """Windows as the CLI sees it: a fake msvcrt that records its calls, and no fcntl, pwd, grp, getuid, or getgid."""
    from types import SimpleNamespace
    calls = []
    monkeypatch.setattr(pa.sys, "platform", "win32")
    monkeypatch.setitem(sys.modules, "msvcrt", SimpleNamespace(
        LK_LOCK=1, LK_UNLCK=0, locking=lambda fd, mode, n: calls.append((mode, n))))
    for name in ("fcntl", "pwd", "grp"):
        monkeypatch.setitem(sys.modules, name, None)  # import raises ImportError
    for name in ("getuid", "getgid"):
        monkeypatch.setattr(pa.os, name, lambda: pytest.fail("POSIX user id lookup on Windows"), raising=False)
    return calls


def test_windows_config_dir_is_appdata(as_windows, monkeypatch, tmp_path):
    monkeypatch.setenv("APPDATA", str(tmp_path))
    monkeypatch.setenv("XDG_CONFIG_HOME", "/xdg")
    monkeypatch.delenv("PUSHARMOR_CONFIG", raising=False)
    assert pa.config_dir() == os.path.join(str(tmp_path), "PushArmor")
    monkeypatch.setenv("PUSHARMOR_CONFIG", str(tmp_path / "env"))
    assert pa.config_dir() == str(tmp_path / "env")
    assert pa.Store(pa.config_dir(str(tmp_path / "arg"))).keys_dir == os.path.join(str(tmp_path / "arg"), "keys")


def test_windows_runs_with_msvcrt_locks_and_no_posix_checks(as_windows, net, monkeypatch, tmp_path, capsys):
    monkeypatch.setenv("APPDATA", str(tmp_path))
    answers(monkeypatch, CODE)
    assert pa.main(["login"]) == 0
    cfg = tmp_path / "PushArmor"
    assert (cfg / "keys" / "private.toml").is_file() and (cfg / "devices.toml").is_file()
    assert as_windows and as_windows[0] == (1, 1) and as_windows.count((1, 1)) == as_windows.count((0, 1))
    if os.name != "nt":
        for path in (cfg, cfg / "keys", cfg / "keys" / "private.toml", cfg / "devices.toml"):
            path.chmod(0o777)  # no mode check on Windows: the private profile folder protects the files
    capsys.readouterr()
    assert pa.main(["send", "-d", PH, "hi"]) == 1
    assert capsys.readouterr().err.startswith("error: ")


def test_windows_config_dir_without_appdata_is_under_home(as_windows, monkeypatch, tmp_path):
    monkeypatch.delenv("APPDATA", raising=False)
    monkeypatch.delenv("PUSHARMOR_CONFIG", raising=False)
    monkeypatch.setattr(pa.Path, "home", lambda: tmp_path)
    assert pa.config_dir() == os.path.join(str(tmp_path), "AppData", "Roaming", "PushArmor")


def fake_locking(monkeypatch, fails):
    """msvcrt.locking that raises the OSErrors in fails (one per LK_LOCK call) before it locks."""
    from types import SimpleNamespace
    calls, fails = [], list(fails)

    def locking(fd, mode, n):
        calls.append(mode)
        if mode == 1 and fails:
            raise fails.pop(0)

    monkeypatch.setitem(sys.modules, "msvcrt", SimpleNamespace(LK_LOCK=1, LK_UNLCK=0, locking=locking))
    return calls


def test_windows_lock_waits_on_after_the_10_second_lock_timeout(as_windows, monkeypatch, tmp_path):
    calls = fake_locking(monkeypatch, [OSError(pa.errno.EDEADLOCK, "Resource deadlock avoided")] * 2)
    with pa.Store(str(tmp_path)).locked():
        assert calls == [1, 1, 1]
    assert calls == [1, 1, 1, 0]


def test_windows_lock_is_released_when_the_body_raises(as_windows, monkeypatch, tmp_path):
    calls = fake_locking(monkeypatch, [])
    with pytest.raises(pa.Fail):
        with pa.Store(str(tmp_path)).locked():
            raise pa.Fail("x")
    assert calls == [1, 0]


def test_windows_lock_other_os_error_is_raised(as_windows, monkeypatch, tmp_path):
    calls = fake_locking(monkeypatch, [OSError(pa.errno.EACCES, "Permission denied")])
    with pytest.raises(OSError) as e:
        with pa.Store(str(tmp_path)).locked():
            pytest.fail("locked after an error that is not the lock timeout")
    assert e.value.errno == pa.errno.EACCES and calls == [1]


def test_windows_closed_pipe_exits_quietly(as_windows, tmp_path, monkeypatch, capsys):
    class ClosedPipe(io.StringIO):
        def flush(self):  # a write into a closed pipe on Windows fails with EINVAL, not EPIPE
            raise OSError(22, "Invalid argument")

    monkeypatch.setattr(sys, "stdout", ClosedPipe())
    assert run(tmp_path, "logout") == 1
    assert capsys.readouterr().err == "This device is not logged in.\n"


# ---- files ----

@pytest.mark.skipif(os.name == "nt", reason="Windows uses APPDATA")
def test_config_dir(monkeypatch, tmp_path):
    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.delenv("PUSHARMOR_CONFIG", raising=False)
    monkeypatch.delenv("XDG_CONFIG_HOME", raising=False)
    assert pa.config_dir() == str(tmp_path / ".config" / "pusharmor")
    monkeypatch.setenv("XDG_CONFIG_HOME", "relative/ignored")
    assert pa.config_dir() == str(tmp_path / ".config" / "pusharmor")
    monkeypatch.setenv("XDG_CONFIG_HOME", "/xdg")
    assert pa.config_dir() == "/xdg/pusharmor"
    monkeypatch.setenv("PUSHARMOR_CONFIG", "/env")
    assert pa.config_dir() == "/env"
    assert pa.config_dir("/arg") == "/arg"


def test_toml_round_trip():
    wide = "e" + chr(0xE9) + " " + chr(0x20AC) + " " + chr(0x1F600)
    d = {"version": 1, "s": 'q"b\\s\n\t\x01\x7f ' + wide, "i": 0, "neg": -5, "t": True, "f": False,
         "l": [1, 2], "ls": ["a", "b c"], "empty": [],
         "peers": {"AbC-_9": {"x": "y", "seen": [3, 2]}, "needs quote": {}}, "pairs": {}}
    text = pa.toml_dumps(d)
    assert text.isascii() and pa.toml_loads(text) == d
    assert pa._toml_loads(text) == d
    assert pa._toml_loads(pa.KEY_HEADER + text) == d


def test_toml_fallback_reader():
    text = ('# settings\n\n  server = "https://r.example"  # mine\nntfy = "https://n.example"\n'
            '[a]\nx = [ 1 , -2 ]\n[ a . "b c" ]\ny = true\n')
    want = {"server": "https://r.example", "ntfy": "https://n.example", "a": {"x": [1, -2], "b c": {"y": True}}}
    assert pa._toml_loads(text) == want
    if pa.tomllib is not None:
        assert pa.tomllib.loads(text) == want
    for bad in ('x = 1\nx = 2\n', '[a]\n[a]\n', 'x = "a\n', 'x = 1.5\n', 'x = 01\n', 'x = "\\q"\n',
                'x = "\\ud800"\n', 'x = truex\n', 'x = 1 y\n', 'x 1\n', '[a\n', 'x = [1 2]\n',
                'x = 1\n[x]\n', "x = 'lit'\n"):
        with pytest.raises(pa.TomlError):
            pa._toml_loads(bad)


def test_bad_toml_file(tmp_path):
    p = tmp_path / "settings.toml"
    p.write_text("server = \n")
    with pytest.raises(pa.Fail) as e:
        pa.read_toml(str(p))
    assert str(e.value).startswith("The file '%s' has a mistake (" % p) and str(e.value).endswith(
        "). Fix it or delete it.")


def make_keys(cfg, dmode=0o700, fmode=0o600):
    st = pa.Store(str(cfg))
    k = {"id": pa.b64e(bytes(30)), "auth": bytes(16)}
    for n in ("sign", "enc", "push"):
        k[n], k[n + "_pub"] = pa.new_key()
    st.save_keys(k)
    os.chmod(st.key_path, fmode)
    os.chmod(st.keys_dir, dmode)
    return st


@pytest.mark.skipif(os.name == "nt", reason="no POSIX modes or owners on Windows")
def test_permissions(tmp_path):
    st = make_keys(tmp_path)
    assert st.load_keys()["id"] == pa.b64e(bytes(30))
    with open(st.key_path) as f:
        assert f.read().startswith("# PushArmor private keys")
    for mode in (0o755, 0o775, 0o770, 0o701):  # any group or other bit: one hint that fixes all of them
        os.chmod(st.keys_dir, mode)
        with pytest.raises(pa.Fail) as e:
            st.load_keys()
        assert str(e.value) == "'%s' must not be readable by other users. Run: chmod 700 '%s'" % (
            st.keys_dir, st.keys_dir)
    os.chmod(st.keys_dir, 0o700)
    for mode in (0o644, 0o670, 0o602):
        os.chmod(st.key_path, mode)
        with pytest.raises(pa.Fail) as e:
            st.load_keys()
        assert str(e.value) == "'%s' must not be readable by other users. Run: chmod 600 '%s'" % (
            st.key_path, st.key_path)
    os.chmod(st.key_path, 0o600)
    uid = os.getuid()
    with pytest.MonkeyPatch.context() as mp:
        mp.setattr(pa.os, "getuid", lambda: uid + 1)
        with pytest.raises(pa.Fail) as e:
            pa.check_private(st.key_path, 0o600)
    assert str(e.value) == "'%s' belongs to another user. Run: chown $(id -un) '%s'" % (st.key_path, st.key_path)


def test_version_refused(tmp_path):
    st = make_keys(tmp_path)
    with open(st.dev_path, "w") as f:
        f.write("version = 2\n")
    with pytest.raises(pa.Fail) as e:
        with st.state():
            pass
    assert str(e.value) == "The file '%s' was made by a newer PushArmor. Update PushArmor to continue." % st.dev_path
    with open(st.key_path, "w") as f:
        f.write('id = "x"\n')
    with pytest.raises(pa.Fail) as e:
        st.load_keys()
    assert "unusable" in str(e.value) and "version None" not in str(e.value)


def test_not_logged_in(tmp_path, capsys):
    assert pa.main(["--config", str(tmp_path), "send", "-d", PH, "hi"]) == 3
    assert capsys.readouterr().err.splitlines() == ["error: Unable to send. " + pa.NOT_LOGGED_IN]


# ---- HTTP rules ----

def test_426_update(monkeypatch):
    monkeypatch.setattr(pa, "update_line", lambda: None)
    monkeypatch.setattr(pa, "http_request", lambda *a: (426, {}, b'{"error":"update required"}'))
    with pytest.raises(pa.Fail) as e:
        pa.Api("https://r.example", {"id": "x", "sign": pa.new_key()[0]}).call("GET", "/v1/peers")
    assert str(e.value) == "This version of PushArmor is too old. Update PushArmor to continue. Update: `pipx upgrade pusharmor` (or download it from https://pusharmor.com/download)" and e.value.code == 1


def test_clock_skew_resync(monkeypatch):
    seen = []

    def fake(method, url, headers, body):
        seen.append(int(headers["PA-Time"]))
        assert headers["PA-Client"] == "cli/" + pa.VERSION
        if len(seen) == 1:
            return 401, {"pa-epoch": "2000000000"}, b'{"error":"clock skew"}'
        return 200, {}, b'{"ok":1}'

    monkeypatch.setattr(pa, "http_request", fake)
    assert pa.Api("https://r.example", {"id": "x", "sign": pa.new_key()[0]}).call("GET", "/v1/peers") == {"ok": 1}
    assert len(seen) == 2 and abs(seen[1] - 2000000000000) < 5000 and len(str(seen[1])) == 13


def test_certificate_failure_named(monkeypatch):
    import ssl
    import urllib.error
    calls = []

    def bad(*a):
        calls.append(1)
        raise urllib.error.URLError(ssl.SSLCertVerificationError("certificate verify failed"))

    monkeypatch.setattr(pa, "http_request", bad)
    with pytest.raises(pa.TempFail) as e:
        pa.Api("https://r.example", {"id": "x", "sign": pa.new_key()[0]}).call("GET", "/v1/peers")
    assert str(e.value) == pa.CERT_BAD and "internet" not in str(e.value) and len(calls) == 1
    assert pa.is_cert_error(ssl.SSLCertVerificationError("x")) and not pa.is_cert_error(OSError("x"))


def test_read_line_windows_waits_in_slices(monkeypatch):
    class Slow:
        def readline(self, cap):
            time.sleep(0.3)
            return b"x\n"

    class Os:
        name = "nt"

    monkeypatch.setattr(pa, "os", Os)
    assert pa.read_line(Slow(), 10) == b"x\n"
    monkeypatch.undo()
    assert pa.WAIT_TIMEOUT_S >= 60


def test_temporary_failures(monkeypatch):
    monkeypatch.setattr(pa.time, "sleep", lambda s: None)
    calls = []

    def down(*a):
        calls.append(1)
        raise OSError("down")

    monkeypatch.setattr(pa, "http_request", down)
    with pytest.raises(pa.TempFail) as e:
        pa.Api("https://r.example", {"id": "x", "sign": pa.new_key()[0]}).call("GET", "/v1/peers")
    assert e.value.code == 75 and len(calls) == 3
    monkeypatch.setattr(pa, "http_request", lambda *a: (400, {}, b'{"error":"bad request"}'))
    with pytest.raises(pa.ApiError) as e:
        pa.Api("https://r.example", {"id": "x", "sign": pa.new_key()[0]}).call("GET", "/v1/peers")
    assert (e.value.status, e.value.error) == (400, "bad request")


# ---- login ----

def test_login_needs_tty(net, tmp_path, monkeypatch):
    monkeypatch.setattr(sys, "stdin", Stdin(tty=False))
    assert run(tmp_path, "login") == 2


def test_login_code_tries(net, tmp_path, monkeypatch, capsys):
    answers(monkeypatch, "short", CODE[:-1] + "!", "'" + CODE + "x'")
    assert run(tmp_path, "login") == 1
    out = capsys.readouterr()
    assert pa.re.search(r"\n\n  https://pusharmor\.com/auth/cli#r[A-Za-z0-9_-]{22}\s", out.err) and out.out == ""
    assert "after 3 tries" in out.err and net.log == []
    assert not os.path.exists(tmp_path / "keys")


def test_typed_text_that_is_not_utf8(net, tmp_path, monkeypatch, capsys):
    def bad(prompt=""):
        raise UnicodeDecodeError("utf-8", b"\xff", 0, 1, "invalid start byte")

    monkeypatch.setattr(pa, "input", bad, raising=False)
    assert run(tmp_path / "a", "login") == 1
    assert "The code was not accepted after 3 tries. Run `pusharmor login` to get a new code." in capsys.readouterr().err
    me = login(monkeypatch, tmp_path / "b")
    monkeypatch.setattr(pa, "input", bad, raising=False)
    assert run(tmp_path / "b", "delete", pa.device_id(me)) == 1
    assert "Nothing removed." in capsys.readouterr().err and me in net.peers


def test_login_registers_and_confirms(net, tmp_path, monkeypatch, capsys):
    pid = login(monkeypatch, tmp_path)
    p = net.peers[pid]
    assert p["push_ok"] and p["platform"] == "cli"
    d = state(tmp_path)
    assert d["reg"] == "registered" and d["push_ok"]
    assert pa.re.fullmatch(r"up[A-Za-z0-9]{12}", d["topic"])
    if os.name != "nt":  # no POSIX modes on Windows
        assert os.stat(tmp_path / "keys").st_mode & 0o777 == 0o700
        assert os.stat(tmp_path / "keys" / "private.toml").st_mode & 0o777 == 0o600
    out = capsys.readouterr().err
    assert "#r" + pa.b64e(pa.sha256(pa.b64d(p["sign_pub"]))[:16]) in out
    assert run(tmp_path, "login") == 0 and "already logged in" in capsys.readouterr().err


def test_login_that_cannot_save_removes_the_device(net, tmp_path, monkeypatch, capsys):
    (tmp_path / "devices.toml").mkdir()
    answers(monkeypatch, CODE)
    assert run(tmp_path, "login") == 1
    assert net.peers == {} and not (tmp_path / "keys" / "private.toml").exists()
    assert "devices.toml' must be a file that you own." in capsys.readouterr().err
    (tmp_path / "devices.toml").rmdir()
    pid = login(monkeypatch, tmp_path)
    assert list(net.peers) == [pid]


@pytest.mark.skipif(os.name == "nt" or os.getuid() == 0, reason="root writes any folder; no folder modes on Windows")
def test_login_in_a_read_only_folder_removes_the_device(net, tmp_path, monkeypatch):
    tmp_path.chmod(0o500)
    answers(monkeypatch, CODE)
    try:
        assert run(tmp_path, "login") == 1
    finally:
        tmp_path.chmod(0o700)
    assert net.peers == {}


def test_login_peer_limit(net, tmp_path, monkeypatch):
    net.limit = 1
    first = login(monkeypatch, tmp_path / "a")
    answers(monkeypatch, CODE, "1")
    assert run(tmp_path / "b", "login") == 0
    assert first not in net.peers and len(net.peers) == 1


# ---- pair, send, listen ----

def test_pair_send_listen(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = pair_two(monkeypatch, net, a, b)
    da, db = state(a), state(b)
    assert da["peers"][idb]["approves_me"] and db["peers"][ida]["approves_me"]
    assert da["peers"][idb]["pairing_id"] == db["peers"][ida]["pairing_id"]
    assert da["pairs"] == {} and db["pairs"] == {}
    out = capsys.readouterr().err
    assert len(re.findall(r"\nCompare pairing code: [0-9A-Z]{4}\n\n", out)) == 2  # both pair runs share stderr
    assert out.count("Paired with ") == 2

    assert run(a, "devices") == 0
    listing = capsys.readouterr().out
    assert "this device" in listing and "paired" in listing and pa.device_id(idb) in listing

    # write-ahead counter: n is on disk before the POST reaches the relay server
    n0 = da["peers"][idb]["n"]

    def check(method, path, headers, body):
        assert state(a)["peers"][idb]["n"] == n0 + 1

    net.hooks[("POST", "send")] = check
    assert run(a, "send", "-d", pa.device_id(idb), "https://example.com/a b") == 0
    del net.hooks[("POST", "send")]
    monkeypatch.setattr(sys, "stdin", Stdin(tty=False, data="line one\n\tline two\n".encode()))
    assert run(a, "send", "-d", pa.device_id(idb)) == 0
    monkeypatch.setattr(sys, "stdin", Stdin())

    net.stop.set()
    capsys.readouterr()
    assert run(b, "listen", "--json") == 130
    lines = [json.loads(x) for x in capsys.readouterr().out.splitlines()]
    assert [x["type"] for x in lines] == ["url", "text"]
    assert lines[0]["body"] == "https://example.com/a%20b" and lines[1]["body"] == "line one\n\tline two"
    assert list(lines[0]) == list(pa.REC_KEYS) and lines[0]["from"] == pa.device_id(ida)
    assert lines[0]["platform"] == "cli"

    # rename reaches the other device by push
    assert run(a, "rename", "Desk") == 0
    assert run(b, "listen") == 130
    assert state(b)["peers"][ida]["name"] == "Desk"

    # delete the other device: it gets a remove message and wipes itself on receive
    answers(monkeypatch, "y")
    assert run(a, "delete", pa.device_id(idb)) == 0
    assert idb not in net.peers and idb not in state(a)["peers"]
    assert run(b, "listen") == 3
    assert not os.path.exists(b / "keys" / "private.toml")


def test_device_names_in_stdout_are_in_double_quotes(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida = login(monkeypatch, a)
    assert 'Logged in. This device is named "%s". Next:' % pa.default_name() in capsys.readouterr().err
    idb = pair_two(monkeypatch, net, a, b, ids=(ida, login(monkeypatch, b)))[1]
    capsys.readouterr()
    assert run(a, "rename", "Desk") == 0
    assert capsys.readouterr().err == 'This device is now named "Desk".\n'
    name = state(a)["peers"][idb]["name"]
    prompts = []
    monkeypatch.setattr(pa, "ask", lambda prompt="": prompts.append(prompt) or "y")
    assert run(a, "delete", pa.device_id(idb)) == 0
    assert prompts == ['Remove "%s" from your account? "%s" must log in again and pair with every device again. '
                       "[y/N] " % (name, name)]
    assert capsys.readouterr().err == 'Removed "%s".\n' % name


def test_ctrl_d_at_the_fingerprint_prompt_keeps_the_pairing(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = login(monkeypatch, a), login(monkeypatch, b)
    eof = [True]

    def inp(prompt=""):
        if threading.current_thread().name == "b" and eof[0]:
            eof[0] = False
            raise EOFError
        return "y"

    monkeypatch.setattr(pa, "input", inp, raising=False)
    codes = {}
    before = net.count(idb)
    ta = threading.Thread(target=lambda: codes.__setitem__("a", run(a, "pair", pa.device_id(idb))))
    ta.start()
    end = time.time() + 10
    while net.count(idb) == before and time.time() < end:
        time.sleep(0.02)
    capsys.readouterr()
    tb = threading.Thread(target=lambda: codes.__setitem__("b", run(b, "pair", pa.device_id(ida))), name="b")
    tb.start()
    tb.join(30)
    assert codes.get("b") == 1 and not eof[0]
    err = capsys.readouterr().err
    sid = err.split("Run `pusharmor pair ")[1].split("`")[0]
    assert "No answer was given. Run `pusharmor pair %s` again.\n" % sid in err and sid == pa.device_id(ida)
    assert not any(m == "POST" and "/deny/" in path for m, path in net.log)
    sb = state(b)
    assert sb["pairs"][ida]["state"] == "shown" and sb["peers"][ida]["pinned"]
    tb = threading.Thread(target=lambda: codes.__setitem__("b", run(b, "pair", pa.device_id(ida))), name="b")
    tb.start()
    tb.join(30)
    ta.join(30)
    assert codes == {"a": 0, "b": 0}


def test_abort_in_shown_drops_the_pin_and_keeps_the_ruling(net, tmp_path, monkeypatch, capsys):
    """a different c_N while X shows the fingerprint drops the pin X made."""
    a, b = tmp_path / "a", tmp_path / "b"
    ida, _ = login(monkeypatch, a), login(monkeypatch, b)
    cx = pa.Ctx(b)
    cx.setup()
    cx.refresh()
    with cx.store.state() as d:
        p = d["peers"][ida]
        pa.pin_peer(p, pa.b64d(p["sign_pub"]), pa.b64d(p["enc_pub"]), b"i" * 32)
        p["ruling"] = "denied"
        d["pairs"][ida] = pa.new_entry("X", "shown", b"r" * 32, b"c" * 32)
    pa.on_commit(cx, ida, b"d" * 32, "yes")
    p = state(b)["peers"][ida]
    assert state(b)["pairs"][ida]["c_N"] == pa.b64e(b"d" * 32)
    assert not p["pinned"] and p["pairing_id"] == "" and p["ruling"] == "none"  # the new request clears "denied"
    assert 'failed. Run: `pusharmor pair %s` to start again.' % pa.device_id(ida) in capsys.readouterr().err


def pair_with_b_answer(monkeypatch, net, a, b, ida, idb, answer):
    """a confirms; b gets the fingerprint prompt and gives `answer`. Returns b's exit code."""
    monkeypatch.setattr(pa, "PAIR_WAIT_S", 8)

    answers = list(answer) if isinstance(answer, list) else [answer]
    prompts = []

    def inp(prompt=""):
        if threading.current_thread().name != "b":
            return "y"
        prompts.append(prompt)
        return answers.pop(0) if len(answers) > 1 else answers[0]

    monkeypatch.setattr(pa, "ask", inp)
    codes = {}
    before = net.count(idb)
    ta = threading.Thread(target=lambda: codes.__setitem__("a", run(a, "pair", pa.device_id(idb))), name="a")
    ta.start()
    end = time.time() + 10
    while net.count(idb) == before and time.time() < end:
        time.sleep(0.02)
    tb = threading.Thread(target=lambda: codes.__setitem__("b", run(b, "pair", pa.device_id(ida))), name="b")
    tb.start()
    tb.join(30)
    ta.join(30)
    pair_with_b_answer.prompts = prompts
    return codes["b"]


@pytest.mark.parametrize("answer,paired", [("y", True), ("YES", True), (" n ", False), ("", False), ("no", False)])
def test_pair_prompt_answers(answer, paired, net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = login(monkeypatch, a), login(monkeypatch, b)
    pair_with_b_answer(monkeypatch, net, a, b, ida, idb, answer)
    name = pa.peer_label(state(b)["peers"][ida])
    assert len(pair_with_b_answer.prompts) == 1
    assert re.fullmatch(r'Does (".+"|device \d{3}-\d{3}-\d{3}) show the same code\? \[y/N\] ', pair_with_b_answer.prompts[0])
    out = capsys.readouterr().err
    assert ('Paired with "%s".' % name in out) == paired


def test_pair_prompt_asks_again_on_other_input(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = login(monkeypatch, a), login(monkeypatch, b)
    pair_with_b_answer(monkeypatch, net, a, b, ida, idb, ["maybe", "?", "y"])
    name = pa.peer_label(state(b)["peers"][ida])
    assert len(pair_with_b_answer.prompts) == 3
    assert len(set(pair_with_b_answer.prompts)) == 1
    assert 'Paired with "' in capsys.readouterr().err


def test_failed_reject_says_unable_to_reject(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = login(monkeypatch, a), login(monkeypatch, b)
    net.hooks[("POST", "deny")] = lambda *x: net.reply(500, {})
    capsys.readouterr()
    assert pair_with_b_answer(monkeypatch, net, a, b, ida, idb, "n") == pa.EXIT_TEMP
    name = pa.peer_label(state(b)["peers"][ida])
    assert 'error: Unable to reject %s. %s' % (q(name, ida), pa.SERVER_DOWN) in capsys.readouterr().err.splitlines()


def test_failed_confirm_says_unable_to_confirm(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = login(monkeypatch, a), login(monkeypatch, b)
    net.hooks[("POST", "approve")] = lambda *x: net.reply(200, {"r": "denied"})
    capsys.readouterr()
    assert pair_with_b_answer(monkeypatch, net, a, b, ida, idb, "y") == 1
    name = pa.peer_label(state(b)["peers"][ida])
    assert 'error: Unable to confirm %s. It is not paired with this device.' % q(name, ida) \
        in capsys.readouterr().err.splitlines()


def test_rejected_device_is_listed_as_rejected_until_it_asks_again_or_pair_id_runs(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = login(monkeypatch, a), login(monkeypatch, b)
    assert pair_with_b_answer(monkeypatch, net, a, b, ida, idb, "n") == pa.EXIT_ERR
    assert state(b)["peers"][ida]["ruling"] == "denied"
    capsys.readouterr()
    assert run(b, "devices") == 0
    out = capsys.readouterr().out
    row = [l for l in out.splitlines() if pa.device_id(ida) in l]
    assert len(row) == 1 and "  rejected  " in row[0] and "this device" in out
    assert out.index("this device") < out.index(row[0])
    assert "pusharmor pair" not in out
    assert "No other devices yet" not in out
    assert run(b, "devices") == 0
    assert "  rejected" in capsys.readouterr().out
    # pair ID pairs with the rejected device and clears the denied state
    monkeypatch.setattr(pa, "PAIR_WAIT_S", 1)
    assert run(b, "pair", pa.device_id(ida)) == 1
    assert state(b)["peers"][ida]["ruling"] == "none"
    capsys.readouterr()
    assert run(b, "devices") == 0
    assert pa.device_id(ida) in capsys.readouterr().out


def test_incoming_request_shows_a_rejected_device_again(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = login(monkeypatch, a), login(monkeypatch, b)
    cx = pa.Ctx(b)
    cx.setup()
    cx.refresh()
    with cx.store.state() as d:
        d["peers"][ida]["ruling"] = "denied"
    capsys.readouterr()
    assert run(b, "devices") == 0
    out = capsys.readouterr().out
    assert any(pa.device_id(ida) in l and "  rejected  " in l for l in out.splitlines())
    pa.on_commit(cx, ida, b"d" * 32, "yes")
    assert state(b)["peers"][ida]["ruling"] == "none"
    capsys.readouterr()
    assert run(b, "devices") == 0
    out = capsys.readouterr().out
    assert pa.device_id(ida) in out and "rejected" not in out


def test_abort_then_decides_the_new_commit(net, tmp_path, monkeypatch, capsys):
    """a different c_N ends the old X entry; the new commit is then decided, not dropped."""
    a, b = tmp_path / "a", tmp_path / "b"
    ida, _ = login(monkeypatch, a), login(monkeypatch, b)
    cx = pa.Ctx(b)
    cx.setup()
    cx.refresh()
    with cx.store.state() as d:
        d["pairs"][ida] = pa.new_entry("X", "prompted", b"r" * 32, b"c" * 32)
    pa.on_commit(cx, ida, b"d" * 32, "yes")
    e = state(b)["pairs"][ida]
    assert e["role"] == "X" and e["c_N"] == pa.b64e(b"d" * 32)
    err = capsys.readouterr().err
    assert 'failed. Run: `pusharmor pair %s` to start again.' % pa.device_id(ida) in err
    assert "wants to pair, run this to proceed:  pusharmor pair %s" % pa.device_id(ida) in err
    # the name is quoted once, never doubled
    assert 'Pairing with device %s failed.' % pa.device_id(ida) in err and 'info: Device %s wants to pair,' % pa.device_id(ida) in err
    assert '""' not in err


def test_peer_list_opens_stored_remove_messages(net, tmp_path, monkeypatch, capsys):
    a, b, c = tmp_path / "a", tmp_path / "b", tmp_path / "c"
    ida, idb = pair_two(monkeypatch, net, a, b)
    idc = login(monkeypatch, c)
    pair_two(monkeypatch, net, b, c, (idb, idc))
    assert state(b)["peers"][idc]["ruling"] == "approved"
    # a removes c; the relay server keeps the remove for b, and b reads it from the peer list, not the push
    assert run(a, "devices") == 0  # a lists c
    answers(monkeypatch, "y")
    assert run(a, "delete", pa.device_id(idc)) == 0
    m = net.peers[idb]["rm"].pop(idc)
    net.topics[state(b)["topic"]].pop()  # b missed the push of the remove
    capsys.readouterr()
    # quiet drops: unreadable, and a remove that names another device; c stays, marked missing
    net.peers[idb]["rm"] = {idc: "x" * 50, ida: m}
    assert run(b, "devices") == 0
    assert state(b)["peers"][idc]["missing"] and net.peers[idb]["rm"] == {}
    err = capsys.readouterr().err
    assert "nvalid" not in err and "read" not in err
    # a fresh, valid remove(c) from a pinned peer applies
    net.peers[idb]["rm"] = {idc: m}
    assert run(b, "devices") == 0
    assert idc not in state(b)["peers"] and ida in state(b)["peers"]
    assert "\" was removed from your account.\n" in capsys.readouterr().err


@pytest.mark.skipif(os.name == "nt", reason="stdout is always UTF-8 on Windows")
def test_listen_keeps_a_message_it_could_not_show(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    pair_two(monkeypatch, net, a, b)
    assert run(a, "send", "-d", pa.device_id(my_id(b)), "caf\u00e9 one") == 0
    net.stop.set()
    capsys.readouterr()
    real = sys.stdout
    monkeypatch.setattr(sys, "stdout", BrokenOut())  # listen | head -0
    assert run(b, "listen", "--tsv") == 1
    raw = io.BytesIO()
    monkeypatch.setattr(sys, "stdout", io.TextIOWrapper(raw, encoding="ascii"))  # LANG=C
    assert run(b, "listen", "--tsv") == 130
    sys.stdout.flush()
    monkeypatch.setattr(sys, "stdout", real)
    assert raw.getvalue().decode().split("\t")[4] == "caf? one"
    assert capsys.readouterr().err.count("Listening.") == 2
    assert run(b, "listen", "--tsv") == 130
    assert capsys.readouterr().out == ""


@pytest.mark.skipif(os.name == "nt", reason="the notify program is a shell script")
def test_listen_exec_replaces_nul_and_lone_surrogates(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    pair_two(monkeypatch, net, a, b)
    orig = pa.msg_json
    monkeypatch.setattr(pa, "msg_json", lambda n, t, v, *m: orig(n, t, "a\x00b\ud800" if v == "zz" else v, *m))
    assert run(a, "send", "-d", pa.device_id(my_id(b)), "zz") == 0
    monkeypatch.setattr(pa, "msg_json", orig)
    out, prog = tmp_path / "out", tmp_path / "prog"
    prog.write_text('#!/bin/sh\nprintf %%s "$5" >> "%s"\n' % out)
    prog.chmod(0o755)
    net.stop.set()
    assert run(b, "listen", "--exec", str(prog)) == 130
    assert out.read_bytes().decode() == "a\ufffdb\ufffd"
    assert run(b, "listen", "--exec", str(prog)) == 130
    assert out.read_bytes().decode() == "a\ufffdb\ufffd"


@pytest.mark.skipif(os.name == "nt", reason="the notify program is a shell script")
def test_listen_exec_program_output_is_prefixed_line_by_line(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    pair_two(monkeypatch, net, a, b)
    assert run(a, "send", "-d", pa.device_id(my_id(b)), "one") == 0
    assert run(a, "send", "-d", pa.device_id(my_id(b)), "two") == 0
    prog, gate = tmp_path / "prog", tmp_path / "gate"
    # the first line must reach stdout before the program goes on: it waits for the test to see it
    prog.write_text('#!/bin/sh\necho "out $5"\ni=0\nwhile [ "$5" = one ] && [ ! -e "%s" ] && [ $i -lt 500 ]; do\n'
                    '  sleep 0.01; i=$((i + 1))\ndone\n[ -e "%s" ] || echo late\nprintf "err\\r\\nlast" >&2\n'
                    % (gate, gate))
    prog.chmod(0o755)
    seen = []

    class Out(io.StringIO):
        def write(self, s):
            if s.startswith("out one"):
                seen.append(s)
                gate.touch()
            return super().write(s)

    net.stop.set()
    capsys.readouterr()
    out = Out()
    monkeypatch.setattr(sys, "stdout", out)
    assert run(b, "listen", "--exec", str(prog)) == 130
    assert seen and out.getvalue() == "out one\nout two\n"
    err = capsys.readouterr().err
    assert err.count("err\r\nlast") == 2 and "cmd: " not in err


@pytest.mark.skipif(os.name == "nt", reason="the notify program is a shell script")
def test_listen_exec_silent_program_prints_nothing(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    pair_two(monkeypatch, net, a, b)
    assert run(a, "send", "-d", pa.device_id(my_id(b)), "one") == 0
    prog = tmp_path / "prog"
    prog.write_text("#!/bin/sh\nexit 0\n")
    prog.chmod(0o755)
    net.stop.set()
    capsys.readouterr()
    assert run(b, "listen", "--exec", str(prog)) == 130
    cap = capsys.readouterr()
    assert cap.out == "" and not any(x.startswith("cmd:") for x in cap.err.splitlines())


def test_send_reads_a_bounded_amount_of_stdin(net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    big = Stdin(tty=False, data=b"x" * (3 << 20))
    monkeypatch.setattr(sys, "stdin", big)
    assert run(tmp_path, "send", "-d", PH) == 2
    assert "The message is longer than 2000 characters." in capsys.readouterr().err
    assert big.buffer.tell() == pa.SEND_CAP * 4 + 1
    monkeypatch.setattr(sys, "stdin", Stdin(tty=False, data=b"y" * 100 + b"\n"))
    assert run(tmp_path, "send", "-d", PH) == 1
    assert "No device matches \"%s\". Run `pusharmor devices` to see device IDs." % PH in capsys.readouterr().err


def test_pair_timeouts_quote_the_device_name(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    login(monkeypatch, a)
    idb = login(monkeypatch, b)
    monkeypatch.setattr(pa, "PAIR_WAIT_S", 0.5)
    assert run(a, "pair", pa.device_id(idb)) == 1
    d = state(a)
    d["peers"][idb].update(name="bee", pinned=True)
    d["pairs"][idb]["started"] -= 15 * 86400
    (a / "devices.toml").write_text(pa.toml_dumps(d))
    capsys.readouterr()
    assert run(a, "pair", pa.device_id(idb)) == 1
    err = capsys.readouterr().err
    assert 'Pairing with "bee" timed out. Run: `pusharmor pair %s` to start again.\n' % pa.device_id(idb) in err
    assert ('error: Unable to pair with "bee". It did not answer in time. Run: `pusharmor pair %s` to try again.\n'
            % pa.device_id(idb) in err)
    assert ("info: Waiting for the other device to accept. You can press Ctrl+C now; to finish later, run "
            "`pusharmor pair` again after accepting on that device.\n" in err)


def test_device_list_columns(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = login(monkeypatch, a), login(monkeypatch, b)
    with pa.Store(a).state() as d:
        d["name"] = "Desk|top"
    capsys.readouterr()
    assert run(a, "devices") == 0
    rows = capsys.readouterr().out.splitlines()
    assert rows[0].split() == ["ID", "ADDED", "PLATFORM", "STATUS", "NAME"]
    today = time.strftime("%Y-%m-%d")
    assert rows[1].split() == [pa.device_id(ida), today, "CLI", "this", "device", "Desk?top"]
    assert rows[2].split() == [pa.device_id(idb), today, "CLI", "not", "paired", "{UNKNOWN}"]
    assert rows[0].index("NAME") == rows[1].index("Desk?top") == rows[2].index("{UNKNOWN}")
    assert len(rows) == 3


def test_peer_status_words():
    p = pa.new_peer({"sign_pub": "", "enc_pub": ""})
    e = pa.new_entry("N", "shown", b"", b"")
    e["fingerprint"] = "YSWH"
    assert pa.peer_status(p, e) == ("compare_code", "YSWH")
    p.update(pinned=True, ruling="approved")
    assert pa.peer_status(p, None) == ("awaiting_confirmation", "")
    assert pa.STATUS_TEXT["compare_code"] == "compare code:"
    assert [pa.platform_label(k) for k in ("ios", "cli")] == ["iOS", "CLI"]


def test_device_list_json_and_tsv(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = login(monkeypatch, a), login(monkeypatch, b)
    with pa.Store(a).state() as d:
        d["name"] = "Desk\\top"
    today = time.strftime("%Y-%m-%d")
    capsys.readouterr()
    assert run(a, "devices", "--json") == 0
    assert [json.loads(l) for l in capsys.readouterr().out.splitlines()] == [
        {"id": pa.device_id(ida), "added": today, "platform": "cli", "status": "this_device", "name": "Desk?top"},
        {"id": pa.device_id(idb), "added": today, "platform": "cli", "status": "not_paired", "name": None}]
    assert run(a, "devices", "--tsv") == 0
    assert capsys.readouterr().out.splitlines() == [
        "\t".join([pa.device_id(ida), today, "cli", "this_device", "", "Desk?top"]),
        "\t".join([pa.device_id(idb), today, "cli", "not_paired", "", "{UNKNOWN}"])]
    with pytest.raises(SystemExit) as e:
        run(a, "devices", "--json", "--tsv")
    assert e.value.code == 2
    assert capsys.readouterr().err == "error: Use only one of --json and --tsv.\n"
    assert pa.tsv_field("a\tb\\c\x01") == "a\\tb\\\\c\\u0001"


def test_device_list_sorts_by_status_then_date_platform_and_id(net, tmp_path, monkeypatch, capsys):
    me = login(monkeypatch, tmp_path)
    monkeypatch.setattr(pa.Ctx, "refresh", lambda self: None)
    monkeypatch.setattr(pa, "drain_cache", lambda cx: None)
    day0, day1 = 1700000000, 1700000000 + 86400 * 3
    ids = {k: pa.b64e(bytes(9) + bytes([i + 1] * 5) + bytes(16)) for i, k in enumerate(
        ["paired_b", "not_paired_y", "wants", "paired_a", "rejected", "pairing", "not_paired_x"])}
    with pa.Store(str(tmp_path)).state() as d:
        def peer(k, created, platform, **kw):
            p = d["peers"][ids[k]] = dict(pa.new_peer({"sign_pub": "", "enc_pub": ""}), created=created,
                                          platform=platform, **kw)
            return p
        paired = {"pinned": True, "ruling": "approved", "approves_me": True}
        peer("paired_b", day1, "chrome", **paired)
        peer("not_paired_y", day0, "ios")
        peer("wants", day1, "android")
        d["pairs"][ids["wants"]] = pa.new_entry("X", "prompted", b"r" * 32, b"c" * 32)
        peer("paired_a", day1, "android", **paired)
        peer("rejected", day0, "cli", ruling="denied")
        peer("pairing", day1, "ios")
        d["pairs"][ids["pairing"]] = pa.new_entry("N", "committed", b"r" * 32, b"c" * 32)
        peer("not_paired_x", day0, "ios")
    capsys.readouterr()
    assert run(tmp_path, "devices", "--tsv") == 0
    rows = [x.split("\t") for x in capsys.readouterr().out.splitlines()]
    want = ["wants", "pairing", "paired_a", "paired_b"] + sorted(["not_paired_x", "not_paired_y"],
                                                                  key=lambda k: pa.device_id(ids[k])) + ["rejected"]
    assert [r[0] for r in rows] == [pa.device_id(me)] + [pa.device_id(ids[k]) for k in want]
    assert [r[3] for r in rows] == ["this_device", "wants_to_pair", "pairing", "paired", "paired", "not_paired",
                                    "not_paired", "rejected"]


def test_device_list_shows_a_device_that_wants_to_pair(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = login(monkeypatch, a), login(monkeypatch, b)
    monkeypatch.setattr(pa, "PAIR_WAIT_S", 0.5)
    assert run(a, "pair", pa.device_id(idb)) == 1  # a's commit waits in b's push cache
    capsys.readouterr()
    for cmd in ("devices",):
        assert run(b, cmd) == 0
        row = [x for x in capsys.readouterr().out.splitlines() if x.startswith(pa.device_id(ida))]
        assert len(row) == 1 and "  wants to pair  {UNKNOWN}" in row[0], row


def test_a_commit_sent_again_shows_one_notice_per_run(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = login(monkeypatch, a), login(monkeypatch, b)
    monkeypatch.setattr(pa, "PAIR_WAIT_S", 0.3)
    for _ in range(3):  # each pair run sends the same commit again: three wait in b's push cache
        assert run(a, "pair", pa.device_id(idb)) == 1
    capsys.readouterr()
    assert run(b, "devices") == 0
    err = capsys.readouterr().err
    assert err.count("wants to pair, run this to proceed:  pusharmor pair %s" % pa.device_id(ida)) == 1, err


@pytest.mark.parametrize("status, body, slept, code", [
    (429, {"error": "rate limited"}, [], pa.EXIT_TEMP),
    (503, {}, [1], pa.EXIT_TEMP), (0, None, [1], pa.EXIT_TEMP)])
def test_devices_does_not_wait_for_a_busy_relay_server(status, body, slept, code, net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    waits = []
    monkeypatch.setattr(pa.time, "sleep", waits.append)
    if status:
        net.hooks[("GET", "peers")] = lambda *x: net.reply(status, body, {"retry-after": "60"} if status == 429 else None)
    else:
        def down(*x):
            raise OSError("down")
        monkeypatch.setattr(pa, "http_request", down)
    capsys.readouterr()
    assert run(tmp_path, "devices") == code
    assert waits == slept  # at most one retry, after 1 s; none for a 429
    err = capsys.readouterr().err
    assert err.startswith("error: Unable to refresh the device list.") and err.count("\n") == 1, err


def test_devices_does_not_wait_when_a_pairing_reply_is_rate_limited(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = login(monkeypatch, a), login(monkeypatch, b)
    monkeypatch.setattr(pa, "PAIR_WAIT_S", 0.3)
    for _ in range(3):  # three copies of a's commit wait in b's push cache; b replies to each
        assert run(a, "pair", pa.device_id(idb)) == 1
    replies = []

    def busy(m, p, h, body):
        replies.append(p)
        return net.reply(429, {"error": "rate limited"}, {"retry-after": "60"})
    net.hooks[("POST", "pair")] = busy
    waits = []
    monkeypatch.setattr(pa.time, "sleep", waits.append)
    assert run(b, "devices") == 0
    assert waits == [] and replies == [], (waits, replies)  # devices leaves the replies to pair


@pytest.mark.parametrize("fault", [socket.timeout, OSError])
def test_a_cache_read_that_fails_ends_at_once(fault, monkeypatch):
    opened, waits = [], []
    monkeypatch.setattr(pa, "ntfy_open", lambda url, timeout: opened.append(url) or io.BytesIO(b""))

    def broken(resp, cap):
        raise fault("cut")
    monkeypatch.setattr(pa, "read_line", broken)
    monkeypatch.setattr(pa.time, "sleep", waits.append)
    s = pa.Stream("https://ntfy.example", "t", {}, "", 5, poll=True)
    assert s.next(time.time() + 5) is None
    assert len(opened) == 1 and waits == []


def test_a_wait_the_relay_server_asks_for_is_said(net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    waits, busy = [], [1]
    monkeypatch.setattr(pa.time, "sleep", waits.append)
    net.hooks[("GET", "peers")] = lambda *x: net.reply(429, {}, {"retry-after": "5"}) if busy and busy.pop() else None
    capsys.readouterr()
    assert run(tmp_path, "send", "-d", PH, "hi") == 1  # the list came on the 2nd try; PH is no device
    assert waits == [5]
    assert capsys.readouterr().err.startswith("info: The relay server is busy. Trying again in 5 seconds.\n")


def test_another_device_that_wants_to_pair_is_shown_once(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = login(monkeypatch, a), login(monkeypatch, b)
    cx = pa.Ctx(b)
    cx.setup()
    cx.refresh()
    cx.target = "x" * 40
    with cx.store.state(write=False) as d:
        notes = [pa.pair_note(cx, d, ida, pa.PAIR_ASK, pa.device_id(ida)),
                 pa.pair_note(cx, d, ida, pa.PAIR_ASK, pa.device_id(ida))]
        name = pa.peer_label(d["peers"][ida])
    assert notes == [("info", '%s also wants to pair. Run: pusharmor pair %s' % (pa.cap(q(name, ida)), pa.device_id(ida))), None]


def test_a_device_without_a_name_is_named_by_its_device_id_in_sentences(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = login(monkeypatch, a), login(monkeypatch, b)
    sid = pa.device_id(ida)
    cx = pa.Ctx(b)
    cx.setup()
    cx.refresh()
    with cx.store.state() as d:
        d["peers"][ida]["name"] = ""
    with cx.store.state(write=False) as d:
        assert pa.said(d, ida) == "device " + sid
        assert pa.pair_note(cx, d, ida, '%s wants to pair again. Run: pusharmor pair %s') == (
            "info", "Device %s wants to pair again. Run: pusharmor pair %s" % (sid, sid))
        assert pa.pair_note(cx, d, ida, 'Pairing with %s is in progress. (%s)') == (
            "info", "Pairing with device %s is in progress. (%s)" % (sid, sid))
    prompts = []
    monkeypatch.setattr(pa, "ask", lambda prompt="": prompts.append(prompt) or "n")
    run(b, "delete", sid)
    assert prompts == ["Remove device %s from your account? Device %s must log in again and pair with every device "
                       "again. [y/N] " % (sid, sid)]
    capsys.readouterr()
    assert run(b, "devices") == 0  # the device list keeps {UNKNOWN}
    assert [x for x in capsys.readouterr().out.splitlines() if x.startswith(sid)][0].endswith("  {UNKNOWN}")


@pytest.mark.skipif(os.name == "nt", reason="no POSIX modes on Windows")
def test_chmod_hint_quotes_a_path_with_a_space(tmp_path):
    path = tmp_path / "my cfg"
    path.mkdir()
    path.chmod(0o777)
    with pytest.raises(pa.Fail) as e:
        pa.check_unshared(str(path), True)
    assert str(e.value) == "'%s' can be changed by other users. Run: chmod go-w '%s'" % (path, path)


def test_wipe_removes_temp_files(net, tmp_path, monkeypatch):
    login(monkeypatch, tmp_path)
    (tmp_path / "keys" / ".tmp-x").write_text("key")
    (tmp_path / ".tmp-y").write_text("state")
    pa.Store(str(tmp_path)).wipe()
    assert not (tmp_path / "keys").exists()
    assert [n for n in os.listdir(tmp_path) if n.startswith(".tmp-")] == []


def test_wipe_clears_the_target_of_a_symlinked_devices_toml(net, tmp_path, monkeypatch):
    root, other = tmp_path / "root", tmp_path / "other"
    other.mkdir()
    root.mkdir()
    login(monkeypatch, root)
    target = other / "real.toml"
    os.replace(root / "devices.toml", target)
    os.symlink(target, root / "devices.toml")
    assert target.read_text() != ""
    (other / ".tmp-z").write_text("state")
    pa.Store(str(root)).wipe()
    assert os.path.islink(root / "devices.toml")
    assert pa.read_toml(str(target)) == {"version": pa.STATE_VERSION}
    assert [n for n in os.listdir(other) if n.startswith(".tmp-")] == []
    login(monkeypatch, root)
    assert pa.read_toml(str(target))["version"] == pa.STATE_VERSION


def _group(monkeypatch, name, members):
    import grp
    import pwd
    from types import SimpleNamespace
    monkeypatch.setattr(pwd, "getpwuid", lambda uid: SimpleNamespace(pw_name="me", pw_dir=str(HERE)))
    monkeypatch.setattr(grp, "getgrgid", lambda gid: SimpleNamespace(gr_name=name, gr_mem=members))


@pytest.mark.skipif(os.name == "nt", reason="no POSIX modes or groups on Windows")
@pytest.mark.parametrize("name, members", [
    ("me", []), ("me", ["me"]), ("staff", []), ("me", ["other"]), ("me", ["me", "other"])])
def test_group_writable_is_refused_even_with_a_user_private_group(name, members, net, tmp_path, monkeypatch, capsys):
    cfg = tmp_path / "my cfg"
    login(monkeypatch, cfg)
    _group(monkeypatch, name, members)
    for path in (cfg, cfg / "devices.toml"):
        path.chmod(0o775 if path == cfg else 0o664)
        capsys.readouterr()
        assert run(cfg, "send", "-d", PH, "hi") == 1
        assert capsys.readouterr().err == (
            "error: Unable to send. '%s' can be changed by other users. Run: chmod go-w '%s'\n" % (path, path))
        path.chmod(0o700 if path == cfg else 0o600)


@pytest.mark.skipif(os.name == "nt", reason="no POSIX modes on Windows")
def test_saving_keys_checks_the_config_folder(tmp_path):
    root = tmp_path / "cfg"
    root.mkdir()
    root.chmod(0o777)
    k = {"id": pa.b64e(b"i" * 30), "sign": b"s" * 32, "enc": b"e" * 32, "push": b"p" * 32, "auth": b"a" * 16}
    with pytest.raises(pa.Fail) as e:
        pa.Store(str(root)).save_keys(k)
    assert str(e.value) == "'%s' can be changed by other users. Run: chmod go-w '%s'" % (root, root)
    assert not (root / "keys").exists()


@pytest.mark.skipif(os.name == "nt", reason="no POSIX owners on Windows")
def test_a_config_file_owned_by_another_user_is_refused(tmp_path, monkeypatch):
    path = tmp_path / "devices.toml"
    path.write_text("")
    path.chmod(0o600)
    uid = os.getuid()
    monkeypatch.setattr(pa.os, "getuid", lambda: uid + 1)
    with pytest.raises(pa.Fail) as e:
        pa.check_unshared(str(path), False)
    assert str(e.value) == "'%s' must be a file that you own." % path


def test_wipe_waits_for_a_state_write_and_is_not_written_back(net, tmp_path, monkeypatch):
    login(monkeypatch, tmp_path)
    one, two = pa.Store(str(tmp_path)), pa.Store(str(tmp_path))
    with one.state() as d:
        t = threading.Thread(target=two.wipe)
        t.start()
        time.sleep(0.3)
        assert t.is_alive() and (tmp_path / "keys" / "private.toml").exists()
        d["name"] = "zz"
    t.join(5)
    assert not t.is_alive()
    assert not (tmp_path / "keys").exists() and not (tmp_path / "devices.toml").exists()
    assert (tmp_path / "devices.toml.lock").exists()
    with pytest.raises(pa.Fail) as e:
        with one.state() as d:
            d["name"] = "yy"
    assert str(e.value) == pa.NOT_LOGGED_IN and e.value.code == pa.EXIT_LOGIN
    assert not (tmp_path / "devices.toml").exists()
    assert [n for n in os.listdir(tmp_path) if n.startswith(".tmp-")] == []


@pytest.mark.skipif(os.name == "nt", reason="no POSIX modes on Windows")
def test_config_folder_and_state_files_others_can_change_are_refused(net, tmp_path, monkeypatch, capsys):
    cfg = tmp_path / "cfg"
    old = os.umask(0)
    try:
        login(monkeypatch, cfg)
    finally:
        os.umask(old)
    assert stat.S_IMODE(os.stat(cfg).st_mode) == 0o700
    capsys.readouterr()
    cfg.chmod(0o777)
    assert run(cfg, "send", "-d", PH, "hi") == 1
    assert capsys.readouterr().err == (
        "error: Unable to send. '%s' can be changed by other users. Run: chmod go-w '%s'\n" % (cfg, cfg))
    _group(monkeypatch, "me", [])
    cfg.chmod(0o775)  # group-writable, even with the user's own private primary group: refused
    assert run(cfg, "send", "-d", PH, "hi") == 1
    assert "can be changed by other users" in capsys.readouterr().err
    cfg.chmod(0o700)
    for name in ("devices.toml", "settings.toml"):
        path = cfg / name
        if not path.exists():
            path.write_text("")
        path.chmod(0o666)
        capsys.readouterr()
        assert run(cfg, "send", "-d", PH, "hi") == 1
        assert capsys.readouterr().err == (
            "error: Unable to send. '%s' can be changed by other users. Run: chmod go-w '%s'\n" % (path, path))
        path.chmod(0o644)
    assert run(cfg, "send", "-d", PH, "hi") == 1


@pytest.mark.skipif(os.name == "nt", reason="checks POSIX modes of link targets")
def test_symlinked_config_folder_files_and_chains_are_followed(net, tmp_path, monkeypatch, capsys):
    real = tmp_path / "dotfiles" / "pusharmor"
    login(monkeypatch, real)
    store = tmp_path / "store"
    store.mkdir(mode=0o700)
    os.replace(real / "devices.toml", store / "devices.toml")
    os.replace(real / "keys", store / "keys")
    (store / "settings.toml").write_text("")
    (store / "settings.toml").chmod(0o600)
    (real / "keys").symlink_to(store / "keys")
    (real / "settings.toml").symlink_to(store / "settings.toml")
    (store / "devices-link").symlink_to(store / "devices.toml")
    (real / "devices.toml").symlink_to(store / "devices-link")  # a chain of two links
    cfg = tmp_path / "cfg"
    cfg.symlink_to(real)
    top = tmp_path / "top"
    top.symlink_to(cfg)  # the folder through a chain of two links
    capsys.readouterr()
    assert run(top, "send", "-d", PH, "hi") == 1
    assert run(top, "rename", "zz") == 0
    assert os.path.islink(real / "devices.toml") and state(store)["name"] == "zz"
    assert [n for n in os.listdir(real) if n.startswith(".tmp-")] == []
    for name in ("devices.toml", "settings.toml"):  # the target gets the same check as a file
        (store / name).chmod(0o666)
        capsys.readouterr()
        assert run(top, "send", "-d", PH, "hi") == 1
        assert capsys.readouterr().err == "error: Unable to send. '%s' can be changed by other users. Run: chmod go-w '%s'\n" % (
            top / name, top / name)
        (store / name).chmod(0o600)
    real.chmod(0o777)
    assert run(top, "send", "-d", PH, "hi") == 1
    assert "can be changed by other users" in capsys.readouterr().err
    real.chmod(0o700)
    assert run(top, "send", "-d", PH, "hi") == 1


def test_unsupported_toml_value_is_damaged(net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    path = tmp_path / "devices.toml"
    path.write_text("x = 1.5\n" + path.read_text())
    capsys.readouterr()
    assert run(tmp_path, "send", "-d", PH, "hi") == 1
    assert capsys.readouterr().err == "error: Unable to send. The file '%s' is damaged. Delete it and log in again.\n" % path


@pytest.mark.parametrize("prog", ["/nonexistent/notify", "pusharmor-no-such-notify", pytest.param(
    "NOEXEC", marks=pytest.mark.skipif(os.name == "nt", reason="no execute bit on Windows"))])
def test_listen_exec_missing_program_keeps_the_message(net, tmp_path, monkeypatch, capsys, prog):
    a, b = tmp_path / "a", tmp_path / "b"
    pair_two(monkeypatch, net, a, b)
    if prog == "NOEXEC":
        prog = str(tmp_path / "noexec")
        open(prog, "w").close()
    assert run(a, "send", "-d", pa.device_id(my_id(b)), "keep me") == 0
    net.stop.set()
    since = state(b).get("since", "")
    capsys.readouterr()
    assert run(b, "listen", "--exec", prog) == 2
    assert capsys.readouterr().err == 'error: Unable to turn on notifications. The notify program "%s" was not found or cannot be run.\n' % prog
    assert state(b).get("since", "") == since
    assert run(b, "listen", "--json") == 130
    assert [json.loads(x)["body"] for x in capsys.readouterr().out.splitlines()] == ["keep me"]


def test_send_to_24_devices_is_one_call(net, tmp_path, monkeypatch, capsys):
    net.limit = 25
    a = tmp_path / "a"
    ida = login(monkeypatch, a)
    ids = []
    for i in range(24):
        b = tmp_path / ("b%d" % i)
        ids.append(pa.device_id(pair_two(monkeypatch, net, a, b, (ida, login(monkeypatch, b)))[1]))
    assert len(net.peers) == 25
    sends = net.log.count(("POST", "/v1/send"))
    capsys.readouterr()
    assert run(a, "send", "-d", ",".join(ids), "hi") == 0
    assert net.log.count(("POST", "/v1/send")) == sends + 1
    assert capsys.readouterr().err.endswith("Sent to 24 of 24 devices.\n")


def test_send_needs_a_device_id(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    pair_two(monkeypatch, net, a, b)
    src = tmp_path / "x.txt"
    src.write_bytes(b"x")
    sends = net.log.count(("POST", "/v1/send"))
    why = ("error: Unable to send. No device ID was given. Give one or more with -d, for example -d ID or "
           "-d ID1,ID2. Run `pusharmor devices` to see device IDs.\n")
    for argv in (["hi"], ["-f", str(src)], ["-d", ",", "hi"], ["-d", "", "hi"]):
        capsys.readouterr()
        assert run(a, "send", *argv) == pa.EXIT_USAGE, argv
        assert capsys.readouterr().err == why, argv
    assert net.log.count(("POST", "/v1/send")) == sends and net.posts == []


def test_send_d_takes_several_ids_and_keeps_the_message(net, tmp_path, monkeypatch, capsys):
    a, b, c = tmp_path / "a", tmp_path / "b", tmp_path / "c"
    ida, idb = pair_two(monkeypatch, net, a, b)
    idc = pair_two(monkeypatch, net, a, c, (ida, login(monkeypatch, c)))[1]
    got = []
    net.hooks[("POST", "send")] = lambda m, p, h, body: got.append(sorted(json.loads(body)["m"]))
    sb, sc = pa.device_id(idb), pa.device_id(idc)
    for argv, to in ((["-d", sb + "," + sc], [idb, idc]), (["--id", " %s , %s " % (sb, sc)], [idb, idc]),
                     (["-d", sb, "-d", sc], [idb, idc]), (["-d", sb], [idb])):
        del got[:]
        capsys.readouterr()
        assert run(a, "send", *argv, "hi", "there") == 0, argv
        assert got == [sorted(to)], argv
        n = len(to)
        assert capsys.readouterr().err.endswith("Sent to %d of %d device%s.\n" % (n, n, "" if n == 1 else "s"))
    del net.hooks[("POST", "send")]
    net.stop.set()
    capsys.readouterr()
    assert run(b, "listen", "--json") == 130
    assert [json.loads(x)["body"] for x in capsys.readouterr().out.splitlines()] == ["hi there"] * 4


def test_send_no_devices_and_logout(net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    capsys.readouterr()
    assert run(tmp_path, "send", "-d", PH, "hi") == 1
    assert 'No device matches "%s". Run `pusharmor devices` to see device IDs.' % PH in capsys.readouterr().err
    assert run(tmp_path, "send", "-d", PH) == 2
    assert run(tmp_path, "rename", 'bad "name"') == 2
    answers(monkeypatch)  # logout must never prompt
    assert run(tmp_path, "logout") == 0 and state(tmp_path)["reg"] == "logged_out"
    assert run(tmp_path, "send", "-d", PH, "hi") == 3
    answers(monkeypatch, CODE)
    assert run(tmp_path, "login") == 0 and state(tmp_path)["reg"] == "registered"


def test_logout_local_first_and_retried(net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    me = my_id(tmp_path)
    answers(monkeypatch)
    down = [True]

    def hook(method, path, headers, body):
        if down[0]:
            return net.reply(503, {})

    net.hooks[("POST", "peers")] = hook
    monkeypatch.setattr(pa.time, "sleep", lambda s: None)
    assert run(tmp_path, "logout") == 0
    assert state(tmp_path)["reg"] == "logged_out" and state(tmp_path)["logout_pending"] is True
    assert "try again" in capsys.readouterr().err
    assert net.peers[me]["logged_out"] is False
    # still down: the next run keeps it pending
    assert run(tmp_path, "send", "-d", PH, "hi") == 3
    assert state(tmp_path)["logout_pending"] is True
    # server back: the next run sends it and clears the pending flag
    down[0] = False
    assert run(tmp_path, "send", "-d", PH, "hi") == 3
    assert net.peers[me]["logged_out"] is True and "logout_pending" not in state(tmp_path)
    # not logged in or already logged out: exit 0, plain sentence
    capsys.readouterr()
    assert run(tmp_path, "logout") == 0
    assert "already logged out" in capsys.readouterr().err


def test_logout_not_logged_in(net, tmp_path, capsys):
    assert run(tmp_path, "logout") == 0
    cap = capsys.readouterr()
    assert "not logged in" in cap.err and cap.out == "" and "pusharmor login" not in cap.err


def test_logout_pending_dropped_when_device_gone(net, tmp_path, monkeypatch):
    login(monkeypatch, tmp_path)
    me = my_id(tmp_path)
    answers(monkeypatch)
    net.hooks[("POST", "peers")] = lambda *a: net.reply(503, {})
    monkeypatch.setattr(pa.time, "sleep", lambda s: None)
    assert run(tmp_path, "logout") == 0 and state(tmp_path)["logout_pending"] is True
    net.hooks.clear()
    del net.peers[me]
    run(tmp_path, "send", "-d", PH, "hi")
    assert "logout_pending" not in state(tmp_path)


def test_closed_stdin(net, tmp_path, monkeypatch, capsys):
    me = login(monkeypatch, tmp_path)
    monkeypatch.setattr(sys, "stdin", None)  # pusharmor ... <&-
    assert run(tmp_path, "send", "-d", PH) == 2 and run(tmp_path, "send", "-d", PH, "-") == 2
    assert run(tmp_path, "pair", "abcdef") == 2 and run(tmp_path / "new", "login") == 2
    assert run(tmp_path, "delete", pa.device_id(me)) == 2
    assert "Traceback" not in capsys.readouterr().err


def test_bad_config_path_is_named(net, tmp_path, capsys):
    f = tmp_path / "afile"
    f.write_text("x")
    assert run(f, "send", "-d", PH, "hi") == 2
    assert str(f) in capsys.readouterr().err
    gone = tmp_path / "nope" / "x"
    assert run(gone, "send", "-d", PH, "hi") == 3
    assert str(gone) in capsys.readouterr().err


def test_delete_self(net, tmp_path, monkeypatch):
    pid = login(monkeypatch, tmp_path)
    answers(monkeypatch, "y")
    assert run(tmp_path, "delete", pa.device_id(pid)) == 0
    assert pid not in net.peers and not os.path.exists(tmp_path / "devices.toml")


def test_delete_non_tty_needs_yes(net, tmp_path, monkeypatch, capsys):
    pid = login(monkeypatch, tmp_path)
    monkeypatch.setattr(sys, "stdin", Stdin(tty=False))
    assert run(tmp_path, "delete", pa.device_id(pid)) == 2
    assert "Removing needs your answer in a terminal. Add --yes to remove without asking." in capsys.readouterr().err
    assert pid in net.peers
    assert run(tmp_path, "delete", pa.device_id(pid), "--yes") == 0
    assert pid not in net.peers


def test_send_failures_are_sentences(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = pair_two(monkeypatch, net, a, b)
    capsys.readouterr()
    for word, text in [("failed:net", pa.SEND_FAILED), ("logged out", pa.SEND_WHY["logged out"])]:
        net.hooks[("POST", "send")] = lambda m, p, h, body, w=word: net.reply(200, {"r": {idb: w}})
        assert run(a, "send", "-d", pa.device_id(idb), "hi") == 4
        err = capsys.readouterr().err
        assert ('error: Unable to send to "%s". ' % pa.peer_label(state(a)["peers"][idb]) + text + "\n" in err
                and ": " + word not in err)


def test_relay_error_text_is_cleaned_and_short(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = pair_two(monkeypatch, net, a, b)
    capsys.readouterr()
    for status, word in ((400, "\x1b]0;x\x07bad\u202e"), (401, "w" * 200)):
        net.hooks[("POST", "send")] = lambda m, p, h, body, s=status, w=word: net.reply(s, {"error": w})
        assert run(a, "send", "-d", pa.device_id(idb), "hi") == 1
        err = capsys.readouterr().err
        assert "\x1b" not in err and "\x07" not in err and "\u202e" not in err
        assert "bad" not in err and "www" not in err
        assert err.splitlines() == ["error: Unable to send. " + pa.REFUSED % status]
    net.hooks.clear()
    e = pa.ApiError(400, "\x1b[2Jbad", {})
    assert e.error == "?[2Jbad"


def test_send_too_long(net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    capsys.readouterr()
    assert run(tmp_path, "send", "-d", PH, "x" * 2049) == 2
    assert capsys.readouterr().err.splitlines() == ["error: Unable to send. The message is longer than 2000 characters."]


# ---- listen output ----

REC = {"from": "907-331-064", "name": "Pixel", "platform": "android", "type": "text", "body": "a\tb\nc\\d\x1b",
       "date": "2026-10-30T12:00:00Z", "file": ""}


def test_format_json_and_tsv():
    assert json.loads(pa.format_record(REC, "json")) == REC
    assert pa.format_record(REC, "tsv") == "\t".join(["907-331-064", "Pixel", "android", "text", "a\\tb\\nc\\\\d\\u001b",
                                                       "2026-10-30T12:00:00Z"])
    f = dict(REC, type="file", body="a.pdf")
    assert pa.format_record(f, "tsv").split("\t")[4] == "a.pdf"
    assert pa.format_record(dict(f, file="/d/a (1).pdf"), "tsv").split("\t") == ["907-331-064", "Pixel", "android", "file",
                                                                                "/d/a (1).pdf", "2026-10-30T12:00:00Z"]


def test_tsv_escapes_controls_and_json_is_ascii():
    for raw, esc in (("a\u2028b", "a\\u2028b"), ("\x9b", "\\u009b"), ("\x7f", "\\u007f"),
                     ("\u202e", "\\u202e"), ("\u2069\u061c", "\\u2069\\u061c"), ("\u00e9", "\u00e9")):
        assert pa.format_record(dict(REC, body=raw), "tsv").split("\t")[4] == esc
    line = pa.format_record(dict(REC, body="\u00e9\u202e"), "json")
    assert "\\u00e9" in line and all(ord(c) < 128 for c in line)
    assert json.loads(line)["body"] == "\u00e9\u202e"
    seen = []

    def popen(argv, **kw):
        seen.append(argv)
        raise OSError(2, "No such file or directory")

    with pytest.MonkeyPatch.context() as m:
        m.setattr(pa.subprocess, "Popen", popen)
        pa.run_exec("prog", dict(REC, body="\u00e9\u202e\x1b"))
    assert seen[0][-1] == "\u00e9\u202e\x1b"


def test_format_blocks():
    out = pa.format_record(REC, "blocks").splitlines()
    assert out[0] == "From: 907-331-064 Pixel" and out[1] == "Platform: Android" and out[2] == "Type: text"
    assert out[3].startswith("Date: ") and out[4] == "Body: a\tb" and out[5] == " c\\d?"


def test_file_size_has_no_thousands_separators():
    rec = dict(REC, type="file", body="a.pdf", _file={"size": 12345678, "expires": 0})
    assert "\nSize: 12345678 bytes\n" in pa.format_record(rec, "blocks")


def test_format_blocks_drops_bidi_and_line_separators():
    rec = dict(REC, body="a\u202eb\u2066c\u2028d\u061ce")
    out = pa.format_record(rec, "blocks")
    for ch in ("\u202e", "\u2066", "\u2028", "\u061c"):
        assert ch not in out
    assert "Body: a?b?c?d?e" in out


# ---- damaged files: one line naming the file, exit 1, no traceback ----

def _logged_in(monkeypatch, tmp_path, net):
    cfg = tmp_path / "cfg"
    login(monkeypatch, cfg)
    return cfg


@pytest.mark.parametrize("rel", [os.path.join("keys", "private.toml"), "devices.toml", "settings.toml"])
@pytest.mark.parametrize("data", [b"\xff\xfe\x00bad\x80", b"not = [valid toml"])
def test_damaged_state_file_is_one_line_exit_1(monkeypatch, tmp_path, net, capsys, rel, data):
    cfg = _logged_in(monkeypatch, tmp_path, net)
    path = cfg / rel
    path.write_bytes(data)
    path.chmod(0o600)
    capsys.readouterr()
    monkeypatch.setattr(sys, "stdin", Stdin(tty=False, data=b"hi"))
    assert run(cfg, "send", "-d", PH, "hi") == 1
    err = capsys.readouterr().err.strip()
    assert "Traceback" not in err
    if rel == os.path.join("keys", "private.toml"):
        assert err.splitlines() == ["error: Unable to send. This device's keys have become unusable. Delete '%s', then log in again. "
                                    "You will then pair with all your devices again." % (cfg / "keys")]
        assert path.read_bytes() == data
    else:
        assert len(err.splitlines()) == 1 and err.startswith("error: Unable to send. ") and str(path) in err


@pytest.mark.parametrize("change", [
    lambda d: d.pop("name"), lambda d: d.pop("topic"), lambda d: d.update(peers=[]), lambda d: d.update(ntfy=1),
    lambda d: d.update(my_allow=[1]), lambda d: d.update(since=5), lambda d: d.update(peers={"x": 1}),
    lambda d: d.update(peers={"x": {"pinned": True}}), lambda d: d.update(pairs={"x": {"role": "N"}})])
def test_damaged_state_shape_is_one_line_exit_1(change, monkeypatch, tmp_path, net, capsys):
    cfg = _logged_in(monkeypatch, tmp_path, net)
    path = cfg / "devices.toml"
    d = pa.toml_loads(path.read_text())
    change(d)
    path.write_text(pa.toml_dumps(d))
    capsys.readouterr()
    for argv, action in ((["send", "-d", PH, "hi"], "Unable to send."), (["devices"], "Unable to refresh the device list."),
                         (["listen"], "Unable to turn on notifications."), (["rename", "zz"], "Unable to rename this device."),
                         (["logout"], "Unable to log out.")):
        assert run(cfg, *argv) == 1
        assert capsys.readouterr().err == "error: %s The file '%s' is damaged. Delete it and log in again.\n" % (action, path)


def test_a_new_login_replaces_a_damaged_devices_file_and_never_removes_the_device(net, tmp_path, monkeypatch, capsys):
    cfg = _logged_in(monkeypatch, tmp_path, net)
    shutil.rmtree(cfg / "keys")
    (cfg / "devices.toml").write_bytes(b"not = [valid toml")
    n = len(net.log)
    login(monkeypatch, cfg)
    assert [m for m, _ in net.log[n:] if m == "DELETE"] == []
    assert state(cfg)["reg"] == "registered"


@pytest.mark.skipif(os.name == "nt", reason="runs the hint in a POSIX shell")
@pytest.mark.parametrize("change", [
    lambda d: d.update(sign_key=pa.b64e(b"\x01" * 31)), lambda d: d.update(enc_key="not*base64"),
    lambda d: d.pop("version")])
def test_unusable_keys_are_one_line_and_kept(change, monkeypatch, tmp_path, net, capsys):
    cfg = tmp_path / "my cfg"
    login(monkeypatch, cfg)
    d0 = state(cfg)
    d0["name"] = "stale"
    (cfg / "devices.toml").write_text(pa.toml_dumps(d0))
    path = cfg / "keys" / "private.toml"
    d = pa.toml_loads(path.read_text())
    change(d)
    path.write_text(pa.KEY_HEADER + pa.toml_dumps(d))
    path.chmod(0o600)
    before = path.read_bytes()
    capsys.readouterr()
    assert run(cfg, "send", "-d", PH, "hi") == 1
    err = capsys.readouterr().err
    assert err == (
        "error: Unable to send. This device's keys have become unusable. Delete '%s', then log in again. "
        "You will then pair with all your devices again.\n" % (cfg / "keys"))
    assert path.read_bytes() == before
    import subprocess
    subprocess.run(["sh", "-c", "rm -r " + err.split("Delete ")[1].split(", then")[0]], check=True)
    assert sorted(os.listdir(cfg)) == ["devices.toml", "devices.toml.lock"]
    answers(monkeypatch, "x", "x", "x")  # a login that fails leaves the old devices.toml as it is
    assert run(cfg, "login") == 1 and state(cfg)["name"] == "stale"
    login(monkeypatch, cfg)  # the new login replaces it
    assert state(cfg)["name"] != "stale" and state(cfg)["reg"] == "registered"


def test_help_lists_every_exit_code(capsys):
    with pytest.raises(SystemExit) as e:
        pa.main(["--help"])
    assert e.value.code == 0
    out = capsys.readouterr().out
    assert len(pa.EXIT_CODES) == 8
    for code, text in pa.EXIT_CODES:
        assert "  %-3d %s" % (code, text) in out


# ---- crashes: every error is one line on stderr and a listed exit code ----

class BrokenOut:
    """stdout of listen | head -1 after head exits."""

    def write(self, s):
        raise BrokenPipeError(32, "Broken pipe")

    def flush(self):
        raise BrokenPipeError(32, "Broken pipe")


def test_unreadable_file_is_one_line(monkeypatch, tmp_path, net, capsys):
    cfg = _logged_in(monkeypatch, tmp_path, net)
    os.unlink(cfg / "devices.toml")
    os.mkdir(cfg / "devices.toml")
    capsys.readouterr()
    assert run(cfg, "send", "-d", PH, "hi") == 1
    err = capsys.readouterr().err
    assert err == "error: Unable to send. '%s' must be a file that you own.\n" % (cfg / "devices.toml")


@pytest.mark.skipif(os.name == "nt", reason="Windows words these OS errors differently")
def test_config_path_that_is_a_file_or_too_long(monkeypatch, tmp_path, capsys):
    f = tmp_path / "file"
    f.write_text("x")
    monkeypatch.setenv("PUSHARMOR_CONFIG", str(f))
    assert pa.main(["logout"]) == 1
    assert capsys.readouterr().err == "error: Unable to log out. Cannot read or write '%s': File exists.\n" % f
    monkeypatch.setenv("PUSHARMOR_CONFIG", str(tmp_path / ("a" * 5000)))
    assert pa.main(["logout"]) == 1
    err = capsys.readouterr().err
    assert err.startswith("error: Unable to log out. Cannot read or write '") and err.endswith(": File name too long.\n")


@pytest.mark.skipif(os.name == "nt" or os.getuid() == 0, reason="root reads any file; no file modes on Windows")
def test_file_without_permission(monkeypatch, tmp_path, net, capsys):
    cfg = _logged_in(monkeypatch, tmp_path, net)
    (cfg / "devices.toml").chmod(0)
    capsys.readouterr()
    assert run(cfg, "send", "-d", PH, "hi") == 1
    assert capsys.readouterr().err == "error: Unable to send. Cannot read or write '%s': Permission denied.\n" % (
        cfg / "devices.toml")


def test_closed_output_exits_quietly(monkeypatch, tmp_path, net, capsys):
    cfg = _logged_in(monkeypatch, tmp_path, net)
    capsys.readouterr()
    monkeypatch.setattr(sys, "stdout", BrokenOut())
    assert run(cfg, "devices") == 1
    assert capsys.readouterr().err == ""


@pytest.mark.parametrize("how", ["closed pipe", "full disk"])
def test_help_to_closed_or_full_output(how, tmp_path):
    import subprocess
    script = os.path.join(os.path.dirname(HERE), "pusharmor.py")
    if how == "full disk":
        if not os.path.exists("/dev/full"):
            pytest.skip("no /dev/full")
        with open("/dev/full", "w") as out:
            p = subprocess.run([sys.executable, script, "--help"], stdout=out, stderr=subprocess.PIPE)
        assert p.returncode == 1 and p.stderr == b"error: Storage is full. Free some space and try again.\n"
        return
    p = subprocess.Popen([sys.executable, script, "--help"], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    p.stdout.close()
    err = p.stderr.read()
    assert p.wait() == 1 and err == b""


def test_unexpected_error_is_one_line_exit_70(monkeypatch, tmp_path, capsys):
    def boom(cx, args):
        raise TypeError("bad\nvalue")

    monkeypatch.setitem(pa.COMMANDS, "logout", (boom, "", []))
    assert run(tmp_path, "logout") == pa.EXIT_BUG == 70
    assert capsys.readouterr().err == "error: Unable to log out. PushArmor stopped on an unexpected error (TypeError: bad value).\n"


@pytest.mark.skipif(os.name == "nt", reason="stdout is always UTF-8 on Windows")
def test_output_the_terminal_cannot_show(monkeypatch, tmp_path, capsys):
    monkeypatch.setitem(pa.COMMANDS, "logout", (lambda cx, args: print("caf\u00e9"), "", []))
    monkeypatch.setattr(sys, "stdout", io.TextIOWrapper(io.BytesIO(), encoding="ascii"))
    assert run(tmp_path, "logout") == 1
    assert "This terminal cannot show some characters. Set LANG=C.UTF-8 and try again." in capsys.readouterr().err


@contextlib.contextmanager
def local_http(reply):
    """A real HTTP server on 127.0.0.1; reply(handler) writes the raw reply."""
    import http.server

    class H(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            reply(self)

        def log_message(self, *a):
            pass

    srv = http.server.HTTPServer(("127.0.0.1", 0), H)
    t = threading.Thread(target=srv.serve_forever, daemon=True)
    t.start()
    try:
        yield "http://127.0.0.1:%d" % srv.server_address[1]
    finally:
        srv.shutdown()
        srv.server_close()


def test_cut_off_error_body_keeps_the_status():
    def reply(h):
        h.send_response(500)
        h.send_header("Content-Length", "1000")
        h.end_headers()
        h.wfile.write(b"{")
        h.close_connection = True

    with local_http(reply) as url:
        status, _, body = pa.http_request("GET", url + "/v1/peers", {}, None)
    assert (status, body) == (500, b"")


def test_cut_off_success_body_is_a_network_failure():
    def reply(h):
        h.send_response(200)
        h.send_header("Content-Length", "1000")
        h.end_headers()
        h.wfile.write(b"{")
        h.close_connection = True

    with local_http(reply) as url:
        with pytest.raises(OSError):
            pa.http_request("GET", url + "/v1/peers", {}, None)


@pytest.mark.parametrize("code", [200, 500])
def test_huge_reply_is_a_network_failure(code):
    def reply(h):
        h.send_response(code)
        h.send_header("Content-Length", str(2 << 20))
        h.end_headers()
        with contextlib.suppress(OSError):
            h.wfile.write(b" " * (2 << 20))

    with local_http(reply) as url:
        with pytest.raises(OSError):
            pa.http_request("GET", url + "/v1/peers", {}, None)


def test_error_body_is_read_with_a_size_bound(monkeypatch):
    import urllib.error
    sizes = []

    class Body(io.BytesIO):
        def read(self, n=-1):
            sizes.append(n)
            return super().read(n)

    class Opener:
        def open(self, req, timeout):
            raise urllib.error.HTTPError(req.full_url, 500, "x", {}, Body(b" " * (pa.MAX_REPLY + 10)))

    monkeypatch.setattr(pa, "_OPENER", Opener())
    with pytest.raises(OSError):
        pa.http_request("GET", "https://h/v1/peers", {}, None)
    assert sizes == [pa.MAX_REPLY + 1]


def test_redirect_is_not_followed():
    hits = []

    def target(h):
        hits.append(h.path)
        h.send_response(200)
        h.send_header("Content-Length", "2")
        h.end_headers()
        h.wfile.write(b"{}")

    with local_http(target) as other:
        def reply(h):
            h.send_response(302)
            h.send_header("Location", other + "/v1/peers")
            h.send_header("Content-Length", "0")
            h.end_headers()

        with local_http(reply) as url:
            status, _, _ = pa.http_request("GET", url + "/v1/peers", {"PA-Sig": "x"}, None)
    assert status == 302 and hits == []


@pytest.mark.parametrize("server", ["http://[::1", "http://a..b", "https://" + "a" * 64 + ".com", "https://h:99999",
                                    "https://\\u0080"])
def test_bad_server_setting(tmp_path, server, capsys):
    (tmp_path / "settings.toml").write_text('server = "%s"\n' % server)
    assert run(tmp_path, "send", "-d", PH, "hi") == 1
    assert capsys.readouterr().err == ('error: Unable to send. The setting "server" in \'%s\' must be a web address that starts with '
                                       "https://, such as https://example.com.\n" % (tmp_path / "settings.toml"))


@pytest.mark.parametrize("key", ["server", "ntfy"])
def test_plain_http_only_for_loopback(tmp_path, key, capsys):
    path = tmp_path / "settings.toml"
    for url in ("http://example.com", "http://10.0.0.1:8080", "http://localhost.example.com"):
        path.write_text('%s = "%s"\n' % (key, url))
        with pytest.raises(pa.Fail) as e:
            pa.Store(str(tmp_path)).settings()
        assert str(e.value) == ('The setting "%s" in \'%s\' must be a web address that starts with https://, '
                                "such as https://example.com." % (key, path))
    for url in ("http://127.0.0.1:8080", "http://[::1]:1", "http://localhost:9", "https://example.com"):
        path.write_text('%s = "%s"\n' % (key, url))
        assert pa.Store(str(tmp_path)).settings()[key] == url


@pytest.mark.parametrize("url", ["http://192.168.1.5", "http://10.0.0.1:8080", "http://172.16.0.1", "http://[fc00::1]"])
def test_plain_http_ntfy_on_a_private_network_is_refused(url, tmp_path):
    path = tmp_path / "settings.toml"
    for key in ("ntfy", "server"):
        path.write_text('%s = "%s"\n' % (key, url))
        with pytest.raises(pa.Fail):
            pa.Store(str(tmp_path)).settings()
    path.write_text('ntfy = "http://127.0.0.1:8080"\n')
    assert pa.Store(str(tmp_path)).settings()["ntfy"] == "http://127.0.0.1:8080"


def test_bad_redirect_is_a_network_error():
    def reply(h):
        h.send_response(302)
        h.send_header("Location", "http://[::1")
        h.send_header("Content-Length", "0")
        h.end_headers()

    with local_http(reply) as url:
        with pytest.raises(OSError):
            pa.http_request("GET", url + "/v1/peers", {}, None)
        with pytest.raises(OSError):
            pa.ntfy_open(url + "/up0/json", 5)


def test_too_deep_nesting(monkeypatch, tmp_path, capsys):
    deep = b"[" * 100000 + b"]" * 100000
    monkeypatch.setattr(pa, "http_request", lambda *a: (200, {}, deep))
    assert pa.Api("https://r.example", {"id": "x", "sign": pa.new_key()[0]}).call("GET", "/v1/peers") == {}
    with contextlib.suppress(ValueError):  # newer Pythons parse it; older ones must not raise RecursionError
        pa.parse_strict(b'{"a":' + deep + b"}")

    class Lines:
        def __init__(self, lines):
            self.lines = lines

        def readline(self, *limit):
            return self.lines.pop(0) if self.lines else b""

        def close(self):
            pass

    s = pa.Stream("https://ntfy.example", "up0", {}, "", 5, poll=True)
    monkeypatch.setattr(s, "connect", lambda: setattr(s, "resp", Lines([b'{"a":' + deep + b"}\n"])))
    assert s.next(time.time() + 5) is None
    (tmp_path / "settings.toml").write_text("a = " + "[" * 100000)
    assert run(tmp_path, "send", "-d", PH, "hi") == 1
    assert capsys.readouterr().err == "error: Unable to send. The file '%s' has a mistake (nested too deeply). Fix it or delete it.\n" % (
        tmp_path / "settings.toml")


@pytest.mark.parametrize("allow", [None, 5, "x", {"a": 1}])
def test_odd_peer_list_from_the_relay_server(allow, net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    s, e = pa.new_key()[1], pa.new_key()[1]
    pid = pa.b64e(helpers.peer_id(fake_relay.ID_SECRET, fake_relay.ACCOUNT, pa.keyhash(s, e)))
    peers = [{"id": pid, "sign_pub": pa.b64e(s), "enc_pub": pa.b64e(e), "platform": "ios", "created": 10 ** 18}]
    body = json.dumps({"my_allow": allow, "peers": peers}).encode()
    net.hooks[("GET", "peers")] = lambda *a: (200, {}, body)
    capsys.readouterr()
    assert run(tmp_path, "devices") == 0
    row = capsys.readouterr().out.splitlines()[2]
    assert row.split()[1:4] + row.split()[-1:] == [pa.local_date(0), "iOS", "not", "{UNKNOWN}"]
    assert pa.local_date(-10 ** 18) == pa.local_date(0)


def test_ntfy_line_over_the_cap_is_skipped(monkeypatch, capsys):
    ok = b'{"event":"message","id":"ok","message":"x"}\n'
    big = b'{"event":"message","id":"big","message":"' + b"a" * 300000 + b'"}\n'
    s = pa.Stream("https://ntfy.example", "up0", {}, "", 5, poll=True)
    monkeypatch.setattr(s, "connect", lambda: setattr(s, "resp", io.BytesIO(ok + big + big)))
    assert s.next(time.time() + 5) is None
    assert s.since == "ok"


def test_counter_n_limits():
    assert pa.counter_n(pa._Num("1" * 5000)) is None
    assert pa.counter_n(pa._Num("9007199254740991")) == 2 ** 53 - 1
    assert pa.counter_n(pa._Num("9007199254740992")) is None


def test_non_string_peer_id_from_the_relay_server(net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    body = json.dumps({"my_allow": [], "peers": [{"id": []}, {"id": 5}]}).encode()
    net.hooks[("GET", "peers")] = lambda *a: (200, {}, body)
    capsys.readouterr()
    assert run(tmp_path, "devices") == 0


def test_odd_strings_from_the_relay_server_are_dropped(net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    s, e = pa.new_key()[1], pa.new_key()[1]
    pid = pa.b64e(helpers.peer_id(fake_relay.ID_SECRET, fake_relay.ACCOUNT, pa.keyhash(s, e)))
    peers = [{"id": pid, "sign_pub": pa.b64e(s), "enc_pub": pa.b64e(e), "platform": "\ud800", "created": 10}]
    body = json.dumps({"my_allow": ["a b", "\ud800", 5, "/../x", pid, pid], "peers": peers}).encode()
    net.hooks[("GET", "peers")] = lambda *a: (200, {}, body)
    capsys.readouterr()
    assert run(tmp_path, "devices") == 0
    assert "Traceback" not in capsys.readouterr().err
    assert pa._ids(["a b", "\ud800", 5, pid, pid]) == [pid]
    assert (tmp_path / "devices.toml").exists()


def test_choose_evict_takes_up_to_24_devices(monkeypatch, capsys):
    rows = [{"id": pa.b64e(bytes([i]) * 30), "platform": "ios", "created": 10} for i in range(25)]
    monkeypatch.setattr(pa, "ask", lambda prompt="": " ".join(str(i) for i in range(1, 25)))
    assert pa.choose_evict(rows) == [r["id"] for r in rows[:24]]
    monkeypatch.setattr(pa, "ask", lambda prompt="": " ".join(str(i) for i in range(1, 26)))
    with pytest.raises(pa.Fail):
        pa.choose_evict(rows)


def test_choose_evict_lists_fewest_pairings_then_oldest(monkeypatch, capsys):
    def row(c, approves, approved_by, created):
        return {"id": c * 40, "platform": "ios", "created": created, "approves": approves, "approved_by": approved_by}
    rows = [row("A", 2, 1, 100), row("B", 0, 1, 300), row("C", 1, 0, 200), row("D", 0, 0, 400), row("E", 3, 0, 50)]
    monkeypatch.setattr(pa, "ask", lambda prompt="": "1 2 3 4 5")
    assert pa.choose_evict(rows) == [c * 40 for c in "DCBEA"]
    lines = capsys.readouterr().err.splitlines()
    assert lines[1] == "  1  %s  iOS  added %s" % (pa.device_id("D" * 40), pa.local_date(400))


def test_choose_evict_lists_fewest_pairs_then_oldest(monkeypatch, capsys):
    def row(c, pairs, created):
        return {"id": c * 40, "platform": "ios", "created": created, "pairs": pairs, "approves": 0, "approved_by": 0}
    rows = [row("A", 2, 100), row("B", 0, 300), row("C", 1, 200), row("D", 0, 50), row("E", 1, 100)]
    monkeypatch.setattr(pa, "ask", lambda prompt="": "1 2 3 4 5")
    assert pa.choose_evict(rows) == [c * 40 for c in "DBECA"]
    lines = capsys.readouterr().err.splitlines()
    assert lines[1] == "  1  %s  iOS  added %s  (pairs: 0)" % (pa.device_id("D" * 40), pa.local_date(50))


def test_pairs_text():
    assert pa.pairs_text(0) == "(pairs: 0)"
    assert pa.pairs_text(7) == "(pairs: 7)"


def test_choose_evict_ignores_unicode_digits(monkeypatch, capsys):
    rows = [{"id": "A" * 40, "platform": "ios", "created": 10}]
    monkeypatch.setattr(pa, "ask", lambda prompt="": "\u00b2 \u0663")
    with pytest.raises(pa.Fail):
        pa.choose_evict(rows)


def test_bad_id_in_register_reply(net, tmp_path, monkeypatch, capsys):
    net.hooks[("POST", "peers")] = lambda *a: net.reply(200, {"id": "!!"})
    answers(monkeypatch, "  `" + CODE + "`  ")
    capsys.readouterr()
    assert run(tmp_path, "login") == 1
    assert "The relay server sent a reply this device cannot use." in capsys.readouterr().err


def test_log_with_closed_stderr_writes_nothing(monkeypatch, capsys):
    monkeypatch.setattr(sys, "stderr", None)
    pa.log("info", "a note")
    assert capsys.readouterr().out == ""


def test_stream_socket_timeout_reconnects_without_delay(monkeypatch):
    class Timeout(OSError):
        """Stands for socket.timeout on Python 3.9, where it is not TimeoutError."""

    class Resp:
        def readline(self, cap):
            raise Timeout("timed out")

        def close(self):
            pass

    monkeypatch.setattr(pa.socket, "timeout", Timeout)
    s = pa.Stream("https://ntfy.example", "up0", {}, "", 5, poll=True)
    seen = []
    orig = s.close
    monkeypatch.setattr(s, "connect", lambda: setattr(s, "resp", Resp()))
    monkeypatch.setattr(s, "close", lambda delay: (seen.append(delay), orig(delay)))
    s.next(time.time() + 0.2)
    assert seen and set(seen) == {False}


@pytest.mark.skipif(os.name == "nt", reason="Windows uses APPDATA")
def test_config_dir_with_empty_home(monkeypatch):
    monkeypatch.setenv("HOME", "")
    monkeypatch.delenv("XDG_CONFIG_HOME", raising=False)
    monkeypatch.delenv("PUSHARMOR_CONFIG", raising=False)
    d = pa.config_dir()
    assert d.endswith("/.config/pusharmor") and d != "/.config/pusharmor"


@pytest.mark.skipif(os.name == "nt", reason="no directory fsync on Windows")
def test_write_file_syncs_the_directory(monkeypatch, tmp_path):
    kinds = []
    real = os.fsync
    monkeypatch.setattr(os, "fsync", lambda fd: (kinds.append(stat.S_ISDIR(os.fstat(fd).st_mode)), real(fd)))
    pa.write_file(str(tmp_path / "f"), "x")
    assert kinds == [False, True]


def test_sweep_expires_pairings_after_14_days(tmp_path):
    import types
    cx = types.SimpleNamespace(store=pa.Store(str(tmp_path)))
    (tmp_path / "keys").mkdir()
    (tmp_path / "keys" / "private.toml").write_text("")
    now = int(time.time())
    with cx.store.state() as d:
        for name, started in (("old", now - 15 * 86400), ("young", now - 13 * 86400), ("future", now + 40 * 86400)):
            d["pairs"][name] = pa.new_entry("X", "shown", b"r" * 32, b"c" * 32)
            d["pairs"][name]["started"] = started
    pa.sweep(cx)
    with cx.store.state(write=False) as d:
        assert sorted(d["pairs"]) == ["future", "young"]
        assert now <= d["pairs"]["future"]["started"] <= int(time.time())
    assert pa.PAIR_TIMEOUT_DAYS == 14


def test_login_after_remote_removal_drops_the_keys_and_registers_fresh(net, tmp_path, monkeypatch, capsys):
    me = login(monkeypatch, tmp_path)
    answers(monkeypatch)
    assert run(tmp_path, "logout") == 0 and state(tmp_path)["reg"] == "logged_out"
    del net.peers[me]  # removed from another device while logged out
    capsys.readouterr()
    answers(monkeypatch, CODE)
    assert run(tmp_path, "login") == pa.EXIT_LOGIN
    assert pa.REMOVED in capsys.readouterr().err
    assert not os.path.exists(tmp_path / "keys" / "private.toml")
    n = len(net.log)
    answers(monkeypatch, CODE)
    assert run(tmp_path, "login") == 0 and state(tmp_path)["reg"] == "registered"
    assert ("POST", "/v1/peers") in net.log[n:]


def _down(*a):
    raise OSError("network down")


@pytest.mark.parametrize("check, code, kept", [
    (None, pa.EXIT_TEMP, True),  # the relay server still lists this device
    ("unknown peer", pa.EXIT_LOGIN, False),
    (_down, pa.EXIT_TEMP, True),
])
def test_unknown_device_is_confirmed_before_the_keys_are_deleted(check, code, kept, net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    monkeypatch.setattr(pa.time, "sleep", lambda s: None)
    net.hooks[("PATCH", "peers")] = lambda *a: net.reply(401, {"error": "unknown peer"})
    if check == "unknown peer":
        net.hooks[("GET", "peers")] = lambda *a: net.reply(401, {"error": "unknown peer"})
    elif check:
        net.hooks[("GET", "peers")] = check
    capsys.readouterr()
    n = len(net.log)
    assert run(tmp_path, "rename", "zz") == code
    assert ("GET", "/v1/peers") in net.log[n:]
    err = capsys.readouterr().err
    assert os.path.exists(tmp_path / "keys" / "private.toml") == kept
    if kept:
        net.hooks.clear()
        assert pa.Store(str(tmp_path)).load_keys()["id"]
        assert err == (
            "error: Unable to rename this device. The relay server did not confirm this device yet. Try again.\n"
            if check is None else
            "error: Unable to rename this device. The relay server could not be reached. Check your internet connection and try again.\n")
    else:
        assert err == "error: Unable to rename this device. " + pa.REMOVED + "\n"


@pytest.mark.parametrize("second, wiped", [
    ((401, {"error": "logged out"}), False), ((401, {"error": "clock skew"}), False), ((403, {"error": "banned"}), False),
    ((404, {"error": "not found"}), False), ((500, {"error": "internal"}), False), (_down, False),
    ((401, {"error": "unknown peer"}), True),
])
def test_keys_are_deleted_only_when_one_more_get_says_unknown(second, wiped, net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    monkeypatch.setattr(pa.time, "sleep", lambda s: None)
    net.hooks[("PATCH", "peers")] = lambda *a: net.reply(401, {"error": "unknown peer"})
    net.hooks[("GET", "peers")] = second if callable(second) else lambda *a: net.reply(*second)
    n = len(net.log)
    run(tmp_path, "rename", "zz")
    assert net.log[n:].count(("GET", "/v1/peers")) >= 1
    assert os.path.exists(tmp_path / "keys" / "private.toml") == (not wiped)


def test_bad_id_never_deletes_the_keys(net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    net.hooks[("PATCH", "peers")] = lambda *a: net.reply(401, {"error": "bad id"})
    n = len(net.log)
    assert run(tmp_path, "rename", "zz") == 1
    assert net.log[n:] == [("PATCH", net.log[-1][1])]
    assert os.path.exists(tmp_path / "keys" / "private.toml")


def test_remove_message_for_this_device_is_confirmed_first(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = pair_two(monkeypatch, net, a, b)
    got = {}

    def keep(method, path, headers, body):  # a removes b; the relay server never does it
        got.update(json.loads(body)["m"])
        return net.reply(200, {"r": {}})

    net.hooks[("DELETE", "peers")] = keep
    answers(monkeypatch, "y")
    assert run(a, "delete", pa.device_id(idb)) == 0
    net.hooks.clear()
    net.deliver(idb, got[idb])
    net.stop.set()
    capsys.readouterr()
    assert run(b, "listen") == 130
    err = capsys.readouterr().err
    assert "could not be reached" not in err and pa.REMOVED not in err  # the relay server still lists b
    assert os.path.exists(b / "keys" / "private.toml") and ida in state(b)["peers"]
    # the same message again is not acted on twice
    net.deliver(idb, got[idb])
    capsys.readouterr()
    assert run(b, "listen") == 130
    assert "could not be reached" not in capsys.readouterr().err


# ---- error text: one line that says why, with no line naming what failed ----


def _offline(*a):
    raise OSError("network down")


@pytest.mark.parametrize("reply, code, reason", [
    (_offline, pa.EXIT_TEMP, "The relay server could not be reached. Check your internet connection and try again."),
    ((503, {"error": "unavailable"}), pa.EXIT_TEMP, "The relay server is not working right now. Try again later."),
    ((429, {"error": "rate limited"}, {"retry-after": "120"}), pa.EXIT_TEMP, "Too many tries. Try again in 2 minutes."),
    ((429, {"error": "rate limited"}, {"retry-after": "30"}), pa.EXIT_TEMP, "Too many tries. Try again in 30 seconds."),
    ((426, {"error": "update required"}), pa.EXIT_ERR,
     "This version of PushArmor is too old. Update PushArmor to continue. Update: `pipx upgrade pusharmor` (or download it from https://pusharmor.com/download)"),
    ((401, {"error": "clock skew"}), pa.EXIT_ERR,
     "This device's clock is off by more than 5 minutes. Fix the clock and try again."),
    ((401, {"error": "logged out"}), pa.EXIT_LOGIN, "This device is logged out. Run: pusharmor login"),
    ((403, {"error": "banned"}), pa.EXIT_ERR, "This account is blocked."),
    ((502, {"error": "email send failed"}), pa.EXIT_TEMP, "The relay server is not working right now. Try again later."),
    ((400, {"error": "bad x"}), pa.EXIT_ERR,
     "The relay server refused the request (HTTP 400)."),
    (lambda *a: (403, {}, b"error code: 1010"), pa.EXIT_ERR, "The relay server refused the request (HTTP 403)."),
])
def test_error_is_one_line_reason(reply, code, reason, net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    monkeypatch.setattr(pa, "update_line", lambda: None)
    monkeypatch.setattr(pa.time, "sleep", lambda s: None)
    net.hooks[("GET", "peers")] = reply if callable(reply) else lambda *a: net.reply(*reply)
    capsys.readouterr()
    assert run(tmp_path, "devices") == code
    got = capsys.readouterr().err.splitlines()
    assert [re.sub(r"after [0-9]{2}:[0-9]{2}\.", "after HH:MM.", x) for x in got] == [
        "error: Unable to refresh the device list. " + reason]


def test_unknown_device_error_is_one_line(net, tmp_path, monkeypatch, capsys):
    me = login(monkeypatch, tmp_path)
    del net.peers[me]
    capsys.readouterr()
    assert run(tmp_path, "rename", "zz") == pa.EXIT_LOGIN
    assert capsys.readouterr().err.splitlines() == ["error: Unable to rename this device. This device was removed from the account. Log in again."]


def test_not_logged_in_is_one_line(tmp_path, capsys):
    (tmp_path / "c").mkdir(mode=0o700)
    assert run(tmp_path / "c", "send", "-d", PH, "hi") == pa.EXIT_LOGIN
    assert capsys.readouterr().err.splitlines() == ["error: Unable to send. This device is not logged in. Run: pusharmor login"]


@pytest.mark.parametrize("word, line", [
    ("gone", 'Unable to deliver message to "%s". Open PushArmor on it to resolve.'),
    ("logged out", 'Unable to send to "%s". That device is logged out. Log in on that device to receive messages.'),
    ("not listening", 'Unable to send to "%s". It has not listened recently. Run `pusharmor listen` on it.'),
    ("unapproved", 'Unable to send to "%s". It is not paired with this device. Pair with it to send it messages.'),
    ("denied", 'Unable to send to "%s". It is not paired with this device.'),
    ("unknown", 'Unable to send to "%s". It is no longer on this account.'),
    ("failed:net", 'Unable to send to "%s". Its push service did not accept the message. Try again later.'),
    ("failed", 'Unable to send to "%s". It has not finished turning on notifications. Open PushArmor on it.'),
    ("other", 'Unable to send to "%s". It has not finished turning on notifications. Open PushArmor on it.'),
])
def test_send_per_device_error_is_two_lines(word, line, net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = pair_two(monkeypatch, net, a, b)
    name = pa.peer_label(state(a)["peers"][idb])
    net.hooks[("POST", "send")] = lambda *x: net.reply(200, {"r": {idb: word}})
    capsys.readouterr()
    assert run(a, "send", "-d", pa.device_id(idb), "hi") == pa.EXIT_SEND
    cap = capsys.readouterr()
    assert cap.err.splitlines() == ["error: " + line % name, "Sent to 0 of 1 device."] and cap.out == ""


def test_pair_result_word_is_never_shown_raw(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    login(monkeypatch, a)
    idb = login(monkeypatch, b)
    net.hooks[("POST", "pair")] = lambda *x: net.reply(200, {"r": "denied"})
    capsys.readouterr()
    assert run(a, "pair", pa.device_id(idb)) == 1
    name = pa.peer_label(state(a)["peers"][idb])
    err = capsys.readouterr().err.splitlines()
    assert err[-1] == 'error: Unable to pair with %s. It is not paired with this device.' % q(name, idb)
    assert not any("Unable to continue" in x for x in err)


@pytest.mark.skipif(os.name == "nt", reason="the notify program is a shell script")
def test_notify_program_that_fails_is_one_line(tmp_path, capsys):
    prog = tmp_path / "notify"
    prog.write_text("#!/bin/sh\nexit 3\n")
    prog.chmod(0o755)
    pa.run_exec(str(prog), REC)
    pa.run_exec(str(tmp_path / "gone"), REC)
    assert capsys.readouterr().err.splitlines() == [
        'warning: The notify program "%s" exited with status 3. Listening continues.' % prog,
        'warning: The notify program "%s" could not be run: No such file or directory. Listening continues.'
        % (tmp_path / "gone")]


def test_listen_error_is_one_line_and_listening_continues(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    pair_two(monkeypatch, net, a, b)
    assert run(a, "send", "-d", pa.device_id(my_id(b)), "hi") == 0
    net.stop.set()

    def offline(cx, pt, src="push"):
        raise pa.TempFail(pa.UNREACHABLE, 0)

    monkeypatch.setattr(pa, "receive", offline)
    capsys.readouterr()
    assert run(b, "listen") == 130
    err = capsys.readouterr().err.splitlines()
    assert "warning: " + pa.UNREACHABLE + " Listening continues." in err and not any("Unable" in x for x in err)


def test_listen_retries_a_failed_first_registration_with_backoff(net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    waits, n, real = [], [], pa.time.time
    monkeypatch.setattr(pa.time, "time", lambda: real() + sum(waits))  # a sleep moves the clock on
    monkeypatch.setattr(pa.time, "sleep", lambda s: waits.append(s))

    def patch(*x):
        n.append(1)
        if len(n) <= 6:
            return net.reply(503, {})  # 2 starts of 3 tries: the retry at once, then 10 seconds
        if len(n) == 7:
            return net.reply(429, {}, {"retry-after": "900"})
        net.stop.set()  # registered: stop listening

    net.hooks[("PATCH", "peers")] = patch
    capsys.readouterr()
    assert run(tmp_path, "listen") == 130
    assert [w for w in waits if w >= 10] == [10, 900]  # 10 seconds, then the Retry-After over the doubled 20
    err = capsys.readouterr().err
    assert err.count("Trying again") == 2, err  # the first retry is at once and silent
    assert "warning: The relay server is not working right now. Trying again in 10 seconds.\n" in err, err
    assert "warning: Too many tries. Trying again in 15 minutes.\n" in err, err
    assert "Try again" not in err, err  # one wait per line, never "Try again later" or a second wait
    assert "Listening. Press Ctrl+C to stop." in err, err


def test_listen_says_not_working_for_a_429_without_retry_after(net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    waits, n, real = [], [], pa.time.time
    monkeypatch.setattr(pa.time, "time", lambda: real() + sum(waits))
    monkeypatch.setattr(pa.time, "sleep", lambda s: waits.append(s))

    def patch(*x):
        n.append(1)
        if len(n) <= 6:
            return net.reply(429, {}, {"retry-after": "0"})  # 0 is no hint: 2 starts of 3 tries
        net.stop.set()

    net.hooks[("PATCH", "peers")] = patch
    capsys.readouterr()
    assert run(tmp_path, "listen") == 130
    assert [w for w in waits if w >= 10] == [10]
    err = capsys.readouterr().err
    assert "warning: The relay server is not working right now. Trying again in 10 seconds.\n" in err, err
    assert "Too many tries" not in err, err


def test_listen_waits_exactly_a_retry_after_shorter_than_its_own_backoff(net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    waits, n, real = [], [], pa.time.time
    monkeypatch.setattr(pa.time, "time", lambda: real() + sum(waits))  # a sleep moves the clock on
    monkeypatch.setattr(pa.time, "sleep", lambda s: waits.append(s))

    def patch(*x):
        n.append(1)
        if len(n) <= 9:
            return net.reply(503, {})  # 3 starts of 3 tries: at once, then 10 and 20 seconds
        if len(n) == 10:
            return net.reply(429, {}, {"retry-after": "120"})
        net.stop.set()

    net.hooks[("PATCH", "peers")] = patch
    capsys.readouterr()
    assert run(tmp_path, "listen") == 130
    assert [w for w in waits if w >= 10] == [10, 20, 120]  # the 2 minutes asked for, not the scheduled 40 seconds
    err = capsys.readouterr().err
    assert "warning: Too many tries. Trying again in 2 minutes.\n" in err, err
    assert "40 seconds" not in err and "Try again" not in err, err


def test_listen_retries_an_unreachable_push_service_with_backoff(net, tmp_path, monkeypatch, capsys):
    import http.client
    import urllib.error
    login(monkeypatch, tmp_path)
    waits, real_time, real_open, fails, bodies = [], pa.time.time, pa.ntfy_open, [], []
    monkeypatch.setattr(pa.time, "time", lambda: real_time() + sum(waits))
    monkeypatch.setattr(pa.time, "sleep", lambda s: waits.append(s))

    def ntfy_open(url, timeout):
        fails.append(1)
        if len(fails) <= 2:
            raise urllib.error.URLError("down")
        if len(fails) == 3:
            bodies.append(io.BytesIO(b"{}"))
            hdrs = http.client.HTTPMessage()
            hdrs["Retry-After"] = "30"
            raise urllib.error.HTTPError(url, 429, "Too Many Requests", hdrs, bodies[-1])
        net.stop.set()  # connected: stop listening at the first read
        return real_open(url, timeout)

    monkeypatch.setattr(pa, "ntfy_open", ntfy_open)
    capsys.readouterr()
    assert run(tmp_path, "listen") == 130
    assert [w for w in waits if w >= 10] == [10, 30]  # the first retry at once, then 10 seconds, then exactly the Retry-After
    assert bodies[0].closed  # the error reply's connection is closed before the next try
    err = capsys.readouterr().err
    assert err.startswith(
        "warning: The push service at ntfy.sh could not be reached. Trying again in 10 seconds.\n"
        "warning: The push service asked to wait. Trying again after "), err
    assert "Too many tries" not in err, err
    assert "error:" not in err, err


def test_listen_ignores_a_check_push_silently(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = pair_two(monkeypatch, net, a, b)
    net.deliver(idb, '{"check":1}')
    net.stop.set()
    capsys.readouterr()
    assert run(b, "listen") == 130
    cap = capsys.readouterr()
    assert cap.out == "" and cap.err.splitlines() == ["info: Listening. Press Ctrl+C to stop.", "info: Stopped."]


def _sealed(cfg_from, ida, idb, a, json_text):
    k = pa.Store(str(cfg_from)).load_keys()
    with pa.Store(str(cfg_from)).state(write=False) as d:
        p = d["peers"][idb]
    pid = pa.b64d(p["pairing_id"])
    return pa.build_message(k["sign"], k["id"], idb, pa.b64d(p["enc_pub"]), pid, json_text)


def test_listen_ignores_a_signed_message_of_an_unknown_type(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = pair_two(monkeypatch, net, a, b)
    n = state(a)["peers"][idb]["n"] + 50
    net.deliver(idb, _sealed(a, ida, idb, a, '{"n":%d,"zzz":1}' % n))
    net.stop.set()
    capsys.readouterr()
    assert run(b, "listen") == 130
    cap = capsys.readouterr()
    assert cap.out == "" and cap.err.splitlines() == ["info: Listening. Press Ctrl+C to stop.", "info: Stopped."]
    assert n in state(b)["peers"][ida]["seen"]


def test_listen_survives_a_duplicate_signed_message_of_an_unknown_type(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = pair_two(monkeypatch, net, a, b)
    n = state(a)["peers"][idb]["n"] + 50
    msg = _sealed(a, ida, idb, a, '{"n":%d,"zzz":1}' % n)
    net.deliver(idb, msg)
    net.deliver(idb, msg)
    net.stop.set()
    capsys.readouterr()
    assert run(b, "listen") == 130
    cap = capsys.readouterr()
    assert cap.out == "" and cap.err.splitlines() == ["info: Listening. Press Ctrl+C to stop.", "info: Stopped."]
    assert n in state(b)["peers"][ida]["seen"]


@pytest.mark.parametrize("body", ['"del":["abc","d-_"]', '"del":[]'])
def test_listen_ignores_del_silently_and_consumes_n(body, net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = pair_two(monkeypatch, net, a, b)
    n = state(a)["peers"][idb]["n"] + 50
    net.deliver(idb, _sealed(a, ida, idb, a, '{"n":%d,%s}' % (n, body)))
    net.stop.set()
    capsys.readouterr()
    assert run(b, "listen") == 130
    cap = capsys.readouterr()
    assert cap.out == "" and cap.err.splitlines() == ["info: Listening. Press Ctrl+C to stop.", "info: Stopped."]
    assert n in state(b)["peers"][ida]["seen"]


def test_sent_content_carries_a_22_char_id_and_controls_do_not(net, tmp_path, monkeypatch):
    a, b = tmp_path / "a", tmp_path / "b"
    pair_two(monkeypatch, net, a, b)
    seen = []
    orig = pa.build_message
    monkeypatch.setattr(pa, "build_message", lambda *x, **k: seen.append(x[5]) or orig(*x, **k))
    assert run(a, "send", "-d", pa.device_id(my_id(b)), "hello") == 0
    o = json.loads(seen[-1])
    assert o["text"] == "hello" and re.fullmatch(r"[A-Za-z0-9_-]{22}", o["id"])
    assert "id" in json.loads(pa.msg_json(5, "logout", 1))


@pytest.mark.parametrize("unit,count", [(0x7e, 2000), (0x7ff, 1000), (0xfffd, 666), (0x10ffff, 500), (0x1f, 2000)])
def test_max_length_content_with_id_seals_within_the_limit(unit, count, net, tmp_path, monkeypatch):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = pair_two(monkeypatch, net, a, b)
    k = pa.Store(str(a)).load_keys()
    with pa.Store(str(a)).state(write=False) as d:
        p = d["peers"][idb]
    rnd = random.Random(unit)
    lo = 0 if unit < 0x80 else (unit + 1) // 2
    pool = [c for c in range(lo, unit + 1) if not 0xd800 <= c <= 0xdfff]
    pick = lambda: chr(rnd.choice(pool))
    for type_ in ("text", "url", "tel"):
        v = "".join(pick() for _ in range(count))
        assert pa._content_ok(v)
        m = pa.seal_msg(k, idb, p, 2**53 - 1, type_, v)
        assert len(m) <= pa.MAX_WIRE


def test_listen_still_warns_about_an_unreadable_message(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = pair_two(monkeypatch, net, a, b)
    net.deliver(idb, _sealed(a, ida, idb, a, '{"zzz":1}'))  # signed, but no n
    net.stop.set()
    capsys.readouterr()
    assert run(b, "listen") == 130
    cap = capsys.readouterr()
    assert cap.out == "" and "warning: " + pa.UNREADABLE in cap.err


def test_peers_list_with_my_relay_fault_is_accepted(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = pair_two(monkeypatch, net, a, b)
    real = net.list_body
    monkeypatch.setattr(net, "list_body", lambda me: dict(real(me), my_relay_fault=True))
    capsys.readouterr()
    assert run(a, "devices") == 0
    cap = capsys.readouterr()
    assert pa.device_id(idb) in cap.out and cap.err == ""


def test_command_texts_are_the_approved_sentences(net, tmp_path, monkeypatch, capsys):
    def err_of(code, *argv):
        capsys.readouterr()
        assert run(tmp_path, *argv) == code
        return capsys.readouterr().err

    me = login(monkeypatch, tmp_path)
    assert err_of(2, "send", "hi") == (
        "error: Unable to send. No device ID was given. Give one or more with -d, for example -d ID or -d ID1,ID2. "
        "Run `pusharmor devices` to see device IDs.\n")
    assert err_of(2, "send", "-d", PH) == "error: Unable to send. There is no message to send. Give a message, or pipe text into: pusharmor send\n"
    assert err_of(2, "send", "-d", PH, "   ") == "error: Unable to send. The message is empty.\n"
    assert err_of(1, "send", "--to", "abcdef", "hi") == (
        'error: Unable to send. No device matches "abcdef". Run `pusharmor devices` to see device IDs.\n')
    assert err_of(2, "rename", 'bad "name"') == "error: Unable to rename this device. Invalid characters\n"
    assert err_of(2, "rename", "--", "-x") == "error: Unable to rename this device. Invalid characters\n"
    assert err_of(2, "rename", "a" * 33) == (
        "error: Unable to rename this device. Name too long\nUse 32 characters or fewer\n")
    assert err_of(2, "rename", "") == "error: Unable to rename this device. Name too short\n"
    assert err_of(2, "rename", "   ") == "error: Unable to rename this device. Name too short\n"
    assert err_of(1, "pair", pa.device_id(me)) == (
        'error: Unable to pair with "%s". This is the device you are using. Choose another device.\n' % pa.device_id(me))
    monkeypatch.setattr(pa, "ntfy_open", lambda url, timeout: (_ for _ in ()).throw(OSError("down")))
    monkeypatch.setattr(pa.time, "sleep", lambda s: (_ for _ in ()).throw(KeyboardInterrupt))
    assert err_of(130, "listen") == (
        "warning: The push service at ntfy.sh could not be reached. Trying again in 10 seconds.\ninfo: Stopped.\n")
    with pytest.raises(SystemExit):
        run(tmp_path, "listen", "--json", "--tsv")
    assert "error: Use only one of --json, --tsv, --exec, and --quiet.\n" in capsys.readouterr().err
    answers(monkeypatch, "")
    with pytest.raises(pa.Fail) as e:
        pa.choose_evict([])
    assert str(e.value) == (
        "No devices were chosen to remove, so you are not logged in. Run `pusharmor login` to try again.")
    net.hooks[("POST", "peers")] = lambda *a: net.reply(503, {})
    monkeypatch.setattr(pa.time, "sleep", lambda s: None)
    assert err_of(0, "logout") == (
        "Logged out. Run `pusharmor login` to log in again.\n"
        "warning: The relay server could not be reached yet. PushArmor will try again the next time it runs.\n")


def test_login_ctrl_d_at_the_code_prompt(net, tmp_path, monkeypatch, capsys):
    def eof(prompt=""):
        raise EOFError

    monkeypatch.setattr(pa, "input", eof, raising=False)
    assert run(tmp_path, "login") == 1
    cap = capsys.readouterr()
    assert cap.out == "" and cap.err.startswith("Open this URL in a browser and log in:\n")
    assert cap.err.endswith("\nCode: error: Unable to log in. No code was entered. Run `pusharmor login` again.\n")


def test_every_stderr_line_has_a_severity_prefix(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    capsys.readouterr()
    pair_two(monkeypatch, net, a, b)
    cap = capsys.readouterr()
    assert cap.out == ""  # login and pair: prompts and messages only, all on stderr
    assert any(x.startswith("info: Waiting for ") and "Ctrl+C" in x for x in cap.err.splitlines())
    assert run(a, "send", "-d", pa.device_id(my_id(b)), "hi") == 0
    cap = capsys.readouterr()
    assert cap.out == "" and cap.err == "Sent to 1 of 1 device.\n"
    net.stop.set()
    assert run(b, "listen", "--json") == 130
    cap = capsys.readouterr()
    lines = cap.err.splitlines()
    assert lines and all(x.startswith(("error: ", "warning: ", "info: ")) for x in lines)
    assert "info: Listening. Press Ctrl+C to stop." in lines and "info: Stopped." in lines
    assert [json.loads(x)["body"] for x in cap.out.splitlines()] == ["hi"]


def test_login_link_too_old_says_the_code_expired(net, tmp_path, monkeypatch, capsys):
    monkeypatch.setattr(pa, "LINK_LIFE_S", -1)
    it = iter([CODE])

    def code_then_eof(prompt=""):
        for x in it:
            return x
        raise EOFError

    monkeypatch.setattr(pa, "input", code_then_eof, raising=False)
    assert run(tmp_path, "login") == 1
    out = capsys.readouterr().err
    assert "The code expired. Open the URL to get a new code:\n\n  %s/auth/cli#" % pa.SITE in out


@pytest.mark.parametrize("host,name", [("my-host", "my-host"), ("-box", "?box"), ("caf\u00e9!", "caf??"),
                                       ("Tom\u2019s " + "x" * 40, "Tom's " + "x" * 26), ("", "CLI on Linux"),
                                       (" a  b ", "a b"), ("   ", "CLI on Linux")])
def test_default_name_follows_the_name_rule(monkeypatch, host, name):
    monkeypatch.setattr(pa.socket, "gethostname", lambda: host)
    monkeypatch.setattr(pa.sys, "platform", "linux")
    assert pa.default_name() == name


@pytest.mark.parametrize("plat,name", [("darwin", "CLI on Mac"), ("win32", "CLI on Windows"), ("freebsd13", "CLI")])
def test_default_name_fallback_names_the_os(monkeypatch, plat, name):
    monkeypatch.setattr(pa.socket, "gethostname", lambda: "")
    monkeypatch.setattr(pa.sys, "platform", plat)
    assert pa.default_name() == name


def test_rename_saves_the_name_with_spaces_cleaned_up(net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    capsys.readouterr()
    assert run(tmp_path, "rename", "  Desk   top ") == 0
    assert state(tmp_path)["name"] == "Desk top"
    assert capsys.readouterr().err == 'This device is now named "Desk top".\n'


def test_listen_quiet_prints_nothing_to_stdout(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    pair_two(monkeypatch, net, a, b)
    assert run(a, "send", "-d", pa.device_id(my_id(b)), "hi") == 0
    net.stop.set()
    capsys.readouterr()
    assert run(b, "listen", "--quiet") == 130
    cap = capsys.readouterr()
    assert cap.out == "" and "info: Listening. Press Ctrl+C to stop." in cap.err
    assert re.search(r"\n  -q, --quiet +print nothing to stdout \(for example with --files\)\n", help_text("listen"))


def help_text(cmd):
    with pytest.raises(SystemExit), contextlib.redirect_stdout(io.StringIO()) as out:
        pa.main([cmd, "--help"])
    return out.getvalue()


def test_pairing_fails_when_the_name_cannot_be_read(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = login(monkeypatch, a), login(monkeypatch, b)
    monkeypatch.setattr(pa, "check_name_object", lambda *x: None)
    monkeypatch.setattr(pa, "PAIR_WAIT_S", 3)
    capsys.readouterr()
    with pytest.raises(AssertionError):
        pair_two(monkeypatch, net, a, b, (ida, idb))
    err = capsys.readouterr().err
    assert "error: Unable to pair with CLI device. Its name could not be read. Try pairing again.\n" in err
    assert "A device" not in err
    assert not any(p["approves_me"] and p["pinned"] for p in state(a)["peers"].values())
    assert not any(p["approves_me"] and p["pinned"] for p in state(b)["peers"].values())


def test_device_names_that_clash_show_the_device_id(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = pair_two(monkeypatch, net, a, b)
    with pa.Store(str(a)).state() as d:
        d["peers"][idb]["name"] = "PIXEL"
        assert pa.said(d, idb) == '"PIXEL"'
        d["name"] = "pixel"
        assert pa.said(d, idb) == '"PIXEL"'
        paired = d["peers"][idb]
        p2 = pa.b64e(bytes(range(30)))
        # paired vs paired: both suffixed
        d["peers"][p2] = dict(paired, name="pixel")
        assert pa.said(d, idb) == '"PIXEL" (%s)' % pa.device_id(idb)
        assert pa.said(d, p2) == '"pixel" (%s)' % pa.device_id(p2)
        # paired vs rejected, waiting, or removed: only the non-paired one is suffixed
        for extra in (dict(ruling="denied"), dict(pinned=False, approves_me=False), dict(approves_me=False)):
            d["peers"][p2] = dict(paired, name="pixel", **extra)
            assert pa.said(d, idb) == '"PIXEL"'
            assert pa.said(d, p2) == '"pixel" (%s)' % pa.device_id(p2)
        # a removed device is no longer in the peers; its name still clashes with a paired device
        gone = dict(paired, name="pixel", ruling="denied")
        del d["peers"][p2]
        assert pa.said(d, p2, gone) == '"pixel" (%s)' % pa.device_id(p2)
        assert pa.said(d, idb) == '"PIXEL"'
        # no clash
        d["peers"][p2] = dict(paired, name="Other")
        assert pa.said(d, idb) == '"PIXEL"'
        assert pa.said(d, p2) == '"Other"'
        del d["peers"][p2]
        d["peers"][pa.b64e(bytes(range(1, 31)))] = dict(paired, name="pixel")  # a valid ID: send matches -d against every peer
    net.hooks[("POST", "send")] = lambda *x: net.reply(200, {"r": {idb: "gone"}})
    capsys.readouterr()
    assert run(a, "send", "-d", pa.device_id(idb), "hi") == pa.EXIT_SEND
    assert 'Unable to deliver message to "PIXEL" (%s).' % pa.device_id(idb) in capsys.readouterr().err


def test_rename_to_another_devices_name_is_refused(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = pair_two(monkeypatch, net, a, b)
    with pa.Store(str(a)).state() as d:
        d["peers"][idb]["name"] = "Pixel 8"
    capsys.readouterr()
    before = len(net.log)
    assert run(a, "rename", " Pixel  8 ") == 2
    assert capsys.readouterr().err == (
        'error: Unable to rename this device. Name already used by "Pixel 8" (%s). Remove that device, or rename it '
        "on that device.\n" % pa.device_id(idb))
    assert len(net.log) == before
    assert run(a, "rename", "pixel 8") == 0  # only an exact match is refused


def test_setup_default_name_gets_a_number_when_taken(monkeypatch):
    assert pa.unique_default("cube", ["Cube"]) == "cube (2)"
    assert pa.unique_default("cube", ["x"]) == "cube"


def test_rename_to_the_same_name_makes_no_network_call(net, tmp_path, monkeypatch, capsys):
    a = tmp_path / "a"
    login(monkeypatch, a)
    name = state(a)["name"]
    assert run(a, "devices") == 0  # the first command reports the version
    capsys.readouterr()
    before = len(net.log)
    assert run(a, "rename", name) == 0
    assert capsys.readouterr().err == 'This device is already named "%s".\n' % name
    assert len(net.log) == before and state(a)["name"] == name


# ---- crossing pair commits ----

class Dev:
    """One logged-in device driven at the engine level: tap = pair, pump = receive what the push service holds."""

    def __init__(self, monkeypatch, net, cfg):
        self.net, self.cfg = net, cfg
        self.id = login(monkeypatch, cfg)
        self.cx = pa.Ctx(str(cfg))
        self.cx.need()
        self.cx.mode = "pair"
        self.since = "0"

    def x_of(self, other):
        return other.id

    def tap(self, other):
        """What one run of pair OTHER does at its start, without the prompts."""
        cx, x = self.cx, other.id
        cx.refresh()
        with cx.store.state(write=False) as d:
            e = d["pairs"].get(x)
        if not e:
            return pa.pair_start(cx, x)
        if e["role"] == "X" and e["state"] == "prompted":
            with cx.store.state() as d:
                d["pairs"][x]["authorized"] = True
            return pa.send_reply(cx, x)
        if e["role"] == "N" and e["state"] == "committed":
            return pa.post_pair(cx, x, "commit", e["msg"])

    def entry(self, other):
        with self.cx.store.state(write=False) as d:
            return d["pairs"].get(other.id)

    def take(self):
        """The pushes waiting for this device, oldest first, and move the position on."""
        with self.cx.store.state(write=False) as d:
            s = pa.Stream(d["ntfy"], d["topic"], self.cx.keys, self.since, 0.3, poll=True)
        out = []
        while True:
            pt = s.next(time.time() + 0.3)
            if pt is None:
                break
            out.append(pt)
        self.since = s.since
        return out

    def pump(self):
        pts = self.take()
        for pt in pts:
            pa.receive(self.cx, pt)
        return len(pts)


def settle(*devs):
    for _ in range(20):
        if not sum(d.pump() for d in devs):
            return
    raise AssertionError("pairing messages never settled")


def two_devs(monkeypatch, net, tmp_path):
    a, b = Dev(monkeypatch, net, tmp_path / "a"), Dev(monkeypatch, net, tmp_path / "b")
    for d in (a, b):
        d.take()  # the login probe
    lo, hi = (a, b) if pa.compare_ids(a.id, b.id) < 0 else (b, a)
    return lo, hi


def at_compare_codes(lo, hi):
    el, eh = lo.entry(hi), hi.entry(lo)
    assert el and eh and el["state"] == "shown" and eh["state"] == "shown"
    assert el["fingerprint"] and el["fingerprint"] == eh["fingerprint"]
    assert {el["role"], eh["role"]} == {"N", "X"}


def pairing_lines(err):
    return [x for x in err.splitlines() if "pair" in x]


@pytest.mark.parametrize("new_run", [False, True])
def test_a_pairing_request_shows_one_line_with_the_command(new_run, net, tmp_path, monkeypatch, capsys):
    """One line on the commit and none on the open; a run that did not show the commit shows it on the open."""
    a, b = Dev(monkeypatch, net, tmp_path / "a"), Dev(monkeypatch, net, tmp_path / "b")
    for d in (a, b):
        d.take()  # the login probe
    b.cx.mode = "listen"
    line = "info: Device %s wants to pair, run this to proceed:  pusharmor pair %s" % ((pa.device_id(a.id),) * 2)
    capsys.readouterr()
    a.tap(b)
    assert b.pump() == 1  # the commit
    assert pairing_lines(capsys.readouterr().err) == [line]
    assert a.pump() == 1  # b's reply: a sends the open
    if new_run:
        b.cx = pa.Ctx(str(b.cfg))
        b.cx.need()
        b.cx.mode = "listen"
    capsys.readouterr()
    assert b.pump() == 1  # the open
    assert b.entry(a)["state"] == "shown"
    assert pairing_lines(capsys.readouterr().err) == ([line] if new_run else [])


def test_crossing_simultaneous_taps(net, tmp_path, monkeypatch):
    lo, hi = two_devs(monkeypatch, net, tmp_path)
    lo.tap(hi)
    hi.tap(lo)
    settle(lo, hi)
    at_compare_codes(lo, hi)
    assert lo.entry(hi)["role"] == "N" and hi.entry(lo)["role"] == "X"


def test_crossing_lower_taps_then_higher_taps_before_processing(net, tmp_path, monkeypatch):
    lo, hi = two_devs(monkeypatch, net, tmp_path)
    lo.tap(hi)
    hi.tap(lo)  # hi has not processed lo's commit yet
    hi.pump()
    lo.pump()
    settle(hi, lo)
    at_compare_codes(lo, hi)


def test_crossing_higher_taps_then_lower_taps(net, tmp_path, monkeypatch):
    lo, hi = two_devs(monkeypatch, net, tmp_path)
    hi.tap(lo)
    lo.tap(hi)
    settle(lo, hi)
    at_compare_codes(lo, hi)


def test_crossing_stale_request_on_lower_side(net, tmp_path, monkeypatch):
    lo, hi = two_devs(monkeypatch, net, tmp_path)
    lo.tap(hi)
    hi.take()  # the old commit never reached hi
    with lo.cx.store.state() as d:
        d["pairs"][hi.id]["started"] -= 3 * 3600
    hi.tap(lo)
    settle(lo, hi)
    at_compare_codes(lo, hi)


def test_crossing_stale_request_on_higher_side(net, tmp_path, monkeypatch):
    lo, hi = two_devs(monkeypatch, net, tmp_path)
    hi.tap(lo)
    lo.take()  # the old commit never reached lo
    with hi.cx.store.state() as d:
        d["pairs"][lo.id]["started"] -= 3 * 3600
    lo.tap(hi)
    settle(lo, hi)
    at_compare_codes(lo, hi)


def test_crossing_send_again_on_either_side(net, tmp_path, monkeypatch):
    lo, hi = two_devs(monkeypatch, net, tmp_path)
    lo.tap(hi)
    hi.tap(lo)
    lo.tap(hi)  # send again during the crossing
    hi.tap(lo)
    settle(lo, hi)
    at_compare_codes(lo, hi)
    assert lo.tap(hi) is None and hi.tap(lo) is None  # nothing more to send once the codes show
    settle(lo, hi)
    at_compare_codes(lo, hi)


def test_crossing_lost_first_commit_is_recovered(net, tmp_path, monkeypatch):
    lo, hi = two_devs(monkeypatch, net, tmp_path)
    lo.tap(hi)
    hi.take()  # lo's commit is lost
    hi.tap(lo)
    settle(lo, hi)
    at_compare_codes(lo, hi)
    # and the other way: hi's commit is lost, lo's send again recovers
    net.topics.clear()
    for d in (lo, hi):
        with d.cx.store.state() as s:
            s["pairs"].clear()
            for p in s["peers"].values():
                pa.unpin(p)
        d.since = "0"
    lo.tap(hi)
    hi.tap(lo)
    lo.take()  # hi's commit is lost
    settle(hi, lo)
    lo.tap(hi)
    settle(lo, hi)
    at_compare_codes(lo, hi)


def test_crossing_resend_posts_one_stored_commit_ignoring_any_gap(net, tmp_path, monkeypatch):
    lo, hi = two_devs(monkeypatch, net, tmp_path)
    lo.tap(hi)
    stored = lo.entry(hi)["msg"]
    posts = []
    net.hooks[("POST", "pair")] = lambda m, path, h, body: posts.append((path, json.loads(body)["c"]))
    hi.tap(lo)
    del posts[:]
    lo.pump()  # hi's commit arrives while lo's own was sent a moment ago
    assert posts == [("/v1/pair/" + hi.id, stored)]
    assert lo.entry(hi)["msg"] == stored and lo.entry(hi)["state"] == "committed"


def test_crossing_resend_that_gets_429_changes_nothing_and_later_send_again_works(net, tmp_path, monkeypatch):
    lo, hi = two_devs(monkeypatch, net, tmp_path)
    lo.tap(hi)
    hi.take()
    hi.tap(lo)
    busy = {"on": True}

    def hook(m, path, h, body):
        if busy["on"] and path == "/v1/pair/" + hi.id:
            return net.reply(429, {"error": "slow down"})

    net.hooks[("POST", "pair")] = hook
    lo.pump()  # the re-send is refused
    assert lo.entry(hi)["state"] == "committed" and hi.pump() == 0
    busy["on"] = False
    assert lo.tap(hi) == "sent"
    settle(lo, hi)
    at_compare_codes(lo, hi)


def test_pair_open_the_relay_server_does_not_take_is_an_error(net, tmp_path, monkeypatch, capsys):
    lo, hi = two_devs(monkeypatch, net, tmp_path)
    lo.tap(hi)
    hi.pump()
    hi.tap(lo)
    lo.cx.target = hi.id
    net.hooks[("POST", "pair")] = lambda m, path, h, body: (net.reply(503, {"error": "unavailable"})
                                                           if path == "/v1/pair/" + hi.id else None)
    with pytest.raises(pa.Fail) as e:
        lo.pump()
    assert str(e.value) == pa.SERVER_DOWN
    assert lo.entry(hi)["state"] == "shown"


def test_pair_again_sends_the_open_again_and_says_when_it_fails(net, tmp_path, monkeypatch, capsys):
    lo, hi = two_devs(monkeypatch, net, tmp_path)
    lo.tap(hi)
    hi.pump()
    hi.tap(lo)
    net.hooks[("POST", "pair")] = lambda m, path, h, body: (net.reply(503, {"error": "unavailable"})
                                                           if path == "/v1/pair/" + hi.id else None)
    lo.pump()  # not in a pair run for hi: no error here
    assert lo.entry(hi)["state"] == "shown"
    short = pa.device_id(hi.id)
    assert capsys.readouterr().err.splitlines()[-1] == (
        'warning: Unable to continue pairing with %s. %s Run: `pusharmor pair %s` to try again.'
        % (q(pa.peer_label(state(lo.cfg)["peers"][hi.id]), hi.id), pa.SERVER_DOWN, short))
    assert run(lo.cfg, "pair", pa.device_id(hi.id)) == 1
    assert capsys.readouterr().err.splitlines()[-1] == 'error: Unable to pair with %s. %s' % (
        q(pa.peer_label(state(lo.cfg)["peers"][hi.id]), hi.id), pa.SERVER_DOWN)


def test_duplicate_reply_on_a_shown_entry_is_harmless(net, tmp_path, monkeypatch, capsys):
    lo, hi = two_devs(monkeypatch, net, tmp_path)
    lo.tap(hi)
    hi.tap(lo)
    hi.pump()
    replies = lo.take()
    for pt in replies + replies:  # the reply twice
        pa.receive(lo.cx, pt)
    settle(lo, hi)
    at_compare_codes(lo, hi)
    assert "failed" not in capsys.readouterr().err


# ---- waiting pairings are sent again once per run ----

def pair_posts(net):
    posts = []
    net.hooks[("POST", "pair")] = lambda m, path, h, body: posts.append((path, json.loads(body)["c"]))
    return posts


def test_resend_waiting_sends_the_commit_once_per_run(net, tmp_path, monkeypatch, capsys):
    lo, hi = two_devs(monkeypatch, net, tmp_path)
    lo.tap(hi)
    stored = lo.entry(hi)["msg"]
    posts = pair_posts(net)
    lo.cx.last_fetch = 0
    pa.resend_waiting(lo.cx)
    pa.resend_waiting(lo.cx)  # same run: no second send
    assert posts == [("/v1/pair/" + hi.id, stored)]
    settle(lo, hi)
    assert hi.entry(lo)["role"] == "X"


def test_resend_waiting_sends_open_and_reply_and_skips_unauthorized(net, tmp_path, monkeypatch):
    lo, hi = two_devs(monkeypatch, net, tmp_path)
    lo.tap(hi)
    hi.pump()  # hi: X prompted, not authorized unless it was a reply case
    lo.pump()
    settle(lo, hi)
    el, eh = lo.entry(hi), hi.entry(lo)
    posts = pair_posts(net)
    if el["role"] == "N":
        n, x = lo, hi
    else:
        n, x = hi, lo
    assert n.entry(x)["state"] == "shown" and x.entry(n)["state"] in ("replied", "shown")
    pa.resend_waiting(n.cx)
    assert [(p, c) for p, c in posts] == [("/v1/pair/" + x.id, n.entry(x)["msg"])]
    del posts[:]
    if x.entry(n)["state"] == "replied":
        pa.resend_waiting(x.cx)
        assert posts == [("/v1/pair/" + n.id, x.entry(n)["msg"])]
    settle(lo, hi)
    at_compare_codes(lo, hi)  # the repeated open on a shown X entry changed nothing


def test_pair_list_skips_x_entry_waiting_for_the_user(net, tmp_path, monkeypatch):
    lo, hi = two_devs(monkeypatch, net, tmp_path)
    lo.tap(hi)
    hi.pump()
    with hi.cx.store.state() as d:
        d["pairs"][lo.id].update(state="prompted", authorized=False, msg="")
    posts = pair_posts(net)
    pa.pair_list(hi.cx)
    assert posts == []


def test_listen_idle_makes_no_relay_server_call(net, tmp_path, monkeypatch, capsys):
    # listen is push-based: an idle stream only reconnects to ntfy; the relay server hears nothing
    a, b = tmp_path / "a", tmp_path / "b"
    pair_two(monkeypatch, net, a, b)
    monkeypatch.setattr(pa, "LISTEN_TIMEOUT_S", 0.05)
    opens, real = [], net.ntfy_open

    def ntfy_open(url, timeout):
        opens.append(len(net.log))
        return real(url, timeout)

    monkeypatch.setattr(pa, "ntfy_open", ntfy_open)
    threading.Timer(1.5, net.stop.set).start()
    assert run(b, "listen") == 130
    assert len(opens) >= 5  # the idle stream timed out and reconnected again and again
    assert net.log[opens[1]:] == []


def test_account_mismatch_reason_names_the_problem():
    e = pa.ApiError(401, "account mismatch", {"error": "account mismatch", "account": "AAAAAAAAAAAA"})
    assert e.reason() == "This login is for another account. Log in with the email address of this device's account."


def test_requests_send_user_agent():
    seen = []

    def reply(h):
        seen.append(h.headers.get("User-Agent"))
        h.send_response(200)
        h.send_header("Content-Length", "0")
        h.end_headers()

    with local_http(reply) as url:
        pa.http_request("GET", url + "/v1/peers", {}, None)
    assert seen == ["PushArmor-CLI/" + pa.VERSION]


def test_api_error_426_says_update(monkeypatch):
    monkeypatch.setattr(pa, "update_line", lambda: None)
    assert pa.ApiError(426, "", {}).reason() == pa.TOO_OLD


class _FakeFile:
    def __init__(self, path):
        self.path, self.name = path, os.path.basename(path)

    def locate(self):
        return self.path


class _FakeDist:
    def __init__(self, module, installer):
        self.files, self.installer = [_FakeFile(module)], installer

    def read_text(self, name):
        return self.installer + "\n" if name == "INSTALLER" else None


def _installed(monkeypatch, tmp_path, prefix, installer, site_dir=None):
    """pusharmor.py installed by installer into prefix; the running file is that one."""
    import importlib.metadata
    import site
    site_dir = site_dir or os.path.join(prefix, "lib", "site-packages")
    os.makedirs(site_dir, exist_ok=True)
    mod = os.path.join(site_dir, "pusharmor.py")
    open(mod, "w").close()
    monkeypatch.setattr(pa, "__file__", mod)
    monkeypatch.setattr(sys, "prefix", prefix)
    monkeypatch.setattr(sys, "executable", os.path.join(prefix, "bin", "python3"))
    monkeypatch.setattr(site, "getusersitepackages", lambda: str(tmp_path / "usersite"))
    monkeypatch.setattr(importlib.metadata, "distribution", lambda name: _FakeDist(mod, installer))
    monkeypatch.delenv("PIPX_HOME", raising=False)
    monkeypatch.delenv("UV_TOOL_DIR", raising=False)
    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.setenv("USERPROFILE", str(tmp_path))  # the home directory on Windows


def test_too_old_pipx(monkeypatch, tmp_path):
    _installed(monkeypatch, tmp_path, str(tmp_path / ".local" / "share" / "pipx" / "venvs" / "pusharmor"), "pip")
    assert pa.too_old() == "This version of PushArmor is too old.\nUpdate it with: pipx upgrade pusharmor"


def test_too_old_uv_tool(monkeypatch, tmp_path):
    _installed(monkeypatch, tmp_path, str(tmp_path / ".local" / "share" / "uv" / "tools" / "pusharmor"), "uv")
    assert pa.too_old() == "This version of PushArmor is too old.\nUpdate it with: uv tool upgrade pusharmor"


def test_too_old_pip(monkeypatch, tmp_path):
    prefix = str(tmp_path / "venv")
    _installed(monkeypatch, tmp_path, prefix, "pip")
    assert pa.too_old() == ("This version of PushArmor is too old.\nUpdate it with: "
                            + os.path.join(prefix, "bin", "python3") + " -m pip install --upgrade pusharmor")


def test_too_old_pip_user(monkeypatch, tmp_path):
    prefix = str(tmp_path / "usr")
    _installed(monkeypatch, tmp_path, prefix, "pip", site_dir=str(tmp_path / "usersite"))
    assert pa.too_old() == ("This version of PushArmor is too old.\nUpdate it with: "
                            + os.path.join(prefix, "bin", "python3") + " -m pip install --upgrade --user pusharmor")


def test_too_old_single_file(monkeypatch, tmp_path):
    import importlib.metadata

    def missing(name):
        raise importlib.metadata.PackageNotFoundError(name)
    monkeypatch.setattr(importlib.metadata, "distribution", missing)
    assert pa.too_old() == ("This version of PushArmor is too old.\n"
                            "Download the new pusharmor.py from https://pusharmor.com/download")


def test_too_old_dev_checkout_is_single_file(monkeypatch, tmp_path):
    _installed(monkeypatch, tmp_path, str(tmp_path / "venv"), "pip")
    monkeypatch.setattr(pa, "__file__", str(tmp_path / "checkout" / "pusharmor.py"))
    assert pa.too_old() == ("This version of PushArmor is too old.\n"
                            "Download the new pusharmor.py from https://pusharmor.com/download")


@pytest.mark.parametrize("installer", ["conda", ""])
def test_too_old_unknown_keeps_text(monkeypatch, tmp_path, installer):
    _installed(monkeypatch, tmp_path, str(tmp_path / "venv"), installer)
    assert pa.too_old() == pa.TOO_OLD


def test_too_old_detection_error_keeps_text(monkeypatch):
    import importlib.metadata

    def boom(name):
        raise RuntimeError("broken metadata")
    monkeypatch.setattr(importlib.metadata, "distribution", boom)
    assert pa.too_old() == pa.TOO_OLD


def test_retry_schedule_1s_3s_injected_sleeper(monkeypatch):
    monkeypatch.setattr(pa.time, "sleep", lambda s: pytest.fail("real sleep"))
    monkeypatch.setattr(pa, "http_request", lambda *a: (503, {}, b""))
    api = pa.Api("https://r.example", {"id": "x", "sign": pa.new_key()[0]})
    waits = []
    api.sleep = waits.append
    with pytest.raises(pa.TempFail):
        api.call("POST", "/v1/send", {"v": 1})
    assert waits == [1, 3]
    waits.clear()
    with pytest.raises(pa.TempFail):
        api.call("POST", "/v1/send", {"v": 1}, tries=1)
    assert waits == []


def test_pair_and_register_calls_retry(monkeypatch):
    calls = []

    def down(*a):
        calls.append(1)
        return 500, {}, b""

    monkeypatch.setattr(pa, "http_request", down)
    api = pa.Api("https://r.example", {"id": "x", "sign": pa.new_key()[0]})
    api.sleep = lambda s: None

    class Cx:
        pass

    cx = Cx()
    cx.api, cx.list_only = api, False
    assert pa.post_pair(cx, "x", "a", "c") == "500"
    assert len(calls) == 3


def _stream_with(monkeypatch, lines):
    st = pa.Stream("https://n.example", "t", {}, None, 5)
    it = iter(lines)

    class R:
        def readline(self, n):
            return next(it, b"")

        def close(self):
            pass

    st.resp = R()
    monkeypatch.setattr(pa.time, "sleep", lambda s: None)
    return st


def _clocked(monkeypatch):
    """A still clock that only a sleep moves on; returns the list of sleeps."""
    waits, start = [], int(pa.time.time())
    monkeypatch.setattr(pa.time, "time", lambda: start + sum(waits))
    monkeypatch.setattr(pa.time, "sleep", lambda s: waits.append(s))
    return waits


def test_stream_reconnects_on_the_listen_schedule(monkeypatch, capsys):
    import http.client
    import urllib.error
    waits = _clocked(monkeypatch)
    st = pa.Stream("https://n.example", "t", {"push": b"", "auth": b""}, None, 5, listen=True)
    lines = [b'{"event":"keepalive"}\n']

    class R:
        def readline(self, n):
            return lines.pop(0) if lines else b""

        def close(self):
            pass

    steps = iter(["down", "down", "hint", "down", "ok"])

    def ntfy_open(url, timeout):
        step = next(steps, "ok")
        if step == "down":
            raise urllib.error.URLError("down")
        if step == "hint":
            hdrs = http.client.HTTPMessage()
            hdrs["Retry-After"] = "30"
            raise urllib.error.HTTPError(url, 429, "Too Many Requests", hdrs, io.BytesIO(b"{}"))
        lines.append(b'{"event":"message","message":"x"}\n')
        return R()

    monkeypatch.setattr(pa, "ntfy_open", ntfy_open)
    monkeypatch.setattr(pa, "webpush_decrypt", lambda body, *k: body)
    assert st.next() == "x"
    assert waits == [10, 30, 40]  # at once (no wait), 10 seconds, exactly the Retry-After, then the scheduled 40
    assert st.fails == 4  # a connect alone does not reset the schedule; a connection that lasts 10 seconds does
    err = capsys.readouterr().err.splitlines()
    assert err[0] == "warning: The push service at n.example could not be reached. Trying again in 10 seconds."
    assert err[1].startswith("warning: The push service asked to wait. Trying again after ")
    assert err[2] == "warning: The push service at n.example could not be reached. Trying again in 40 seconds."
    assert len(err) == 3 and not any("Too many tries" in x or "Check your internet" in x for x in err), err


def test_listen_wait_schedule():
    assert [pa.listen_wait(f) for f in range(0, 8)] == [0, 0, 10, 20, 40, 80, 160, 320]
    assert pa.listen_wait(10) == 2560 and pa.listen_wait(11) == 3600 and pa.listen_wait(500) == 3600


def test_stream_wait_caps_at_one_hour_and_holds_past_a_deadline(monkeypatch, capsys):
    import urllib.error
    waits = _clocked(monkeypatch)
    st = pa.Stream("https://n.example", "t", {}, None, 5, listen=True)
    st.fails = 10

    def down(url, timeout):
        raise urllib.error.URLError("down")

    monkeypatch.setattr(pa, "ntfy_open", down)
    assert st.next(pa.time.time() + 1000) is None  # a report deadline cuts the wait short
    assert waits == [1000] and st.fails == 11
    assert st.next(pa.time.time() + 100000) is None  # the rest of the hour, then the capped hour again
    assert waits[:3] == [1000, 2600, 3600]
    assert "Trying again in 60 minutes." in capsys.readouterr().err


def test_stream_drop_reconnects_at_once_then_waits_10_seconds(monkeypatch, capsys):
    import urllib.error
    waits = _clocked(monkeypatch)
    st = pa.Stream("https://n.example", "t", {"push": b"", "auth": b""}, None, 5, listen=True)
    lines = [b'{"event":"message","message":"x"}\n']
    steps = iter(["up", "down", "up"])

    class R:
        def readline(self, n):
            return lines.pop(0) if lines else b""

        def close(self):
            pass

    def ntfy_open(url, timeout):
        if next(steps, "up") == "down":
            raise urllib.error.URLError("down")
        return R()

    monkeypatch.setattr(pa, "ntfy_open", ntfy_open)
    monkeypatch.setattr(pa, "webpush_decrypt", lambda body, *k: body)
    assert st.next() == "x"
    assert waits == [] and capsys.readouterr().err == ""
    st.up_at -= 10  # dropped 10 seconds after connecting: reconnect at once
    st.close(True)
    assert st.wait_until <= pa.time.time() and st.fails == 1
    lines.append(b'{"event":"message","message":"x"}\n')
    steps = iter(["down", "up"])  # the reconnect fails: 10 seconds, then it works
    assert st.next() == "x"
    assert waits == [10]
    assert capsys.readouterr().err == "warning: The push service at n.example could not be reached. Trying again in 10 seconds.\n"


def test_stream_quick_drops_wait_on_the_listen_schedule(monkeypatch, capsys):
    waits = _clocked(monkeypatch)
    st = pa.Stream("https://n.example", "t", {"push": b"", "auth": b""}, None, 5, listen=True)
    lines, opens = [], []

    class R:
        def readline(self, n):
            return lines.pop(0) if lines else b""

        def close(self):
            pass

    def ntfy_open(url, timeout):
        opens.append(1)
        if len(opens) == 4:
            lines.append(b'{"event":"message","message":"x"}\n')
        return R()

    monkeypatch.setattr(pa, "ntfy_open", ntfy_open)
    monkeypatch.setattr(pa, "webpush_decrypt", lambda body, *k: body)
    assert st.next() == "x"  # each connection drops at once: 10, 20, 40 seconds, never at once
    assert waits == [10, 20, 40] and len(opens) == 4
    err = capsys.readouterr().err.splitlines()
    assert err == ["warning: The push service at n.example could not be reached. Trying again in %d seconds." % w
                   for w in (10, 20, 40)]
    waits.append(10)  # this connection lasts 10 seconds, then drops: reconnect at once, the schedule starts over
    st.close(True)
    assert st.fails == 1 and st.wait_until <= pa.time.time() and capsys.readouterr().err == ""
    st.up_at = pa.time.time()  # the next connection drops at once: 10 seconds
    st.close(True)
    assert st.fails == 2 and st.wait_until == pa.time.time() + 10


def test_stream_warns_once_per_outage(monkeypatch, capsys):
    st = _stream_with(monkeypatch, [])
    st.resp = None
    steps = iter([OSError, OSError, None, OSError, OSError, None])

    class R:
        def readline(self, n):
            return b""

        def close(self):
            pass

    def connect():
        step = next(steps)
        if step is None:
            st.resp = R()
        else:
            raise step()

    monkeypatch.setattr(st, "connect", connect)
    monkeypatch.setattr(st, "close", lambda delay: (setattr(st, "resp", None), setattr(st, "delay", True)))
    with pytest.raises(StopIteration):
        st.next()
    err = capsys.readouterr().err
    assert err.count(pa.PUSH_DOWN % "n.example") == 2


def test_stream_backoff_resets_only_on_message(monkeypatch):
    st = _stream_with(monkeypatch, [b'{"event":"open"}\n', b'{"event":"keepalive"}\n'])
    st.backoff = 8
    st.poll = True
    assert st.next() is None
    assert st.backoff == 8
    st = _stream_with(monkeypatch, [b'{"event":"message","message":"x"}\n'])
    st.backoff = 8
    st.poll = True
    st.next()
    assert st.backoff == 1


def test_stream_outside_listen_reconnects_after_1_second(monkeypatch, capsys):
    import urllib.error
    waits = _clocked(monkeypatch)
    st = pa.Stream("https://n.example", "t", {}, None, 5)  # register and pair: not listen
    steps = iter(["drop", "down", "down", "down"])

    class R:
        def readline(self, n):
            return b""

        def close(self):
            pass

    def ntfy_open(url, timeout):
        if next(steps) == "drop":
            return R()
        raise urllib.error.URLError("down")

    monkeypatch.setattr(pa, "ntfy_open", ntfy_open)
    with pytest.raises(StopIteration):
        st.next()
    assert waits == [1, 2, 4, 8]  # the old backoff, not the 60 s of listen
    err = capsys.readouterr().err
    assert err.count(pa.PUSH_DOWN % "n.example") == 1 and "Trying again" not in err, err


def test_retry_hint_of_zero_negative_or_unparsable_is_no_hint():
    for v in ("0", "00", "-5", "-0", "abc", "1.5", "", " ", "Wed, 21 Oct 2026 07:28:00 GMT", "1e3"):
        assert pa.retry_hint({"retry-after": v}, {}) == 0, v
    assert pa.retry_hint({}, {}) == 0
    assert pa.retry_hint({"retry-after": " 30 "}, {}) == 30


def test_reconcile_failure_is_reported(monkeypatch, capsys):
    cx = type("Cx", (), {})()

    class St:
        def state(self, write=True):
            import contextlib
            d = {"my_allow": ["a"], "peers": {}}
            return contextlib.nullcontext(d)

    cx.store = St()

    def boom(*a, **k):
        raise pa.ApiError(500, "oops", {})

    cx.api = type("A", (), {"call": staticmethod(boom)})()
    pa.reconcile_allow(cx)
    assert "warning: Could not withdraw" in capsys.readouterr().err


def test_user_visible_text_says_url_not_link():
    src = open(pa.__file__, encoding="utf-8").read()
    for text in ("Open this URL in a browser and log in:", "Open the URL to get a new code:",
                 "Send a URL, text, or a file to one or more paired devices", "not as any detected URL or phone number",
                 "send URLs, text, and small files to your own"):
        assert text in src
    assert "Open this link" not in src and "Open the link" not in src


def _open_inner(net, tmp_path, monkeypatch, json_text):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = pair_two(monkeypatch, net, a, b)
    msg = _sealed(a, ida, idb, a, json_text)
    kb = pa.Store(str(b)).load_keys()
    with pa.Store(str(b)).state(write=False) as d:
        p = d["peers"][ida]
        pins = {ida: {"sign_pub": pa.b64d(p["sign_pub"]), "enc_pub": pa.b64d(p["enc_pub"]),
                      "pairing_id": pa.b64d(p["pairing_id"]), "ruling": p["ruling"],
                      "window": {"h": p["h"], "seen": p["seen"]}}}
    return pa.open_message(msg, kb["id"], kb["enc"], pa.b64d(kb["id"])[:9], pins)


def test_sender_emits_v_id_and_show_by_kind():
    ident = r"[A-Za-z0-9_-]{22}"
    t = pa.msg_json(5, "text", "hi")
    assert re.fullmatch(r'\{"v":1,"n":5,"id":"' + ident + r'","show":true,"text":"hi"\}', t)
    for ty in ("url", "tel"):
        assert list(json.loads(pa.msg_json(5, ty, "x"))) == ["v", "n", "id", "show", ty]
    for ty in ("deny", "delete", "logout", "login"):
        assert list(json.loads(pa.msg_json(5, ty, 1))) == ["v", "n", "id", ty]
    assert list(json.loads(pa.msg_json(5, "remove", "A" * 40))) == ["v", "n", "id", "remove"]
    assert list(json.loads(pa.msg_json(5, "del", ["a"]))) == ["v", "n", "id", "del"]
    assert pa.msg_json(5, "text", "hi") != pa.msg_json(5, "text", "hi")


def test_missing_v_is_v1_and_control_with_id_is_a_control(net, tmp_path, monkeypatch):
    o = _open_inner(net, tmp_path, monkeypatch, '{"n":7,"text":"hi"}')
    assert o["outcome"] == "accept" and o["type"] == "text"
    o = _open_inner(net, tmp_path, monkeypatch, '{"v":1,"n":7,"id":"' + "A" * 22 + '","logout":1}')
    assert o["outcome"] == "accept" and o["type"] == "logout"


@pytest.mark.parametrize("v", ["0", "-1", "1.5", '"1"', "true"])
def test_bad_v_is_malformed(v, net, tmp_path, monkeypatch):
    o = _open_inner(net, tmp_path, monkeypatch, '{"v":' + v + ',"n":7,"text":"hi"}')
    assert o["outcome"] == "unreadable" and o["why"] == "v"


def test_newer_v_prints_one_stderr_line_per_run_and_is_ignored(net, tmp_path, monkeypatch, capsys):
    monkeypatch.setattr(pa, "_newer_seen", False)
    capsys.readouterr()
    o = _open_inner(net, tmp_path, monkeypatch, '{"v":2,"n":7,"text":"hi"}')
    assert o["outcome"] == "unreadable" and o["why"] == "type"
    _open_inner(net, tmp_path / "x", monkeypatch, '{"v":3,"n":7,"zzz":1}')
    assert capsys.readouterr().err.splitlines().count("A device uses a newer version. Update PushArmor") == 1


UNKNOWN_SHOWN = "Unknown message type, please update"


def _listen_unknown(net, tmp_path, monkeypatch, capsys, body, *args):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = pair_two(monkeypatch, net, a, b)
    n = state(a)["peers"][idb]["n"] + 50
    net.deliver(idb, _sealed(a, ida, idb, a, body % n))
    net.stop.set()
    capsys.readouterr()
    assert run(b, "listen", *args) == 130
    return capsys.readouterr(), ida, n, b


@pytest.mark.parametrize("body", ['{"n":%d,"show":true,"zzz":1}', '{"v":2,"n":%d,"show":true,"text":"hi"}'])
def test_listen_shows_an_unknown_message_with_show_in_every_output(body, net, tmp_path, monkeypatch, capsys):
    cap, ida, n, b = _listen_unknown(net, tmp_path, monkeypatch, capsys, body)
    assert "Type: unknown\n" in cap.out and "Body: " + UNKNOWN_SHOWN in cap.out and "From: " + pa.device_id(ida) + " " in cap.out
    assert n in state(b)["peers"][ida]["seen"]


@pytest.mark.parametrize("body", ['{"n":%d,"show":true,"zzz":1}', '{"v":2,"n":%d,"show":true,"text":"hi"}'])
def test_listen_json_and_tsv_show_an_unknown_message(body, net, tmp_path, monkeypatch, capsys):
    cap, ida, n, b = _listen_unknown(net, tmp_path, monkeypatch, capsys, body, "--json")
    o = json.loads(cap.out)
    assert o["type"] == "unknown" and o["body"] == UNKNOWN_SHOWN and o["from"] == pa.device_id(ida)


@pytest.mark.parametrize("body", ['{"n":%d,"show":true,"zzz":1}', '{"v":2,"n":%d,"show":true,"text":"hi"}'])
def test_listen_tsv_shows_an_unknown_message(body, net, tmp_path, monkeypatch, capsys):
    cap, ida, n, b = _listen_unknown(net, tmp_path, monkeypatch, capsys, body, "--tsv")
    f = cap.out.rstrip("\n").split("\t")
    assert f[3] == "unknown" and f[4] == UNKNOWN_SHOWN


@pytest.mark.skipif(os.name == "nt", reason="the notify program is a shell script")
@pytest.mark.parametrize("body", ['{"n":%d,"show":true,"zzz":1}', '{"v":2,"n":%d,"show":true,"text":"hi"}'])
def test_listen_exec_runs_for_an_unknown_message_with_show(body, net, tmp_path, monkeypatch, capsys):
    prog, out = tmp_path / "prog", tmp_path / "out"
    prog.write_text('#!/bin/sh\nprintf "%%s|%%s" "$3" "$5" >> "%s"\n' % out)
    prog.chmod(0o755)
    _listen_unknown(net, tmp_path, monkeypatch, capsys, body, "--exec", str(prog))
    assert out.read_text() == "unknown|" + UNKNOWN_SHOWN


@pytest.mark.parametrize("body", ['{"n":%d,"zzz":1}', '{"v":2,"n":%d,"text":"hi"}', '{"n":%d,"show":false,"zzz":1}'])
def test_listen_stays_silent_for_an_unknown_message_without_show(body, net, tmp_path, monkeypatch, capsys):
    cap, ida, n, b = _listen_unknown(net, tmp_path, monkeypatch, capsys, body, "--json")
    assert cap.out == "" and n in state(b)["peers"][ida]["seen"]


# ---- files: send --file and listen --files ----

def _file_pair(net, tmp_path, monkeypatch, data=b"hello, file", name="report.pdf"):
    a, b = tmp_path / "a", tmp_path / "b"
    ida, idb = pair_two(monkeypatch, net, a, b)
    src = tmp_path / name
    src.write_bytes(data)
    return a, b, ida, idb, src


def _listen_files(net, b, capsys, *args):
    net.stop.set()
    capsys.readouterr()
    code = run(b, "listen", *args)
    return code, capsys.readouterr()


def test_send_file_then_listen_files_saves_it(net, tmp_path, monkeypatch, capsys):
    data = os.urandom(3000)
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch, data)
    capsys.readouterr()
    assert run(a, "send", "-d", pa.device_id(idb), "-f", str(src)) == 0
    out = capsys.readouterr().err
    assert "Sent to 1 of 1 device." in out and 'The file "report.pdf" expires ' in out
    assert len(net.posts) == 1 and int(net.posts[0]["Content-Length"]) == len(data) + 28
    dest = tmp_path / "dl"
    dest.mkdir()
    code, cap = _listen_files(net, b, capsys, "--json", "--files", str(dest))
    assert code == 130
    o = json.loads(cap.out)
    assert o["type"] == "file" and o["body"] == "report.pdf" and o["file"] == str(dest / "report.pdf")
    assert "error" not in o and list(o) == list(pa.REC_KEYS)
    assert (dest / "report.pdf").read_bytes() == data and os.listdir(dest) == ["report.pdf"]
    if os.name != "nt":
        assert stat.S_IMODE(os.stat(dest / "report.pdf").st_mode) == 0o600
    assert len(net.gets) == 1


def test_listen_without_files_prints_name_size_expires_and_a_line_per_file(net, tmp_path, monkeypatch, capsys):
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch, b"x" * 10, "a b.txt")
    long = tmp_path / ("a-very-long-file-name-for-the-cut" + ".txt")
    long.write_bytes(b"y")
    assert run(a, "send", "-d", pa.device_id(idb), "--file", str(src)) == 0
    assert run(a, "send", "-d", pa.device_id(idb), "--file", str(src)) == 0
    assert run(a, "send", "-d", pa.device_id(idb), "--file", str(long)) == 0
    code, cap = _listen_files(net, b, capsys)
    assert "Type: file\n" in cap.out and "Body: a b.txt\nSize: 10 bytes\nExpires: " in cap.out
    assert "File: not downloaded\n" in cap.out and "--files" not in cap.out
    who = q(pa.peer_label(state(b)["peers"][ida]), ida)
    line = ('info: Not saved: "%s" from %s. Run `pusharmor listen --files DIR`, then send the file again '
            "from that device.\n")
    assert cap.err.count(line % ("a b.txt", who)) == 2
    assert cap.err.count(line % (pa.short_name(long.name), who)) == 1 and "..." in pa.short_name(long.name)
    assert "To download files" not in cap.err
    assert net.gets == []


def test_listen_tsv_and_exec_get_the_saved_path(net, tmp_path, monkeypatch, capsys):
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch)
    assert run(a, "send", "-d", pa.device_id(idb), "-f", str(src)) == 0
    assert run(a, "send", "-d", pa.device_id(idb), "plain text") == 0
    dest = tmp_path / "dl"
    dest.mkdir()
    code, cap = _listen_files(net, b, capsys, "--tsv", "--files", str(dest))
    rows = [x.split("\t") for x in cap.out.splitlines()]
    assert [r[3] for r in rows] == ["file", "text"] and [len(r) for r in rows] == [6, 6]
    assert rows[0][4] == str(dest / "report.pdf").replace("\\", "\\\\") and rows[1][4] == "plain text"  # tsv escapes
    assert b"hello, file" not in cap.out.encode()


@pytest.mark.skipif(os.name == "nt", reason="the notify program is a shell script")
def test_listen_exec_arguments_and_the_saved_name_in_dir(net, tmp_path, monkeypatch, capsys):
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch)
    assert run(a, "send", "-d", pa.device_id(idb), "-f", str(src)) == 0
    assert run(a, "send", "-d", pa.device_id(idb), "-f", str(src)) == 0
    prog, out, dest = tmp_path / "prog", tmp_path / "out", tmp_path / "dl"
    dest.mkdir()
    prog.write_text('#!/bin/sh\nprintf "%%s|%%s|%%s|%%s|%%s|%%s\\n" "$1" "$2" "$3" "$4" "$5" "$PUSHARMOR_FILE" >> "%s"\n'
                    % out)
    prog.chmod(0o755)
    _listen_files(net, b, capsys, "--exec", str(prog), "--files", str(dest))
    name = pa.peer_label(state(b)["peers"][ida])
    assert out.read_text().splitlines() == ["%s|cli|file|%s|%s|" % (pa.device_id(ida), name, n)
                                            for n in ("report.pdf", "report (1).pdf")]


def test_listen_files_never_overwrites_and_numbers_the_name(net, tmp_path, monkeypatch, capsys):
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch)
    assert run(a, "send", "-d", pa.device_id(idb), "-f", str(src)) == 0
    assert run(a, "send", "-d", pa.device_id(idb), "-f", str(src)) == 0
    dest = tmp_path / "dl"
    dest.mkdir()
    (dest / "REPORT.pdf").write_bytes(b"mine")
    code, cap = _listen_files(net, b, capsys, "--json", "--files", str(dest))
    paths = [json.loads(x)["file"] for x in cap.out.splitlines()]
    names = ["report (1).pdf", "report (2).pdf"] if _folder_ignores_case(dest) else ["report.pdf", "report (1).pdf"]
    assert paths == [str(dest / n) for n in names]
    assert (dest / "REPORT.pdf").read_bytes() == b"mine"


def test_listen_files_checks_the_folder_before_listening(net, tmp_path, monkeypatch, capsys):
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch)
    for bad in (str(tmp_path / "missing"), str(src), ""):
        code, cap = _listen_files(net, b, capsys, "--files", bad)
        assert code == 1 and "Listening" not in cap.err
        assert cap.err.startswith("error: Unable to turn on notifications. The folder ")


def test_listen_files_removes_old_temp_files(net, tmp_path, monkeypatch, capsys):
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch)
    dest = tmp_path / "dl"
    dest.mkdir()
    (dest / ".pusharmor-old.part").write_bytes(b"x")
    (dest / "keep.txt").write_bytes(b"x")
    _listen_files(net, b, capsys, "--files", str(dest))
    assert os.listdir(dest) == ["keep.txt"]


def _one_file_error(net, tmp_path, monkeypatch, capsys, hook=None, data=b"hello, file"):
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch, data)
    assert run(a, "send", "-d", pa.device_id(idb), "-f", str(src)) == 0
    net.get_hook = hook
    dest = tmp_path / "dl"
    dest.mkdir()
    code, cap = _listen_files(net, b, capsys, "--json", "--files", str(dest))
    o = json.loads(cap.out)
    assert o["file"] == "" and os.listdir(dest) == []
    lines = [x for x in cap.err.splitlines() if x.startswith("warning: ")]
    assert lines == ["warning: " + o["error"]]
    return o["error"]


def test_listen_files_redownloads_once_after_a_sha256_mismatch(net, tmp_path, monkeypatch, capsys):
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch)
    assert run(a, "send", "-d", pa.device_id(idb), "-f", str(src)) == 0
    url = list(net.blobs)[0]
    net.get_hook = lambda u, h: None if len(net.gets) > 1 else (200, {}, b"x" * len(net.blobs[url]))
    dest = tmp_path / "dl"
    dest.mkdir()
    code, cap = _listen_files(net, b, capsys, "--json", "--files", str(dest))
    assert json.loads(cap.out)["file"] == str(dest / "report.pdf") and len(net.gets) == 2


def test_listen_files_reports_a_damaged_file_after_one_redownload(net, tmp_path, monkeypatch, capsys):
    err = _one_file_error(net, tmp_path, monkeypatch, capsys, lambda u, h: (200, {}, b"x" * 39))
    assert err == 'Unable to open "report.pdf". It is not valid or was damaged.' and len(net.gets) == 2


def test_listen_files_checks_the_tag_too(net, tmp_path, monkeypatch, capsys):
    """A blob whose SHA-256 matches the message but whose tag fails (a sender bug) is damaged too."""
    real = pa.seal_file

    def bad_tag(src, dst, key, nonce, size):
        out = io.BytesIO()
        real(src, out, key, nonce, size)
        blob = out.getvalue()[:-1] + bytes([out.getvalue()[-1] ^ 1])
        dst.write(blob)
        return pa.b64e(pa.sha256(blob))

    monkeypatch.setattr(pa, "seal_file", bad_tag)
    err = _one_file_error(net, tmp_path, monkeypatch, capsys)
    assert err == 'Unable to open "report.pdf". It is not valid or was damaged.' and len(net.gets) == 2


@pytest.mark.parametrize("status,body,text", [
    (410, b"", "The file expired."), (404, b"", "The file was deleted."),
    (404, b'{"error":"update required"}', "Update PushArmor to continue."),
    (503, b'{"error":"files paused","retry_after":7200}', "File sending is over quota and paused for 2 hours."),
    (503, b'{"error":"files paused"}', "File sending is paused. Try again later."),
    (403, b"", "The file server refused the request (HTTP 403)."),
    (401, b'{"error":"bad signature"}', "The file server refused the request (HTTP 401).")])
def test_listen_files_final_download_errors(status, body, text, net, tmp_path, monkeypatch, capsys):
    err = _one_file_error(net, tmp_path, monkeypatch, capsys, lambda u, h: (status, {}, body))
    assert err == 'Unable to download "report.pdf". ' + text and len(net.gets) == 1


def test_listen_files_retries_a_server_error_five_times(net, tmp_path, monkeypatch, capsys):
    waits = []
    monkeypatch.setattr(pa.time, "sleep", waits.append)
    err = _one_file_error(net, tmp_path, monkeypatch, capsys, lambda u, h: (502, {}, b""))
    assert err == 'Unable to download "report.pdf". ' + pa.SERVER_DOWN and len(net.gets) == 5
    assert waits[-4:] == [2, 4, 8, 16]


def test_listen_files_resumes_a_cut_off_download_with_range(net, tmp_path, monkeypatch, capsys):
    monkeypatch.setattr(pa.time, "sleep", lambda s: None)
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch, os.urandom(500))
    assert run(a, "send", "-d", pa.device_id(idb), "-f", str(src)) == 0
    url = list(net.blobs)[0]
    net.get_hook = lambda u, h: None if len(net.gets) > 1 else (200, {}, net.blobs[url][:100])
    dest = tmp_path / "dl"
    dest.mkdir()
    code, cap = _listen_files(net, b, capsys, "--json", "--files", str(dest))
    assert json.loads(cap.out)["file"] == str(dest / "report.pdf")
    assert [h.get("Range") for u, h in net.gets] == [None, "bytes=100-"]
    assert (dest / "report.pdf").read_bytes() == src.read_bytes()


def test_listen_files_signs_every_get_with_a_fresh_time(net, tmp_path, monkeypatch, capsys):
    """The first try, each retry and each resumed Range request: PA-DL1 headers (checked by the fake file host)."""
    real_sleep = pa.time.sleep
    monkeypatch.setattr(pa.time, "sleep", lambda s: None)
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch, os.urandom(500))
    assert run(a, "send", "-d", pa.device_id(idb), "-f", str(src)) == 0
    url = list(net.blobs)[0]

    def hook(u, h):
        real_sleep(0.003)
        n = len(net.gets)
        return (502, {}, b"") if n <= 2 else (200, {}, net.blobs[url][:100]) if n == 3 else None

    net.get_hook = hook
    dest = tmp_path / "dl"
    dest.mkdir()
    code, cap = _listen_files(net, b, capsys, "--json", "--files", str(dest))
    assert json.loads(cap.out)["file"] == str(dest / "report.pdf")
    assert [h.get("Range") for u, h in net.gets] == [None, None, None, "bytes=100-"]
    times = [int(h["PA-Time"]) for u, h in net.gets]
    assert times == sorted(set(times)) and abs(times[0] - time.time() * 1000) < 60000
    for u, h in net.gets:
        assert h["PA-ID"] == idb and set(h) >= {"PA-ID", "PA-Time", "PA-Sign-Pub", "PA-Enc-Pub", "PA-Sig"}


def test_listen_files_resyncs_once_after_clock_skew(net, tmp_path, monkeypatch, capsys):
    """A 401 clock skew: one retry with PA-Time from the reply, not counted as a try (4 server errors still pass)."""
    monkeypatch.setattr(pa.time, "sleep", lambda s: None)
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch)
    assert run(a, "send", "-d", pa.device_id(idb), "-f", str(src)) == 0
    epoch = int(time.time()) + 3600
    hdrs = {"pa-epoch": str(epoch)}
    net.get_hook = lambda u, h: ((401, hdrs, b'{"error":"clock skew"}') if len(net.gets) == 1
                                 else (502, {}, b"") if len(net.gets) <= 5 else None)
    dest = tmp_path / "dl"
    dest.mkdir()
    code, cap = _listen_files(net, b, capsys, "--json", "--files", str(dest))
    assert json.loads(cap.out)["file"] == str(dest / "report.pdf") and len(net.gets) == 6
    assert abs(int(net.gets[1][1]["PA-Time"]) - epoch * 1000) < 60000


def test_listen_files_second_clock_skew_is_final(net, tmp_path, monkeypatch, capsys):
    hdrs = {"pa-epoch": str(int(time.time()))}
    err = _one_file_error(net, tmp_path, monkeypatch, capsys, lambda u, h: (401, hdrs, b'{"error":"clock skew"}'))
    assert err == 'Unable to download "report.pdf". The file server refused the request (HTTP 401).'
    assert len(net.gets) == 2


def test_listen_files_storage_full_is_final_with_no_download(net, tmp_path, monkeypatch, capsys):
    monkeypatch.setattr(pa.shutil, "disk_usage", lambda p: pa.shutil._ntuple_diskusage(1 << 40, 1 << 40, 1000))
    err = _one_file_error(net, tmp_path, monkeypatch, capsys)
    assert err == 'Not enough storage to download "report.pdf".' and net.gets == []


def test_listen_files_storage_full_while_writing(net, tmp_path, monkeypatch, capsys):
    def full(*a):
        raise OSError(pa.errno.ENOSPC, "No space left on device")

    monkeypatch.setattr(pa, "open_file_blob", full)
    err = _one_file_error(net, tmp_path, monkeypatch, capsys)
    assert err == 'Not enough storage to download "report.pdf".' and len(net.gets) == 1


def test_listen_files_does_not_start_an_expired_download(net, tmp_path, monkeypatch, capsys):
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch)
    assert run(a, "send", "-d", pa.device_id(idb), "-f", str(src)) == 0
    monkeypatch.setattr(pa.time, "time", lambda: 4102444800.0)  # 2100
    dest = tmp_path / "dl"
    dest.mkdir()
    code, cap = _listen_files(net, b, capsys, "--json", "--files", str(dest))
    assert json.loads(cap.out)["error"] == 'Unable to download "report.pdf". The file expired.' and net.gets == []


def test_send_file_uploads_with_one_send_id_on_each_retry(net, tmp_path, monkeypatch, capsys):
    monkeypatch.setattr(pa.time, "sleep", lambda s: None)
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch)
    tries = []

    def flaky(method, path, headers, body):
        tries.append(dict(headers))
        if len(tries) < 3:
            return 502, {}, b""

    net.hooks[("POST", "file")] = flaky
    assert run(a, "send", "-d", pa.device_id(idb), "-f", str(src)) == 0
    assert len(tries) == 3 and len({t["PA-Send-ID"] for t in tries}) == 1 and len(net.posts) == 1
    assert len({t["PA-Sig"] for t in tries}) == 3


def test_send_file_gives_up_after_two_retries(net, tmp_path, monkeypatch, capsys):
    monkeypatch.setattr(pa.time, "sleep", lambda s: None)
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch)
    calls = []
    net.hooks[("POST", "file")] = lambda m, p, h, body: calls.append(1) or (503, {}, b"{}")
    sends = net.log.count(("POST", "/v1/send"))
    capsys.readouterr()
    assert run(a, "send", "-d", pa.device_id(idb), "-f", str(src)) == pa.EXIT_TEMP
    assert len(calls) == 3 and net.log.count(("POST", "/v1/send")) == sends
    assert capsys.readouterr().err == "error: Unable to send. " + pa.SERVER_DOWN + "\n"


@pytest.mark.parametrize("status,body,text", [
    (429, {"error": "file quota", "retry_after": 18000}, "You reached your file limit. Try again in 5 hours."),
    (503, {"error": "files paused", "retry_after": 600}, "File sending is over quota and paused for 10 minutes."),
    (503, {"error": "files paused"}, "File sending is paused. Try again later.")])
def test_send_file_final_upload_errors(status, body, text, net, tmp_path, monkeypatch, capsys):
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch)
    calls = []
    net.hooks[("POST", "file")] = lambda m, p, h, bd: calls.append(1) or (status, {}, json.dumps(body).encode())
    capsys.readouterr()
    assert run(a, "send", "-d", pa.device_id(idb), "-f", str(src)) == 1
    assert len(calls) == 1 and capsys.readouterr().err == "error: Unable to send. " + text + "\n"


def test_send_file_storage_full(net, tmp_path, monkeypatch, capsys):
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch)

    def full(*a):
        raise OSError(pa.errno.ENOSPC, "No space left on device")

    monkeypatch.setattr(pa, "seal_file", full)
    capsys.readouterr()
    assert run(a, "send", "-d", pa.device_id(idb), "-f", str(src)) == 1
    assert capsys.readouterr().err == 'error: Unable to send. Not enough storage to send "report.pdf".\n'
    assert net.posts == []


def test_send_file_refuses_bad_paths_and_sizes_before_reading(net, tmp_path, monkeypatch, capsys):
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch)
    monkeypatch.setattr(pa, "MAX_FILE", 5)
    for argv in (["-f", str(tmp_path / "missing")], ["-f", str(tmp_path)], ["-f", str(src)],
                 ["-f", str(src), "text"], ["-f", str(src), "--text"]):
        capsys.readouterr()
        assert run(a, "send", "-d", pa.device_id(idb), *argv) == 2, argv
        assert capsys.readouterr().err.startswith("error: Unable to send. ")
    if os.name != "nt":
        os.mkfifo(str(tmp_path / "fifo"))
        assert run(a, "send", "-d", pa.device_id(idb), "-f", str(tmp_path / "fifo")) == 2
    assert net.posts == []


def test_send_file_over_the_size_limit_names_the_file(net, tmp_path, monkeypatch, capsys):
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch)
    monkeypatch.setattr(pa, "MAX_FILE", 5)
    capsys.readouterr()
    assert run(a, "send", "-d", pa.device_id(idb), "-f", str(src)) == 2
    assert capsys.readouterr().err == 'error: Unable to send. "report.pdf" is too large to send.\n'


def test_send_file_blob_temp_is_in_the_system_temp_folder(net, tmp_path, monkeypatch, capsys):
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch)
    real, dirs = pa.tempfile.TemporaryFile, []

    def temp(*args, **kw):
        dirs.append(kw.get("dir"))
        return real(*args, **kw)
    monkeypatch.setattr(pa.tempfile, "TemporaryFile", temp)
    assert run(a, "send", "-d", pa.device_id(idb), "-f", str(src)) == 0
    assert dirs and all(d is None for d in dirs)


def test_send_file_with_no_device_uploads_nothing(net, tmp_path, monkeypatch, capsys):
    a = tmp_path / "a"
    login(monkeypatch, a)
    src = tmp_path / "x.txt"
    src.write_bytes(b"x")
    assert run(a, "send", "-d", PH, "-f", str(src)) == 1
    assert "No device matches" in capsys.readouterr().err
    assert net.posts == []


def test_send_file_sanitizes_the_name(net, tmp_path, monkeypatch, capsys):
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch, b"x", "caf\u00e9 menu.txt")
    assert run(a, "send", "-d", pa.device_id(idb), "-f", str(src)) == 0
    code, cap = _listen_files(net, b, capsys, "--json")
    assert json.loads(cap.out)["body"] == "caf_ menu.txt"


def _folder_ignores_case(folder):
    probe = folder / "Probe"
    probe.write_bytes(b"")
    try:
        return (folder / "pROBE").exists()
    finally:
        probe.unlink()


def test_ignores_case_matches_the_folder_and_leaves_nothing(tmp_path):
    want = _folder_ignores_case(tmp_path)
    tmp = tmp_path / ".pusharmor-x.tmp"
    tmp.write_bytes(b"x")
    assert pa._ignores_case(str(tmp)) is want
    assert os.listdir(tmp_path) == [".pusharmor-x.tmp"]


@pytest.mark.parametrize("found, want", [(True, True), (FileNotFoundError, False), (PermissionError, True)])
def test_ignores_case_simulated(tmp_path, monkeypatch, found, want):
    seen = []

    def samefile(a, b):
        seen.append((a, b))
        if found is True:
            return True
        raise found()
    monkeypatch.setattr(pa.os.path, "samefile", samefile)
    tmp = str(tmp_path / ".pusharmor-x.tmp")
    assert pa._ignores_case(tmp) is want
    assert seen == [(tmp, str(tmp_path / ".PUSHARMOR-X.TMP"))]


@pytest.mark.parametrize("ignore_case, want", [(True, "Photo (1).jpg"), (False, "Photo.jpg")])
def test_place_matches_names_by_the_detected_mode(tmp_path, monkeypatch, ignore_case, want):
    if not ignore_case and _folder_ignores_case(tmp_path):
        pytest.skip("this file system ignores case")
    monkeypatch.setattr(pa, "_ignores_case", lambda t: ignore_case)
    (tmp_path / "photo.jpg").write_bytes(b"old")
    tmp = tmp_path / ".pusharmor-x.tmp"
    tmp.write_bytes(b"new")
    assert pa._place(str(tmp), str(tmp_path), "Photo.jpg") == str(tmp_path / want)
    assert (tmp_path / want).read_bytes() == b"new" and (tmp_path / "photo.jpg").read_bytes() == b"old"


@pytest.mark.skipif(os.name == "nt", reason="Windows saves with a rename")
@pytest.mark.parametrize("err", [errno.EPERM, errno.EACCES, errno.ENOTSUP])
def test_place_works_without_hard_links(tmp_path, monkeypatch, err):
    def no_link(a, b):
        raise OSError(err, "no hard links")
    monkeypatch.setattr(pa.os, "link", no_link)
    (tmp_path / "a.txt").write_bytes(b"old")
    (tmp_path / "dangling").symlink_to(tmp_path / "nowhere")
    for want, data in (("a (1).txt", b"one"), ("a (2).txt", b"two")):
        tmp = tmp_path / ".pusharmor-x.tmp"
        tmp.write_bytes(data)
        assert pa._place(str(tmp), str(tmp_path), "a.txt") == str(tmp_path / want)
        assert (tmp_path / want).read_bytes() == data and not tmp.exists()
    assert (tmp_path / "a.txt").read_bytes() == b"old"
    # a symlink in the way is never followed or replaced
    tmp = tmp_path / ".pusharmor-y.tmp"
    tmp.write_bytes(b"three")
    assert pa._place(str(tmp), str(tmp_path), "dangling") == str(tmp_path / "dangling (1)")
    assert (tmp_path / "dangling").is_symlink() and not (tmp_path / "nowhere").exists()


@pytest.mark.skipif(os.name == "nt", reason="Windows saves with a rename")
def test_place_raises_other_link_errors(tmp_path, monkeypatch):
    def no_space(a, b):
        raise OSError(errno.ENOSPC, "full")
    monkeypatch.setattr(pa.os, "link", no_space)
    tmp = tmp_path / ".pusharmor-x.tmp"
    tmp.write_bytes(b"x")
    with pytest.raises(OSError):
        pa._place(str(tmp), str(tmp_path), "a.txt")


@pytest.mark.skipif(os.name == "nt", reason="Windows saves with a rename")
def test_place_removes_its_empty_name_when_the_rename_fails(tmp_path, monkeypatch):
    def no_link(a, b):
        raise OSError(errno.EPERM, "no hard links")

    def no_replace(a, b):
        raise OSError(errno.EIO, "io")
    monkeypatch.setattr(pa.os, "link", no_link)
    monkeypatch.setattr(pa.os, "replace", no_replace)
    tmp = tmp_path / ".pusharmor-x.tmp"
    tmp.write_bytes(b"x")
    with pytest.raises(OSError):
        pa._place(str(tmp), str(tmp_path), "a.txt")
    assert sorted(os.listdir(tmp_path)) == [".pusharmor-x.tmp"]


class _Box:
    def __init__(self, d):
        self.d = d

    @contextlib.contextmanager
    def state(self, write=True):
        yield self.d


class _Api:
    def __init__(self):
        self.calls = []

    def call(self, method, path, body, with_id=True):
        self.calls.append((method, path, body))
        return {"r": {k: "sent" for k in body["m"]}}


def _many(n):
    peers = {}
    for i in range(n):
        peers["%040d" % i] = {"pinned": True, "pairing_id": "AAAA", "ruling": "approved", "n": 0, "name": "n%d" % i,
                              "enc_pub": "AAAA", "approves_me": True, "logged_out": False, "listening": True,
                              "missing": False, "platform": "cli", "h": 0, "seen": 0}
    return peers


def test_choose_evict_picks_row_over_99(monkeypatch, capsys):
    rows = [{"id": pa.b64e(bytes([i]) * 30), "platform": "ios", "created": 10} for i in range(120)]
    monkeypatch.setattr(pa, "ask", lambda prompt="": "100")
    assert pa.choose_evict(rows) == [rows[99]["id"]]


def test_send_to_30_devices_makes_two_calls(monkeypatch):
    cx = type("Cx", (), {})()
    cx.api, cx.store = _Api(), _Box({"peers": _many(30)})
    cx.need = lambda: None
    m = {k: "x" for k in cx.store.d["peers"]}
    pa.post_send(cx, m, {k: k for k in m})
    sizes = [len(c[2]["m"]) for c in cx.api.calls]
    assert len(sizes) == 2 and max(sizes) <= 24 and sum(sizes) == 30


def test_rename_with_30_devices_makes_two_calls(monkeypatch):
    cx = type("Cx", (), {})()
    cx.api, cx.store = _Api(), _Box({"peers": _many(30), "name": "old"})
    cx.need = lambda: None
    cx.keys = {"sign": b"", "id": "", "enc": b""}
    monkeypatch.setattr(pa, "seal_msg", lambda *a: "x")
    monkeypatch.setattr(pa, "make_name_entry", lambda *a: "e")
    monkeypatch.setattr(pa, "seal_name_entry", lambda *a: "s")
    cx.me = "M"
    args = type("A", (), {"name": "new"})()
    assert pa.cmd_rename(cx, args) == 0
    calls = cx.api.calls
    assert len(calls) == 2 and all(c[0] == "PATCH" for c in calls)
    assert all(len(c[2]["m"]) <= 24 and len(c[2]["name"]) <= 24 for c in calls)
    assert sum(len(c[2]["m"]) for c in calls) == 30


def test_send_to_30_devices_reports_the_first_call_when_the_second_fails(capsys):
    class FailSecond(_Api):
        def call(self, method, path, body, with_id=True):
            if self.calls:
                raise pa.TempFail("down", 503)
            return super().call(method, path, body, with_id)
    cx = type("Cx", (), {})()
    cx.api, cx.store = FailSecond(), _Box({"peers": _many(30)})
    m = {k: "x" for k in cx.store.d["peers"]}
    with pytest.raises(pa.TempFail):
        pa.post_send(cx, m, {k: k for k in m})
    assert "Sent to 24 of 30 devices." in capsys.readouterr().err


# A command inside a sentence is in backticks; only a command that ends the line may be bare.
COMMAND = re.compile(r"(`?)((?:pusharmor (?:login|logout|devices|pair|send|listen|rename|delete|help)|pipx upgrade "
                     r"pusharmor|chmod|chown)(?: (?:%[a-z]|[A-Z]+|--?[a-z-]+|\$\([^)]*\)|go-w))*)(`?)")


def bare_commands(text):
    """The commands in text that are not in backticks and do not end a line."""
    return [m.group(2) for m in COMMAND.finditer(text)
            if not m.group(1) and text[m.end():m.end() + 1] not in ("", "\n")]


def ended_commands(text):
    """The commands in backticks that are followed by nothing but sentence punctuation."""
    return [m.group(2) for m in COMMAND.finditer(text)
            if m.group(1) and m.group(3) and re.match(r"[.,;:!?]*(\n|$)", text[m.end():])]


def test_user_text_puts_commands_inside_a_sentence_in_backticks():
    import ast
    with open(pa.__file__, encoding="utf-8") as f:
        tree = ast.parse(f.read())
    docs = {id(n.value) for n in ast.walk(tree) if isinstance(n, ast.Expr)}
    bad = [(n.lineno, s) for n in ast.walk(tree) if isinstance(n, ast.Constant) and isinstance(n.value, str)
           and id(n) not in docs for s in bare_commands(n.value) + ended_commands(n.value)]
    assert bad == []
    assert ended_commands("Run `pusharmor login`.") == ["pusharmor login"]
    assert ended_commands("Run `pusharmor login` again.\nRun: pusharmor login") == []
    assert bare_commands("Run pusharmor listen --files DIR, then") == ["pusharmor listen --files DIR"]
    assert bare_commands("Run: `chmod %o %s` to fix it.\nRun: pusharmor pair %s") == []


# ---- the Retry-After header is the one wait hint ----


def test_a_json_only_retry_after_is_not_a_wait(net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    waits = []
    monkeypatch.setattr(pa.time, "sleep", waits.append)
    n = []
    net.hooks[("GET", "peers")] = lambda *x: n.append(1) or net.reply(429, {"retry_after": 900})
    cx = pa.Ctx(str(tmp_path))
    cx.setup()
    for _ in range(2):  # no hold from the JSON field: the second call goes out
        with pytest.raises(pa.TempFail):
            cx.api.call("GET", "/v1/peers")
    assert waits == [1, 3, 1, 3] and len(n) == 6


def test_the_header_hint_is_kept_and_a_later_run_does_not_call_that_path(net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    monkeypatch.setattr(pa.time, "sleep", lambda s: None)
    n = []
    net.hooks[("GET", "peers")] = lambda *x: n.append(1) or net.reply(503, {}, {"retry-after": "900"})
    assert run(tmp_path, "devices") == pa.EXIT_TEMP
    assert len(n) == 1  # a hint over 60 s ends the call: no retry inside it
    capsys.readouterr()
    assert run(tmp_path, "devices") == pa.EXIT_TEMP  # a later run
    assert len(n) == 1
    assert "Too many tries. Try again in 15 minutes." in capsys.readouterr().err


def test_refresh_soon_backs_off_after_a_failure(net, tmp_path, monkeypatch):
    login(monkeypatch, tmp_path)
    monkeypatch.setattr(pa.time, "sleep", lambda s: None)
    n = []
    net.hooks[("GET", "peers")] = lambda *x: n.append(1) or net.reply(503, {})
    monkeypatch.setattr(pa, "FETCH_GAP_S", 60)
    cx = pa.Ctx(str(tmp_path))
    cx.setup()
    cx.refresh_soon()
    k = len(n)
    cx.refresh_soon()  # at once after a failure: no second fetch
    assert len(n) == k
    cx.last_fetch -= pa.FETCH_GAP_S
    cx.refresh_soon()
    assert len(n) > k and cx.fetch_gap == 2 * pa.FETCH_GAP_S


def test_refresh_soon_in_listen_retries_at_once_then_after_10_seconds(net, tmp_path, monkeypatch):
    login(monkeypatch, tmp_path)
    n = []
    net.hooks[("GET", "peers")] = lambda *x: n.append(1) or net.reply(503, {})
    monkeypatch.setattr(pa.time, "sleep", lambda s: None)
    cx = pa.Ctx(str(tmp_path))
    cx.setup()
    cx.mode = "listen"
    cx.refresh_soon()
    assert cx.fetch_gap == 0
    k = len(n)
    cx.refresh_soon()  # the first retry needs no wait
    assert len(n) > k and cx.fetch_gap == 10
    k = len(n)
    monkeypatch.setattr(pa, "FETCH_GAP_S", 60)
    cx.refresh_soon()
    assert len(n) == k  # now it waits
    cx.last_fetch -= 10
    cx.refresh_soon()
    assert len(n) > k and cx.fetch_gap == 20


def test_refresh_soon_in_listen_says_nothing_on_the_first_retry(net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    net.hooks[("GET", "peers")] = lambda *x: net.reply(503, {})
    monkeypatch.setattr(pa.time, "sleep", lambda s: None)
    cx = pa.Ctx(str(tmp_path))
    cx.setup()
    cx.mode = "listen"
    capsys.readouterr()
    cx.refresh_soon()
    assert "device list" not in capsys.readouterr().err  # the first retry is at once and silent
    cx.refresh_soon()
    assert capsys.readouterr().err.splitlines()[-1] == (
        "warning: Could not refresh the device list. Check your internet connection. Trying again in 10 seconds.")
    cx.last_fetch -= 10
    cx.refresh_soon()
    assert capsys.readouterr().err.splitlines()[-1] == (
        "warning: Could not refresh the device list. Check your internet connection. Trying again in 20 seconds.")


def test_refresh_soon_in_listen_says_too_many_tries_on_a_retry_after_hint(net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    net.hooks[("GET", "peers")] = lambda *x: net.reply(429, {}, {"retry-after": "60"})
    monkeypatch.setattr(pa.time, "sleep", lambda s: None)
    monkeypatch.setattr(pa.time, "time", lambda: 1_700_000_000.0)  # frozen: a second boundary cannot turn 60 into 59
    cx = pa.Ctx(str(tmp_path))
    cx.setup()
    cx.mode = "listen"
    capsys.readouterr()
    cx.refresh_soon()
    assert capsys.readouterr().err.splitlines()[-1] == (
        "warning: Could not refresh the device list. Too many tries. Trying again in 60 seconds.")


def test_listen_registration_says_unreachable_in_one_sentence(net, tmp_path, monkeypatch, capsys):
    login(monkeypatch, tmp_path)
    waits, n = [], []
    monkeypatch.setattr(pa.time, "sleep", lambda s: waits.append(s))

    def reg(cx):
        n.append(1)
        if len(n) <= 2:
            raise pa.TempFail(pa.UNREACHABLE, 0)
        net.stop.set()

    monkeypatch.setattr(pa, "register_receive", reg)
    capsys.readouterr()
    assert run(tmp_path, "listen") == 130
    assert [w for w in waits if w >= 10] == [10]  # the retry at once says nothing
    err = capsys.readouterr().err
    assert err.startswith("warning: Could not reach the relay server. Check your internet connection. "
                          "Trying again in 10 seconds.\ninfo: Listening."), err


def test_a_week_long_hint_is_honored_and_a_longer_one_is_clamped(net, tmp_path, monkeypatch):
    login(monkeypatch, tmp_path)
    waits = []
    monkeypatch.setattr(pa.time, "sleep", waits.append)
    net.hooks[("GET", "peers")] = lambda *x: net.reply(429, {}, {"retry-after": "9999999"})
    cx = pa.Ctx(str(tmp_path))
    cx.setup()
    with pytest.raises(pa.TempFail):
        cx.api.call("GET", "/v1/peers")
    assert waits == []  # no early retry
    left = cx.api.hold_left("/v1/peers")
    assert 604700 < left <= 604800


def test_pair_tells_the_wait_the_relay_server_asked_for(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    login(monkeypatch, a)
    idb = login(monkeypatch, b)
    monkeypatch.setattr(pa, "PAIR_WAIT_S", 0.3)
    monkeypatch.setattr(pa.time, "sleep", lambda s: None)
    net.hooks[("POST", "pair")] = lambda *x: net.reply(503, {}, {"retry-after": "900"})
    capsys.readouterr()
    assert run(a, "pair", pa.device_id(idb)) == 1
    err = capsys.readouterr().err
    assert "Too many tries. Try again in 15 minutes." in err and "did not answer in time" not in err, err
    assert "Waiting for the other device" not in err, err
    capsys.readouterr()
    assert run(a, "pair", pa.device_id(idb)) == 1  # held: no new call
    assert "Too many tries. Try again in 15 minutes." in capsys.readouterr().err


def test_a_wait_up_to_1_hour_reads_as_minutes_and_a_longer_one_as_a_time(monkeypatch):
    monkeypatch.setattr(pa.time, "time", lambda: 1_000_000.0)
    assert pa.hold_text("relay server", 1_000_000 + 3600) == "Too many tries. Try again in 60 minutes."
    assert pa.hold_text("file server", 1_000_000 + 45) == "Too many tries. Try again in 45 seconds."
    assert re.fullmatch(r"The relay server asked to wait\. Try again after [A-Z][a-z]{2}, [A-Z][a-z]{2} [0-9]{1,2}(st|nd|rd|th) @ "
                        r"[0-9]{1,2}:[0-9]{2} (am|pm)\.", pa.hold_text("relay server", 1_000_000 + 3601))


def test_a_wait_end_reads_as_weekday_month_ordinal_day_and_12_hour_time():
    import datetime

    def at(y, mo, d, h, mi):
        return time.struct_time((y, mo, d, h, mi, 0, datetime.date(y, mo, d).weekday(), 0, -1))
    assert pa.wait_end_text(at(2026, 11, 30, 10, 0)) == "Mon, Nov 30th @ 10:00 am"
    for d, suf in ((1, "st"), (2, "nd"), (3, "rd"), (4, "th"), (11, "th"), (12, "th"), (13, "th"), (21, "st"), (22, "nd"),
                   (23, "rd"), (31, "st")):
        assert pa.wait_end_text(at(2026, 12, d, 9, 5)).split(", ")[1] == "Dec %d%s @ 9:05 am" % (d, suf)
    assert pa.wait_end_text(at(2026, 12, 1, 12, 0)) == "Tue, Dec 1st @ 12:00 pm"
    assert pa.wait_end_text(at(2026, 12, 2, 0, 0)) == "Wed, Dec 2nd @ 12:00 am"
    assert pa.wait_end_text(at(2026, 12, 3, 23, 59)) == "Thu, Dec 3rd @ 11:59 pm"
    assert pa.wait_end_text(at(2026, 12, 3, 7, 30)) == "Thu, Dec 3rd @ 7:30 am"


def test_a_wipe_keeps_the_held_paths(tmp_path):
    st = pa.Store(str(tmp_path))
    st.save_keys({"id": "x" * 40, "sign": bytes(32), "enc": bytes(32), "push": bytes(32), "auth": bytes(16)})
    h = tmp_path / "holds.json"
    h.write_text("{}")
    st.wipe()
    assert h.exists()


def test_pair_reports_listening_at_the_wait_start_and_after_each_push_reconnect(net, tmp_path, monkeypatch, capsys):
    a, b = tmp_path / "a", tmp_path / "b"
    login(monkeypatch, a)
    idb = login(monkeypatch, b)
    monkeypatch.setattr(pa, "PAIR_WAIT_S", 1.0)
    reports, opens, real_open = [], [], net.ntfy_open

    def patch(method, path, headers, body):
        if b'"listening"' in body:
            reports.append(len(opens))

    def ntfy_open(url, timeout):
        if "poll=1" not in url:
            opens.append(url)
        return real_open(url, timeout)

    net.hooks[("PATCH", "peers")] = patch
    monkeypatch.setattr(pa, "ntfy_open", ntfy_open)
    assert run(a, "pair", pa.device_id(idb)) == 1
    assert len(opens) >= 3, opens  # the stream timed out and reconnected
    assert reports[:2] == [1, 1], reports  # subscribed, then the wait start
    assert set(range(2, len(opens) + 1)) <= set(reports), (reports, len(opens))  # after each reconnect


def test_send_file_tells_the_wait_the_relay_server_asked_for_before_trying_again(net, tmp_path, monkeypatch, capsys):
    monkeypatch.setattr(pa.time, "sleep", lambda s: None)
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch)
    tries = []

    def limited(method, path, headers, body):
        tries.append(1)
        if len(tries) < 2:
            return 429, {"retry-after": "7"}, b'{"error":"rate limited"}'

    net.hooks[("POST", "file")] = limited
    capsys.readouterr()
    assert run(a, "send", "-d", pa.device_id(idb), "-f", str(src)) == 0
    assert len(tries) == 2
    assert "warning: Too many tries. Trying again in 7 seconds.\n" in capsys.readouterr().err


def test_listen_files_tells_the_wait_the_file_server_asked_for_before_trying_again(net, tmp_path, monkeypatch, capsys):
    a, b, ida, idb, src = _file_pair(net, tmp_path, monkeypatch, os.urandom(500))
    assert run(a, "send", "-d", pa.device_id(idb), "-f", str(src)) == 0
    net.get_hook = lambda u, h: None if len(net.gets) > 1 else (429, {"retry-after": "1"}, b"")
    dest = tmp_path / "dl"
    dest.mkdir()
    code, cap = _listen_files(net, b, capsys, "--files", str(dest))
    assert "warning: Too many tries. Trying again in 1 second.\n" in cap.err, cap.err
    assert (dest / "report.pdf").read_bytes() == src.read_bytes()


def test_columns_is_120_in_tests():
    assert os.environ.get("COLUMNS") == "120"
