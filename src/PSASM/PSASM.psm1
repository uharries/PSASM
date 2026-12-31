# --- Load Globals ---
Get-ChildItem -Path "$PSScriptRoot/globals/*.ps1" -ErrorAction Ignore -Force | ForEach-Object {
	. $_.FullName
}

$versionInfoPath = Join-Path $PSScriptRoot 'globals/VersionInfo.ps1'
if (-not (Test-Path $versionInfoPath)) {
    $script:ModuleVersion   = 'unknown'
    $script:ModuleBuildDate = 'not built'
}

# --- Load Enums ---
Get-ChildItem -Path "$PSScriptRoot/enums/*.ps1" -ErrorAction Ignore -Force | ForEach-Object {
	. $_.FullName
}

# --- Load Classes ---
# Get-ChildItem -Path "$PSScriptRoot/classes/*.ps1" -ErrorAction Ignore -Force | ForEach-Object {
# 	. $_.FullName
# }
. "$PSScriptRoot/classes/MultiLevelCounter.ps1"
. "$PSScriptRoot/classes/InputFileContext.ps1"
. "$PSScriptRoot/classes/InputFileStack.ps1"
. "$PSScriptRoot/classes/SourceExtent.ps1"
. "$PSScriptRoot/classes/Token.ps1"
# Before the Tokenizer, which asks it which instructions have an immediate mode
. "$PSScriptRoot/classes/MOS6502.ps1"
. "$PSScriptRoot/classes/Tokenizer.ps1"
. "$PSScriptRoot/classes/Scope.ps1"
. "$PSScriptRoot/classes/ScopeManager.ps1"
. "$PSScriptRoot/classes/SymbolEntry.ps1"
. "$PSScriptRoot/classes/SymbolManager.ps1"
. "$PSScriptRoot/classes/SemanticParser.ps1"
. "$PSScriptRoot/classes/PSASMAttribute.ps1"
. "$PSScriptRoot/classes/AssemblyLine.ps1"
. "$PSScriptRoot/classes/Diagnostic.ps1"
. "$PSScriptRoot/classes/AssemblyResult.ps1"
. "$PSScriptRoot/classes/SegmentManager.ps1"
. "$PSScriptRoot/classes/Assembler.ps1"

# --- Load Private Functions ---
Get-ChildItem -Path "$PSScriptRoot/functions/private/*.ps1" -ErrorAction Ignore -Force | ForEach-Object {
	. $_.FullName
}

# --- Load Public Functions ---
$PublicFunctions = Get-ChildItem -Path "$PSScriptRoot/functions/public/*.ps1" -ErrorAction Ignore -Force

foreach ($FunctionFile in $PublicFunctions) {
	. $FunctionFile.FullName
}

Set-Alias -Name psasm -Value Invoke-Assembler -Description "Invoke the PSASM assembler"
