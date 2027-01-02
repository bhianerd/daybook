<#
.SYNOPSIS
  Set up the Daybook pipeline on a Windows PC with an NVIDIA GPU (tested target: RTX 2060 Super, 8 GB).

.DESCRIPTION
  Creates <repo>\.venv with Python 3.12, installs PyTorch with CUDA, the pinned pipeline
  dependencies (faster-whisper, pyannote.audio 4.x, SpeechBrain), checks ffmpeg, creates the
  data root, and runs `daybook doctor`.

  Usage (PowerShell, from anywhere):
    powershell -ExecutionPolicy Bypass -File pipeline\scripts\setup-pc.ps1
    ... -CpuOnly          # no NVIDIA GPU
    ... -Cuda cu126       # pick another PyTorch CUDA build
    ... -DataRoot D:\Daybook

  Notes on cuBLAS / cuDNN (needed by faster-whisper's CTranslate2 on GPU):
    CTranslate2 4.5+ needs cuBLAS for CUDA 12 and cuDNN 9. The PyTorch CUDA wheel ships both
    DLLs in .venv\Lib\site-packages\torch\lib, and Daybook adds that folder (and any
    site-packages\nvidia\*\bin) to the DLL search path at runtime, so no PATH edits are needed.
    If `daybook doctor --full` still reports a missing cublas64_12.dll / cudnn*64_9.dll, run this
    script with -NvidiaWheels to install nvidia-cublas-cu12 and nvidia-cudnn-cu12 as well.
    You only need an up-to-date NVIDIA driver; the CUDA Toolkit itself is not required.
#>
param(
  [string]$Python = "3.12",
  [string]$Cuda = "cu128",
  [switch]$CpuOnly,
  [switch]$NvidiaWheels,
  [string]$DataRoot = ""
)
$ErrorActionPreference = "Stop"

$Pipeline = Split-Path -Parent $PSScriptRoot
$Repo = Split-Path -Parent $Pipeline
$Venv = Join-Path $Repo ".venv"
$Py = Join-Path $Venv "Scripts\python.exe"

function Step($msg) { Write-Host "`n==> $msg" -ForegroundColor Cyan }

Step "Python $Python virtual environment at $Venv"
if (-not (Test-Path $Py)) {
  if (-not (Get-Command py -ErrorAction SilentlyContinue)) {
    throw "The 'py' launcher was not found. Install Python $Python (winget install Python.Python.$Python) and rerun."
  }
  & py "-$Python" -m venv $Venv
}
& $Py -m pip install --upgrade pip wheel | Out-Null

Step "PyTorch 2.8.0 ($(if ($CpuOnly) {'CPU'} else {$Cuda}))"
$TorchIndex = if ($CpuOnly) { "https://download.pytorch.org/whl/cpu" } else { "https://download.pytorch.org/whl/$Cuda" }
& $Py -m pip install "torch==2.8.0" "torchaudio==2.8.0" --index-url $TorchIndex

Step "Pinned pipeline dependencies (requirements-pc.txt)"
& $Py -m pip install -r (Join-Path $Pipeline "requirements-pc.txt")
& $Py -m pip install --no-deps -e $Pipeline

if ($NvidiaWheels -and -not $CpuOnly) {
  Step "cuBLAS 12 / cuDNN 9 wheels"
  & $Py -m pip install "nvidia-cublas-cu12" "nvidia-cudnn-cu12==9.*"
}

Step "ffmpeg"
if (-not (Get-Command ffmpeg -ErrorAction SilentlyContinue)) {
  if (Get-Command winget -ErrorAction SilentlyContinue) {
    winget install --id Gyan.FFmpeg -e --accept-source-agreements
    Write-Host "ffmpeg installed. Open a new terminal so PATH picks it up."
  } else {
    Write-Warning "ffmpeg not found. Install it (https://www.gyan.dev/ffmpeg/builds/) and add its bin folder to PATH."
  }
}

Step "Data root"
if ($DataRoot) {
  [Environment]::SetEnvironmentVariable("DAYBOOK_HOME", $DataRoot, "User")
  $env:DAYBOOK_HOME = $DataRoot
}
$Home_ = if ($env:DAYBOOK_HOME) { $env:DAYBOOK_HOME } else { Join-Path $env:USERPROFILE "Daybook" }
New-Item -ItemType Directory -Force -Path $Home_ | Out-Null
Write-Host "Data root: $Home_ (audio, transcripts and voiceprints live only here)"
$Secrets = Join-Path $Home_ "secrets.toml"
if (-not $env:HF_TOKEN -and -not (Test-Path $Secrets)) {
  Write-Host @"
To use pyannote community-1 (better speaker separation):
  1. Accept the terms at https://huggingface.co/pyannote/speaker-diarization-community-1
  2. Create a read token at https://huggingface.co/settings/tokens
  3. Put it in $Secrets as:   hf_token = "hf_..."
     (or set the HF_TOKEN environment variable). Never put it in the repo.
Without a token Daybook uses the ungated ECAPA + clustering backend.
"@
}

Step "Checking the setup"
& $Py -m daybook doctor
Write-Host "`nDone. Process a day with:  $Py -m daybook process <folder-of-audio>"
