<#
.SYNOPSIS
  Speaks one short sentence with the voice and speed chosen in the live-chat pill's settings.
.DESCRIPTION
  Used by the "Test voice" button. It compiles Talk.cs like Speak-InPill.ps1 does, so the voice-name.txt and
  speech-rate.txt files in -Folder apply exactly as they do for a reply. It writes only voice-test.json in -Folder
  (not the file the pill highlights from), and changes nothing else.
.PARAMETER Folder
  The live-chat data folder that holds voice-name.txt and speech-rate.txt.
.PARAMETER Text
  The sentence to speak.
#>
param(
	[Parameter(Mandatory)][string]$Folder,
	[string]$Text = 'This is how I sound. Tell me if it is clear.'
)
$ErrorActionPreference = 'Stop'
Add-Type -ReferencedAssemblies System.Speech -TypeDefinition (Get-Content -Raw (Join-Path $PSScriptRoot 'Talk.cs'))
[Talk]::Say($Text, (Join-Path $Folder 'voice-test.json'))
