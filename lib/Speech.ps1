# Spoken status announcements (config speakStatus / speakVoice): the same events that raise a notification ("needs you", "done"),
# read aloud with the built-in Windows speech engine (System.Speech). Nothing is installed and nothing leaves the computer.
# Pure helpers (Get-StatusSpeechText, Resolve-SpeechVoice) are tested without sound; the engine calls are wrapped so a machine
# without speech support just reports "not available" instead of failing.

# The phrase for a state change, or '' when the state is not announced.
function Get-StatusSpeechText([string]$Project, [string]$State) {
    switch ($State) {
        'waiting' { return "$Project needs you" }
        'done'    { return "$Project is done" }
        default   { return '' }
    }
}

# The voice to use: the wanted one if it is installed, else '' (= the system default voice).
function Resolve-SpeechVoice([string]$Wanted, [string[]]$Installed) {
    if (-not $Wanted) { return '' }
    foreach ($v in @($Installed)) { if ($v -ieq $Wanted) { return [string]$v } }
    ''
}

# Names of the enabled voices installed on this computer; @() when speech is not available.
function Get-SpeechVoices {
    try {
        Add-Type -AssemblyName System.Speech -ErrorAction Stop
        $s = New-Object System.Speech.Synthesis.SpeechSynthesizer
        try { return @($s.GetInstalledVoices() | Where-Object { $_.Enabled } | ForEach-Object { $_.VoiceInfo.Name }) } finally { $s.Dispose() }
    } catch { return @() }
}

# One synthesizer, recreated whenever the chosen voice changes (a fresh one is the system default voice). $null when speech is not available.
function Get-Speaker([string]$Voice) {
    if ($script:Speaker -and $script:SpeakerVoice -eq $Voice) { return $script:Speaker }
    try {
        Add-Type -AssemblyName System.Speech -ErrorAction Stop
        if ($script:Speaker) { try { $script:Speaker.SpeakAsyncCancelAll(); $script:Speaker.Dispose() } catch { } }
        $sp = New-Object System.Speech.Synthesis.SpeechSynthesizer
        if ($Voice) {
            $ok = Resolve-SpeechVoice $Voice @($sp.GetInstalledVoices() | Where-Object { $_.Enabled } | ForEach-Object { $_.VoiceInfo.Name })
            if ($ok) { $sp.SelectVoice($ok) } else { Write-AppLog "Voice '$Voice' is not installed; using the default voice." }
        }
        $script:Speaker = $sp; $script:SpeakerVoice = $Voice; $script:SpeakPrompts = @{}
        return $sp
    } catch { Write-AppLog "Text to speech is not available: $_"; return $null }
}

# Speaks $Text without blocking. A newer phrase for the same $Key (the project) replaces an older one that has not been spoken yet.
function Invoke-Speak([string]$Text, [string]$Key, [string]$Voice) {
    if (-not $Text) { return }
    $sp = Get-Speaker $Voice
    if (-not $sp) { return }
    try {
        if ($Key -and $script:SpeakPrompts.ContainsKey($Key)) { try { $sp.SpeakAsyncCancel($script:SpeakPrompts[$Key]) } catch { } }
        $p = $sp.SpeakAsync($Text)
        if ($Key) { $script:SpeakPrompts[$Key] = $p }
    } catch { Write-AppLog "Could not speak: $_" }
}
