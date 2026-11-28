# -*- coding: utf-8 -*-
"""ROG 外设电量读取后端（只读），针对本机三件设备：

  键盘  ROG Strix Scope II 96 RX Wireless  (1B7A, 走 ROG OMNI 接收器)
  鼠标  ROG Keris II Origin                (1C0E, 走 ROG OMNI 接收器)
  耳机  ROG Delta II                       (1AFA, 独立 2.4G 接收器)

协议参考 MyFinder Device Battery 的 asus_omni / asus_azoth / asus_headset
（上游为 seerge/g-helper 与 dvalfrid/rigstats 的公开协议事实）。
只发只读查询：不写配置、灯效、配对、复位或固件。

用法：
  python battery_backend.py            # 输出 JSON
  python battery_backend.py --text     # 输出中文文本
"""

import json
import os
import sys
import time

try:
    import hid
except ImportError:
    hid = None

VID = 0x0B05
OMNI_PID = 0x1ACE
HEADSET_PID = 0x1AFA

READ_TIMEOUT_MS = 140
READ_TRIES = 5            # 接收器常先回一包 02 FF AA，真正的回显在其后

CACHE_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "last.json")

KEYBOARD_NAMES = {
    0x1A85: ("ROG 夜魔", "ROG Azoth"),
    0x1B06: ("ROG 魔导士 RX LP", "ROG Falchion RX Low Profile"),
    0x1AB0: ("ROG 游侠 2 96 无线", "ROG Strix Scope II 96 Wireless"),
    0x1B7A: ("ROG 游侠 2 RX 96 无线", "ROG Strix Scope II 96 RX Wireless"),
}
MOUSE_NAMES = {
    0x1C0E: ("ROG 月刃 2", "ROG Keris II Origin"),
    0x1D4E: ("ROG 月刃 2（KJP）", "ROG Keris II Origin KJPOmni"),
    0x1B1A: ("ROG 月刃 2 Ace", "ROG Keris II Ace"),
    0x1B18: ("ROG 月刃 2 Ace", "ROG Keris II Ace"),
}
HEADSET_NAMES = {0x1AFA: ("ROG 棱镜 2", "ROG Delta II")}


def _path_text(info):
    raw = info.get("path") or b""
    if isinstance(raw, bytes):
        raw = raw.decode("utf-8", "ignore")
    return str(raw)


def _send_read(path, payload, read_len=64):
    """一次写入，然后最多读 9 包，跳过 02/03 FF AA 之类的插队帧，返回匹配回显的那一包。"""
    if isinstance(path, bytes):
        path = path.decode("utf-8", "ignore")
    echo = payload[:3]
    dev = hid.device()
    try:
        dev.open_path(path.encode("utf-8"))
        dev.write(payload)
        for _ in range(READ_TRIES):
            data = dev.read(read_len, READ_TIMEOUT_MS)
            if not data:
                continue
            frame = bytes(data)
            if frame[:3] == echo:
                return frame
    except Exception:
        return None
    finally:
        try:
            dev.close()
        except Exception:
            pass
    return None


def _identity(path):
    """OMNI 接收器已配对产品编号（只读 01 A0）。"""
    reply = _send_read(path, bytes([0x01, 0xA0]).ljust(64, b"\x00"))
    if not reply or len(reply) < 7:
        return []
    pids = []
    pos = 5
    while pos + 1 < min(len(reply), 32):
        pid = reply[pos] | (reply[pos + 1] << 8)
        if pid == 0:
            break
        pids.append(pid)
        pos += 4
    return pids


def _keyboard(path):
    reply = _send_read(path, bytes([0x02, 0x12, 0x01]).ljust(64, b"\x00"))
    if not reply or len(reply) < 12:
        return None
    percent = reply[6] if 1 <= reply[6] <= 100 else None
    if percent is None and 1 <= reply[11] <= 100:
        percent = reply[11]      # Falchion RX LP 的偏移
    if percent is None:
        return None
    return percent, reply[9] == 1


def _retry(fn, path, rounds=2, delay=0.2):
    """设备刚唤醒或接收器忙时会漏一两次，短暂重试即可。"""
    for i in range(rounds):
        value = fn(path)
        if value:
            return value
        if i + 1 < rounds:
            time.sleep(delay)
    return None


def _mouse(path):
    reply = _send_read(path, bytes([0x03, 0x12, 0x07]).ljust(64, b"\x00"))
    if not reply or len(reply) < 11:
        return None
    if not 1 <= reply[5] <= 100:
        return None
    return reply[5], reply[10] > 0


def _headset(path):
    battery = _send_read(path, bytes([0xCC, 0x12, 0x07, 0, 0]).ljust(64, b"\x00"))
    if not battery or len(battery) < 7 or not 1 <= battery[6] <= 100:
        return None
    charging = None
    chg = _send_read(path, bytes([0xCC, 0x12, 0x08, 0, 0]).ljust(64, b"\x00"))
    if chg and len(chg) >= 6 and chg[5] in (0, 1):
        charging = chg[5] == 1
    return battery[6], charging


def _load_cache():
    try:
        with open(CACHE_PATH, "r", encoding="utf-8") as fp:
            return json.load(fp)
    except Exception:
        return {}


def _save_cache(cache):
    try:
        with open(CACHE_PATH, "w", encoding="utf-8") as fp:
            json.dump(cache, fp, ensure_ascii=False, indent=2)
    except Exception:
        pass


def collect():
    result = {"generated": time.strftime("%Y-%m-%d %H:%M:%S"), "devices": [], "errors": []}
    if hid is None:
        result["errors"].append("hidapi 不可用")
        return result

    cache = _load_cache()
    entries = hid.enumerate(VID)
    receivers, headset_route = {}, None
    for info in entries:
        pid = info.get("product_id")
        up = info.get("usage_page", 0)
        if pid == OMNI_PID:
            key = info.get("serial_number") or _path_text(info).split("#")[1]
            receivers.setdefault(key, {})[up] = info["path"]
        elif pid == HEADSET_PID and up == 0xFF00:
            headset_route = info["path"]

    found = {"keyboard": None, "mouse": None, "headset": None}

    # ---------- 键盘 / 鼠标：两个 OMNI 接收器各承载一个 ----------
    for serial, routes in receivers.items():
        pids = _identity(routes[0xFF02]) if routes.get(0xFF02) else []
        if routes.get(0xFF00):
            reading = _retry(_keyboard, routes[0xFF00])
            if reading:
                pid = next((p for p in pids if p in KEYBOARD_NAMES), pids[0] if pids else 0)
                name, model = KEYBOARD_NAMES.get(pid, ("ROG 无线键盘", "ROG wireless keyboard"))
                found["keyboard"] = {
                    "kind": "keyboard", "name": name, "model": model,
                    "pid": "0x%04X" % pid if pid else "", "transport": "2.4G OMNI 接收器",
                    "serial": serial, "percent": reading[0], "charging": reading[1],
                    "charging_known": True,
                }
        if routes.get(0xFF01):
            reading = _retry(_mouse, routes[0xFF01])
            if reading:
                pid = next((p for p in pids if p in MOUSE_NAMES), pids[0] if pids else 0)
                name, model = MOUSE_NAMES.get(pid, ("ROG 无线鼠标", "ROG wireless mouse"))
                found["mouse"] = {
                    "kind": "mouse", "name": name, "model": model,
                    "pid": "0x%04X" % pid if pid else "", "transport": "2.4G OMNI 接收器",
                    "serial": serial, "percent": reading[0], "charging": reading[1],
                    "charging_known": True,
                }

    # ---------- 耳机 ----------
    if headset_route:
        reading = _retry(_headset, headset_route)
        if reading:
            name, model = HEADSET_NAMES[HEADSET_PID]
            found["headset"] = {
                "kind": "headset", "name": name, "model": model,
                "pid": "0x%04X" % HEADSET_PID, "transport": "2.4G 接收器",
                "serial": "", "percent": reading[0], "charging": reading[1],
                "charging_known": reading[1] is not None,
            }

    defaults = {
        "keyboard": ("ROG 游侠 2 RX 96 无线", "ROG Strix Scope II 96 RX Wireless", "2.4G OMNI 接收器"),
        "mouse": ("ROG 月刃 2", "ROG Keris II Origin", "2.4G OMNI 接收器"),
        "headset": ("ROG 棱镜 2", "ROG Delta II", "2.4G 接收器"),
    }

    for kind in ("keyboard", "mouse", "headset"):
        dev = found[kind]
        if dev:
            cache[kind] = {
                "percent": dev["percent"], "charging": dev["charging"],
                "pid": dev["pid"], "ts": result["generated"],
            }
            dev.update({"present": True, "stale": False, "cached_at": result["generated"]})
        else:
            name, model, transport = defaults[kind]
            cached = cache.get(kind)
            if cached:
                dev = {
                    "kind": kind, "name": name, "model": model,
                    "pid": cached.get("pid", ""), "transport": transport, "serial": "",
                    "percent": cached.get("percent"), "charging": cached.get("charging"),
                    "charging_known": cached.get("charging") is not None,
                    "present": True, "stale": True, "cached_at": cached.get("ts", ""),
                }
            else:
                dev = {
                    "kind": kind, "name": name, "model": model, "pid": "",
                    "transport": transport, "serial": "", "percent": None,
                    "charging": None, "charging_known": False,
                    "present": False, "stale": False, "cached_at": "",
                }
            result["errors"].append("%s 无回复" % kind)
        result["devices"].append(dev)

    _save_cache(cache)
    return result


def render_text(data):
    lines = ["ROG 外设电量  " + data["generated"]]
    for dev in data["devices"]:
        if not dev["present"] or dev["percent"] is None:
            lines.append("  %-8s %-26s 未连接 / 休眠" % (dev["kind"], dev["name"]))
            continue
        state = "充电中" if dev["charging"] else ("放电中" if dev["charging"] is not None else "充电未知")
        tag = ("  缓存(%s)" % dev["cached_at"]) if dev["stale"] else ""
        lines.append("  %-8s %-26s %3d%%  %s  %s%s" % (
            dev["kind"], dev["name"], dev["percent"], state, dev["pid"], tag))
    return "\n".join(lines)


if __name__ == "__main__":
    data = collect()
    try:
        snap = os.path.join(os.path.dirname(os.path.abspath(__file__)), "snapshot.json")
        with open(snap, "w", encoding="utf-8") as fh:
            json.dump(data, fh, ensure_ascii=False)
    except Exception:
        pass
    if "--text" in sys.argv:
        print(render_text(data))
    else:
        print(json.dumps(data, ensure_ascii=False))
