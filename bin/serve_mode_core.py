#!/usr/bin/env python3
"""Shared engine registry, process/ancestry matching, port discovery, model catalog,
and system telemetry core for Serve Mode (`bin/serve-mode` and `bin/serve-mode-router`).

Zero external dependencies — Python 3 standard library only.
"""

import ctypes
from dataclasses import dataclass
import glob
import http.client
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import threading
from typing import Dict, Iterable, List, Optional, Sequence, Set, Tuple

# ---------------------------------------------------------------------------
# Engine registry (single source of truth for ports, overheads, display names)
# ---------------------------------------------------------------------------

ENGINE_ORDER: Tuple[str, ...] = (
    "darkbloom",
    "omlx",
    "splash",
    "sushi",
    "tensorfold",
    "mlx",
)


@dataclass(frozen=True)
class EngineSpec:
    id: str
    display_name: str
    bundle_id: Optional[str]
    default_port: int
    supports_multi_model: bool
    overhead_solo_gib: float
    overhead_coserve_gib: float
    fallback_budget_gib: float

    def overhead_gib(self, co_serving: bool) -> float:
        return self.overhead_coserve_gib if co_serving else self.overhead_solo_gib

    def to_dict(self) -> dict:
        return {
            "id": self.id,
            "display_name": self.display_name,
            "bundle_id": self.bundle_id,
            "default_port": self.default_port,
            "supports_multi_model": self.supports_multi_model,
            "overhead_solo_gib": self.overhead_solo_gib,
            "overhead_coserve_gib": self.overhead_coserve_gib,
            "fallback_budget_gib": self.fallback_budget_gib,
        }


ENGINE_SPECS: Dict[str, EngineSpec] = {
    "darkbloom": EngineSpec(
        id="darkbloom",
        display_name="Darkbloom",
        bundle_id="io.darkbloom.provider",
        default_port=8001,
        supports_multi_model=True,
        overhead_solo_gib=14.0,
        overhead_coserve_gib=14.0,
        fallback_budget_gib=45.0,
    ),
    "omlx": EngineSpec(
        id="omlx",
        display_name="oMLX",
        bundle_id="app.omlx",
        default_port=8000,
        supports_multi_model=True,
        overhead_solo_gib=34.0,
        overhead_coserve_gib=20.0,
        fallback_budget_gib=80.0,
    ),
    "splash": EngineSpec(
        id="splash",
        display_name="Splash",
        bundle_id="ai.inco.splash",
        default_port=11237,
        supports_multi_model=False,
        overhead_solo_gib=22.0,
        overhead_coserve_gib=14.0,
        fallback_budget_gib=75.0,
    ),
    "sushi": EngineSpec(
        id="sushi",
        display_name="Sushi",
        bundle_id=None,
        default_port=12345,
        supports_multi_model=True,
        overhead_solo_gib=18.0,
        overhead_coserve_gib=18.0,
        fallback_budget_gib=200.0,
    ),
    "tensorfold": EngineSpec(
        id="tensorfold",
        display_name="TensorFold",
        bundle_id="dev.tensorfold.studio",
        default_port=11235,
        supports_multi_model=False,
        overhead_solo_gib=20.0,
        overhead_coserve_gib=20.0,
        fallback_budget_gib=210.0,
    ),
    "mlx": EngineSpec(
        id="mlx",
        display_name="MLX-Serve",
        bundle_id="com.dalcu.mlx-core",
        default_port=11234,
        supports_multi_model=False,
        overhead_solo_gib=18.0,
        overhead_coserve_gib=18.0,
        fallback_budget_gib=200.0,
    ),
}

DEFAULT_PORTS: Dict[str, int] = {k: ENGINE_SPECS[k].default_port for k in ENGINE_ORDER}

SPLASH_MODEL_TYPES: Set[str] = {
    "qwen4_moe",
    "qwen4_exp",
    "qwen3_5",
    "qwen3_5_moe",
    "qwen3_6_moe",
    "qwen3_8",
    "qwen3_8_moe",
    "flint",
    "inkling2",
    "inkling2_loop",
    "muse_glimmer",
    "muse_glimmer_text",
}

NON_LLM_MARKERS: Tuple[str, ...] = (
    "whisper",
    "asr",
    "audio",
    "speech",
    "tts",
    "vocoder",
    "music",
    "parakeet",
    "nemo",
    "wav2vec",
    "hubert",
    "encodec",
)

NON_LLM_HINTS: Tuple[str, ...] = (
    "whisper",
    "audioset",
    "forcedaligner",
    "ast-finetuned",
)

# ---------------------------------------------------------------------------
# Process & ancestry matching (canonical patterns; zero duplication)
# ---------------------------------------------------------------------------

OMLX_NODE_RX = re.compile(
    r"(/oMLX\.app/|omlx\.cli\s+serve|(^|/)omlx-server(\s|$)|omlx-cli\s+serve"
    r"|splash-watchdog|splash-omlx\s+serve|--model\s+omlx/)"
)
SPLASH_NODE_RX = re.compile(
    r"(/Splash\.app/|/libexec/engine/splash\s+serve-native"
    r"|/splash/(?:[^/\s]+/)?libexec/python\b.*-m\s+server\.server"
    r"|(^|/)splash\s+serve(\s|$)|install/launcher\.py\s+serve)"
)
SPLASH_OR_WRAPPER_RX = re.compile(
    r"(/Splash\.app/|/libexec/engine/splash\s+serve-native"
    r"|/splash/(?:[^/\s]+/)?libexec/python\b.*-m\s+server\.server"
    r"|(^|/)splash\s+serve(\s|$)|install/launcher\.py\s+serve"
    r"|splash-watchdog|splash-omlx\s+serve)"
)
DB_MEM_RX = re.compile(r"(/\.darkbloom/|/Darkbloom\.app/|(^|/)darkbloom(\s|$))")
DB_START_RX = re.compile(r"(^|/)darkbloom\s+start(\s|$)")
SUSHI_MEM_RX = re.compile(r"((^|/)sushi(\s+(serve|--serve|run))(\s|$)|(^|/)sushibar(\s|$))")
SUSHI_RUN_RX = re.compile(r"(^|/)sushi(\s+serve|\s+--serve|\s+run)(\s|$)")
TF_MEM_RX = re.compile(r"(/TensorFold\.app/|tensorfold-native)")
TF_RUN_RX = re.compile(r"tensorfold-native.* serve ")
OMLX_RUN_RX = re.compile(
    r"((^|/)omlx-server(\s|$)|omlx[.-]cli\s+serve|/oMLX\.app/Contents/MacOS/oMLX)"
)
MLX_MEM_RX = re.compile(r"(/MLX-Serve\.app/|MLXCore|(^|/)mlx-serve(\s|$))")

HEAVY_SKIP_RX = re.compile(
    r"(/darkbloom|/Darkbloom\.app/|(^|/)darkbloom(\s|$)|/MLX-Serve\.app/|MLXCore|mlx-serve"
    r"|/TensorFold\.app/|tensorfold-native"
    r"|(^|/)sushi (serve|--serve|run)|(^|/)sushibar|/oMLX\.app/|omlx[.-]cli|(^|/)omlx-server"
    r"|/splash/(?:[^/\s]+/)?libexec/|splash serve-native|splash serve|splash-omlx|splash-watchdog"
    r"|/Splash\.app/|/Orca\.app/|/OpenBot\.app/|/Application Support/OpenBot/provider-runtimes/"
    r"|^(?:.*/)?omp(?:\s|$))"
)

_LIBSYSTEM = None
_RUSAGE_INFO_V4 = 4
_RUSAGE_BUF_SIZE = 512


def _get_libsystem():
    global _LIBSYSTEM
    if _LIBSYSTEM is False:
        return None
    if _LIBSYSTEM is None:
        try:
            lib = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
            lib.proc_pid_rusage.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_void_p]
            lib.proc_pid_rusage.restype = ctypes.c_int
            _LIBSYSTEM = lib
        except Exception:
            _LIBSYSTEM = False
            return None
    return _LIBSYSTEM


def get_process_rusage_bytes(pid: int) -> Optional[Tuple[int, int, int, int]]:
    """Return (phys_footprint, resident_size, wired_size, lifetime_max_phys_footprint) in bytes
    via macOS `proc_pid_rusage(pid, RUSAGE_INFO_V4)`, or None if unavailable/EPERM.

    `phys_footprint` matches Activity Monitor's Memory column (RAM + Metal/GPU buffers + compressed).
    """
    if pid <= 0 or os.environ.get("SERVE_MODE_NO_RUSAGE") == "1":
        return None
    lib = _get_libsystem()
    if lib is None:
        return None
    buf = ctypes.create_string_buffer(_RUSAGE_BUF_SIZE)
    try:
        rc = lib.proc_pid_rusage(int(pid), _RUSAGE_INFO_V4, buf)
    except Exception:
        return None
    if rc != 0:
        return None
    # struct rusage_info_v4 offsets:
    #   ri_wired_size @ 56, ri_resident_size @ 64, ri_phys_footprint @ 72,
    #   ri_lifetime_max_phys_footprint @ 240 (16 + 28 * 8).
    wired, resident, footprint = struct.unpack_from("<QQQ", buf.raw, 56)
    max_fp = struct.unpack_from("<Q", buf.raw, 240)[0]
    return footprint, resident, wired, max_fp


def process_mem_gib(
    pid: int, rss_kib: int, use_rusage: bool = True
) -> Tuple[float, float, float, float]:
    """Return (footprint_gib, resident_gib, wired_gib, peak_gib).

    Falls back to `rss_kib` when `proc_pid_rusage` is unavailable (e.g., system/root PIDs or tests).
    """
    rss_gib = max(0.0, float(rss_kib) / 1048576.0)
    if use_rusage:
        ru = get_process_rusage_bytes(pid)
        if ru is not None:
            fp_b, res_b, wired_b, peak_b = ru
            scale = 1.0 / (1024.0 ** 3)
            return fp_b * scale, res_b * scale, wired_b * scale, peak_b * scale
    return rss_gib, rss_gib, 0.0, rss_gib


def short_model_name(mid: str) -> str:
    """Human-friendly display name for a model ID (shared across CLI, router, and Swift)."""
    base = mid.split("/")[-1]
    low = base.lower()
    if "deepseek-v4.1" in low:
        if "uncensored" in low or "abliterated" in low:
            return "DeepSeek-V4.1 Uncensored"
        return "DeepSeek-V4.1"
    if "qwen4-35b" in low and "oq8" in low:
        return "Qwen4-35B oQ8"
    if "inkling-2-small" in low:
        return "Inkling-2-Small"
    if "gemma-4-26b" in low:
        return "Gemma 4 26B"
    if "gpt-oss-20b" in low:
        return "GPT-OSS 20B"
    return base


def int_or(val, default: int) -> int:
    try:
        s = str(val).strip()
        if s.isdigit():
            return int(s)
    except Exception:
        pass
    return default


def float_or(val, default: float) -> float:
    try:
        s = str(val).strip()
        if s:
            return float(s)
    except Exception:
        pass
    return default


def run_out(cmd: Sequence[str]) -> str:
    try:
        env = dict(os.environ)
        env["LC_ALL"] = "C"
        return subprocess.check_output(cmd, text=True, stderr=subprocess.DEVNULL, env=env)
    except Exception:
        return ""


def probe_http(
    port: int,
    path: str = "/v1/models",
    timeout: float = 0.6,
    headers: Optional[Dict[str, str]] = None,
) -> Tuple[bool, bytes]:
    conn = None
    try:
        conn = http.client.HTTPConnection("127.0.0.1", int(port), timeout=timeout)
        conn.request("GET", path, headers=headers or {})
        resp = conn.getresponse()
        body = resp.read()
        return (200 <= resp.status < 300), body
    except Exception:
        return False, b""
    finally:
        if conn is not None:
            try:
                conn.close()
            except Exception:
                pass


def parse_ps_basic(ps_out: str) -> Tuple[Dict[int, int], Dict[int, int], Dict[int, str], List[int]]:
    """Parse `ps -o pid=,ppid=,rss=,args=` into (pp_map, rss_map, cmd_map, pids_order)."""
    pp_map: Dict[int, int] = {}
    rss_map: Dict[int, int] = {}
    cmd_map: Dict[int, str] = {}
    pids_order: List[int] = []
    for line in ps_out.splitlines():
        m = re.match(r"^\s*(\d+)\s+(\d+)\s+(\d+)\s+(.*)$", line)
        if not m:
            continue
        pid = int(m.group(1))
        pp_map[pid] = int(m.group(2))
        rss_map[pid] = int(m.group(3))
        cmd_map[pid] = m.group(4)
        pids_order.append(pid)
    return pp_map, rss_map, cmd_map, pids_order


def parse_ps_pid_ppid_args(ps_out: str) -> Tuple[Dict[int, int], Dict[int, str], List[int]]:
    """Parse `ps -o pid=,ppid=,args=` into (pp_map, cmd_map, pids_order)."""
    pp_map: Dict[int, int] = {}
    cmd_map: Dict[int, str] = {}
    pids_order: List[int] = []
    for line in ps_out.splitlines():
        m = re.match(r"^\s*(\d+)\s+(\d+)\s+(.*)$", line)
        if not m:
            continue
        pid = int(m.group(1))
        pp_map[pid] = int(m.group(2))
        cmd_map[pid] = m.group(3)
        pids_order.append(pid)
    return pp_map, cmd_map, pids_order


def has_omlx_ancestor(pid: int, pp_map: Dict[int, int], cmd_map: Dict[int, str]) -> bool:
    cur = pid
    for _ in range(12):
        c = cmd_map.get(cur)
        if c is None:
            return False
        if OMLX_NODE_RX.search(c):
            return True
        nxt = pp_map.get(cur, 0)
        if nxt <= 1 or nxt == cur:
            return False
        cur = nxt
    return False


def classify_engine_process(
    pid: int, args: str, pp_map: Dict[int, int], cmd_map: Dict[int, str]
) -> Optional[str]:
    """Map a single process to its canonical engine ID, or None if not an LLM engine."""
    if DB_MEM_RX.search(args):
        return "darkbloom"
    if OMLX_NODE_RX.search(args) or (SPLASH_NODE_RX.search(args) and has_omlx_ancestor(pid, pp_map, cmd_map)):
        return "omlx"
    if SPLASH_NODE_RX.search(args):
        return "splash"
    if SUSHI_MEM_RX.search(args):
        return "sushi"
    if TF_MEM_RX.search(args):
        return "tensorfold"
    if MLX_MEM_RX.search(args):
        return "mlx"
    return None


def splash_pids_by_owner(owner: str = "standalone", ps_out: Optional[str] = None) -> List[int]:
    """Return Splash PIDs owned by either 'omlx-child' or 'standalone'."""
    if ps_out is None:
        ps_out = run_out(["ps", "-ww", "-U", str(os.getuid()), "-o", "pid=,ppid=,args="])
    pp_map, cmd_map, pids_order = parse_ps_pid_ppid_args(ps_out)
    matched: List[int] = []
    for p in pids_order:
        if not SPLASH_OR_WRAPPER_RX.search(cmd_map[p]):
            continue
        is_omlx = has_omlx_ancestor(p, pp_map, cmd_map)
        if owner == "omlx-child" and is_omlx:
            matched.append(p)
        elif owner == "standalone" and not is_omlx:
            matched.append(p)
    return matched


def compute_engine_mem_gib(
    pp_map: Dict[int, int],
    rss_map: Dict[int, int],
    cmd_map: Dict[int, str],
    pids_order: Sequence[int],
    use_rusage: bool = True,
) -> Dict[str, float]:
    mem = {k: 0.0 for k in ENGINE_ORDER}
    for p in pids_order:
        eng = classify_engine_process(p, cmd_map[p], pp_map, cmd_map)
        if eng:
            fp_gib, _, _, _ = process_mem_gib(p, rss_map[p], use_rusage=use_rusage)
            mem[eng] += fp_gib
    return {k: round(v, 1) for k, v in mem.items()}


def parse_lsappinfo(
    ls_out: str, keep_apps: Optional[Set[str]] = None
) -> Tuple[Set[str], Set[str], Dict[str, str], Dict[str, dict]]:
    """Parse `lsappinfo list` into (running_bids, gui_bundle_paths, apps_by_path, apps_meta)."""
    keep = keep_apps or set()
    running_bids: Set[str] = set()
    gui_bundle_paths: Set[str] = set()
    apps_by_path: Dict[str, str] = {}
    apps_meta: Dict[str, dict] = {}
    cur: Dict[str, str] = {}

    def flush():
        bid = cur.get("bid", "")
        bpath = cur.get("path", "")
        atype = cur.get("type", "")
        name = cur.get("name", "")
        if bid:
            running_bids.add(bid)
            if atype in ("Foreground", "UIElement") and bpath:
                gui_bundle_paths.add(bpath)
                if ".app/Contents/" not in bpath:
                    is_sys_ui = atype == "UIElement" and (
                        bid.startswith("com.apple.")
                        or bpath.startswith("/System/")
                        or bpath.startswith("/Library/Apple/")
                    )
                    if not is_sys_ui:
                        apps_by_path[bpath] = bid
                        apps_meta[bid] = {
                            "name": name or os.path.basename(bpath).removesuffix(".app"),
                            "bundle_id": bid,
                            "bundle_path": bpath,
                            "type": atype,
                            "protected": (bid in keep) or bid.startswith("com.apple."),
                        }

    for line in ls_out.splitlines():
        m_hdr = re.match(r'^\s*\d+\)\s+"([^"]+)"', line)
        if m_hdr:
            flush()
            cur = {"name": m_hdr.group(1)}
            continue
        m_bid = re.search(r'bundleID="([^"]+)"', line)
        if m_bid:
            cur["bid"] = m_bid.group(1)
        m_bp = re.search(r'bundle path="([^"]+)"', line)
        if m_bp:
            cur["path"] = m_bp.group(1)
        m_ty = re.search(r'type="([^"]+)"', line)
        if m_ty:
            cur["type"] = m_ty.group(1)
    flush()
    return running_bids, gui_bundle_paths, apps_by_path, apps_meta


def parse_vm_stat(vm_out: str) -> Dict[str, float]:
    psize = 16384
    m_ps = re.search(r"page size of (\d+) bytes", vm_out)
    if m_ps:
        psize = int(m_ps.group(1))

    def pages(label: str) -> int:
        m = re.search(rf"{re.escape(label)}:\s+(\d+)", vm_out)
        return int(m.group(1)) if m else 0

    wired_p = pages("Pages wired down")
    purge_p = pages("Pages purgeable")
    apps_p = max(0, pages("Anonymous pages") - purge_p)
    comp_p = pages("Pages occupied by compressor")
    free_p = pages("Pages free")
    cached_p = pages("File-backed pages") + purge_p
    scale = psize / (1024 ** 3)
    return {
        "used_gib": round((wired_p + apps_p + comp_p) * scale, 1),
        "free_gib": round(free_p * scale, 1),
        "wired_gib": round(wired_p * scale, 1),
        "apps_gib": round(apps_p * scale, 1),
        "compressed_gib": round(comp_p * scale, 1),
        "cached_gib": round(cached_p * scale, 1),
    }


def detect_heavy_jobs(
    pp_map: Dict[int, int],
    rss_map: Dict[int, int],
    cmd_map: Dict[int, str],
    pids_order: Sequence[int],
    gui_bundle_paths: Set[str],
    heavy_gib: float = 4.0,
    use_rusage: bool = True,
) -> List[dict]:
    min_heavy = float(heavy_gib)
    bundle_prefixes = tuple(b + "/" for b in gui_bundle_paths if b)
    heavy_jobs: List[dict] = []
    for p in pids_order:
        a = cmd_map[p]
        if a.startswith("/System/") or a.startswith("/usr/libexec/"):
            continue
        if HEAVY_SKIP_RX.search(a) or classify_engine_process(p, a, pp_map, cmd_map) is not None:
            continue
        if any(a.startswith(bp) for bp in bundle_prefixes):
            continue
        fp_gib, _, _, _ = process_mem_gib(p, rss_map[p], use_rusage=use_rusage)
        if fp_gib < min_heavy:
            continue
        heavy_jobs.append({"pid": p, "gib": round(fp_gib, 1), "command": a[:160]})
    return heavy_jobs


def fetch_heavy_jobs_live(heavy_gib: float = 4.0) -> List[dict]:
    """Quick in-process heavy-job scan for router swap planning (no CLI subprocess)."""
    res: Dict[str, str] = {}

    def _run(k: str, cmd: Sequence[str]):
        res[k] = run_out(cmd)

    t1 = threading.Thread(
        target=_run, args=("ps", ["ps", "-axww", "-o", "pid=,ppid=,rss=,args="])
    )
    t2 = threading.Thread(target=_run, args=("ls", ["lsappinfo", "list"]))
    t1.start()
    t2.start()
    t1.join()
    t2.join()
    pp_map, rss_map, cmd_map, pids_order = parse_ps_basic(res.get("ps", ""))
    _, gui_bundle_paths, _, _ = parse_lsappinfo(res.get("ls", ""))
    return detect_heavy_jobs(pp_map, rss_map, cmd_map, pids_order, gui_bundle_paths, heavy_gib)


# ---------------------------------------------------------------------------
# Port discovery & installed engine detection
# ---------------------------------------------------------------------------

def discover_static_ports(home: str, env: Dict[str, str]) -> dict:
    """Resolve configured ports & oMLX model_dir from config files/env (no subprocesses)."""
    omlx_cfg = {}
    try:
        with open(os.path.join(home, ".omlx/settings.json"), "r", encoding="utf-8") as f:
            d = json.load(f)
            if isinstance(d, dict):
                omlx_cfg = d
    except Exception:
        pass
    omlx_port = int_or(
        env.get("_ENV_OMLX_PORT") or env.get("OMLX_PORT") or (omlx_cfg.get("server") or {}).get("port"),
        DEFAULT_PORTS["omlx"],
    )
    omlx_mdir = os.path.expanduser(
        env.get("_ENV_OMLX_MODEL_DIR")
        or env.get("OMLX_MODEL_DIR")
        or (omlx_cfg.get("model") or {}).get("model_dir")
        or os.path.join(home, ".omlx/models")
    )

    mlx_port = int_or(env.get("_ENV_MLX_SERVE_PORT") or env.get("MLX_SERVE_PORT"), 0)
    if not mlx_port:
        mlx_port = DEFAULT_PORTS["mlx"]
        mlx_plist = os.path.join(home, "Library/Preferences/com.dalcu.mlx-core.plist")
        if os.path.isfile(mlx_plist):
            try:
                with open(mlx_plist, "rb") as f:
                    raw_pl = f.read()
                m_port = re.search(rb'"port"\s*:\s*(\d+)', raw_pl)
                if m_port:
                    mlx_port = int(m_port.group(1))
                else:
                    import plistlib
                    pd = plistlib.loads(raw_pl)
                    raw_opts = pd.get("serverOptions")
                    if raw_opts:
                        opts = json.loads(
                            raw_opts.decode("utf-8") if isinstance(raw_opts, (bytes, bytearray)) else str(raw_opts)
                        )
                        mlx_port = int_or(opts.get("port"), DEFAULT_PORTS["mlx"])
            except Exception:
                pass

    db_cfg = env.get("DARKBLOOM_CONFIG") or env.get("DARKBLOOM_CFG") or os.path.join(
        home, ".config/darkbloom/provider.toml"
    )
    db_port = int_or(env.get("_ENV_DARKBLOOM_PORT") or env.get("DARKBLOOM_PORT"), 0)
    if not db_port:
        db_port = DEFAULT_PORTS["darkbloom"]
        try:
            in_local = False
            with open(db_cfg, "r", encoding="utf-8") as f:
                for line in f:
                    s = line.strip()
                    if s.startswith("["):
                        in_local = s == "[local]"
                    elif in_local and re.match(r"^port\s*=", s):
                        m = re.search(r"(\d+)", s)
                        if m:
                            db_port = int(m.group(1))
                            break
        except Exception:
            pass

    sushi_port = int_or(env.get("_ENV_SUSHI_PORT") or env.get("SUSHI_PORT"), 0)
    if not sushi_port:
        sushi_port = DEFAULT_PORTS["sushi"]
        try:
            with open(os.path.join(home, ".sushi/model-settings.json"), "r", encoding="utf-8") as f:
                sd = json.load(f)
            sushi_port = int_or((sd.get("server") or {}).get("port"), DEFAULT_PORTS["sushi"])
        except Exception:
            pass

    tf_port = int_or(env.get("_ENV_TENSORFOLD_PORT") or env.get("TENSORFOLD_PORT"), DEFAULT_PORTS["tensorfold"])

    splash_port_fixed = int_or(env.get("_ENV_SPLASH_PORT") or env.get("SPLASH_PORT"), 0)
    if not splash_port_fixed:
        splash_plist = os.path.join(home, "Library/Preferences/ai.inco.splash.plist")
        if os.path.isfile(splash_plist):
            try:
                import plistlib
                with open(splash_plist, "rb") as f:
                    sp = plistlib.load(f)
                splash_port_fixed = int_or(sp.get("serverPort") or sp.get("port"), 0)
            except Exception:
                pass

    splash_port_default = splash_port_fixed or (11237 if omlx_port == 8000 else 8000)

    return {
        "darkbloom": db_port,
        "omlx": omlx_port,
        "splash": splash_port_default,
        "sushi": sushi_port,
        "tensorfold": tf_port,
        "mlx": mlx_port,
        "omlx_model_dir": omlx_mdir,
        "splash_port_fixed": splash_port_fixed,
    }


def resolve_live_splash_port(
    home: str,
    default_port: int,
    fixed_port: int,
    pp_map: Optional[Dict[int, int]] = None,
    cmd_map: Optional[Dict[int, str]] = None,
) -> int:
    if fixed_port:
        return fixed_port
    rdir = os.path.join(home, "Library/Application Support/Splash/runtime")
    if not os.path.isdir(rdir):
        return default_port
    stamped: List[Tuple[float, str]] = []
    for path in glob.glob(os.path.join(rdir, "serve-*.json")):
        try:
            stamped.append((os.path.getmtime(path), path))
        except OSError:
            continue
    stamped.sort(reverse=True)
    candidates: List[Tuple[int, int]] = []
    for _, path in stamped:
        m = re.search(r"serve-(\d+)\.json$", path)
        if not m:
            continue
        try:
            with open(path, "r", encoding="utf-8") as f:
                data = json.load(f)
            pid_c = int(data.get("pid") or 0)
            if pid_c > 1:
                os.kill(pid_c, 0)
                candidates.append((int(m.group(1)), pid_c))
        except Exception:
            continue
    if not candidates:
        return default_port
    if pp_map is None or cmd_map is None:
        ps_out = run_out(["ps", "-ww", "-U", str(os.getuid()), "-o", "pid=,ppid=,args="])
        pp_map, cmd_map, _ = parse_ps_pid_ppid_args(ps_out)
    for port_cand, pid_cand in candidates:
        cmd_cand = cmd_map.get(pid_cand)
        if (
            cmd_cand
            and SPLASH_OR_WRAPPER_RX.search(cmd_cand)
            and not has_omlx_ancestor(pid_cand, pp_map, cmd_map)
        ):
            return port_cand
    return default_port


def discover_ports(
    home: str,
    env: Dict[str, str],
    pp_map: Optional[Dict[int, int]] = None,
    cmd_map: Optional[Dict[int, str]] = None,
) -> dict:
    info = discover_static_ports(home, env)
    info["splash"] = resolve_live_splash_port(
        home,
        default_port=info["splash"],
        fixed_port=info["splash_port_fixed"],
        pp_map=pp_map,
        cmd_map=cmd_map,
    )
    return info


def _is_exec(path: Optional[str]) -> bool:
    return bool(path and os.path.isfile(path) and os.access(path, os.X_OK))


def _search_path(home: str, env: Dict[str, str]) -> str:
    """Build an effective binary search PATH that includes Homebrew & ~/.local/bin under launchd,
    while preserving explicit `PATH=""` isolation used by unit tests."""
    if "PATH" in env and env["PATH"] == "":
        return ""
    base = env.get("PATH") or os.environ.get("PATH") or "/usr/bin:/bin:/usr/sbin:/sbin"
    parts = [p for p in base.split(os.pathsep) if p]
    for extra in ("/opt/homebrew/bin", "/usr/local/bin", os.path.join(home, ".local/bin")):
        if extra not in parts:
            parts.append(extra)
    return os.pathsep.join(parts)


def find_splash_bin(home: str, env: Dict[str, str]) -> Optional[str]:
    explicit = env.get("SPLASH_BIN")
    if explicit and _is_exec(explicit):
        return explicit
    sp = _search_path(home, env)
    if sp:
        w = shutil.which("splash", path=sp)
        if w:
            return w
    if "PATH" in env and env["PATH"] == "":
        return None
    for cand in (
        "/opt/homebrew/bin/splash",
        "/usr/local/bin/splash",
        os.path.join(home, ".local/bin/splash"),
    ):
        if _is_exec(cand):
            return cand
    return None


def _parse_models_ids(body: bytes) -> List[str]:
    if not body:
        return []
    try:
        parsed = json.loads(body.decode("utf-8", errors="replace"))
    except Exception:
        return []
    items = parsed.get("data") if isinstance(parsed, dict) else parsed
    if not isinstance(items, list):
        return []
    out: List[str] = []
    for item in items:
        mid = item if isinstance(item, str) else (item.get("id") if isinstance(item, dict) else None)
        if isinstance(mid, str) and mid and mid not in out:
            out.append(mid)
    return out


def _normalize_splash_models(models: Sequence[str]) -> List[str]:
    """Drop Splash's internal `local/<slug>` repo alias when `--served-model-name` is also announced."""
    primary = [m for m in models if not str(m).startswith("local/")]
    return primary if primary else list(models)


def detect_installed_engines(home: str, env: Dict[str, str]) -> List[str]:
    installed: List[str] = []
    sp = _search_path(home, env)

    def _which(name: str) -> Optional[str]:
        return shutil.which(name, path=sp) if sp else None

    db_bin = env.get("DARKBLOOM") or env.get("DARKBLOOM_BIN") or os.path.join(home, ".darkbloom/bin/darkbloom")
    if (
        _is_exec(db_bin)
        or _which("darkbloom")
        or os.path.isdir(os.path.join(home, ".darkbloom/Darkbloom.app"))
        or os.path.isdir("/Applications/Darkbloom.app")
        or os.path.isdir(os.path.join(home, "Applications/Darkbloom.app"))
    ):
        installed.append("darkbloom")

    omlx_bin = env.get("OMLX_BIN") or "/Applications/oMLX.app/Contents/MacOS/omlx-cli"
    if (
        _is_exec(omlx_bin)
        or _is_exec(os.path.join(home, "Applications/oMLX.app/Contents/MacOS/omlx-cli"))
        or _which("omlx-cli")
        or os.path.isdir("/Applications/oMLX.app")
        or os.path.isdir(os.path.join(home, "Applications/oMLX.app"))
    ):
        installed.append("omlx")

    if (
        os.path.isdir("/Applications/Splash.app")
        or os.path.isdir(os.path.join(home, "Applications/Splash.app"))
        or bool(find_splash_bin(home, env))
        or env.get("SPLASH_SHOW_CLI") == "1"
    ):
        installed.append("splash")

    sushi_bin = env.get("SUSHI_BIN") or os.path.join(home, ".local/bin/sushi")
    if _is_exec(sushi_bin) or _which("sushi"):
        installed.append("sushi")

    if (
        os.path.isdir("/Applications/TensorFold.app")
        or os.path.isdir(os.path.join(home, "Applications/TensorFold.app"))
        or any(_is_exec(p) for p in glob.glob(os.path.join(home, ".local/tensorfold/*/bin/tensorfold-native")))
        or _is_exec(os.path.join(home, ".local/tensorfold/current/bin/tensorfold-native"))
        or _which("tensorfold-native")
        or _which("tensorfold")
    ):
        installed.append("tensorfold")

    if (
        os.path.isdir("/Applications/MLX-Serve.app")
        or os.path.isdir(os.path.join(home, "Applications/MLX-Serve.app"))
        or _which("mlx-serve")
    ):
        installed.append("mlx")

    return installed


# ---------------------------------------------------------------------------
# Model catalog discovery (with per-engine directory-mtime caching)
# ---------------------------------------------------------------------------

CATALOG_CACHE_VERSION = 1


def _atomic_write_json(path: str, payload: dict, indent: Optional[int] = None) -> None:
    tmp = None
    try:
        parent = os.path.dirname(path)
        if parent:
            os.makedirs(parent, exist_ok=True)
        fd, tmp = tempfile.mkstemp(dir=parent or ".", prefix=".serve-mode.", suffix=".tmp")
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(payload, f, indent=indent)
        os.replace(tmp, path)
    except Exception:
        if tmp:
            try:
                os.unlink(tmp)
            except OSError:
                pass


def _atomic_write_text(path: str, content: str) -> None:
    tmp = None
    try:
        parent = os.path.dirname(path)
        if parent:
            os.makedirs(parent, exist_ok=True)
        fd, tmp = tempfile.mkstemp(dir=parent or ".", prefix=".serve-mode.", suffix=".tmp")
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(content)
        os.replace(tmp, path)
    except Exception:
        if tmp:
            try:
                os.unlink(tmp)
            except OSError:
                pass


def _shallow_dir_fingerprint(paths: Sequence[str], depth: int = 1, hf_mode: bool = False) -> str:
    """Fast mtime fingerprint of watched directories & files (follows symlinked model dirs)."""
    parts: List[str] = []
    for p in paths:
        if not p:
            parts.append("-")
            continue
        try:
            st = os.stat(p)
        except OSError:
            parts.append(f"{p}:0")
            continue
        parts.append(f"{p}:{st.st_mtime_ns}:{st.st_size}")
        if depth > 0 and os.path.isdir(p):
            try:
                entries = sorted(os.scandir(p), key=lambda e: e.name)
            except OSError:
                entries = []
            for e in entries:
                if e.name.startswith("."):
                    continue
                try:
                    try:
                        est = e.stat(follow_symlinks=True)
                        is_d = e.is_dir(follow_symlinks=True)
                    except OSError:
                        est = e.stat(follow_symlinks=False)
                        is_d = False
                    parts.append(f"{e.name}:{est.st_mtime_ns}")
                    if depth > 1 and is_d:
                        if hf_mode:
                            for sub_name in ("snapshots", "blobs"):
                                sp = os.path.join(e.path, sub_name)
                                try:
                                    sst = os.stat(sp)
                                    parts.append(f"{e.name}/{sub_name}:{sst.st_mtime_ns}")
                                except OSError:
                                    pass
                        else:
                            try:
                                subs = sorted(os.scandir(e.path), key=lambda s: s.name)
                            except OSError:
                                subs = []
                            for sub in subs:
                                if sub.name.startswith("."):
                                    continue
                                try:
                                    sst = sub.stat(follow_symlinks=True)
                                except OSError:
                                    try:
                                        sst = sub.stat(follow_symlinks=False)
                                    except OSError:
                                        continue
                                parts.append(f"{e.name}/{sub.name}:{sst.st_mtime_ns}")
                except OSError:
                    pass
    return "|".join(parts)


def read_darkbloom_enabled(db_cfg: str) -> List[str]:
    try:
        with open(db_cfg, "r", encoding="utf-8") as f:
            raw = f.read()
        m = re.search(r"^\s*enabled_models\s*=\s*\[([^\]]*)\]", raw, re.M)
        if not m:
            return []
        return re.findall(r"['\"]([^'\"]+)['\"]", m.group(1))
    except OSError:
        return []


def discover_models_catalog(
    home: str,
    db_cfg: str,
    sel_file: str,
    size_cache_file: str,
    omlx_dir: str,
    splash_dir: str,
    engines: Optional[Sequence[str]] = None,
    catalog_cache_file: Optional[str] = None,
) -> dict:
    """Discover local models & resolved selections.

    When `engines` is provided (e.g. `['sushi']`), only those engine directories are scanned.
    When `catalog_cache_file` is enabled (auto-derived next to `size_cache_file` if omitted),
    unchanged engine directories reuse cached model lists in < 1 ms without walking weights.
    """
    target_engines = [e for e in (engines or ENGINE_ORDER) if e in ENGINE_SPECS]
    if not target_engines:
        target_engines = list(ENGINE_ORDER)

    if catalog_cache_file is None and size_cache_file:
        catalog_cache_file = os.path.join(os.path.dirname(size_cache_file), "models-catalog-cache.json")

    size_cache: Dict[str, dict] = {}
    size_cache_dirty = False
    if size_cache_file:
        try:
            with open(size_cache_file, "r", encoding="utf-8") as f:
                loaded = json.load(f)
                if isinstance(loaded, dict):
                    size_cache = loaded
        except Exception:
            pass

    cat_cache: Dict[str, dict] = {}
    cat_cache_dirty = False
    if catalog_cache_file:
        try:
            with open(catalog_cache_file, "r", encoding="utf-8") as f:
                loaded = json.load(f)
                if isinstance(loaded, dict) and loaded.get("version") == CATALOG_CACHE_VERSION:
                    eng_map = loaded.get("engines")
                    if isinstance(eng_map, dict):
                        cat_cache = eng_map
        except Exception:
            pass

    def dir_stamp(path: str) -> Optional[int]:
        try:
            m = os.stat(path).st_mtime_ns
        except OSError:
            return None
        for sub in ("snapshots", "blobs"):
            sp = os.path.join(path, sub)
            try:
                sm = os.stat(sp).st_mtime_ns
                if sm > m:
                    m = sm
            except OSError:
                pass
        return m

    def dir_size_gib(path: str, skip_engram: bool = False) -> float:
        nonlocal size_cache_dirty
        stamp = dir_stamp(path)
        cache_key = f"{path}|{'1' if skip_engram else '0'}"
        if stamp is not None:
            entry = size_cache.get(cache_key)
            if (
                isinstance(entry, dict)
                and entry.get("mtime_ns") == stamp
                and isinstance(entry.get("size_gib"), (int, float))
            ):
                return float(entry["size_gib"])
        total = 0
        seen_inodes = set()
        try:
            for root, _, files in os.walk(path, followlinks=False):
                for fname in files:
                    if skip_engram and fname.startswith("engram-") and fname.endswith(".safetensors"):
                        continue
                    fp = os.path.join(root, fname)
                    try:
                        st = os.stat(fp)
                        key = (st.st_dev, st.st_ino)
                        if key in seen_inodes:
                            continue
                        seen_inodes.add(key)
                        total += st.st_size
                    except OSError:
                        pass
        except OSError:
            pass
        sz = round(total / (1024 ** 3), 1)
        if stamp is not None:
            size_cache[cache_key] = {"mtime_ns": stamp, "size_gib": sz}
            size_cache_dirty = True
        return sz

    def darkbloom_servable(path: str, mid: str, enabled: List[str]) -> bool:
        if mid in enabled:
            return True
        snaps_root = os.path.join(path, "snapshots")
        snaps = []
        if os.path.isdir(snaps_root):
            try:
                snaps = [os.path.join(snaps_root, s) for s in os.listdir(snaps_root)]
            except OSError:
                snaps = []
        cfg_path = None
        for s in snaps:
            if os.path.isfile(os.path.join(s, ".darkbloom-manifest.json")):
                return True
            if cfg_path is None and os.path.isfile(os.path.join(s, "config.json")):
                cfg_path = os.path.join(s, "config.json")
        if cfg_path is None and not snaps and os.path.isfile(os.path.join(path, "config.json")):
            cfg_path = os.path.join(path, "config.json")
        if cfg_path is None:
            return False
        try:
            with open(cfg_path, "r", encoding="utf-8") as f:
                cfg = json.load(f)
        except Exception:
            return False
        text_cfg = cfg.get("text_config") if isinstance(cfg.get("text_config"), dict) else {}
        mtype = str(cfg.get("model_type") or text_cfg.get("model_type") or "").lower()
        archs = [str(a).lower() for a in (cfg.get("architectures") or [])]
        if not mtype and not archs:
            return False
        if any(m in mtype for m in NON_LLM_MARKERS):
            return False
        if any(any(m in a for m in NON_LLM_MARKERS) for a in archs):
            return False
        return bool(text_cfg) or any(
            a.endswith("forcausallm") or a.endswith("forconditionalgeneration") or a.endswith("lmheadmodel")
            for a in archs
        )

    db_enabled = read_darkbloom_enabled(db_cfg) if "darkbloom" in target_engines else []

    def discover_darkbloom() -> List[dict]:
        hub = os.path.join(home, ".cache/huggingface/hub")
        items: Dict[str, dict] = {}
        if os.path.isdir(hub):
            for entry in sorted(os.listdir(hub)):
                if not entry.startswith("models--"):
                    continue
                mid = entry[len("models--"):].replace("--", "/", 1)
                low = mid.lower()
                if any(h in low for h in NON_LLM_HINTS):
                    continue
                p = os.path.join(hub, entry)
                if not darkbloom_servable(p, mid, db_enabled):
                    continue
                sz = dir_size_gib(p)
                if sz < 0.5 and mid not in db_enabled:
                    continue
                items[mid] = {"id": mid, "name": short_model_name(mid), "path": p, "size_gib": sz}
        for mid in db_enabled:
            if mid not in items:
                items[mid] = {"id": mid, "name": short_model_name(mid), "path": "", "size_gib": 0.0}
        return sorted(items.values(), key=lambda x: x["name"].lower())

    def discover_flat(base_dir: str) -> List[dict]:
        out: List[dict] = []
        if not base_dir or not os.path.isdir(base_dir):
            return out
        for entry in sorted(os.listdir(base_dir)):
            if entry.startswith("."):
                continue
            p = os.path.join(base_dir, entry)
            if os.path.isdir(p) and os.path.isfile(os.path.join(p, "config.json")):
                out.append({"id": entry, "name": short_model_name(entry), "path": p, "size_gib": dir_size_gib(p)})
        return out

    def discover_sushi(base_dir: str) -> List[dict]:
        out: List[dict] = []
        if not base_dir or not os.path.isdir(base_dir):
            return out
        for entry in sorted(os.listdir(base_dir)):
            if entry.startswith("."):
                continue
            p1 = os.path.join(base_dir, entry)
            if not os.path.isdir(p1):
                continue
            if os.path.isfile(os.path.join(p1, "config.json")):
                out.append(
                    {"id": entry, "name": short_model_name(entry), "path": p1, "size_gib": dir_size_gib(p1, skip_engram=True)}
                )
                continue
            for sub in sorted(os.listdir(p1)):
                if sub.startswith("."):
                    continue
                p2 = os.path.join(p1, sub)
                if os.path.isdir(p2) and os.path.isfile(os.path.join(p2, "config.json")):
                    mid = f"{entry}/{sub}"
                    out.append(
                        {"id": mid, "name": short_model_name(mid), "path": p2, "size_gib": dir_size_gib(p2, skip_engram=True)}
                    )
        return out

    def discover_splash(s_mdir: str, o_mdir: str) -> List[dict]:
        items: Dict[str, dict] = {}
        resolved_dir = os.path.join(home, "Library/Application Support/Splash/models/.resolved")
        if os.path.isdir(resolved_dir):
            for entry in sorted(os.listdir(resolved_dir)):
                mj = os.path.join(resolved_dir, entry, "model.json")
                if not os.path.isfile(mj):
                    continue
                try:
                    with open(mj, "r", encoding="utf-8") as f:
                        data = json.load(f)
                except Exception:
                    continue
                model_ref = str(data.get("model") or "").strip()
                if not model_ref or model_ref.startswith(("omlx/", "local/")):
                    continue
                files = data.get("files") if isinstance(data.get("files"), dict) else {}
                if model_ref.startswith("/"):
                    if not os.path.exists(model_ref):
                        continue
                    mid = os.path.basename(model_ref.rstrip("/"))
                    sz = (
                        dir_size_gib(model_ref)
                        if os.path.isdir(model_ref)
                        else round(os.path.getsize(model_ref) / (1024 ** 3), 1)
                    )
                    items[mid] = {"id": mid, "name": short_model_name(mid), "path": model_ref, "size_gib": sz}
                else:
                    total_bytes = sum(int(v.get("bytes") or 0) for v in files.values() if isinstance(v, dict))
                    sz = round(total_bytes / (1024 ** 3), 1)
                    items[model_ref] = {"id": model_ref, "name": short_model_name(model_ref), "path": "", "size_gib": sz}

        if s_mdir and os.path.isdir(s_mdir):
            for entry in sorted(os.listdir(s_mdir)):
                if entry.startswith("."):
                    continue
                p1 = os.path.join(s_mdir, entry)
                if os.path.isfile(p1) and entry.lower().endswith(".gguf"):
                    mid = entry[:-5]
                    if mid not in items:
                        items[mid] = {
                            "id": mid,
                            "name": short_model_name(mid),
                            "path": p1,
                            "size_gib": round(os.path.getsize(p1) / (1024 ** 3), 1),
                        }
                    continue
                if not os.path.isdir(p1):
                    continue
                if os.path.isfile(os.path.join(p1, "config.json")) or any(
                    f.lower().endswith(".gguf") for f in os.listdir(p1)
                ):
                    if entry not in items:
                        items[entry] = {"id": entry, "name": short_model_name(entry), "path": p1, "size_gib": dir_size_gib(p1)}
                    continue
                for sub in sorted(os.listdir(p1)):
                    if sub.startswith("."):
                        continue
                    p2 = os.path.join(p1, sub)
                    if os.path.isdir(p2) and (
                        os.path.isfile(os.path.join(p2, "config.json"))
                        or any(f.lower().endswith(".gguf") for f in os.listdir(p2))
                    ):
                        mid = f"{entry}/{sub}"
                        if mid not in items:
                            items[mid] = {"id": mid, "name": short_model_name(mid), "path": p2, "size_gib": dir_size_gib(p2)}

        if o_mdir and os.path.isdir(o_mdir):
            for entry in sorted(os.listdir(o_mdir)):
                if entry.startswith(".") or entry in items:
                    continue
                p = os.path.join(o_mdir, entry)
                cfg_path = os.path.join(p, "config.json")
                if not os.path.isfile(cfg_path):
                    continue
                try:
                    with open(cfg_path, "r", encoding="utf-8") as f:
                        cfg = json.load(f)
                    mtype = str(cfg.get("model_type") or (cfg.get("text_config") or {}).get("model_type") or "").lower()
                except Exception:
                    mtype = ""
                if mtype in SPLASH_MODEL_TYPES:
                    items[entry] = {"id": entry, "name": short_model_name(entry), "path": p, "size_gib": dir_size_gib(p)}

        return sorted(items.values(), key=lambda x: x["name"].lower())

    sushi_dir = os.path.join(home, ".sushi/models")
    tf_dir = os.path.join(home, "models")
    mlx_dir = os.path.join(home, ".mlx-serve/models")
    hub_dir = os.path.join(home, ".cache/huggingface/hub")
    splash_resolved = os.path.join(home, "Library/Application Support/Splash/models/.resolved")

    omlx_dir = os.path.expanduser(omlx_dir) if omlx_dir else ""
    splash_dir = os.path.expanduser(splash_dir) if splash_dir else ""
    db_cfg = os.path.expanduser(db_cfg) if db_cfg else ""

    engine_fingerprints = {
        "darkbloom": lambda: _shallow_dir_fingerprint([hub_dir, db_cfg], depth=2, hf_mode=True),
        "omlx": lambda: _shallow_dir_fingerprint([omlx_dir], depth=1),
        "splash": lambda: _shallow_dir_fingerprint([splash_resolved, splash_dir, omlx_dir], depth=2),
        "sushi": lambda: _shallow_dir_fingerprint([sushi_dir], depth=2),
        "tensorfold": lambda: _shallow_dir_fingerprint([tf_dir], depth=1),
        "mlx": lambda: _shallow_dir_fingerprint([mlx_dir], depth=1),
    }
    engine_scanners = {
        "darkbloom": discover_darkbloom,
        "omlx": lambda: discover_flat(omlx_dir),
        "splash": lambda: discover_splash(splash_dir, omlx_dir),
        "sushi": lambda: discover_sushi(sushi_dir),
        "tensorfold": lambda: discover_flat(tf_dir),
        "mlx": lambda: discover_flat(mlx_dir),
    }

    def _external_paths_valid(cached_models: List[dict]) -> bool:
        for m in cached_models:
            p = m.get("path") if isinstance(m, dict) else ""
            if p and not os.path.exists(p):
                return False
        return True

    available: Dict[str, List[dict]] = {}
    for eng in target_engines:
        fp = engine_fingerprints[eng]() if catalog_cache_file else None
        cached_entry = cat_cache.get(eng) if (catalog_cache_file and isinstance(cat_cache.get(eng), dict)) else None
        if (
            cached_entry
            and fp is not None
            and cached_entry.get("stamp") == fp
            and isinstance(cached_entry.get("models"), list)
            and (eng != "splash" or _external_paths_valid(cached_entry["models"]))
        ):
            available[eng] = cached_entry["models"]
        else:
            models = engine_scanners[eng]()
            available[eng] = models
            if catalog_cache_file and fp is not None:
                cat_cache[eng] = {"stamp": fp, "models": models}
                cat_cache_dirty = True

    saved: Dict[str, list] = {}
    if sel_file:
        try:
            with open(sel_file, "r", encoding="utf-8") as f:
                data = json.load(f)
                if isinstance(data, dict):
                    saved = data
        except Exception:
            pass

    selected: Dict[str, List[str]] = {}
    for eng, list_items in available.items():
        valid_ids = {m["id"] for m in list_items}
        cur = saved.get(eng)
        if isinstance(cur, list):
            cur = [m for m in cur if m in valid_ids]
        else:
            cur = []
        if not cur:
            if eng == "darkbloom":
                cur = [m for m in db_enabled if m in valid_ids] or [m["id"] for m in list_items]
            elif list_items:
                pref = next((m["id"] for m in list_items if "Abliterated" in m["id"]), list_items[0]["id"])
                cur = [pref]
        selected[eng] = cur

    if size_cache_dirty and size_cache_file:
        _atomic_write_json(size_cache_file, size_cache)
    if cat_cache_dirty and catalog_cache_file:
        _atomic_write_json(catalog_cache_file, {"version": CATALOG_CACHE_VERSION, "engines": cat_cache})

    return {"available": available, "selected": selected}


def set_engine_models(eng: str, csv: str, sel_file: str, db_cfg: str) -> List[str]:
    models = [m.strip() for m in csv.split(",") if m.strip()]
    data = {}
    try:
        with open(sel_file, "r", encoding="utf-8") as f:
            loaded = json.load(f)
            if isinstance(loaded, dict):
                data = loaded
    except Exception:
        pass
    if models:
        data[eng] = models
    else:
        data.pop(eng, None)
    _atomic_write_json(sel_file, data, indent=2)

    if eng == "darkbloom" and models and db_cfg and os.path.isfile(db_cfg):
        with open(db_cfg, "r", encoding="utf-8") as f:
            raw = f.read()
        arr = "[ " + ", ".join(f"'{m}'" for m in models) + " ]"
        new_raw, count = re.subn(
            r"(^\s*enabled_models\s*=\s*)\[[^\]]*\]",
            lambda m: m.group(1) + arr,
            raw,
            count=1,
            flags=re.M,
        )
        if count > 0 and new_raw != raw:
            _atomic_write_text(db_cfg, new_raw)
    return models


def estimate_engine_gib(
    engine: str,
    available_models: Dict[str, List[dict]],
    selected_models: Dict[str, List[str]],
    co_serving: bool = False,
    total_ram_gib: Optional[float] = None,
) -> float:
    """Unified RAM/GPU budget estimate (matches Swift Status.estimatedEngineBudgetGiB)."""
    spec = ENGINE_SPECS.get(engine)
    avail = {m.get("id"): float(m.get("size_gib") or 0.0) for m in (available_models.get(engine) or [])}
    sel = selected_models.get(engine) or []
    weights = sum(avail.get(mid, 0.0) for mid in sel)
    if weights > 0:
        overhead = spec.overhead_gib(co_serving) if spec else 18.0
        return weights + overhead
    if spec is not None:
        if total_ram_gib is not None:
            return min(spec.fallback_budget_gib, total_ram_gib * 0.85)
        return spec.fallback_budget_gib
    return min((total_ram_gib or 64.0) * 0.45, 65.0)


# ---------------------------------------------------------------------------
# Full snapshots (`status --json [--light]` and `procs --json`)
# ---------------------------------------------------------------------------

def build_status_snapshot(home: str, env: Dict[str, str], light: bool = False) -> dict:
    uid = os.getuid()
    port_info = discover_static_ports(home, env)
    mlx_port = port_info["mlx"]
    tf_port = port_info["tensorfold"]
    sushi_port = port_info["sushi"]
    omlx_port = port_info["omlx"]
    db_port = port_info["darkbloom"]
    splash_port_default = port_info["splash"]
    splash_port_fixed = port_info["splash_port_fixed"]
    omlx_mdir = port_info["omlx_model_dir"]
    router_port = int_or(env.get("ROUTER_PORT") or env.get("SERVE_MODE_ROUTER_PORT"), 11230)

    db_cfg = env.get("DARKBLOOM_CONFIG", os.path.join(home, ".config/darkbloom/provider.toml"))
    splash_mdir = env.get("SPLASH_MODEL_DIR") or os.path.join(home, ".splash/models")
    sel_file = env.get("SELECTED_MODELS_FILE", os.path.join(home, ".local/state/serve-mode/selected-models.json"))
    size_cache_file = env.get(
        "MODEL_SIZES_CACHE_FILE", os.path.join(home, ".local/state/serve-mode/model-sizes-cache.json")
    )

    res: Dict[str, object] = {}

    def _run(k: str, fn, *args):
        res[k] = fn(*args)

    tasks = [
        ("vm", run_out, ["vm_stat"]),
        ("sys", run_out, ["sysctl", "-n", "kern.memorystatus_vm_pressure_level", "iogpu.wired_limit_mb"]),
        ("ps", run_out, ["ps", "-axww", "-o", "pid=,ppid=,rss=,args="]),
        ("ls", run_out, ["lsappinfo", "list"]),
        ("router", probe_http, router_port, "/router/status", 0.6),
        ("mlx", probe_http, mlx_port, "/v1/models", 0.6),
        ("tf", probe_http, tf_port, "/v1/models", 0.6),
        ("sushi", probe_http, sushi_port, "/v1/models", 0.6),
        ("omlx", probe_http, omlx_port, "/v1/models", 0.6),
    ]
    if not light:
        tasks.append(("models", discover_models_catalog, home, db_cfg, sel_file, size_cache_file, omlx_mdir, splash_mdir))
    if splash_port_default != omlx_port:
        tasks.append(("splash", probe_http, splash_port_default, "/v1/models", 0.6))

    threads = [threading.Thread(target=_run, args=t) for t in tasks]
    for t in threads:
        t.start()
    for t in threads:
        t.join()

    vm = str(res["vm"])
    sys_lines = [x.strip() for x in str(res["sys"]).splitlines()]
    ps_out = str(res["ps"])
    ls_out = str(res["ls"])
    catalog = res.get("models") if not light else None
    router_ok, router_body = res["router"]  # type: ignore[misc]
    mlx_ans, mlx_body = res["mlx"]  # type: ignore[misc]
    tf_srv, tf_body = res["tf"]  # type: ignore[misc]
    sushi_ans, sushi_body = res["sushi"]  # type: ignore[misc]
    omlx_ans, omlx_body = res["omlx"]  # type: ignore[misc]
    if "splash" in res:
        splash_default_ans, splash_default_body = res["splash"]  # type: ignore[misc]
    else:
        splash_default_ans, splash_default_body = omlx_ans, omlx_body

    mem = parse_vm_stat(vm)
    lvl = sys_lines[0] if len(sys_lines) > 0 else ""
    pressure = {"4": "critical", "2": "warn"}.get(lvl, "normal")
    metal_mb = int(sys_lines[1]) if len(sys_lines) > 1 and sys_lines[1].isdigit() else 0

    running_bids, gui_bundle_paths, _, _ = parse_lsappinfo(ls_out)
    pp_map, rss_map, cmd_map, pids_order = parse_ps_basic(ps_out)

    mem_eng = {k: 0.0 for k in ENGINE_ORDER}
    splash_standalone_pids: List[int] = []
    db_proc = tf_proc = sushi_proc = omlx_proc = False

    for p in pids_order:
        a = cmd_map[p]
        eng = classify_engine_process(p, a, pp_map, cmd_map)
        if eng:
            fp_gib, _, _, _ = process_mem_gib(p, rss_map[p])
            mem_eng[eng] += fp_gib
            if eng == "darkbloom" and DB_START_RX.search(a):
                db_proc = True
            elif eng == "omlx" and OMLX_RUN_RX.search(a):
                omlx_proc = True
            elif eng == "splash":
                splash_standalone_pids.append(p)
            elif eng == "sushi" and SUSHI_RUN_RX.search(a):
                sushi_proc = True
            elif eng == "tensorfold" and TF_RUN_RX.search(a):
                tf_proc = True

    eng_mem_json = {k: round(v, 1) for k, v in mem_eng.items()}

    heavy_val = float_or(env.get("HEAVY_GIB"), 4.0)
    heavy_jobs = detect_heavy_jobs(pp_map, rss_map, cmd_map, pids_order, gui_bundle_paths, heavy_val)

    splash_port = resolve_live_splash_port(home, splash_port_default, splash_port_fixed, pp_map, cmd_map)
    splash_app_running = "ai.inco.splash" in running_bids
    splash_body = b""
    # Guard port collisions between oMLX and standalone Splash: attribute the shared port
    # strictly to whichever engine owns a live process on it.
    if splash_port == omlx_port:
        if omlx_proc and not splash_standalone_pids:
            splash_ans = False
        elif splash_standalone_pids and not omlx_proc:
            if splash_port != splash_port_default:
                splash_ans, splash_body = probe_http(splash_port, "/v1/models", 0.6)
            else:
                splash_ans = bool(splash_default_ans)
                splash_body = splash_default_body
            omlx_ans = False
            omlx_body = b""
        elif not splash_app_running and not splash_standalone_pids:
            splash_ans = False
        elif splash_port != splash_port_default:
            splash_ans, splash_body = probe_http(splash_port, "/v1/models", 0.6)
        else:
            splash_ans = bool(splash_default_ans)
            splash_body = splash_default_body
    elif splash_port != splash_port_default:
        splash_ans, splash_body = probe_http(splash_port, "/v1/models", 0.6)
    else:
        splash_ans = bool(splash_default_ans)
        splash_body = splash_default_body
    splash_run = bool(splash_ans or splash_app_running or splash_standalone_pids)

    db_run = db_proc
    if not db_run:
        try:
            with open(os.path.join(home, ".darkbloom/provider.pid"), "r", encoding="utf-8") as f:
                dpid = int(f.read().strip())
            if dpid in cmd_map and "darkbloom" in cmd_map[dpid] and "start" in cmd_map[dpid]:
                db_run = True
        except Exception:
            pass

    db_loaded: List[str] = []
    if db_run:
        try:
            with open(os.path.join(home, ".darkbloom/loaded-models.json"), "r", encoding="utf-8") as f:
                ld = json.load(f)
            if isinstance(ld, dict) and isinstance(ld.get("models"), list):
                db_loaded = ld["models"]
        except Exception:
            pass

    tf_run = bool(tf_srv or ("dev.tensorfold.studio" in running_bids) or tf_proc)
    sushi_run = bool(sushi_ans or sushi_proc)
    omlx_run = bool(omlx_ans or omlx_proc)
    dual_active = bool(db_run and omlx_ans)

    installed = detect_installed_engines(home, env)

    r_run = False
    r_swap = False
    r_to = None
    r_flight = 0
    active_models: List[str] = []
    backend_models: Dict[str, List[str]] = {}
    if router_ok and router_body:
        try:
            rj = json.loads(router_body.decode("utf-8", errors="replace"))
            if isinstance(rj, dict):
                r_run = True
                r_swap = bool(rj.get("auto_swap", False))
                r_to = rj.get("swapping_to", None)
                r_flight = int(rj.get("in_flight") or 0)
                am = set()
                for b in rj.get("active_backends") or []:
                    if not isinstance(b, dict):
                        continue
                    bname = b.get("name")
                    bmods = b.get("models") or []
                    if bname:
                        backend_models["mlx" if bname == "mlx-serve" else bname] = bmods
                    for bm in bmods:
                        am.add(bm)
                active_models = sorted(am)
        except Exception:
            pass

    direct_bodies = (
        ("mlx", bool(mlx_ans), mlx_body),
        ("tensorfold", bool(tf_srv), tf_body),
        ("sushi", bool(sushi_ans), sushi_body),
        ("omlx", bool(omlx_ans), omlx_body),
        ("splash", bool(splash_ans), splash_body),
    )
    am_set = set(active_models)
    for eng_id, is_ans, raw_body in direct_bodies:
        if is_ans and not backend_models.get(eng_id):
            parsed_ids = _parse_models_ids(raw_body)
            if parsed_ids:
                backend_models[eng_id] = parsed_ids
                am_set.update(parsed_ids)
    if backend_models.get("splash"):
        deduped = _normalize_splash_models(backend_models["splash"])
        removed = set(backend_models["splash"]) - set(deduped)
        backend_models["splash"] = deduped
        am_set -= removed
        am_set.update(deduped)
    if am_set:
        active_models = sorted(am_set)

    mode = "off"
    try:
        with open(env.get("MODE_FILE", ""), "r", encoding="utf-8") as f:
            mval = f.read().strip()
            if mval:
                mode = mval
    except Exception:
        pass

    quit_cnt = 0
    try:
        with open(env.get("QUIT_LIST", ""), "r", encoding="utf-8") as f:
            quit_cnt = sum(1 for ln in f if ln.strip())
    except Exception:
        pass

    sm_ver = "0.4.2"
    try:
        vpath = os.path.join(env.get("SCRIPT_DIR", os.path.dirname(os.path.realpath(__file__))), "..", "VERSION")
        with open(vpath, "r", encoding="utf-8") as f:
            v = f.read().strip()
            if v:
                sm_ver = v
    except Exception:
        pass

    auto_upd = True
    try:
        with open(env.get("AUTO_UPDATE_FILE", ""), "r", encoding="utf-8") as f:
            if f.read().strip() in ("off", "0", "false"):
                auto_upd = False
    except Exception:
        pass

    return {
        "version": sm_ver,
        "auto_update": auto_upd,
        "mode": mode,
        "darkbloom_running": db_run,
        "darkbloom_loaded_models": db_loaded,
        "mlx_answering": bool(mlx_ans),
        "tensorfold_running": tf_run,
        "tensorfold_serving": bool(tf_srv),
        "sushi_running": sushi_run,
        "sushi_answering": bool(sushi_ans),
        "omlx_running": omlx_run,
        "omlx_answering": bool(omlx_ans),
        "splash_running": splash_run,
        "splash_answering": bool(splash_ans),
        "dual_active": dual_active,
        "quit_apps_count": quit_cnt,
        "installed_engines": installed,
        "engine_ports": {
            "darkbloom": db_port,
            "omlx": omlx_port,
            "splash": splash_port,
            "sushi": sushi_port,
            "tensorfold": tf_port,
            "mlx": mlx_port,
        },
        "engine_specs": {k: ENGINE_SPECS[k].to_dict() for k in ENGINE_ORDER},
        "router_running": r_run,
        "router_port": router_port,
        "router_auto_swap": r_swap,
        "router_swapping_to": r_to,
        "router_in_flight": r_flight,
        "active_models": active_models,
        "backend_models": backend_models,
        "engine_mem_gib": eng_mem_json,
        "available_models": catalog["available"] if isinstance(catalog, dict) else None,
        "selected_models": catalog["selected"] if isinstance(catalog, dict) else None,
        "mem_used_gib": mem["used_gib"],
        "mem_free_gib": mem["free_gib"],
        "mem_wired_gib": mem["wired_gib"],
        "mem_apps_gib": mem["apps_gib"],
        "mem_compressed_gib": mem["compressed_gib"],
        "mem_cached_gib": mem["cached_gib"],
        "mem_pressure": pressure,
        "metal_wired_limit_mb": metal_mb,
        "heavy_gib": heavy_val,
        "heavy_jobs": heavy_jobs,
    }


_GENERIC_SCRIPTS = {"main.py", "__main__.py", "app.py", "server.py", "run.py", "cli.py", "index.js", "server.js", "server.cjs", "cli.ts"}


def _short_proc_name(args: str) -> str:
    parts = args.split()
    if not parts:
        return "process"
    exe = os.path.basename(parts[0])
    is_interpreter = exe in ("node", "ruby", "zsh", "bash", "sh") or bool(
        re.match(r"^python(\d+(?:\.\d+)*)?$", exe)
    )
    if is_interpreter and len(parts) > 1:
        for p in parts[1:5]:
            if not p.startswith("-"):
                script = os.path.basename(p)
                if script:
                    parent = os.path.basename(os.path.dirname(p))
                    if script in _GENERIC_SCRIPTS and parent and parent not in (".", "/", "bin", "src"):
                        return f"{exe} · {parent}/{script}"
                    return f"{exe} · {script}"
    return exe


def _format_mem_hint(fp_gib: float, res_gib: float, wired_gib: float) -> str:
    """Concise suffix when a process holds significant Metal/GPU, wired, or compressed memory."""
    if wired_gib >= 0.5:
        return f" · {wired_gib:.1f} GB wired"
    off_rss = fp_gib - res_gib
    if off_rss >= 1.0 and fp_gib >= 2.0:
        return f" · {off_rss:.1f} GB GPU/comp"
    return ""


def build_procs_snapshot(keep_apps: Set[str], heavy_gib: float = 4.0) -> dict:
    uid = os.getuid()
    max_cpu_pct = 100.0 * float(os.cpu_count() or 1)
    res: Dict[str, str] = {}

    def _fetch(k: str, cmd: Sequence[str]):
        res[k] = run_out(cmd)

    threads = [
        threading.Thread(
            target=_fetch,
            args=("sys", ["sysctl", "-n", "hw.memsize", "kern.memorystatus_vm_pressure_level", "iogpu.wired_limit_mb"]),
        ),
        threading.Thread(target=_fetch, args=("vm", ["vm_stat"])),
        threading.Thread(target=_fetch, args=("ls", ["lsappinfo", "list"])),
        threading.Thread(
            target=_fetch,
            args=("ps", ["ps", "-axww", "-o", "pid=,ppid=,uid=,rss=,pcpu=,etime=,args="]),
        ),
    ]
    for t in threads:
        t.start()
    for t in threads:
        t.join()

    sys_lines = [x.strip() for x in res["sys"].splitlines()]
    total_bytes = int(sys_lines[0]) if len(sys_lines) > 0 and sys_lines[0].isdigit() else 0
    total_gib = round(total_bytes / (1024 ** 3), 1)
    lvl = sys_lines[1] if len(sys_lines) > 1 else ""
    pressure = {"4": "critical", "2": "warn"}.get(lvl, "normal")
    metal_limit_mb = int(sys_lines[2]) if len(sys_lines) > 2 and sys_lines[2].isdigit() else 0

    mem = parse_vm_stat(res["vm"])
    _, _, apps_by_path, apps_meta = parse_lsappinfo(res["ls"], keep_apps=keep_apps)
    sorted_bundle_paths = sorted(apps_by_path.keys(), key=len, reverse=True)

    rows = []
    pp_map: Dict[int, int] = {}
    cmd_map: Dict[int, str] = {}
    for line in res["ps"].splitlines():
        m = re.match(r"^\s*(\d+)\s+(\d+)\s+(\d+)\s+(\d+)\s+([0-9.,]+)\s+(\S+)\s+(.*)$", line)
        if not m:
            continue
        pid = int(m.group(1))
        pp_map[pid] = int(m.group(2))
        proc_uid = int(m.group(3))
        cmd_map[pid] = m.group(7).strip()
        rows.append((pid, proc_uid, int(m.group(4)), float(m.group(5).replace(",", ".")), m.group(6), cmd_map[pid]))

    groups: Dict[str, dict] = {}
    standalone: List[dict] = []
    self_pid = os.getpid()

    for pid, proc_uid, rss_kib, cpu, etime, args in rows:
        if pid == self_pid:
            continue
        fp_gib, res_gib, wired_gib, peak_gib = process_mem_gib(pid, rss_kib, use_rusage=(proc_uid == uid))

        eng_key = classify_engine_process(pid, args, pp_map, cmd_map)
        if eng_key:
            spec = ENGINE_SPECS[eng_key]
            gid = f"engine:{eng_key}"
            g = groups.setdefault(
                gid,
                {
                    "id": gid,
                    "kind": "engine",
                    "name": spec.display_name,
                    "engine": eng_key,
                    "bundle_id": spec.bundle_id,
                    "bundle_path": apps_meta.get(spec.bundle_id, {}).get("bundle_path") if spec.bundle_id else None,
                    "pid": pid,
                    "pids": [],
                    "proc_count": 0,
                    "rss_gib": 0.0,
                    "resident_gib": 0.0,
                    "wired_gib": 0.0,
                    "peak_gib": 0.0,
                    "cpu_pct": 0.0,
                    "protected": False,
                    "is_heavy": False,
                    "command": args[:200],
                    "max_fp": -1.0,
                },
            )
            g["pids"].append(pid)
            g["proc_count"] += 1
            g["rss_gib"] += fp_gib
            g["resident_gib"] += res_gib
            g["wired_gib"] += wired_gib
            g["peak_gib"] = max(g["peak_gib"], peak_gib)
            g["cpu_pct"] += cpu
            if fp_gib > g["max_fp"]:
                g["max_fp"] = fp_gib
                g["pid"] = pid
                g["command"] = args[:200]
            continue

        matched_bid = None
        if proc_uid == uid:
            for bp in sorted_bundle_paths:
                if args.startswith(bp + "/") or args == bp:
                    matched_bid = apps_by_path[bp]
                    break

        if matched_bid:
            meta = apps_meta[matched_bid]
            gid = f"app:{matched_bid}"
            g = groups.setdefault(
                gid,
                {
                    "id": gid,
                    "kind": "app",
                    "name": meta["name"],
                    "engine": None,
                    "bundle_id": matched_bid,
                    "bundle_path": meta["bundle_path"],
                    "pid": pid,
                    "pids": [],
                    "proc_count": 0,
                    "rss_gib": 0.0,
                    "resident_gib": 0.0,
                    "wired_gib": 0.0,
                    "peak_gib": 0.0,
                    "cpu_pct": 0.0,
                    "protected": meta["protected"],
                    "is_heavy": False,
                    "command": args[:200],
                    "max_fp": -1.0,
                },
            )
            g["pids"].append(pid)
            g["proc_count"] += 1
            g["rss_gib"] += fp_gib
            g["resident_gib"] += res_gib
            g["wired_gib"] += wired_gib
            g["peak_gib"] = max(g["peak_gib"], peak_gib)
            g["cpu_pct"] += cpu
            if fp_gib > g["max_fp"]:
                g["max_fp"] = fp_gib
                g["pid"] = pid
                g["command"] = args[:200]
            continue

        is_other_uid = proc_uid != uid
        is_sys_path = args.startswith("/System/") or args.startswith("/usr/libexec/")
        if fp_gib < 0.05:
            continue
        if (is_sys_path or is_other_uid) and fp_gib < 0.25:
            continue

        is_protected = (
            is_other_uid
            or is_sys_path
            or "serve-mode-router" in args
            or "ServeMode.app" in args
        )
        is_agent = bool(re.match(r"^(omp|.*/omp)(\s|$)", args)) or "/Application Support/OpenBot/provider-runtimes/" in args
        is_heavy = (not is_sys_path) and (not is_agent) and ("serve-mode-router" not in args) and ("ServeMode.app" not in args) and (fp_gib >= heavy_gib)
        hint = _format_mem_hint(fp_gib, res_gib, wired_gib)
        uid_note = " · system" if is_other_uid else ""
        standalone.append(
            {
                "id": f"pid:{pid}",
                "kind": "job" if is_heavy else "process",
                "name": _short_proc_name(args),
                "detail": f"pid {pid} · up {etime}{uid_note}{hint}",
                "engine": None,
                "bundle_id": None,
                "bundle_path": None,
                "pid": pid,
                "pids": [pid],
                "proc_count": 1,
                "rss_gib": round(fp_gib, 2),
                "resident_gib": round(res_gib, 2),
                "wired_gib": round(wired_gib, 2),
                "peak_gib": round(peak_gib, 2),
                "cpu_pct": round(min(cpu, max_cpu_pct), 1),
                "protected": is_protected,
                "is_heavy": is_heavy,
                "command": args[:240],
            }
        )

    items: List[dict] = []
    for g in groups.values():
        g.pop("max_fp", None)
        fp_val = g["rss_gib"]
        res_val = g["resident_gib"]
        wired_val = g["wired_gib"]
        g["rss_gib"] = round(fp_val, 2)
        g["resident_gib"] = round(res_val, 2)
        g["wired_gib"] = round(wired_val, 2)
        g["peak_gib"] = round(max(g["peak_gib"], fp_val), 2)
        g["cpu_pct"] = round(min(g["cpu_pct"], max_cpu_pct), 1)
        if g["kind"] == "app" and g["rss_gib"] < 0.03:
            continue
        hint = _format_mem_hint(fp_val, res_val, wired_val)
        if g["kind"] == "engine":
            g["detail"] = f"LLM engine · {g['proc_count']} proc" + ("s" if g["proc_count"] != 1 else "") + hint
        else:
            suffix = " · protected" if g["protected"] else ""
            g["detail"] = f"{g['proc_count']} proc" + ("s" if g["proc_count"] != 1 else "") + suffix + hint
        items.append(g)

    items.extend(standalone)
    items.sort(key=lambda x: (-x["rss_gib"], x["name"].lower()))
    items = items[:60]

    return {
        "memory": {
            "total_gib": total_gib,
            "used_gib": mem["used_gib"],
            "wired_gib": mem["wired_gib"],
            "apps_gib": mem["apps_gib"],
            "compressed_gib": mem["compressed_gib"],
            "cached_gib": mem["cached_gib"],
            "free_gib": mem["free_gib"],
            "pressure": pressure,
            "metal_wired_limit_mb": metal_limit_mb,
        },
        "items": items,
    }


# ---------------------------------------------------------------------------
# CLI entrypoint for `bin/serve-mode`
# ---------------------------------------------------------------------------

def _cli(argv: Sequence[str]) -> int:
    if not argv:
        sys.stderr.write("usage: serve_mode_core.py <ports|splash-pids|models|selected|set-models|installed|engine-mem|status|procs>\n")
        return 2

    cmd = argv[0]
    args = list(argv[1:])
    env = dict(os.environ)
    home = os.path.expanduser("~")
    db_cfg = env.get("DARKBLOOM_CONFIG") or env.get("DARKBLOOM_CFG") or os.path.join(
        home, ".config/darkbloom/provider.toml"
    )
    sel_file = env.get("SELECTED_MODELS_FILE") or env.get("SELECTED_FILE") or os.path.join(
        home, ".local/state/serve-mode/selected-models.json"
    )
    size_cache = env.get("MODEL_SIZES_CACHE_FILE") or env.get("SIZE_CACHE_FILE") or os.path.join(
        home, ".local/state/serve-mode/model-sizes-cache.json"
    )

    if cmd == "ports":
        info = discover_ports(home, env)
        print(
            f"{info['mlx']}\t{info['tensorfold']}\t{info['sushi']}\t"
            f"{info['omlx']}\t{info['splash']}\t{info['darkbloom']}\t{info['omlx_model_dir']}"
        )
        return 0

    if cmd == "splash-pids":
        use_stdin = "--stdin" in args
        pos = [a for a in args if a != "--stdin"]
        owner = pos[0] if pos else "standalone"
        ps_out = sys.stdin.read() if use_stdin else None
        for pid in splash_pids_by_owner(owner, ps_out=ps_out):
            print(pid)
        return 0

    if cmd == "models":
        eng_filter = None
        if "--engine" in args:
            idx = args.index("--engine")
            if idx + 1 < len(args):
                eng_filter = [e.strip() for e in args[idx + 1].split(",") if e.strip()]
        omlx_mdir = env.get("OMLX_MDIR") or env.get("OMLX_MODEL_DIR") or discover_static_ports(home, env)["omlx_model_dir"]
        splash_mdir = env.get("SPLASH_MDIR") or env.get("SPLASH_MODEL_DIR") or os.path.join(home, ".splash/models")
        print(
            json.dumps(
                discover_models_catalog(
                    home, db_cfg, sel_file, size_cache, omlx_mdir, splash_mdir, engines=eng_filter
                )
            )
        )
        return 0

    if cmd == "selected":
        if not args:
            return 2
        eng = args[0]
        mode = args[1] if len(args) > 1 else "--ids"
        omlx_mdir = env.get("OMLX_MDIR") or env.get("OMLX_MODEL_DIR") or discover_static_ports(home, env)["omlx_model_dir"]
        splash_mdir = env.get("SPLASH_MDIR") or env.get("SPLASH_MODEL_DIR") or os.path.join(home, ".splash/models")
        cat = discover_models_catalog(home, db_cfg, sel_file, size_cache, omlx_mdir, splash_mdir, engines=[eng])
        sel_ids = cat["selected"].get(eng, [])
        if mode == "--ids":
            for mid in sel_ids:
                print(mid)
            return 0
        avail_by_id = {m["id"]: m.get("path", "") for m in cat["available"].get(eng, [])}
        if mode == "--first-path":
            if sel_ids and avail_by_id.get(sel_ids[0]):
                print(avail_by_id[sel_ids[0]])
            return 0
        if mode == "--paths":
            for mid in sel_ids:
                p = avail_by_id.get(mid, "")
                if p:
                    print(p)
            return 0
        return 2

    if cmd == "set-models":
        if not args:
            return 2
        eng = args[0]
        csv = args[1] if len(args) > 1 else ""
        set_engine_models(eng, csv, sel_file, db_cfg)
        return 0

    if cmd == "installed":
        print(json.dumps(detect_installed_engines(home, env)))
        return 0

    if cmd == "engine-mem":
        use_stdin = "--stdin" in args
        ps_out = sys.stdin.read() if use_stdin else run_out(["ps", "-ww", "-U", str(os.getuid()), "-o", "pid=,ppid=,rss=,args="])
        pp_map, rss_map, cmd_map, pids_order = parse_ps_basic(ps_out)
        print(json.dumps(compute_engine_mem_gib(pp_map, rss_map, cmd_map, pids_order, use_rusage=(not use_stdin))))
        return 0

    if cmd == "heavy-jobs":
        use_stdin = "--stdin" in args
        heavy_gib = float_or(env.get("HEAVY_GIB_VAL", env.get("HEAVY_GIB")), 4.0)
        bundles_env = env.get("GUI_BUNDLES_NL")
        if bundles_env is not None:
            gui_bundles = {b for b in bundles_env.splitlines() if b}
        else:
            _, gui_bundles, _, _ = parse_lsappinfo(run_out(["lsappinfo", "list"]))
        if use_stdin:
            ps_out = sys.stdin.read()
            pp_map: Dict[int, int] = {}
            rss_map: Dict[int, int] = {}
            cmd_map: Dict[int, str] = {}
            pids_order: List[int] = []
            for line in ps_out.splitlines():
                m4 = re.match(r"^\s*(\d+)\s+(\d+)\s+(\d+)\s+(.*)$", line)
                if m4:
                    pid = int(m4.group(1))
                    pp_map[pid] = int(m4.group(2))
                    rss_map[pid] = int(m4.group(3))
                    cmd_map[pid] = m4.group(4)
                    pids_order.append(pid)
                    continue
                m3 = re.match(r"^\s*(\d+)\s+(\d+)\s+(.*)$", line)
                if m3:
                    pid = int(m3.group(1))
                    pp_map[pid] = 1
                    rss_map[pid] = int(m3.group(2))
                    cmd_map[pid] = m3.group(3)
                    pids_order.append(pid)
            jobs = detect_heavy_jobs(pp_map, rss_map, cmd_map, pids_order, gui_bundles, heavy_gib, use_rusage=False)
        else:
            ps_out = run_out(["ps", "-axww", "-o", "pid=,ppid=,rss=,args="])
            pp_map, rss_map, cmd_map, pids_order = parse_ps_basic(ps_out)
            jobs = detect_heavy_jobs(pp_map, rss_map, cmd_map, pids_order, gui_bundles, heavy_gib, use_rusage=True)
        for j in jobs:
            print(f"{j['pid']}\t{j['gib']:.1f}\t{j['command']}")
        return 0

    if cmd == "status":
        light = "--light" in args
        print(json.dumps(build_status_snapshot(home, env, light=light)))
        return 0

    if cmd == "procs":
        keep_apps = {x for x in env.get("KEEP_APPS_CSV", "").split(",") if x}
        heavy_gib = float_or(env.get("HEAVY_GIB_VAL", env.get("HEAVY_GIB")), 4.0)
        print(json.dumps(build_procs_snapshot(keep_apps, heavy_gib)))
        return 0

    sys.stderr.write(f"serve_mode_core: unknown subcommand '{cmd}'\n")
    return 2


if __name__ == "__main__":
    raise SystemExit(_cli(sys.argv[1:]))
