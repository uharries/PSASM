BeforeAll {
	$ModuleName = 'PSASM'

	$SourcePath = Join-Path -Path (Resolve-Path ./src) -ChildPath $ModuleName
	$ModulePath = (Resolve-Path(Join-Path -Path $SourcePath -ChildPath "$ModuleName.psm1")).Path
	Import-Module -Name $ModulePath -ErrorAction Stop -Force

	# Assembles $code from a file (main.s unless named), so diagnostics have a real file to point at
	function Invoke-FileAssembly([string]$code, [string]$name = 'main.s') {
		$file = Join-Path $TestDrive $name
		Set-Content -LiteralPath $file -Value $code -NoNewline
		Invoke-Assembler -SourceFile $file -NoHostOutput -LabelFile '' -ListFile '' -DebugInfoFile ''
	}

	# The single error of a failed assembly
	function Get-AssemblyError([string]$code, [string]$name = 'main.s') {
		$result = Invoke-FileAssembly $code $name
		$result.Success | Should -BeFalse
		$result.Errors | Should -HaveCount 1
		$result.Errors[0]
	}
}

Describe 'Diagnostics' {
	BeforeEach {
		$main = Join-Path $TestDrive 'main.s'
	}

	Context 'Errors located in the source' {
		It 'an unknown instruction' {
			$e = Get-AssemblyError ".org `$1000`n  nop`n  foo #1`n"
			$e.Severity | Should -Be 'error'
			$e.Message | Should -Be "Unknown instruction or directive 'foo'"
			$e.File | Should -Be $main
			$e.Line | Should -Be 3
			$e.Column | Should -Be 3
			$e.Length | Should -Be 3
		}

		It 'an undefined symbol, on the symbol itself' {
			$e = Get-AssemblyError ".org `$1000`n  nop`n  jmp nowhere ; not here`n"
			$e.Message | Should -Be "Undefined symbol 'nowhere'"
			$e.Line | Should -Be 3
			$e.Column | Should -Be 7
			$e.Length | Should -Be 7
		}

		It 'an addressing mode the instruction does not have' {
			$e = Get-AssemblyError ".org `$1000`n  nop`n  stx `$1000,x ; comment`n"
			$e.Message | Should -Be "Unknown addressing mode 'AbsoluteIndexedX' for mnemonic 'stx'"
			$e.Line | Should -Be 3
			$e.Column | Should -Be 3
			$e.Length | Should -Be 11   # the statement, without the comment
		}

		It 'an instruction without its operand, also when # starts a comment because it has no immediate mode' -TestCases @(
			@{ code = 'sta' }
			@{ code = 'sta #5' }
		) {
			$e = Get-AssemblyError ".org `$1000`n  $code`n"
			$e.Message | Should -Be "The instruction 'sta' needs an operand"
			$e.Line | Should -Be 2
		}

		It 'a tokenizer error' {
			$e = Get-AssemblyError ".org `$1000`n  lda #%102`n"
			$e.Message | Should -Be "Unexpected character '2' after binary literal"
			$e.File | Should -Be $main
			$e.Line | Should -Be 2
			$e.Column | Should -Be 8
		}

		It 'a missing include file, at the file name' {
			$e = Get-AssemblyError ".org `$1000`n  .include `"nothere.s`"`n"
			$e.Message | Should -Match "^Include file not found: 'nothere.s'"
			$e.Line | Should -Be 2
			$e.Column | Should -Be 12
			$e.Length | Should -Be 11
		}

		It 'an error in PowerShell code in the source' {
			$e = Get-AssemblyError ".org `$1000`n  nop`n  .byte (1/0)`n"
			$e.Message | Should -Be 'Attempted to divide by zero.'
			$e.Line | Should -Be 3
			$e.Column | Should -Be 3
		}

		It 'a PowerShell syntax error, at the offending token' {
			$e = Get-AssemblyError ".org `$1000`n.macro m(a) {`n lda #a`n}`n  m 1 2`n"
			$e.Message | Should -Be "Unexpected token '2' in expression or statement."
			$e.Line | Should -Be 5
			$e.Column | Should -Be 7
			$e.Length | Should -Be 1
		}

		It 'an error in an included file points at that file' {
			Set-Content -LiteralPath (Join-Path $TestDrive 'sub.s') -Value "  nop`n  jmp missing`n" -NoNewline
			$e = Get-AssemblyError ".org `$1000`n  .include 'sub.s'`n"
			$e.File | Should -Be (Join-Path $TestDrive 'sub.s')
			$e.Line | Should -Be 2
			$e.Message | Should -Be "Undefined symbol 'missing'"
		}

		It 'an error with no place in the source has line 0' {
			$e = Get-AssemblyError ".segment code -Start `$1000 -Size 2`n.segment code`n  nop`n  nop`n  nop`n"
			$e.Message | Should -Match "^Segment 'code' exceeds"
			$e.Line | Should -Be 0
		}

		It 'ErrorMessage keeps the full message' {
			$result = Invoke-FileAssembly ".org `$1000`n  stx `$1000,x`n"
			$result.ErrorMessage | Should -Match "Unknown addressing mode 'AbsoluteIndexedX' for mnemonic 'stx' at line 2, column 3 in '"
		}
	}

	Context 'Comments' {
		It 'an unclosed <comment> is an error where it starts, not a hang' -TestCases @(
			@{ comment = '<#'; code = ".org `$1000`n  lda #<#`n"; line = 2; column = 8 }
			@{ comment = '/*'; code = ".org `$1000`n  nop`n/* open`n"; line = 3; column = 1 }
		) {
			$e = Get-AssemblyError $code
			$e.Message | Should -BeLike "Comment $comment is never closed with *"
			$e.Line | Should -Be $line
			$e.Column | Should -Be $column
		}
	}

	Context 'Values out of range' {
		It '<code> is an error: <message>' -TestCases @(
			@{ code = 'lda #300'; message = 'Value 300 ($12C) does not fit in a byte (use < or > for its low or high byte)' }
			@{ code = 'lda #-129'; message = 'Value -129 does not fit in a byte (use < or > for its low or high byte)' }
			@{ code = "v = 256`n lda #v"; message = 'Value 256 ($100) does not fit in a byte (use < or > for its low or high byte)' }
			@{ code = '.byte 1, 300'; message = 'Value 300 ($12C) does not fit in a byte (use < or > for its low or high byte)' }
			@{ code = '.byte 1, 3, -200'; message = 'Value -200 does not fit in a byte (use < or > for its low or high byte)' }
			@{ code = '.word 70000'; message = 'Value 70000 ($11170) does not fit in a word' }
			@{ code = 'lda (300),y'; message = 'Address 300 ($12C) is not on the zero page' }
			@{ code = 'lda 70000'; message = 'Address 70000 ($11170) is outside $0000-$FFFF' }
			@{ code = "bne far`n.fill 200 {0}`nfar: rts"; message = 'The branch target is 200 ($C8) bytes away; a branch reaches -128 to +127 (use jmp)' }
			@{ code = "back: nop`n.fill 200 {0}`n bne back"; message = 'The branch target is -203 bytes away; a branch reaches -128 to +127 (use jmp)' }
		) {
			$e = Get-AssemblyError ".org `$1000`n$code`n"
			$e.Message | Should -Be $message
			$e.File | Should -Be $main
		}

		It 'is located on the statement' {
			$e = Get-AssemblyError ".org `$1000`n  nop`n  lda #300 // big`n"
			$e.Line | Should -Be 3
			$e.Column | Should -Be 3
			$e.Length | Should -Be 8
		}

		It 'every value out of range is reported' {
			$result = Invoke-FileAssembly ".org `$1000`n lda #300`n .byte 400`n"
			$result.Success | Should -BeFalse
			@($result.Errors.Line) | Should -Be @(2, 3)
			$result.Binary | Should -BeNullOrEmpty
		}

		It '<code> is fine' -TestCases @(
			@{ code = 'lda #255'; bytes = @(0xa9, 0xff) }
			@{ code = 'lda #-128'; bytes = @(0xa9, 0x80) }
			@{ code = 'lda #-1'; bytes = @(0xa9, 0xff) }
			@{ code = 'lda #<$1234'; bytes = @(0xa9, 0x34) }
			@{ code = 'lda #>$1234'; bytes = @(0xa9, 0x12) }
			@{ code = '.byte -128, 255'; bytes = @(0x80, 0xff) }
			@{ code = '.word -1, $ffff'; bytes = @(0xff, 0xff, 0xff, 0xff) }
			@{ code = "lda #later`nlater = 3"; bytes = @(0xa9, 0x03) }
			@{ code = "bne near`n.fill 127 {0}`nnear: rts"; bytes = @(0xd0, 0x7f) }
		) {
			$result = Invoke-FileAssembly ".org `$1000`n$code`n"
			$result.Errors | Should -BeNullOrEmpty
			$result.Success | Should -BeTrue
			$result.Binary[2..(1 + $bytes.Count)] | Should -Be $bytes
		}

		It 'are errors in the analysis too' {
			$a = Get-PSASMAnalysis -SourceFile $main -Content @{ $main = ".org `$1000`n lda #300`n .byte 400`n" }
			@($a.errors.Message) | Should -HaveCount 2
			$a.assembled | Should -BeFalse
		}
	}

	Context 'Warnings' {
		It 'Write-Warning in the source is a located warning, reported once' {
			$result = Invoke-FileAssembly ".org `$1000`n  nop`n  .byte `$(Write-Warning 'careful'; 1)`n  nop`n"
			$result.Success | Should -BeTrue
			$result.Warnings | Should -HaveCount 1
			$w = $result.Warnings[0]
			$w.Severity | Should -Be 'warning'
			$w.Message | Should -Be 'careful'
			$w.File | Should -Be $main
			$w.Line | Should -Be 3
		}

		It 'a successful assembly without warnings has none' {
			$result = Invoke-FileAssembly ".org `$1000`n  nop`n"
			$result.Errors | Should -HaveCount 0
			$result.Warnings | Should -HaveCount 0
		}

		It 'Write-Warning outside an assembly is the normal cmdlet' {
			$module = Get-Module PSASM
			$warnings = & $module { Write-Warning 'plain' 3>&1 }
			$warnings.Message | Should -Be 'plain'
		}
	}

	Context 'Output' {
		It 'host output lists errors as file:line:column: error: message' {
			$file = Join-Path $TestDrive 'out.s'
			Set-Content -LiteralPath $file -Value ".org `$1000`n  foo`n" -NoNewline
			$output = Invoke-Assembler -SourceFile $file -NoBanner -LabelFile '' -ListFile '' -DebugInfoFile '' 6>&1 | Out-String
			$output | Should -Match ([regex]::Escape("${file}:2:3: error: Unknown instruction or directive 'foo'"))
		}

		It 'ToString without a location' {
			& (Get-Module PSASM) { [Diagnostic]::new('error', 'boom').ToString() } | Should -Be 'psasm: error: boom'
		}
	}

	Context 'File names' {
		It "assembles a file whose path contains quotes" {
			$result = Invoke-FileAssembly ".org `$1000`nstart:`n  jmp start`n" "it's ‘odd’.s"
			$result.Success | Should -BeTrue
			$result.Binary | Should -Be @(0x00, 0x10, 0x4c, 0x00, 0x10)
		}

		It 'locates an error in a file whose path contains a quote' {
			$e = Get-AssemblyError ".org `$1000`n  jmp nowhere`n" "it's.s"
			$e.File | Should -Be (Join-Path $TestDrive "it's.s")
			$e.Line | Should -Be 2
		}
	}
}
