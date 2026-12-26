#!/usr/bin/env python3
"""Unit tests for bin/serve_mode_core.py and deepened bin/serve-mode-router."""

import http.client
import http.server
import importlib.machinery
import importlib.util
import json
import os
import sys
import tempfile
import threading
import time
import types
import unittest

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
BIN_DIR = os.path.join(REPO_ROOT, "bin")
if BIN_DIR not in sys.path:
    sys.path.insert(0, BIN_DIR)

import serve_mode_core as core


def load_router_module():
    path = os.path.join(BIN_DIR, "serve-mode-router")
    loader = importlib.machinery.SourceFileLoader("serve_mode_router", path)
    spec = importlib.util.spec_from_loader("serve_mode_router", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


router_mod = load_router_module()


class CoreRegistryAndProcessTests(unittest.TestCase):
    def test_engine_overheads_match_solo_and_coserve(self):
        self.assertEqual(core.ENGINE_SPECS["omlx"].overhead_gib(False), 34.0)
        self.assertEqual(core.ENGINE_SPECS["omlx"].overhead_gib(True), 20.0)
        self.assertEqual(core.ENGINE_SPECS["splash"].overhead_gib(False), 22.0)
        self.assertEqual(core.ENGINE_SPECS["splash"].overhead_gib(True), 14.0)
        self.assertEqual(core.ENGINE_SPECS["darkbloom"].overhead_gib(True), 14.0)

        avail = {"omlx": [{"id": "qwen4", "size_gib": 40.0}]}
        sel = {"omlx": ["qwen4"]}
        self.assertAlmostEqual(core.estimate_engine_gib("omlx", avail, sel, co_serving=False), 74.0)
        self.assertAlmostEqual(core.estimate_engine_gib("omlx", avail, sel, co_serving=True), 60.0)

    def test_short_model_name(self):
        self.assertEqual(core.short_model_name("org/DeepSeek-V4.1-Uncensored-Q4"), "DeepSeek-V4.1 Uncensored")
        self.assertEqual(core.short_model_name("org/DeepSeek-V4.1"), "DeepSeek-V4.1")
        self.assertEqual(core.short_model_name("gemma-4-26b-qat-4bit"), "Gemma 4 26B")
        self.assertEqual(core.short_model_name("gpt-oss-20b"), "GPT-OSS 20B")
        self.assertEqual(core.short_model_name("Inkling-2-Small"), "Inkling-2-Small")

    def test_splash_ancestry_ownership_and_memory_attribution(self):
        ps_text = "\n".join([
            " 100 1 300000 omlx-server",
            " 101 100 3000 /bin/sh -c ... splash-watchdog 100 /Users/x/.local/bin/splash-omlx serve --model omlx/Qwen4 --port 62328",
            " 102 101 100000 /opt/homebrew/Cellar/splash/1.8.0/libexec/python/bin/python3 -u -P -m server.server /tmp/sel --model omlx/Qwen4",
            " 103 102 25165824 /opt/homebrew/Cellar/splash/1.8.0/libexec/engine/splash serve-native /tmp/res auto 146028888064 0",
            " 200 1 1048576 /opt/homebrew/opt/splash/libexec/python/bin/python3 -s -u /opt/homebrew/opt/splash/libexec/install/launcher.py serve --host 127.0.0.1 --port 8000 --model local/Muse",
            " 201 200 2097152 /opt/homebrew/opt/splash/libexec/python/bin/python3 -u -P -m server.server /tmp/sel --model local/Muse",
            " 202 201 8388608 /opt/homebrew/Cellar/splash/1.9.0/libexec/engine/splash serve-native /tmp/standalone auto 146028888064 0",
        ])
        ps_no_rss = "\n".join([
            " 100 1 omlx-server",
            " 101 100 /bin/sh -c ... splash-watchdog 100 /Users/x/.local/bin/splash-omlx serve --model omlx/Qwen4 --port 62328",
            " 102 101 /opt/homebrew/Cellar/splash/1.9.0/libexec/python/bin/python3 -u -P -m server.server /tmp/sel --model omlx/Qwen4",
            " 103 102 /opt/homebrew/Cellar/splash/1.9.0/libexec/engine/splash serve-native /tmp/res auto 146028888064 0",
            " 200 1 /opt/homebrew/opt/splash/libexec/python/bin/python3 -s -u /opt/homebrew/opt/splash/libexec/install/launcher.py serve --host 127.0.0.1 --port 8000 --model local/Muse",
            " 201 200 /opt/homebrew/opt/splash/libexec/python/bin/python3 -u -P -m server.server /tmp/sel --model local/Muse",
            " 202 201 /opt/homebrew/Cellar/splash/1.9.0/libexec/engine/splash serve-native /tmp/standalone auto 146028888064 0",
        ])
        self.assertEqual(core.splash_pids_by_owner("omlx-child", ps_out=ps_no_rss), [101, 102, 103])
        self.assertEqual(core.splash_pids_by_owner("standalone", ps_out=ps_no_rss), [200, 201, 202])
        pp, rss, cmd, order = core.parse_ps_basic(ps_text)
        mem = core.compute_engine_mem_gib(pp, rss, cmd, order)
        self.assertEqual(mem["omlx"], 24.4)
        self.assertEqual(mem["splash"], 11.0)

    def test_splash_installed_detection_cli_and_app(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = os.path.join(tmp, "home")
            bindir = os.path.join(tmp, "bin")
            os.makedirs(home, exist_ok=True)
            os.makedirs(bindir, exist_ok=True)
            fake_splash = os.path.join(bindir, "splash")
            with open(fake_splash, "w") as f:
                f.write("#!/bin/sh\necho Splash 1.9.0\n")
            os.chmod(fake_splash, 0o755)

            # Explicit SPLASH_BIN executable -> installed without Splash.app
            inst_cli = core.detect_installed_engines(home, {"SPLASH_BIN": fake_splash, "PATH": ""})
            self.assertIn("splash", inst_cli)

            # Discovered via PATH -> installed without Splash.app
            inst_path = core.detect_installed_engines(home, {"SPLASH_BIN": "/nonexistent/splash", "PATH": bindir})
            self.assertIn("splash", inst_path)

            # Missing binary and no ~/Applications/Splash.app (when /Applications/Splash.app absent)
            if not os.path.isdir("/Applications/Splash.app"):
                inst_none = core.detect_installed_engines(home, {"SPLASH_BIN": "", "PATH": ""})
                self.assertNotIn("splash", inst_none)

                # ~/Applications/Splash.app alone -> installed
                os.makedirs(os.path.join(home, "Applications/Splash.app"), exist_ok=True)
                inst_app = core.detect_installed_engines(home, {"SPLASH_BIN": "", "PATH": ""})
                self.assertIn("splash", inst_app)

    def test_splash_port_discovery_and_pid_reuse_guard(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = os.path.join(tmp, "home")
            os.makedirs(os.path.join(home, ".omlx"), exist_ok=True)
            with open(os.path.join(home, ".omlx/settings.json"), "w") as f:
                json.dump({"server": {"port": 11236}}, f)

            # oMLX on 11236 -> Splash defaults to 8000
            p1 = core.discover_static_ports(home, {})
            self.assertEqual(p1["omlx"], 11236)
            self.assertEqual(p1["splash"], 8000)

            # oMLX on 8000 -> Splash falls back to 11237
            p2 = core.discover_static_ports(home, {"_ENV_OMLX_PORT": "8000"})
            self.assertEqual(p2["splash"], 11237)

            # Explicit SPLASH_PORT overrides default
            p3 = core.discover_static_ports(home, {"_ENV_SPLASH_PORT": "11239"})
            self.assertEqual(p3["splash"], 11239)

            # Live runtime JSON pointing to a recycled non-Splash PID (our own PID) must be ignored!
            rdir = os.path.join(home, "Library/Application Support/Splash/runtime")
            os.makedirs(rdir, exist_ok=True)
            my_pid = os.getpid()
            with open(os.path.join(rdir, "serve-18123.json"), "w") as f:
                json.dump({"pid": my_pid, "phase": "ready"}, f)

            port_recycled = core.resolve_live_splash_port(
                home,
                default_port=8000,
                fixed_port=0,
                pp_map={my_pid: 1},
                cmd_map={my_pid: "/usr/bin/python3 tests/core-and-router.py"},
            )
            self.assertEqual(port_recycled, 8000)

            # Live runtime JSON pointing to an oMLX-owned Splash child must be ignored!
            port_omlx = core.resolve_live_splash_port(
                home,
                default_port=8000,
                fixed_port=0,
                pp_map={100: 1, my_pid: 100},
                cmd_map={
                    100: "omlx-server",
                    my_pid: "/opt/homebrew/Cellar/splash/1.9.0/libexec/python/bin/python3 -u -P -m server.server /tmp/m --model omlx/Qwen4",
                },
            )
            self.assertEqual(port_omlx, 8000)

            # Live runtime JSON pointing to a standalone Splash server IS adopted!
            port_live = core.resolve_live_splash_port(
                home,
                default_port=8000,
                fixed_port=0,
                pp_map={my_pid: 1},
                cmd_map={
                    my_pid: "/opt/homebrew/opt/splash/libexec/python/bin/python3 -u -P -m server.server /tmp/m --model local/Muse",
                },
            )
            self.assertEqual(port_live, 18123)

            # Splash internal local/ alias is stripped when canonical served name is announced
            self.assertEqual(
                core._normalize_splash_models([
                    "Muse-Glimmer-1.5-30B-QAD-NVFP4-Vision-BF16",
                    "local/Muse-Glimmer-1.5-30B-QAD-NVFP4-Vision-BF16",
                ]),
                ["Muse-Glimmer-1.5-30B-QAD-NVFP4-Vision-BF16"],
            )
            self.assertEqual(
                core._normalize_splash_models(["local/Only-Local"]),
                ["local/Only-Local"],
            )


class CatalogCacheAndScopingTests(unittest.TestCase):
    def test_single_engine_scope_and_mtime_invalidation(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = os.path.join(tmp, "home")
            omlx_dir = os.path.join(home, ".omlx/models")
            sushi_dir = os.path.join(home, ".sushi/models")
            state_dir = os.path.join(home, ".local/state/serve-mode")
            os.makedirs(os.path.join(omlx_dir, "ModelA"), exist_ok=True)
            os.makedirs(os.path.join(sushi_dir, "SushiA"), exist_ok=True)
            os.makedirs(state_dir, exist_ok=True)
            with open(os.path.join(omlx_dir, "ModelA", "config.json"), "w") as f:
                f.write('{"model_type":"llama"}')
            with open(os.path.join(sushi_dir, "SushiA", "config.json"), "w") as f:
                f.write('{"model_type":"deepseek"}')

            sel_file = os.path.join(state_dir, "selected-models.json")
            size_cache = os.path.join(state_dir, "model-sizes-cache.json")
            cat_cache = os.path.join(state_dir, "models-catalog-cache.json")
            db_cfg = os.path.join(home, "provider.toml")

            # Single-engine scan only returns requested engine.
            only_omlx = core.discover_models_catalog(
                home, db_cfg, sel_file, size_cache, omlx_dir, "", engines=["omlx"], catalog_cache_file=cat_cache
            )
            self.assertEqual(list(only_omlx["available"].keys()), ["omlx"])
            self.assertEqual([m["id"] for m in only_omlx["available"]["omlx"]], ["ModelA"])
            self.assertTrue(os.path.isfile(cat_cache))

            # Add ModelB and bump omlx_dir mtime -> cache must invalidate immediately.
            os.makedirs(os.path.join(omlx_dir, "ModelB"), exist_ok=True)
            with open(os.path.join(omlx_dir, "ModelB", "config.json"), "w") as f:
                f.write('{"model_type":"llama"}')
            st = os.stat(omlx_dir)
            os.utime(omlx_dir, ns=(st.st_atime_ns, st.st_mtime_ns + 5_000_000_000))

            refreshed = core.discover_models_catalog(
                home, db_cfg, sel_file, size_cache, omlx_dir, "", engines=["omlx"], catalog_cache_file=cat_cache
            )
            self.assertEqual([m["id"] for m in refreshed["available"]["omlx"]], ["ModelA", "ModelB"])

            # Updating selection takes effect immediately even when directory mtime is unchanged.
            core.set_engine_models("omlx", "ModelB", sel_file, db_cfg)
            re_sel = core.discover_models_catalog(
                home, db_cfg, sel_file, size_cache, omlx_dir, "", engines=["omlx"], catalog_cache_file=cat_cache
            )
            self.assertEqual(re_sel["selected"]["omlx"], ["ModelB"])

    def test_splash_catalog_discovers_muse_glimmer(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = os.path.join(tmp, "home")
            splash_dir = os.path.join(home, ".splash/models")
            omlx_dir = os.path.join(home, ".omlx/models")
            state_dir = os.path.join(home, ".local/state/serve-mode")
            os.makedirs(os.path.join(splash_dir, "Muse-Glimmer-1.5-30B-QAD-NVFP4-Vision-BF16"), exist_ok=True)
            os.makedirs(os.path.join(omlx_dir, "Muse-Text-Shared"), exist_ok=True)
            os.makedirs(state_dir, exist_ok=True)
            with open(os.path.join(splash_dir, "Muse-Glimmer-1.5-30B-QAD-NVFP4-Vision-BF16", "config.json"), "w") as f:
                json.dump({"model_type": "muse_glimmer", "text_config": {"model_type": "muse_glimmer_text"}}, f)
            with open(os.path.join(omlx_dir, "Muse-Text-Shared", "config.json"), "w") as f:
                json.dump({"model_type": "muse_glimmer_text"}, f)

            cat = core.discover_models_catalog(
                home,
                os.path.join(home, "provider.toml"),
                os.path.join(state_dir, "selected-models.json"),
                os.path.join(state_dir, "size-cache.json"),
                omlx_dir,
                splash_dir,
                engines=["splash"],
                catalog_cache_file=os.path.join(state_dir, "cat-cache.json"),
            )
            ids = [m["id"] for m in cat["available"]["splash"]]
            self.assertIn("Muse-Glimmer-1.5-30B-QAD-NVFP4-Vision-BF16", ids)
            self.assertIn("Muse-Text-Shared", ids)


class RouterTopologyAndStreamingTests(unittest.TestCase):
    def test_status_topology_never_calls_catalog_or_cli(self):
        catalog_calls = 0
        probed = []

        def fake_catalog():
            nonlocal catalog_calls
            catalog_calls += 1
            return {
                "engine_ports": dict(core.DEFAULT_PORTS),
                "installed_engines": ["darkbloom", "omlx"],
                "available_models": {},
                "selected_models": {},
            }

        def fake_probe(eng, port):
            probed.append(eng)
            if eng == "darkbloom":
                return {"engine": eng, "port": port, "up": True, "models": [{"id": "gemma-4-26b-qat-4bit"}]}
            return {"engine": eng, "port": port, "up": False, "models": []}

        t = [100.0]
        state = router_mod.RouterState(
            probe_fn=fake_probe,
            catalog_fn=fake_catalog,
            heavy_jobs_fn=lambda: (_ for _ in ()).throw(AssertionError("heavy_jobs must not run on /router/status")),
            restore_fn=lambda *a: (_ for _ in ()).throw(AssertionError("restore must not run on /router/status")),
            clock=lambda: t[0],
        )
        state._static_ports_fallback = lambda: {"engine_ports": dict(core.DEFAULT_PORTS)}
        topo = state.get_status_topology()
        self.assertEqual(catalog_calls, 0)
        self.assertEqual([b["engine"] for b in topo["up_backends"]], ["darkbloom"])

        # Second call within CACHE_TTL returns cached topology with zero probes.
        probed.clear()
        t[0] += 0.5
        topo2 = state.get_status_topology()
        self.assertEqual(probed, [])
        self.assertEqual(catalog_calls, 0)
        self.assertIs(topo2, topo)

    def test_swap_coserve_and_target_only_polling(self):
        with tempfile.TemporaryDirectory() as tmp:
            probed_during_wait = []
            restored_modes = []
            catalog_calls = 0
            up_engines = {"darkbloom": [{"id": "gpt-oss-20b"}]}

            def fake_catalog():
                nonlocal catalog_calls
                catalog_calls += 1
                return {
                    "engine_ports": dict(core.DEFAULT_PORTS),
                    "installed_engines": ["darkbloom", "omlx", "sushi"],
                    "available_models": {
                        "darkbloom": [{"id": "gpt-oss-20b", "size_gib": 12.0}],
                        "omlx": [{"id": "qwen4-35b", "size_gib": 25.0}],
                        "sushi": [{"id": "deepseek-v4.1", "size_gib": 180.0}],
                    },
                    "selected_models": {
                        "darkbloom": ["gpt-oss-20b"],
                        "omlx": ["qwen4-35b"],
                        "sushi": ["deepseek-v4.1"],
                    },
                }

            in_wait = [False]

            def fake_probe(eng, port):
                if in_wait[0]:
                    probed_during_wait.append(eng)
                if eng in up_engines:
                    return {"engine": eng, "port": port, "up": True, "models": up_engines[eng]}
                return {"engine": eng, "port": port, "up": False, "models": []}

            def fake_restore(mode_csv, timeout):
                restored_modes.append(mode_csv)
                in_wait[0] = True
                # Simulate omlx becoming ready on restore while keeping darkbloom co-served.
                up_engines["omlx"] = [{"id": "qwen4-35b"}]
                return types.SimpleNamespace(returncode=0, stdout="", stderr="")

            t = [1000.0]

            def advance_sleep(sec):
                t[0] += sec

            state = router_mod.RouterState(
                probe_fn=fake_probe,
                catalog_fn=fake_catalog,
                heavy_jobs_fn=lambda: [],
                restore_fn=fake_restore,
                clock=lambda: t[0],
                sleep_fn=advance_sleep,
                total_ram_gib=256.0,
                base_os_reserve_gib=16.0,
                safe_memory_ceiling_gib=236.0,
                mode_file=os.path.join(tmp, "mode"),
                state_dir=tmp,
            )

            topo = state.swap_to_engines(["omlx"], requested_model="qwen4-35b", force_immediate=True)
            # Fits comfortably (12+14 + 25+20 + 16 = 87 GiB <= 236 GiB) -> co-serves darkbloom,omlx!
            self.assertEqual(restored_modes, ["darkbloom,omlx"])
            self.assertEqual(catalog_calls, 1)
            # Target-only polling never polled unrelated 'sushi' inside wait loop.
            self.assertNotIn("sushi", probed_during_wait)
            self.assertIn("qwen4-35b", topo["model_to_backend"])

    def test_swap_to_splash_updates_selected_model_and_coserves(self):
        with tempfile.TemporaryDirectory() as tmp:
            restored_modes = []
            selected_updates = []
            up_engines = {"darkbloom": [{"id": "gpt-oss-20b"}]}

            def fake_catalog():
                return {
                    "engine_ports": {"darkbloom": 8001, "omlx": 11236, "splash": 8000, "sushi": 12345, "tensorfold": 11235, "mlx": 11234},
                    "installed_engines": ["darkbloom", "omlx", "splash"],
                    "available_models": {
                        "darkbloom": [{"id": "gpt-oss-20b", "size_gib": 12.0}],
                        "splash": [
                            {"id": "Muse-Glimmer-1.5-30B-QAD-NVFP4-Vision-BF16", "size_gib": 18.2},
                            {"id": "Other-Splash-Model", "size_gib": 20.0},
                        ],
                    },
                    "selected_models": {
                        "darkbloom": ["gpt-oss-20b"],
                        "splash": ["Other-Splash-Model"],
                    },
                }

            def fake_probe(eng, port):
                if eng in up_engines:
                    return {"engine": eng, "port": port, "up": True, "models": up_engines[eng]}
                return {"engine": eng, "port": port, "up": False, "models": []}

            def fake_restore(mode_csv, timeout):
                restored_modes.append(mode_csv)
                up_engines["splash"] = [{"id": "Muse-Glimmer-1.5-30B-QAD-NVFP4-Vision-BF16"}]
                return types.SimpleNamespace(returncode=0, stdout="", stderr="")

            t = [2000.0]
            state = router_mod.RouterState(
                probe_fn=fake_probe,
                catalog_fn=fake_catalog,
                heavy_jobs_fn=lambda: [],
                restore_fn=fake_restore,
                set_models_fn=lambda eng, mid: selected_updates.append((eng, mid)),
                clock=lambda: t[0],
                sleep_fn=lambda sec: t.__setitem__(0, t[0] + sec),
                total_ram_gib=256.0,
                base_os_reserve_gib=16.0,
                safe_memory_ceiling_gib=236.0,
                mode_file=os.path.join(tmp, "mode"),
                state_dir=tmp,
            )

            topo = state.swap_to_engines(
                ["splash"],
                requested_model="Muse-Glimmer-1.5-30B-QAD-NVFP4-Vision-BF16",
                force_immediate=True,
            )
            self.assertEqual(selected_updates, [("splash", "Muse-Glimmer-1.5-30B-QAD-NVFP4-Vision-BF16")])
            self.assertEqual(restored_modes, ["darkbloom,splash"])
            self.assertEqual(topo["model_to_backend"]["Muse-Glimmer-1.5-30B-QAD-NVFP4-Vision-BF16"]["port"], 8000)

    def test_sse_stream_proxy_flushes_without_4k_buffering(self):
        class UpstreamSSE(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"
            def log_message(self, *a): pass
            def do_POST(self):
                _ = self.rfile.read(int(self.headers.get("Content-Length") or 0))
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.send_header("Transfer-Encoding", "chunked")
                self.end_headers()
                for i in range(3):
                    msg = f"data: token-{i}\n\n".encode("utf-8")
                    self.wfile.write(f"{len(msg):x}\r\n".encode("ascii") + msg + b"\r\n")
                    self.wfile.flush()
                    time.sleep(0.12)
                self.wfile.write(b"0\r\n\r\n")
                self.wfile.flush()

        upstream = router_mod.ThreadingHTTPServer(("127.0.0.1", 0), UpstreamSSE)
        up_port = upstream.server_address[1]
        up_thread = threading.Thread(target=upstream.serve_forever, daemon=True)
        up_thread.start()

        orig_state = router_mod.STATE
        try:
            def probe(eng, port):
                if eng == "omlx":
                    return {"engine": "omlx", "port": up_port, "up": True, "models": [{"id": "stream-test"}]}
                return {"engine": eng, "port": port, "up": False, "models": []}

            router_mod.STATE = router_mod.RouterState(
                probe_fn=probe,
                catalog_fn=lambda: {
                    "engine_ports": {"darkbloom": 8001, "omlx": up_port, "splash": 11237, "sushi": 12345, "tensorfold": 11235, "mlx": 11234},
                    "installed_engines": ["omlx"],
                    "available_models": {},
                    "selected_models": {},
                },
            )
            proxy_srv = router_mod.ThreadingHTTPServer(("127.0.0.1", 0), router_mod.RouterHandler)
            proxy_port = proxy_srv.server_address[1]
            proxy_thread = threading.Thread(target=proxy_srv.serve_forever, daemon=True)
            proxy_thread.start()

            try:
                conn = http.client.HTTPConnection("127.0.0.1", proxy_port, timeout=5)
                payload = json.dumps({"model": "stream-test", "stream": True}).encode("utf-8")
                t0 = time.monotonic()
                conn.request("POST", "/v1/chat/completions", body=payload, headers={"Content-Type": "application/json"})
                resp = conn.getresponse()
                self.assertEqual(resp.status, 200)
                first = resp.read1(4096)
                first_ms = (time.monotonic() - t0) * 1000.0
                rest = resp.read()
                conn.close()
                # Total stream takes ~360 ms; first token MUST arrive well before stream finishes!
                self.assertIn(b"token-0", first)
                self.assertLess(first_ms, 100.0, f"SSE buffered first token for {first_ms:.1f} ms")
                self.assertIn(b"token-2", first + rest)
            finally:
                proxy_srv.shutdown()
                proxy_srv.server_close()
        finally:
            router_mod.STATE = orig_state
            upstream.shutdown()
            upstream.server_close()

    def test_rusage_footprint_vm_stat_and_splash_dedupe(self):
        # 1. Real macOS proc_pid_rusage returns positive phys_footprint for our own process
        ru = core.get_process_rusage_bytes(os.getpid())
        self.assertIsNotNone(ru)
        fp_b, res_b, wired_b, peak_b = ru
        self.assertGreater(fp_b, 0)
        self.assertGreaterEqual(peak_b, fp_b)

        # Fallback to RSS for invalid PID
        fp_fb, res_fb, wired_fb, peak_fb = core.process_mem_gib(99999999, 2097152, use_rusage=True)
        self.assertAlmostEqual(fp_fb, 2.0, places=2)
        self.assertAlmostEqual(res_fb, 2.0, places=2)
        self.assertEqual(wired_fb, 0.0)

        # 2. parse_vm_stat does not double-count Pages purgeable in apps_gib/used_gib
        vm_sample = "\n".join([
            "Mach Virtual Memory Statistics: (page size of 16384 bytes)",
            "Pages free: 65536.",
            "Pages wired down: 65536.",
            "Pages purgeable: 65536.",
            "File-backed pages: 131072.",
            "Anonymous pages: 262144.",
            "Pages occupied by compressor: 65536.",
        ])
        parsed = core.parse_vm_stat(vm_sample)
        # 65536 * 16384 = 1.0 GiB. apps = anon(4) - purge(1) = 3.0; cached = file(2) + purge(1) = 3.0; used = wired(1)+apps(3)+comp(1)=5.0
        self.assertEqual(parsed["apps_gib"], 3.0)
        self.assertEqual(parsed["cached_gib"], 3.0)
        self.assertEqual(parsed["used_gib"], 5.0)

        # 3. detect_heavy_jobs skips omlx-cli serve and /Applications/Darkbloom.app
        pp = {10: 1, 11: 1, 12: 1}
        rss = {10: 8 * 1048576, 11: 8 * 1048576, 12: 8 * 1048576}
        cmds = {
            10: "/opt/homebrew/bin/omlx-cli serve --port 8000",
            11: "/Applications/Darkbloom.app/Contents/MacOS/darkbloom start",
            12: "/Users/x/.venv/bin/python ComfyUI/main.py --force-fp32",
        }
        jobs = core.detect_heavy_jobs(pp, rss, cmds, [10, 11, 12], set(), heavy_gib=4.0, use_rusage=False)
        self.assertEqual([j["pid"] for j in jobs], [12])

        # 4. discover_splash ignores phantom local/<slug> entries in .resolved
        with tempfile.TemporaryDirectory() as tmp:
            home = os.path.join(tmp, "home")
            rdir = os.path.join(home, "Library/Application Support/Splash/models/.resolved/abc")
            sdir = os.path.join(home, ".splash/models/MyModel")
            os.makedirs(rdir, exist_ok=True)
            os.makedirs(sdir, exist_ok=True)
            with open(os.path.join(rdir, "model.json"), "w") as f:
                json.dump({"model": "local/MyModel", "files": {}}, f)
            with open(os.path.join(sdir, "config.json"), "w") as f:
                json.dump({"model_type": "muse_glimmer"}, f)
            cat = core.discover_models_catalog(
                home, "", os.path.join(tmp, "sel.json"), os.path.join(tmp, "sz.json"), "", os.path.join(home, ".splash/models"),
                engines=["splash"], catalog_cache_file="",
            )
            self.assertEqual([m["id"] for m in cat["available"]["splash"]], ["MyModel"])

    def test_router_coserve_reload_and_multimodel_swap(self):
        with tempfile.TemporaryDirectory() as tmp:
            restore_calls = []
            selected_updates = []
            up_engines = {
                "darkbloom": [{"id": "gpt-oss-20b"}],
                "splash": [{"id": "ModelA"}],
            }

            def fake_catalog():
                return {
                    "engine_ports": dict(core.DEFAULT_PORTS),
                    "installed_engines": ["darkbloom", "splash"],
                    "available_models": {
                        "darkbloom": [
                            {"id": "gpt-oss-20b", "size_gib": 12.0},
                            {"id": "gemma-4-26b-qat-4bit", "size_gib": 16.0},
                        ],
                        "splash": [
                            {"id": "ModelA", "size_gib": 18.0},
                            {"id": "ModelB", "size_gib": 20.0},
                        ],
                        "sushi": [{"id": "UninstalledModel", "size_gib": 50.0}],
                    },
                    "selected_models": {
                        "darkbloom": ["gpt-oss-20b"],
                        "splash": ["ModelA"],
                    },
                }

            def fake_probe(eng, port):
                if eng in up_engines:
                    return {"engine": eng, "port": port, "up": True, "models": up_engines[eng]}
                return {"engine": eng, "port": port, "up": False, "models": []}

            def fake_restore(mode_csv, timeout, reload_csv=""):
                restore_calls.append((mode_csv, reload_csv))
                if "splash" in reload_csv:
                    up_engines["splash"] = [{"id": "ModelB"}]
                if "darkbloom" in reload_csv:
                    up_engines["darkbloom"] = [{"id": "gpt-oss-20b"}, {"id": "gemma-4-26b-qat-4bit"}]
                return types.SimpleNamespace(returncode=0, stdout="", stderr="")

            t = [3000.0]
            state = router_mod.RouterState(
                probe_fn=fake_probe,
                catalog_fn=fake_catalog,
                heavy_jobs_fn=lambda: [],
                restore_fn=fake_restore,
                set_models_fn=lambda eng, csv: selected_updates.append((eng, csv)),
                clock=lambda: t[0],
                sleep_fn=lambda sec: t.__setitem__(0, t[0] + sec),
                total_ram_gib=256.0,
                base_os_reserve_gib=16.0,
                safe_memory_ceiling_gib=236.0,
                mode_file=os.path.join(tmp, "mode"),
                state_dir=tmp,
            )

            # Uninstalled engine models must not appear in router catalog
            cat, _ = state.get_catalog(state.get_catalog_meta(force=True))
            self.assertNotIn("UninstalledModel", cat)

            # Swapping splash from ModelA -> ModelB while darkbloom+splash co-serve MUST keep darkbloom and reload splash!
            topo = state.swap_to_engines(["splash"], requested_model="ModelB", force_immediate=True)
            self.assertEqual(restore_calls[-1], ("darkbloom,splash", "splash"))
            self.assertEqual(selected_updates[-1], ("splash", "ModelB"))
            self.assertIn("ModelB", topo["model_to_backend"])

            # Swapping to an unloaded model on multi-model darkbloom appends and reloads darkbloom!
            topo2 = state.swap_to_engines(["darkbloom"], requested_model="gemma-4-26b-qat-4bit", force_immediate=True)
            self.assertEqual(restore_calls[-1], ("darkbloom,splash", "darkbloom"))
            self.assertEqual(selected_updates[-1], ("darkbloom", "gpt-oss-20b,gemma-4-26b-qat-4bit"))
            self.assertIn("gemma-4-26b-qat-4bit", topo2["model_to_backend"])


if __name__ == "__main__":
    suite = unittest.defaultTestLoader.loadTestsFromModule(sys.modules[__name__])
    runner = unittest.TextTestRunner(verbosity=2)
    result = runner.run(suite)
    raise SystemExit(0 if result.wasSuccessful() else 1)
