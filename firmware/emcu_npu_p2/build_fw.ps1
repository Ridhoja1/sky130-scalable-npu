# Build bare-metal ARM Cortex-M3 firmware for Tang Nano 4K (EMCU + npu_p2_simd4_ppu)
$ErrorActionPreference = "Stop"
$fwDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$repo  = Resolve-Path (Join-Path $fwDir "..\..")
$build = Join-Path $fwDir "build"
New-Item -ItemType Directory -Force -Path $build | Out-Null

# Add Arm GNU Toolchain to PATH if not already present
$armBins = Get-ChildItem -Path "C:\Program Files (x86)\Arm GNU Toolchain*","C:\Program Files\Arm GNU Toolchain*" -Directory -ErrorAction SilentlyContinue |
    ForEach-Object { Get-ChildItem -Path $_.FullName -Recurse -Filter "arm-none-eabi-gcc.exe" -ErrorAction SilentlyContinue } |
    Select-Object -First 1 -ExpandProperty DirectoryName
if ($armBins) { $env:PATH = "$armBins;" + $env:PATH }

$hdr = Join-Path $fwDir "mlp_model_data.h"
if (-not (Test-Path $hdr)) { throw "Missing $hdr! Run ml/train_export_int8.py --sync-firmware first." }

$elf = Join-Path $build "emcu_npu_p2.elf"
$bin = Join-Path $build "emcu_npu_p2.bin"

arm-none-eabi-gcc -mcpu=cortex-m3 -mthumb -O2 -ffreestanding -nostdlib -Wall -Wextra `
    -I "$fwDir" -T (Join-Path $fwDir "linker.ld") `
    (Join-Path $fwDir "startup.S") (Join-Path $fwDir "main.c") -o "$elf"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

arm-none-eabi-objcopy -O binary "$elf" "$bin"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

arm-none-eabi-size "$elf"
$len = (Get-Item $bin).Length
Write-Output "FW_BUILD_OK bin=$bin size_bytes=$len (limit=32768)"
if ($len -gt 32768) { throw "Firmware exceeds 32 KB FLASH256K!" }
