#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
DIR=/home/juhas/alditalk
APP="$DIR/simplex_alditalk.py"
UNIT=simplex-alditalk.service
if [[ "$(id -un)" != juhas || ! -f "$APP" ]]; then
  echo "Bitte als juhas auf dem Debian-Geraet mit $APP ausfuehren." >&2
  exit 1
fi
cd "$DIR"
sudo -v
# Do not create a second booking worker alongside another system service.
other="$(systemctl list-unit-files --type=service --no-legend --no-pager | awk 'tolower($1) ~ /aldi/ && $1 != "simplex-alditalk.service" {print $1}')"
if [[ -n "$other" ]]; then
  printf 'Vorhandener anderer ALDI-Dienst (bitte zuerst pruefen):\n%s\n' "$other" >&2
  exit 1
fi
if systemctl cat "$UNIT" >/dev/null 2>&1; then
  # Only replace a service created by this installer. Do not lose existing environment settings.
  if ! systemctl cat "$UNIT" | grep -q '^# Simplex ALDI recovery installer'; then
    echo "Vorhandener eigener Dienst $UNIT wird nicht ungeprueft ueberschrieben." >&2
    exit 1
  fi
  sudo systemctl stop "$UNIT"
fi
# Find the existing Python environment, without downloading or replacing dependencies.
PY=""
for p in "$DIR/.venv/bin/python" "$DIR/venv/bin/python" "$DIR/.venv/bin/python3" "$DIR/venv/bin/python3" "$(command -v python3)"; do
  if [[ -x "$p" ]] && "$p" -c 'import playwright.sync_api' >/dev/null 2>&1; then PY="$p"; break; fi
done
if [[ -z "$PY" ]]; then
  echo "Keine vorhandene Python-Umgebung mit Playwright gefunden; Originaldatei bleibt unveraendert." >&2
  exit 1
fi
# Stop only an existing same-user Python worker executing this exact file.
"$PY" - "$APP" <<'PYCODE'
import os, signal, sys, time
from pathlib import Path
app = Path(sys.argv[1]).resolve()
def workers():
    out = []
    for p in Path('/proc').iterdir():
        if not p.name.isdigit() or int(p.name) == os.getpid():
            continue
        try:
            if p.stat().st_uid != os.getuid():
                continue
            args = (p/'cmdline').read_bytes().split(b'\0')
            if not args or b'python' not in args[0].lower():
                continue
            cwd = (p/'cwd').resolve()
            if any((cwd / os.fsdecode(a)).resolve() == app for a in args[1:] if a and not a.startswith(b'-')):
                out.append(int(p.name))
        except (OSError, ValueError):
            continue
    return out
for pid in workers():
    try: os.kill(pid, signal.SIGTERM)
    except ProcessLookupError: pass
for _ in range(30):
    if not workers(): break
    time.sleep(1)
else:
    sys.exit('Alter ALDI-Prozess laeuft noch; Installation abgebrochen, um Doppelbuchungen zu vermeiden.')
PYCODE
# Keep the original account settings, browser profile and booking logic.
# The old browser-restart path is changed only if it is an unambiguous standalone log call.
"$PY" - "$APP" <<'PYCODE'
import ast, io, os, shutil, sys, tempfile, time, tokenize
from pathlib import Path
p = Path(sys.argv[1])
raw = p.read_bytes()
encoding, _ = tokenize.detect_encoding(io.BytesIO(raw).readline)
src = raw.decode(encoding)
tree = ast.parse(src)
lines = src.splitlines(keepends=True)
marker = "raise SystemExit(75)  # simplex-recovery"
if marker in src:
    print("Neustart-Patch bereits vorhanden.")
else:
    hits = []
    for node in ast.walk(tree):
        if not isinstance(node, ast.Expr) or not isinstance(node.value, ast.Call):
            continue
        if not any(isinstance(a, ast.Constant) and isinstance(a.value, str) and "Browser wird neu gestartet" in a.value for a in node.value.args):
            continue
        line = lines[node.lineno-1]
        indent = line[:len(line)-len(line.lstrip())]
        if len(indent) == node.col_offset and indent and node.end_lineno == node.lineno:
            hits.append((node.end_lineno, indent))
    if len(hits) == 1:
        pos, indent = hits[0]
        lines.insert(pos, indent + marker + "\n")
        updated = ''.join(lines)
        compile(updated, str(p), 'exec')
        backup = p.with_name(p.name + '.bak-' + time.strftime('%Y%m%d-%H%M%S'))
        shutil.copy2(p, backup)
        fd, tmp = tempfile.mkstemp(dir=p.parent)
        with os.fdopen(fd, 'wb') as f: f.write(updated.encode(encoding))
        os.chmod(tmp, p.stat().st_mode & 0o777)
        os.replace(tmp, p)
        print("Browser-Neustart-Patch angewendet; Sicherung:", backup)
    else:
        print("Kein eindeutig passender Neustart-Aufruf; Original bleibt unveraendert, Watchdog uebernimmt.")
PYCODE
cat > "$DIR/simplex_recovery.py.tmp" <<'PYCODE'
#!/usr/bin/env python3
"""Supervisor for the existing ALDI TALK worker; systemd owns its process group."""
import os
import subprocess
import sys
import time
from pathlib import Path

root = Path(__file__).resolve().parent
log = root / 'alditalk.log'
app = root / 'simplex_alditalk.py'

def signature():
    try:
        s = log.stat()
        return s.st_ino, s.st_size, s.st_mtime_ns
    except OSError:
        return None

def last_line():
    try:
        with log.open('rb') as f:
            f.seek(max(0, log.stat().st_size-8192))
            return f.read().decode('utf-8', errors='replace').strip().splitlines()[-1]
    except (OSError, IndexError):
        return ''

# Capture before launching to avoid mistaking an old log entry for new activity.
previous = signature()
last_progress = time.monotonic()
restarting = False
child = subprocess.Popen([sys.executable, '-u', str(app)], cwd=root, stdin=subprocess.DEVNULL)
print('Recovery aktiv: Log-Watchdog 20 Minuten; Browser-Neustart 120 Sekunden.', flush=True)
while True:
    status = child.poll()
    if status is not None:
        print(f'ALDI-Prozess beendet (Exit {status}); systemd startet neu.', flush=True)
        sys.exit(75)
    now = time.monotonic()
    current = signature()
    if current is not None and current != previous:
        last_progress = now
        previous = current
        restarting = 'Browser wird neu gestartet' in last_line()
    limit = 120 if restarting else 1200
    if now - last_progress >= limit:
        print(f'Watchdog: seit {limit} Sekunden kein neuer Logeintrag; Neustart.', flush=True)
        # systemd stops the whole cgroup, including Playwright and Chromium.
        sys.exit(75)
    time.sleep(5)
PYCODE
"$PY" -m py_compile "$DIR/simplex_recovery.py.tmp" "$APP"
mv -f "$DIR/simplex_recovery.py.tmp" "$DIR/simplex_recovery.py"
chmod 600 "$DIR/simplex_recovery.py"
tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
cat > "$tmp" <<UNITFILE
# Simplex ALDI recovery installer
[Unit]
Description=Simplex ALDI TALK automatic recovery
Wants=network-online.target
After=network-online.target
StartLimitIntervalSec=0

[Service]
Type=simple
User=juhas
WorkingDirectory=$DIR
ExecStart=$PY -u $DIR/simplex_recovery.py
Restart=always
RestartSec=30s
RestartSteps=5
RestartMaxDelaySec=10min
KillMode=control-group
TimeoutStopSec=30s
StandardInput=null
StandardOutput=journal
StandardError=journal
UMask=0077

[Install]
WantedBy=multi-user.target
UNITFILE
sudo install -o root -g root -m 0644 "$tmp" "/etc/systemd/system/$UNIT"
sudo systemctl daemon-reload
sudo systemctl enable --now "$UNIT"
systemctl status "$UNIT" --no-pager || true
printf '\nLive-Log: journalctl -u %s -f\nPortal-Log: tail -f %s/alditalk.log\n' "$UNIT" "$DIR"
printf 'Hinweis: Falls eine erneute interaktive Anmeldung/SMS notwendig ist, muss diese manuell erfolgen.\n'
