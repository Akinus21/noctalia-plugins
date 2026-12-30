import os, sys
# The system-bus address is set explicitly: this interpreter
# may be Homebrew's, whose GLib defaults the system bus path
# to its own prefix and fails to connect (found on device
# Dec 29, 2026). /usr/bin/python3 is what the service runs.
os.environ.setdefault("DBUS_SYSTEM_BUS_ADDRESS",
                      "unix:path=/run/dbus/system_bus_socket")
import gi
gi.require_version("Gio", "2.0")
from gi.repository import Gio, GLib

NM = "org.freedesktop.NetworkManager"
NM_PATH = "/org/freedesktop/NetworkManager"
bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)

def call(name, path, iface, method, params=None, timeout=15000):
    return bus.call_sync(name, path, iface, method, params, None,
                         Gio.DBusCallFlags.NONE, timeout, None)

def getall(name, path, iface):
    v = call(name, path, "org.freedesktop.DBus.Properties", "GetAll",
             GLib.Variant("(s)", (iface,)))
    return v.unpack()[0]

def clean(s):
    return str(s).replace("\t", " ").replace("\n", " ").strip()

def errmsg(e):
    # GLib.Error strings arrive as "g-io-error-quark:
    # GDBus.Error:org.bluez.Error.Failed: br-connection-page-
    # timeout (36)"; keep the part a human can act on.
    msg = str(e)
    if "GDBus.Error:" in msg:
        msg = msg.split("GDBus.Error:", 1)[1].strip()
    return clean(msg)

def wifi_devices():
    out = []
    devs = call(NM, NM_PATH, NM, "GetDevices").unpack()[0]
    for dp in devs:
        try:
            dprops = getall(NM, dp, "org.freedesktop.NetworkManager.Device")
        except Exception:
            continue
        if dprops.get("DeviceType") == 2:
            out.append(dp)
    return out

def saved_wifi():
    # ssid -> connection path
    out = {}
    try:
        conns = call(NM, NM_PATH + "/Settings",
                     "org.freedesktop.NetworkManager.Settings",
                     "ListConnections").unpack()[0]
    except Exception:
        return out
    for cp in conns:
        try:
            st = call(NM, cp, "org.freedesktop.NetworkManager.Settings.Connection",
                      "GetSettings").unpack()[0]
        except Exception:
            continue
        w = st.get("802-11-wireless")
        if w and "ssid" in w:
            out[bytes(w["ssid"]).decode("utf-8", "replace")] = cp
    return out

def scan_aps():
    # ssid -> [signal, security, active, ap_path, dev_path]
    best = {}
    for dp in wifi_devices():
        wprops = getall(NM, dp, "org.freedesktop.NetworkManager.Device.Wireless")
        active_ap = wprops.get("ActiveAccessPoint")
        for app in wprops.get("AccessPoints", []):
            ap = getall(NM, app, "org.freedesktop.NetworkManager.AccessPoint")
            ssid = bytes(ap.get("Ssid", b"")).decode("utf-8", "replace")
            if not ssid:
                continue
            sig = int(ap.get("Strength", 0))
            flags = int(ap.get("Flags", 0))
            wpa = int(ap.get("WpaFlags", 0))
            rsn = int(ap.get("RsnFlags", 0))
            sec = "WPA" if (wpa or rsn) else ("WEP" if (flags & 1) else "Open")
            act = 1 if app == active_ap else 0
            cur = best.get(ssid)
            if cur is None:
                best[ssid] = [sig, sec, act, app, dp]
            else:
                if sig > cur[0]:
                    cur[0] = sig
                    cur[1] = sec
                    cur[3] = app
                    cur[4] = dp
                if act:
                    cur[2] = 1
    return best

def bluez_objects():
    om = Gio.DBusObjectManagerClient.new_for_bus_sync(
        Gio.BusType.SYSTEM, Gio.DBusObjectManagerClientFlags.NONE,
        "org.bluez", "/", None, None, None)
    return om.get_objects()

def poll():
    try:
        nmprops = getall(NM, NM_PATH, NM)
        print("wifion\t" + ("1" if nmprops.get("WirelessEnabled") else "0"))
        known = saved_wifi()
        best = scan_aps()
        rows = sorted(best.items(), key=lambda kv: (-kv[1][2], -kv[1][0]))
        for ssid, (sig, sec, act, _ap, _dp) in rows:
            print("net\t%s\t%d\t%s\t%d\t%d" % (
                clean(ssid), sig, sec, act, 1 if ssid in known else 0))
    except Exception as e:
        print("err\tWi-Fi: " + errmsg(e))
    try:
        devs = []
        for obj in bluez_objects():
            ad = obj.get_interface("org.bluez.Adapter1")
            if ad is not None:
                v = ad.get_cached_property("Powered")
                print("bton\t" + ("1" if (v is not None and v.unpack()) else "0"))
            dv = obj.get_interface("org.bluez.Device1")
            if dv is not None:
                def gp(n, d=None):
                    v = dv.get_cached_property(n)
                    return v.unpack() if v is not None else d
                devs.append((gp("Address", ""), gp("Name") or gp("Alias")
                             or gp("Address", ""), 1 if gp("Connected") else 0,
                             1 if gp("Paired") else 0))
        devs.sort(key=lambda d: (-d[2], -d[3], str(d[1]).lower()))
        for addr, name, conn, pair in devs:
            print("dev\t%s\t%s\t%d\t%d" % (addr, clean(name), conn, pair))
    except Exception as e:
        print("err\tBluetooth: " + errmsg(e))

def wifi_connect(ssid):
    known = saved_wifi()
    best = scan_aps()
    ent = best.get(ssid)
    if ent is None:
        print("err\t%s is not in range" % clean(ssid))
        return
    _sig, sec, _act, app, dp = ent
    if ssid in known:
        call(NM, NM_PATH, NM, "ActivateConnection",
             GLib.Variant("(ooo)", (known[ssid], dp, app)), timeout=30000)
        print("ok\tConnecting to %s" % clean(ssid))
    elif sec == "Open":
        settings = {
            "connection": {
                "id": GLib.Variant("s", ssid),
                "type": GLib.Variant("s", "802-11-wireless"),
                "autoconnect": GLib.Variant("b", True),
            },
            "802-11-wireless": {
                "ssid": GLib.Variant("ay", ssid.encode()),
                "mode": GLib.Variant("s", "infrastructure"),
            },
            "ipv4": {"method": GLib.Variant("s", "auto")},
            "ipv6": {"method": GLib.Variant("s", "auto")},
        }
        call(NM, NM_PATH, NM, "AddAndActivateConnection",
             GLib.Variant("(a{sa{sv}}oo)", (settings, dp, app)), timeout=30000)
        print("ok\tConnecting to %s" % clean(ssid))
    else:
        print("err\tNo saved connection for %s. A secured network needs its "
              "password saved first (desktop or Noctalia control centre); "
              "this picker connects saved networks." % clean(ssid))

def wifi_disconnect():
    nmprops = getall(NM, NM_PATH, NM)
    done = False
    for acp in nmprops.get("ActiveConnections", []):
        aprops = getall(NM, acp, "org.freedesktop.NetworkManager.Connection.Active")
        if aprops.get("Type") == "802-11-wireless":
            call(NM, NM_PATH, NM, "DeactivateConnection",
                 GLib.Variant("(o)", (acp,)))
            done = True
    print("ok\tWi-Fi disconnected" if done else "err\tWi-Fi is not connected")

def bt_action(mode, addr):
    target = None
    for obj in bluez_objects():
        dv = obj.get_interface("org.bluez.Device1")
        if dv is None:
            continue
        v = dv.get_cached_property("Address")
        if v is not None and v.unpack().lower() == addr.lower():
            target = obj.get_object_path()
            break
    if target is None:
        print("err\tDevice %s not found" % clean(addr))
        return
    method = {"bt-connect": "Connect", "bt-disconnect": "Disconnect",
              "bt-pair": "Pair"}[mode]
    timeout = 60000 if method in ("Connect", "Pair") else 15000
    try:
        call("org.bluez", target, "org.bluez.Device1", method, None,
             timeout=timeout)
        print("ok\t%s %s" % (method, clean(addr)))
    except Exception as e:
        print("err\t%s failed: %s" % (method, errmsg(e)))

mode = sys.argv[1] if len(sys.argv) > 1 else "poll"
arg = sys.argv[2] if len(sys.argv) > 2 else ""
try:
    if mode == "poll":
        poll()
    elif mode == "wifi-connect":
        wifi_connect(arg)
    elif mode == "wifi-disconnect":
        wifi_disconnect()
    elif mode in ("bt-connect", "bt-disconnect", "bt-pair"):
        bt_action(mode, arg)
    else:
        print("err\tunknown mode " + clean(mode))
except Exception as e:
    print("err\t" + errmsg(e))
