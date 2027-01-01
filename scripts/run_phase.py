#!/usr/bin/env python3
"""
Unified Dual-Environment ASIC & Simulation Driver (Local WSL2 == Google Colab).
Runs identical RTL verification, RTL SVG/PNG rendering, LibreLane 3.0.16 SKY130A
met4 hardening, KLayout OASIS + HD PNG export, and SHA-256 evidence manifests.
"""
from __future__ import annotations

import argparse
import glob
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
HOME_RUNTIME = Path.home() / "yekvo_runtime"

PHASE_SPECS = {
    "p1": {
        "name": "p1_mac32",
        "top": "npu_p1_mac32",
        "rtl": [
            "rtl/common/npu_sram_wrap.v",
            "rtl/common/wb_csr.v",
            "rtl/p1_mac32/npu_p1_mac32.v",
        ],
        "unit_tbs": [
            (["rtl/common/npu_sram_wrap.v", "tb/tb_sram_wrap.v"], "TB_SRAM_WRAP_PASS"),
            (["rtl/common/wb_csr.v", "tb/tb_wb_csr.v"], "TB_WB_CSR_PASS"),
        ],
        "golden_script": "tb/golden_p1.py",
        "main_tb": "tb/tb_p1_mac32.v",
        "pass_marker": "TB_P1_MAC32_PASS total_cases=110",
        "expected_cases": 110,
        "config": "config/p1_mac32/config.json",
        "results_dir": "results/p1_mac32",
        "pdn_multilayer": False,
    },
    "p2": {
        "name": "p2_simd4",
        "top": "npu_p2_simd4_ppu",
        "rtl": [
            "rtl/common/npu_sram_wrap.v",
            "rtl/common/npu_ppu.v",
            "rtl/common/wb_csr_p2.v",
            "rtl/p2_simd4/npu_p2_simd4_ppu.v",
        ],
        "unit_tbs": [
            (["rtl/common/npu_sram_wrap.v", "tb/tb_sram_wrap.v"], "TB_SRAM_WRAP_PASS"),
            (["rtl/common/npu_ppu.v", "tb/tb_npu_ppu.v"], "TB_NPU_PPU_PASS"),
            (["rtl/common/wb_csr_p2.v", "tb/tb_wb_csr_p2.v"], "TB_WB_CSR_P2_PASS"),
        ],
        "golden_script": "tb/golden_p2.py",
        "main_tb": "tb/tb_p2_simd4_ppu.v",
        "pass_marker": "TB_P2_SIMD4_PASS",
        "expected_cases": None,
        "blackbox_v": "config/p2_simd4/sky130_sram_1kbyte_1rw1r_32x256_8_bb.v",
        "openram_sim_v": "sky130A/libs.ref/sky130_sram_macros/verilog/sky130_sram_1kbyte_1rw1r_32x256_8.v",
        "openram_lib": "sky130A/libs.ref/sky130_sram_macros/lib/sky130_sram_1kbyte_1rw1r_32x256_8_TT_1p8V_25C.lib",
        "config": "config/p2_simd4/config.json",
        "results_dir": "results/p2_simd4",
        "pdn_multilayer": True,
        "magic_drc_use_gds": True,
        "magic_drc_maglefs": [
            "pdk_dir::libs.ref/sky130_sram_macros/maglef/sky130_sram_1kbyte_1rw1r_32x256_8.mag"
        ],
        "klayout_drc_full_gds": True,
        "primary_gdsii_streamout_tool": "klayout",
    },
    "tt": {
        "name": "tt_p2_lite",
        "top": "tt_um_ridhoja1_npu_p2_lite",
        "rtl": [
            "rtl/common/npu_sram_wrap.v",
            "rtl/common/npu_ppu.v",
            "rtl/common/wb_csr_p2.v",
            "rtl/p2_simd4/npu_p2_simd4_ppu.v",
            "wrappers/tinytapeout/tt_spi_to_wb.v",
            "wrappers/tinytapeout/tt_um_ridhoja1_npu_p2_lite.v",
        ],
        "unit_tbs": [],
        "golden_script": None,
        "main_tb": "tb/tb_tt_npu_p2_lite.v",
        "pass_marker": "TB_TT_NPU_P2_LITE_PASS",
        "expected_cases": 1,
        "config": "config/tt_p2_lite/config.json",
        "results_dir": "results/tt_p2_lite",
        "pdn_multilayer": False,
    },
    "caravel": {
        "name": "caravel_p2",
        "top": "user_project_wrapper",
        "rtl": [
            "wrappers/caravel/user_project_wrapper.v",
        ],
        "unit_tbs": [],
        "golden_script": None,
        "main_tb": "tb/tb_caravel_npu_p2.v",
        "pass_marker": "TB_CARAVEL_NPU_P2_PASS",
        "expected_cases": 4,
        "config": "config/caravel_p2/config.json",
        "results_dir": "results/caravel_p2",
        "pdn_multilayer": True,
        "stage_p2_macro": True,
        "primary_gdsii_streamout_tool": "klayout",
    },
}


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def sha256_files(paths: list[Path]) -> str:
    h = hashlib.sha256()
    for p in paths:
        h.update(p.name.encode("utf-8"))
        h.update(b"\0")
        h.update(sha256_file(p).encode("utf-8"))
        h.update(b"\n")
    return h.hexdigest()


def detect_runtime(require_pdk: bool = True) -> tuple[str, list[str], Path]:
    """Detect LibreLane 3.0.16 runner and sky130A PDK across Colab and WSL2."""
    env_runner = os.environ.get("LIBRELANE_RUNNER")
    env_pdk = os.environ.get("PDK_ROOT")

    runner_cmd: list[str] | None = None
    runtime_env = "unknown"

    if env_runner:
        if not Path(env_runner).exists():
            raise RuntimeError(f"LIBRELANE_RUNNER not found: {env_runner}")
        runner_cmd = [env_runner]
        runtime_env = "custom_env"
    else:
        colab_devs = sorted(glob.glob("/nix/store/*-devshell/bin/devshell"))
        wsl_apprun = HOME_RUNTIME / "extracted" / "squashfs-root" / "AppRun"
        wsl_appimg = HOME_RUNTIME / "librelane.AppImage"
        if colab_devs:
            runner_cmd = [colab_devs[0]]
            runtime_env = "google_colab_devshell"
        elif wsl_apprun.is_file():
            runner_cmd = [str(wsl_apprun)]
            runtime_env = "wsl2_librelane_extracted"
        elif wsl_appimg.is_file():
            runner_cmd = [str(wsl_appimg)]
            runtime_env = "wsl2_librelane_appimage"
        elif shutil.which("librelane"):
            runner_cmd = []
            runtime_env = "native_path"

    if env_pdk:
        pdk_root = Path(env_pdk)
    else:
        candidates = [
            Path("/content/drive/MyDrive/YEKVO_STUDENT_8051_V1/00_ENGINE/pdk"),
            Path("/content/YEKVO_STUDENT_RUNTIME_PUBLIC_R1/pdk"),
            HOME_RUNTIME / "pdk",
        ]
        pdk_root = next((c for c in candidates if (c / "sky130A").is_dir()), candidates[-1])

    liberty = pdk_root / "sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib"
    if require_pdk and not liberty.is_file():
        raise RuntimeError(
            f"Missing SKY130A Liberty file: {liberty}. "
            f"Verify PDK_ROOT ({pdk_root}) or mount YEKVO_STUDENT_8051_V1/00_ENGINE."
        )
    if require_pdk and runner_cmd is None:
        raise RuntimeError(
            "LibreLane 3.0.16 runner not found (checked LIBRELANE_RUNNER, Colab /nix/store/*-devshell, "
            f"and WSL2 {HOME_RUNTIME}). Run Colab Cell 0 auto-extract shim first."
        )
    return runtime_env, (runner_cmd or []), pdk_root


def run_cmd(cmd: list[str], cwd: Path = ROOT, env: dict[str, str] | None = None, check: bool = True, stream: bool = False) -> subprocess.CompletedProcess:
    print("RUN:", " ".join(cmd), flush=True)
    if stream:
        lines: list[str] = []
        proc = subprocess.Popen(cmd, cwd=str(cwd), env=env, text=True, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, bufsize=1)
        assert proc.stdout is not None
        for line in proc.stdout:
            lines.append(line)
            if any(tok in line for tok in ("Running '", "STEP ", "Finished ", "ERROR", "WARNING", "Flow complete", "DRC", "LVS")):
                print(line, end="", flush=True)
        rc = proc.wait()
        out = "".join(lines)
        if rc != 0 and check:
            print(out[-4000:], flush=True)
            raise RuntimeError(f"Command failed (exit={rc}): {' '.join(cmd)}")
        return subprocess.CompletedProcess(cmd, rc, out, "")
    proc = subprocess.run(cmd, cwd=str(cwd), env=env, text=True, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if proc.returncode != 0 and check:
        print(proc.stdout[-4000:], flush=True)
        raise RuntimeError(f"Command failed (exit={proc.returncode}): {' '.join(cmd)}")
    return proc


def _prepare_openram_sim_v(src: Path, work_tmp: Path) -> Path:
    """Create a /tmp-only simulation copy of the OpenRAM PDK model with timescale
    and mem[] hoisted above the always blocks that reference it (no PDK edits)."""
    text = src.read_text(encoding="utf-8")
    decl = "reg [DATA_WIDTH-1:0]    mem [0:RAM_DEPTH-1];"
    if decl not in text:
        raise RuntimeError(f"Expected mem[] declaration not found in {src}")
    text = text.replace(decl, "// mem[] hoisted above posedge always blocks in /tmp copy", 1)
    anchor = "  reg  csb0_reg;"
    if anchor not in text:
        raise RuntimeError(f"Expected hoist anchor not found in {src}")
    text = text.replace(anchor, f"  {decl}\n{anchor}", 1)
    text = text.replace("parameter VERBOSE = 1 ;", "parameter VERBOSE = 0 ;", 1)
    if "`timescale" not in text:
        text = "`timescale 1ns / 1ps\n" + text
    dst = work_tmp / "sky130_sram_1kbyte_1rw1r_32x256_8_sim.v"
    dst.write_text(text, encoding="utf-8")
    return dst


def run_sim(spec: dict, runner: list[str], pdk_root: Path | None = None) -> dict:
    res_dir = ROOT / spec["results_dir"]
    res_dir.mkdir(parents=True, exist_ok=True)
    work_tmp = Path("/tmp") / f"npu_{spec['name']}_sim"
    work_tmp.mkdir(parents=True, exist_ok=True)

    if spec.get("golden_script"):
        run_cmd([sys.executable, str(ROOT / spec["golden_script"])])

    iverilog_cmd = runner + ["iverilog"] if runner else ["iverilog"]
    vvp_cmd = runner + ["vvp"] if runner else ["vvp"]

    for files, marker in spec["unit_tbs"]:
        out_vvp = work_tmp / (Path(files[-1]).stem + ".vvp")
        run_cmd(iverilog_cmd + ["-g2012", "-o", str(out_vvp)] + files)
        proc = run_cmd(vvp_cmd + [str(out_vvp)])
        if marker not in proc.stdout:
            raise RuntimeError(f"Unit TB missing marker {marker}:\n{proc.stdout}")

    log_chunks: list[str] = []
    if spec.get("openram_sim_v"):
        tb_mod = Path(spec["main_tb"]).stem
        # 1) DFF mode (PPU_MODE=0 Lite and PPU_MODE=1 Full TFLite)
        sim_cases = 0
        for ppu_mode in (0, 1):
            dff_vvp = work_tmp / f"sim_{spec['name']}_dff_m{ppu_mode}.vvp"
            run_cmd(
                iverilog_cmd
                + [
                    "-g2012",
                    f"-P{tb_mod}.MEM_TYPE=\"DFF\"",
                    f"-P{tb_mod}.PPU_MODE={ppu_mode}",
                    f"-P{tb_mod}.VCD_ENABLE=0",
                    "-o",
                    str(dff_vvp),
                ]
                + spec["rtl"]
                + [spec["main_tb"]]
            )
            proc = run_cmd(vvp_cmd + [str(dff_vvp)])
            print(proc.stdout.strip(), flush=True)
            if spec["pass_marker"] not in proc.stdout:
                raise RuntimeError(f"DFF PPU_MODE={ppu_mode} TB missing '{spec['pass_marker']}'")
            log_chunks.append(f"=== DFF PPU_MODE={ppu_mode} ===\n{proc.stdout}")
            m = re.search(r"total_cases=(\d+)", proc.stdout)
            if m:
                sim_cases = int(m.group(1))

        # 2) OpenRAM behavioral macro mode (MEM_TYPE="OPENRAM", PPU_MODE=1)
        openram_v = (pdk_root / spec["openram_sim_v"]) if (pdk_root and spec.get("openram_sim_v")) else None
        openram_pass = False
        if openram_v and openram_v.is_file():
            openram_sim_v = _prepare_openram_sim_v(openram_v, work_tmp)
            or_vvp = work_tmp / f"sim_{spec['name']}_openram_m1.vvp"
            run_cmd(
                iverilog_cmd
                + [
                    "-g2012",
                    f"-P{tb_mod}.MEM_TYPE=\"OPENRAM\"",
                    f"-P{tb_mod}.PPU_MODE=1",
                    f"-P{tb_mod}.VCD_ENABLE=0",
                    "-o",
                    str(or_vvp),
                ]
                + spec["rtl"]
                + [spec["main_tb"], str(openram_sim_v)]
            )
            proc = run_cmd(vvp_cmd + [str(or_vvp)])
            tail = "\n".join(proc.stdout.splitlines()[-40:])
            print(tail, flush=True)
            if spec["pass_marker"] not in proc.stdout:
                raise RuntimeError(f"OPENRAM TB missing '{spec['pass_marker']}'")
            log_chunks.append(f"=== OPENRAM PPU_MODE=1 ===\n{tail}\n")
            openram_pass = True
        else:
            raise RuntimeError(f"OpenRAM behavioral model not found: {openram_v}")

        (res_dir / "sim_output.log").write_text("\n".join(log_chunks), encoding="utf-8")
        return {"sim_pass": True, "sim_openram_pass": openram_pass, "sim_cases": sim_cases}

    main_vvp = work_tmp / f"sim_{spec['name']}.vvp"
    run_cmd(iverilog_cmd + ["-g2012", "-o", str(main_vvp)] + spec["rtl"] + [spec["main_tb"]])
    proc = run_cmd(vvp_cmd + [str(main_vvp)])
    print(proc.stdout.strip(), flush=True)
    if spec["pass_marker"] not in proc.stdout:
        raise RuntimeError(f"Main TB missing pass marker '{spec['pass_marker']}'")
    (res_dir / "sim_output.log").write_text(proc.stdout, encoding="utf-8")

    return {"sim_pass": True, "sim_cases": spec["expected_cases"]}


def _collapse_wide_regfiles_for_svg(src_json: Path, dst_json: Path) -> None:
    """Collapse expanded 16x32-bit register-array read/write cones (512-bit $pmux)
    into named blackbox blocks so netlistsvg avoids FlatModule.js stack overflow
    and produces a readable architectural schematic. Raw Yosys JSON stays untouched."""
    data = json.loads(src_json.read_text(encoding="utf-8"))
    for mod in list(data.get("modules", {}).values()):
        cells = mod.get("cells", {})
        net_by_bits: dict[tuple[int, ...], list[str]] = {}
        for nk, nv in mod.get("netnames", {}).items():
            key = tuple(nv.get("bits", []))
            net_by_bits.setdefault(key, []).append(nk)

        wide_pmux: dict[str, tuple[dict, str, str]] = {}
        for k, v in cells.items():
            if v.get("type") != "$pmux" or len(v.get("connections", {}).get("B", [])) < 256:
                continue
            y_nets = net_by_bits.get(tuple(v["connections"].get("Y", [])), [])
            joined = " ".join(y_nets)
            if "bias_tbl_host_rdata" in joined:
                wide_pmux[k] = (v, "bias_tbl_16x32_host", "REGFILE_16x32_BIAS")
            elif "bias_tbl_core_val" in joined:
                wide_pmux[k] = (v, "bias_tbl_16x32_core", "REGFILE_16x32_BIAS")
            elif "out_buf" in joined:
                wide_pmux[k] = (v, "out_buf_16x32", "REGFILE_16x32_OUT")
        if not wide_pmux:
            continue
        reg_bits: set[int] = set()
        for v, _lbl, _mtype in wide_pmux.values():
            reg_bits.update(v["connections"]["B"])
        to_drop = set(wide_pmux.keys())
        for k, v in cells.items():
            if v.get("type") in ("$adffe", "$adff", "$dff", "$dffe"):
                q = set(v.get("connections", {}).get("Q", []))
                if q and q.issubset(reg_bits):
                    to_drop.add(k)
        # Iteratively prune dead byte-lane write-mux & index-decode cones feeding dropped regs
        for _ in range(24):
            needed_bits: set[int] = set()
            for p in mod.get("ports", {}).values():
                needed_bits.update(p.get("bits", []))
            for k, v in cells.items():
                if k in to_drop:
                    continue
                for pname, bits in v.get("connections", {}).items():
                    if v.get("port_directions", {}).get(pname) in ("input", "inout"):
                        needed_bits.update(bits)
            changed = False
            for k, v in cells.items():
                if k in to_drop or v.get("type") not in ("$mux", "$reduce_and", "$eq", "$logic_and"):
                    continue
                outs: set[int] = set()
                for pname, bits in v.get("connections", {}).items():
                    if v.get("port_directions", {}).get(pname) == "output":
                        outs.update(bits)
                if outs and outs.isdisjoint(needed_bits):
                    to_drop.add(k)
                    changed = True
            if not changed:
                break
        for k in to_drop:
            del cells[k]
        for _pname, (pmux, label, mod_type) in wide_pmux.items():
            src = pmux.get("attributes", {}).get("src", "")
            if mod_type not in data["modules"]:
                data["modules"][mod_type] = {
                    "attributes": {"blackbox": "00000000000000000000000000000001"},
                    "ports": {
                        "raddr": {"direction": "input", "bits": [2, 3, 4, 5]},
                        "rdata": {"direction": "output", "bits": list(range(6, 38))},
                    },
                    "cells": {},
                    "netnames": {},
                }
            cells[f"u_{label}"] = {
                "hide_name": 0,
                "type": mod_type,
                "parameters": {},
                "attributes": {"src": src},
                "port_directions": {"raddr": "input", "rdata": "output"},
                "connections": {
                    "raddr": pmux["connections"]["S"][:4],
                    "rdata": pmux["connections"]["Y"],
                },
            }
    dst_json.write_text(json.dumps(data), encoding="utf-8")


def run_rtl_svg(spec: dict, runner: list[str]) -> dict:
    res_dir = ROOT / spec["results_dir"]
    res_dir.mkdir(parents=True, exist_ok=True)
    json_out = res_dir / f"rtl_{spec['name']}.json"
    svg_out = res_dir / f"rtl_{spec['name']}.svg"
    png_out = res_dir / f"rtl_{spec['name']}.png"

    json_rel = f"{spec['results_dir']}/rtl_{spec['name']}.json"
    svg_rel = f"{spec['results_dir']}/rtl_{spec['name']}.svg"
    rtl_files = " ".join(spec["rtl"])
    if spec.get("blackbox_v"):
        bb_rel = spec["blackbox_v"]
        yosys_script = (
            f"read_verilog -lib {bb_rel}; read_verilog -sv {rtl_files}; "
            f"prep -top {spec['top']}; opt; write_json {json_rel}"
        )
    else:
        yosys_script = f"read_verilog -sv {rtl_files}; prep -top {spec['top']}; opt; write_json {json_rel}"
    run_cmd((runner + ["yosys"] if runner else ["yosys"]) + ["-p", yosys_script])

    netlist_input_rel = json_rel
    viz_tmp_path: Path | None = None
    if spec.get("blackbox_v"):
        viz_tmp_path = res_dir / f".rtl_{spec['name']}_viz.tmp.json"
        _collapse_wide_regfiles_for_svg(json_out, viz_tmp_path)
        netlist_input_rel = f"{spec['results_dir']}/{viz_tmp_path.name}"

    try:
        if shutil.which("npx"):
            run_cmd(["npx", "-y", "netlistsvg", netlist_input_rel, "-o", svg_rel])
        elif shutil.which("netlistsvg"):
            run_cmd(["netlistsvg", netlist_input_rel, "-o", svg_rel])
    finally:
        if viz_tmp_path and viz_tmp_path.exists():
            viz_tmp_path.unlink()

    if svg_out.is_file():
        # Full-frame rasterization via resvg-py (avoids headless Chrome clipping)
        render_code = (
            "import resvg_py; from pathlib import Path; "
            f"svg = Path({str(svg_out)!r}).read_text(encoding='utf-8'); "
            "png = resvg_py.svg_to_bytes(svg_string=svg, background='#ffffff'); "
            f"Path({str(png_out)!r}).write_bytes(png); print('RESVG_OK', len(png))"
        )
        uv_bin = shutil.which("uv") or (str(Path.home() / ".local/bin/uv") if (Path.home() / ".local/bin/uv").is_file() else None)
        if uv_bin:
            run_cmd([uv_bin, "run", "--with", "resvg-py", "python3", "-c", render_code], check=False)
        else:
            run_cmd([sys.executable, "-c", render_code], check=False)

    return {"rtl_svg": str(svg_out.relative_to(ROOT)) if svg_out.is_file() else None,
            "rtl_png": str(png_out.relative_to(ROOT)) if png_out.is_file() else None}


def run_gds(spec: dict, runner: list[str], pdk_root: Path) -> dict:
    res_dir = ROOT / spec["results_dir"]
    res_dir.mkdir(parents=True, exist_ok=True)
    top = spec["top"]

    # Run LibreLane on native Linux filesystem (persistent under WSL2 ~/yekvo_runtime/work, /tmp on Colab)
    if HOME_RUNTIME.is_dir():
        work_base = HOME_RUNTIME / "work"
        work_base.mkdir(parents=True, exist_ok=True)
        work_dir = work_base / f"librelane_{spec['name']}"
    else:
        work_dir = Path("/tmp") / f"librelane_{spec['name']}"
    if work_dir.exists():
        shutil.rmtree(work_dir)
    work_dir.mkdir(parents=True, exist_ok=True)

    # Mirror config + rtl preserving relative dir::../../rtl/... structure
    (work_dir / "config" / spec["name"]).mkdir(parents=True, exist_ok=True)
    cfg_src_dir = (ROOT / spec["config"]).parent
    for item in cfg_src_dir.iterdir():
        if item.is_file():
            shutil.copy2(item, work_dir / "config" / spec["name"] / item.name)
    for rel_rtl in spec["rtl"]:
        dst_rtl = work_dir / rel_rtl
        dst_rtl.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(ROOT / rel_rtl, dst_rtl)

    if spec.get("stage_p2_macro"):
        p2_final = HOME_RUNTIME / "work/librelane_p2_simd4/config/p2_simd4/runs/p2_simd4_r5/final"
        if not (p2_final / "gds/npu_p2_simd4_ppu.gds").is_file():
            raise RuntimeError(f"Signed-off P2 macro final dir not found: {p2_final}")
        m_dst = work_dir / "macros/npu_p2_simd4_ppu"
        m_dst.mkdir(parents=True, exist_ok=True)
        for sub, fname in [
            ("gds", "npu_p2_simd4_ppu.gds"),
            ("lef", "npu_p2_simd4_ppu.lef"),
            ("spice", "npu_p2_simd4_ppu.spice"),
            ("mag", "npu_p2_simd4_ppu.mag"),
            ("pnl", "npu_p2_simd4_ppu.pnl.v"),
            ("lib/nom_tt_025C_1v80", "npu_p2_simd4_ppu__nom_tt_025C_1v80.lib"),
            ("lib/nom_ss_100C_1v60", "npu_p2_simd4_ppu__nom_ss_100C_1v60.lib"),
            ("lib/nom_ff_n40C_1v95", "npu_p2_simd4_ppu__nom_ff_n40C_1v95.lib"),
        ]:
            src_f = p2_final / sub / fname
            if src_f.is_file():
                shutil.copy2(src_f, m_dst / fname)

    env = os.environ.copy()
    env["APPIMAGE_EXTRACT_AND_RUN"] = "1"
    env["PDK_ROOT"] = str(pdk_root)

    run_tag = f"{spec['name']}_r1"
    cfg_work = work_dir / "config" / spec["name"] / "config.json"
    ll_cmd = (runner + ["librelane"] if runner else ["librelane"]) + [
        "--pdk-root", str(pdk_root),
        "--pdk", "sky130A",
        "--run-tag", run_tag,
        str(cfg_work),
    ]
    proc = run_cmd(ll_cmd, cwd=work_dir, env=env, check=False, stream=True)
    (work_dir / "librelane_flow.log").write_text(proc.stdout, encoding="utf-8")
    shutil.copy2(work_dir / "librelane_flow.log", res_dir / "librelane_flow.log")
    if proc.returncode != 0:
        print(proc.stdout[-4000:], flush=True)
        raise RuntimeError(f"LibreLane failed (exit={proc.returncode}); see {res_dir / 'librelane_flow.log'}")

    run_dir = work_dir / "config" / spec["name"] / "runs" / run_tag
    if not run_dir.is_dir():
        run_dir = work_dir / "runs" / run_tag
    final_dir = run_dir / "final"
    metrics_src = final_dir / "metrics.json"
    if not metrics_src.is_file():
        found = list(run_dir.rglob("metrics.json"))
        if not found:
            raise RuntimeError(f"metrics.json not found under {run_dir}")
        metrics_src = found[0]

    shutil.copy2(metrics_src, res_dir / "final_metrics.json")

    gds_src = final_dir / "gds" / f"{top}.gds"
    if not gds_src.is_file():
        raise RuntimeError(f"Final GDS not found: {gds_src}")

    # Copy full sign-off deliverables locally (.gitignore excludes bulky .gds/.def/.sdf/.pnl.v)
    for sub, ext in [("gds", ".gds"), ("def", ".def"), ("lef", ".lef"), ("nl", ".nl.v"), ("pnl", ".pnl.v")]:
        cand = final_dir / sub / f"{top}{ext}"
        if cand.is_file():
            shutil.copy2(cand, res_dir / f"{top}{ext}")
    sdf_cand = final_dir / "sdf" / "nom_tt_025C_1v80" / f"{top}__nom_tt_025C_1v80.sdf"
    if sdf_cand.is_file():
        shutil.copy2(sdf_cand, res_dir / sdf_cand.name)

    # Convert GDS -> compact OASIS (.oas) and render HD 2400x2400 PNG via KLayout
    oas_work = work_dir / f"{top}.oas"
    png_work = work_dir / f"{top}_gds_hd.png"
    lyp_path = pdk_root / "sky130A/libs.tech/klayout/tech/sky130A.lyp"

    klayout_py = (
        "import klayout.db as db, klayout.lay as lay, pathlib; "
        f"layout = db.Layout(); layout.read({str(gds_src)!r}); "
        f"layout.write({str(oas_work)!r}); "
        "lv = lay.LayoutView(); "
        f"lv.load_layout({str(gds_src)!r}, 0); "
        f"lyp = {str(lyp_path)!r}; "
        "pathlib.Path(lyp).is_file() and lv.load_layer_props(lyp); "
        "lv.max_hier(); lv.zoom_fit(); "
        "lv.set_config('background-color', '#0f172a'); "
        "lv.set_config('grid-visible', 'false'); "
        f"lv.save_image({str(png_work)!r}, 2400, 2400); "
        "print('KLAYOUT_OAS_AND_PNG_OK')"
    )
    run_cmd((runner + ["python3"] if runner else ["python3"]) + ["-c", klayout_py], env=env)
    shutil.copy2(oas_work, res_dir / f"{top}.oas")
    shutil.copy2(png_work, res_dir / f"{top}_gds_hd.png")

    metrics = json.loads((res_dir / "final_metrics.json").read_text(encoding="utf-8"))

    # Parse 9-corner worst setup/hold slack and sign-off DRC/LVS/Antenna counters
    setup_slacks = [v for k, v in metrics.items() if k.startswith("timing__setup__ws__corner:") and isinstance(v, (int, float))]
    hold_slacks = [v for k, v in metrics.items() if k.startswith("timing__hold__ws__corner:") and isinstance(v, (int, float))]
    worst_setup = min(setup_slacks) if setup_slacks else metrics.get("timing__setup__ws")
    worst_hold = min(hold_slacks) if hold_slacks else metrics.get("timing__hold__ws")

    magic_drc = int(metrics.get("magic__drc_error__count", -1))
    klayout_drc = int(metrics.get("klayout__drc_error__count", -1))
    route_drc = int(metrics.get("route__drc_errors", -1))
    lvs_err = int(metrics.get("design__lvs_error__count", -1))
    ant_err = int(metrics.get("antenna__violating__nets", 0))
    stdcells = int(metrics.get("design__instance__count__stdcell", 0))
    die_area = float(metrics.get("design__die__area", 0.0))

    # Count any non-empty power-grid error reports produced by OpenROAD pdngen
    pdn_grid_errors = 0
    for rpt in run_dir.rglob("*-grid-errors.rpt"):
        txt = rpt.read_text(encoding="utf-8", errors="replace").strip()
        if txt:
            pdn_grid_errors += len(txt.splitlines())
            print(f"PDN_GRID_ERROR_RPT {rpt.name}:\n{txt[:1000]}", flush=True)

    if any(x != 0 for x in [magic_drc, klayout_drc, route_drc, lvs_err, ant_err, pdn_grid_errors]):
        raise RuntimeError(
            f"Sign-off gate FAILED: magic_drc={magic_drc}, klayout_drc={klayout_drc}, "
            f"route_drc={route_drc}, lvs={lvs_err}, antenna={ant_err}, pdn_grid={pdn_grid_errors}"
        )
    if worst_setup is None or worst_setup <= 0 or worst_hold is None or worst_hold < 0:
        raise RuntimeError(f"Timing sign-off FAILED: worst_setup={worst_setup}, worst_hold={worst_hold}")
    if len(setup_slacks) < 9:
        raise RuntimeError(f"Timing sign-off FAILED: expected 9 PVT corners, got {len(setup_slacks)}")

    macro_count = int(metrics.get("design__instance__count__macros", 0))
    return {
        "die_bbox_um": metrics.get("design__die__bbox"),
        "die_area_um2": round(die_area, 2),
        "die_area_mm2": round(die_area / 1e6, 5),
        "stdcell_count": stdcells,
        "macro_count": macro_count,
        "core_util_pct": round(float(metrics.get("design__instance__utilization__stdcell", 0.0)) * 100.0, 2),
        "wirelength_um": int(metrics.get("route__wirelength", 0)),
        "via_count": int(metrics.get("route__vias", 0)),
        "corners_checked": len(setup_slacks),
        "worst_setup_slack_ns": round(float(worst_setup), 4),
        "worst_hold_slack_ns": round(float(worst_hold), 4),
        "nom_setup_slack_ns": round(float(metrics.get("timing__setup__ws__corner:nom_tt_025C_1v80", worst_setup)), 4),
        "power_nom_mw": round(float(metrics.get("power__total", metrics.get("power__total__corner:nom_tt_025C_1v80", 0.0))) * 1000.0, 4),
        "ir_drop_worst_mv": round(float(metrics.get("ir__drop__worst", 0.0)) * 1000.0, 4),
        "magic_drc": magic_drc,
        "klayout_drc": klayout_drc,
        "route_drc": route_drc,
        "lvs_errors": lvs_err,
        "antenna_violations": ant_err,
        "power_grid_errors": pdn_grid_errors,
        "oas_path": f"{spec['results_dir']}/{top}.oas",
        "gds_png_path": f"{spec['results_dir']}/{top}_gds_hd.png",
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="Unified SKY130A NPU Phase Runner (WSL2 == Colab)")
    parser.add_argument("--phase", choices=list(PHASE_SPECS.keys()), required=True)
    parser.add_argument("--mode", choices=["sim", "rtl_svg", "gds", "all"], default="all")
    args = parser.parse_args()

    spec = PHASE_SPECS[args.phase]
    res_dir = ROOT / spec["results_dir"]
    res_dir.mkdir(parents=True, exist_ok=True)
    manifest_path = res_dir / "evidence_manifest.json"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8")) if manifest_path.is_file() else {}

    require_pdk = args.mode in ("gds", "all") or (bool(spec.get("openram_sim_v")) and args.mode == "sim")
    runtime_env, runner, pdk_root = detect_runtime(require_pdk=require_pdk)
    liberty = pdk_root / "sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib"

    manifest.update({
        "phase": spec["name"],
        "top_module": spec["top"],
        "timestamp_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "runtime_env": runtime_env,
        "rtl_sha256": sha256_files([ROOT / r for r in spec["rtl"]]),
        "liberty_sha256": sha256_file(liberty) if liberty.is_file() else None,
        "rt_max_layer": "met4",
        "pdn_multilayer": bool(spec.get("pdn_multilayer", False)),
        "clock_period_ns": 25.0,
    })
    if "magic_drc_use_gds" in spec:
        manifest["magic_drc_use_gds"] = bool(spec["magic_drc_use_gds"])
    if "magic_drc_maglefs" in spec:
        manifest["magic_drc_maglefs"] = list(spec["magic_drc_maglefs"])
    if "klayout_drc_full_gds" in spec:
        manifest["klayout_drc_full_gds"] = bool(spec["klayout_drc_full_gds"])
    if "primary_gdsii_streamout_tool" in spec:
        manifest["primary_gdsii_streamout_tool"] = spec["primary_gdsii_streamout_tool"]
    if spec.get("openram_lib"):
        or_lib = pdk_root / spec["openram_lib"]
        if or_lib.is_file():
            manifest["sram_macro_liberty_sha256"] = sha256_file(or_lib)

    if args.mode in ("sim", "all"):
        manifest.update(run_sim(spec, runner, pdk_root=pdk_root))
    if args.mode in ("rtl_svg", "all"):
        manifest.update(run_rtl_svg(spec, runner))
    if args.mode in ("gds", "all"):
        manifest.update(run_gds(spec, runner, pdk_root))

    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print("EVIDENCE_MANIFEST_WRITTEN:", manifest_path, flush=True)
    print(json.dumps(manifest, indent=2), flush=True)


if __name__ == "__main__":
    main()
