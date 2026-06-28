# LosslessVideoEncoder

flv / wmv / 3gp などの動画を、画質をほぼ落とさずに mp4 (H.264/H.265) へ一括変換する PowerShell スクリプト。

CRF(固定品質)方式で、ソースの解像度に合わせてエンコード設定を自動調整します。

## 前提: FFmpeg のインストール

このスクリプトは `ffmpeg` / `ffprobe` を使います。未導入なら:

```powershell
winget install Gyan.FFmpeg
```

インストール後、**PowerShell を開き直して** `ffmpeg -version` が表示されれば準備完了です。

## 使い方

```powershell
# カレントフォルダの対象動画を変換 (出力は .\converted\ へ)
.\Convert-ToMp4.ps1

# 指定フォルダをサブフォルダごと変換
.\Convert-ToMp4.ps1 -InputDir "D:\videos" -Recurse

# H.265 で変換 (同品質でファイルがより小さい / 変換は遅め)
.\Convert-ToMp4.ps1 -Codec h265

# 変換に成功した元ファイルを削除
.\Convert-ToMp4.ps1 -DeleteOriginal
```

> 実行がブロックされる場合は一度だけ:
> `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`

## 主なオプション

| オプション | 既定値 | 説明 |
|-----------|--------|------|
| `-InputDir` | `.` | 入力フォルダ |
| `-OutputDir` | `<入力>\converted` | 出力フォルダ |
| `-Recurse` | off | サブフォルダも対象（D&Dでは常に有効） |
| `-Codec` | `h264` | `h264` または `h265` |
| `-Preset` | `slow` | `slow`/`medium`/`fast` 等。遅いほど高効率 |
| `-Crf` | 自動 | 品質値を手動指定 (小さいほど高品質。例: 18) |
| `-ForceReencode` | off | mp4 対応コーデックでも常に再エンコード(スマートモードを無効化) |
| `-DeleteOriginal` | off | 変換成功後に元ファイル削除 |

## スマートモード(劣化の自動最小化)

元の中身(コーデック)を ffprobe で判定し、フォーマットに応じて最小の劣化で処理する:

| 元の映像コーデック | 処理 | 劣化 |
|---|---|---|
| H.264 / H.265 / MPEG-4 | **リマックス**(箱だけ mp4 へ詰め替え `-c copy`) | **ゼロ**(ビット単位で同一・高速) |
| WMV / VC-1 / VP6 / H.263 など | CRF 再エンコード | 体感ほぼ無し |

音声も同様に、AAC/MP3/AC3/E-AC3/ALAC はコピー、それ以外は AAC 192k へ変換する。

> 既に H.264/H.265 のファイルを「H.264 へ統一したい」等の理由で再圧縮したい場合は
> `-ForceReencode` を付ける。

## 安全設計

- 元ファイルは既定で削除しない
- 出力済みファイルはスキップ(再実行に安全)
- 一時ファイルに書いてからリネーム(中断時に壊れた mp4 を残さない)
- 結果は `converted\convert-log.txt` に記録
- 変換中は「テキスト進捗バー + ffmpeg 情報(frame/fps/time/bitrate/speed)」を同一行でリアルタイム更新(背景色なし)

## 品質の目安 (自動 CRF)

| 解像度 | H.264 | 体感 |
|--------|-------|------|
| ~720p 以下 (SD) | 18 | ほぼ無劣化 |
| 720p | 18 | ほぼ無劣化 |
| 1080p | 19 | ほぼ無劣化・省容量 |
| 1440p 以上 | 20 | ほぼ無劣化・省容量 |

H.265 はいずれも +3 した値を使用(同等品質でより小容量)。
