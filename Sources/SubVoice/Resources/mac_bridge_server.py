#!/usr/bin/env python3
"""
SubVoice Lightweight Mac Bridge Daemon (zero external dependencies, stdlib only).
Runs in the background via LaunchAgent (~10-15 MB RAM, 0% CPU idle) so the iOS app
can check status and start/stop local LLM servers (LM Studio / Ollama) or local TTS
without keeping the full SubVoice.app GUI open.
"""
import json
import os
import shutil
import socket
import subprocess
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOST = os.environ.get("SUBVOICE_BRIDGE_HOST", "0.0.0.0")
PORT = int(os.environ.get("SUBVOICE_BRIDGE_PORT", "18945"))
BRIDGE_TOKEN = os.environ.get("SUBVOICE_BRIDGE_TOKEN", "").strip()
SILERO_PORT = int(os.environ.get("SUBVOICE_SILERO_PORT", "18942"))

EXTRA_PATHS = [
    os.path.expanduser("~/.lmstudio/bin"),
    "/opt/homebrew/bin",
    "/usr/local/bin",
    "/usr/bin",
    "/bin",
]


def build_env():
    env = os.environ.copy()
    current_path = env.get("PATH", "")
    parts = [p for p in EXTRA_PATHS if os.path.isdir(p)] + ([current_path] if current_path else [])
    env["PATH"] = ":".join(parts)
    return env


def find_bin(name: str):
    env = build_env()
    found = shutil.which(name, path=env["PATH"])
    if found:
        return found
    for p in EXTRA_PATHS:
        candidate = os.path.join(p, name)
        if os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    return None


def is_port_open(port: int, host: str = "127.0.0.1", timeout: float = 0.25) -> bool:
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except OSError:
        return False


def get_lan_ip() -> str:
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        ip = s.getsockname()[0]
        s.close()
        return ip
    except OSError:
        return "127.0.0.1"


def run_cmd(args: list, timeout: float = 20.0):
    try:
        proc = subprocess.run(
            args,
            env=build_env(),
            capture_output=True,
            text=True,
            timeout=timeout,
        )
        return proc.returncode == 0, (proc.stdout + proc.stderr).strip()
    except subprocess.TimeoutExpired:
        return False, "Команда превысила таймаут"
    except Exception as e:
        return False, str(e)


def status_payload() -> dict:
    return {
        "status": "ok",
        "version": 1,
        "hostname": socket.gethostname(),
        "ip": get_lan_ip(),
        "port": PORT,
        "lms_available": find_bin("lms") is not None,
        "lms_running": is_port_open(1234),
        "ollama_available": find_bin("ollama") is not None,
        "ollama_running": is_port_open(11434),
        "tts_running": is_port_open(SILERO_PORT),
    }


def start_llm(engine: str, model: str = "") -> tuple[bool, str]:
    engine = (engine or "auto").lower()
    if engine == "auto":
        engine = "lmstudio" if find_bin("lms") else "ollama"

    if engine == "ollama":
        ollama = find_bin("ollama")
        if not ollama:
            return False, "Ollama не найдена на Mac"
        if not is_port_open(11434):
            env = build_env()
            env["OLLAMA_HOST"] = "0.0.0.0:11434"
            subprocess.Popen(
                [ollama, "serve"],
                env=env,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
            for _ in range(15):
                if is_port_open(11434):
                    break
                time.sleep(0.2)
        if not is_port_open(11434):
            return False, "Не удалось запустить Ollama (порт 11434 закрыт)"
        return True, "Ollama запущена и доступна по сети (:11434)"

    lms = find_bin("lms")
    if not lms:
        return False, "CLI LM Studio (lms) не найден (~/.lmstudio/bin/lms)"

    if not is_port_open(1234):
        ok, out = run_cmd([lms, "server", "start", "--cors"], timeout=20.0)
        if not ok:
            ok, out = run_cmd([lms, "server", "start"], timeout=20.0)
        if not ok and not is_port_open(1234):
            return False, f"Ошибка запуска LM Studio: {out or 'неизвестная ошибка'}"

    if model:
        run_cmd([lms, "load", model], timeout=45.0)

    if is_port_open(1234):
        return True, "LM Studio сервер запущен (:1234)"
    return False, "LM Studio не открыл порт 1234"


def stop_llm(engine: str) -> tuple[bool, str]:
    engine = (engine or "auto").lower()
    if engine == "auto":
        if is_port_open(1234) or find_bin("lms"):
            engine = "lmstudio"
        else:
            engine = "ollama"

    if engine == "ollama":
        ok, out = run_cmd(["pkill", "-f", "ollama serve"], timeout=8.0)
        time.sleep(0.3)
        if not is_port_open(11434):
            return True, "Ollama остановлена"
        return ok, out or "Не удалось остановить Ollama"

    lms = find_bin("lms")
    if not lms:
        return False, "CLI LM Studio (lms) не найден"
    ok, out = run_cmd([lms, "server", "stop"], timeout=15.0)
    time.sleep(0.3)
    if not is_port_open(1234):
        return True, "LM Studio сервер остановлен"
    return ok, out or "Не удалось остановить LM Studio"


class BridgeHandler(BaseHTTPRequestHandler):
    def log_message(self, format, *args):
        return

    def _authorized(self) -> bool:
        if not BRIDGE_TOKEN:
            return True
        provided = (self.headers.get("X-SubVoice-Token") or "").strip()
        return provided == BRIDGE_TOKEN

    def _send_json(self, code: int, payload: dict):
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _read_json(self) -> dict:
        length = int(self.headers.get("Content-Length", "0") or 0)
        if length <= 0:
            return {}
        try:
            return json.loads(self.rfile.read(length).decode("utf-8"))
        except Exception:
            return {}

    def do_GET(self):
        if self.path == "/health" or self.path == "/status":
            if not self._authorized():
                self._send_json(401, {"status": "error", "message": "Неверный токен Mac Bridge"})
                return
            self._send_json(200, status_payload())
            return
        self._send_json(404, {"status": "error", "message": "Not found"})

    def do_POST(self):
        if not self._authorized():
            self._send_json(401, {"status": "error", "message": "Неверный токен Mac Bridge"})
            return

        body = self._read_json()
        engine = str(body.get("engine", "auto"))
        model = str(body.get("model", "")).strip()

        if self.path == "/llm/start":
            ok, msg = start_llm(engine, model)
            res = status_payload()
            res["ok"] = ok
            res["message"] = msg
            self._send_json(200 if ok else 500, res)
            return

        if self.path == "/llm/stop":
            ok, msg = stop_llm(engine)
            res = status_payload()
            res["ok"] = ok
            res["message"] = msg
            self._send_json(200 if ok else 500, res)
            return

        self._send_json(404, {"status": "error", "message": "Not found"})


def main():
    server = ThreadingHTTPServer((HOST, PORT), BridgeHandler)
    print(f"SubVoice Mac Bridge listening on http://{HOST}:{PORT} (LAN IP: {get_lan_ip()})", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
