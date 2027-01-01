#!/usr/bin/env python3
"""Run ethstaker-deposit-cli and answer its prompts without showing the mnemonic.

Usage: deposit_prompt_driver.py <withdrawal-address> <launcher> [args...]   3<mnemonic

The mnemonic is read from file descriptor 3 and typed into the CLI through a
pseudo-terminal, only when the CLI asks for it. The CLI's own output is never
forwarded, because the CLI echoes what it is given (ethstaker-deposit-cli 1.4.0
prints the whole phrase back when a prompt it did not expect receives it).
Any prompt not listed here stops the run.
"""
import os
import pty
import re
import select
import signal
import sys
import termios
import time

ADDRESS_PROMPT = "Repeat your withdrawal address for confirmation."
MNEMONIC_PROMPT = "Please enter your mnemonic separated by spaces"
PAUSE_PROMPT = "Press any key."
CONNECTIVITY = "Internet connectivity detected"
MISMATCH = "does not match the old BLS withdrawal credentials"

# Output stopped mid-line this long: an unknown prompt. Tests shorten it.
UNFINISHED_LINE_SECONDS = float(os.environ.get("ETH2QS_PROMPT_TIMEOUT") or 30)
SILENCE_SECONDS = 600         # no output at all

ANSI = re.compile(r"\x1b(\[[0-9;?]*[ -/]*[@-~]|\][^\x07]*\x07|[@-_])")
CLI_LINE = re.compile(r"^(Error|WARNING|[\w.]*(Error|Exception))\b")


class Stop(Exception):
    pass


def redacted(output, words):
    """The CLI's error and warning lines with every mnemonic word masked."""
    if not all(word.isascii() for word in words):
        return []
    prefixes = {word.lower()[:4] for word in words}

    def mask(match):
        return "***" if match.group(0).lower()[:4] in prefixes else match.group(0)

    lines = [line.strip() for line in re.split(r"[\r\n]+", output)]
    return [re.sub(r"[A-Za-z]+", mask, line) for line in lines if CLI_LINE.match(line)]


def drive(fd, address, words, transcript):
    pending = ""  # output since the last reply
    address_sent = words_sent = False
    paused_at = 0.0
    last_output = time.monotonic()
    while True:
        ready, _, _ = select.select([fd], [], [], 0.2)
        now = time.monotonic()
        if ready:
            try:
                chunk = os.read(fd, 4096)
            except OSError:
                chunk = b""
            if not chunk:
                return words_sent
            text = ANSI.sub("", chunk.decode("utf-8", "replace"))
            pending += text
            transcript.append(text)
            last_output = now
        flat = " ".join(pending.split())
        idle = now - last_output

        if CONNECTIVITY in flat:
            raise Stop("The deposit CLI found an internet connection. Disconnect this machine and run again.")
        if "[y/N]" in flat:
            raise Stop("The deposit CLI asked a yes/no question this helper will not answer for you "
                       "(usually an --out-dir that other users can change, or a symlinked one).")
        if ADDRESS_PROMPT in flat:
            if address_sent:
                raise Stop("The deposit CLI asked for the withdrawal address twice.")
            os.write(fd, address.encode() + b"\n")
            address_sent, pending = True, ""
        elif MNEMONIC_PROMPT in flat and flat.endswith(":"):
            if words_sent:
                raise Stop("The deposit CLI rejected the mnemonic (check the words and their order).")
            os.write(fd, " ".join(words).encode() + b"\n")
            words_sent, pending = True, ""
        elif words_sent and PAUSE_PROMPT in flat and now - paused_at > 3 and idle > 0.5:
            os.write(fd, b"\n")
            paused_at = now
        elif pending.strip() and not pending.endswith("\n") and PAUSE_PROMPT not in flat \
                and idle > UNFINISHED_LINE_SECONDS:
            raise Stop("The deposit CLI is waiting at a prompt this helper does not know.")
        elif idle > SILENCE_SECONDS:
            raise Stop("The deposit CLI stopped responding.")


def interrupted(signum, frame):
    raise KeyboardInterrupt


def main():
    if len(sys.argv) < 3:
        sys.stderr.write(__doc__)
        return 2
    address, command = sys.argv[1], sys.argv[2:]
    with os.fdopen(3, encoding="utf-8") as handle:
        words = handle.read().split()
    if len(words) not in (12, 15, 18, 21, 24):
        sys.stderr.write("The mnemonic must be 12 to 24 words; got %d.\n" % len(words))
        return 1

    for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(signum, interrupted)

    pid, fd = pty.fork()
    if pid == 0:
        try:
            mode = termios.tcgetattr(0)
            mode[3] &= ~termios.ECHO
            termios.tcsetattr(0, termios.TCSANOW, mode)
            os.execvp(command[0], command)
        finally:
            os._exit(127)

    transcript = []
    status, failure, words_sent = None, None, False
    try:
        words_sent = drive(fd, address, words, transcript)
        status = os.waitpid(pid, 0)[1]
    except Stop as stop:
        failure = str(stop)
    except KeyboardInterrupt:
        failure = "Interrupted. Nothing was submitted."
    finally:
        if status is None:
            # The CLI leads its own session, so this also takes its workers.
            try:
                os.killpg(pid, signal.SIGKILL)
                os.waitpid(pid, 0)
            except (ProcessLookupError, ChildProcessError):
                pass
        os.close(fd)

    output = "".join(transcript)
    if failure is None:
        if os.WIFEXITED(status) and os.WEXITSTATUS(status) == 0 and words_sent:
            return 0
        if MISMATCH in " ".join(output.split()):
            failure = ("The mnemonic does not produce these validators' withdrawal credentials: "
                       "wrong mnemonic, or wrong --key-index.")
        else:
            failure = "The deposit CLI failed. Its full output is not shown: it can contain the mnemonic."
    sys.stderr.write(failure + "\n")
    for line in redacted(output, words):
        sys.stderr.write("  deposit CLI: " + line + "\n")
    return 130 if failure.startswith("Interrupted") else 1


if __name__ == "__main__":
    sys.exit(main())
