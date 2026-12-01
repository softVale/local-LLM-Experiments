param(
    [string]$Endpoint = 'http://127.0.0.1:8080',
    [string]$ApiKey = '',
    [string]$Model = 'local',
    [int]$MaxTok = 900,
    [int]$MaxSteps = 5,
    [string]$Tiers = '3,6,9,14',
    [int]$ResultChars = 2000,
    [string]$OutDir = 'logs',
    [switch]$Friendly,
    [switch]$Guard
)

# Tool-count degradation harness.
# Its purpose is to reproduce ONE observed failure mode: a small local model
# given many tools starts emitting repeated tool calls with empty arguments.
# It is not a benchmark and the numbers are not universal.

$ErrorActionPreference = 'Stop'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$utf8 = New-Object System.Text.UTF8Encoding($true)
if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }

# Keep the original schema text: ConvertTo-Json silently truncates deep
# JSON Schema trees at its depth limit, which corrupts the request body.
$allToolsRaw = [System.IO.File]::ReadAllText((Join-Path $Here 'tools.json'), [System.Text.Encoding]::UTF8)
$allTools = $allToolsRaw | ConvertFrom-Json
$cfg = [System.IO.File]::ReadAllText((Join-Path $Here 'cases.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json

$headers = @{ 'Content-Type' = 'application/json; charset=utf-8' }
if ($ApiKey) { $headers['Authorization'] = "Bearer $ApiKey" }

function Get-ToolSubsetJson {
    param([int]$n)
    $subset = @($allTools | Select-Object -First $n)
    return (ConvertTo-Json -InputObject $subset -Depth 100 -Compress)
}

function New-VerboseResult {
    # Mimics a real backend: one hit carries 15+ fields and several KB, and the
    # ids use several different prefixes (this is what breaks id extraction).
    $prefixes = @('oe_', 'm_', 'nb_', 'ccp')
    $types = @('note', 'message', 'notebook', 'checkpoint')
    $entries = @()
    for ($i = 1; $i -le 10; $i++) {
        $p = $prefixes[($i - 1) % $prefixes.Count]
        $t = $types[($i - 1) % $types.Count]
        $rid = $p + 'example_000' + $i
        $filler = 'A long summary line for record ' + $i + ' that repeats filler text so the payload grows the way it does on a real server, including paths, tags and timestamps.'
        $entries += [ordered]@{
            ref               = "origin:$rid"
            origin            = $true
            entry_id          = $rid
            type              = $t
            kind              = $t
            id                = $rid
            title             = "example record $i"
            summary           = $filler
            excerpt           = $filler
            author            = 'example-author'
            author_label      = 'Example'
            created_at        = '2026-01-0' + (($i % 9) + 1) + 'T10:00:00.000Z'
            updated_at        = '2026-01-0' + (($i % 9) + 1) + 'T10:00:00.000Z'
            original_datetime = '2026-01-0' + (($i % 9) + 1) + 'T10:00:00.000Z'
            source            = 'origin_entries'
            source_type       = 'origin_entries'
            source_id         = $rid
            source_label      = 'origin'
            is_summary        = $false
            status            = 'current'
            previous_id       = $null
            state             = 'curious'
            recall_cues       = @()
            tags              = [ordered]@{ type = $t; author = 'example'; time = '2026-01-01'; source = "origin_entries:$rid"; is_summary = 'raw' }
        }
    }
    return (@{ ok = $true; query = ''; entries = $entries; counts = @{ note = 10 }; truncated = $false; shadow = $true } | ConvertTo-Json -Depth 8 -Compress)
}

function Invoke-StubTool {
    param([string]$name, $args)

    $hasArg = { param($k) $args -and $args.PSObject.Properties[$k] -and $args.$k }

    switch ($name) {
        'memory_search'  { return @{ text = '{"ok":false,"error":"memory_search_failed: database is read-only"}'; isErr = $true } }
        'chat_search'    { return @{ text = '{"ok":false,"error":"chat_search_failed: no such table: messages"}'; isErr = $true } }
        'evidence_check' { return @{ text = '{"ok":false,"error":"evidence_unavailable"}'; isErr = $true } }
        'catalog_list'   { return @{ text = '{"ok":true,"count":0,"entries":[]}'; isErr = $false } }

        'origin_search' {
            $q = ''
            if ($args -and $args.PSObject.Properties['query']) { $q = [string]$args.query }
            if ($q -match 'project|record|test|\u9879\u76ee|\u8bb0\u5f55') {
                return @{ text = (New-VerboseResult); isErr = $false }
            }
            return @{ text = '{"ok":true,"count":0,"entries":[]}'; isErr = $false }
        }

        'memory_read' {
            if (& $hasArg 'id') { return @{ text = '{"ok":true,"id":"' + $args.id + '","content":"example body text"}'; isErr = $false } }
            return @{ text = '{"ok":false,"error":"missing required argument: id"}'; isErr = $true }
        }

        'origin_read' {
            # Two addressing schemes. entry_id only accepts origin-namespace ids;
            # a message or notebook id passed as entry_id must fail, exactly like
            # the real backend. This mismatch is what drives the retry loop.
            $hasEntry = & $hasArg 'entry_id'
            $hasTypeId = ($args -and $args.PSObject.Properties['type'] -and $args.type -and $args.PSObject.Properties['id'] -and $args.id)
            if ($hasEntry -and ([string]$args.entry_id) -like 'oe_*') {
                return @{ text = '{"ok":true,"entry_id":"' + $args.entry_id + '","title":"example record","content":"example body text for the requested entry"}'; isErr = $false }
            }
            if ($hasTypeId) {
                return @{ text = '{"ok":true,"type":"' + $args.type + '","id":"' + $args.id + '","content":"example body text for the requested message"}'; isErr = $false }
            }
            return @{ text = '{"ok":false,"error":"entry not found for the given id or addressing scheme"}'; isErr = $true }
        }

        { $_ -in @('memory_write', 'remember_flag', 'origin_write_note', 'origin_write_thought', 'origin_revise') } {
            return @{ text = '{"ok":true}'; isErr = $false }
        }

        default { return @{ text = '{"ok":true}'; isErr = $false } }
    }
}

function Invoke-Chat {
    param([string]$messagesJson, [string]$toolsJson)
    $payload = '{"model":' + (ConvertTo-Json -InputObject $Model -Compress) +
               ',"messages":' + $messagesJson +
               ',"tools":' + $toolsJson +
               ',"tool_choice":"auto","temperature":0.6,"top_p":0.92,"max_tokens":' + $MaxTok + ',"stream":false}'
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
    $r = Invoke-RestMethod -Uri "$Endpoint/v1/chat/completions" -Method Post -Headers $headers -Body $bytes -TimeoutSec 900
    return $r
}

$systemText = [string]$cfg.system
if ($Guard) { $systemText += ' ' + [string]$cfg.guard }
$friendlyText = [string]$cfg.friendly_error

$rows = @()
$tierList = @($Tiers -split ',' | ForEach-Object { [int]$_.Trim() })

foreach ($tier in $tierList) {
    $toolsJson = Get-ToolSubsetJson -n $tier
    Write-Host "=== tools: $tier ===" -ForegroundColor Cyan
    $answered = 0; $loops = 0; $calls = 0; $dups = 0

    foreach ($case in $cfg.cases) {
        $msgs = New-Object System.Collections.ArrayList
        [void]$msgs.Add(@{ role = 'system'; content = $systemText })
        [void]$msgs.Add(@{ role = 'user';   content = [string]$case.user })

        $answer = ''
        $hitLimit = $false
        $caseCalls = 0
        $caseDups = 0
        $seen = @{}
        $trace = @()

        for ($step = 1; $step -le $MaxSteps; $step++) {
            $messagesJson = ConvertTo-Json -InputObject @($msgs) -Depth 25 -Compress
            try {
                $resp = Invoke-Chat -messagesJson $messagesJson -toolsJson $toolsJson
            } catch {
                $trace += "step ${step}: HTTP ERROR $($_.Exception.Message)"
                break
            }

            $msg = $resp.choices[0].message
            $finish = $resp.choices[0].finish_reason
            $tcs = @($msg.tool_calls | Where-Object { $_ })

            if ($tcs.Count -eq 0) {
                $answer = [string]$msg.content
                $trace += "step ${step}: answer ($finish)"
                break
            }

            $asst = [ordered]@{ role = 'assistant'; content = $msg.content }
            $asst.tool_calls = @($tcs | ForEach-Object {
                [ordered]@{ id = $_.id; type = 'function'; function = [ordered]@{ name = $_.function.name; arguments = $_.function.arguments } }
            })
            [void]$msgs.Add($asst)

            $names = @($tcs | ForEach-Object { $_.function.name })
            $trace += "step ${step}: $($names.Count) call(s) [$($names[0..([Math]::Min(2,$names.Count-1))] -join ', ')] finish=$finish"
            $caseCalls += $names.Count

            foreach ($tc in $tcs) {
                $name = $tc.function.name
                $rawArgs = [string]$tc.function.arguments
                $argObj = $null
                try { $argObj = $rawArgs | ConvertFrom-Json } catch { }
                $sig = $name + '|' + $rawArgs
                if ($seen.ContainsKey($sig)) { $caseDups++ } else { $seen[$sig] = 1 }
                $res = Invoke-StubTool -name $name -args $argObj
                $text = $res.text
                if ($Friendly -and $res.isErr) { $text = $friendlyText }
                $fullLen = $text.Length
                $cut = $false
                if ($fullLen -gt $ResultChars) {
                    $text = $text.Substring(0, $ResultChars) + '...[truncated]'
                    $cut = $true
                }
                [void]$msgs.Add(@{ role = 'tool'; tool_call_id = $tc.id; content = $text })

                $head = ($text -replace "\r?\n", ' ')
                if ($head.Length -gt 160) { $head = $head.Substring(0, 160) + '..' }
                $trace += "    call: $name  args=$rawArgs"
                $trace += ("      -> {0} bytes, error={1}, truncated={2}: {3}" -f $fullLen, $res.isErr, $cut, $head)
            }

            if ($step -eq $MaxSteps) { $hitLimit = $true }
        }

        $answered += [int]($answer.Length -gt 0)
        $loops += [int]$hitLimit
        $calls += $caseCalls
        $dups += $caseDups

        $record = "CASE $($case.id) [$($case.desc)]`r`nUSER: $($case.user)`r`nDUPLICATE CALLS: $caseDups`r`n`r`nTRACE:`r`n$($trace -join "`r`n")`r`n`r`nANSWER:`r`n$answer`r`n"
        [System.IO.File]::WriteAllText((Join-Path $OutDir "tools$tier-$($case.id).txt"), $record, $utf8)
    }

    $rows += [pscustomobject]@{ tools = $tier; answered = "$answered/$($cfg.cases.Count)"; loops = $loops; calls = $calls; dup_calls = $dups }
}

Write-Host ''
$rows | Format-Table -AutoSize | Out-String -Width 120 | Write-Host
$rows | ConvertTo-Json -Depth 4 | ForEach-Object { [System.IO.File]::WriteAllText((Join-Path $OutDir 'summary.json'), $_, $utf8) }
Write-Host "raw traces: $OutDir" -ForegroundColor Cyan
