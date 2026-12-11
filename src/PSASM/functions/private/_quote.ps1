# Quotes a string for the generated PowerShell source: 'text', with embedded single quotes doubled.
# PowerShell also treats the typographic single quotes (U+2018-U+201B) as quotes, so they are doubled too.
$script:SingleQuotePattern = '[' + [string]::new([char[]](0x27, 0x2018, 0x2019, 0x201A, 0x201B)) + ']'
function _quote([string]$Text) {
	return "'" + ($Text -replace $script:SingleQuotePattern, '$0$0') + "'"
}
