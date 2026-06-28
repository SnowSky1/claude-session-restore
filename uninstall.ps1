# uninstall.ps1 — remove the scheduled task, the desktop shortcut, and the generated launcher.
# Leaves your scripts and the snapshot file in place. Run:
#   powershell -ExecutionPolicy Bypass -File .\uninstall.ps1

$here = $PSScriptRoot
schtasks /Delete /TN 'ClaudeSessionSnapshot' /F 2>$null | Out-Null
Write-Host "removed scheduled task ClaudeSessionSnapshot"

$lnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Restore Claude Sessions.lnk'
if (Test-Path $lnk) { Remove-Item $lnk -Force; Write-Host "removed desktop shortcut" }

$vbs = Join-Path $here 'run-snapshot-hidden.vbs'
if (Test-Path $vbs) { Remove-Item $vbs -Force; Write-Host "removed run-snapshot-hidden.vbs" }

Write-Host "Done. (Kept claude-restore.ps1, claude-snapshot.ps1, and ~/claude-open-snapshot.json.)" -ForegroundColor Cyan
