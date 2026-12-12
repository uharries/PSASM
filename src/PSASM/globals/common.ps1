
$Chars0to9 = [char[]]('0','1','2','3','4','5','6','7','8','9')
$CharsAtoZ = [char[]]('A','B','C','D','E','F','G','H','I','J','K','L','M','N','O','P','Q','R','S','T','U','V','W','X','Y','Z')
$Char_ = [char[]]'_'
$CharsBin = [char[]]('0','1')
$CharsDec = [char[]]('0','1','2','3','4','5','6','7','8','9')
$CharsHex = [char[]]('0','1','2','3','4','5','6','7','8','9','A','B','C','D','E','F')
$CharsIdentifier = [char[]]($Chars0to9 + $CharsAtoZ + $Char_)

$PSKeywords = ("begin","break","catch","class","clean","continue","data","define","do","dynamicparam","else","elseif","end","enum","exit","filter","finally","for","foreach","from","function","hidden","if","in","param","process","return","static","switch","throw","trap","try","until","using","var","while")

### Use this to generate / update the list as new functions / directives are added:
### "`$PSASMFunctions = (`"$((Get-PSASMFunction).Name -join '", "')`")"
$PSASMFunctions = (".ascii", ".hi", ".lab", ".lo", ".mac", ".petscii", ".rep", ".txt", "dc.b", "dc.w", ".align", ".byte", ".fill", ".incdir", ".include", ".includeonce", ".inst", ".label", ".macro", ".namespace", ".org", ".pc", ".popsegment", ".pushsegment", ".repeat", ".segment", ".text", ".word", "_getSymbol", "_hiByte", "_invokeMacro", "_loByte")


# The same tests as lookup tables, for the tokenizer's inner loops: $IsHex[[int]$c] (indexing an array is
# about ten times faster than -in, and a hundred times faster than calling HashSet.Contains from PowerShell).
# They match exactly what the -in and -match tests they replace matched: -in compares case-insensitively and
# counts the long s (U+017F) as an S; -match '^[_a-z0-9]' also matches the Kelvin sign (U+212A) and a dotted capital I (U+0130)
function _charTable([char[]]$chars) {
	$table = [bool[]]::new(65536)
	foreach ($c in $chars) {
		$table[[int][char]::ToUpperInvariant($c)] = $true
		$table[[int][char]::ToLowerInvariant($c)] = $true
	}
	return ,$table
}
$IsDigit = _charTable $Chars0to9
$IsHex = _charTable $CharsHex
$IsBin = _charTable $CharsBin
$IsIdentifier = _charTable ($CharsIdentifier + [char]0x17F)
$IsIdentifierStart = _charTable ($Char_ + $CharsAtoZ + [char]0x17F)
$IsWordChar = _charTable ($Char_ + $CharsAtoZ + $Chars0to9 + [char]0x212A + [char]0x130)
$IsWhiteSpace = _charTable @(' ', "`t", "`f", "`v")
function _wordTable([string[]]$words, [System.StringComparer]$comparer) {
	$table = [hashtable]::new($comparer)
	foreach ($w in $words) { $table[$w] = $true }
	return $table
}
$IsPSKeyword = _wordTable $PSKeywords ([System.StringComparer]::InvariantCultureIgnoreCase)
$IsPSASMFunction = _wordTable $PSASMFunctions ([System.StringComparer]::InvariantCultureIgnoreCase)
$IsMnemonic = _wordTable ('ADC','AND','ASL','BCC','BCS','BEQ','BIT','BMI','BNE','BPL','BRK','BVC','BVS','CLC','CLD','CLI','CLV','CMP','CPX','CPY','DEC','DEX','DEY','EOR','INC','INX','INY','JMP','JSR','LDA','LDX','LDY','LSR','NOP','ORA','PHA','PHP','PLA','PLP','ROL','ROR','RTI','RTS','SBC','SEC','SED','SEI','STA','STX','STY','TAX','TAY','TSX','TXA','TXS','TYA') ([System.StringComparer]::OrdinalIgnoreCase)

class Undefined {
	$Value = 0.0	# Apparently divide by zero is not a thing for floats
}
