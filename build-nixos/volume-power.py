#!/usr/bin/env python3
"""Make the volume keys act like the power key while the screen is locked.

KWin's DPMS input filter intentionally ignores media and volume keys so they
do not wake the screen, and Plasma Mobile's lockscreen does not map volume
keys to the power button.  This daemon grabs the volume-key input devices and
re-emits their events through a virtual uinput keyboard.  While the
kscreenlocker greeter is running, volume key presses are turned into KEY_POWER
taps instead, so KWin and PowerDevil execute their normal power-button action
(turn the screen off while it is on, wake it while it is off, stay locked).
While unlocked, all events are passed through unchanged.
"""

import errno
import fcntl
import os
import select
import signal
import struct
import time

EV_SYN = 0x00
EV_KEY = 0x01
SYN_REPORT = 0

KEY_VOLUMEDOWN = 114
KEY_VOLUMEUP = 115
KEY_POWER = 116
KEY_MAX = 0x2ff
VOLUME_KEYS = (KEY_VOLUMEDOWN, KEY_VOLUMEUP)

# asm-generic ioctl numbers, identical on x86_64 and aarch64.
EVIOCGRAB = 0x40044590
UI_DEV_CREATE = 0x5501
UI_DEV_DESTROY = 0x5502
UI_SET_EVBIT = 0x40045564
UI_SET_KEYBIT = 0x40045565

EVENT_FMT = "llHHi"
EVENT_SIZE = struct.calcsize(EVENT_FMT)
PROXY_NAME = b"capricorn-volume-power"


def log(message):
    print(f"capricorn-volume-power: {message}", flush=True)


def parse_key_caps(caps):
    """Return the key codes set in /sys/.../capabilities/key.

    The kernel prints the bitmap words most-significant word first; the last
    word holds bits 0..63.
    """
    codes = set()
    words = [int(word, 16) for word in caps.split()]
    for index, word in enumerate(reversed(words)):
        while word:
            lowbit = word & -word
            code = index * 64 + lowbit.bit_length() - 1
            if code <= KEY_MAX:
                codes.add(code)
            word ^= lowbit
    return codes


def discover_devices():
    """Find input devices that can emit volume keys."""
    devices = []
    try:
        entries = sorted(os.listdir("/sys/class/input"))
    except OSError as error:
        log(f"cannot list input devices: {error}")
        return devices
    for entry in entries:
        if not entry.startswith("event"):
            continue
        dev_dir = f"/sys/class/input/{entry}/device"
        try:
            with open(os.path.join(dev_dir, "name"), encoding="utf-8", errors="replace") as handle:
                name = handle.read().strip()
            with open(os.path.join(dev_dir, "capabilities", "key"), encoding="ascii") as handle:
                caps = handle.read().strip()
        except OSError:
            continue
        if name == PROXY_NAME.decode():
            continue
        keys = parse_key_caps(caps)
        if keys & set(VOLUME_KEYS):
            devices.append((f"/dev/input/{entry}", name, keys))
    return devices


def session_locked():
    """Return True while the kscreenlocker greeter process is running."""
    try:
        pids = os.listdir("/proc")
    except OSError:
        return False
    for pid in pids:
        if not pid.isdigit():
            continue
        try:
            exe = os.readlink(f"/proc/{pid}/exe")
        except OSError:
            exe = ""
        # On NixOS the greeter is a wrapper, .kscreenlocker_greet-wrapped,
        # that keeps kscreenlocker_greet as argv[0].
        if "kscreenlocker_greet" in exe:
            return True
        try:
            with open(f"/proc/{pid}/cmdline", "rb") as handle:
                args = handle.read().split(b"\0")
        except OSError:
            args = []
        if args:
            name = os.path.basename(args[0].decode("utf-8", "replace"))
            if "kscreenlocker_greet" in name:
                return True
    return False


class UinputKeyboard:
    def __init__(self, keys):
        self.fd = os.open("/dev/uinput", os.O_WRONLY)
        fcntl.ioctl(self.fd, UI_SET_EVBIT, EV_KEY)
        for key in sorted(keys):
            fcntl.ioctl(self.fd, UI_SET_KEYBIT, key)
        # Legacy uinput_user_dev layout: name, input_id, ff_effects_max,
        # absmax, absmin, absfuzz and absflat (64 entries each).
        device = struct.pack("80sHHHHi", PROXY_NAME, 0x06, 0x1, 0x1, 1, 0)
        device += struct.pack("64i", *([0] * 64)) * 4
        os.write(self.fd, device)
        fcntl.ioctl(self.fd, UI_DEV_CREATE)

    def emit(self, ev_type, code, value):
        os.write(self.fd, struct.pack(EVENT_FMT, 0, 0, ev_type, code, value))

    def sync(self):
        self.emit(EV_SYN, SYN_REPORT, 0)

    def tap(self, code):
        self.emit(EV_KEY, code, 1)
        self.sync()
        time.sleep(0.05)
        self.emit(EV_KEY, code, 0)
        self.sync()

    def close(self):
        try:
            fcntl.ioctl(self.fd, UI_DEV_DESTROY)
        except OSError:
            pass
        try:
            os.close(self.fd)
        except OSError:
            pass


def proxy_loop(devices):
    keys = {KEY_POWER}
    for _, _, device_keys in devices:
        keys |= device_keys

    keyboard = UinputKeyboard(keys)
    fds = {}
    try:
        time.sleep(0.2)
        for path, name, _ in devices:
            try:
                fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
                fcntl.ioctl(fd, EVIOCGRAB, 1)
            except OSError as error:
                log(f"cannot grab {path} ({name}): {error}")
                continue
            fds[fd] = name
            log(f"grabbed {path} ({name})")
        if not fds:
            time.sleep(1)
            return

        volume_mode = {}
        while fds and not stopping:
            try:
                readable, _, _ = select.select(list(fds), [], [], 1.0)
            except InterruptedError:
                continue
            for fd in readable:
                try:
                    data = os.read(fd, EVENT_SIZE * 64)
                except BlockingIOError:
                    continue
                except OSError as error:
                    if error.errno in (errno.ENODEV, errno.EIO):
                        log(f"lost input device {fds[fd]}")
                        fds.pop(fd, None)
                        os.close(fd)
                        continue
                    raise
                if not data:
                    log(f"lost input device {fds[fd]}")
                    fds.pop(fd, None)
                    os.close(fd)
                    continue
                for offset in range(0, len(data) - EVENT_SIZE + 1, EVENT_SIZE):
                    _, _, ev_type, code, value = struct.unpack_from(EVENT_FMT, data, offset)
                    if ev_type == EV_SYN:
                        keyboard.emit(EV_SYN, code, value)
                    elif ev_type == EV_KEY:
                        if code in VOLUME_KEYS:
                            if value == 1:
                                if session_locked():
                                    volume_mode[code] = "power"
                                    log(f"volume key {code} while locked: sending KEY_POWER")
                                    keyboard.tap(KEY_POWER)
                                else:
                                    volume_mode[code] = "forward"
                                    keyboard.emit(EV_KEY, code, value)
                            elif value == 2:
                                if volume_mode.get(code) == "forward":
                                    keyboard.emit(EV_KEY, code, value)
                            elif value == 0:
                                if volume_mode.pop(code, "forward") == "forward":
                                    keyboard.emit(EV_KEY, code, value)
                        else:
                            keyboard.emit(EV_KEY, code, value)
    finally:
        for fd in list(fds):
            try:
                fcntl.ioctl(fd, EVIOCGRAB, 0)
            except OSError:
                pass
            try:
                os.close(fd)
            except OSError:
                pass
        keyboard.close()


stopping = False


def request_stop(signum, frame):
    global stopping
    stopping = True


def run():
    while not stopping:
        devices = discover_devices()
        if not devices or not os.path.exists("/dev/uinput"):
            time.sleep(1)
            continue
        try:
            proxy_loop(devices)
        except OSError as error:
            log(f"uinput error: {error}")
            time.sleep(1)


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, request_stop)
    signal.signal(signal.SIGINT, request_stop)
    run()
