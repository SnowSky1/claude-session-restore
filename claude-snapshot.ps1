# claude-snapshot.ps1
# 把"当前开着的 Claude 交互会话"快照到 claude-open-snapshot.json。
# 由后台计划任务每隔几分钟自动调用，也可手动运行当作"冻结当前会话"。
# 设计：只在确实有会话时才写文件；全部关闭时不覆盖，从而保留"最后一次开着的那一组"。
#
# v2（2026-06-23）：主数据源改为【claude 进程命令行里的 --resume <id>】，
# 因为后台标签页常常迟迟不写 ~/.claude/sessions/<pid>.json（ConPTY 延迟），
# 只靠注册表会漏掉它们 → 崩溃/重启后丢失。命令行能立刻拿到 sessionId。
# 注册表仍用于：补 cwd、以及捕获"新开(无 --resume)"的会话。

$ErrorActionPreference = 'SilentlyContinue'
$snapshotPath = Join-Path $env:USERPROFILE 'claude-open-snapshot.json'
$projRoot     = Join-Path $env:USERPROFILE '.claude\projects'
$sessDir      = Join-Path $env:USERPROFILE '.claude\sessions'

# 1) 注册表 map: pid -> 记录（用于补 cwd / 新开会话）
$regByPid = @{}
if (Test-Path $sessDir) {
  foreach ($f in Get-ChildItem $sessDir -Filter *.json) {
    try { $j = Get-Content $f.FullName -Raw | ConvertFrom-Json } catch { continue }
    if ($j.pid) { $regByPid[[int]$j.pid] = $j }
  }
}

# 从会话 jsonl 里查 cwd（注册表没有该会话时用），带缓存
$cwdCache = @{}
function Get-SessionCwd($sid) {
  if ($cwdCache.ContainsKey($sid)) { return $cwdCache[$sid] }
  $cwd = $null
  $file = Get-ChildItem $projRoot -Filter "$sid.jsonl" -Recurse -Depth 1 -ErrorAction SilentlyContinue |
          Where-Object { $_.Directory.Parent.FullName -eq $projRoot } | Select-Object -First 1
  if ($file) {
    $n = 0
    foreach ($l in [System.IO.File]::ReadLines($file.FullName)) {
      if (++$n -gt 80) { break }
      if ($l -match '"cwd"\s*:\s*"([^"]+)"') { $cwd = $matches[1] -replace '\\\\', '\'; break }
    }
  }
  $cwdCache[$sid] = $cwd
  return $cwd
}

# 2) 遍历存活的 claude 进程
$seen = @{}
$open = foreach ($p in Get-CimInstance Win32_Process -Filter "Name='claude.exe'" -ErrorAction SilentlyContinue) {
  $sid = $null; $cwd = $null
  if ($p.CommandLine -and $p.CommandLine -match '--resume\s+([0-9a-fA-F-]{36})') {
    # 来自 --resume 的标签页：命令行直接给出 sessionId
    $sid = $matches[1]
    $reg = $regByPid[[int]$p.ProcessId]
    $cwd = if ($reg -and $reg.cwd) { $reg.cwd } else { Get-SessionCwd $sid }
  } else {
    # 新开会话（无 --resume）：只能靠注册表，且要求交互式 CLI
    $reg = $regByPid[[int]$p.ProcessId]
    if ($reg -and $reg.sessionId -and $reg.kind -eq 'interactive' -and $reg.entrypoint -eq 'cli') {
      $sid = $reg.sessionId; $cwd = $reg.cwd
    }
  }
  if (-not $sid -or -not $cwd) { continue }
  if ($seen.ContainsKey($sid)) { continue }
  $seen[$sid] = $true
  [PSCustomObject]@{ sessionId = $sid; cwd = $cwd; pid = [int]$p.ProcessId }
}

$open = @($open | Sort-Object sessionId)
if ($open.Count -eq 0) { exit 0 }   # 没有开着的会话 -> 不覆盖旧快照

$payload = [ordered]@{
  savedAt  = (Get-Date).ToString('o')
  count    = $open.Count
  sessions = $open
}
$payload | ConvertTo-Json -Depth 5 | Set-Content -Path $snapshotPath -Encoding UTF8
