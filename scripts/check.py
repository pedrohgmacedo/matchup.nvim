#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.14"
# dependencies = []
# ///
"""Run emmylua_ls diagnostics headlessly over Lua files or a Neovim plugin repo."""

import argparse
import json
import os
import select
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT_MARKERS = (".emmyrc.json", ".luarc.json", ".luarc.jsonc", ".git")
IGNORE_DIRS = {".git", ".hg", ".svn", ".venv", "node_modules", "target", "build", "junk-drawer"}
SEVERITY_MAP = {1: "error", 2: "warn", 3: "info", 4: "hint"}
SEVERITY_NUM = {v: k for k, v in SEVERITY_MAP.items()}


def detect_root(start: Path) -> Path:
    cur = start.resolve()
    if cur.is_file():
        cur = cur.parent
    for parent in (cur, *cur.parents):
        if any((parent / m).exists() for m in ROOT_MARKERS):
            return parent
    return cur


def detect_vimruntime(nvim_bin: str) -> str | None:
    if env_rt := os.environ.get("VIMRUNTIME"):
        if Path(env_rt).is_dir():
            return env_rt
    if not shutil.which(nvim_bin):
        return None
    res = subprocess.run(
        [nvim_bin, "--headless", "--clean", "-u", "NONE", "--cmd", "lua io.write(vim.env.VIMRUNTIME or '')", "+qa"],
        capture_output=True,
        text=True,
        timeout=5,
    )
    rt = res.stdout.strip()
    return rt if rt and Path(rt).is_dir() else None


def detect_pack_opt_libs(nvim_bin: str, exclude_root: Path) -> list[str]:
    if not shutil.which(nvim_bin):
        return []
    res = subprocess.run(
        [nvim_bin, "--headless", "--clean", "-u", "NONE", "--cmd", "lua io.write(vim.fn.stdpath('data'))", "+qa"],
        capture_output=True,
        text=True,
        timeout=5,
    )
    data_dir = res.stdout.strip()
    opt_dir = Path(data_dir) / "site" / "pack" / "core" / "opt"
    if not opt_dir.is_dir():
        return []
    exclude_name = exclude_root.resolve().name
    libs: list[str] = []
    for child in sorted(opt_dir.iterdir()):
        if not child.is_dir():
            continue
        if child.resolve() == exclude_root.resolve() or child.name == exclude_name:
            continue
        libs.append(str(child))
    return libs


def collect_lua_files(root: Path, targets: list[str]) -> list[Path]:
    raw_paths = [Path(t).resolve() for t in targets] if targets else [root]

    seen: set[Path] = set()
    files: list[Path] = []
    for p in raw_paths:
        if p.is_file():
            if p not in seen:
                seen.add(p)
                files.append(p)
        elif p.is_dir():
            for dirpath, dirnames, filenames in os.walk(p):
                dirnames[:] = sorted(d for d in dirnames if d not in IGNORE_DIRS)
                for fn in sorted(filenames):
                    if fn.endswith(".lua"):
                        fp = (Path(dirpath) / fn).resolve()
                        if fp not in seen:
                            seen.add(fp)
                            files.append(fp)
        else:
            print(f"error: path not found: {p}", file=sys.stderr)
            sys.exit(2)
    return files


class EmmyClient:
    def __init__(self, emmy_bin: str, root: Path, settings: dict) -> None:
        self.root = root
        self.settings = settings
        self.active_progress: set[str | int] = set()
        self.saw_progress = False
        self.last_progress_end = 0.0
        self.proc = subprocess.Popen(
            [emmy_bin, "--editor", "neovim"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
        )

    def send(self, msg: dict) -> None:
        body = json.dumps(msg).encode("utf-8")
        header = f"Content-Length: {len(body)}\r\n\r\n".encode("ascii")
        assert self.proc.stdin is not None
        self.proc.stdin.write(header + body)
        self.proc.stdin.flush()

    def recv(self) -> dict | None:
        assert self.proc.stdout is not None
        headers: dict[str, str] = {}
        while True:
            line = self.proc.stdout.readline()
            if not line:
                return None
            if line in (b"\r\n", b"\n"):
                break
            if b":" in line:
                k, v = line.decode("ascii").split(":", 1)
                headers[k.strip().lower()] = v.strip()
        length = int(headers.get("content-length", "0"))
        if length <= 0:
            return None
        data = self.proc.stdout.read(length)
        return json.loads(data.decode("utf-8"))

    def handle_server_msg(self, msg: dict) -> None:
        method = msg.get("method")
        if method == "workspace/configuration" and "id" in msg:
            items = msg.get("params", {}).get("items", [])
            res = []
            for it in items:
                sec = it.get("section", "")
                if sec == "emmylua":
                    res.append(self.settings)
                elif sec in ("Lua", ""):
                    res.append({})
                else:
                    res.append(None)
            self.send({"jsonrpc": "2.0", "id": msg["id"], "result": res})
        elif method in ("client/registerCapability", "window/workDoneProgress/create") and "id" in msg:
            self.send({"jsonrpc": "2.0", "id": msg["id"], "result": None})
        elif method == "$/progress":
            params = msg.get("params", {})
            token = params.get("token")
            kind = params.get("value", {}).get("kind")
            if kind == "begin" and token is not None:
                self.saw_progress = True
                self.active_progress.add(token)
            elif kind == "end" and token is not None:
                self.active_progress.discard(token)
                self.last_progress_end = time.monotonic()

    def wait_for_indexing(self, timeout: float) -> None:
        assert self.proc.stdout is not None
        start = time.monotonic()
        deadline = start + timeout
        while time.monotonic() < deadline:
            r, _, _ = select.select([self.proc.stdout], [], [], 0.1)
            if r:
                msg = self.recv()
                if msg is None:
                    break
                self.handle_server_msg(msg)
                continue
            now = time.monotonic()
            if self.saw_progress and not self.active_progress and (now - self.last_progress_end) >= 0.35:
                break
            if not self.saw_progress and (now - start) >= 1.5:
                break

    def check_files(self, files: list[Path], timeout: float) -> list[dict]:
        self.send(
            {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": {
                    "processId": os.getpid(),
                    "rootUri": self.root.as_uri(),
                    "workspaceFolders": [{"uri": self.root.as_uri(), "name": self.root.name}],
                    "capabilities": {
                        "window": {"workDoneProgress": True},
                        "workspace": {"configuration": True},
                        "textDocument": {
                            "diagnostic": {"dynamicRegistration": False},
                            "publishDiagnostics": {},
                        },
                    },
                    "initializationOptions": {},
                },
            }
        )
        while True:
            msg = self.recv()
            if msg is None:
                raise RuntimeError("emmylua_ls exited during initialize")
            if msg.get("id") == 1:
                break
            self.handle_server_msg(msg)

        self.send({"jsonrpc": "2.0", "method": "initialized", "params": {}})
        self.send(
            {
                "jsonrpc": "2.0",
                "method": "workspace/didChangeConfiguration",
                "params": {"settings": {"emmylua": self.settings}},
            }
        )
        self.wait_for_indexing(timeout)

        for f in files:
            self.send(
                {
                    "jsonrpc": "2.0",
                    "method": "textDocument/didOpen",
                    "params": {
                        "textDocument": {
                            "uri": f.as_uri(),
                            "languageId": "lua",
                            "version": 1,
                            "text": f.read_text(encoding="utf-8"),
                        }
                    },
                }
            )

        results: list[dict] = []
        req_id = 10
        for f in files:
            req_id += 1
            self.send(
                {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "method": "textDocument/diagnostic",
                    "params": {"textDocument": {"uri": f.as_uri()}},
                }
            )
            while True:
                msg = self.recv()
                if msg is None:
                    break
                self.handle_server_msg(msg)
                if msg.get("id") == req_id:
                    items = msg.get("result", {}).get("items", [])
                    for d in items:
                        start = d["range"]["start"]
                        sev_num = d.get("severity", 2)
                        results.append(
                            {
                                "file": str(f),
                                "line": start["line"] + 1,
                                "col": start["character"] + 1,
                                "severity": SEVERITY_MAP.get(sev_num, "warn"),
                                "severity_num": sev_num,
                                "code": d.get("code", ""),
                                "message": d.get("message", "").strip(),
                            }
                        )
                    break
        return results

    def close(self) -> None:
        try:
            self.send({"jsonrpc": "2.0", "id": 999999, "method": "shutdown", "params": None})
            self.send({"jsonrpc": "2.0", "method": "exit", "params": None})
        except OSError:
            pass
        try:
            self.proc.wait(timeout=2)
        except subprocess.TimeoutExpired:
            self.proc.terminate()
            self.proc.wait(timeout=2)


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser(
        description="Run emmylua_ls diagnostics headlessly over Lua files or a Neovim plugin repo."
    )
    p.add_argument("paths", nargs="*", help="Files or directories to check (default: all *.lua under root)")
    p.add_argument("--root", type=Path, help="Workspace root directory (auto-detected by default)")
    p.add_argument("--emmy", default="emmylua_ls", help="Path to emmylua_ls binary (default: emmylua_ls)")
    p.add_argument("--nvim", default="nvim", help="Neovim binary for VIMRUNTIME detection (default: nvim)")
    p.add_argument("--no-nvim", action="store_true", help="Do not add Neovim VIMRUNTIME to workspace.library")
    p.add_argument("--pack-opt", action="store_true", help="Include Neovim site/pack/core/opt/* (excluding root repo)")
    p.add_argument("--lib", action="append", default=[], help="Extra workspace.library path (repeatable)")
    p.add_argument("--runtime", default="LuaJIT", help="Lua runtime version (default: LuaJIT)")
    p.add_argument(
        "--severity",
        choices=("error", "warn", "info", "hint"),
        default="warn",
        help="Minimum diagnostic severity to report (default: warn)",
    )
    p.add_argument(
        "--format",
        choices=("quickfix", "json"),
        default="quickfix",
        help="Output format (default: quickfix)",
    )
    p.add_argument("--timeout", type=float, default=15.0, help="Indexing wait timeout in seconds (default: 15)")
    return p.parse_args()


def main() -> int:
    args = parse_args()

    if not shutil.which(args.emmy):
        print(f"error: '{args.emmy}' not found in PATH", file=sys.stderr)
        return 2

    start = Path(args.paths[0]) if args.paths else Path.cwd()
    root = args.root.resolve() if args.root else detect_root(start)
    files = collect_lua_files(root, args.paths)
    if not files:
        print("No Lua files found to check.", file=sys.stderr)
        return 0

    libraries: list[str] = []
    if not args.no_nvim:
        rt = detect_vimruntime(args.nvim)
        if rt:
            libraries.append(rt)
    if args.pack_opt:
        libraries.extend(detect_pack_opt_libs(args.nvim, root))
    libraries.extend(str(Path(lib).resolve()) for lib in args.lib)

    settings = {
        "runtime.version": args.runtime,
        "strict.metaOverrideFileDefine": False,
        "workspace": {"library": libraries},
    }

    client = EmmyClient(args.emmy, root, settings)
    try:
        diags = client.check_files(files, args.timeout)
    finally:
        client.close()

    max_sev = SEVERITY_NUM[args.severity]
    filtered = [d for d in diags if d["severity_num"] <= max_sev]

    if args.format == "json":
        print(json.dumps(filtered, indent=2))
    else:
        for d in filtered:
            fp = Path(d["file"])
            rel = fp.relative_to(root) if fp.is_relative_to(root) else fp
            code = f" [{d['code']}]" if d["code"] else ""
            print(f"{rel}:{d['line']}:{d['col']}: {d['severity']}: {d['message']}{code}")
        print(f"emmylua_ls: {len(filtered)} diagnostic(s) across {len(files)} file(s)", file=sys.stderr)

    return 0 if not filtered else 1


if __name__ == "__main__":
    sys.exit(main())
