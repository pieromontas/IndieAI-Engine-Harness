"""
TCP bridge living in the Unreal Editor Python runtime.

- Listener thread accepts clients and reads length-prefixed JSON requests.
- Requests are queued and executed on the game/editor thread via slate post-tick.
- run_scenario returns deferred responses via a captured write callback.
"""

from __future__ import annotations

import json
import os
import socket
import struct
import threading
import traceback
from collections import deque
from typing import Any

from . import DEFAULT_PORT
from . import handlers

_listener: socket.socket | None = None
_accept_thread: threading.Thread | None = None
_stop = threading.Event()
_queue: deque[tuple[socket.socket, dict[str, Any]]] = deque()
_queue_lock = threading.Lock()
_clients: list[socket.socket] = []
_clients_lock = threading.Lock()
_port = DEFAULT_PORT
_listening = False
_last_error = ""
_last_run_id = ""
_tick_handle = None
_write_locks: dict[int, threading.Lock] = {}


def get_port() -> int:
    return _port


def is_listening() -> bool:
    return _listening


def client_count() -> int:
    with _clients_lock:
        return len(_clients)


def get_last_run_id() -> str:
    return _last_run_id


def set_last_run_id(run_id: str) -> None:
    global _last_run_id
    _last_run_id = run_id or ""


def get_last_error() -> str:
    return _last_error


def _write_response(conn: socket.socket, response: dict[str, Any]) -> None:
    try:
        body = json.dumps(response).encode("utf-8")
        header = struct.pack(">I", len(body))
        lock = _write_locks.setdefault(id(conn), threading.Lock())
        with lock:
            conn.sendall(header + body)
    except Exception:
        pass


def _read_exact(conn: socket.socket, n: int) -> bytes | None:
    buf = bytearray()
    while len(buf) < n:
        try:
            chunk = conn.recv(n - len(buf))
        except Exception:
            return None
        if not chunk:
            return None
        buf.extend(chunk)
    return bytes(buf)


def _client_loop(conn: socket.socket) -> None:
    try:
        while not _stop.is_set():
            header = _read_exact(conn, 4)
            if not header:
                break
            (length,) = struct.unpack(">I", header)
            if length <= 0 or length > 16 * 1024 * 1024:
                break
            body = _read_exact(conn, length)
            if not body:
                break
            try:
                req = json.loads(body.decode("utf-8"))
            except Exception as ex:
                _write_response(
                    conn,
                    {
                        "id": "",
                        "ok": False,
                        "error": f"Invalid JSON: {ex}",
                        "resultJson": "{}",
                    },
                )
                continue
            if not isinstance(req, dict) or not req.get("method"):
                _write_response(
                    conn,
                    {
                        "id": (req or {}).get("id", "") if isinstance(req, dict) else "",
                        "ok": False,
                        "error": "Missing method",
                        "resultJson": "{}",
                    },
                )
                continue
            with _queue_lock:
                _queue.append((conn, req))
    finally:
        with _clients_lock:
            if conn in _clients:
                _clients.remove(conn)
        _write_locks.pop(id(conn), None)
        try:
            conn.close()
        except Exception:
            pass


def _accept_loop() -> None:
    global _last_error
    assert _listener is not None
    while not _stop.is_set():
        try:
            _listener.settimeout(0.5)
            conn, _addr = _listener.accept()
            conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            with _clients_lock:
                _clients.append(conn)
            t = threading.Thread(target=_client_loop, args=(conn,), daemon=True)
            t.start()
        except socket.timeout:
            continue
        except OSError:
            if _stop.is_set():
                break
        except Exception as ex:
            _last_error = str(ex)


def _pump(_dt: float) -> None:
    budget = 8
    while budget > 0:
        budget -= 1
        with _queue_lock:
            if not _queue:
                break
            conn, req = _queue.popleft()

        def complete_deferred(response: dict[str, Any], _c=conn) -> None:
            _write_response(_c, response)

        try:
            response = handlers.dispatch(req, complete_deferred)
        except Exception as ex:
            response = {
                "id": req.get("id", ""),
                "ok": False,
                "error": str(ex),
                "resultJson": "{}",
            }
            traceback.print_exc()

        if response is not None:
            _write_response(conn, response)


def start(port: int | None = None) -> None:
    global _listener, _accept_thread, _port, _listening, _last_error, _tick_handle

    if _listening:
        return

    env = os.environ.get("UNREAL_HARNESS_PORT")
    if port is None:
        port = int(env) if env and env.isdigit() else DEFAULT_PORT
    _port = int(port)
    _stop.clear()

    try:
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        sock.bind(("127.0.0.1", _port))
        sock.listen(8)
        _listener = sock
        _listening = True
        _last_error = ""
        _accept_thread = threading.Thread(target=_accept_loop, name="AIHarness.Accept", daemon=True)
        _accept_thread.start()

        try:
            import unreal  # type: ignore

            if _tick_handle is None:
                _tick_handle = unreal.register_slate_post_tick_callback(_pump)
            unreal.log(f"[AIHarness] Listening on 127.0.0.1:{_port}")
        except Exception:
            # Outside Unreal (fake bridge / unit tests) — still listen, pump manually
            pass
    except Exception as ex:
        _listening = False
        _last_error = str(ex)
        try:
            import unreal  # type: ignore

            unreal.log_warning(f"[AIHarness] Failed to bind port {_port}: {ex}")
        except Exception:
            print(f"[AIHarness] Failed to bind port {_port}: {ex}")


def stop() -> None:
    global _listener, _listening, _tick_handle
    _stop.set()
    _listening = False
    try:
        if _listener is not None:
            _listener.close()
    except Exception:
        pass
    _listener = None
    with _clients_lock:
        for c in list(_clients):
            try:
                c.close()
            except Exception:
                pass
        _clients.clear()
    if _tick_handle is not None:
        try:
            import unreal  # type: ignore

            unreal.unregister_slate_post_tick_callback(_tick_handle)
        except Exception:
            pass
        _tick_handle = None


def restart(port: int | None = None) -> None:
    stop()
    start(port)


def pump_once() -> None:
    """Manual pump for fake-bridge / tests outside Unreal."""
    _pump(0.016)
