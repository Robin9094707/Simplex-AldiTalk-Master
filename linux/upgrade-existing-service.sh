#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
unit=alditalk.service
app=/home/juhas/alditalk/simplex_alditalk.py
if [[ "$(id -un)" != juhas || ! -f "$app" ]]; then
  echo "Bitte als juhas auf dem GEEKOM ausfuehren." >&2; exit 1
fi
sudo -v
if [[ "$(systemctl show -p LoadState --value "$unit")" != loaded ]] || ! systemctl show -p ExecStart --value "$unit" | grep -Fq "$app"; then
  echo "Der erwartete Originaldienst wurde nicht gefunden; keine Aenderung." >&2; exit 1
fi
if [[ "$(systemctl show -p User --value "$unit")" != juhas ]]; then
  echo "Dienstbenutzer ist nicht juhas; keine Aenderung." >&2; exit 1
fi
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/watchdog" <<'PY'
#!/usr/bin/python3
import os, subprocess, time, json
from pathlib import Path
UNIT = "alditalk.service"
def prop(key):
    return subprocess.check_output(["/usr/bin/systemctl", "show", "-p", key, "--value", UNIT], text=True, timeout=10).strip()
if prop("ActiveState") != "active":
    raise SystemExit(0)
pid = prop("MainPID")
started = int(prop("ActiveEnterTimestampMonotonic") or "0") / 1e6
if not started or pid == "0":
    raise SystemExit(0)
# Read the account-owned logfile without root privileges.
reader = """
import json
from pathlib import Path
p=Path('/home/juhas/alditalk/alditalk.log')
try:
    with p.open('rb') as f:
        import os
        s=os.fstat(f.fileno())
        f.seek(max(0,s.st_size-8192))
        lines=f.read().decode('utf-8','replace').strip().splitlines()
        print(json.dumps([s.st_mtime,lines[-1] if lines else '']))
except FileNotFoundError:
    print(json.dumps([0,'']))
"""
try:
    mtime, last = json.loads(subprocess.check_output(
        ["/usr/sbin/runuser","-u","juhas","--","/usr/bin/python3","-c",reader],
        text=True, timeout=10))
except (OSError, ValueError, subprocess.SubprocessError) as exc:
    print("Watchdog: Log konnte nicht sicher gelesen werden:", exc)
    raise SystemExit(1)
age = max(0, time.time()-mtime)
runtime = max(0, time.monotonic()-started)
limit = 120 if "Browser wird neu gestartet" in last and mtime else 1200
# A previous invocation's stale log must not shorten the new startup grace.
if age > runtime + 5:
    limit = 1200
if min(age,runtime) >= limit and prop("MainPID") == pid and prop("ActiveState") == "active":
    print(f"Watchdog: {int(age)} Sekunden ohne Logfortschritt; Neustart von {UNIT}.", flush=True)
    subprocess.run(["/usr/bin/systemctl","--no-block","try-restart",UNIT], check=True, timeout=10)
PY
cat > "$tmp/recovery.conf" <<'UNIT'
[Unit]
Wants=network-online.target
After=network-online.target
StartLimitIntervalSec=0
[Service]
Restart=always
RestartSec=30s
RestartSteps=5
RestartMaxDelaySec=10min
KillMode=control-group
TimeoutStopSec=30s
UNIT
cat > "$tmp/watchdog.service" <<'UNIT'
[Unit]
Description=Simplex ALDI TALK log progress watchdog
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/simplex-alditalk-watchdog
TimeoutStartSec=45s
UNIT
cat > "$tmp/watchdog.timer" <<'UNIT'
[Unit]
Description=Check Simplex ALDI TALK log progress every 30 seconds
[Timer]
OnBootSec=60s
OnUnitInactiveSec=30s
AccuracySec=5s
Unit=simplex-alditalk-watchdog.service
[Install]
WantedBy=timers.target
UNIT
/usr/bin/python3 -m py_compile "$tmp/watchdog"
sudo install -d -m 0755 /etc/systemd/system/alditalk.service.d
sudo install -o root -g root -m 0755 "$tmp/watchdog" /usr/local/sbin/simplex-alditalk-watchdog
sudo install -o root -g root -m 0644 "$tmp/recovery.conf" /etc/systemd/system/alditalk.service.d/90-simplex-recovery.conf
sudo install -o root -g root -m 0644 "$tmp/watchdog.service" /etc/systemd/system/simplex-alditalk-watchdog.service
sudo install -o root -g root -m 0644 "$tmp/watchdog.timer" /etc/systemd/system/simplex-alditalk-watchdog.timer
sudo systemctl daemon-reload
sudo systemctl enable alditalk.service
sudo systemctl restart alditalk.service
sudo systemctl enable --now simplex-alditalk-watchdog.timer
systemctl status alditalk.service --no-pager || true
systemctl list-timers simplex-alditalk-watchdog.timer --no-pager
echo "Fertig. Originalskript, ExecStart, Zugangsdaten und Browserprofil bleiben unveraendert."
echo "Live-Log: tail -f /home/juhas/alditalk/alditalk.log"
