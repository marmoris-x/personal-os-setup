# The /pickup skill (home/.claude/skills/pickup/pickup.py): which earlier session it picks,
# what it masks, and that it always ends with exit code 0.
#
# Moved 2026-12-13 from home/.claude/scripts/pickup.py, which the export replaced with the
# skill folder. Four assertions changed with the move, each because the behaviour changed:
#   - 'Report AMBER' became 'Report OTHERMODEL': the script no longer filters by model, so a
#     DeepSeek session is a normal session now and the newest interactive one is picked
#   - OTHERMODEL left the "leaves out" list for the same reason; AMBER joined it, because the
#     older session must not be merged into the picked one
#   - the wrapper tag carries a random suffix now (<prior_session_XXXXXXXX>), so an old record
#     cannot be mistaken for the fresh one; the old fixed <prior_session_data> is gone
#   - the skill invokes the script through ${CLAUDE_SKILL_DIR} instead of ~/.claude/scripts
# The fixture keeps the sdk and the own session newer than the picked one, so the test still
# proves that both are skipped although they are newer.

BeforeAll {
    $script:repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    $script:python = Get-Command python, python3 -CommandType Application -ErrorAction SilentlyContinue |
        Where-Object { $_.Source -notlike '*WindowsApps*' } | Select-Object -First 1

    $script:box = Join-Path ([IO.Path]::GetTempPath()) ('pickup-test-' + [guid]::NewGuid())
    $script:work = Join-Path $box 'work'
    New-Item -ItemType Directory -Force -Path $work | Out-Null
    # the folder as Python will see it (a symlinked temp folder resolves differently)
    $cwd = (& $python.Source -c 'import os,sys; os.chdir(sys.argv[1]); print(os.getcwd())' $work)
    $sessions = Join-Path $box ('.claude/projects/' + ($cwd -replace '[^A-Za-z0-9]', '-'))
    New-Item -ItemType Directory -Force -Path $sessions | Out-Null

    function Save-Session($Name, $Word, $Entry = 'cli', $Model = 'claude-test', $Minutes = 0) {
        $base = @{ cwd = $cwd; entrypoint = $Entry; isSidechain = $false }
        # put together at run time, so no key-shaped text is committed (as in Hooks.Tests.ps1)
        $fake = 'sk-' + 'test-FAKE0000000000abcdefgh'
        $user = $base + @{ type = 'user'; message = @{ content = "Codeword $Word, key $fake " + ('x' * 1200) } }
        $meta = $base + @{ type = 'user'; isMeta = $true; message = @{ content = "METATEXT-$Word" } }
        $bot = $base + @{ type = 'assistant'; message = @{ model = $Model; content = @(@{ type = 'text'; text = "Report $Word" }) } }
        $file = Join-Path $sessions "$Name.jsonl"
        ($user, $meta, $bot | ForEach-Object { $_ | ConvertTo-Json -Depth 6 -Compress }) | Set-Content -LiteralPath $file -Encoding utf8
        (Get-Item -LiteralPath $file).LastWriteTime = (Get-Date).AddMinutes($Minutes)
    }
    Save-Session 'good' 'AMBER' -Minutes -30
    Save-Session 'other' 'OTHERMODEL' -Model 'deepseek-flash' -Minutes -3
    Save-Session 'headless' 'HEADLESS' -Entry 'sdk-cli' -Minutes -2
    Save-Session 'own' 'OWNSESSION' -Minutes -1

    function Invoke-Pickup($Folder) {
        $saved = $env:USERPROFILE, $env:HOME, $env:CLAUDE_CONFIG_DIR
        $env:USERPROFILE = $script:box
        $env:HOME = $script:box
        # config_dirs() prefers CLAUDE_CONFIG_DIR; clear it, or the run reads and writes the
        # config folder of the session that started this test instead of the box
        $env:CLAUDE_CONFIG_DIR = ''
        Push-Location -LiteralPath $Folder
        try {
            $text = & $script:python.Source -B -X utf8 (Join-Path $script:repo 'home/.claude/skills/pickup/pickup.py') --session own 2>&1 | Out-String
            [pscustomobject]@{ Text = $text; Code = $LASTEXITCODE }
        }
        finally {
            Pop-Location
            $env:USERPROFILE, $env:HOME, $env:CLAUDE_CONFIG_DIR = $saved
        }
    }
    $script:found = Invoke-Pickup $work
}

AfterAll {
    Remove-Item -LiteralPath $script:box -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'pickup' {
    It 'takes the last interactive session of this folder' {
        $found.Code | Should -Be 0
        $found.Text | Should -Match 'Report OTHERMODEL'
        $found.Text | Should -Match '<prior_session_[0-9a-f]{8}>'
    }

    It 'leaves out <_>' -ForEach @('AMBER', 'HEADLESS', 'OWNSESSION', 'METATEXT') {
        $found.Text | Should -Not -Match $_
    }

    It 'masks keys' {
        $found.Text | Should -Match '\[REDACTED\]'
        $found.Text | Should -Not -Match 'sk-test-FAKE'
    }

    It 'warns loudly and still exits 0 in a folder without a session' {
        $none = Invoke-Pickup $script:box
        $none.Code | Should -Be 0
        $none.Text | Should -Match 'WARNING: NO EARLIER SESSION'
    }

    It 'is a manual skill that runs the script' {
        $skill = Get-Content -LiteralPath (Join-Path $script:repo 'home/.claude/skills/pickup/SKILL.md') -Raw
        $skill | Should -Match 'disable-model-invocation: true'
        $skill | Should -Match '!`python -X utf8 "\$\{CLAUDE_SKILL_DIR\}/pickup\.py"'
    }
}
