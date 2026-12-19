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
import shutil
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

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
    }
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
        wsl_apprun = Path("/home/ridhojati/yekvo_runtime/extracted/squashfs-root/AppRun")
        wsl_appimg = Path("/home/ridhojati/yekvo_runtime/librelane.AppImage")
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
            Path("/home/ridhojati/yekvo_runtime/pdk"),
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
            "and WSL2 /home/ridhojati/yekvo_runtime/). Run Colab Cell 0 auto-extract shim first."
        )
    return runtime_env, (runner_cmd or []), pdk_root


def run_cmd(cmd: list[str], cwd: Path = ROOT, env: dict[str, str] | None = None, check: bool = True, stream: bool = False) -> subprocess.CompletedProcess:
    print("RUN:", " ".join(cmd), flush=True)
    if stream:
        lines: list[str] = []
        proc = subprocess.Popen(cmd, cwd=str(cwd), env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, bufsize=1)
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
    proc = subprocess.run(cmd, cwd=str(cwd), env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if proc.returncode != 0 and check:
        print(proc.stdout[-4000:], flush=True)
        raise RuntimeError(f"Command failed (exit={proc.returncode}): {' '.join(cmd)}")
    return proc


def run_sim(spec: dict, runner: list[str]) -> dict:
    res_dir = ROOT / spec["results_dir"]
    res_dir.mkdir(parents=True, exist_ok=True)
    work_tmp = Path("/tmp") / f"npu_{spec['name']}_sim"
    work_tmp.mkdir(parents=True, exist_ok=True)

    run_cmd([sys.executable, str(ROOT / spec["golden_script"])])

    iverilog_cmd = runner + ["iverilog"] if runner else ["iverilog"]
    vvp_cmd = runner + ["vvp"] if runner else ["vvp"]

    for files, marker in spec["unit_tbs"]:
        out_vvp = work_tmp / (Path(files[-1]).stem + ".vvp")
        run_cmd(iverilog_cmd + ["-g2012", "-o", str(out_vvp)] + files)
        proc = run_cmd(vvp_cmd + [str(out_vvp)])
        if marker not in proc.stdout:
            raise RuntimeError(f"Unit TB missing marker {marker}:\n{proc.stdout}")

    main_vvp = work_tmp / f"sim_{spec['name']}.vvp"
    run_cmd(iverilog_cmd + ["-g2012", "-o", str(main_vvp)] + spec["rtl"] + [spec["main_tb"]])
    proc = run_cmd(vvp_cmd + [str(main_vvp)])
    print(proc.stdout.strip(), flush=True)
    if spec["pass_marker"] not in proc.stdout:
        raise RuntimeError(f"Main TB missing pass marker '{spec['pass_marker']}'")
    (res_dir / "sim_output.log").write_text(proc.stdout, encoding="utf-8")

    return {"sim_pass": True, "sim_cases": spec["expected_cases"]}


def run_rtl_svg(spec: dict, runner: list[str]) -> dict:
    res_dir = ROOT / spec["results_dir"]
    res_dir.mkdir(parents=True, exist_ok=True)
    json_out = res_dir / f"rtl_{spec['name']}.json"
    svg_out = res_dir / f"rtl_{spec['name']}.svg"
    png_out = res_dir / f"rtl_{spec['name']}.png"

    json_rel = f"{spec['results_dir']}/rtl_{spec['name']}.json"
    svg_rel = f"{spec['results_dir']}/rtl_{spec['name']}.svg"
    rtl_files = " ".join(spec["rtl"])
    yosys_script = f"read_verilog -sv {rtl_files}; prep -top {spec['top']}; opt; write_json {json_rel}"
    run_cmd((runner + ["yosys"] if runner else ["yosys"]) + ["-p", yosys_script])

    if shutil.which("npx"):
        run_cmd(["npx", "-y", "netlistsvg", json_rel, "-o", svg_rel])
    elif shutil.which("netlistsvg"):
        run_cmd(["netlistsvg", json_rel, "-o", svg_rel])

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

    # Run LibreLane on native Linux filesystem (fast on both WSL2 & Colab)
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

    if any(x != 0 for x in [magic_drc, klayout_drc, route_drc, lvs_err, ant_err]):
        raise RuntimeError(
            f"Sign-off gate FAILED: magic_drc={magic_drc}, klayout_drc={klayout_drc}, "
            f"route_drc={route_drc}, lvs={lvs_err}, antenna={ant_err}"
        )
    if worst_setup is None or worst_setup < 0 or worst_hold is None or worst_hold < 0:
        raise RuntimeError(f"Timing sign-off FAILED: worst_setup={worst_setup}, worst_hold={worst_hold}")

    return {
        "die_bbox_um": metrics.get("design__die__bbox"),
        "die_area_um2": round(die_area, 2),
        "die_area_mm2": round(die_area / 1e6, 5),
        "stdcell_count": stdcells,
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

    require_pdk = args.mode in ("gds", "all")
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
        "clock_period_ns": 25.0,
    })

    if args.mode in ("sim", "all"):
        manifest.update(run_sim(spec, runner))
    if args.mode in ("rtl_svg", "all"):
        manifest.update(run_rtl_svg(spec, runner))
    if args.mode in ("gds", "all"):
        manifest.update(run_gds(spec, runner, pdk_root))

    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print("EVIDENCE_MANIFEST_WRITTEN:", manifest_path, flush=True)
    print(json.dumps(manifest, indent=2), flush=True)


if __name__ == "__main__":
    main()
