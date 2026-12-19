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
            " 200 1 1048576 /Applications/Splash.app/Contents/MacOS/Splash",
            " 201 200 10485760 /opt/homebrew/Cellar/splash/1.8.0/libexec/engine/splash serve-native /tmp/standalone auto 146028888064 0",
        ])
        ps_no_rss = "\n".join([
            " 100 1 omlx-server",
            " 101 100 /bin/sh -c ... splash-watchdog 100 /Users/x/.local/bin/splash-omlx serve --model omlx/Qwen4 --port 62328",
            " 102 101 /opt/homebrew/Cellar/splash/1.8.0/libexec/python/bin/python3 -u -P -m server.server /tmp/sel --model omlx/Qwen4",
            " 103 102 /opt/homebrew/Cellar/splash/1.8.0/libexec/engine/splash serve-native /tmp/res auto 146028888064 0",
            " 200 1 /Applications/Splash.app/Contents/MacOS/Splash",
            " 201 200 /opt/homebrew/Cellar/splash/1.8.0/libexec/engine/splash serve-native /tmp/standalone auto 146028888064 0",
        ])
        self.assertEqual(core.splash_pids_by_owner("omlx-child", ps_out=ps_no_rss), [101, 102, 103])
        self.assertEqual(core.splash_pids_by_owner("standalone", ps_out=ps_no_rss), [200, 201])
        pp, rss, cmd, order = core.parse_ps_basic(ps_text)
        mem = core.compute_engine_mem_gib(pp, rss, cmd, order)
        self.assertEqual(mem["omlx"], 24.4)
        self.assertEqual(mem["splash"], 11.0)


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


if __name__ == "__main__":
    suite = unittest.defaultTestLoader.loadTestsFromModule(sys.modules[__name__])
    runner = unittest.TextTestRunner(verbosity=2)
    result = runner.run(suite)
    raise SystemExit(0 if result.wasSuccessful() else 1)
