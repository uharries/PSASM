BeforeAll {
	$ModuleName = 'PSASM'

	$SourcePath = Join-Path -Path (Resolve-Path ./src) -ChildPath $ModuleName
	$ModulePath = (Resolve-Path(Join-Path -Path $SourcePath -ChildPath "$ModuleName.psm1")).Path
	Import-Module -Name $ModulePath -ErrorAction Stop -Force

	# Analyzes $code written to a file (main.s unless named)
	function Get-FileAnalysis([string]$code, [string]$name = 'main.s') {
		$file = Join-Path $TestDrive $name
		Set-Content -LiteralPath $file -Value $code -NoNewline
		Get-PSASMAnalysis -SourceFile $file
	}

	function Get-Symbol($analysis, [string]$fqName) {
		$found = @($analysis.symbols | Where-Object { $_.fqName -eq $fqName })
		$found | Should -HaveCount 1 -Because "'$fqName' should be defined once"
		$found[0]
	}
}

Describe 'Get-PSASMAnalysis' {
	BeforeEach {
		$main = Join-Path $TestDrive 'main.s'
		Get-ChildItem $TestDrive | Remove-Item -Recurse -Force
	}

	Context 'Symbols' {
		BeforeAll {
			$code = @'
.org $1000
border = $d020
start:
  lda #1
  sta border
.namespace na {
  value = $42
  loop: dex
  bne loop
}
  lda na.value
  jmp start
.macro wait($n) {
  ldx #$n
}
  wait 3
'@
		}

		It 'are listed with their location, type and defining line' {
			$a = Get-FileAnalysis $code
			$a.format | Should -Be 'psasm-analysis'
			$a.parsed | Should -BeTrue
			$a.assembled | Should -BeTrue
			$a.errors | Should -BeNullOrEmpty
			$s = Get-Symbol $a 'border'
			$s.type | Should -Be 'Constant'
			$s.file | Should -Be $main
			$s.line | Should -Be 2
			$s.column | Should -Be 1
			$s.length | Should -Be 6
			$s.detail | Should -Be 'border = $d020'
			$s.key | Should -Be '0:border'
		}

		It 'have their assembled values' {
			$a = Get-FileAnalysis $code
			(Get-Symbol $a 'border').value | Should -Be 0xd020
			(Get-Symbol $a 'start').value | Should -Be 0x1000
			(Get-Symbol $a 'start').type | Should -Be 'Label'
			(Get-Symbol $a 'na.value').value | Should -Be 0x42
			(Get-Symbol $a 'na.loop').value | Should -Be 0x1005
		}

		It 'include macros, without a value' {
			$s = Get-Symbol (Get-FileAnalysis $code) 'wait'
			$s.type | Should -Be 'Macro'
			$s.value | Should -BeNullOrEmpty
			$s.line | Should -Be 13
		}

		It 'in a named scope know their scope' {
			$a = Get-FileAnalysis $code
			$s = Get-Symbol $a 'na.loop'
			$scope = $a.scopes | Where-Object { $_.id -eq $s.scope }
			$scope.name | Should -Be 'na'
			$s.key | Should -Be "$($s.scope):loop"
		}
	}

	Context 'References' {
		It 'resolve to the symbols they use' {
			$a = Get-FileAnalysis ".org `$1000`nborder = `$d020`nstart: sta border`n jmp start`n"
			$refs = @($a.references)
			$refs | Should -HaveCount 2
			$refs[0].name | Should -Be 'border'
			$refs[0].kind | Should -Be 'symbol'
			$refs[0].file | Should -Be $main
			$refs[0].line | Should -Be 3
			$refs[0].column | Should -Be 12
			$refs[0].length | Should -Be 6
			$refs[0].target | Should -Be '0:border'
			$refs[1].target | Should -Be '0:start'
		}

		It 'cover the whole qualified name' {
			$a = Get-FileAnalysis ".org `$1000`n.namespace na {`n value = 1`n}`n lda na.value`n"
			$ref = @($a.references)[0]
			$ref.name | Should -Be 'na.value'
			$ref.column | Should -Be 6
			$ref.length | Should -Be 8
			$ref.target | Should -Be (Get-Symbol $a 'na.value').key
		}

		It 'resolve from inside a scope' {
			$a = Get-FileAnalysis ".org `$1000`nouter = 1`nna: {`n loop: lda #outer`n bne loop`n}`n"
			$targets = @($a.references | ForEach-Object target)
			$targets | Should -Contain '0:outer'
			$targets | Should -Contain (Get-Symbol $a 'na.loop').key
		}

		It 'of undefined names have no target, and there is one for each' {
			$a = Get-FileAnalysis ".org `$1000`nstart: lda nope,x`n sta (zp),y`n .byte foo, 1`nk = bar + 1`n inc blk.inner`n"
			$unresolved = @($a.references | Where-Object { -not $_.target })
			@($unresolved.name) | Should -Be @('nope', 'zp', 'foo', 'bar', 'blk.inner')
			$unresolved[0].line | Should -Be 2
			$unresolved[0].column | Should -Be 12
			$unresolved[0].length | Should -Be 4
			$unresolved[4].length | Should -Be 9
			$a.errors | Should -HaveCount 1 -Because 'PSASM still stops at the first'
		}

		It 'are not index registers, the accumulator, commands, parameters or PowerShell functions' {
			$code = ".org `$1000`n lda `$10,x`n sta (`$fb),y`n asl a`n write-host -NoNewLine hi`n lda (double 2)`nfunction double(`$v) { `$v * 2 }`n"
			$a = Get-FileAnalysis $code
			$a.references | Should -BeNullOrEmpty
		}

		It 'are not members of .NET objects and types' {
			$code = ".org `$0801`n`$Address = 2061`n.text `$9e, (`$Address)?.ToString(), 0`n.byte ([Math]::Max(1, 2))`n"
			$a = Get-FileAnalysis $code
			$a.errors | Should -BeNullOrEmpty
			$a.references | Should -BeNullOrEmpty
		}

		It 'give a macro its parameters, with defaults' {
			$a = Get-FileAnalysis ".org `$1000`n.macro wait(`$n, `$step = 2) {`n ldx #`$n`n}`n.macro plain {`n nop`n}`n wait 3`n plain`n"
			$wait = Get-Symbol $a 'wait'
			@($wait.parameters).Count | Should -Be 2
			$wait.parameters[0].name | Should -Be '$n'
			$wait.parameters[0].default | Should -BeNullOrEmpty
			$wait.parameters[1].name | Should -Be '$step'
			$wait.parameters[1].default | Should -Be '2'
			@((Get-Symbol $a 'plain').parameters).Count | Should -Be 0
			(Get-Symbol $a 'plain').Contains('parameters') | Should -BeTrue
		}

		It 'include macro calls' {
			$a = Get-FileAnalysis ".org `$1000`n.macro wait {`n nop`n}`n wait`n"
			$ref = @($a.references | Where-Object kind -eq 'macro')[0]
			$ref.name | Should -Be 'wait'
			$ref.line | Should -Be 5
			$ref.target | Should -Be (Get-Symbol $a 'wait').key
		}
	}

	Context 'Scopes' {
		It 'have their file and extent' {
			$a = Get-FileAnalysis ".org `$1000`nna: {`n nop`n }`n"
			$scope = $a.scopes | Where-Object name -eq 'na'
			$scope.file | Should -Be $main
			$scope.fqName | Should -Be 'na'
			$scope.startLine | Should -Be 2
			$scope.endLine | Should -Be 4
			$scope.endColumn | Should -Be 2
		}
	}

	Context 'Included files' {
		It 'are analyzed too' {
			Set-Content -LiteralPath (Join-Path $TestDrive 'inc.s') -Value "count = 5`nhelper: rts`n" -NoNewline
			$a = Get-FileAnalysis ".org `$1000`n.include `"inc.s`"`n lda #count`n jsr helper`n"
			$inc = Join-Path $TestDrive 'inc.s'
			$a.files | Should -Be @($main, $inc)
			(Get-Symbol $a 'helper').file | Should -Be $inc
			(Get-Symbol $a 'helper').line | Should -Be 2
			($a.references | Where-Object name -eq 'helper').file | Should -Be $main
		}
	}

	Context 'Errors' {
		It 'still return what was found' {
			$a = Get-FileAnalysis ".org `$1000`nstart: lda nope`n jmp start`nlater: nop`n"
			$a.parsed | Should -BeTrue
			$a.assembled | Should -BeFalse
			$a.errors | Should -HaveCount 1
			$a.errors[0].Message | Should -Be "Undefined symbol 'nope'"
			$a.errors[0].Line | Should -Be 2
			(Get-Symbol $a 'start').value | Should -Be 0x1000
			Get-Symbol $a 'later' | Should -Not -BeNullOrEmpty
			($a.references | Where-Object name -eq 'start').target | Should -Be '0:start'
		}

		It 'from compiling the generated code still return the symbols' {
			$a = Get-FileAnalysis ".org `$1000`nstart: nop`nna: {`n x = 1`n"
			$a.errors | Should -HaveCount 1
			$a.parsed | Should -BeTrue
			$a.assembled | Should -BeFalse
			Get-Symbol $a 'start' | Should -Not -BeNullOrEmpty
		}

		It 'from reading the source return an empty analysis' {
			$a = Get-FileAnalysis ".org `$1000`nstart: nop`n.include `"gone.s`"`n"
			$a.errors | Should -HaveCount 1
			$a.errors[0].Message | Should -BeLike "Include file not found: 'gone.s'*"
			$a.parsed | Should -BeFalse
			$a.symbols | Should -BeNullOrEmpty
		}
	}

	Context 'Content' {
		It 'replaces a file on disk, e.g. unsaved changes' {
			Set-Content -LiteralPath $main -Value ".org `$1000`nold: nop`n" -NoNewline
			$a = Get-PSASMAnalysis -SourceFile $main -Content @{ $main = ".org `$1000`nnew: nop`n" }
			@($a.symbols.name) | Should -Be @('new')
		}

		It 'replaces an included file' {
			$inc = Join-Path $TestDrive 'inc.s'
			Set-Content -LiteralPath $inc -Value "old = 1`n" -NoNewline
			Set-Content -LiteralPath $main -Value ".include `"inc.s`"`n" -NoNewline
			$a = Get-PSASMAnalysis -SourceFile $main -Content @{ $inc = "new = 2`n" }
			(Get-Symbol $a 'new').value | Should -Be 2
		}

		It 'is not kept for later' {
			Set-Content -LiteralPath $main -Value "disk = 1`n" -NoNewline
			$null = Get-PSASMAnalysis -SourceFile $main -Content @{ $main = "override = 1`n" }
			@((Get-PSASMAnalysis -SourceFile $main).symbols.name) | Should -Be @('disk')
		}
	}

	Context 'Lines' {
		It 'give the address, size and bytes each line assembled to' {
			$a = Get-FileAnalysis ".org `$c000`nstart: lda #1`n  sta `$d020`n  .fill 20 { 0 }`n  rts`n"
			$lines = @($a.lines)
			$lines | Should -HaveCount 4
			$lines[0].file | Should -Be $main
			$lines[0].line | Should -Be 2
			$lines[0].column | Should -Be 8
			$lines[0].addr | Should -Be 0xc000
			$lines[0].size | Should -Be 2
			$lines[0].kind | Should -Be 'code'
			$lines[0].bytes | Should -Be 'a9 01'
			$lines[1].addr | Should -Be 0xc002
			$lines[1].bytes | Should -Be '8d 20 d0'
			$lines[2].kind | Should -Be 'data'
			$lines[2].size | Should -Be 20
			$lines[2].bytes | Should -Be '00 00 00 00 00 00 00 00' -Because 'only the first 8 bytes are given'
			$lines[3].addr | Should -Be 0xc019
		}

		It 'are missing if assembly failed' {
			$a = Get-FileAnalysis ".org `$1000`n  nop`n  lda #300`n"
			$a.assembled | Should -BeFalse
			$a.lines | Should -BeNullOrEmpty
		}
	}

	It 'writes no files' {
		$a = Get-FileAnalysis ".org `$1000`nstart: nop`n jmp start`n"
		$a.assembled | Should -BeTrue
		@(Get-ChildItem $TestDrive).Name | Should -Be @('main.s')
	}
}
