<#
.SYNOPSIS
    flv / wmv / 3gp などの動画を、画質をほぼ落とさずに mp4(H.264/H.265) へ一括変換する。

.DESCRIPTION
    CRF(固定品質)方式で、ソースの解像度に合わせて自動でエンコード設定を調整する。
    - ドラッグ&ドロップ対応: Convert-ToMp4.cmd にファイル/フォルダを投げ込めば実行。
    - 元ファイルは削除しない(既定)。-DeleteOriginal で変換成功後に削除可能。
    - 出力が既に存在する場合はスキップ(再実行に安全)。
    - 一時ファイルに書き出してから本番名へリネーム(中断時に壊れた mp4 を残さない)。
    - 変換結果はスクリプトと同じ場所の convert-log.txt に追記。

.PARAMETER Paths
    変換対象のファイル/フォルダ(複数可)。D&D 時はここに渡される。
    フォルダ -> その中の対象動画を <フォルダ>\converted へ出力。
    ファイル -> <ファイルの親>\converted へ出力。

.EXAMPLE
    .\Convert-ToMp4.ps1 "D:\videos"
.EXAMPLE
    .\Convert-ToMp4.ps1 -Paths "D:\a.flv","D:\clips" -Codec h265
.EXAMPLE
    .\Convert-ToMp4.ps1 -InputDir "D:\videos" -Recurse -DeleteOriginal
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0, ValueFromRemainingArguments = $true)]
    [string[]] $Paths,                                  # D&D: 投げ込まれたファイル/フォルダ
    [string]   $InputDir,                               # Paths 未指定時の入力フォルダ
    [string]   $OutputDir,                              # 既定: 各対象の親\converted
    [switch]   $Recurse,
    [ValidateSet("h264","h265")]
    [string]   $Codec     = "h264",
    [string]   $Preset    = "slow",                     # slow ほど効率良(時間↑)。medium / fast も可
    [int]      $Crf       = 0,                          # 0=自動(解像度で決定)。手動指定も可
    [switch]   $ForceReencode,                          # 既に mp4 対応コーデックでも強制的に再エンコード
    [switch]   $DeleteOriginal,
    [string[]] $Extensions = @("flv","wmv","3gp","3g2","avi","mpg","mpeg","asf","rm","rmvb","vob","ts","webm","mkv","mov","m4v","ogv")
)

$ErrorActionPreference = "Stop"

# ffmpeg / ffprobe は UTF-8 で出力する。日本語版 Windows の既定(CP932)で読むと、
# パス内の日本語が文字化けし、JSON 中に不正な \ エスケープが生まれて ConvertFrom-Json が
# 失敗する(例: "...\2017..."). 子プロセス出力を UTF-8 として読むよう明示する。
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
try { [Console]::OutputEncoding = $utf8NoBom } catch {}
$OutputEncoding = $utf8NoBom

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$logFile   = Join-Path $scriptDir "convert-log.txt"

function Write-Log([string]$msg) {
    $line = "{0}  {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $msg
    Write-Host $line
    Add-Content -Path $logFile -Value $line -Encoding UTF8
}

# --- ffmpeg / ffprobe の場所解決(PATH 未反映でも winget 配置先を探す) -----------
function Resolve-Tool([string]$name) {
    $c = Get-Command $name -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    $pkg = Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Packages"
    if (Test-Path $pkg) {
        $hit = Get-ChildItem -Path $pkg -Recurse -Filter "$name.exe" -ErrorAction SilentlyContinue |
               Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
    return $null
}
$ffmpeg  = Resolve-Tool "ffmpeg"
$ffprobe = Resolve-Tool "ffprobe"
if (-not $ffmpeg -or -not $ffprobe) {
    Write-Error "ffmpeg/ffprobe が見つかりません。`n  winget install Gyan.FFmpeg  で導入してください。"
    return
}

# --- 解像度から CRF を自動決定 ------------------------------------------------
function Get-AutoCrf([int]$height, [string]$codec) {
    # H.264 は CRF18前後が"視覚的にほぼ無劣化"。H.265 は同品質を +3 で得られる。
    if     ($height -ge 1440) { $base = 20 }
    elseif ($height -ge 1080) { $base = 19 }
    elseif ($height -ge 720)  { $base = 18 }
    else                      { $base = 18 }   # SD(flv/3gp/wmv に多い): 細部維持のため低め
    if ($codec -eq "h265") { $base += 3 }
    return $base
}

$encoder = if ($Codec -eq "h265") { "libx265" } else { "libx264" }

# --- 1ファイルを変換 ----------------------------------------------------------
# 戻り値: "ok" / "skip" / "fail"
function Convert-One([string]$inFile, [string]$outDir) {
    New-Item -ItemType Directory -Force -Path $outDir | Out-Null
    $base    = [System.IO.Path]::GetFileNameWithoutExtension($inFile)
    $ext     = [System.IO.Path]::GetExtension($inFile).TrimStart(".")
    $name    = Split-Path $inFile -Leaf
    $outPath = Join-Path $outDir ($base + ".mp4")

    # 同一実行内で出力名が衝突(例: sample.wmv と sample.flv)した場合は元拡張子を付けて区別
    if ($script:claimed.Contains($outPath)) { $outPath = Join-Path $outDir ($base + "." + $ext + ".mp4") }
    $i = 1
    while ($script:claimed.Contains($outPath)) {
        $outPath = Join-Path $outDir ("{0}.{1}_{2}.mp4" -f $base, $ext, $i); $i++
    }
    $script:claimed.Add($outPath) | Out-Null
    $tmpPath = "$outPath.tmp.mp4"

    if (Test-Path $outPath) { Write-Log "SKIP (既存): $name"; return "skip" }

    try {
        $json  = & $ffprobe -v quiet -print_format json -show_streams -show_format -- "$inFile" | ConvertFrom-Json
        $vs    = $json.streams | Where-Object { $_.codec_type -eq "video" } | Select-Object -First 1
        $audio = $json.streams | Where-Object { $_.codec_type -eq "audio" } | Select-Object -First 1
        if (-not $vs) { Write-Log "SKIP (映像なし): $name"; return "skip" }
        $height = [int]$vs.height
        $duration = 0.0
        if ($json.format -and $json.format.duration) {
            [double]::TryParse($json.format.duration, [ref]$duration) | Out-Null
        }
    } catch {
        Write-Log "FAIL (probe): $name  $($_.Exception.Message)"; return "fail"
    }

    $vcodec = "$($vs.codec_name)".ToLower()
    $acodec = if ($audio) { "$($audio.codec_name)".ToLower() } else { $null }

    # --- 映像: 既に mp4 対応コーデックなら無劣化リマックス、それ以外は CRF 再エンコード ---
    $remuxableVideo = @("h264","hevc","mpeg4")        # mp4 にそのまま入れられる(=コピーで劣化ゼロ)
    if (-not $ForceReencode -and ($remuxableVideo -contains $vcodec)) {
        $videoArgs = @("-c:v","copy")
        $mode = "REMUX"
        $tag  = "$vcodec copy 無劣化"
    } else {
        $useCrf = if ($Crf -gt 0) { $Crf } else { Get-AutoCrf $height $Codec }
        $videoArgs = @("-c:v",$encoder,"-crf","$useCrf","-preset",$Preset,"-pix_fmt","yuv420p")
        $mode = "ENC  "
        $tag  = "{0}p crf={1}" -f $height, $useCrf
    }

    # --- 音声: mp4 対応コーデックならコピー、それ以外は AAC 192k へ ---
    # Speex 等の古い音声は「チャンネル数はあるがレイアウト未定義(1 channels)」で、
    # そのまま aac へ渡すと "Unsupported channel layout" で失敗する。
    # 再エンコード時はソースのチャンネル数を -ac で明示してレイアウトを確定させる。
    $achannels = if ($audio -and $audio.channels) { [int]$audio.channels } else { 2 }
    if ($achannels -lt 1) { $achannels = 2 }
    $copyableAudio = @("aac","mp3","ac3","eac3","alac")
    $audioArgs = if (-not $audio) {
        @()                                            # 音声なし
    } elseif ($copyableAudio -contains $acodec) {
        @("-c:a","copy")
    } else {
        @("-c:a","aac","-b:a","192k","-ac","$achannels")
    }

    $ffArgs = @(
        "-hide_banner","-loglevel","error","-nostats",
        "-progress","pipe:1","-stats_period","0.5",
        "-i","$inFile",
        "-map","0:v:0","-map","0:a:0?"
    ) + $videoArgs + $audioArgs + @(
        "-movflags","+faststart",
        "-y","$tmpPath"
    )

    Write-Log ("{0}: {1}  [{2}]" -f $mode, $name, $tag)
    $errLines = New-Object System.Collections.Generic.List[string]
    $fields   = @{}              # -progress の1ブロック分の key=value を蓄積
    $printed  = $false
    $barW     = 20
    try {
        # ffmpeg の -progress 出力(stdout の key=value)を解析。
        # 1ブロック(末尾 progress=...)ごとに「テキスト進捗バー + ffmpeg 情報行」を同一行で更新。
        # エラー行(stderr)は収集して失敗時に表示。背景色は付けない/ファイル名は出さない。
        & $ffmpeg @ffArgs 2>&1 | ForEach-Object {
            $line = "$_"
            if ($line -match '^([A-Za-z0-9_]+)=(.*)$') {
                $k = $matches[1]; $v = $matches[2].Trim()
                if ($k -ne "progress") { $fields[$k] = $v; return }

                # --- 以前の ffmpeg 情報行を再構成 ---
                $fFrame = if ($fields["frame"])   { $fields["frame"] }   else { "N/A" }
                $fFps   = if ($fields["fps"])     { $fields["fps"] }     else { "N/A" }
                $fTime  = if ($fields["out_time"]){ $fields["out_time"] -replace '\.(\d{2})\d*$', '.$1' } else { "N/A" }
                $fBr    = if ($fields["bitrate"]) { $fields["bitrate"] } else { "N/A" }
                $fSpd   = if ($fields["speed"])   { $fields["speed"] }   else { "N/A" }
                $info   = "frame=$fFrame fps=$fFps time=$fTime bitrate=$fBr speed=$fSpd"

                # --- テキスト進捗バー ---
                $us = 0.0; [void][double]::TryParse($fields["out_time_us"], [ref]$us)
                if ($duration -gt 0 -and $us -gt 0) {
                    $pct    = [int][math]::Min(100, (($us / 1e6) / $duration * 100))
                    $filled = [int]($barW * $pct / 100)
                    $bar    = ("#" * $filled) + ("-" * ($barW - $filled))
                    $vis    = "[{0}] {1,3}%  {2}" -f $bar, $pct, $info
                } else {
                    $vis    = $info
                }

                # コンソール幅に合わせて切り詰め/右パディング(\r で同一行更新)
                $w = 120; try { $w = [Console]::WindowWidth - 1 } catch {}
                if ($w -lt 20) { $w = 120 }
                if ($vis.Length -gt $w) { $vis = $vis.Substring(0, $w) }
                Write-Host ("`r" + $vis.PadRight($w)) -NoNewline
                $printed = $true
                $fields  = @{}
                return
            }
            if ($line.Trim()) { $errLines.Add($line) }
        }
        $code = $LASTEXITCODE
        if ($printed) { Write-Host "" }    # 進捗行を確定して改行
        if ($code -ne 0) { throw ("ffmpeg exit {0}: {1}" -f $code, ($errLines -join ' / ')) }
        Move-Item -LiteralPath $tmpPath -Destination $outPath -Force
        Write-Log "OK   : $name -> $(Split-Path $outPath -Leaf)"
        if ($DeleteOriginal) { Remove-Item -LiteralPath $inFile -Force; Write-Log "DEL  : $name" }
        return "ok"
    } catch {
        if ($printed) { Write-Host "" }
        if (Test-Path $tmpPath) { Remove-Item -LiteralPath $tmpPath -Force }
        Write-Log "FAIL : $name  $($_.Exception.Message)"; return "fail"
    }
}

# --- 対象(ファイル, 出力先)ペアを構築 -----------------------------------------
$roots = if ($Paths)        { $Paths }
         elseif ($InputDir) { @($InputDir) }
         else               { @(".") }

$jobs = New-Object System.Collections.Generic.List[object]
foreach ($root in $roots) {
    if (-not (Test-Path -LiteralPath $root)) { Write-Log "SKIP (存在しない): $root"; continue }
    $item = Get-Item -LiteralPath $root
    if ($item.PSIsContainer) {
        $od = if ($OutputDir) { $OutputDir } else { Join-Path $item.FullName "converted" }
        $gp = @{ Path = $item.FullName; File = $true }
        if ($Recurse) { $gp.Recurse = $true }
        Get-ChildItem @gp |
            Where-Object { $Extensions -contains ($_.Extension.TrimStart(".").ToLower()) } |
            Where-Object { $_.FullName -notlike "$od*" } |
            ForEach-Object { $jobs.Add([pscustomobject]@{ File = $_.FullName; Out = $od }) }
    } else {
        # ファイル単体は拡張子フィルタ無視(明示的な指示とみなす)。ただし mp4 はスキップ。
        if ($item.Extension.TrimStart(".").ToLower() -eq "mp4") {
            Write-Log "SKIP (既に mp4): $($item.Name)"; continue
        }
        $od = if ($OutputDir) { $OutputDir } else { Join-Path $item.DirectoryName "converted" }
        $jobs.Add([pscustomobject]@{ File = $item.FullName; Out = $od })
    }
}

if ($jobs.Count -eq 0) { Write-Log "対象ファイルが見つかりませんでした"; return }

Write-Log "==== 開始: $($jobs.Count) 件 / codec=$Codec preset=$Preset ===="
$script:claimed = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)
$ok = 0; $skip = 0; $fail = 0
foreach ($j in $jobs) {
    switch (Convert-One $j.File $j.Out) {
        "ok"   { $ok++ }
        "skip" { $skip++ }
        "fail" { $fail++ }
    }
}
Write-Log "==== 完了: 成功 $ok / スキップ $skip / 失敗 $fail ===="
